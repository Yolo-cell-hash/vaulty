import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/settings.dart';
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

  Memory memory(String id) => Memory(
    id: id,
    title: 'Item $id',
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );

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
}
