import 'dart:async';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../models/memory.dart';
import '../services/item_server.dart';
import '../services/item_sync.dart';
import '../services/photo_sync.dart';
import '../services/vault_keys.dart';
import '../services/web_access.dart';
import 'viewer_server.dart';

/// Where the website stands.
sealed class ViewerState {
  const ViewerState();
}

class ViewerStarting extends ViewerState {
  const ViewerStarting();
}

/// This build can't reach a vault: accounts are off, or Firebase isn't set up.
class ViewerUnavailable extends ViewerState {
  const ViewerUnavailable(this.message);
  final String message;
}

/// The QR code for a phone to scan.
class ViewerShowingCode extends ViewerState {
  const ViewerShowingCode(this.code);
  final WebLinkCode code;
}

/// A phone answered; opening the vault.
class ViewerOpening extends ViewerState {
  const ViewerOpening();
}

/// The vault, open like on another device, until [expires].
class ViewerOpen extends ViewerState {
  const ViewerOpen({required this.items, required this.expires, required this.unreadable, this.photos = const {}});

  final List<Memory> items;
  final DateTime expires;

  /// Items this vault key couldn't open, or in a format this build doesn't
  /// know.
  final int unreadable;

  /// The photos and PDFs each item names, by item id.
  final Map<String, List<WebPhoto>> photos;
}

/// One photo or PDF an item names. Its bytes come from
/// [ViewerController.photo].
@immutable
class WebPhoto {
  const WebPhoto({required this.id, required this.mimeType, this.name});
  final String id;
  final String mimeType;

  /// A PDF's file name.
  final String? name;

  bool get isPdf => mimeType == Attachment.pdfType;
}

/// A photo or PDF picked in the browser, not uploaded yet.
class NewPhoto {
  const NewPhoto({required this.bytes, required this.mimeType, this.name});
  final Uint8List bytes;
  final String mimeType;
  final String? name;

  bool get isPdf => mimeType == Attachment.pdfType;
}

/// A save or delete that didn't go through; [message] says why, for the
/// person.
class ViewerActionFailed implements Exception {
  const ViewerActionFailed(this.message, {this.changedElsewhere = false});
  final String message;

  /// Another device changed the item first. The page now holds that version,
  /// so whatever was being edited is out of date.
  final bool changedElsewhere;

  @override
  String toString() => 'ViewerActionFailed($message)';
}

const _changedElsewhere =
    'This item changed on another device, so your change wasn’t saved. Open it again to see the latest, then make your change.';

const _unreachable = 'Couldn’t reach Vaulty, so this may be out of date. Check your connection and try again.';

/// What the browser holds for one live item: what it needs to write the next
/// version the way a phone would.
class _Held {
  const _Held({required this.version, required this.itemKey, required this.photos, this.conflict});
  final int version;
  final Uint8List itemKey;
  final List<PhotoRef> photos;
  final ConflictMark? conflict;
}

enum EndReason { expired, removed, signedOut, failed }

class ViewerEnded extends ViewerState {
  const ViewerEnded(this.reason);
  final EndReason reason;
}

/// The website's whole life: a code, the phone's answer, the vault for a
/// while, used like on another device, and nothing left behind. Keys live
/// only in this object and are dropped the moment the session ends.
class ViewerController extends ChangeNotifier {
  ViewerController({
    required this.server,
    required this.enabled,
    this.label = 'A browser',
    DateTime Function()? clock,
    String Function()? newId,
  }) : _clock = clock ?? DateTime.now,
       _newId = newId ?? const Uuid().v4;

  final ViewerServer server;

  /// The ACCOUNTS switch.
  final bool enabled;

  /// What the phone shows for this browser.
  final String label;
  final DateTime Function() _clock;
  final String Function() _newId;

  ViewerState _state = const ViewerStarting();
  ViewerState get state => _state;

  String? _linkId;
  SimpleKeyPair? _keyPair;
  WebBundle? _bundle;
  final _held = <String, _Held>{};
  final _photoCache = <String, Uint8List>{};
  StreamSubscription<WebLinkAnswer?>? _answers;
  StreamSubscription<bool>? _alive;
  Timer? _codeTimer;
  Timer? _endTimer;
  bool _disposed = false;

  /// Shows a fresh code a little before the old one stops being accepted.
  static const codeRefresh = Duration(minutes: 4, seconds: 30);

  void _set(ViewerState s) {
    if (_disposed) return;
    _state = s;
    notifyListeners();
  }

  Future<void> start() async {
    if (!enabled) {
      return _set(const ViewerUnavailable('Vaulty on the web isn’t available yet.'));
    }
    if (!server.configured) {
      return _set(const ViewerUnavailable('This site isn’t set up yet.'));
    }
    _set(const ViewerStarting());
    try {
      _linkId = await server.signIn();
      await _newCode();
    } on Object catch (e) {
      debugPrint('web start failed: $e');
      await _end(EndReason.failed);
    }
  }

  Future<void> _newCode() async {
    _codeTimer?.cancel();
    await _answers?.cancel();
    final linkId = _linkId!;
    final pair = await WebAccess.newKeyPair();
    final publicKey = Uint8List.fromList((await pair.extractPublicKey()).bytes);
    await server.openLink(linkId, publicKey);
    _keyPair = pair;
    _answers = server.watchLink(linkId).listen((answer) {
      if (answer != null) unawaited(_opened(answer));
    }, onError: (Object e) => debugPrint('waiting failed: $e'));
    _codeTimer = Timer(codeRefresh, () {
      if (_state is ViewerShowingCode) unawaited(_newCode().catchError((Object _) => _end(EndReason.failed)));
    });
    _set(ViewerShowingCode(WebLinkCode(linkId: linkId, publicKey: publicKey, label: label)));
  }

  Future<void> _opened(WebLinkAnswer answer) async {
    if (_state is! ViewerShowingCode) return;
    _codeTimer?.cancel();
    await _answers?.cancel();
    _answers = null;
    _set(const ViewerOpening());
    try {
      final bundle = await WebAccess.open(
        mine: _keyPair!,
        approverKey: answer.approverKey,
        box: answer.box,
        uid: answer.uid,
        linkId: _linkId!,
      );
      // The key pair has done its job.
      _keyPair = null;
      if (!_clock().isBefore(bundle.expires)) {
        await _end(EndReason.expired);
        return;
      }
      _bundle = bundle;
      _alive = server.sessionAlive(bundle.uid, _linkId!).listen((alive) {
        if (!alive) unawaited(_end(EndReason.removed));
      });
      _endTimer = Timer(bundle.expires.difference(_clock()), () => unawaited(_end(EndReason.expired)));
      await refresh();
    } on Object catch (e) {
      debugPrint('opening failed: $e');
      await _end(EndReason.failed);
    }
  }

  /// Reads the items again, with every change made on a phone since. Throws
  /// [ViewerActionFailed] when the server can't be reached, and leaves the
  /// vault as it was: only the server saying so ends the session early.
  Future<void> refresh() async {
    final bundle = _bundle;
    if (bundle == null) return;
    final items = <Memory>[];
    final photos = <String, List<WebPhoto>>{};
    final held = <String, _Held>{};
    var unreadable = 0;
    try {
      for (final r in await server.items(bundle.uid)) {
        if (r.deleted) continue;
        final opened = await _openItem(bundle.uid, bundle.vaultKey, r);
        if (opened == null) {
          unreadable++;
          continue;
        }
        held[r.id] = _Held(
          version: r.version,
          itemKey: opened.itemKey,
          photos: opened.photos,
          conflict: opened.conflict,
        );
        // A person's profile (their photo) is the phone's, not a memory to list.
        if (opened.memory.isArchived || opened.memory.isProfile) continue;
        items.add(opened.memory);
        if (opened.photos.isNotEmpty) photos[r.id] = _named(opened.photos);
      }
    } on Object catch (e) {
      debugPrint('reading the vault failed: $e');
      if (_bundle == null) return;
      if (!_clock().isBefore(bundle.expires)) return _end(EndReason.expired);
      if (e is ViewerSessionGone) return _end(EndReason.removed);
      throw const ViewerActionFailed(_unreachable);
    }
    if (_bundle == null) return;
    _held
      ..clear()
      ..addAll(held);
    items.sort(_byTitle);
    _set(ViewerOpen(items: items, expires: bundle.expires, unreadable: unreadable, photos: photos));
  }

  static int _byTitle(Memory a, Memory b) => a.title.toLowerCase().compareTo(b.title.toLowerCase());

  /// Shows a change the server took, then reads the rest again. The change is
  /// on the page even if that read fails, so the next edit starts from it.
  Future<void> _landed(String itemId, {Memory? memory, _Held? held}) async {
    if (held == null) {
      _held.remove(itemId);
    } else {
      _held[itemId] = held;
    }
    final open = _state;
    if (open is ViewerOpen) {
      final listed = memory != null && !memory.isArchived && !memory.isProfile;
      final photos = {...open.photos}..remove(itemId);
      if (listed && held != null && held.photos.isNotEmpty) photos[itemId] = _named(held.photos);
      _set(
        ViewerOpen(
          items: [
            for (final m in open.items)
              if (m.id != itemId) m,
            if (listed) memory,
          ]..sort(_byTitle),
          expires: open.expires,
          unreadable: open.unreadable,
          photos: photos,
        ),
      );
    }
    try {
      await refresh();
    } on ViewerActionFailed {
      // Saved, but the page couldn't be read again. Refresh does that later.
    }
  }

  static List<WebPhoto> _named(List<PhotoRef> photos) => [
    for (final p in photos) WebPhoto(id: p.id, mimeType: p.mimeType, name: p.name),
  ];

  static Future<({Memory memory, Uint8List itemKey, List<PhotoRef> photos, ConflictMark? conflict})?> _openItem(
    String uid,
    Uint8List vaultKey,
    RemoteItem r,
  ) async {
    try {
      final itemKey = await VaultCrypto.openItemKey(r.keyBox!, vaultKey, uid: uid, itemId: r.id);
      final content = await VaultCrypto.openItem(r.box!, itemKey, uid: uid, itemId: r.id, itemVersion: r.version);
      final item = ItemSync.decodeItem(content);
      if (item == null || item.memory.id != r.id) return null;
      return (memory: item.memory, itemKey: itemKey, photos: item.photos, conflict: item.conflict);
    } on SealError {
      return null;
    }
  }

  /// Whether the item is a conflict copy, which the page marks.
  bool isConflictCopy(String itemId) => _held[itemId]?.conflict != null;

  /// A new item, with today's times and a fresh id, for the editor to fill.
  Memory blank() {
    final now = _clock();
    return Memory(id: _newId(), title: '', createdAt: now, updatedAt: now);
  }

  /// Saves [memory] as a phone would: a new item, or the next version of one
  /// this browser has. [add] photos are sealed and uploaded first, and
  /// [remove] drops photos from the item (phones delete the files once no item
  /// names them). Throws [ViewerActionFailed] with words for the person.
  /// The version this browser holds of [itemId], or null for one it doesn't
  /// have. An editor notes it when it opens and passes it to [save].
  int? versionOf(String itemId) => _held[itemId]?.version;

  /// Saves [memory]. [baseVersion] is the version the edit started from
  /// ([versionOf] when the editor opened): if the page has read a newer one
  /// since, saving would undo it, so it fails as changed elsewhere instead.
  Future<void> save(
    Memory memory, {
    List<NewPhoto> add = const [],
    Set<String> remove = const {},
    int? baseVersion,
  }) async {
    final bundle = _bundle;
    if (bundle == null) throw const ViewerActionFailed('This session has ended.');
    final uid = bundle.uid;
    final held = _held[memory.id];
    if (baseVersion != null && held?.version != baseVersion) {
      throw const ViewerActionFailed(_changedElsewhere, changedElsewhere: true);
    }
    final refs = [
      for (final p in held?.photos ?? const <PhotoRef>[])
        if (!remove.contains(p.id)) p,
    ];
    for (final photo in add) {
      if (photo.bytes.length > PhotoSync.maxPhotoBytes) {
        throw ViewerActionFailed(
          'That ${photo.isPdf ? 'PDF' : 'photo'} is over ${PhotoSync.maxPhotoMb} MB. Pick a smaller one.',
        );
      }
      final id = _newId();
      final key = VaultCrypto.newKey();
      final sealed = await VaultCrypto.sealPhoto(photo.bytes, key, uid: uid, photoId: id);
      await _write(() => server.putPhoto(uid, id, sealed), upload: photo.isPdf ? 'PDF' : 'photo');
      refs.add(PhotoRef(id: id, mimeType: photo.mimeType, key: key, size: sealed.length, name: photo.name));
      _photoCache[id] = photo.bytes;
    }
    final version = (held?.version ?? 0) + 1;
    final itemKey = held?.itemKey ?? VaultCrypto.newKey();
    final content = memory.copyWith(updatedAt: _clock(), attachments: const []);
    final box = await VaultCrypto.sealItem(
      ItemSync.encode(content, conflict: held?.conflict, photos: refs),
      itemKey,
      uid: uid,
      itemId: memory.id,
      itemVersion: version,
    );
    if (box.length > ItemSync.maxBox) {
      throw const ViewerActionFailed('This item is too long to save. Shorten the notes or details.');
    }
    final item = RemoteItem(
      id: memory.id,
      version: version,
      keyBox: await VaultCrypto.sealItemKey(itemKey, bundle.vaultKey, uid: uid, itemId: memory.id),
      box: box,
    );
    await _write(() => server.put(uid, item, previousVersion: held?.version));
    await _landed(
      memory.id,
      memory: content,
      held: _Held(version: version, itemKey: itemKey, photos: refs, conflict: held?.conflict),
    );
  }

  /// Deletes an item the way a phone does: a tombstone with the next
  /// version, so every device removes it too.
  Future<void> delete(String itemId) async {
    final bundle = _bundle;
    final held = _held[itemId];
    if (bundle == null) throw const ViewerActionFailed('This session has ended.');
    if (held == null) throw const ViewerActionFailed('That item is already gone.');
    final tombstone = RemoteItem.deleted(id: itemId, version: held.version + 1);
    await _write(() => server.put(bundle.uid, tombstone, previousVersion: held.version));
    await _landed(itemId);
  }

  /// The photo's or PDF's bytes, opened in the browser. Null when it can't be
  /// fetched or opened.
  Future<Uint8List?> photo(String itemId, String photoId) async {
    final cached = _photoCache[photoId];
    if (cached != null) return cached;
    final bundle = _bundle;
    final ref = _held[itemId]?.photos.where((p) => p.id == photoId).firstOrNull;
    if (bundle == null || ref == null) return null;
    try {
      final sealed = await server.photo(bundle.uid, photoId, maxBytes: PhotoSync.maxSealedBytes);
      if (sealed == null || _bundle == null) return null;
      final bytes = await VaultCrypto.openPhoto(sealed, ref.key, uid: bundle.uid, photoId: photoId);
      // The session may have ended while it was opening.
      if (!identical(_bundle, bundle)) return null;
      _photoCache[photoId] = bytes;
      return bytes;
    } on Object catch (e) {
      debugPrint('photo failed: $e');
      return null;
    }
  }

  /// Runs one write and turns the server's answer into words, ending the
  /// session when the server says it's over. [upload] names the file being
  /// sent, if one is.
  Future<void> _write(Future<void> Function() job, {String? upload}) async {
    final bundle = _bundle;
    try {
      await job();
    } on ItemConflict {
      try {
        await refresh();
      } on ViewerActionFailed {
        // The page still holds the old version, so keep what was typed.
        throw const ViewerActionFailed(
          'This item changed on another device, so your change wasn’t saved. Check your connection and try again.',
        );
      }
      throw const ViewerActionFailed(_changedElsewhere, changedElsewhere: true);
    } on ViewerSessionGone {
      if (bundle != null && upload != null && _clock().isBefore(bundle.expires)) {
        // Storage refuses a photo past the account's space the same way.
        throw ViewerActionFailed('That $upload wasn’t saved. Your photo and PDF storage may be full.');
      }
      if (_bundle != null) await _end(_clock().isBefore(bundle!.expires) ? EndReason.removed : EndReason.expired);
      throw const ViewerActionFailed('This session has ended.');
    } on ViewerServerError catch (e) {
      throw ViewerActionFailed(e.message);
    }
  }

  Future<void> signOut() => _end(EndReason.signedOut);

  /// Drops every key and decrypted item, then tidies up the server.
  Future<void> _end(EndReason reason) async {
    if (_state is ViewerEnded) return;
    final linkId = _linkId, uid = _bundle?.uid;
    _codeTimer?.cancel();
    _endTimer?.cancel();
    await _answers?.cancel();
    await _alive?.cancel();
    _answers = null;
    _alive = null;
    _keyPair = null;
    _bundle = null;
    _held.clear();
    _photoCache.clear();
    _linkId = null;
    _set(ViewerEnded(reason));
    if (linkId != null) await server.signOut(linkId, uid: uid);
  }

  @override
  void dispose() {
    _disposed = true;
    _codeTimer?.cancel();
    _endTimer?.cancel();
    _answers?.cancel();
    _alive?.cancel();
    _keyPair = null;
    _bundle = null;
    _held.clear();
    _photoCache.clear();
    super.dispose();
  }
}
