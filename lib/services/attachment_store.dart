import 'dart:async';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../data/photo_cache.dart';
import '../models/memory.dart';
import 'picked_files.dart';
import 'secure_keys.dart';

/// Photos and PDFs are stored AES-256-GCM encrypted inside the app sandbox
/// and only ever decrypted into memory for display. Everything here called a
/// photo is either.
///
/// Each photo is `vault_media/<id>.vault` and the database keeps only that
/// file name. iOS gives the app a new folder on every install or update, so
/// a full path saved before an update no longer leads anywhere; the file
/// itself moves with the app and is always found by name.
///
/// Photos on the phone are capped ([PhotoCachePolicy.cacheBytes]): once a
/// signed-in phone holds more, [trim] takes the least recently opened photos
/// that are safely in the account off the phone, and sync brings one back
/// when it's opened (PhotoSync.fetchOne). [cache] keeps each photo's size,
/// when it was last opened and where it is.
class AttachmentStore {
  AttachmentStore._();

  static final _algo = AesGcm.with256bits();
  static SecretKey? _key;

  /// Decrypted files kept in memory, least recently used first.
  static final Map<String, Uint8List> _cache = {};
  static int _cachedBytes = 0;

  /// Most decrypted bytes kept at once. Photos are a few hundred KB, but a
  /// PDF can be 10 MB, so a count alone would let a handful fill the memory.
  @visibleForTesting
  static int maxCachedBytes = 32 * 1024 * 1024;
  static const _maxCached = 24;

  @visibleForTesting
  static int get cachedBytes => _cachedBytes;

  static void _remember(String name, Uint8List bytes) {
    _drop(name);
    if (bytes.length > maxCachedBytes) return;
    while (_cache.isNotEmpty && (_cache.length >= _maxCached || _cachedBytes + bytes.length > maxCachedBytes)) {
      _drop(_cache.keys.first);
    }
    _cache[name] = bytes;
    _cachedBytes += bytes.length;
  }

  static void _drop(String name) => _cachedBytes -= _cache.remove(name)?.length ?? 0;

  static void _dropAll() {
    _cache.clear();
    _cachedBytes = 0;
  }

  /// Each photo's size, when it was last opened, and whether it's on this
  /// phone or only in the account. Tests swap in a [MemoryPhotoCache].
  static PhotoCache cache = const DbPhotoCache();

  /// Photos shown since the last write to [cache], with when. Written at most
  /// once a minute ([flushOpened]) and when the app goes to the background,
  /// never on every frame.
  static final Map<String, DateTime> _opened = {};
  static DateTime? _lastFlush;
  static const _flushEvery = Duration(minutes: 1);

  static Future<SecretKey> _secret() async => _key ??= SecretKey(await SecureKeys.mediaKey());

  /// Files from this size are encrypted and decrypted off the main isolate: a
  /// 10 MB PDF takes a couple of seconds, which would freeze the screen.
  static const _inBackground = 1024 * 1024;

  static Future<Uint8List> _seal(Uint8List bytes) async {
    final key = await _secret();
    if (bytes.length < _inBackground) return _sealWith((bytes, key));
    return compute(_sealWith, (bytes, SecretKeyData(await key.extractBytes())));
  }

  static Future<Uint8List> _open(Uint8List sealed) async {
    final key = await _secret();
    if (sealed.length < _inBackground) return _openWith((sealed, key));
    return compute(_openWith, (sealed, SecretKeyData(await key.extractBytes())));
  }

  /// Encrypts and decrypts something small with the photos' key, for a file
  /// kept elsewhere (draft_store.dart).
  static Future<Uint8List> seal(Uint8List bytes) => _seal(bytes);
  static Future<Uint8List> unseal(Uint8List sealed) => _open(sealed);

  static Future<Uint8List> _sealWith((Uint8List, SecretKey) job) async =>
      (await _algo.encrypt(job.$1, secretKey: job.$2)).concatenation();

  static Future<Uint8List> _openWith((Uint8List, SecretKey) job) async {
    final box = SecretBox.fromConcatenation(
      job.$1,
      nonceLength: _algo.nonceLength,
      macLength: _algo.macAlgorithm.macLength,
    );
    return Uint8List.fromList(await _algo.decrypt(box, secretKey: job.$2));
  }

  /// Where the app keeps its private files. Swapped in tests.
  @visibleForTesting
  static Future<Directory> Function() supportDirectory = getApplicationSupportDirectory;

  /// Uses [key] instead of the one in the keychain. For tests.
  @visibleForTesting
  static void useKeyForTesting(SecretKey? key) {
    _key = key;
    _dropAll();
    _opened.clear();
    _lastFlush = null;
  }

  /// The cache's bookkeeping never stops a photo being saved or shown: a
  /// missing row is filled in by the next [trim].
  static Future<void> _note(Future<void> Function() write) async {
    try {
      await write();
    } on Object catch (e) {
      debugPrint('photo cache note skipped: $e');
    }
  }

  static Future<Directory> _dir() async {
    final base = await supportDirectory();
    final dir = Directory(p.join(base.path, 'vault_media'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// The name stored for a photo: just its file, never a full path.
  static String storedName(String id) => '$id.vault';

  /// The photo's file in this install's media folder. [stored] may be an
  /// old full path from before an app update; only its file name counts.
  static Future<File> fileOf(String stored) async => File(p.join((await _dir()).path, p.basename(stored)));

  /// [a] with its file, once that has reached this phone; null until then. For
  /// a page that still holds the item from before a sync brought the file.
  static Future<Attachment?> arrived(Attachment a) async {
    final stored = storedName(a.id);
    if (!await (await fileOf(stored)).exists()) return null;
    return Attachment(id: a.id, filePath: stored, mimeType: a.mimeType, name: a.name);
  }

  /// Encrypts [source] into the vault and deletes the plaintext original, even
  /// when that fails.
  static Future<Attachment> importFile(File source, {String mimeType = 'image/jpeg', String? name}) async {
    try {
      final bytes = await source.readAsBytes();
      final sealed = await _seal(bytes);
      final id = const Uuid().v4();
      final out = await fileOf(storedName(id));
      await out.writeAsBytes(sealed, flush: true);
      _remember(storedName(id), bytes);
      await _note(() => cache.put(id, sealed.length));
      return Attachment(id: id, filePath: storedName(id), mimeType: mimeType, name: name);
    } finally {
      await PickedFiles.discard(source);
    }
  }

  /// Encrypts in-memory bytes. A photo synced from another phone keeps its
  /// [id], which names it on every phone.
  static Future<Attachment> importBytes(
    Uint8List bytes, {
    String mimeType = 'image/jpeg',
    String? id,
    String? name,
  }) async {
    final sealed = await _seal(bytes);
    id ??= const Uuid().v4();
    final out = await fileOf(storedName(id));
    await out.writeAsBytes(sealed, flush: true);
    final photoId = id;
    await _note(() => cache.put(photoId, sealed.length));
    return Attachment(id: id, filePath: storedName(id), mimeType: mimeType, name: name);
  }

  /// The photo's bytes. [opened]: it's being shown to the person, which keeps
  /// it on the phone longer. An upload or anything else reading it leaves
  /// that alone, or an upload would make every photo look just opened.
  static Future<Uint8List> read(Attachment a, {bool opened = false}) async {
    if (a.isPending) throw StateError('Photo ${a.id} hasn’t arrived on this phone yet');
    if (opened) _markOpened(a.id);
    final name = p.basename(a.filePath);
    final cached = _cache[name];
    if (cached != null) {
      _remember(name, cached); // Now the most recently used.
      return cached;
    }
    final data = await (await fileOf(name)).readAsBytes();
    final clear = await _open(data);
    _remember(name, clear);
    return clear;
  }

  /// The photo is gone for good: removed from its item, or the item deleted.
  static Future<void> remove(Attachment a) async {
    _opened.remove(a.id);
    await _note(() => cache.forget(a.id));
    if (a.isPending) return;
    final name = p.basename(a.filePath);
    _drop(name);
    final f = await fileOf(name);
    if (await f.exists()) await f.delete();
  }

  static void _markOpened(String id) {
    _opened[id] = DateTime.now().toUtc();
    final last = _lastFlush;
    if (last == null || DateTime.now().difference(last) >= _flushEvery) unawaited(flushOpened());
  }

  /// Writes when photos were last opened. Runs at most once a minute while
  /// photos are shown, before each [trim], and when the app is paused.
  static Future<void> flushOpened() async {
    _lastFlush = DateTime.now();
    if (_opened.isEmpty) return;
    final batch = Map<String, DateTime>.of(_opened);
    _opened.clear();
    await _note(() => cache.touch(batch));
  }

  /// Whether the photo is only in the account: the cache took it off this
  /// phone, or it didn't fit when it first synced. It downloads when opened.
  static Future<bool> isInAccount(String id) async {
    try {
      return await cache.isCloud(id);
    } on Object catch (e) {
      debugPrint('photo cache unreadable: $e');
      return false;
    }
  }

  /// Takes photos off this phone, least recently opened first, until the
  /// photos left take no more than [maxBytes]. Returns the ones taken off.
  ///
  /// [onPhone] is every photo with a file here, by id. Only photos in
  /// [safeIds] (uploaded, listed by their item, not too big to back up) can
  /// go; never one in [pinnedIds] (people's photos) or one opened in the last
  /// [PhotoCachePolicy.recentlyOpened]. [detach] points the photo's item at
  /// no file, before the file goes; false means the item no longer has it,
  /// and it stays. [named] is every photo any item names: rows for others
  /// are forgotten.
  static Future<List<Attachment>> trim({
    required int maxBytes,
    required Map<String, Attachment> onPhone,
    required Set<String> safeIds,
    required Set<String> pinnedIds,
    required Future<bool> Function(Attachment a) detach,
    Set<String>? named,
    DateTime? now,
  }) async {
    now ??= DateTime.now().toUtc();
    await flushOpened();
    final rows = {for (final e in await cache.entries()) e.id: e};
    if (named != null) {
      for (final id in rows.keys.where((id) => !named.contains(id)).toList()) {
        await cache.forget(id);
        rows.remove(id);
      }
    }
    // Photos the cache has no row for (saved before v11, or a note that was
    // skipped) are counted from their files, as opened now.
    final sizes = <String, int>{};
    final opened = <String, DateTime>{};
    for (final a in onPhone.values) {
      final row = rows[a.id];
      if (row != null && row.place == PhotoPlace.local) {
        sizes[a.id] = row.bytes;
        opened[a.id] = row.lastOpened;
        continue;
      }
      final f = await fileOf(a.filePath);
      if (!await f.exists()) continue;
      final bytes = await f.length();
      await cache.put(a.id, bytes, opened: now);
      sizes[a.id] = bytes;
      opened[a.id] = now;
    }
    final picked = PhotoCachePolicy.pick(
      sizes: sizes,
      opened: opened,
      maxBytes: maxBytes,
      safeIds: safeIds,
      pinnedIds: pinnedIds,
      now: now,
    );
    final gone = <Attachment>[];
    for (final id in picked) {
      final a = onPhone[id]!;
      // Marked first, so a sync running meanwhile never downloads it again.
      await cache.markCloud(id);
      if (!await detach(a)) {
        await cache.put(id, sizes[id]!, opened: opened[id]);
        continue;
      }
      await _evictFile(a);
      gone.add(a);
    }
    return gone;
  }

  /// Takes one photo's file off this phone. Its item must already point at
  /// no file ([trim] does both); the row says it's in the account.
  static Future<void> evict(Attachment a) async {
    await cache.markCloud(a.id);
    await _evictFile(a);
  }

  static Future<void> _evictFile(Attachment a) async {
    if (a.isPending) return;
    final name = p.basename(a.filePath);
    _drop(name);
    _opened.remove(a.id);
    final f = await fileOf(name);
    if (await f.exists()) await f.delete();
  }

  static void clearCache() => _dropAll();

  static Future<void> wipe() async {
    _dropAll();
    _opened.clear();
    _lastFlush = null;
    _key = null;
    final dir = await _dir();
    if (await dir.exists()) await dir.delete(recursive: true);
    await PickedFiles.clear(all: true);
  }
}
