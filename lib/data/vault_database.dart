import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import '../services/attachment_store.dart';
import '../services/secure_keys.dart';
import 'search_index.dart';

/// SQLCipher (AES-256) database holding every memory, plus an FTS5 index.
class VaultDatabase {
  VaultDatabase._();

  static Database? _db;
  static Future<Database>? _opening;

  /// Whether the SQLCipher build on this device ships FTS5. Search falls back
  /// to LIKE matching when it does not.
  static bool ftsAvailable = false;

  /// Bump when adding a `_migrateToVn` step; each step must be idempotent.
  ///
  /// History: v1 core tables · v2 people & tags · v3 repeating dates ·
  /// v4 per-item reminders + soft delete (undo) · v5 encrypted sync ledger ·
  /// v6 conflict copies · v7 photo sync ledger · v8 photos by file name ·
  /// v9 the account the vault belongs to · v10 people's profiles ·
  /// v11 the photo cache · v12 PDFs' file names · v13 hyphenated words in search.
  static const schemaVersion = 13;

  /// Tests inject an in-memory database opened with [onConfigure] /
  /// [onCreate] / [onUpgrade] / [onOpen] so the real schema is exercised.
  ///
  /// [reopen] opens a fresh one after [destroy], in place of the file.
  @visibleForTesting
  static void useForTesting(Database db, {Future<Database> Function()? reopen}) {
    _db = db;
    _reopenForTesting = reopen;
  }

  static Future<Database> Function()? _reopenForTesting;

  static Future<Database> get instance {
    final db = _db;
    if (db != null && db.isOpen) return Future.value(db);
    final reopen = _reopenForTesting;
    if (reopen != null) return _opening ??= reopen().then((db) => _db = db).whenComplete(() => _opening = null);
    return _opening ??= _open().whenComplete(() => _opening = null);
  }

  static Future<String> _path() async {
    final dir = await getApplicationSupportDirectory();
    return p.join(dir.path, 'vaulty.db');
  }

  static Future<Database> _open() async {
    final hexKey = await SecureKeys.databaseKey();
    final db = await openDatabase(
      await _path(),
      // x'…' makes SQLCipher use the 256-bit key directly (no passphrase KDF).
      password: "x'$hexKey'",
      version: schemaVersion,
      onConfigure: onConfigure,
      onCreate: onCreate,
      onUpgrade: onUpgrade,
      onOpen: onOpen,
    );
    _db = db;
    return db;
  }

  static Future<void> onConfigure(Database db) => db.execute('PRAGMA foreign_keys = ON');

  static Future<void> onCreate(Database db, int version) async {
    await createV1(db);
    await onUpgrade(db, 1, version);
  }

  static Future<void> onUpgrade(Database db, int from, int to) async {
    if (from < 2) await _migrateToV2(db);
    if (from < 3) await _migrateToV3(db);
    if (from < 4) await _migrateToV4(db);
    if (from < 5) await _migrateToV5(db);
    if (from < 6) await _migrateToV6(db);
    if (from < 7) await _migrateToV7(db);
    if (from < 8) await _migrateToV8(db);
    if (from < 9) await _migrateToV9(db);
    if (from < 10) await _migrateToV10(db);
    if (from < 11) await _migrateToV11(db);
    if (from < 12) await _migrateToV12(db);
    if (from < 13) await _migrateToV13(db);
  }

  static Future<void> onOpen(Database db) async {
    await _ensureFts(db);
    await _purgeDeleted(db);
  }

  /// The original v1 schema. Kept verbatim so upgrades can be tested.
  @visibleForTesting
  static Future<void> createV1(Database db) async {
    final batch = db.batch();
    batch.execute('''
      CREATE TABLE IF NOT EXISTS memories (
        id TEXT PRIMARY KEY NOT NULL,
        title TEXT NOT NULL,
        raw_content TEXT,
        category TEXT CHECK(category IN ('STATIC_FACT', 'EXPIRY_DOC', 'SUBSCRIPTION', 'MEASUREMENT', 'OTHER')) NOT NULL DEFAULT 'STATIC_FACT',
        is_sensitive INTEGER NOT NULL DEFAULT 0,
        expiry_date TEXT,
        is_archived INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
        updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
      )''');
    batch.execute('''
      CREATE TABLE IF NOT EXISTS memory_metadata (
        id TEXT PRIMARY KEY NOT NULL,
        memory_id TEXT NOT NULL,
        meta_key TEXT NOT NULL,
        meta_value TEXT NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY(memory_id) REFERENCES memories(id) ON DELETE CASCADE
      )''');
    batch.execute('''
      CREATE TABLE IF NOT EXISTS memory_attachments (
        id TEXT PRIMARY KEY NOT NULL,
        memory_id TEXT NOT NULL,
        file_path TEXT NOT NULL,
        mime_type TEXT NOT NULL,
        FOREIGN KEY(memory_id) REFERENCES memories(id) ON DELETE CASCADE
      )''');
    batch.execute('''
      CREATE TABLE IF NOT EXISTS memory_reminders (
        id TEXT PRIMARY KEY NOT NULL,
        memory_id TEXT NOT NULL,
        notification_id TEXT NOT NULL,
        scheduled_for TEXT NOT NULL,
        offset_days INTEGER NOT NULL,
        FOREIGN KEY(memory_id) REFERENCES memories(id) ON DELETE CASCADE
      )''');
    batch.execute('CREATE INDEX IF NOT EXISTS idx_meta_memory ON memory_metadata(memory_id)');
    batch.execute('CREATE INDEX IF NOT EXISTS idx_att_memory ON memory_attachments(memory_id)');
    batch.execute('CREATE INDEX IF NOT EXISTS idx_rem_memory ON memory_reminders(memory_id)');
    batch.execute('CREATE INDEX IF NOT EXISTS idx_mem_expiry ON memories(expiry_date)');
    await batch.commit(noResult: true);
  }

  /// Adds a column unless it already exists (keeps migrations re-runnable).
  static Future<void> _addColumn(Database db, String table, String column, String ddl) async {
    final cols = await db.rawQuery('PRAGMA table_info($table)');
    if (cols.any((c) => c['name'] == column)) return;
    await db.execute('ALTER TABLE $table ADD COLUMN $column $ddl');
  }

  /// v3: repeating dates (birthdays, monthly subscriptions).
  static Future<void> _migrateToV3(Database db) =>
      _addColumn(db, 'memories', 'recurrence', "TEXT NOT NULL DEFAULT 'NONE'");

  /// v4: per-item reminders and soft delete.
  ///
  /// * reminder_offsets: comma-separated days before (NULL = app default)
  /// * reminder_minutes: minutes after midnight (NULL = app default)
  /// * remind: 0 mutes reminders for this item
  /// * deleted_at: set while a delete can still be undone
  static Future<void> _migrateToV4(Database db) async {
    await _addColumn(db, 'memories', 'reminder_offsets', 'TEXT');
    await _addColumn(db, 'memories', 'reminder_minutes', 'INTEGER');
    await _addColumn(db, 'memories', 'remind', 'INTEGER NOT NULL DEFAULT 1');
    await _addColumn(db, 'memories', 'deleted_at', 'TEXT');
  }

  /// v5: the version of each item this phone last agreed with the sync
  /// server, per account (item_sync.dart). No foreign key: a row outlives its
  /// memory, which is how a delete on this phone is noticed.
  static Future<void> _migrateToV5(Database db) => db.execute('''
      CREATE TABLE IF NOT EXISTS sync_items (
        account TEXT NOT NULL,
        memory_id TEXT NOT NULL,
        version INTEGER NOT NULL,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (account, memory_id)
      )''');

  /// v6: which items are conflict copies (item_sync.dart): made when two
  /// phones changed one item before either saw the other's edit. No foreign
  /// key, so a mark survives an undone delete; orphans are dropped on open.
  static Future<void> _migrateToV6(Database db) => db.execute('''
      CREATE TABLE IF NOT EXISTS sync_conflicts (
        memory_id TEXT PRIMARY KEY NOT NULL,
        original_id TEXT NOT NULL,
        made_at TEXT NOT NULL
      )''');

  /// v7: each synced photo's own key and where it stands, per account
  /// (photo_sync.dart). No foreign key, like `sync_items`: a row outlives its
  /// photo until the server copy is deleted too.
  static Future<void> _migrateToV7(Database db) => db.execute('''
      CREATE TABLE IF NOT EXISTS sync_photos (
        account TEXT NOT NULL,
        photo_id TEXT NOT NULL,
        memory_id TEXT NOT NULL,
        photo_key BLOB NOT NULL,
        mime_type TEXT NOT NULL,
        size INTEGER NOT NULL,
        uploaded INTEGER NOT NULL DEFAULT 0,
        listed INTEGER NOT NULL DEFAULT 0,
        local_only INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (account, photo_id)
      )''');

  /// v8: photos are stored by file name only. iOS moves the app's folder on
  /// every update, so full paths saved before one point nowhere.
  static Future<void> _migrateToV8(Database db) async {
    final rows = await db.query('memory_attachments', columns: ['id', 'file_path'], where: "file_path LIKE '%/%'");
    final batch = db.batch();
    for (final r in rows) {
      batch.update(
        'memory_attachments',
        {'file_path': p.basename(r['file_path'] as String)},
        where: 'id = ?',
        whereArgs: [r['id']],
      );
    }
    await batch.commit(noResult: true);
  }

  /// v9: small facts about the vault itself, such as the account it belongs
  /// to (vault_owner.dart).
  static Future<void> _migrateToV9(Database db) => db.execute('''
      CREATE TABLE IF NOT EXISTS vault_meta (
        meta_key TEXT PRIMARY KEY NOT NULL,
        meta_value TEXT NOT NULL
      )''');

  /// v10: an item can be a person's profile (their photo), which the vault
  /// keeps out of every list (Memory.isProfile).
  static Future<void> _migrateToV10(Database db) =>
      _addColumn(db, 'memories', 'is_profile', 'INTEGER NOT NULL DEFAULT 0');

  /// v12: a PDF's own file name. Photos have none, so existing rows stay NULL.
  static Future<void> _migrateToV12(Database db) => _addColumn(db, 'memory_attachments', 'name', 'TEXT');

  /// v13: the search index also holds "Wi-Fi" as "WiFi" (search_index.dart).
  /// Only drops the old one: [_ensureFts] makes it again and fills it.
  static Future<void> _migrateToV13(Database db) => db.execute('DROP TABLE IF EXISTS memories_fts');

  /// v11: the photo cache (photo_cache.dart): each photo's encrypted size on
  /// this phone, when it was last opened, and whether it's here or only in
  /// the account. Keyed by photo id, apart from `memory_attachments`, which
  /// saving an item rewrites. Every photo already here gets a row, as opened
  /// now, so nothing leaves the phone in its first ten minutes after the
  /// update.
  static Future<void> _migrateToV11(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS photo_cache (
        photo_id TEXT PRIMARY KEY NOT NULL,
        bytes INTEGER NOT NULL,
        last_opened TEXT NOT NULL,
        state TEXT NOT NULL CHECK (state IN ('local', 'cloud')) DEFAULT 'local'
      )''');
    final now = DateTime.now().toUtc().toIso8601String();
    final rows = await db.query('memory_attachments', columns: ['id', 'file_path'], where: "file_path != ''");
    final batch = db.batch();
    for (final r in rows) {
      final File file;
      try {
        file = await AttachmentStore.fileOf(r['file_path'] as String);
        if (!await file.exists()) continue;
        batch.insert('photo_cache', {
          'photo_id': r['id'],
          'bytes': await file.length(),
          'last_opened': now,
          'state': 'local',
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      } on Object catch (e) {
        debugPrint('photo cache backfill skipped ${r['id']}: $e');
      }
    }
    await batch.commit(noResult: true);
  }

  /// How long a delete can be undone. Rows past it are purged on open.
  static const undoWindow = Duration(seconds: 8);

  /// Finishes deletes whose undo window ran out (e.g. the app was closed
  /// right after deleting). Photos are cleaned up by the caller.
  static Future<void> _purgeDeleted(Database db) async {
    final cutoff = '${DateTime.now().toUtc().subtract(undoWindow).toIso8601String().split('.').first}Z';
    const expired = 'deleted_at IS NOT NULL AND deleted_at < ?';
    final files = await db.rawQuery(
      'SELECT a.file_path FROM memory_attachments a JOIN memories m ON m.id = a.memory_id WHERE m.$expired',
      [cutoff],
    );
    await db.delete('memories', where: expired, whereArgs: [cutoff]);
    await db.delete('sync_conflicts', where: 'memory_id NOT IN (SELECT id FROM memories)');
    for (final f in files) {
      try {
        await (await AttachmentStore.fileOf(f['file_path'] as String)).delete();
      } on Object {
        // Already gone; nothing to clean.
      }
    }
  }

  /// v2: people & tags.
  static Future<void> _migrateToV2(Database db) async {
    final batch = db.batch();
    batch.execute('''
      CREATE TABLE IF NOT EXISTS tags (
        id TEXT PRIMARY KEY NOT NULL,
        name TEXT NOT NULL,
        kind TEXT CHECK(kind IN ('PERSON', 'TAG')) NOT NULL,
        emoji TEXT,
        created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
      )''');
    batch.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_tags_name ON tags(kind, name COLLATE NOCASE)');
    batch.execute('''
      CREATE TABLE IF NOT EXISTS memory_tags (
        memory_id TEXT NOT NULL,
        tag_id TEXT NOT NULL,
        PRIMARY KEY (memory_id, tag_id),
        FOREIGN KEY(memory_id) REFERENCES memories(id) ON DELETE CASCADE,
        FOREIGN KEY(tag_id) REFERENCES tags(id) ON DELETE CASCADE
      )''');
    batch.execute('CREATE INDEX IF NOT EXISTS idx_memory_tags_tag ON memory_tags(tag_id)');
    await batch.commit(noResult: true);
  }

  static Future<void> _ensureFts(Database db) async {
    try {
      await db.execute('''
        CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
          memory_id UNINDEXED,
          title,
          raw_content,
          metadata_searchable,
          tokenize = 'porter unicode61'
        )''');
      // Metadata is written after the parent row, so inserts are indexed by
      // the repository once the whole memory is saved; deletes stay automatic.
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS memories_after_delete AFTER DELETE ON memories BEGIN
          DELETE FROM memories_fts WHERE memory_id = OLD.id;
        END''');
      final indexed = await db.query('memories_fts', columns: ['memory_id'], limit: 1);
      if (indexed.isEmpty) await indexAllMemories(db);
      ftsAvailable = true;
    } on DatabaseException catch (e) {
      debugPrint('FTS5 unavailable, falling back to LIKE search: $e');
      ftsAvailable = false;
    }
  }

  static Future<void> destroy() async {
    await _db?.close();
    _db = null;
    if (_reopenForTesting != null) return;
    await deleteDatabase(await _path());
  }
}
