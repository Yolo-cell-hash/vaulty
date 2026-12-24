import 'package:sqflite_sqlcipher/sqflite.dart';

import '../models/memory.dart' show withoutHyphens;

/// Rewrites one memory's row in the search index from what's in the database.
Future<void> indexMemory(DatabaseExecutor txn, String memoryId) async {
  final row = await txn.query('memories', where: 'id = ?', whereArgs: [memoryId]);
  await txn.delete('memories_fts', where: 'memory_id = ?', whereArgs: [memoryId]);
  if (row.isEmpty) return;
  final meta = await txn.query('memory_metadata', where: 'memory_id = ?', whereArgs: [memoryId]);
  final tags = await txn.rawQuery(
    'SELECT t.name FROM memory_tags mt JOIN tags t ON t.id = mt.tag_id WHERE mt.memory_id = ?',
    [memoryId],
  );
  await txn.insert('memories_fts', {
    'memory_id': memoryId,
    'title': _withJoinedWords(row.first['title'] as String? ?? ''),
    'raw_content': _withJoinedWords(row.first['raw_content'] as String? ?? ''),
    'metadata_searchable': _withJoinedWords(
      [...meta.map((e) => '${e['meta_key']} ${e['meta_value']}'), ...tags.map((t) => t['name'])].join(' '),
    ),
  });
}

/// Indexes every memory again, when how they're indexed has changed.
Future<void> indexAllMemories(Database db) => db.transaction((txn) async {
  for (final r in await txn.query('memories', columns: ['id'])) {
    await indexMemory(txn, r['id'] as String);
  }
});

/// [text], and after it each hyphenated word as one: the index splits "Wi-Fi"
/// into "wi" and "fi", which "wifi" matches neither of (#86).
String _withJoinedWords(String text) {
  final words = {for (final w in text.split(RegExp(r'\s+'))) withoutHyphens(w)}
    ..removeAll(text.split(RegExp(r'\s+')))
    ..remove('');
  return words.isEmpty ? text : '$text ${words.join(' ')}';
}
