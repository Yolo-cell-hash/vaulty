import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/conflict_store.dart';
import '../data/photo_cache.dart';
import '../data/photo_ledger.dart';
import '../data/sync_ledger.dart';
import '../models/memory.dart';
import '../services/account_service.dart';
import '../services/attachment_store.dart';
import '../services/item_server.dart';
import '../services/item_sync.dart';
import '../services/live_sync.dart';
import '../services/photo_server.dart';
import '../services/photo_sync.dart';
import '../services/vault_keys.dart';
import 'account_state.dart';
import 'vault_state.dart';

export '../services/live_sync.dart' show SyncStatus;

final itemSyncProvider = NotifierProvider<ItemSyncNotifier, SyncStatus>(ItemSyncNotifier.new);

/// What the signed-in account stores and the plan it's on, as the server
/// counts it. Null when signed out.
final storageProvider = StreamProvider<StorageUse?>((ref) {
  final uid = ref.watch(accountProvider.select((a) => a.value?.uid));
  if (uid == null) return Stream.value(null);
  return ItemSyncNotifier.photoServer.watchUsage(uid);
});

/// How full an account's room is, from 0 to 1. It can pass 1: a little when
/// photos go up at the same moment, a lot once a paid plan has ended.
double storageUsed(StorageUse use) => use.bytes / use.room(PhotoSync.defaultQuota);

/// The room the signed-in account was last known to have, so photo sync has it
/// when the server can't be asked. Null until the server has said. The app
/// keeps it alive.
final roomProvider = NotifierProvider<RoomNotifier, int?>(RoomNotifier.new);

class RoomNotifier extends Notifier<int?> {
  static int? _of(AsyncValue<StorageUse?> use) => use.isLoading ? null : use.value?.room(PhotoSync.defaultQuota);

  @override
  int? build() {
    if (ref.watch(accountProvider.select((a) => a.value?.uid)) == null) return null;
    ref.listen(storageProvider, (_, now) {
      final room = _of(now), before = state;
      if (room == null) return;
      state = room;
      // A plan or an invitation made room: send the photos that were waiting.
      if (before != null && room > before) unawaited(ref.read(itemSyncProvider.notifier).now());
    });
    return _of(ref.read(storageProvider));
  }
}

/// Brings back photos the photo cache left in the account, when they're
/// shown. Widgets use this rather than reaching into sync; tests swap it.
final photoFetchProvider = Provider<PhotoFetcher>(
  (ref) => PhotoFetcher(
    isInAccount: AttachmentStore.isInAccount,
    fetch: (a) => ref.read(itemSyncProvider.notifier).fetchPhoto(a),
  ),
);

/// What a photo widget needs to bring back a photo that's only in the
/// account.
class PhotoFetcher {
  const PhotoFetcher({required this.isInAccount, required this.fetch});

  /// Whether a photo with no file here is only in the account (the cache took
  /// it off, or it didn't fit). False for one still on its way from another
  /// phone, which the next sync brings.
  final Future<bool> Function(String photoId) isInAccount;

  /// Downloads it onto this phone.
  final Future<PhotoFetch> Function(Attachment a) fetch;
}

/// How full storage is, for people: a percentage, never bytes. It shows 100%
/// only when it's really full, and never 0% once anything is stored.
String storageLabel(double used) {
  if (used <= 0) return 'Nothing stored yet';
  if (used >= 1) return 'Full';
  if (used < .01) return 'Less than 1% used';
  return '${(used * 100).floor().clamp(1, 99)}% used';
}

/// Runs [LiveSync] for the signed-in account: after sign-in, after the vault
/// key arrives, a moment after each change, when another phone changes an
/// item (the change feed), when the connection comes back, and when asked.
/// Each pass sends new photos first, then the items, then fetches photos other
/// phones added and clears photos nobody names any more. Off in a build
/// without accounts (the `ACCOUNTS` switch), and off for anyone who isn't
/// signed in or whose phone doesn't hold the vault key yet. Only while the app
/// is in the foreground.
class ItemSyncNotifier extends Notifier<SyncStatus> {
  /// Where sealed items go. Tests swap in a fake.
  static ItemServer server = const FirestoreItemServer();

  /// Where sealed photos go. Tests swap in a fake.
  static PhotoServer photoServer = const FirebasePhotoServer();

  /// This phone's photo keys and their state. Tests swap in a fake.
  static PhotoLedger photoLedger = const DbPhotoLedger();

  /// Longer than the undo window for deletes, so an undone delete never
  /// reaches the server.
  static const delay = Duration(seconds: 10);

  LiveSync? _live;
  bool _foreground = true;

  /// Downloads photos as they're opened, for the signed-in account. One for
  /// the account, so two opens of a photo share a download.
  PhotoSync? _fetcher;
  String? _fetcherUid;

  /// A trim running now; the next asks wait for it rather than overlap.
  Future<int>? _trimming;

  /// The last pass's line on photos; null when every photo is in step.
  String? _photoNote;

  @override
  SyncStatus build() {
    ref.onDispose(() => _live?.stop());
    return const SyncStatus();
  }

  LiveSync? _forAccount() {
    if (!AccountService.enabled) return null;
    final uid = ref.read(accountProvider).value?.uid;
    if (uid == null) {
      cancel();
      return null;
    }
    final live = _live;
    if (live != null && live.uid == uid) return live;
    live?.stop();
    _photoNote = null;
    final next = LiveSync(
      uid: uid,
      server: server,
      pass: ({remote}) => _pass(uid, remote),
      hasKey: () async => await VaultKeyStore.deviceKey(uid) != null,
      deletesPending: () => ref.read(vaultProvider.notifier).deletesPending,
      onStatus: (s) => state = s.withPhotoNote(_photoNote),
      localDelay: delay,
    );
    if (!_foreground) next.pause();
    // Once a launch, after the vault has loaded: the cap may have been passed
    // while signed out, or by an update that brought the cache.
    unawaited(trimPhotos());
    return _live = next;
  }

  /// One pass: photos up first, so an item never names a photo other phones
  /// can't get; then the items; then photos down, and server photos no item
  /// names any more (only when every server item could be read).
  Future<SyncResult> _pass(String uid, List<RemoteItem>? remote) async {
    final local = _VaultLocal(ref);
    final photos = _photosFor(uid);
    final up = await photos.upload(uid, await local.items());
    final result = await ItemSync(
      server: server,
      local: local,
      ledger: const DbSyncLedger(),
      photos: photoLedger,
    ).sync(uid, remote: remote);
    final down = await photos.download(uid, await local.items());
    final gone = result.photosComplete
        ? await photos.collect(uid, await local.items(), result.serverPhotos)
        : const PhotoResult();
    _photoNote = photoNote(up, down, gone);
    await trimPhotos();
    return result;
  }

  PhotoSync _photosFor(String uid) => PhotoSync(
    server: photoServer,
    ledger: photoLedger,
    local: _PhotoFiles(ref),
    cache: AttachmentStore.cache,
    cacheBytes: PhotoCachePolicy.cacheBytes,
    lastRoomBytes: ref.read(roomProvider),
  );

  /// Takes photos off this phone past the cap ([PhotoCachePolicy]): only ones
  /// safely in the account (uploaded, listed by their item, not too big),
  /// never people's photos or one opened in the last ten minutes. Returns how
  /// many left the phone; 0 when signed out.
  Future<int> trimPhotos() {
    final running = _trimming;
    if (running != null) return running;
    final next = _trim().whenComplete(() => _trimming = null);
    return _trimming = next;
  }

  Future<int> _trim() async {
    if (!AccountService.enabled) return 0;
    final uid = ref.read(accountProvider).value?.uid;
    if (uid == null) return 0;
    try {
      final vault = ref.read(vaultProvider.notifier);
      final items = await vault.syncSnapshot();
      final records = await photoLedger.entries(uid);
      final gone = await AttachmentStore.trim(
        maxBytes: PhotoCachePolicy.cacheBytes,
        onPhone: {
          for (final m in items)
            for (final a in m.attachments)
              if (!a.isPending) a.id: a,
        },
        safeIds: PhotoSync.safeInAccount(records),
        pinnedIds: {
          for (final m in items)
            if (m.isProfile) ...m.attachments.map((a) => a.id),
        },
        named: {for (final m in items) ...m.attachments.map((a) => a.id)},
        detach: (a) => vault.photoLeft(a),
      );
      return gone.length;
    } on Object catch (e) {
      debugPrint('photo cache trim skipped: $e');
      return 0;
    }
  }

  /// Brings back a photo that's only in the account, because it was opened.
  Future<PhotoFetch> fetchPhoto(Attachment a) async {
    final uid = ref.read(accountProvider).value?.uid;
    if (!AccountService.enabled || uid == null) return PhotoFetch.denied;
    final items = await ref.read(vaultProvider.notifier).syncSnapshot();
    final item = items.where((m) => m.attachments.any((x) => x.id == a.id)).firstOrNull;
    if (item == null) return PhotoFetch.missing;
    if (_fetcherUid != uid) {
      _fetcher = _photosFor(uid);
      _fetcherUid = uid;
    }
    final result = await _fetcher!.fetchOne(uid, item.id, a);
    if (result == PhotoFetch.done) unawaited(trimPhotos());
    return result;
  }

  /// Syncs after [delay], once, however often it's called meanwhile.
  void soon() => _forAccount()?.changedHere();

  /// Syncs now. Null when there's nothing to sync with: accounts off, signed
  /// out, or no vault key on this phone yet.
  Future<SyncResult?> now() async => _forAccount()?.now();

  /// How many changes on this phone haven't reached [uid]'s account yet.
  Future<int> unsynced(String uid) async => ItemSync.pending(
    mine: await ref.read(vaultProvider.notifier).syncSnapshot(),
    known: await const DbSyncLedger().entries(uid),
    photos: await photoLedger.entries(uid),
  );

  /// The app is back in the foreground: catch up, and listen again.
  void resumed() {
    _foreground = true;
    final live = _forAccount();
    if (live != null) unawaited(live.resume());
  }

  /// The app went to the background: stop listening, and write down which
  /// photos were opened.
  void paused() {
    _foreground = false;
    _live?.pause();
    unawaited(AttachmentStore.flushOpened());
  }

  /// Stops sync for this account, at sign-out.
  void cancel() {
    _photoNote = null;
    if (_live == null) return;
    _live!.stop();
    _live = null;
    state = const SyncStatus();
  }

  /// One line on photos that didn't sync, most pressing first.
  @visibleForTesting
  static String? photoNote(PhotoResult up, PhotoResult down, PhotoResult gone) {
    final stopped = up.stopped ?? down.stopped ?? gone.stopped;
    final waiting = up.waiting + down.waiting + gone.waiting;
    if (stopped == PhotoFailure.denied) return 'Your sign-in has expired. Sign in again to back up your files.';
    if (up.overQuota > 0) {
      return up.overQuota == 1
          ? 'Your storage is full, so 1 file stays on this phone for now.'
          : 'Your storage is full, so ${up.overQuota} files stay on this phone for now.';
    }
    if (stopped == PhotoFailure.offline) return 'Some files will finish backing up next time you’re online.';
    if (stopped != null || waiting > 0) return 'Some files didn’t back up just now. They’ll try again next time.';
    if (up.tooLarge > 0) {
      return up.tooLarge == 1
          ? '1 file is too big to back up, so it stays on this phone.'
          : '${up.tooLarge} files are too big to back up, so they stay on this phone.';
    }
    if (down.missing > 0) {
      return down.missing == 1
          ? '1 file is still on its way from your other phone.'
          : '${down.missing} files are still on their way from your other phone.';
    }
    return null;
  }
}

class _VaultLocal implements SyncLocal {
  const _VaultLocal(this.ref);
  final Ref ref;

  @override
  Future<List<Memory>> items() => ref.read(vaultProvider.notifier).syncSnapshot();

  @override
  Future<Map<String, ConflictMark>> conflicts() => const ConflictStore().all();

  @override
  Future<Set<String>> apply({
    required List<Memory> changed,
    required List<String> removed,
    required Map<String, ConflictMark?> marks,
    required Map<String, DateTime?> seen,
  }) => ref.read(vaultProvider.notifier).applySynced(changed: changed, removed: removed, marks: marks, seen: seen);
}

class _PhotoFiles implements PhotoLocal {
  const _PhotoFiles(this.ref);
  final Ref ref;

  @override
  Future<Uint8List> read(Attachment attachment) => AttachmentStore.read(attachment);

  @override
  Future<void> store(String itemId, Attachment attachment, Uint8List bytes) async {
    final file = await AttachmentStore.importBytes(
      bytes,
      mimeType: attachment.mimeType,
      id: attachment.id,
      name: attachment.name,
    );
    await ref.read(vaultProvider.notifier).photoArrived(itemId, file);
  }
}
