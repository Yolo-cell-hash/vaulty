import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/memory_repository.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/models/people_groups.dart';
import 'package:vaulty/screens/radar_screen.dart';
import 'package:vaulty/screens/tag_screen.dart';
import 'package:vaulty/screens/vault_home_screen.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/backup_service.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/state/calendar_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/group_widgets.dart';
import 'package:vaulty/widgets/person_widgets.dart';

import 'support/sync_fakes.dart';

/// People can be put in groups (Family, Work, Friends, or anything else), and
/// the home screen's chips narrow the People row, Coming up and the Radar to
/// one group. A group is a hidden item and a membership is a detail on the
/// person's profile, so both are encrypted, synced, backed up and restored
/// like everything else, and the database needs no new table.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  DateTime at(int day) => DateTime.utc(2026, 12, day, 9);

  Memory memory(String id, {List<Tag> tags = const [], int? inDays}) => Memory(
    id: id,
    title: 'Item $id',
    createdAt: at(1),
    updatedAt: at(1),
    tags: tags,
    expiryDate: inDays == null ? null : today.add(Duration(days: inDays)),
    category: MemoryCategory.other,
  );

  group('group names and merging', () {
    Memory groupItem(String id, String name, {int day = 1}) => Memory(
      id: id,
      title: name,
      isProfile: true,
      createdAt: at(day),
      updatedAt: at(day),
      metadata: const [MetaEntry(id: 'm', key: groupMarkKey, value: '1')],
    );

    test('names are trimmed, single-spaced and kept short', () {
      expect(cleanGroupName('  Book   club '), 'Book club');
      expect(cleanGroupName('   '), '');
      expect(cleanGroupName('x' * 40).length, groupNameMax);
    });

    test('groups read oldest first, and two with one name are one group', () {
      final groups = groupsFrom([
        groupItem('w', 'Work', day: 2),
        groupItem('f1', 'Family', day: 1),
        groupItem('f2', 'family', day: 3),
        // A person's profile isn't a group.
        Memory(id: 'p', title: 'Mom', isProfile: true, createdAt: at(1), updatedAt: at(1)),
        // Nor is an ordinary item that happens to carry the mark.
        groupItem('x', 'Odd', day: 1).copyWith(isProfile: false),
      ]);
      expect(groups.map((g) => g.name), ['Family', 'Work']);
      expect(groups.first.id, 'f1');
      expect(groups.first.itemIds, {'f1', 'f2'});
      expect(groups.first.contains(['f2']), isTrue);
      expect(groupsOfPerson(groups, ['f2', 'gone']).map((g) => g.name), ['Family']);
    });

    test('memberships replace only themselves on a profile', () {
      var n = 0;
      final profile = Memory(
        id: 'p',
        title: 'Mom',
        isProfile: true,
        createdAt: at(1),
        updatedAt: at(1),
        metadata: const [MetaEntry(id: 'o', key: 'Other', value: 'kept')],
      );
      final inTwo = withMemberships(profile, ['a', 'b', 'a', ''], () => 'id${n++}');
      expect(membershipsOf(inTwo), ['a', 'b']);
      expect(inTwo.metadata.first.value, 'kept');
      expect(membershipsOf(withMemberships(inTwo, const [], () => 'x')), isEmpty);
      expect(membershipsOf(null), isEmpty);
    });
  });

  group('the vault', () {
    late ProviderContainer container;
    late Directory media;
    late VaultNotifier vault;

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
      media = await Directory.systemTemp.createTemp('vaulty_groups_test');
      AttachmentStore.supportDirectory = () async => media;
      AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
      initialSettings = const AppSettings(onboarded: true);
      container = ProviderContainer();
      container.listen(peopleRowProvider, (_, _) {}, fireImmediately: true);
      container.listen(tagsProvider, (_, _) {}, fireImmediately: true);
      container.listen(groupFilterProvider, (_, _) {}, fireImmediately: true);
      await container.read(vaultProvider.future);
      vault = container.read(vaultProvider.notifier);
      addTearDown(() async {
        container.dispose();
        await db.close();
        AttachmentStore.useKeyForTesting(null);
        try {
          await media.delete(recursive: true);
        } on Object {
          // Temp dirs are cleaned by the OS.
        }
      });
    });

    Future<List<Tag>> people() async {
      await container.read(tagsProvider.future);
      return container.read(peopleRowProvider);
    }

    Future<Tag> person(String name) async => (await people()).firstWhere((t) => t.name == name);

    List<String> groupsOf(Tag t) => [for (final g in container.read(personGroupsProvider(t.id))) g.name];

    test('a group is in the vault but never listed, counted or found', () async {
      final family = await vault.addGroup(' Family ');

      expect(family.name, 'Family');
      expect(container.read(groupsProvider).map((g) => g.name), ['Family']);
      expect(await container.read(vaultProvider.future), isEmpty);
      expect(await repository.search('Family'), isEmpty);
      expect(await people(), isEmpty);
      expect((await vault.snapshot()).single.isProfile, isTrue);
      // The same name again is the same group.
      expect((await vault.addGroup('family')).id, family.id);
      expect(container.read(groupsProvider).length, 1);
    });

    test('someone added with groups is in them; a person page sets them later', () async {
      final family = await vault.addGroup('Family');
      final work = await vault.addGroup('Work');

      final mom = await vault.addPerson('Mom', groups: {family.id});
      expect(groupsOf(mom), ['Family']);

      await vault.setPersonGroups(mom, {family.id, work.id});
      expect(groupsOf(mom), ['Family', 'Work']);

      await vault.setPersonGroups(mom, const {});
      expect(groupsOf(mom), isEmpty);
      // Still one profile, so Mom stays in the People row.
      expect((await vault.snapshot()).where((m) => m.isProfile && m.people.isNotEmpty).length, 1);
    });

    test('someone only a memory mentions gets a profile when put in a group', () async {
      await vault.save(memory('a', tags: const [Tag(id: 't-dad', name: 'Dad', kind: TagKind.person)]));
      final family = await vault.addGroup('Family');
      final dad = await person('Dad');

      await vault.setPersonGroups(dad, {family.id});

      expect(groupsOf(dad), ['Family']);
      expect((await people()).single.uses, 1, reason: 'the profile isn\'t counted as a memory');
      expect((await container.read(vaultProvider.future)).single.id, 'a');
    });

    test('picking a group narrows the People row, Coming up and the Radar', () async {
      final family = await vault.addGroup('Family');
      final mom = await vault.addPerson('Mom', groups: {family.id});
      final boss = await vault.addPerson('Priya');
      await vault.save(memory('cake', tags: [mom], inDays: 10));
      await vault.save(memory('review', tags: [boss], inDays: 5));
      await vault.save(memory('far', tags: [mom], inDays: 300));
      await vault.save(memory('gym', inDays: 3));

      GroupFilter filter() => container.read(groupFilterProvider);
      expect(filter().isAll, isTrue);
      expect(filter().memories(container.read(comingUpProvider)).map((m) => m.id), ['gym', 'review', 'cake']);

      container.read(selectedGroupProvider.notifier).select(family.id);
      expect(filter().group?.name, 'Family');
      expect(filter().people(await people()).map((t) => t.name), ['Mom']);
      expect(filter().memories(container.read(comingUpProvider)).map((m) => m.id), ['cake']);
      expect(filter().memories(container.read(radarProvider)).map((m) => m.id), ['cake', 'far']);

      // Deleted while picked: everything shows again.
      await vault.deleteGroup(family);
      expect(filter().isAll, isTrue);
      expect(container.read(selectedGroupProvider), isNull);
    });

    test('renaming a group keeps its people; a name another group has merges them', () async {
      final family = await vault.addGroup('Family');
      final relatives = await vault.addGroup('Relatives');
      final mom = await vault.addPerson('Mom', groups: {family.id});
      final aunt = await vault.addPerson('Aunt', groups: {relatives.id});

      final renamed = await vault.renameGroup(family, 'Home');
      expect(renamed.name, 'Home');
      expect(groupsOf(mom), ['Home']);

      await vault.renameGroup(relatives, 'home');
      final groups = container.read(groupsProvider);
      expect(groups.map((g) => g.name), ['Home']);
      expect(groupsOf(aunt), ['Home']);
      container.read(selectedGroupProvider.notifier).select(groups.single.id);
      expect(container.read(groupFilterProvider).people(await people()).map((t) => t.name).toSet(), {'Mom', 'Aunt'});
    });

    test('deleting a group keeps its people and their memories', () async {
      final family = await vault.addGroup('Family');
      final work = await vault.addGroup('Work');
      final mom = await vault.addPerson('Mom', groups: {family.id, work.id});
      await vault.save(memory('a', tags: [mom]));

      await vault.deleteGroup(family);

      expect(container.read(groupsProvider).map((g) => g.name), ['Work']);
      expect(groupsOf(mom), ['Work']);
      final profile = (await vault.snapshot()).singleWhere((m) => m.isProfile && m.people.isNotEmpty);
      expect(membershipsOf(profile), [work.id], reason: 'no detail is left pointing at a deleted group');
      expect((await people()).map((t) => t.name), ['Mom']);
      expect((await container.read(vaultProvider.future)).single.id, 'a');
    });

    test('merging two people keeps every group either was in', () async {
      final family = await vault.addGroup('Family');
      final friends = await vault.addGroup('Friends');
      final mom = await vault.addPerson('Mom', groups: {family.id});
      final mother = await vault.addPerson('Mother', groups: {friends.id});

      final survivor = await vault.updateTag(Tag(id: mother.id, name: 'Mom', kind: TagKind.person));

      expect(survivor, mom.id);
      expect(groupsOf(mom), ['Family', 'Friends']);
      expect((await vault.snapshot()).where((m) => m.isProfile && m.people.isNotEmpty).length, 1);
    });

    test('removing a person takes them out of their groups; the groups stay', () async {
      final family = await vault.addGroup('Family');
      final mom = await vault.addPerson('Mom', groups: {family.id});

      await vault.deleteTag(mom.id);

      expect(container.read(groupsProvider).map((g) => g.name), ['Family']);
      expect(container.read(membershipsProvider), isEmpty);
    });

    test('groups and who is in them come back from a backup', () async {
      final family = await vault.addGroup('Family');
      await vault.addPerson('Mom', groups: {family.id});
      final backup = await VaultBackup.export(
        memories: await vault.snapshot(),
        passphrase: 'correct horse battery',
        iterations: 10000,
      );
      await vault.deleteTag((await person('Mom')).id);
      await vault.deleteGroup(container.read(groupsProvider).single);
      expect(container.read(groupsProvider), isEmpty);

      await vault.restore(await VaultBackup.open(backup, 'correct horse battery'));

      expect(container.read(groupsProvider).map((g) => g.name), ['Family']);
      expect(groupsOf(await person('Mom')), ['Family']);
      expect(await container.read(vaultProvider.future), isEmpty);
    });
  });

  group('sync', () {
    Memory groupItem({String title = 'Family', DateTime? updated}) => Memory(
      id: 'g-family',
      title: title,
      isProfile: true,
      createdAt: at(1),
      updatedAt: updated ?? at(1),
      metadata: const [MetaEntry(id: 'm1', key: groupMarkKey, value: '1')],
    );
    Memory profile({List<String> groups = const ['g-family']}) => withMemberships(
      Memory(
        id: 'prof-mom',
        title: 'Mom',
        isProfile: true,
        createdAt: at(1),
        updatedAt: at(1),
        tags: const [Tag(id: 't-mom', name: 'Mom', kind: TagKind.person)],
      ),
      groups,
      () => 'meta-${groups.length}',
    );

    test('a group and a membership travel in an item, sealed like any other', () {
      final sent = ItemSync.decode(ItemSync.encode(groupItem()))!;
      expect(isGroupItem(sent), isTrue);
      expect(sent.title, 'Family');
      expect(membershipsOf(ItemSync.decode(ItemSync.encode(profile()))), ['g-family']);
    });

    test('another phone sees the same groups, the same people in them, and renames', () async {
      final server = FakeItemServer();
      final key = VaultCrypto.newKey();
      final a = FakePhone(server, key, name: 'a'), b = FakePhone(server, key, name: 'b');
      const uid = 'u1';
      a.put(groupItem());
      a.put(profile());
      await a.sync(uid);
      await b.sync(uid);

      final groups = groupsFrom(b.mine.values);
      expect(groups.map((g) => g.name), ['Family']);
      expect(groupsOfPerson(groups, membershipsOf(b.mine['prof-mom'])).single.name, 'Family');

      a.put(groupItem(title: 'Home', updated: at(2)));
      await a.sync(uid);
      final there = await b.sync(uid);
      expect(there.conflictCopies, 0);
      expect(groupsFrom(b.mine.values).single.name, 'Home');
    });
  });

  group('database', () {
    test('a vault from before groups opens with none, and takes one without an upgrade step', () async {
      final dir = await Directory.systemTemp.createTemp('vaulty_groups_db');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/v10.db';
      OpenDatabaseOptions options() => OpenDatabaseOptions(
        version: VaultDatabase.schemaVersion,
        onConfigure: VaultDatabase.onConfigure,
        onCreate: VaultDatabase.onCreate,
        onUpgrade: VaultDatabase.onUpgrade,
        onOpen: VaultDatabase.onOpen,
      );
      // Groups need no new column or table of their own (v11 is the photo
      // cache, which came later).
      expect(VaultDatabase.schemaVersion, 11);
      final before = await databaseFactoryFfi.openDatabase(path, options: options());
      VaultDatabase.useForTesting(before);
      const repo = MemoryRepository();
      await repo.save(
        Memory(
          id: 'prof',
          title: 'Mom',
          isProfile: true,
          createdAt: at(1),
          updatedAt: at(1),
          tags: const [Tag(id: 't-mom', name: 'Mom', kind: TagKind.person)],
        ),
      );
      await before.close();

      final db = await databaseFactoryFfi.openDatabase(path, options: options());
      VaultDatabase.useForTesting(db);
      final all = await repo.loadAll();
      expect(groupsFrom(all), isEmpty);
      expect(membershipsOf(all.single), isEmpty);
      await repo.save(
        Memory(
          id: 'g',
          title: 'Family',
          isProfile: true,
          createdAt: at(2),
          updatedAt: at(2),
          metadata: const [MetaEntry(id: 'm', key: groupMarkKey, value: '1')],
        ),
      );
      await repo.save(withMemberships(all.single, ['g'], () => 'mm'));
      final again = await repo.loadAll();
      expect(groupsFrom(again).single.name, 'Family');
      expect(membershipsOf(again.firstWhere((m) => m.id == 'prof')), ['g']);
      expect(await repo.search('Family'), isEmpty);
      await db.close();
    });
  });

  group('screens', () {
    const mom = Tag(id: 't-mom', name: 'Mom', kind: TagKind.person, uses: 1);
    const priya = Tag(id: 't-priya', name: 'Priya', kind: TagKind.person, uses: 1);
    final family = Memory(
      id: 'g-family',
      title: 'Family',
      isProfile: true,
      createdAt: at(1),
      updatedAt: at(1),
      metadata: const [MetaEntry(id: 'm1', key: groupMarkKey, value: '1')],
    );
    final momProfile = Memory(
      id: 'prof-mom',
      title: 'Mom',
      isProfile: true,
      createdAt: at(1),
      updatedAt: at(1),
      tags: const [mom],
      metadata: const [MetaEntry(id: 'm2', key: memberOfKey, value: 'g-family')],
    );

    Future<_Vault> pump(WidgetTester tester, Widget child, {List<Memory> hidden = const [], String? picked}) async {
      tester.view.physicalSize = const Size(412, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final vault = _Vault([
        memory('cake', tags: const [mom], inDays: 10),
        memory('review', tags: const [priya], inDays: 5),
      ], hidden);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(() => _Settings(AppSettings(onboarded: true, lastBackup: now))),
            vaultProvider.overrideWith(() => vault),
            tagsProvider.overrideWith((ref) async => const [mom, priya]),
            archivedProvider.overrideWith((ref) async => const []),
            upcomingEventsProvider.overrideWith((ref) async => const []),
            selectedGroupProvider.overrideWith(() => _Picked(picked)),
          ],
          child: MaterialApp(theme: AppTheme.build(Brightness.light), home: Scaffold(body: child)),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      return vault;
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }

    Widget home() => VaultHomeScreen(onOpenRadar: () {}, onOpenSearch: () {}, onOpenMe: () {});

    testWidgets('no groups: no chips, and the home screen is as before', (tester) async {
      await pump(tester, home());
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Family'), findsNothing);
      expect(find.text('Item review'), findsOneWidget);
      expect(find.text('Item cake'), findsOneWidget);
      await settle(tester);
    });

    testWidgets('picking a group on the chips narrows Up next, Coming up and People', (tester) async {
      await pump(tester, home(), hidden: [family, momProfile]);
      expect(find.text('Family'), findsOneWidget);
      expect(find.text('Edit'), findsOneWidget);
      // All: both people, and Priya's review is up next.
      expect(find.text('Priya'), findsWidgets);
      expect(find.text('Item review'), findsOneWidget);

      await tester.tap(find.text('Family'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Priya'), findsNothing);
      expect(find.text('Mom'), findsWidgets);
      expect(find.text('Item review'), findsNothing);
      expect(find.text('Item cake'), findsOneWidget);
      await settle(tester);
    });

    testWidgets('the Radar shows the picked group only, and says so when it has nothing', (tester) async {
      await pump(tester, const RadarScreen(), hidden: [family, momProfile], picked: 'g-family');
      expect(find.text('Item cake'), findsOneWidget);
      expect(find.text('Item review'), findsNothing);
      await settle(tester);

      final empty = family.copyWith(title: 'Family');
      await pump(tester, const RadarScreen(), hidden: [empty], picked: 'g-family');
      expect(find.text('Nothing on the radar for Family'), findsOneWidget);
      await settle(tester);
    });

    testWidgets('a person\'s page shows their groups, and the sheet changes them', (tester) async {
      final vault = await pump(tester, const TagScreen(tagId: 't-mom'), hidden: [family, momProfile]);
      expect(find.text('Family'), findsOneWidget);
      expect(find.text('Groups'), findsOneWidget);

      await tester.tap(find.text('Groups'));
      await tester.pumpAndSettle();
      expect(find.text('Mom’s groups'), findsOneWidget);
      expect(find.byType(GroupPicker), findsOneWidget);
      // Untick Family, save.
      await tester.tap(find.descendant(of: find.byType(GroupPicker), matching: find.text('Family')));
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(vault.groupsSet.single.person, 't-mom');
      expect(vault.groupsSet.single.groups, isEmpty);
      await settle(tester);
    });

    testWidgets('with no groups yet, the person sheet offers Family, Work and Friends', (tester) async {
      final vault = await pump(
        tester,
        Builder(
          builder: (context) => TextButton(onPressed: () => showAddPersonSheet(context), child: const Text('Open')),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      for (final name in suggestedGroups) {
        expect(find.text(name), findsOneWidget, reason: name);
      }
      await tester.tap(find.text('Work'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Priyanka');
      await tester.pump();
      await tester.ensureVisible(find.text('Add person'));
      await tester.tap(find.text('Add person'));
      await tester.pumpAndSettle();
      expect(vault.groupsMade, ['Work']);
      expect(vault.added.single.name, 'Priyanka');
      expect(vault.added.single.groups, {'made-Work'});
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
    });
  });
}

class _Settings extends SettingsNotifier {
  _Settings(this._initial);

  final AppSettings _initial;

  @override
  AppSettings build() => _initial;
}

class _Picked extends SelectedGroupNotifier {
  _Picked(this._initial);

  final String? _initial;

  @override
  String? build() => _initial;
}

/// The vault for screen tests: what it's given, and what was changed.
class _Vault extends VaultNotifier {
  _Vault(this._seed, this._hiddenSeed);

  final List<Memory> _seed;
  final List<Memory> _hiddenSeed;
  final groupsMade = <String>[];
  final added = <({String name, Set<String> groups})>[];
  final groupsSet = <({String person, Set<String> groups})>[];

  @override
  Future<List<Memory>> build() async => _seed;

  @override
  List<Memory> get profiles => _hiddenSeed;

  @override
  Future<PeopleGroup> addGroup(String name, {bool suggested = false}) async {
    groupsMade.add(name);
    return PeopleGroup(id: 'made-$name', name: name, itemIds: {'made-$name'});
  }

  @override
  Future<Tag> addPerson(String name, {Attachment? photo, Set<String> groups = const {}}) async {
    added.add((name: name.trim(), groups: groups));
    return Tag(id: 'new', name: name.trim(), kind: TagKind.person);
  }

  @override
  Future<void> setPersonGroups(Tag person, Set<String> groups) async {
    groupsSet.add((person: person.id, groups: groups));
  }
}
