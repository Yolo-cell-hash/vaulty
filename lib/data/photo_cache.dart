import 'package:flutter/foundation.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import 'vault_database.dart';

/// Where one photo is, as the photo cache sees it.
enum PhotoPlace {
  /// The encrypted file is on this phone.
  local,

  /// Only in the account: the cache took it off this phone, or it never
  /// came down because it didn't fit. It downloads again when opened.
  cloud,
}

/// One photo the cache knows about.
@immutable
class PhotoCacheEntry {
  const PhotoCacheEntry({required this.id, required this.bytes, required this.lastOpened, required this.place});

  final String id;

  /// Size of the encrypted file on this phone (the expected size, for a
  /// photo that is only in the account).
  final int bytes;

  /// When the photo was last shown to the person, in UTC.
  final DateTime lastOpened;

  final PhotoPlace place;
}

/// The photo cache's own record of each photo: its size, when it was last
/// opened, and whether it's on this phone or only in the account (schema
/// v11, `photo_cache`).
///
/// A separate table keyed by photo id, not columns on `memory_attachments`:
/// saving an item rewrites its attachment rows on every edit and every synced
/// change, which would lose these.
abstract interface class PhotoCache {
  /// The photo's file is on this phone. [opened] defaults to now.
  Future<void> put(String id, int bytes, {DateTime? opened});

  /// The photos in [opened] were shown to the person at those times.
  Future<void> touch(Map<String, DateTime> opened);

  /// The photo's file left this phone; it's only in the account now.
  /// [bytes] records its expected size when the cache has no row for it.
  Future<void> markCloud(String id, {int? bytes});

  /// Every row, local and cloud.
  Future<List<PhotoCacheEntry>> entries();

  /// Whether the photo is only in the account.
  Future<bool> isCloud(String id);

  /// The photo is gone for good (removed from its item, or deleted).
  Future<void> forget(String id);
}

/// [PhotoCache] in the phone's encrypted database.
class DbPhotoCache implements PhotoCache {
  const DbPhotoCache();

  Future<Database> get _db => VaultDatabase.instance;

  static String _when(DateTime t) => t.toUtc().toIso8601String();

  @override
  Future<void> put(String id, int bytes, {DateTime? opened}) async {
    await (await _db).insert('photo_cache', {
      'photo_id': id,
      'bytes': bytes,
      'last_opened': _when(opened ?? DateTime.now()),
      'state': PhotoPlace.local.name,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
  Future<void> touch(Map<String, DateTime> opened) async {
    if (opened.isEmpty) return;
    final batch = (await _db).batch();
    opened.forEach((id, at) {
      batch.update('photo_cache', {'last_opened': _when(at)}, where: 'photo_id = ?', whereArgs: [id]);
    });
    await batch.commit(noResult: true);
  }

  @override
  Future<void> markCloud(String id, {int? bytes}) async {
    final db = await _db;
    final n = await db.update(
      'photo_cache',
      {'state': PhotoPlace.cloud.name, 'bytes': ?bytes},
      where: 'photo_id = ?',
      whereArgs: [id],
    );
    if (n == 0) {
      await db.insert('photo_cache', {
        'photo_id': id,
        'bytes': bytes ?? 0,
        'last_opened': _when(DateTime.fromMillisecondsSinceEpoch(0)),
        'state': PhotoPlace.cloud.name,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  @override
  Future<List<PhotoCacheEntry>> entries() async {
    final rows = await (await _db).query('photo_cache');
    return [
      for (final r in rows)
        PhotoCacheEntry(
          id: r['photo_id'] as String,
          bytes: r['bytes'] as int,
          lastOpened: DateTime.parse(r['last_opened'] as String).toUtc(),
          place: r['state'] == PhotoPlace.cloud.name ? PhotoPlace.cloud : PhotoPlace.local,
        ),
    ];
  }

  @override
  Future<bool> isCloud(String id) async {
    final rows = await (await _db).query(
      'photo_cache',
      columns: ['state'],
      where: 'photo_id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isNotEmpty && rows.single['state'] == PhotoPlace.cloud.name;
  }

  @override
  Future<void> forget(String id) async => (await _db).delete('photo_cache', where: 'photo_id = ?', whereArgs: [id]);
}

/// [PhotoCache] in memory, for tests and builds without the database.
class MemoryPhotoCache implements PhotoCache {
  final rows = <String, PhotoCacheEntry>{};

  @override
  Future<void> put(String id, int bytes, {DateTime? opened}) async => rows[id] = PhotoCacheEntry(
    id: id,
    bytes: bytes,
    lastOpened: (opened ?? DateTime.now()).toUtc(),
    place: PhotoPlace.local,
  );

  @override
  Future<void> touch(Map<String, DateTime> opened) async {
    opened.forEach((id, at) {
      final r = rows[id];
      if (r != null) rows[id] = PhotoCacheEntry(id: id, bytes: r.bytes, lastOpened: at.toUtc(), place: r.place);
    });
  }

  @override
  Future<void> markCloud(String id, {int? bytes}) async {
    final r = rows[id];
    rows[id] = PhotoCacheEntry(
      id: id,
      bytes: bytes ?? r?.bytes ?? 0,
      lastOpened: r?.lastOpened ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      place: PhotoPlace.cloud,
    );
  }

  @override
  Future<List<PhotoCacheEntry>> entries() async => rows.values.toList();

  @override
  Future<bool> isCloud(String id) async => rows[id]?.place == PhotoPlace.cloud;

  @override
  Future<void> forget(String id) async => rows.remove(id);
}

/// Which photos leave the phone, and how much room photos get on it.
abstract final class PhotoCachePolicy {
  /// Room for photos on a phone: about 150 MB of encrypted files.
  static const defaultCacheBytes = 150 * 1024 * 1024;

  /// A photo opened this recently stays: it may still be on screen.
  static const recentlyOpened = Duration(minutes: 10);

  /// The cap in use. Debug builds take `--dart-define=PHOTO_CACHE_MB=<n>`, so
  /// the cache can be tried on an emulator with a few photos; release builds
  /// always use [defaultCacheBytes].
  static int get cacheBytes {
    const mb = int.fromEnvironment('PHOTO_CACHE_MB');
    if (kDebugMode && mb > 0) return mb * 1024 * 1024;
    return defaultCacheBytes;
  }

  /// The photos to take off the phone, in order, so that the ones left take
  /// at most [maxBytes]. [sizes] and [opened] cover every photo on the phone.
  /// Only photos in [safeIds] (safely in the account) can go, never one in
  /// [pinnedIds], and never one opened within [recentlyOpened] of [now].
  /// Least recently opened first.
  static List<String> pick({
    required Map<String, int> sizes,
    required Map<String, DateTime> opened,
    required int maxBytes,
    required Set<String> safeIds,
    required Set<String> pinnedIds,
    required DateTime now,
  }) {
    var total = sizes.values.fold(0, (n, b) => n + b);
    if (total <= maxBytes) return const [];
    final cutoff = now.subtract(recentlyOpened);
    final candidates =
        sizes.keys
            .where((id) => safeIds.contains(id) && !pinnedIds.contains(id))
            .where((id) => opened[id]?.isBefore(cutoff) ?? false)
            .toList()
          ..sort((a, b) {
            final byTime = opened[a]!.compareTo(opened[b]!);
            return byTime != 0 ? byTime : a.compareTo(b);
          });
    final out = <String>[];
    for (final id in candidates) {
      if (total <= maxBytes) break;
      out.add(id);
      total -= sizes[id]!;
    }
    return out;
  }
}
