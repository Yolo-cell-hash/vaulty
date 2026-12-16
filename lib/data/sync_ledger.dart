import 'package:sqflite_sqlcipher/sqflite.dart';

import '../services/item_sync.dart';
import 'vault_database.dart';

/// The sync ledger in the phone's encrypted database (`sync_items`, schema v5).
class DbSyncLedger implements SyncLedger {
  const DbSyncLedger();

  Future<Database> get _db => VaultDatabase.instance;

  @override
  Future<Map<String, LedgerEntry>> entries(String uid) async {
    final rows = await (await _db).query('sync_items', where: 'account = ?', whereArgs: [uid]);
    return {
      for (final r in rows)
        r['memory_id'] as String: LedgerEntry(
          version: r['version'] as int,
          updated: DateTime.parse(r['updated_at'] as String),
        ),
    };
  }

  @override
  Future<void> record(String uid, String itemId, LedgerEntry? entry) async {
    final db = await _db;
    if (entry == null) {
      await db.delete('sync_items', where: 'account = ? AND memory_id = ?', whereArgs: [uid, itemId]);
    } else {
      await db.insert('sync_items', {
        'account': uid,
        'memory_id': itemId,
        'version': entry.version,
        'updated_at': entry.updated.toUtc().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  /// Every account's rows, when the vault on this phone is erased.
  Future<void> clear() async => (await _db).delete('sync_items');

  /// One account's rows, when it's signed out or deleted.
  Future<void> forget(String uid) async => (await _db).delete('sync_items', where: 'account = ?', whereArgs: [uid]);
}
