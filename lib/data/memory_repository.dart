import 'package:sqflite_sqlcipher/sqflite.dart';

import '../models/memory.dart';
import '../services/item_sync.dart' show ConflictMark;
import 'conflict_store.dart';
import 'vault_database.dart';

class MemoryRepository {
  const MemoryRepository();

  Future<Database> get _db => VaultDatabase.instance;

  // ---------------------------------------------------------------- reads --

  Future<List<Memory>> loadAll({bool archived = false}) async {
    final db = await _db;
    final rows = await db.query(
      'memories',
      where: 'is_archived = ? AND deleted_at IS NULL',
      whereArgs: [archived ? 1 : 0],
      orderBy: 'updated_at DESC',
    );
    if (rows.isEmpty) return [];

    final metaRows = await db.query('memory_metadata', orderBy: 'position ASC');
    final attRows = await db.query('memory_attachments');
    final meta = <String, List<MetaEntry>>{};
    for (final r in metaRows) {
      (meta[r['memory_id'] as String] ??= []).add(
        MetaEntry(id: r['id'] as String, key: r['meta_key'] as String, value: r['meta_value'] as String),
      );
    }
    final tagRows = await db.rawQuery(
      'SELECT mt.memory_id, t.id, t.name, t.kind, t.emoji FROM memory_tags mt '
      'JOIN tags t ON t.id = mt.tag_id ORDER BY t.kind DESC, t.name COLLATE NOCASE',
    );
    final tags = <String, List<Tag>>{};
    for (final r in tagRows) {
      (tags[r['memory_id'] as String] ??= []).add(_tagFromRow(r));
    }
    final atts = <String, List<Attachment>>{};
    for (final r in attRows) {
      (atts[r['memory_id'] as String] ??= []).add(_attachmentFromRow(r));
    }
    return rows
        .map((r) => _fromRow(r, meta[r['id']] ?? const [], atts[r['id']] ?? const [], tags[r['id']] ?? const []))
        .toList();
  }

  Future<List<Reminder>> remindersFor(String memoryId) async {
    final db = await _db;
    final rows = await db.query(
      'memory_reminders',
      where: 'memory_id = ?',
      whereArgs: [memoryId],
      orderBy: 'scheduled_for ASC',
    );
    return rows
        .map(
          (r) => Reminder(
            id: r['id'] as String,
            memoryId: r['memory_id'] as String,
            notificationId: r['notification_id'] as String,
            scheduledFor: DateTime.parse(r['scheduled_for'] as String).toLocal(),
            offsetDays: r['offset_days'] as int,
          ),
        )
        .toList();
  }

  // --------------------------------------------------------------- writes --

  /// [clearConflict] drops the item's conflict mark in the same transaction,
  /// so a resolved copy never loses its mark without its new edit time.
  Future<void> save(Memory m, {bool clearConflict = false}) async {
    final db = await _db;
    await db.transaction((txn) async {
      await _write(txn, m);
      if (clearConflict) await ConflictStore.writeMarks(txn, {m.id: null});
    });
  }

  /// Changes from sync, in one transaction: a conflict copy and the server
  /// version that replaces its original land together or not at all, so the
  /// phone's edit is never lost between the two.
  Future<void> applySynced({
    required List<Memory> saves,
    required List<String> deletes,
    Map<String, ConflictMark?> marks = const {},
  }) async {
    final db = await _db;
    await db.transaction((txn) async {
      for (final m in saves) {
        await _write(txn, m);
      }
      for (final id in deletes) {
        await txn.delete('memories', where: 'id = ?', whereArgs: [id]);
      }
      await ConflictStore.writeMarks(txn, marks);
    });
  }

  Future<void> _write(Transaction txn, Memory m) async {
    await txn.rawInsert(
      '''
        INSERT INTO memories (id, title, raw_content, category, is_sensitive, expiry_date, recurrence,
          reminder_offsets, reminder_minutes, remind, is_archived, is_profile, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          title = excluded.title,
          raw_content = excluded.raw_content,
          category = excluded.category,
          is_sensitive = excluded.is_sensitive,
          expiry_date = excluded.expiry_date,
          recurrence = excluded.recurrence,
          reminder_offsets = excluded.reminder_offsets,
          reminder_minutes = excluded.reminder_minutes,
          remind = excluded.remind,
          is_archived = excluded.is_archived,
          is_profile = excluded.is_profile,
          deleted_at = NULL,
          updated_at = excluded.updated_at''',
      [
        m.id,
        m.title,
        m.rawContent,
        m.category.dbValue,
        m.isSensitive ? 1 : 0,
        _dateToDb(m.expiryDate),
        m.recurrence.dbValue,
        m.reminderOffsets?.join(','),
        m.reminderMinutes,
        m.remind ? 1 : 0,
        m.isArchived ? 1 : 0,
        m.isProfile ? 1 : 0,
        _stamp(m.createdAt),
        _stamp(m.updatedAt),
      ],
    );

    await txn.delete('memory_metadata', where: 'memory_id = ?', whereArgs: [m.id]);
    for (var i = 0; i < m.metadata.length; i++) {
      final e = m.metadata[i];
      await txn.insert('memory_metadata', {
        'id': e.id,
        'memory_id': m.id,
        'meta_key': e.key,
        'meta_value': e.value,
        'position': i,
      });
    }

    await txn.delete('memory_attachments', where: 'memory_id = ?', whereArgs: [m.id]);
    for (final a in m.attachments) {
      await txn.insert('memory_attachments', {
        'id': a.id,
        'memory_id': m.id,
        'file_path': a.filePath,
        'mime_type': a.mimeType,
        'name': a.name,
      });
    }

    await txn.delete('memory_tags', where: 'memory_id = ?', whereArgs: [m.id]);
    for (final t in m.tags) {
      final tagId = await _resolveTag(txn, t);
      await txn.insert('memory_tags', {
        'memory_id': m.id,
        'tag_id': tagId,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }

    await _index(txn, m.id);
  }

  Future<void> setArchived(String id, bool archived, {DateTime? at}) async {
    final db = await _db;
    await db.update(
      'memories',
      {'is_archived': archived ? 1 : 0, 'updated_at': _stamp(at ?? DateTime.now())},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Hides a memory immediately; it can be restored until [finishDelete].
  Future<void> softDelete(String id) async {
    final db = await _db;
    await db.update('memories', {'deleted_at': _stamp(DateTime.now())}, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> undoDelete(String id) async {
    final db = await _db;
    await db.update('memories', {'deleted_at': null}, where: 'id = ?', whereArgs: [id]);
  }

  /// Permanently removes a soft-deleted memory (cascades to its rows).
  Future<void> finishDelete(String id) async {
    final db = await _db;
    await db.delete('memories', where: 'id = ? AND deleted_at IS NOT NULL', whereArgs: [id]);
  }

  Future<void> delete(String id) async {
    final db = await _db;
    await db.delete('memories', where: 'id = ?', whereArgs: [id]);
  }

  /// Deletes every memory (archived ones, people's profiles, groups and those
  /// still in their undo window included), every person and tag, and the
  /// conflict marks, in one transaction. The sync records stay, so sync sees
  /// each item it knew as deleted here and passes that on. Returns the photos
  /// the memories had, for the caller to remove from the phone.
  Future<List<Attachment>> deleteEverything() async {
    final db = await _db;
    return db.transaction((txn) async {
      final rows = await txn.query('memory_attachments');
      // Rows that point at a memory go with it (foreign keys cascade).
      await txn.delete('memories');
      await txn.delete('memory_tags');
      await txn.delete('tags');
      await txn.delete('sync_conflicts');
      return rows.map(_attachmentFromRow).toList();
    });
  }

  Future<void> replaceAllReminders(List<Reminder> reminders) async {
    final db = await _db;
    await db.transaction((txn) async {
      await txn.delete('memory_reminders');
      for (final r in reminders) {
        await txn.insert('memory_reminders', {
          'id': r.id,
          'memory_id': r.memoryId,
          'notification_id': r.notificationId,
          'scheduled_for': _stamp(r.scheduledFor),
          'offset_days': r.offsetDays,
        });
      }
    });
  }

  // ----------------------------------------------------------------- tags --

  /// All people and tags with how many live memories use each. A person's
  /// profile isn't a memory, so it isn't counted.
  Future<List<Tag>> loadTags() async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT t.id, t.name, t.kind, t.emoji,
        (SELECT COUNT(*) FROM memory_tags mt JOIN memories m ON m.id = mt.memory_id
          WHERE mt.tag_id = t.id AND m.is_archived = 0 AND m.deleted_at IS NULL AND m.is_profile = 0) AS uses
      FROM tags t ORDER BY uses DESC, t.name COLLATE NOCASE''');
    return rows.map(_tagFromRow).toList();
  }

  /// Renames / re-emojis a tag. Renaming onto an existing name merges the two.
  /// Returns the id of the surviving tag. Every memory that had the tag is
  /// marked as changed, so sync carries the new name to the other phones.
  ///
  /// With [confirmed], the person already said yes to what this does: merge
  /// into [mergeInto], or (with null) no merge at all. If the names changed
  /// since (sync, say), nothing is written and [MergeTargetChanged] is thrown.
  Future<String> updateTag(Tag tag, {DateTime? at, bool confirmed = false, String? mergeInto}) async {
    final db = await _db;
    return db.transaction((txn) async {
      final clash = await txn.query(
        'tags',
        where: 'kind = ? AND name = ? COLLATE NOCASE AND id != ?',
        whereArgs: [tag.kind.dbValue, tag.name.trim(), tag.id],
      );
      if (confirmed && (clash.isEmpty ? null : clash.first['id'] as String) != mergeInto) {
        throw const MergeTargetChanged();
      }
      final affected = await _memoriesWithTag(txn, tag.id);
      var survivor = tag.id;
      if (clash.isNotEmpty) {
        survivor = clash.first['id'] as String;
        await txn.rawInsert(
          'INSERT OR IGNORE INTO memory_tags (memory_id, tag_id) SELECT memory_id, ? FROM memory_tags WHERE tag_id = ?',
          [survivor, tag.id],
        );
        await txn.delete('tags', where: 'id = ?', whereArgs: [tag.id]);
      } else {
        await txn.update('tags', {'name': tag.name.trim(), 'emoji': tag.emoji}, where: 'id = ?', whereArgs: [tag.id]);
      }
      await _touch(txn, affected, at);
      for (final id in affected) {
        await _index(txn, id);
      }
      return survivor;
    });
  }

  /// Removes a tag from every memory. Those memories are marked as changed,
  /// so sync takes the tag off them on the other phones too.
  Future<void> deleteTag(String tagId, {DateTime? at}) async {
    final db = await _db;
    await db.transaction((txn) async {
      final affected = await _memoriesWithTag(txn, tagId);
      await txn.delete('tags', where: 'id = ?', whereArgs: [tagId]);
      await _touch(txn, affected, at);
      for (final id in affected) {
        await _index(txn, id);
      }
    });
  }

  /// Moves [ids]' edit time to [at] (now by default). Item sync uploads a
  /// memory when its edit time is newer than the one it last agreed on.
  Future<void> _touch(DatabaseExecutor txn, List<String> ids, DateTime? at) async {
    if (ids.isEmpty) return;
    final stamp = _stamp(at ?? DateTime.now());
    for (var i = 0; i < ids.length; i += 500) {
      final chunk = ids.sublist(i, (i + 500).clamp(0, ids.length));
      await txn.rawUpdate(
        'UPDATE memories SET updated_at = ? WHERE id IN (${List.filled(chunk.length, '?').join(',')})',
        [stamp, ...chunk],
      );
    }
  }

  Future<List<String>> _memoriesWithTag(DatabaseExecutor txn, String tagId) async {
    final rows = await txn.query('memory_tags', columns: ['memory_id'], where: 'tag_id = ?', whereArgs: [tagId]);
    return rows.map((r) => r['memory_id'] as String).toList();
  }

  /// Finds a tag with the same kind + name (case-insensitive) or creates it.
  ///
  /// A tag whose id is already here under another name was renamed on
  /// another phone (the memory carrying it is newer, or it wouldn't be
  /// saved), so the tag here takes the new name.
  Future<String> _resolveTag(DatabaseExecutor txn, Tag t) async {
    final name = t.name.trim();
    final existing = await txn.query(
      'tags',
      columns: ['id'],
      where: 'kind = ? AND name = ? COLLATE NOCASE',
      whereArgs: [t.kind.dbValue, name],
    );
    if (existing.isNotEmpty) return existing.first['id'] as String;
    final sameId = await txn.query('tags', columns: ['kind'], where: 'id = ?', whereArgs: [t.id]);
    if (sameId.isEmpty) {
      await txn.insert('tags', {'id': t.id, 'name': name, 'kind': t.kind.dbValue, 'emoji': t.emoji});
      return t.id;
    }
    if (sameId.first['kind'] == t.kind.dbValue) {
      await txn.update('tags', {'name': name, 'emoji': ?t.emoji}, where: 'id = ?', whereArgs: [t.id]);
      for (final id in await _memoriesWithTag(txn, t.id)) {
        await _index(txn, id);
      }
      return t.id;
    }
    // The id belongs to a tag of the other kind (not expected): keep both.
    final id = '${t.id}-${t.kind.dbValue.toLowerCase()}';
    await txn.insert('tags', {
      'id': id,
      'name': name,
      'kind': t.kind.dbValue,
      'emoji': t.emoji,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    return id;
  }

  /// Rebuilds the FTS row for one memory from what's in the database.
  Future<void> _index(DatabaseExecutor txn, String memoryId) async {
    if (!VaultDatabase.ftsAvailable) return;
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
      'title': row.first['title'],
      'raw_content': row.first['raw_content'],
      'metadata_searchable': [
        ...meta.map((e) => '${e['meta_key']} ${e['meta_value']}'),
        ...tags.map((t) => t['name']),
      ].join(' '),
    });
  }

  // --------------------------------------------------------------- search --

  /// Returns ids of matching, non-archived memories, best match first.
  Future<List<String>> search(String query) async {
    final terms = searchTerms(query);
    if (terms.isEmpty) return [];
    final db = await _db;

    if (VaultDatabase.ftsAvailable) {
      Future<List<String>> run(String joiner) async {
        final match = terms.map((t) => '"$t"*').join(joiner);
        final rows = await db.rawQuery(
          '''
          SELECT f.memory_id AS id FROM memories_fts f
          JOIN memories m ON m.id = f.memory_id
          WHERE memories_fts MATCH ? AND m.is_archived = 0 AND m.deleted_at IS NULL AND m.is_profile = 0
          ORDER BY bm25(memories_fts, 0.0, 10.0, 1.0, 4.0)
          LIMIT 50''',
          [match],
        );
        return rows.map((r) => r['id'] as String).toList();
      }

      try {
        final strict = await run(' AND ');
        if (strict.isNotEmpty || terms.length == 1) return strict;
        return await run(' OR ');
      } on DatabaseException {
        // Fall through to LIKE matching on malformed MATCH expressions.
      }
    }

    final like = terms
        .map(
          (_) => '''
      (m.title LIKE ? OR m.raw_content LIKE ? OR EXISTS (
        SELECT 1 FROM memory_metadata d WHERE d.memory_id = m.id
        AND (d.meta_key LIKE ? OR d.meta_value LIKE ?)))''',
        )
        .join(' AND ');
    final args = [for (final t in terms) ...List.filled(4, '%$t%')];
    final rows = await db.rawQuery(
      'SELECT m.id FROM memories m WHERE m.is_archived = 0 AND m.deleted_at IS NULL AND m.is_profile = 0 AND $like '
      'ORDER BY m.updated_at DESC LIMIT 50',
      args,
    );
    return rows.map((r) => r['id'] as String).toList();
  }

  static const _stopWords = {
    'what',
    'whats',
    'what\'s',
    'is',
    'are',
    'was',
    'the',
    'a',
    'an',
    'my',
    'our',
    'of',
    'for',
    'when',
    'does',
    'do',
    'did',
    'where',
    'which',
    'how',
    'to',
    'me',
    'i',
    'show',
    'find',
    'tell',
    'about',
    'please',
    'again',
    'it',
    'that',
    'this',
    'on',
    'in',
    'and',
    'or',
    'with',
    'from',
    'by',
    'at',
    'be',
    'can',
    'you',
    'your',
    'need',
    'know',
  };

  /// Turns a casual question ("What's Mom's shoe size?") into search terms.
  static List<String> searchTerms(String query) {
    final cleaned = query
        .toLowerCase()
        .replaceAll(RegExp(r"[’']s\b"), '')
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s#.-]', unicode: true), ' ');
    final terms = cleaned
        .split(RegExp(r'\s+'))
        .map((t) => t.replaceAll(RegExp(r'^[.#-]+|[.#-]+$'), ''))
        .where((t) => t.isNotEmpty && !_stopWords.contains(t))
        .map(
          (t) => switch (t) {
            'expire' || 'expires' || 'expiring' || 'expiration' || 'expiry' => 'exp',
            _ => t,
          },
        )
        .toSet()
        .toList();
    // FTS5 phrase tokens cannot contain double quotes.
    return terms.map((t) => t.replaceAll('"', '')).where((t) => t.isNotEmpty).toList();
  }

  // -------------------------------------------------------------- helpers --

  /// Points a photo at its file, once a photo synced from another phone has
  /// been downloaded. False when the item no longer has that photo.
  Future<bool> setAttachmentPath(String memoryId, String attachmentId, String filePath) async {
    final db = await _db;
    final n = await db.update(
      'memory_attachments',
      {'file_path': filePath},
      where: 'id = ? AND memory_id = ?',
      whereArgs: [attachmentId, memoryId],
    );
    return n > 0;
  }

  /// Points a photo at no file, when the photo cache took it off this phone.
  /// Only while it still points at [filePath]; false when the item lost the
  /// photo or it changed meanwhile.
  Future<bool> detachAttachment(String attachmentId, String filePath) async {
    final db = await _db;
    final n = await db.update(
      'memory_attachments',
      {'file_path': ''},
      where: 'id = ? AND file_path = ?',
      whereArgs: [attachmentId, filePath],
    );
    return n > 0;
  }

  static Attachment _attachmentFromRow(Map<String, Object?> r) => Attachment(
    id: r['id'] as String,
    filePath: r['file_path'] as String,
    mimeType: r['mime_type'] as String,
    name: r['name'] as String?,
  );

  Memory _fromRow(Map<String, Object?> r, List<MetaEntry> meta, List<Attachment> atts, List<Tag> tags) => Memory(
    id: r['id'] as String,
    title: r['title'] as String,
    rawContent: (r['raw_content'] as String?) ?? '',
    category: MemoryCategory.fromDb(r['category'] as String?),
    isSensitive: (r['is_sensitive'] as int) == 1,
    expiryDate: _dateFromDb(r['expiry_date'] as String?),
    recurrence: Recurrence.fromDb(r['recurrence'] as String?),
    reminderOffsets: _offsetsFromDb(r['reminder_offsets'] as String?),
    reminderMinutes: r['reminder_minutes'] as int?,
    remind: (r['remind'] as int? ?? 1) == 1,
    isArchived: (r['is_archived'] as int) == 1,
    isProfile: (r['is_profile'] as int? ?? 0) == 1,
    createdAt: DateTime.parse(r['created_at'] as String).toLocal(),
    updatedAt: DateTime.parse(r['updated_at'] as String).toLocal(),
    metadata: meta,
    attachments: atts,
    tags: tags,
  );

  static Tag _tagFromRow(Map<String, Object?> r) => Tag(
    id: r['id'] as String,
    name: r['name'] as String,
    kind: TagKind.fromDb(r['kind'] as String?),
    emoji: r['emoji'] as String?,
    uses: (r['uses'] as int?) ?? 0,
  );

  static List<int>? _offsetsFromDb(String? s) {
    if (s == null) return null;
    if (s.isEmpty) return const [];
    return s.split(',').map(int.tryParse).whereType<int>().toList();
  }

  static String _stamp(DateTime d) {
    final u = d.toUtc();
    return '${u.toIso8601String().split('.').first}Z';
  }

  /// Expiry is a calendar day; persist it as UTC midnight of that day.
  static String? _dateToDb(DateTime? d) {
    if (d == null) return null;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}T00:00:00Z';
  }

  static DateTime? _dateFromDb(String? s) {
    if (s == null || s.isEmpty) return null;
    final u = DateTime.tryParse(s)?.toUtc();
    return u == null ? null : DateTime(u.year, u.month, u.day);
  }
}

/// A rename the person confirmed would now merge with someone else, or no
/// longer merge, because the names changed in the meantime.
class MergeTargetChanged implements Exception {
  const MergeTargetChanged();

  @override
  String toString() => 'Someone was renamed meanwhile. Try again.';
}

/// Names as SQLite's NOCASE compares them: only A to Z fold, so "Éric" and
/// "éric" are different people, as the database treats them.
String nocaseKey(String name) => name.trim().replaceAllMapped(RegExp('[A-Z]'), (m) => m[0]!.toLowerCase());
