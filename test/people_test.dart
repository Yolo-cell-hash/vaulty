import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/tag_screen.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/backup_service.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/encrypted_image.dart';
import 'package:vaulty/widgets/person_widgets.dart';
import 'package:vaulty/widgets/tag_widgets.dart';

import 'support/sync_fakes.dart';

/// People can be added from the People row with a photo, and a person's page
/// adds a birthday, a date, a fact, a size or a photo for them in place.
///
/// A person's photo lives on a hidden profile item, so it is encrypted,
/// synced, backed up and restored like any photo, and nothing lists it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  final photoBytes = Uint8List.fromList(List.generate(64, (i) => i));
  DateTime at(int day) => DateTime.utc(2026, 12, day, 9);

  Memory memory(String id, {List<Tag> tags = const []}) =>
      Memory(id: id, title: 'Item $id', createdAt: at(1), updatedAt: at(1), tags: tags);

  group('the vault', () {
    late ProviderContainer container;
    late Directory media;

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
      media = await Directory.systemTemp.createTemp('vaulty_people_test');
      AttachmentStore.supportDirectory = () async => media;
      AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
      initialSettings = const AppSettings(onboarded: true);
      container = ProviderContainer();
      // Kept alive the way the home screen keeps them.
      container.listen(peopleRowProvider, (_, _) {}, fireImmediately: true);
      container.listen(tagsProvider, (_, _) {}, fireImmediately: true);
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

    bool fileExists(String photoId) => File(p.join(media.path, 'vault_media', '$photoId.vault')).existsSync();

    Future<List<Tag>> people() async {
      await container.read(tagsProvider.future);
      return container.read(peopleRowProvider);
    }

    Future<List<Memory>> profiles(VaultNotifier vault) async =>
        (await vault.snapshot()).where((m) => m.isProfile).toList();

    test('someone added from the People row shows in the row and nowhere else', () async {
      await container.read(vaultProvider.future);
      final vault = container.read(vaultProvider.notifier);

      final person = await vault.addPerson('  Khushboo ');

      expect(person.name, 'Khushboo');
      expect((await people()).map((t) => t.name), ['Khushboo']);
      // Not a memory: not listed, counted or found.
      expect(await container.read(vaultProvider.future), isEmpty);
      expect((await container.read(tagsProvider.future)).single.uses, 0);
      expect(await repository.search('Khushboo'), isEmpty);
      // But it is in the vault, so sync and backups carry it.
      final profile = (await profiles(vault)).single;
      expect(profile.people.single.id, person.id);
    });

    test('a person\'s photo shows for them; changing or removing it deletes the old file', () async {
      await container.read(vaultProvider.future);
      final vault = container.read(vaultProvider.notifier);
      final first = await AttachmentStore.importBytes(photoBytes, id: 'p1');

      final mom = await vault.addPerson('Mom', photo: first);
      expect(container.read(personPhotoProvider(mom.id))?.id, 'p1');

      final second = await AttachmentStore.importBytes(photoBytes, id: 'p2');
      await vault.setPersonPhoto(mom, second);
      expect(container.read(personPhotoProvider(mom.id))?.id, 'p2');
      expect(fileExists('p1'), isFalse);
      expect(fileExists('p2'), isTrue);
      expect(await AttachmentStore.read(container.read(personPhotoProvider(mom.id))!), photoBytes);

      await vault.setPersonPhoto(mom, null);
      expect(container.read(personPhotoProvider(mom.id)), isNull);
      expect(fileExists('p2'), isFalse);
      // Still one profile, so Mom stays in the People row.
      expect((await profiles(vault)).length, 1);
      expect((await people()).map((t) => t.name), ['Mom']);
    });

    test('adding someone already there gives them the photo instead of a second person', () async {
      await container.read(vaultProvider.future);
      final vault = container.read(vaultProvider.notifier);
      await vault.save(memory('a', tags: const [Tag(id: 't-mom', name: 'Mom', kind: TagKind.person)]));
      final photo = await AttachmentStore.importBytes(photoBytes, id: 'p1');

      final again = await vault.addPerson('mom', photo: photo);

      expect(again.id, 't-mom');
      expect((await people()).single.uses, 1, reason: 'the profile isn\'t counted as a memory');
      expect(container.read(personPhotoProvider('t-mom'))?.id, 'p1');
      // Adding them once more without a photo keeps the one they have.
      await vault.addPerson('Mom');
      expect(container.read(personPhotoProvider('t-mom'))?.id, 'p1');
      expect((await profiles(vault)).length, 1);
    });

    test('removing a person removes their profile and photo, and keeps their memories', () async {
      await container.read(vaultProvider.future);
      final vault = container.read(vaultProvider.notifier);
      final photo = await AttachmentStore.importBytes(photoBytes, id: 'p1');
      final mom = await vault.addPerson('Mom', photo: photo);
      await vault.save(memory('a', tags: [mom]));

      await vault.deleteTag(mom.id);

      expect(await profiles(vault), isEmpty);
      expect(fileExists('p1'), isFalse);
      expect(await people(), isEmpty);
      final left = (await container.read(vaultProvider.future)).single;
      expect(left.id, 'a');
      expect(left.tags, isEmpty);
    });

    test('merging two people keeps one profile: the one with a photo', () async {
      await container.read(vaultProvider.future);
      final vault = container.read(vaultProvider.notifier);
      final photo = await AttachmentStore.importBytes(photoBytes, id: 'p1');
      final mom = await vault.addPerson('Mom', photo: photo);
      final mother = await vault.addPerson('Mother');

      final survivor = await vault.updateTag(Tag(id: mother.id, name: 'Mom', kind: TagKind.person));

      expect(survivor, mom.id);
      final left = (await profiles(vault)).single;
      expect(left.attachments.single.id, 'p1');
      expect((await people()).map((t) => t.name), ['Mom']);
    });

    test('a profile comes back from a backup as a profile, with its photo', () async {
      await container.read(vaultProvider.future);
      final vault = container.read(vaultProvider.notifier);
      final photo = await AttachmentStore.importBytes(photoBytes, id: 'p1');
      await vault.addPerson('Mom', photo: photo);
      final backup = await VaultBackup.export(
        memories: await vault.snapshot(),
        passphrase: 'correct horse battery',
        iterations: 10000,
      );
      // Lost from this phone, then restored from the file.
      await vault.deleteTag((await people()).single.id);
      expect(await people(), isEmpty);
      expect(fileExists('p1'), isFalse);
      await vault.restore(await VaultBackup.open(backup, 'correct horse battery'));

      final person = (await people()).single;
      expect(person.name, 'Mom');
      expect(await AttachmentStore.read(container.read(personPhotoProvider(person.id))!), photoBytes);
      expect(await container.read(vaultProvider.future), isEmpty);
    });
  });

  group('sync and backups', () {
    Memory profile({String id = 'prof', DateTime? updated, String title = 'Mom'}) => Memory(
      id: id,
      title: title,
      isProfile: true,
      createdAt: at(1),
      updatedAt: updated ?? at(1),
      tags: const [Tag(id: 't1', name: 'Mom', kind: TagKind.person)],
    );

    test('the profile mark travels in an item and in a backup; other items don\'t carry it', () {
      final json = VaultBackup.memoryToJson(profile(), const {});
      expect(json['isProfile'], isTrue);
      expect(VaultBackup.memoryFromJson(json).isProfile, isTrue);
      expect(VaultBackup.memoryToJson(memory('a'), const {}).containsKey('isProfile'), isFalse);
      expect(VaultBackup.memoryFromJson(VaultBackup.memoryToJson(memory('a'), const {})).isProfile, isFalse);
      expect(ItemSync.decode(ItemSync.encode(profile()))!.isProfile, isTrue);
    });

    test('every phone picks the same profile and the same photo, whatever order it holds them in', () {
      Attachment photo(String id) => Attachment(id: id, filePath: '$id.vault', mimeType: 'image/jpeg');
      final one = profile(id: 'b').copyWith(attachments: [photo('x')]);
      final two = profile(id: 'a').copyWith(attachments: [photo('y')]);
      expect(profileFor([one, two])!.id, 'a');
      expect(profileFor([two, one])!.id, 'a');
      // A photo beats none, and a newer one beats an older one.
      expect(profileFor([profile(id: 'a', updated: at(5)), one])!.id, 'b');
      expect(profileFor([two, one.copyWith(updatedAt: at(5))])!.id, 'b');

      final merged = profile().copyWith(attachments: [photo('q'), photo('p')]);
      expect(avatarOf(merged)!.id, 'p');
      expect(avatarOf(merged.copyWith(attachments: [photo('p'), photo('q')]))!.id, 'p');
      expect(avatarOf(profile()), isNull);
      expect(avatarOf(null), isNull);
    });

    test('a profile changed on two phones settles on one, with no conflict copy', () async {
      final server = FakeItemServer();
      final key = VaultCrypto.newKey();
      final a = FakePhone(server, key, name: 'a'), b = FakePhone(server, key, name: 'b');
      const uid = 'u1';
      a.put(profile());
      await a.sync(uid);
      await b.sync(uid);
      expect(b.mine['prof']!.isProfile, isTrue);

      a.put(profile(title: 'Mom A', updated: at(2)));
      b.put(profile(title: 'Mom B', updated: at(3)));
      await a.sync(uid);
      final there = await b.sync(uid);

      expect(there.conflictCopies, 0);
      expect(b.marks, isEmpty);
      expect(b.mine.keys, ['prof']);
      expect(b.mine['prof']!.title, 'Mom A', reason: 'the server\'s copy stands');
    });
  });

  group('screens', () {
    const mom = Tag(id: 't-mom', name: 'Mom', kind: TagKind.person, uses: 1);

    Future<_People> pump(
      WidgetTester tester,
      Widget child, {
      List<Memory> items = const [],
      bool hideValues = false,
      List<Tag> tags = const [mom],
    }) async {
      tester.view.physicalSize = const Size(412, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final vault = _People(items);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(() => _Settings(AppSettings(onboarded: true, hideValues: hideValues))),
            vaultProvider.overrideWith(() => vault),
            tagsProvider.overrideWith((ref) async => tags),
            archivedProvider.overrideWith((ref) async => const []),
          ],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: child,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      return vault;
    }

    testWidgets('the People row starts with a New bubble that adds someone', (tester) async {
      final vault = await pump(tester, const Scaffold(body: PeopleStrip(people: [mom])));

      final bubbles = tester.getTopLeft(find.text('New')).dx;
      expect(bubbles, lessThan(tester.getTopLeft(find.text('Mom')).dx), reason: 'New comes first');

      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();
      expect(find.text('Add a person'), findsWidgets);
      expect(find.widgetWithText(TextField, 'Name, like Mom or Joe'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Khushboo');
      await tester.pump();
      await tester.tap(find.text('Add person'));
      await tester.pumpAndSettle();
      expect(vault.added, ['Khushboo']);
      expect(find.byType(PersonSheet), findsNothing);
      expect(find.text('Added Khushboo'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('renaming someone to a name already here asks before merging (#68)', (tester) async {
      const raj = Tag(id: 't-raj', name: 'Raj', kind: TagKind.person, uses: 1);
      final vault = await pump(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showModalBottomSheet<Tag>(
                context: context,
                isScrollControlled: true,
                builder: (_) => const PersonSheet(person: raj),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
        tags: const [mom, raj],
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Mom');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Merge Raj into Mom?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(vault.renamed, isEmpty, reason: 'nothing merged without a yes');

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Merge'));
      await tester.pumpAndSettle();
      expect(vault.renamed, ['Mom']);
      expect(vault.mergedInto, ['t-mom'], reason: 'into the person asked about, by id');
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('a picked photo is shown before saving and goes with the new person', (tester) async {
      final vault = await pump(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showModalBottomSheet<Tag>(
                context: context,
                isScrollControlled: true,
                builder: (_) => PersonSheet(
                  pickPhotoForTest: () async => const Attachment(id: 'picked', filePath: '', mimeType: 'image/jpeg'),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add a photo').last);
      await tester.pump();
      expect(find.text('Change photo'), findsOneWidget);
      expect(find.text('Remove photo'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Gaurang');
      await tester.pump();
      await tester.tap(find.text('Add person'));
      await tester.pumpAndSettle();
      expect(vault.added, ['Gaurang']);
      expect(vault.photos, ['picked']);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('a person\'s page adds a birthday, a date, a fact, a size or a photo in place', (tester) async {
      await pump(
        tester,
        const TagScreen(tagId: 't-mom'),
        items: [memory('a', tags: const [mom])],
      );

      for (final chip in ['Birthday', 'Date', 'Fact', 'Size', 'Photo', 'Type it']) {
        expect(find.text(chip), findsOneWidget, reason: chip);
      }
      final semantics = tester.ensureSemantics();
      await tester.pump();
      expect(find.bySemanticsLabel(RegExp('Add a photo of Mom')), findsOneWidget);
      semantics.dispose();

      await tester.tap(find.text('Add something for Mom'));
      await tester.pumpAndSettle();
      expect(find.text('Add for Mom'), findsOneWidget);
      for (final row in ['Birthday', 'A date', 'A fact', 'A size', 'A photo', 'Just say it']) {
        expect(find.text(row), findsWidgets, reason: row);
      }
    });

    testWidgets('with the home screen\'s eye closed, a person\'s photos are covered tiles', (tester) async {
      final withPhoto = memory('a', tags: const [mom]).copyWith(
        attachments: const [Attachment(id: 'ph', filePath: '', mimeType: 'image/jpeg')],
      );
      await pump(tester, const TagScreen(tagId: 't-mom'), items: [withPhoto], hideValues: true);
      final semantics = tester.ensureSemantics();
      await tester.pump();
      expect(find.text('Photos'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Hidden photo on Item a')), findsOneWidget);
      expect(find.byType(EncryptedImage), findsNothing);
      semantics.dispose();
    });

    test('what each kind starts with', () {
      final birthday = personDraft(mom, PersonAddKind.birthday)!;
      expect(birthday.title, 'Mom’s birthday');
      expect(birthday.recurrence, Recurrence.yearly);
      expect(birthday.isOccasion, isTrue);
      expect(birthday.people.single.id, 't-mom');

      final size = personDraft(mom, PersonAddKind.size)!;
      expect(size.category, MemoryCategory.measurement);
      expect(size.metadata.map((e) => e.key), ['Size', 'Brand']);

      expect(personDraft(mom, PersonAddKind.fact)!.category, MemoryCategory.staticFact);
      expect(personDraft(mom, PersonAddKind.date)!.people.single.id, 't-mom');
      expect(personDraft(mom, PersonAddKind.photo), isNull);
      expect(photoTitle(mom), 'Photo of Mom', reason: 'not just "Mom" (#68)');
      expect(personDraft(mom, PersonAddKind.typed), isNull);
    });
  });
}

class _Settings extends SettingsNotifier {
  _Settings(this._initial);
  final AppSettings _initial;

  @override
  AppSettings build() => _initial;
}

/// The vault for screen tests: what it's given, and the people added.
class _People extends VaultNotifier {
  _People(this._seed);

  final List<Memory> _seed;
  final added = <String>[];
  final photos = <String>[];
  final renamed = <String>[];
  final mergedInto = <String?>[];

  @override
  Future<List<Memory>> build() async => _seed;

  @override
  Future<Tag> addPerson(String name, {Attachment? photo, Set<String> groups = const {}}) async {
    added.add(name.trim());
    if (photo != null) photos.add(photo.id);
    return Tag(id: 'new', name: name.trim(), kind: TagKind.person);
  }

  @override
  Future<String> updateTag(Tag tag, {bool confirmed = false, String? mergeInto}) async {
    renamed.add(tag.name);
    mergedInto.add(mergeInto);
    return tag.name == 'Mom' ? 't-mom' : tag.id;
  }

  @override
  Future<void> setPersonGroups(Tag person, Set<String> groups) async {}
}
