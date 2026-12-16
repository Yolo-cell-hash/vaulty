import 'dart:typed_data';

import 'package:sqflite_sqlcipher/sqflite.dart';

import '../services/photo_sync.dart';
import 'vault_database.dart';

/// The photo ledger in the phone's encrypted database (`sync_photos`, schema
/// v6). Each row holds a photo's own key, so it lives only in SQLCipher, like
/// the photos themselves.
class DbPhotoLedger implements PhotoLedger {
  const DbPhotoLedger();

  Future<Database> get _db => VaultDatabase.instance;

  @override
  Future<Map<String, PhotoRecord>> entries(String uid) async {
    final rows = await (await _db).query('sync_photos', where: 'account = ?', whereArgs: [uid]);
    return {
      for (final r in rows)
        r['photo_id'] as String: PhotoRecord(
          id: r['photo_id'] as String,
          itemId: r['memory_id'] as String,
          key: Uint8List.fromList(r['photo_key'] as List<int>),
          mimeType: r['mime_type'] as String,
          size: r['size'] as int,
          uploaded: r['uploaded'] == 1,
          listed: r['listed'] == 1,
          localOnly: r['local_only'] == 1,
        ),
    };
  }

  @override
  Future<void> put(String uid, PhotoRecord record) async {
    await (await _db).insert('sync_photos', {
      'account': uid,
      'photo_id': record.id,
      'memory_id': record.itemId,
      'photo_key': record.key,
      'mime_type': record.mimeType,
      'size': record.size,
      'uploaded': record.uploaded ? 1 : 0,
      'listed': record.listed ? 1 : 0,
      'local_only': record.localOnly ? 1 : 0,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
  Future<void> forget(String uid, String photoId) async =>
      (await _db).delete('sync_photos', where: 'account = ? AND photo_id = ?', whereArgs: [uid, photoId]);

  /// One account's rows, when it's deleted.
  Future<void> forgetAccount(String uid) async =>
      (await _db).delete('sync_photos', where: 'account = ?', whereArgs: [uid]);
}
