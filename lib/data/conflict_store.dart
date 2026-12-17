import 'package:sqflite_sqlcipher/sqflite.dart';

import '../services/item_sync.dart';
import 'vault_database.dart';

/// Conflict marks in the phone's encrypted database (`sync_conflicts`, schema
/// v6). A mark belongs to the item, not the account: it's part of the item's
/// content, sealed with it on the server.
class ConflictStore {
  const ConflictStore();

  Future<Database> get _db => VaultDatabase.instance;

  /// Marks on items that are still in the vault (archived ones included).
  Future<Map<String, ConflictMark>> all() async {
    final rows = await (await _db).rawQuery('''
      SELECT c.memory_id, c.original_id, c.made_at FROM sync_conflicts c
      JOIN memories m ON m.id = c.memory_id WHERE m.deleted_at IS NULL''');
    return {
      for (final r in rows)
        r['memory_id'] as String: ConflictMark(
          originalId: r['original_id'] as String,
          madeAt: DateTime.parse(r['made_at'] as String),
        ),
    };
  }

  /// Sets each item's mark, or clears it for null.
  Future<void> setAll(Map<String, ConflictMark?> marks) async {
    if (marks.isEmpty) return;
    await (await _db).transaction((txn) => writeMarks(txn, marks));
  }

  /// [setAll] inside a transaction the caller already holds.
  static Future<void> writeMarks(DatabaseExecutor db, Map<String, ConflictMark?> marks) async {
    for (final e in marks.entries) {
      final mark = e.value;
      if (mark == null) {
        await db.delete('sync_conflicts', where: 'memory_id = ?', whereArgs: [e.key]);
      } else {
        await db.insert('sync_conflicts', {
          'memory_id': e.key,
          'original_id': mark.originalId,
          'made_at': mark.madeAt.toUtc().toIso8601String(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    }
  }
}
