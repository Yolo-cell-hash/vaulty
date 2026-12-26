import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/photo_cache.dart';
import '../models/memory.dart';
import 'photo_server.dart';
import 'vault_keys.dart';

/// Encrypted photo sync (phase 2 of the online plan).
///
/// PDFs travel exactly the same way: everything here called a photo is any
/// file kept with an item, and a PDF only adds its file name to the sealed
/// box ([PhotoRef.name]).
///
/// Each photo gets its own random 256-bit key, made on the phone the first
/// time the photo is backed up. The photo is sealed under that key
/// (XChaCha20-Poly1305, associated data `vaulty/v1/photo/<uid>/<photoId>`)
/// and stored as one object in Cloud Storage. The photo's key travels inside
/// its item's sealed box, next to the photo's id, type and size, so the item
/// key (and through it the vault key) protects it, and re-keying the vault
/// never has to touch a photo (KEYS.md).
///
/// A sync runs in three steps around [ItemSync]:
///
/// 1. [upload]: photos not on the server yet go up first, so an item never
///    names a photo other phones can't fetch.
/// 2. [ItemSync] lists the uploaded photos in each item's box and merges the
///    lists when two phones changed one item ([PhotoMerge]).
/// 3. [download] fetches photos other phones added, and [collect] deletes
///    photos no item names any more.
///
/// Photos on the phone are capped at [cacheBytes] when a [cache] is given:
/// [download] fetches the newest items' photos first and leaves the rest in
/// the account, and [fetchOne] brings one back when it's opened.
class PhotoSync {
  PhotoSync({
    required this.server,
    required this.ledger,
    required this.local,
    this.quotaBytes = defaultQuota,
    this.lastRoomBytes,
    this.cache,
    this.cacheBytes = PhotoCachePolicy.defaultCacheBytes,
    Future<void> Function(Duration)? wait,
  }) : _wait = wait ?? Future<void>.delayed;

  final PhotoServer server;
  final PhotoLedger ledger;
  final PhotoLocal local;

  /// Where each photo is (on this phone or only in the account); null for no
  /// cap, every photo downloads.
  final PhotoCache? cache;

  /// Room for photos on this phone ([PhotoCachePolicy.cacheBytes]).
  final int cacheBytes;

  /// Photos opened while not on the phone, by id: two opens at once share
  /// one download.
  final _fetching = <String, Future<PhotoFetch>>{};

  /// Downloads for opened photos running now, and those waiting for a turn.
  int _fetchesRunning = 0;
  final _fetchQueue = Queue<Completer<void>>();

  /// At most this many photos download at once when opened.
  static const maxFetches = 3;

  /// Room for photos on the server for an account with no paid plan and no
  /// invitation.
  final int quotaBytes;

  /// The room the account was last known to have, for when the server can't be
  /// asked. Its answer always comes first.
  final int? lastRoomBytes;

  final Future<void> Function(Duration) _wait;

  /// The largest photo or PDF kept, before sealing. The picker shrinks photos to
  /// a fraction of it, so on the phone it's PDFs that reach it.
  ///
  /// The share screens (ShareActivity.kt, ShareBox.swift), their texts and
  /// storage.rules have their own copy; test/share_inbox_test.dart holds them to
  /// this one. Going up, the rules go live first, or uploads are refused.
  static const maxPhotoMb = 25;
  static const maxPhotoBytes = maxPhotoMb * 1024 * 1024;

  /// Largest object storage.rules accepts: a sealed [maxPhotoBytes] photo.
  static const maxSealedBytes = maxPhotoBytes + VaultCrypto.overhead;

  /// Each account's free photo storage: 250 MiB of sealed photos, as stored after
  /// the picker shrinks them (OcrService.maxSide). storage.rules refuses an
  /// upload past it; people see only how full it is, as a percentage.
  static const defaultQuota = 250 * 1024 * 1024;

  /// Waits between tries of one transfer; one try more than there are waits.
  static const retryWaits = [Duration(seconds: 1), Duration(seconds: 4)];

  /// Seals and uploads every photo on this phone that isn't on the server.
  Future<PhotoResult> upload(String uid, List<Memory> items) async {
    final records = await ledger.entries(uid);
    var used = _used(records, items);
    var quota = lastRoomBytes ?? quotaBytes;
    var askedServer = false;
    var uploaded = 0, tooLarge = 0, overQuota = 0, waiting = 0;
    PhotoFailure? stopped;

    for (final m in items) {
      for (final a in m.attachments) {
        if (a.isPending) continue;
        final known = records[a.id];
        // One too big for an earlier, lower limit gets another go.
        final tooBig = known != null && known.localOnly && known.size > maxSealedBytes;
        if (known != null && (known.uploaded || tooBig)) continue;
        if (stopped != null) {
          waiting++;
          continue;
        }

        final Uint8List bytes;
        try {
          bytes = await local.read(a);
        } on Object catch (e) {
          debugPrint('photo ${a.id} unreadable here: $e');
          continue;
        }
        if (bytes.length > maxPhotoBytes) {
          final record = PhotoRecord(
            id: a.id,
            itemId: m.id,
            key: known?.key ?? VaultCrypto.newKey(),
            mimeType: a.mimeType,
            size: bytes.length + VaultCrypto.overhead,
            localOnly: true,
          );
          await ledger.put(uid, record);
          records[a.id] = record;
          tooLarge++;
          continue;
        }

        final size = bytes.length + VaultCrypto.overhead;
        // The server's count also has photos other phones sent that haven't
        // reached this one. Photos removed here still count there until this
        // pass deletes them ([collect]), so they're taken off. Asked once,
        // and only when there's a photo to send.
        if (!askedServer) {
          askedServer = true;
          final counted = await _serverUsage(uid);
          if (counted != null) {
            used = max(used, counted.bytes - _leaving(records, items));
            quota = counted.room(quotaBytes);
          }
        }
        if (used + size > quota) {
          overQuota++;
          continue;
        }
        // The key is written down before the upload, so a retry after a crash
        // seals with the same key as anything that already got through.
        final record = known != null && !known.localOnly
            ? known
            : PhotoRecord(
                id: a.id,
                itemId: m.id,
                key: known?.key ?? VaultCrypto.newKey(),
                mimeType: a.mimeType,
                size: size,
              );
        if (record != known) await ledger.put(uid, record);
        final sealed = await VaultCrypto.sealPhoto(bytes, record.key, uid: uid, photoId: a.id);
        try {
          await _retry(() => server.put(uid, a.id, sealed));
        } on PhotoServerException catch (e) {
          // The rules refuse an upload past the quota the same way as an
          // expired sign-in; the server's count tells them apart.
          if (e.failure == PhotoFailure.denied) {
            final counted = await _serverUsage(uid);
            if (counted != null) quota = counted.room(quotaBytes);
            if (counted != null && counted.bytes + sealed.length > quota) {
              used = counted.bytes;
              overQuota++;
              continue;
            }
          }
          stopped = e.failure;
          waiting++;
          continue;
        }
        final done = record.copyWith(uploaded: true, size: sealed.length);
        await ledger.put(uid, done);
        records[a.id] = done;
        used += sealed.length;
        uploaded++;
      }
    }
    return PhotoResult(
      uploaded: uploaded,
      tooLarge: tooLarge,
      overQuota: overQuota,
      waiting: waiting,
      stopped: stopped,
    );
  }

  /// Fetches and opens photos other phones added, which [ItemSync] left as
  /// placeholders on this phone.
  ///
  /// With a [cache], photos the cache took off this phone stay in the
  /// account, and new ones download newest item first (people's photos before
  /// everything) while they fit in [cacheBytes]. Those that don't fit are
  /// left in the account and download when opened.
  Future<PhotoResult> download(String uid, List<Memory> items) async {
    final records = await ledger.entries(uid);
    var downloaded = 0, missing = 0, unreadable = 0, waiting = 0, inAccount = 0;
    PhotoFailure? stopped;

    final cache = this.cache;
    final rows = cache == null ? const <String, PhotoCacheEntry>{} : {for (final e in await cache.entries()) e.id: e};
    var used = 0;
    for (final m in items) {
      for (final a in m.attachments.where((a) => !a.isPending)) {
        if (rows[a.id] case final row? when row.place == PhotoPlace.local) used += row.bytes;
      }
    }
    final order = [...items]
      ..sort((x, y) {
        if (x.isProfile != y.isProfile) return x.isProfile ? -1 : 1;
        return y.updatedAt.compareTo(x.updatedAt);
      });

    for (final m in order) {
      for (final a in m.attachments.where((a) => a.isPending)) {
        if (rows[a.id]?.place == PhotoPlace.cloud) {
          inAccount++; // Left in the account by the cache: downloads when opened.
          continue;
        }
        final record = records[a.id];
        if (record == null) {
          missing++;
          continue;
        }
        if (record.size > maxSealedBytes) {
          // From a newer version with a higher limit. It stays in the account,
          // and opens from there once this version is updated.
          await cache?.markCloud(a.id, bytes: record.size);
          unreadable++;
          continue;
        }
        if (cache != null && !m.isProfile && used + record.size > cacheBytes) {
          await cache.markCloud(a.id, bytes: record.size);
          inAccount++;
          continue;
        }
        if (stopped != null) {
          waiting++;
          continue;
        }
        final Uint8List? sealed;
        try {
          sealed = await _retry(() => server.get(uid, a.id, maxBytes: maxSealedBytes));
        } on PhotoServerException catch (e) {
          stopped = e.failure;
          waiting++;
          continue;
        }
        if (sealed == null) {
          // Not there (yet): the phone that added it may still be uploading.
          missing++;
          continue;
        }
        final Uint8List bytes;
        try {
          bytes = await VaultCrypto.openPhoto(sealed, record.key, uid: uid, photoId: a.id);
        } on SealError {
          unreadable++;
          continue;
        }
        await local.store(m.id, a, bytes);
        used += record.size;
        downloaded++;
      }
    }
    return PhotoResult(
      downloaded: downloaded,
      missing: missing,
      unreadable: unreadable,
      inAccount: inAccount,
      waiting: waiting,
      stopped: stopped,
    );
  }

  /// Photos the cache may take off this phone: safely in the account, that
  /// is uploaded, listed by their item, and not too big to back up. A photo
  /// waiting to upload, too big, or past the account's space never leaves.
  static Set<String> safeInAccount(Map<String, PhotoRecord> records) => {
    for (final r in records.values)
      if (r.uploaded && r.listed && !r.localOnly) r.id,
  };

  /// Brings back one photo that's only in the account, because it was opened:
  /// one download, saved on this phone ([PhotoLocal.store]) and counted as
  /// just opened. Two opens of one photo share a download, and at most
  /// [maxFetches] run at once.
  Future<PhotoFetch> fetchOne(String uid, String memoryId, Attachment a) {
    final running = _fetching[a.id];
    if (running != null) return running;
    final next = _inTurn(() async {
      final got = await fetchBytes(uid, a);
      final bytes = got.bytes;
      if (bytes == null) return got.result;
      await local.store(memoryId, a, bytes);
      return PhotoFetch.done;
    });
    _fetching[a.id] = next;
    return next.whenComplete(() => _fetching.remove(a.id));
  }

  /// One photo's bytes from the account, kept in memory only. [fetchOne]
  /// saves them on the phone.
  Future<({Uint8List? bytes, PhotoFetch result})> fetchBytes(String uid, Attachment a) async {
    final record = (await ledger.entries(uid))[a.id];
    if (record == null) return (bytes: null, result: PhotoFetch.missing);
    if (record.size > maxSealedBytes) return (bytes: null, result: PhotoFetch.unreadable);
    final Uint8List? sealed;
    try {
      sealed = await server.get(uid, a.id, maxBytes: maxSealedBytes);
    } on PhotoServerException catch (e) {
      return (
        bytes: null,
        result: switch (e.failure) {
          PhotoFailure.denied => PhotoFetch.denied,
          // Worth trying again later, like a lost connection.
          PhotoFailure.offline || PhotoFailure.full || PhotoFailure.other => PhotoFetch.offline,
        },
      );
    }
    if (sealed == null) return (bytes: null, result: PhotoFetch.missing);
    try {
      return (bytes: await VaultCrypto.openPhoto(sealed, record.key, uid: uid, photoId: a.id), result: PhotoFetch.done);
    } on SealError {
      return (bytes: null, result: PhotoFetch.unreadable);
    }
  }

  Future<T> _inTurn<T>(Future<T> Function() job) async {
    if (_fetchesRunning >= maxFetches) {
      final turn = Completer<void>();
      _fetchQueue.add(turn);
      await turn.future;
    }
    _fetchesRunning++;
    try {
      return await job();
    } finally {
      _fetchesRunning--;
      if (_fetchQueue.isNotEmpty) _fetchQueue.removeFirst().complete();
    }
  }

  /// Deletes photos from the server that no item names any more, here or
  /// there. [onServer] is every photo id the server's items name after the
  /// item sync ([SyncResult.serverPhotos]).
  Future<PhotoResult> collect(String uid, List<Memory> items, Set<String> onServer) async {
    final here = {for (final m in items) ...m.attachments.map((a) => a.id)};
    var deleted = 0, waiting = 0;
    PhotoFailure? stopped;
    for (final record in (await ledger.entries(uid)).values) {
      if (here.contains(record.id) || onServer.contains(record.id)) continue;
      if (record.uploaded) {
        if (stopped != null) {
          waiting++;
          continue;
        }
        try {
          await _retry(() => server.delete(uid, record.id));
        } on PhotoServerException catch (e) {
          stopped = e.failure;
          waiting++;
          continue;
        }
        deleted++;
      }
      await ledger.forget(uid, record.id);
    }
    return PhotoResult(deleted: deleted, waiting: waiting, stopped: stopped);
  }

  /// Space the server holds for this account's photos: every uploaded photo a
  /// local item still names. Photos only other phones have are counted once
  /// they arrive here.
  static int _used(Map<String, PhotoRecord> records, List<Memory> items) {
    final here = {for (final m in items) ...m.attachments.map((a) => a.id)};
    return records.values.where((r) => r.uploaded && here.contains(r.id)).fold(0, (n, r) => n + r.size);
  }

  /// The server's count of this account's photo bytes, and its room; null when
  /// it can't be reached, and what the phone knows stands.
  Future<StorageUse?> _serverUsage(String uid) async {
    try {
      return await server.usage(uid);
    } on PhotoServerException catch (e) {
      debugPrint('photo storage count unavailable: ${e.failure.name}');
      return null;
    }
  }

  /// Photos on the server that no item here names any more: [collect]
  /// deletes them later in this pass.
  static int _leaving(Map<String, PhotoRecord> records, List<Memory> items) {
    final here = {for (final m in items) ...m.attachments.map((a) => a.id)};
    return records.values.where((r) => r.uploaded && !here.contains(r.id)).fold(0, (n, r) => n + r.size);
  }

  /// Tries again after a lost connection; anything else fails at once.
  Future<T> _retry<T>(Future<T> Function() job) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await job();
      } on PhotoServerException catch (e) {
        if (e.failure != PhotoFailure.offline || attempt >= retryWaits.length) rethrow;
        await _wait(retryWaits[attempt]);
      }
    }
  }
}

/// One photo as an item's sealed box names it.
@immutable
class PhotoRef {
  const PhotoRef({required this.id, required this.mimeType, required this.key, required this.size, this.name});

  final String id;
  final String mimeType;

  /// A PDF's own file name; null for photos. Sealed with the item, so the
  /// server never sees it. Phones from before PDFs leave it out.
  final String? name;

  /// The photo's own key, readable only inside the item's sealed box.
  final Uint8List key;

  /// Size of the sealed photo on the server, in bytes.
  final int size;

  /// The same file, named [name] when this one has no name of its own.
  PhotoRef named(String? name) =>
      this.name != null || name == null ? this : PhotoRef(id: id, mimeType: mimeType, key: key, size: size, name: name);

  /// What a device shows for this file until it has downloaded.
  Attachment get placeholder => Attachment(id: id, filePath: '', mimeType: mimeType, name: name);

  Map<String, Object> toJson() => {
    'id': id,
    'mimeType': mimeType,
    'key': base64Encode(key),
    'size': size,
    'name': ?name,
  };

  /// Null for anything that isn't a well-formed entry. One over
  /// [PhotoSync.maxSealedBytes] is kept: a newer version with a higher limit
  /// made it, and leaving it out would delete the file from every phone the
  /// next time this one saves the item.
  static PhotoRef? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], mime = raw['mimeType'], key = raw['key'], size = raw['size'];
    if (id is! String || id.isEmpty || mime is! String || key is! String || size is! int) return null;
    final Uint8List bytes;
    try {
      bytes = base64Decode(key);
    } on FormatException {
      return null;
    }
    if (bytes.length != VaultCrypto.keyLength || size <= VaultCrypto.overhead) return null;
    final name = raw['name'];
    return PhotoRef(
      id: id,
      mimeType: mime,
      key: bytes,
      size: size,
      name: name is String ? Attachment.cleanName(name) : null,
    );
  }
}

/// What this phone knows about one photo of the signed-in account.
@immutable
class PhotoRecord {
  const PhotoRecord({
    required this.id,
    required this.itemId,
    required this.key,
    required this.mimeType,
    required this.size,
    this.uploaded = false,
    this.listed = false,
    this.localOnly = false,
  });

  final String id;
  final String itemId;
  final Uint8List key;
  final String mimeType;

  /// Size of the sealed photo, in bytes.
  final int size;

  /// The sealed photo is on the server.
  final bool uploaded;

  /// The item's copy this phone last agreed with the server names this photo.
  /// It's what tells a photo removed on another phone from one just added here.
  final bool listed;

  /// Too big to back up; it stays on this phone only.
  final bool localOnly;

  PhotoRef get ref => PhotoRef(id: id, mimeType: mimeType, key: key, size: size);

  PhotoRecord copyWith({String? itemId, int? size, bool? uploaded, bool? listed}) => PhotoRecord(
    id: id,
    itemId: itemId ?? this.itemId,
    key: key,
    mimeType: mimeType,
    size: size ?? this.size,
    uploaded: uploaded ?? this.uploaded,
    listed: listed ?? this.listed,
    localOnly: localOnly,
  );
}

/// This phone's record of each photo's key and state, per account.
abstract interface class PhotoLedger {
  Future<Map<String, PhotoRecord>> entries(String uid);
  Future<void> put(String uid, PhotoRecord record);
  Future<void> forget(String uid, String photoId);
}

/// This phone's photo files.
abstract interface class PhotoLocal {
  /// A photo's bytes, decrypted from this phone's store.
  Future<Uint8List> read(Attachment attachment);

  /// Saves a downloaded photo into this phone's store and points the
  /// placeholder [attachment] of item [itemId] at it.
  Future<void> store(String itemId, Attachment attachment, Uint8List bytes);
}

/// How bringing back one opened photo went.
enum PhotoFetch {
  /// On the phone again.
  done,

  /// No connection: it stays in the account; opening it again retries.
  offline,

  /// The account refused (an expired sign-in).
  denied,

  /// The server doesn't have it.
  missing,

  /// It didn't open with the key its item gave.
  unreadable,
}

/// How one transfer step went.
class PhotoResult {
  const PhotoResult({
    this.uploaded = 0,
    this.downloaded = 0,
    this.deleted = 0,
    this.tooLarge = 0,
    this.overQuota = 0,
    this.missing = 0,
    this.unreadable = 0,
    this.inAccount = 0,
    this.waiting = 0,
    this.stopped,
  });

  final int uploaded;
  final int downloaded;
  final int deleted;

  /// Photos over [PhotoSync.maxPhotoBytes]; they stay on this phone.
  final int tooLarge;

  /// Photos that didn't fit in the account's photo space.
  final int overQuota;

  /// Photos an item names that the server doesn't have (yet).
  final int missing;

  /// Photos that didn't open with the key their item gave.
  final int unreadable;

  /// Photos left in the account, not downloaded: the photo cache took them
  /// off this phone, or they didn't fit. They download when opened.
  final int inAccount;

  /// Transfers left for the next sync after [stopped].
  final int waiting;

  /// Why the step stopped early; null when it got through everything.
  final PhotoFailure? stopped;
}

/// Merges one item's photo list when this phone and the server disagree.
///
/// Photos never change, they're only added or removed, so a merge can keep
/// both sides' additions and both sides' removals. The ledger's `listed` flag
/// tells the two apart: a photo the last agreed copy named, missing from one
/// side, was removed there; one it didn't name was added on the other side.
abstract final class PhotoMerge {
  /// [remote] is the server copy's list, [local] this phone's photos (pending
  /// downloads included), [records] the ledger. Returns the list the server
  /// should hold and the photos this phone should keep, in order. Photos not
  /// yet uploaded, or too big to upload, stay here and aren't listed.
  static ({List<PhotoRef> listing, List<Attachment> local}) merge({
    required List<PhotoRef> remote,
    required List<Attachment> local,
    required Map<String, PhotoRecord> records,
  }) {
    final there = {for (final r in remote) r.id: r};
    final here = {for (final a in local) a.id};
    final listing = <PhotoRef>[];
    final kept = <Attachment>[];

    for (final a in local) {
      final record = records[a.id];
      final listable = record != null && record.uploaded && !record.localOnly;
      final theirs = there[a.id];
      if (theirs != null) {
        // A phone from before PDFs drops the name when it saves the item.
        listing.add(theirs.named(a.name));
        kept.add(a.name == null ? a.withName(theirs.name) : a);
      } else if (!listable) {
        kept.add(a); // Not uploaded yet, or too big: stays here, unlisted.
      } else if (!record.listed) {
        listing.add(record.ref.named(a.name)); // Added here.
        kept.add(a);
      }
      // Otherwise the agreed copy named it and the server's doesn't: removed
      // on another phone, so it goes here too.
    }
    for (final r in remote) {
      if (here.contains(r.id)) continue;
      if (records[r.id]?.listed ?? false) continue; // Removed here.
      listing.add(r); // Added on another phone: a placeholder until it arrives.
      kept.add(r.placeholder);
    }
    return (listing: listing, local: kept);
  }

  /// The photos this phone can list for an item the server doesn't have (or
  /// only as a tombstone): every uploaded one.
  static List<PhotoRef> listable(List<Attachment> local, Map<String, PhotoRecord> records) => [
    for (final a in local)
      if (records[a.id] case final r? when r.uploaded && !r.localOnly) r.ref.named(a.name),
  ];
}
