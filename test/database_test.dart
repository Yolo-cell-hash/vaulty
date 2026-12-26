import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/conflict_store.dart';
import 'package:vaulty/data/memory_repository.dart';
import 'package:vaulty/data/photo_ledger.dart';
import 'package:vaulty/data/sync_ledger.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/photo_sync.dart';

/// Runs the real schema, migrations and repository against plain SQLite
/// (SQLCipher only adds encryption on top of the same SQL).
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  const repo = MemoryRepository();
  late Directory dir;

  OpenDatabaseOptions current() => OpenDatabaseOptions(
    version: VaultDatabase.schemaVersion,
    onConfigure: VaultDatabase.onConfigure,
    onCreate: VaultDatabase.onCreate,
    onUpgrade: VaultDatabase.onUpgrade,
    onOpen: VaultDatabase.onOpen,
  );

  Memory memory(String id, {String title = 'Passport', DateTime? expiry}) => Memory(
    id: id,
    title: title,
    category: MemoryCategory.expiryDoc,
    expiryDate: expiry ?? DateTime(2031, 3, 15),
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
    metadata: [MetaEntry(id: 'k-$id', key: 'Passport #', value: 'K1234567')],
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('vaulty_db_test');
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } on Object {
      // Windows may still hold the file for a moment; temp dirs are cleaned by the OS.
    }
  });

  test('a v1 database upgrades to the current schema without losing data', () async {
    final path = '${dir.path}/vault.db';
    // An install from before people/tags/recurrence/reminders existed.
    final v1 = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: VaultDatabase.onConfigure,
        onCreate: (db, _) => VaultDatabase.createV1(db),
      ),
    );
    await v1.insert('memories', {
      'id': 'old',
      'title': 'Car insurance',
      'category': 'EXPIRY_DOC',
      'expiry_date': '2026-11-12T00:00:00Z',
    });
    await v1.insert('memory_metadata', {'id': 'm1', 'memory_id': 'old', 'meta_key': 'Policy #', 'meta_value': '9812'});
    await v1.close();

    final db = await factory.openDatabase(path, options: current());
    expect(await db.getVersion(), VaultDatabase.schemaVersion);
    final cols = (await db.rawQuery('PRAGMA table_info(memories)')).map((c) => c['name']).toSet();
    expect(
      cols,
      containsAll(['recurrence', 'reminder_offsets', 'reminder_minutes', 'remind', 'deleted_at', 'is_profile']),
    );
    final tables = (await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'")).map((r) => r['name']);
    expect(tables, containsAll(['tags', 'memory_tags', 'sync_items', 'sync_conflicts', 'sync_photos']));

    VaultDatabase.useForTesting(db);
    final loaded = (await repo.loadAll()).single;
    expect(loaded.title, 'Car insurance');
    expect(loaded.recurrence, Recurrence.none);
    expect(loaded.remind, isTrue);
    expect(loaded.reminderOffsets, isNull);
    expect(loaded.metadata.single.value, '9812');
    expect(loaded.isProfile, isFalse);
    await db.close();
  });

  test('a v9 database (the last before profiles) upgrades and saves, lists tags and searches', () async {
    final path = '${dir.path}/v9.db';
    // An install from just before people's profiles: the full schema without
    // is_profile, opened at version 9.
    final v9 = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 9,
        onConfigure: VaultDatabase.onConfigure,
        onCreate: VaultDatabase.onCreate,
      ),
    );
    await v9.execute('ALTER TABLE memories DROP COLUMN is_profile');
    await v9.close();

    final db = await factory.openDatabase(path, options: current());
    expect(await db.getVersion(), VaultDatabase.schemaVersion);
    final cols = (await db.rawQuery('PRAGMA table_info(memories)')).map((c) => c['name']).toSet();
    expect(cols, contains('is_profile'));
    VaultDatabase.useForTesting(db);
    await repo.save(
      memory('a').copyWith(
        tags: const [Tag(id: 't1', name: 'Mom', kind: TagKind.person)],
      ),
    );
    expect((await repo.loadAll()).single.isProfile, isFalse);
    expect((await repo.loadTags()).single.uses, 1);
    expect(await repo.search('passport'), ['a']);
    await db.close();
  });

  test('a vault from before v13 is indexed again, so "wifi" finds "Wi-Fi" (#86)', () async {
    final path = '${dir.path}/v12.db';
    var db = await factory.openDatabase(path, options: current());
    VaultDatabase.useForTesting(db);
    await repo.save(memory('a', title: 'Home Wi-Fi'));
    await repo.save(memory('gone', title: 'Old Wi-Fi'));
    // As v12 indexed it.
    await db.execute("UPDATE memories_fts SET title = 'Home Wi-Fi' WHERE memory_id = 'a'");
    expect(await repo.search('wifi'), ['gone']);
    await db.setVersion(12);
    await db.close();

    db = await factory.openDatabase(path, options: current());
    addTearDown(db.close);
    VaultDatabase.useForTesting(db);
    expect(await repo.search('wifi'), unorderedEquals(['a', 'gone']));
    expect(await repo.search('passport'), hasLength(2), reason: 'details are indexed again too');
    await repo.softDelete('gone');
    await repo.finishDelete('gone');
    expect(await db.query('memories'), hasLength(1));
    expect(await repo.search('wifi'), ['a'], reason: 'deletes still leave the new index');
  });

  test('migrations can run twice safely', () async {
    final db = await factory.openDatabase('${dir.path}/twice.db', options: current());
    await VaultDatabase.onUpgrade(db, 1, VaultDatabase.schemaVersion);
    await db.close();
  });

  group('repository', () {
    late Database db;

    setUp(() async {
      db = await factory.openDatabase('${dir.path}/repo.db', options: current());
      VaultDatabase.useForTesting(db);
    });

    tearDown(() => db.close());

    test('round-trips reminders, recurrence and tags', () async {
      await repo.save(
        memory('a').copyWith(
          recurrence: Recurrence.yearly,
          reminderOffsets: const [14, 1],
          reminderMinutes: 19 * 60 + 30,
          remind: true,
          tags: const [Tag(id: 't1', name: 'Mom', kind: TagKind.person)],
        ),
      );
      await repo.save(memory('b', title: 'Muted').copyWith(remind: false, reminderOffsets: const []));
      final byId = {for (final m in await repo.loadAll()) m.id: m};
      expect(byId['a']!.reminderOffsets, [14, 1]);
      expect(byId['a']!.reminderMinutes, 19 * 60 + 30);
      expect(byId['a']!.recurrence, Recurrence.yearly);
      expect(byId['a']!.people.single.name, 'Mom');
      expect(byId['b']!.remind, isFalse);
      expect(byId['b']!.reminderOffsets, isEmpty);
    });

    test('a hyphen makes no difference to a search, either way (#86)', () async {
      await repo.save(memory('hyphen', title: 'Wi-Fi at home'));
      await repo.save(memory('joined', title: 'Office WiFi'));
      await repo.save(
        memory('other', title: 'Wife’s ring').copyWith(rawContent: 'Phone 98765-43210', metadata: const []),
      );
      Future<void> check() async {
        for (final q in ['wifi', 'Wi-Fi', 'wi‑fi', 'WIFI']) {
          expect(await repo.search(q), unorderedEquals(['hyphen', 'joined']), reason: q);
        }
        expect(await repo.search('home wifi'), ['hyphen']);
        expect(await repo.search('9876543210'), ['other']);
        expect(await repo.search('98765-43210'), ['other']);
      }

      await check();
      // The way round for phones whose SQLite has no search index.
      VaultDatabase.ftsAvailable = false;
      addTearDown(() => VaultDatabase.ftsAvailable = true);
      await check();
    });

    test('soft delete hides, undo restores, finish removes', () async {
      await repo.save(memory('a'));
      await repo.softDelete('a');
      expect(await repo.loadAll(), isEmpty);
      expect(await repo.search('passport'), isEmpty);

      await repo.undoDelete('a');
      expect((await repo.loadAll()).single.id, 'a');
      expect(await repo.search('passport'), ['a']);

      await repo.softDelete('a');
      await repo.finishDelete('a');
      expect(await db.query('memories'), isEmpty);
      expect(await db.query('memory_metadata'), isEmpty, reason: 'children cascade');
    });

    test('deletes left pending past the undo window are purged on open', () async {
      await repo.save(memory('stale'));
      await repo.save(memory('fresh'));
      final old = DateTime.now().toUtc().subtract(const Duration(minutes: 5));
      await db.update(
        'memories',
        {'deleted_at': '${old.toIso8601String().split('.').first}Z'},
        where: 'id = ?',
        whereArgs: ['stale'],
      );
      await repo.softDelete('fresh');
      await VaultDatabase.onOpen(db);
      final ids = (await db.query('memories')).map((r) => r['id']).toSet();
      expect(ids, {'fresh'}, reason: 'a just-deleted item can still be undone');
    });
  });

  test('the sync ledger keeps each account apart and survives the item it names', () async {
    final db = await factory.openDatabase('${dir.path}/ledger.db', options: current());
    VaultDatabase.useForTesting(db);
    const ledger = DbSyncLedger();
    final when = DateTime.utc(2026, 6, 1, 8, 30);
    await ledger.record('u1', 'm1', LedgerEntry(version: 2, updated: when));
    await ledger.record('u1', 'm1', LedgerEntry(version: 3, updated: when));
    await ledger.record('u2', 'm1', LedgerEntry(version: 1, updated: when));
    final mine = await ledger.entries('u1');
    expect(mine.keys, ['m1']);
    expect((mine['m1']!.version, mine['m1']!.updated), (3, when));
    await ledger.record('u1', 'm1', null);
    expect(await ledger.entries('u1'), isEmpty);
    expect((await ledger.entries('u2')).keys, ['m1']);
    await ledger.forget('u2');
    expect(await ledger.entries('u2'), isEmpty);
    await db.close();
  });

  test('conflict marks follow their item: hidden while it is deleted, gone once it is purged', () async {
    final db = await factory.openDatabase('${dir.path}/conflicts.db', options: current());
    VaultDatabase.useForTesting(db);
    const store = ConflictStore();
    final mark = ConflictMark(originalId: 'a', madeAt: DateTime.utc(2026, 12, 16, 9));
    await repo.save(memory('a'));
    await repo.save(memory('b'));
    await store.setAll({'b': mark});
    expect(await store.all(), {'b': mark});

    await repo.softDelete('b');
    expect(await store.all(), isEmpty);
    await repo.undoDelete('b');
    expect(await store.all(), {'b': mark});

    await store.setAll({'b': null});
    expect(await store.all(), isEmpty);

    await store.setAll({'b': mark});
    await db.update('memories', {'deleted_at': '2026-01-01T00:00:00Z'}, where: 'id = ?', whereArgs: ['b']);
    await VaultDatabase.onOpen(db);
    expect(await db.query('sync_conflicts'), isEmpty);
    await db.close();
  });

  test('synced changes land together or not at all, so a conflict copy is never lost', () async {
    final db = await factory.openDatabase('${dir.path}/applied.db', options: current());
    VaultDatabase.useForTesting(db);
    const store = ConflictStore();
    final mark = ConflictMark(originalId: 'a', madeAt: DateTime.utc(2026, 12, 16, 9));
    await repo.save(memory('a', title: 'Phone edit'));

    // The copy fails to save (two attachments with one id), so the server
    // version must not replace the original either.
    const twin = Attachment(id: 'att', filePath: '/x.jpg', mimeType: 'image/jpeg');
    final broken = memory('copy', title: 'Phone edit').copyWith(attachments: [twin, twin]);
    await expectLater(
      repo.applySynced(
        saves: [
          memory('a', title: 'Server edit'),
          broken,
        ],
        deletes: const [],
        marks: {'copy': mark},
      ),
      throwsA(anything),
    );
    expect((await repo.loadAll()).map((m) => m.title), ['Phone edit']);
    expect(await store.all(), isEmpty);

    await repo.applySynced(
      saves: [
        memory('a', title: 'Server edit'),
        memory('copy', title: 'Phone edit'),
      ],
      deletes: const [],
      marks: {'copy': mark},
    );
    expect((await repo.loadAll()).map((m) => m.title).toSet(), {'Server edit', 'Phone edit'});
    expect(await store.all(), {'copy': mark});

    // Keeping both clears the mark with the save that gives the copy its new
    // edit time.
    await repo.save(memory('copy', title: 'Phone edit'), clearConflict: true);
    expect(await store.all(), isEmpty);
    await db.close();
  });

  test('the photo ledger keeps each photo’s key and state, per account', () async {
    final db = await factory.openDatabase('${dir.path}/photos.db', options: current());
    VaultDatabase.useForTesting(db);
    const ledger = DbPhotoLedger();
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    final photo = PhotoRecord(id: 'p1', itemId: 'm1', key: key, mimeType: 'image/jpeg', size: 5041);
    await ledger.put('u1', photo);
    await ledger.put('u1', photo.copyWith(uploaded: true, listed: true));
    await ledger.put('u2', photo);
    final mine = (await ledger.entries('u1'))['p1']!;
    expect((mine.itemId, mine.mimeType, mine.size), ('m1', 'image/jpeg', 5041));
    expect(mine.key, key);
    expect((mine.uploaded, mine.listed, mine.localOnly), (true, true, false));
    await ledger.forget('u1', 'p1');
    expect(await ledger.entries('u1'), isEmpty);
    expect((await ledger.entries('u2')).keys, ['p1']);
    await ledger.forgetAccount('u2');
    expect(await ledger.entries('u2'), isEmpty);
    await db.close();
  });

  test('a downloaded photo is pointed at its file', () async {
    final db = await factory.openDatabase('${dir.path}/attach.db', options: current());
    VaultDatabase.useForTesting(db);
    await repo.save(
      memory('m1').copyWith(
        attachments: const [Attachment(id: 'p1', filePath: '', mimeType: 'image/jpeg')],
      ),
    );
    expect((await repo.loadAll()).single.attachments.single.isPending, isTrue);
    expect(await repo.setAttachmentPath('m1', 'p1', '/vault/p1.bin'), isTrue);
    expect((await repo.loadAll()).single.attachments.single.filePath, '/vault/p1.bin');
    expect(await repo.setAttachmentPath('m1', 'gone', '/vault/x.bin'), isFalse);
    await db.close();
  });
}
