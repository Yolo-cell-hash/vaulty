import 'dart:typed_data';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/models/people_groups.dart';
import 'package:vaulty/screens/capture/draft.dart';
import 'package:vaulty/screens/me_screen.dart';
import 'package:vaulty/screens/memory_detail_screen.dart';
import 'package:vaulty/screens/memory_editor_screen.dart';
import 'package:vaulty/screens/onboarding/onboarding_widgets.dart';
import 'package:vaulty/screens/radar_screen.dart';
import 'package:vaulty/screens/recovery_key_screen.dart';
import 'package:vaulty/screens/tag_screen.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/calendar_service.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/smart_parser.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/web_access.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/web/vault_view.dart' show matchesSearch, rowValue;
import 'package:vaulty/widgets/common.dart';
import 'package:vaulty/widgets/encrypted_image.dart';
import 'package:vaulty/widgets/person_widgets.dart';

/// The low-severity fixes from Round 15: #84, #85, #87, #88 and #89. The
/// search one (#86) is in database_test.dart.
void main() {
  final now = DateTime(2026, 12, 24);
  Memory item(String title, {List<MetaEntry> details = const [], bool secret = false, DateTime? due}) => Memory(
    id: title,
    title: title,
    metadata: details,
    isSensitive: secret,
    expiryDate: due,
    createdAt: now,
    updatedAt: now,
  );
  MetaEntry detail(String key, String value) => MetaEntry(id: key, key: key, value: value);

  /// Whether every surrogate in [s] has its other half.
  bool whole(String s) => String.fromCharCodes(s.runes).runes.every((r) => r < 0xD800 || r > 0xDFFF);

  group('emoji stay whole when a name is cut (#84)', () {
    const family = '👨‍👩‍👧‍👦';

    test('cutText never cuts a character, or goes over', () {
      expect(cutText('abc', 5), 'abc');
      expect(cutText('abcde', 3), 'abc');
      expect(cutText('ab🎉', 3), 'ab');
      expect(cutText('ab🎉', 4), 'ab🎉');
      expect(cutText('ab$family!', 9), 'ab', reason: 'a family is one character');
      expect(cutText('cafe\u0301s', 4), 'caf', reason: 'an accent stays with its letter');
      for (var max = 0; max < 40; max++) {
        final cut = cutText('Trip 🏝️ with $family and 🎉🎉🎉', max);
        expect(cut.length, lessThanOrEqualTo(max));
        expect(whole(cut), isTrue, reason: '$max');
      }
    });

    test('a group name keeps as many characters as its field takes', () {
      final long = '${'a' * 23}🎉';
      expect(cleanGroupName(long), long);
      expect(cleanGroupName('$long and more'), long);
      expect(cleanGroupName(' Our   family $family '), 'Our family $family');
      expect(cleanGroupName('a' * 30), 'a' * 24);
    });

    test('titles, calendar events and browser names', () {
      final parser = SmartParser(now: now);
      for (var pad = 40; pad < 52; pad++) {
        final title = parser.parseText('${'a' * pad}🎉🎉🎉🎉🎉🎉').title;
        expect(whole(title), isTrue, reason: title);
        expect(title, endsWith('…'));
        final event = memoryFromEvent(
          CalendarEvent(id: 'e', title: '${'b' * (pad + 30)}🎉🎉🎉🎉🎉🎉', date: now, calendarName: 'Home'),
        ).title;
        expect(whole(event), isTrue, reason: event);
        final code = WebLinkCode(linkId: 'link123', publicKey: Uint8List(32), label: '${'c' * pad}🎉🎉🎉🎉🎉🎉🎉🎉');
        final label = WebLinkCode.parse(code.encode())!.label;
        expect(whole(label), isTrue, reason: label);
        expect(label.length, lessThanOrEqualTo(WebLinkCode.maxLabel));
      }
    });
  });

  group('screens', () {
    late _Vault vault;

    Future<void> pump(
      WidgetTester tester,
      Widget home, {
      List<Memory> items = const [],
      List<Tag> tags = const [],
      Size size = const Size(412, 915),
      double text = 1,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      vault = _Vault(items);
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            settingsProvider.overrideWith(_Settings.new),
            vaultProvider.overrideWith(() => vault),
            tagsProvider.overrideWith((ref) async => tags),
            archivedProvider.overrideWith((ref) async => const <Memory>[]),
            biometricProvider.overrideWith((ref) async => Biometric.faceId),
          ],
          child: MaterialApp(theme: AppTheme.build(Brightness.light), home: home),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }

    testWidgets('the recovery key has no dead Close button, and leaving says why not (#85)', (tester) async {
      final key = RecoveryKey.generate();
      await pump(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(
              context,
            ).push<bool>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => RecoveryKeyScreen(recovery: key))),
            child: const Text('go'),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byType(CloseButton), findsNothing);
      expect(find.byType(BackButton), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Save your recovery key first. You won’t see it again.'), findsOneWidget);
      expect(find.byType(RecoveryKeyScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // From the check, Back shows the key again, like the arrow.
      await tester.ensureVisible(find.text('I’ve saved it'));
      await tester.tap(find.text('I’ve saved it'));
      await tester.pumpAndSettle();
      expect(find.text('Check you saved it'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(key.groups.first), findsWidgets);
      await finish(tester);
    });

    testWidgets('a template’s blank details aren’t saved (#87)', (tester) async {
      await pump(
        tester,
        MemoryEditorScreen(
          initial: item('Wi-Fi', details: [detail('Network', 'Home'), detail('Password', '')], secret: true),
          isNew: true,
        ),
      );
      await tester.tap(find.text('Save to vault'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(vault.saved.single.metadata.map((e) => (e.key, e.value)), [('Network', 'Home')]);
      await finish(tester);
    });

    testWidgets('blank details saved before aren’t shown (#87)', (tester) async {
      final size = item('Shoe size', details: [detail('Size', ''), detail('Brand', ' ')]);
      expect(size.headline, isNull);
      expect(rowValue(size), isNull);
      final wifi = item('Wi-Fi', details: [detail('Network', ''), detail('Password', 'x')], secret: true);
      expect(wifi.headline!.key, 'Password');

      await pump(tester, MemoryDetailScreen(memoryId: size.id), items: [size]);
      expect(find.text('Size'), findsNothing);
      expect(find.text('DETAILS'), findsNothing);
      await pump(tester, MemoryDetailScreen(memoryId: wifi.id), items: [wifi]);
      expect(find.text('Password'), findsOneWidget);
      expect(find.text('Network'), findsNothing);
      await finish(tester);
    });

    testWidgets('people in People & tags are round (#88)', (tester) async {
      const mom = Tag(id: 't-mom', name: 'Mom', kind: TagKind.person, uses: 1);
      await pump(
        tester,
        const ManageTagsScreen(),
        tags: const [
          mom,
          Tag(id: 't-car', name: 'car', kind: TagKind.tag),
        ],
      );
      expect(tester.getSize(find.byType(PersonAvatar)), const Size(28, 28));
      expect(tester.getSize(find.byType(Monogram)), const Size(28, 28));
      // With the row above it, which has a glyph.
      expect(tester.getTopLeft(find.text('Mom')).dx, tester.getTopLeft(find.text('Add a person')).dx);
      await finish(tester);
    });

    testWidgets('merging uses the name that stays, however it was typed (#89)', (tester) async {
      const joe = Tag(id: 't-joe', name: 'Joe', kind: TagKind.person, uses: 1);
      const joseph = Tag(id: 't-joseph', name: 'Joseph', kind: TagKind.person, uses: 1);
      await pump(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) =>
                TextButton(onPressed: () => showEditPersonSheet(context, joseph), child: const Text('Open')),
          ),
        ),
        tags: const [joe, joseph],
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'joe');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Merge'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Merged into Joe'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('large text keeps the numbers’ labels in one piece (#89)', (tester) async {
      // The test font's letters are all as wide as they're tall, so nothing
      // would fit as it does on a phone.
      await tester.runAsync(() async {
        for (final (family, files) in [
          ('InstrumentSans', ['InstrumentSans-400', 'InstrumentSans-500', 'InstrumentSans-600', 'InstrumentSans-700']),
          ('DMMono', ['DMMono-Regular', 'DMMono-Medium']),
        ]) {
          final loader = FontLoader(family);
          for (final f in files) {
            loader.addFont(rootBundle.load('assets/fonts/$f.ttf'));
          }
          await loader.load();
        }
      });
      // From long past to far off, so the longest countdowns are there too.
      final today = DateUtils.dateOnly(DateTime.now());
      final dated = [
        for (final days in [-400, -1, 0, 1, 12, 29, 200])
          item('Passport $days', due: DateUtils.addDaysToDate(today, days)),
      ];
      for (final (home, label) in [(const RadarScreen(), 'URGENT'), (const Scaffold(body: MeScreen()), 'Memories')]) {
        // The app draws text at up to twice its size.
        for (final text in [1.0, 1.5, 2.0]) {
          await pump(tester, home, items: dated, text: text, size: const Size(360, 800));
          final lines = tester
              .renderObject<RenderParagraph>(find.text(label))
              .getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: label.length))
              .map((b) => b.top)
              .toSet();
          expect(lines, hasLength(1), reason: '$label at ${text}x');
        }
      }
      // The labels keep apart, and the numbers stay level.
      final labels = ['Memories', 'Due in 30 days', 'People', 'Day streak'];
      for (var i = 1; i < labels.length; i++) {
        final (a, b) = (tester.getRect(find.text(labels[i - 1])), tester.getRect(find.text(labels[i])));
        expect(b.left - a.right, greaterThanOrEqualTo(5), reason: '${labels[i - 1]} and ${labels[i]} touch');
        expect(b.top, moreOrLessEquals(a.top, epsilon: 3));
      }
      await finish(tester);
    });

    testWidgets('a photo tile says what it is (#89)', (tester) async {
      final handle = tester.ensureSemantics();
      final photos = [
        for (final id in ['a', 'b']) Attachment(id: id, filePath: '', mimeType: 'image/jpeg'),
      ];
      await pump(
        tester,
        MemoryDetailScreen(memoryId: 'Lease'),
        items: [item('Lease').copyWith(attachments: photos)],
      );
      expect(find.byType(PhotoTile), findsNWidgets(2));
      expect(find.bySemanticsLabel(RegExp('^Photo 1 of 2')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('^Photo 2 of 2')), findsOneWidget);
      handle.dispose();
      await finish(tester);
    });
  });

  group('a settings row with a switch (#89)', () {
    Future<List<bool>> pump(WidgetTester tester) async {
      final turned = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, set) => SwitchRow(
                title: 'App lock',
                subtitle: 'Fingerprint or PIN to open',
                value: turned.lastOrNull ?? false,
                onChanged: (v) => set(() => turned.add(v)),
              ),
            ),
          ),
        ),
      );
      return turned;
    }

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('turns once per tap, on its text or on the switch ($platform)', (tester) async {
        final turned = await pump(tester);
        await tester.tap(find.text('App lock'));
        await tester.pumpAndSettle();
        expect(turned, [true]);
        await tester.tap(find.text('Fingerprint or PIN to open'));
        await tester.pumpAndSettle();
        expect(turned, [true, false]);
        await tester.tap(find.byType(Switch));
        await tester.pumpAndSettle();
        expect(turned, [true, false, true]);
      }, variant: TargetPlatformVariant.only(platform));
    }

    testWidgets('is one switch to a screen reader, not a button', (tester) async {
      final handle = tester.ensureSemantics();
      final turned = await pump(tester);
      final node = tester.getSemantics(find.text('App lock'));
      expect(node.label, 'App lock\nFingerprint or PIN to open');
      expect(node.flagsCollection.isToggled, isNot(Tristate.none));
      expect(node.flagsCollection.isButton, isFalse);
      tester.semantics.tap(find.semantics.byLabel(RegExp('App lock')));
      await tester.pumpAndSettle();
      expect(turned, [true]);
      handle.dispose();
    });
  });

  group('onboarding (#89)', () {
    Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(body: Center(child: child)),
      ),
    );

    testWidgets('the sample reminder comes at the time that was picked', (tester) async {
      await pump(tester, const NotificationPreview(minutes: 19 * 60));
      expect(find.text('19:00'), findsOneWidget);
      expect(find.text('9:00'), findsNothing);
    });

    testWidgets('a screen reader hears how far along it is', (tester) async {
      final handle = tester.ensureSemantics();
      await pump(tester, const StepProgress(step: 2, total: 7));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Step 2 of 7'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a button that’s off is announced as one', (tester) async {
      final handle = tester.ensureSemantics();
      await pump(tester, const VButton(label: 'Continue'));
      var flags = tester.getSemantics(find.byType(VButton)).flagsCollection;
      expect((flags.isButton, flags.isEnabled), (true, Tristate.isFalse));
      await pump(tester, VButton(label: 'Continue', onPressed: () {}));
      flags = tester.getSemantics(find.byType(VButton)).flagsCollection;
      expect((flags.isButton, flags.isEnabled), (true, Tristate.isTrue));
      handle.dispose();
    });
  });

  test('the website’s search treats hyphens as the app does (#86)', () {
    final wifi = item('Wi-Fi', details: [detail('Phone', '98765-43210')]);
    for (final q in ['wifi', 'Wi-Fi', 'wi-fi', '9876543210', 'phone']) {
      expect(matchesSearch(wifi, q), isTrue, reason: q);
    }
    expect(matchesSearch(item('Office WiFi'), 'wi-fi'), isTrue);
    expect(matchesSearch(wifi, 'wife'), isFalse);
  });

  group('a scanned document that runs out on a weekday (#89)', () {
    final parser = SmartParser(now: now); // A Thursday.
    for (final words in [
      'Valid till Friday',
      'Valid until Friday',
      'Valid until Friday 5 March 2027',
      'Expires on Friday',
    ]) {
      test(words, () {
        final r = parser.parseOcr('INSURANCE POLICY\nAnnual premium 9,000\n$words');
        expect((r.recurrence, r.category), (Recurrence.none, MemoryCategory.expiryDoc));
        expect(r.expiry, words.contains('March') ? DateTime(2027, 3, 5) : DateTime(2026, 12, 25));
      });
    }

    test('one that renews still repeats', () {
      final r = parser.parseOcr('MEMBERSHIP\nMonthly fee 900\nRent paid until Friday');
      expect(r.recurrence, Recurrence.monthly);
    });

    test('the weekday after "due" wins over another date', () {
      final r = parser.parseText('Invoice dated 5 Jan 2027, due Friday');
      expect(r.expiry, DateTime(2026, 12, 25));
    });
  });
}

class _Settings extends SettingsNotifier {
  @override
  AppSettings build() => const AppSettings(onboarded: true, name: 'Sam');
}

class _Vault extends VaultNotifier {
  _Vault(this.items);
  final List<Memory> items;
  final saved = <Memory>[];

  @override
  Future<List<Memory>> build() async => items;

  @override
  Future<void> save(Memory memory, {bool clearConflict = false}) async => saved.add(memory);

  @override
  Future<String> updateTag(Tag tag, {bool confirmed = false, String? mergeInto}) async => mergeInto ?? tag.id;

  @override
  Future<void> setPersonGroups(Tag person, Set<String> groups) async {}
}
