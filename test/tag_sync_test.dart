import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/memory_repository.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/item_sync.dart';

/// Renaming, merging or removing a person reaches the other phones (#66):
/// the memories that mention them are marked as changed, so item sync
/// uploads them, and a phone that receives a renamed person takes the name.
void main() {
  sqfliteFfiInit();
  const repo = MemoryRepository();
  final old = DateTime.utc(2026, 12, 1, 9);
  final later = DateTime.utc(2026, 12, 19, 9);

  const raj = Tag(id: 't-raj', name: 'Raj', kind: TagKind.person);
  const mom = Tag(id: 't-mom', name: 'Mom', kind: TagKind.person);

  Memory memory(String id, List<Tag> tags) =>
      Memory(id: id, title: 'Item $id', createdAt: old, updatedAt: old, tags: tags);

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
    addTearDown(db.close);
    await repo.save(memory('a', [raj]));
    await repo.save(memory('b', [mom]));
    await repo.save(memory('c', [mom]));
    await repo.save(memory('d', const []));
  });

  /// What sync agreed on: every memory as first saved.
  Map<String, LedgerEntry> agreed() => {
    for (final id in ['a', 'b', 'c', 'd']) id: LedgerEntry(version: 1, updated: old),
  };

  Matcher sameMoment(DateTime t) => predicate<DateTime>((d) => d.isAtSameMomentAs(t), 'same moment as $t');

  Future<Map<String, Memory>> byId() async => {for (final m in await repo.loadAll()) m.id: m};

  test('renaming a person marks only their memories as changed', () async {
    await repo.updateTag(raj.copyWith(name: 'Rajesh'), at: later);

    final all = await byId();
    expect(all['a']!.updatedAt, sameMoment(later));
    expect(all['a']!.tags.single.name, 'Rajesh');
    expect(all['b']!.updatedAt, sameMoment(old));
    expect(all['d']!.updatedAt, sameMoment(old));
    expect(ItemSync.pending(mine: all.values.toList(), known: agreed()), 1);
  });

  test('merging a person into another marks the moved memories as changed', () async {
    final survivor = await repo.updateTag(raj.copyWith(name: 'Mom'), at: later);

    expect(survivor, mom.id);
    final all = await byId();
    expect(all['a']!.tags.single.id, mom.id);
    expect(all['a']!.updatedAt, sameMoment(later));
    expect(all['b']!.updatedAt, sameMoment(old), reason: "Mom's own memories don't change");
    expect(ItemSync.pending(mine: all.values.toList(), known: agreed()), 1);
  });

  test('removing a person marks their memories as changed', () async {
    await repo.deleteTag(mom.id, at: later);

    final all = await byId();
    expect(all['b']!.tags, isEmpty);
    expect(all['b']!.updatedAt, sameMoment(later));
    expect(all['c']!.updatedAt, sameMoment(later));
    expect(all['a']!.updatedAt, sameMoment(old));
    expect(ItemSync.pending(mine: all.values.toList(), known: agreed()), 2);
  });

  test('a memory synced from a phone that renamed someone renames them here', () async {
    // Phone A renamed Raj to Rajesh; the memory arrives with the same tag id.
    await repo.applySynced(
      deletes: const [],
      saves: [
        memory('a', const [Tag(id: 't-raj', name: 'Rajesh', kind: TagKind.person)]),
      ],
    );

    final people = await repo.loadTags();
    expect(people.where((t) => t.id == raj.id).single.name, 'Rajesh');
    expect(people.where((t) => t.name == 'Raj'), isEmpty);
    expect(await repo.search('Rajesh'), ['a']);
  });

  test('a memory synced after a merge moves to the person it names', () async {
    // Phone A merged Raj into Mom; the memory arrives tagged Mom.
    await repo.applySynced(
      deletes: const [],
      saves: [
        memory('a', const [Tag(id: 't-mom-on-a', name: 'Mom', kind: TagKind.person)]),
      ],
    );

    final all = await byId();
    expect(all['a']!.tags.single.id, mom.id);
    final people = await repo.loadTags();
    expect(people.firstWhere((t) => t.id == raj.id).uses, 0);
  });

  test('a memory synced after a removal drops the person here', () async {
    await repo.applySynced(deletes: const [], saves: [memory('b', const [])]);

    final people = await repo.loadTags();
    expect(people.firstWhere((t) => t.id == mom.id).uses, 1);
  });

  group('a confirmed rename (#68)', () {
    test('merges into the person that was confirmed', () async {
      expect(await repo.updateTag(raj.copyWith(name: 'Mom'), confirmed: true, mergeInto: mom.id), mom.id);
    });

    test('writes nothing if the name now belongs to someone else', () async {
      await expectLater(
        repo.updateTag(raj.copyWith(name: 'Mom'), confirmed: true, mergeInto: 't-someone-else'),
        throwsA(isA<MergeTargetChanged>()),
      );
      await expectLater(
        repo.updateTag(raj.copyWith(name: 'Mom'), confirmed: true),
        throwsA(isA<MergeTargetChanged>()),
        reason: 'confirmed as a plain rename, but it would merge',
      );
      expect((await repo.loadTags()).map((t) => t.name), containsAll(['Raj', 'Mom']));
    });

    test('names compare as the database does', () {
      expect(nocaseKey(' Mom '), 'mom');
      expect(nocaseKey('Éric'), isNot(nocaseKey('éric')));
    });
  });
}
