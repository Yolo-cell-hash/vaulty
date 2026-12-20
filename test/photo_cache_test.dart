import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/memory_repository.dart';
import 'package:vaulty/data/photo_cache.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/backup_service.dart';
import 'package:vaulty/services/photo_sync.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/sync_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/encrypted_image.dart';
import 'package:vaulty/widgets/glyphs.dart';

/// The photo cache (PR A): photos past the cap leave the phone once they're
/// safely in the account, least recently opened first, and come back when
/// they're opened.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory root;
  late MemoryPhotoCache cache;
  final now = DateTime.utc(2026, 12, 20, 12);
  final longAgo = now.subtract(const Duration(days: 30));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('vaulty_cache_test');
    AttachmentStore.supportDirectory = () async => root;
    AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
    cache = MemoryPhotoCache();
    AttachmentStore.cache = cache;
  });

  tearDown(() async {
    AttachmentStore.useKeyForTesting(null);
    try {
      await root.delete(recursive: true);
    } on Object {
      // Temp dirs are cleaned by the OS.
    }
  });

  // A real 1×1 PNG, so Image.memory can decode it.
  final onePixelPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  );

  Uint8List photo(int fill, [int length = 1000]) => Uint8List(length)..fillRange(0, length, fill);

  Future<File> fileOf(String id) => AttachmentStore.fileOf(AttachmentStore.storedName(id));

  group('which photos go', () {
    List<String> pick(
      Map<String, int> sizes,
      Map<String, DateTime> opened, {
      int maxBytes = 100,
      Set<String>? safe,
      Set<String> pinned = const {},
    }) => PhotoCachePolicy.pick(
      sizes: sizes,
      opened: opened,
      maxBytes: maxBytes,
      safeIds: safe ?? sizes.keys.toSet(),
      pinnedIds: pinned,
      now: now,
    );

    test('nothing goes while the photos fit', () {
      expect(pick({'a': 60, 'b': 40}, {'a': longAgo, 'b': longAgo}), isEmpty);
    });

    test('least recently opened goes first, and it stops at the cap', () {
      final out = pick(
        {'a': 50, 'b': 50, 'c': 50, 'd': 50},
        {
          'a': longAgo.add(const Duration(days: 3)),
          'b': longAgo,
          'c': longAgo.add(const Duration(days: 1)),
          'd': longAgo.add(const Duration(days: 2)),
        },
      );
      expect(out, ['b', 'c']);
    });

    test('a photo not safely in the account, a person’s photo, or one just opened never goes', () {
      final out = pick(
        {'unsafe': 80, 'pinned': 80, 'recent': 80, 'old': 80},
        {
          'unsafe': longAgo,
          'pinned': longAgo,
          'recent': now.subtract(const Duration(minutes: 9)),
          'old': longAgo.add(const Duration(days: 1)),
        },
        maxBytes: 10,
        safe: {'pinned', 'recent', 'old'},
        pinned: {'pinned'},
      );
      expect(out, ['old']);
    });

    test('only uploaded, listed photos that aren’t too big count as safe', () {
      PhotoRecord r(String id, {bool uploaded = true, bool listed = true, bool localOnly = false}) => PhotoRecord(
        id: id,
        itemId: 'm',
        key: Uint8List(32),
        mimeType: 'image/jpeg',
        size: 100,
        uploaded: uploaded,
        listed: listed,
        localOnly: localOnly,
      );
      final records = {
        for (final x in [
          r('safe'),
          r('waiting', uploaded: false),
          r('unlisted', listed: false),
          r('too-big', localOnly: true),
        ])
          x.id: x,
      };
      expect(PhotoSync.safeInAccount(records), {'safe'});
    });
  });

  group('the photo store', () {
    test('importing a photo records its encrypted size, as just opened', () async {
      final a = await AttachmentStore.importBytes(photo(1), id: 'p1');
      final row = cache.rows['p1']!;
      expect(row.place, PhotoPlace.local);
      expect(row.bytes, await (await fileOf(a.id)).length());
    });

    test('only showing a photo counts as opening it', () async {
      final a = await AttachmentStore.importBytes(photo(1), id: 'p1');
      await cache.touch({'p1': longAgo});

      await AttachmentStore.read(a);
      await AttachmentStore.flushOpened();
      expect(cache.rows['p1']!.lastOpened, longAgo, reason: 'a backup or an upload reading it');

      await AttachmentStore.read(a, opened: true);
      await AttachmentStore.flushOpened();
      expect(cache.rows['p1']!.lastOpened.isAfter(longAgo), isTrue);
    });

    Future<Map<String, Attachment>> three() async {
      final out = <String, Attachment>{};
      for (final (i, id) in ['old', 'mid', 'new'].indexed) {
        out[id] = await AttachmentStore.importBytes(photo(i, 4000), id: id);
        await cache.touch({id: longAgo.add(Duration(days: i))});
      }
      return out;
    }

    test('trim takes the oldest safe photos off the phone and marks them in the account', () async {
      final onPhone = await three();
      final size = cache.rows['old']!.bytes;
      final detached = <String>[];

      final gone = await AttachmentStore.trim(
        maxBytes: size,
        onPhone: onPhone,
        safeIds: onPhone.keys.toSet(),
        pinnedIds: const {},
        detach: (a) async {
          detached.add(a.id);
          return true;
        },
        now: now,
      );

      expect(gone.map((a) => a.id), ['old', 'mid']);
      expect(detached, ['old', 'mid']);
      expect(await (await fileOf('old')).exists(), isFalse);
      expect(await (await fileOf('mid')).exists(), isFalse);
      expect(await (await fileOf('new')).exists(), isTrue);
      expect(cache.rows['old']!.place, PhotoPlace.cloud);
      expect(cache.rows['new']!.place, PhotoPlace.local);
      expect(await AttachmentStore.isInAccount('old'), isTrue);
      expect(await AttachmentStore.isInAccount('new'), isFalse);
    });

    test('a photo its item lost meanwhile stays put', () async {
      final onPhone = await three();
      final gone = await AttachmentStore.trim(
        maxBytes: 0,
        onPhone: onPhone,
        safeIds: {'old'},
        pinnedIds: const {},
        detach: (_) async => false,
        now: now,
      );
      expect(gone, isEmpty);
      expect(await (await fileOf('old')).exists(), isTrue);
      expect(cache.rows['old']!.place, PhotoPlace.local);
    });

    test('photos with no row yet are counted from their files, as just opened', () async {
      final onPhone = await three();
      cache.rows.clear();
      final gone = await AttachmentStore.trim(
        maxBytes: 0,
        onPhone: onPhone,
        safeIds: onPhone.keys.toSet(),
        pinnedIds: const {},
        detach: (_) async => true,
        now: now,
      );
      expect(gone, isEmpty, reason: 'nothing opened in the last ten minutes leaves');
      expect(cache.rows.keys, unorderedEquals(['old', 'mid', 'new']));
    });

    test('rows for photos no item names any more are forgotten', () async {
      final onPhone = await three();
      await cache.markCloud('gone-elsewhere', bytes: 10);
      await AttachmentStore.trim(
        maxBytes: 1 << 30,
        onPhone: onPhone,
        safeIds: const {},
        pinnedIds: const {},
        named: onPhone.keys.toSet(),
        detach: (_) async => true,
        now: now,
      );
      expect(cache.rows.containsKey('gone-elsewhere'), isFalse);
    });

    test('removing a photo for good forgets it, even when it’s only in the account', () async {
      await cache.markCloud('p1', bytes: 10);
      await AttachmentStore.remove(const Attachment(id: 'p1', filePath: '', mimeType: 'image/jpeg'));
      expect(cache.rows, isEmpty);
    });
  });

  group('database', () {
    final factory = databaseFactoryFfi;

    OpenDatabaseOptions current() => OpenDatabaseOptions(
      version: VaultDatabase.schemaVersion,
      onConfigure: VaultDatabase.onConfigure,
      onCreate: VaultDatabase.onCreate,
      onUpgrade: VaultDatabase.onUpgrade,
      onOpen: VaultDatabase.onOpen,
    );

    test('v10 to v11 gives every photo on the phone a row, and none to photos still coming', () async {
      expect(VaultDatabase.schemaVersion, 11);
      await AttachmentStore.importBytes(photo(1, 3000), id: 'here');
      final path = p.join(root.path, 'v10.db');
      final v10 = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 10,
          onConfigure: VaultDatabase.onConfigure,
          onCreate: (db, _) async {
            await VaultDatabase.createV1(db);
            await VaultDatabase.onUpgrade(db, 1, 10);
          },
        ),
      );
      await v10.insert('memories', {'id': 'm', 'title': 'Passport'});
      for (final (id, file) in [('here', 'here.vault'), ('coming', ''), ('lost', 'lost.vault')]) {
        await v10.insert('memory_attachments', {
          'id': id,
          'memory_id': 'm',
          'file_path': file,
          'mime_type': 'image/jpeg',
        });
      }
      await v10.close();

      final db = await factory.openDatabase(path, options: current());
      final rows = await db.query('photo_cache');
      expect(rows.map((r) => r['photo_id']), ['here']);
      expect(rows.single['bytes'], await (await fileOf('here')).length());
      expect(rows.single['state'], 'local');
      await db.close();
    });

    test('the cache’s rows survive an item being saved again', () async {
      final db = await factory.openDatabase(inMemoryDatabasePath, options: current());
      addTearDown(db.close);
      VaultDatabase.useForTesting(db);
      const repo = MemoryRepository();
      const store = DbPhotoCache();
      Memory m(String title) => Memory(
        id: 'm',
        title: title,
        createdAt: now,
        updatedAt: now,
        attachments: const [Attachment(id: 'p1', filePath: '', mimeType: 'image/jpeg')],
      );
      await repo.save(m('Passport'));
      await store.markCloud('p1', bytes: 123);
      await repo.save(m('Passport, renewed'));

      final entries = await store.entries();
      expect(entries.single.place, PhotoPlace.cloud);
      expect(await store.isCloud('p1'), isTrue);
      expect(entries.single.bytes, 123);

      await store.put('p1', 99, opened: longAgo);
      await store.touch({'p1': now});
      expect((await store.entries()).single.lastOpened, now);
      await store.forget('p1');
      expect(await store.entries(), isEmpty);
    });

    group('with the vault', () {
      late ProviderContainer container;

      setUp(() async {
        final db = await factory.openDatabase(inMemoryDatabasePath, options: current());
        VaultDatabase.useForTesting(db);
        initialSettings = const AppSettings(onboarded: true);
        container = ProviderContainer();
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        await container.read(vaultProvider.future);
      });

      test('an editor saving its old copy doesn’t bring back a photo the cache took off', () async {
        final vault = container.read(vaultProvider.notifier);
        final a = await AttachmentStore.importBytes(photo(1), id: 'p1');
        final opened = Memory(id: 'm', title: 'Passport', createdAt: now, updatedAt: now, attachments: [a]);
        await vault.save(opened);

        expect(await vault.photoLeft(a), isTrue);
        await AttachmentStore.evict(a);
        // The editor still holds the copy from before, with the file name.
        await vault.save(opened.copyWith(title: 'Passport, renewed'));

        final saved = (await container.read(vaultProvider.future)).single;
        expect(saved.title, 'Passport, renewed');
        expect(saved.attachments.single.isPending, isTrue);
        expect(cache.rows['p1']!.place, PhotoPlace.cloud);
      });

      test('a photo the item lost meanwhile isn’t detached', () async {
        final vault = container.read(vaultProvider.notifier);
        final a = await AttachmentStore.importBytes(photo(1), id: 'p1');
        await vault.save(Memory(id: 'm', title: 'Passport', createdAt: now, updatedAt: now));
        expect(await vault.photoLeft(a), isFalse);
      });
    });
  });

  group('backups', () {
    Memory item(List<Attachment> photos) =>
        Memory(id: 'm', title: 'Passport', createdAt: now, updatedAt: now, attachments: photos);

    test('photos only in the account are fetched into the backup when online', () async {
      final here = await AttachmentStore.importBytes(photo(1), id: 'here');
      const away = Attachment(id: 'away', filePath: '', mimeType: 'image/jpeg');
      final progress = <(int, int)>[];
      final out = await VaultBackup.exportWithPhotos(
        memories: [
          item([here, away]),
        ],
        passphrase: 'correct horse',
        iterations: 10000,
        fromAccount: (a) async => photo(9),
        onPhoto: (done, total) => progress.add((done, total)),
      );
      expect(out.leftOut, 0);
      expect(progress, [(1, 1)]);
      expect(cache.rows.containsKey('away'), isFalse, reason: 'fetched into memory, not onto the phone');
      final back = await VaultBackup.open(out.bytes, 'correct horse');
      expect(back.memories.single.attachments.map((a) => a.id), ['here', 'away']);
      expect(back.photos['away'], photo(9));
    });

    test('offline, the backup finishes without them and says how many', () async {
      final here = await AttachmentStore.importBytes(photo(1), id: 'here');
      final out = await VaultBackup.exportWithPhotos(
        memories: [
          item([
            here,
            const Attachment(id: 'a1', filePath: '', mimeType: 'image/jpeg'),
            const Attachment(id: 'a2', filePath: '', mimeType: 'image/jpeg'),
          ]),
        ],
        passphrase: 'correct horse',
        iterations: 10000,
        fromAccount: (a) async => null,
      );
      expect(out.leftOut, 2);
      final back = await VaultBackup.open(out.bytes, 'correct horse');
      expect(back.memories.single.attachments.map((a) => a.id), ['here']);
      expect(
        VaultBackup.leftOutNote(2),
        '2 photos are only in your account and weren’t included. '
        'Connect to the internet and back up again to include them.',
      );
      expect(VaultBackup.leftOutNote(1), startsWith('1 photo is only in your account and wasn’t included.'));
    });
  });

  group('showing a photo that’s only in the account', () {
    const away = Attachment(id: 'p1', filePath: '', mimeType: 'image/jpeg');

    Future<void> show(WidgetTester tester, PhotoFetcher fetcher) => tester.pumpWidget(
      ProviderScope(
        overrides: [photoFetchProvider.overrideWithValue(fetcher)],
        child: MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: const Scaffold(
            body: SizedBox.square(dimension: 120, child: EncryptedImage(attachment: away)),
          ),
        ),
      ),
    );

    testWidgets('it downloads with a spinner, then shows', (tester) async {
      // Read once, so the decrypted copy is in memory and the test needs no
      // file access inside the widget.
      await tester.runAsync(() async {
        await AttachmentStore.read(await AttachmentStore.importBytes(onePixelPng, id: 'p1'));
      });
      var calls = 0;
      await show(
        tester,
        PhotoFetcher(
          isInAccount: (_) async => true,
          fetch: (a) async {
            calls++;
            await Future<void>.delayed(const Duration(seconds: 1));
            return PhotoFetch.done;
          },
        ),
      );
      await tester.pump();
      expect(find.bySemanticsLabel('Photo downloading from your account'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      await tester.pump();
      expect(calls, 1);
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('offline, it says so and tries again when tapped', (tester) async {
      var online = false;
      var calls = 0;
      await show(
        tester,
        PhotoFetcher(
          isInAccount: (_) async => true,
          fetch: (a) async {
            calls++;
            return online ? PhotoFetch.done : PhotoFetch.offline;
          },
        ),
      );
      await tester.pump();
      await tester.pump();
      const label = 'Photo is in your account. Connect to the internet to see it.';
      expect(find.bySemanticsLabel(label), findsOneWidget);
      expect(find.byWidgetPredicate((w) => w is VIcon && w.glyph == G.cloudOff), findsOneWidget);

      online = true;
      await tester.tap(find.bySemanticsLabel(label));
      await tester.pump();
      await tester.pump();
      expect(calls, 2);
      expect(find.bySemanticsLabel(label), findsNothing);
    });

    testWidgets('a photo still on its way from another phone just waits', (tester) async {
      var calls = 0;
      await show(
        tester,
        PhotoFetcher(
          isInAccount: (_) async => false,
          fetch: (a) async {
            calls++;
            return PhotoFetch.done;
          },
        ),
      );
      await tester.pump();
      expect(find.bySemanticsLabel('Photo still downloading'), findsOneWidget);
      expect(calls, 0);
    });
  });
}
