import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/conflict_store.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/conflict_state.dart';
import 'package:vaulty/state/sync_state.dart';
import 'package:vaulty/state/vault_state.dart';

/// The real vault notifier against plain SQLite, with the providers that
/// watch it kept alive the way the You screen keeps them. Debug builds (and
/// tests) refuse a provider invalidating one that depends on it, so these
/// catch a change that would stop saves from reaching sync.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late ProviderContainer container;

  setUp(() async {
    final db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: VaultDatabase.schemaVersion,
        onConfigure: VaultDatabase.onConfigure,
        onCreate: VaultDatabase.onCreate,
        onUpgrade: VaultDatabase.onUpgrade,
        onOpen: VaultDatabase.onOpen,
      ),
    );
    VaultDatabase.useForTesting(db);
    initialSettings = const AppSettings(onboarded: true);
    container = ProviderContainer();
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  });

  Memory memory(String id) =>
      Memory(id: id, title: 'Item $id', createdAt: DateTime.utc(2026, 1, 1), updatedAt: DateTime.utc(2026, 1, 1));

  test('saving, archiving and deleting while the archived list is watched', () async {
    final seen = <int>[];
    container.listen(archivedProvider, (_, next) => next.whenData((l) => seen.add(l.length)), fireImmediately: true);
    await container.read(vaultProvider.future);
    await container.read(archivedProvider.future);
    final vault = container.read(vaultProvider.notifier);

    await vault.save(memory('a'));
    await vault.save(memory('b'));
    await vault.setArchived('b', true);
    expect((await container.read(vaultProvider.future)).map((m) => m.id), ['a']);
    expect((await container.read(archivedProvider.future)).map((m) => m.id), ['b']);

    await vault.delete(memory('a'));
    expect(await container.read(vaultProvider.future), isEmpty);
    expect(seen.last, 1);
  });

  test('applying synced changes while the conflict marks are watched', () async {
    container.listen(conflictsProvider, (_, _) {}, fireImmediately: true);
    container.listen(archivedProvider, (_, _) {}, fireImmediately: true);
    await container.read(vaultProvider.future);
    await container.read(conflictsProvider.future);
    final vault = container.read(vaultProvider.notifier);

    final skipped = await vault.applySynced(
      changed: [memory('a'), memory('copy')],
      removed: const [],
      marks: {'copy': ConflictMark(originalId: 'a', madeAt: DateTime.utc(2026, 1, 2))},
    );
    expect(skipped, isEmpty);
    expect((await container.read(vaultProvider.future)).map((m) => m.id), unorderedEquals(['a', 'copy']));
    await container.read(conflictsProvider.future);

    await vault.applySynced(changed: const [], removed: ['copy'], marks: {'copy': null});
    expect((await container.read(vaultProvider.future)).map((m) => m.id), ['a']);
  });

  group('files that were added but not saved', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('vaulty_files_test');
      AttachmentStore.supportDirectory = () async => root;
      AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
    });
    tearDown(() async {
      AttachmentStore.useKeyForTesting(null);
      await root.delete(recursive: true);
    });

    Future<Attachment> file() => AttachmentStore.importBytes(Uint8List(20), mimeType: Attachment.pdfType);

    test('go, unless an item in the database has them', () async {
      await container.read(vaultProvider.future);
      final vault = container.read(vaultProvider.notifier);
      final saved = await file(), loose = await file(), deleted = await file(), unseen = await file();
      expect(await vault.has('a'), isFalse);
      await vault.save(memory('a').copyWith(attachments: [saved]));
      expect(await vault.has('a'), isTrue);
      await vault.save(memory('b').copyWith(attachments: [deleted]));
      await vault.delete((await vault.snapshot()).firstWhere((m) => m.id == 'b'));
      expect(await vault.has('b'), isTrue, reason: 'the delete can still be undone');
      // Written, but the save failed after that: the open list doesn't know.
      await repository.save(memory('a').copyWith(attachments: [saved, unseen]));

      await vault.dropFiles([saved, loose, deleted, unseen]);
      for (final (a, there) in [(saved, true), (loose, false), (deleted, true), (unseen, true)]) {
        expect((await AttachmentStore.fileOf(a.filePath)).existsSync(), there);
      }
    });
  });

  test('two saves of one item never share an edit time, even within a second', () async {
    await container.read(vaultProvider.future);
    final vault = container.read(vaultProvider.notifier);
    await vault.save(memory('a'));
    final first = (await vault.snapshot()).single.updatedAt;
    await vault.save(memory('a').copyWith(title: 'Again'));
    final second = (await vault.snapshot()).single.updatedAt;
    expect(second.difference(first).inSeconds, greaterThanOrEqualTo(1));
  });

  test('archiving in the same second as a save still moves the edit time on', () async {
    await container.read(vaultProvider.future);
    final vault = container.read(vaultProvider.notifier);
    await vault.save(memory('a'));
    final saved = (await vault.snapshot()).single.updatedAt;
    await vault.setArchived('a', true);
    final archived = (await vault.snapshot()).single.updatedAt;
    expect(archived.difference(saved).inSeconds, greaterThanOrEqualTo(1));
    await vault.setArchived('a', false);
    expect((await vault.snapshot()).single.updatedAt.difference(archived).inSeconds, greaterThanOrEqualTo(1));
  });

  test('archiving an item after sync read it keeps the archive change', () async {
    await container.read(vaultProvider.future);
    final vault = container.read(vaultProvider.notifier);
    await vault.save(memory('a'));
    final read = (await vault.syncSnapshot()).single;
    await vault.setArchived('a', true);

    final skipped = await vault.applySynced(
      changed: [read.copyWith(title: 'Edited there')],
      removed: const [],
      seen: {'a': read.updatedAt},
    );
    expect(skipped, {'a'});
    final now = (await vault.snapshot()).single;
    expect(now.isArchived, isTrue);
    expect(now.title, 'Item a');
  });

  test('a delete asks sync for a pass once its undo window ends', () async {
    final sync = _CountingSync();
    container.dispose();
    container = ProviderContainer(overrides: [itemSyncProvider.overrideWith(() => sync)]);
    await container.read(vaultProvider.future);
    final vault = container.read(vaultProvider.notifier);
    await vault.save(memory('a'));
    await vault.delete((await vault.snapshot()).single);
    final before = sync.asked;

    // A manual sync in the window cancels the pass the delete scheduled,
    // so the end of the window has to ask again.
    await Future<void>.delayed(VaultDatabase.undoWindow + const Duration(milliseconds: 500));
    expect(vault.deletesPending, isFalse);
    expect(sync.asked, greaterThan(before));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('an item in its undo window counts as here and unchanged for sync', () async {
    await container.read(vaultProvider.future);
    final vault = container.read(vaultProvider.notifier);
    await vault.save(memory('a'));
    final saved = (await vault.snapshot()).single;
    await vault.delete(saved);
    expect(await vault.snapshot(), isEmpty);
    expect((await vault.syncSnapshot()).map((m) => m.id), ['a']);

    // A change from another phone waits until the delete is final or undone.
    final skipped = await vault.applySynced(
      changed: [saved.copyWith(title: 'Edited there')],
      removed: const [],
      seen: {'a': saved.updatedAt},
    );
    expect(skipped, {'a'});
    await vault.undoDelete('a');
    expect((await vault.snapshot()).single.title, 'Item a');
  });

  test('an edit made while synced changes are applied lands after them', () async {
    await container.read(vaultProvider.future);
    final vault = container.read(vaultProvider.notifier);
    await vault.save(memory('a'));
    final saved = (await vault.snapshot()).single;
    final applying = vault.applySynced(
      changed: [saved.copyWith(title: 'From the other phone')],
      removed: const [],
      seen: {'a': saved.updatedAt},
    );
    final editing = vault.save(saved.copyWith(title: 'Edited here'));
    expect(await applying, isEmpty);
    await editing;
    final now = (await vault.snapshot()).single;
    expect(now.title, 'Edited here');
    expect(now.updatedAt.isAfter(saved.updatedAt), isTrue);
  });

  test('keeping both clears the conflict mark only with the save', () async {
    await container.read(vaultProvider.future);
    final vault = container.read(vaultProvider.notifier);
    await vault.applySynced(
      changed: [memory('copy')],
      removed: const [],
      marks: {'copy': ConflictMark(originalId: 'a', madeAt: DateTime.utc(2026, 1, 2))},
    );
    expect((await const ConflictStore().all()).keys, ['copy']);
    await vault.save(memory('copy'), clearConflict: true);
    expect(await const ConflictStore().all(), isEmpty);
  });
}

class _CountingSync extends ItemSyncNotifier {
  int asked = 0;

  @override
  void soon() => asked++;
}
