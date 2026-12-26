import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/analytics.dart';
import 'package:vaulty/services/consent_region.dart';
import 'package:vaulty/services/firebase_ios.dart';
import 'package:vaulty/services/pdf_file.dart';
import 'package:vaulty/services/personalization.dart';
import 'package:vaulty/services/plan.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/usage_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/flow_sheet.dart';
import 'package:vaulty/widgets/usage_sheet.dart';

/// Usage data: nothing leaves without permission, and nothing from the vault
/// ever does.
class _Recorder implements UsageSink {
  final sent = <String>[];
  bool fail = false;

  List<String> get screens => [
    for (final s in sent)
      if (s.startsWith('screen ')) s.substring(7),
  ];

  Future<void> _add(String s) async {
    if (fail) throw StateError('offline');
    sent.add(s);
  }

  @override
  Future<void> setEnabled(bool on, {required bool forget}) =>
      _add('${on ? 'on' : 'off'}${forget ? ' and forget' : ''}');

  @override
  Future<void> screen(String name) => _add('screen $name');

  @override
  Future<void> event(String name, Map<String, String> details) => _add('$name $details');

  @override
  Future<void> property(String name, String value) => _add('$name=$value');
}

Future<void> settle() async {
  await Future<void>.delayed(Duration.zero);
  await Analytics.idle;
}

Memory item({
  MemoryCategory category = MemoryCategory.expiryDoc,
  DateTime? expiry,
  bool secret = false,
  Recurrence recurrence = Recurrence.none,
}) => Memory(
  id: 'id-PRIVATE',
  title: 'PRIVATE title',
  rawContent: 'PRIVATE notes',
  category: category,
  isSensitive: secret,
  expiryDate: expiry,
  recurrence: recurrence,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  metadata: const [MetaEntry(id: 'm', key: 'PRIVATE key', value: 'PRIVATE value')],
  attachments: const [Attachment(id: 'a', filePath: '/PRIVATE.jpg', mimeType: 'image/jpeg')],
  tags: const [Tag(id: 't', name: 'PRIVATE person', kind: TagKind.person)],
);

/// One of everything that can be reported.
List<UsageEvent> everyEvent() => [
  for (final s in CaptureSource.values) UsageEvent.captureStarted(s),
  for (final t in TemplateKind.values) UsageEvent.captureStarted(CaptureSource.template, template: t),
  for (final r in ScanResult.values) UsageEvent.scanFinished(r),
  for (final c in MemoryCategory.values) ...[
    UsageEvent.itemAdded(item(category: c, expiry: DateTime(2031, 3, 15)), CaptureSource.typed),
    UsageEvent.itemEdited(item(category: c, secret: true, recurrence: Recurrence.yearly)),
  ],
  UsageEvent.editDiscarded(isNew: true),
  UsageEvent.itemDeleted(),
  UsageEvent.deleteUndone(),
  UsageEvent.itemArchived(archived: true),
  UsageEvent.itemArchived(archived: false),
  for (final fromReminder in [true, false]) UsageEvent.itemRenewed(fromReminder: fromReminder),
  for (final r in PdfImportResult.values) UsageEvent.pdfImported(r, scanned: true),
  UsageEvent.pdfAdded(isNew: true),
  for (final r in PdfRefusal.values) UsageEvent.pdfRefused(r),
  for (final r in PdfResult.values) UsageEvent.pdfOpened(r, hadPassword: false, downloaded: true),
  for (final b in ReminderButton.values)
    for (final days in [-3, 0, 1, 30]) UsageEvent.reminderButton(b, daysLeft: days, snoozed: true),
  UsageEvent.secretRevealed(),
  UsageEvent.detailCopied(),
  UsageEvent.searched(found: 0),
  UsageEvent.searchExampleUsed(),
  UsageEvent.personRenamed(),
  UsageEvent.personRemoved(),
  UsageEvent.personAdded(withPhoto: true),
  UsageEvent.personPhotoChanged(removed: true),
  UsageEvent.groupAdded(suggested: true),
  UsageEvent.groupRenamed(),
  UsageEvent.groupRemoved(),
  UsageEvent.personGroupsChanged(groups: 2),
  UsageEvent.groupPicked(all: false),
  UsageEvent.calendarAccess(granted: false),
  UsageEvent.calendarImported(picked: 12),
  UsageEvent.calendarSync(on: true),
  UsageEvent.calendarOnRadar(on: true),
  UsageEvent.calendarEventOpened(),
  for (final k in NudgeKind.values) UsageEvent.notificationOpened(k, snoozed: true),
  UsageEvent.remindersChanged(),
  UsageEvent.appLock(on: true),
  for (final t in ThemeMode.values) UsageEvent.themeChanged(t),
  UsageEvent.vaultDeletedAll(),
  for (final m in SignInMethod.values) UsageEvent.signedIn(m),
  UsageEvent.signedOut(),
  UsageEvent.accountDeleted(),
  for (final p in PlanPeriod.values) UsageEvent.planPicked(p),
  UsageEvent.planStarted(restored: false),
  UsageEvent.inviteShared(),
  UsageEvent.inviteEntered(),
  UsageEvent.rateTapped(),
  UsageEvent.updateCheckTapped(),
  UsageEvent.updatePutOff(),
  for (final g in UsageGoal.values) UsageEvent.goalPicked(g),
  UsageEvent.onboardingFinished(goals: 3, appLock: true),
];

void main() {
  late _Recorder sink;

  setUp(() {
    Analytics.reset(sink = _Recorder());
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('what is sent', () {
    test('never includes anything from the vault', () {
      final vault = [item(expiry: DateTime(2031, 3, 15)), item(secret: true)];
      final profile = usageProfile(AppSettings(name: 'PRIVATE name', goals: Goals.all), vault, people: 1);
      final all = '${everyEvent()} $profile';
      expect(all, isNot(contains('PRIVATE')));
      expect(all, isNot(contains('2031')));
      expect(all, isNot(contains('2026')));
    });

    test('refuses text, so a title or a search has no way through', () {
      expect(() => usageValue('Passport'), throwsArgumentError);
      expect(() => usageValue(DateTime(2031)), throwsArgumentError);
    });

    test('fits the limits Google Analytics sets, or it would be dropped', () {
      final name = RegExp(r'^[a-z][a-z0-9_]*$');
      const reserved = ['firebase_', 'google_', 'ga_'];
      for (final e in everyEvent()) {
        for (final n in [e.name, ...e.details.keys]) {
          expect(n, matches(name));
          expect(n.length, lessThanOrEqualTo(40));
          expect(reserved.any(n.startsWith), isFalse);
        }
        for (final v in e.details.values) {
          expect(v.length, lessThanOrEqualTo(100));
        }
        // These carry shopping carts and ad campaigns.
        expect(e.details.keys, isNot(anyOf(contains('items'), contains('source'), contains('campaign'))));
      }
      for (final p in UsageProperty.values) {
        final n = usageValue(p);
        expect(n, matches(name));
        expect(n.length, lessThanOrEqualTo(24));
      }
      expect(UsageProperty.values.length, lessThanOrEqualTo(25));
    });

    test('counts are ranges', () {
      expect([0, 1, 3, 4, 10, 11, 30, 31, 100, 101, 5000].map(countRange), [
        '0', '1-3', '1-3', '4-10', '4-10', '11-30', '11-30', '31-100', '31-100', 'over 100', 'over 100', //
      ]);
    });

    test('an item is its category and the features it uses', () {
      final event = UsageEvent.itemAdded(
        item(expiry: DateTime(2031), recurrence: Recurrence.yearly),
        CaptureSource.camera,
      );
      expect(event.name, 'item_added');
      expect(event.details, {
        'added_by': 'camera',
        'category': 'expiry_doc',
        'has_date': 'yes',
        'repeats': 'yearly',
        'is_secret': 'no',
        'has_photo': 'yes',
        'has_pdf': 'no',
        'has_person_or_tag': 'yes',
      });
    });

    test('a PDF is told apart from a photo, and never named', () {
      const pdf = Attachment(id: 'p', filePath: 'p.vault', mimeType: Attachment.pdfType, name: 'PRIVATE.pdf');
      final event = UsageEvent.itemEdited(item().copyWith(attachments: const [pdf]));
      expect((event.details['has_photo'], event.details['has_pdf']), ('no', 'yes'));
      expect('$event', isNot(contains('PRIVATE')));
      final profile = usageProfile(const AppSettings(), [
        item().copyWith(attachments: const [pdf]),
        item(),
      ], people: 0);
      expect((profile[UsageProperty.photoCount], profile[UsageProperty.pdfCount]), ('1-3', '1-3'));
    });

    test('a reminder button says which, and roughly how long was left', () {
      Map<String, String> details(int days) =>
          UsageEvent.reminderButton(ReminderButton.remindTomorrow, daysLeft: days, snoozed: false).details;
      expect(details(30), {'button': 'remind_tomorrow', 'days_left': '11-30', 'is_snoozed': 'no'});
      expect(details(0)['days_left'], '0');
      expect(details(-2)['days_left'], 'passed');
    });

    test('a vault is rough numbers and which features are on', () {
      final profile = usageProfile(const AppSettings(goals: [Goals.people, Goals.sizes], calendarSync: true), [
        for (var i = 0; i < 12; i++) item(expiry: i < 2 ? DateTime(2031) : null),
      ], people: 0);
      expect(profile[UsageProperty.itemCount], '11-30');
      expect(profile[UsageProperty.datedCount], '1-3');
      expect(profile[UsageProperty.peopleCount], '0');
      expect(profile[UsageProperty.calendarSync], 'yes');
      expect(profile[UsageProperty.calendarOnRadar], 'no');
      expect(profile[UsageProperty.mainGoal], 'people');
    });

    test('every goal and stored label match up', () {
      expect(Goals.all.map(UsageEvent.goal), UsageGoal.values);
      expect(UsageEvent.goal('An old one'), isNull);
    });
  });

  group('permission', () {
    void useApp() {
      Analytics.show(AppScreen.vault);
      Analytics.track(UsageEvent.rateTapped());
      Analytics.describe(const {UsageProperty.itemCount: '1-3'});
    }

    test('nothing is sent before there is an answer', () async {
      useApp();
      await settle();
      expect(sink.sent, isEmpty);
    });

    test('nothing is sent after a no', () async {
      Analytics.setEnabled(false);
      useApp();
      await settle();
      expect(sink.sent, ['off']);
    });

    test('a yes starts from here, without what came before', () async {
      useApp();
      Analytics.setEnabled(true);
      await settle();
      expect(sink.sent, ['on', 'item_count=1-3', 'screen vault']);
    });

    test('turning it off stops at once and forgets this install', () async {
      Analytics.setEnabled(true);
      useApp();
      Analytics.setEnabled(false);
      useApp();
      await settle();
      expect(sink.sent.last, 'off and forget');
      expect(sink.sent.where((s) => s.startsWith('rate_tapped')), hasLength(1));
    });

    test('a failure is never the app’s problem', () async {
      sink.fail = true;
      Analytics.setEnabled(true);
      useApp();
      await settle();
      sink.fail = false;
      Analytics.track(UsageEvent.rateTapped());
      await settle();
      expect(sink.sent.last, startsWith('rate_tapped'));
    });

    test('the profile is only sent when it changes', () async {
      Analytics.setEnabled(true);
      Analytics.describe(const {UsageProperty.itemCount: '1-3', UsageProperty.theme: 'dark'});
      Analytics.describe(const {UsageProperty.itemCount: '4-10', UsageProperty.theme: 'dark'});
      await settle();
      expect(sink.sent, ['on', 'item_count=1-3', 'theme=dark', 'item_count=4-10']);
    });
  });

  group('who is asked first', () {
    test('Europe, by the phone’s region', () {
      for (final country in ['DE', 'fr', 'IE', 'GB', 'NO', 'IS', 'LI', 'CH', 'RE']) {
        expect(
          mustAskFirst(country: country, timeZone: 'Asia/Kolkata'),
          isTrue,
          reason: country,
        );
      }
    });

    test('or by its time zone, since the region often follows the language', () {
      expect(mustAskFirst(country: 'US', timeZone: 'Europe/Berlin'), isTrue);
      expect(mustAskFirst(country: 'US', timeZone: 'Atlantic/Canary'), isTrue);
    });

    test('and anywhere that can’t be told', () {
      expect(mustAskFirst(country: null, timeZone: 'Asia/Kolkata'), isTrue);
      expect(mustAskFirst(country: '', timeZone: null), isTrue);
    });

    test('not elsewhere', () {
      final before = DateTime.utc(2026, 12, 20);
      expect(mustAskFirst(country: 'IN', timeZone: 'Asia/Kolkata', now: before), isFalse);
      expect(mustAskFirst(country: 'US', timeZone: 'America/New_York', now: before), isFalse);
      expect(mustAskFirst(country: 'US', timeZone: null, now: before), isFalse);
      // Nor after India starts asking.
      final after = DateTime.utc(2028);
      expect(mustAskFirst(country: 'US', timeZone: 'America/New_York', now: after), isFalse);
      expect(mustAskFirst(country: 'JP', timeZone: 'Asia/Tokyo', now: after), isFalse);
    });

    group('India, from 13 May 2027 IST', () {
      // 12 May 2027 23:59:59 and 13 May 2027 00:00 in India.
      final lastMomentBefore = DateTime.utc(2027, 5, 12, 18, 29, 59);
      final start = DateTime.utc(2027, 5, 12, 18, 30);

      test('the date is midnight in India', () {
        expect(indiaAsksFrom, start);
        expect(indiaAsksFrom.add(const Duration(hours: 5, minutes: 30)), DateTime.utc(2027, 5, 13));
      });

      test('isn’t asked before the date', () {
        expect(mustAskFirst(country: 'IN', timeZone: 'Asia/Kolkata', now: lastMomentBefore), isFalse);
        expect(mustAskFirst(country: 'in', timeZone: null, now: lastMomentBefore), isFalse);
        expect(mustAskFirst(country: 'US', timeZone: 'Asia/Kolkata', now: lastMomentBefore), isFalse);
        expect(mustAskFirst(country: 'US', timeZone: 'Asia/Calcutta', now: lastMomentBefore), isFalse);
      });

      test('is asked on and after the date, by region', () {
        for (final now in [start, start.add(const Duration(days: 400))]) {
          expect(
            mustAskFirst(country: 'IN', timeZone: 'Asia/Kolkata', now: now),
            isTrue,
            reason: '$now',
          );
          expect(
            mustAskFirst(country: 'in', timeZone: null, now: now),
            isTrue,
            reason: '$now',
          );
          expect(
            mustAskFirst(country: 'IN', timeZone: 'America/New_York', now: now),
            isTrue,
            reason: '$now',
          );
        }
      });

      test('or by time zone, old name included', () {
        expect(mustAskFirst(country: 'US', timeZone: 'Asia/Kolkata', now: start), isTrue);
        expect(mustAskFirst(country: 'US', timeZone: 'Asia/Calcutta', now: start), isTrue);
        expect(
          mustAskFirst(country: 'GB', timeZone: 'Asia/Kolkata', now: lastMomentBefore),
          isTrue,
          reason: 'Europe still asks',
        );
      });

      test('a local time is compared as the same moment', () {
        expect(mustAskFirst(country: 'IN', timeZone: null, now: DateTime.parse('2027-05-13T00:00:00+05:30')), isTrue);
        expect(mustAskFirst(country: 'IN', timeZone: null, now: DateTime.parse('2027-05-12T23:59:59+05:30')), isFalse);
      });

      test('someone who never chose: on before the date, off after until they answer', () async {
        Future<bool?> allowed(bool? choice, DateTime now) async {
          initialSettings = AppSettings(analytics: choice);
          final mustAsk = mustAskFirst(country: 'IN', timeZone: 'Asia/Kolkata', now: now);
          final c = ProviderContainer(overrides: [mustAskProvider.overrideWith((ref) async => mustAsk)]);
          addTearDown(c.dispose);
          await c.read(mustAskProvider.future);
          return c.read(usageAllowedProvider);
        }

        expect(await allowed(null, lastMomentBefore), isTrue);
        expect(await allowed(null, start), isFalse);
        // A choice already made stays as it is.
        expect(await allowed(true, start), isTrue);
        expect(await allowed(false, start), isFalse);
        expect(await allowed(false, lastMomentBefore), isFalse);
      });
    });

    Future<bool?> allowed(bool? choice, {required bool mustAsk}) async {
      initialSettings = AppSettings(analytics: choice);
      final c = ProviderContainer(overrides: [mustAskProvider.overrideWith((ref) async => mustAsk)]);
      addTearDown(c.dispose);
      // Not known yet, so neither on nor off.
      expect(c.read(usageAllowedProvider), choice);
      await c.read(mustAskProvider.future);
      return c.read(usageAllowedProvider);
    }

    test('an answer always wins over the default', () async {
      expect(await allowed(null, mustAsk: true), isFalse);
      expect(await allowed(null, mustAsk: false), isTrue);
      expect(await allowed(true, mustAsk: true), isTrue);
      expect(await allowed(false, mustAsk: false), isFalse);
    });
  });

  group('settings report themselves', () {
    Iterable<String> names(AppSettings was, AppSettings now) => settingsEvents(was, now).map((e) => e.toString());
    const base = AppSettings(onboarded: true);

    test('a switch is one event', () {
      expect(names(base, base.copyWith(calendarSync: true)), ['calendar_sync_changed {turned_on: yes}']);
      expect(names(base.copyWith(showCalendarEvents: true), base), ['calendar_radar_changed {turned_on: no}']);
    });

    test('bookkeeping isn’t', () {
      expect(names(base, base.copyWith(name: 'Sam', streak: 4, updateCheckedAt: DateTime(2026))), isEmpty);
    });

    test('onboarding is its goals and one finish', () {
      final done = base.copyWith(goals: [Goals.people], lockEnabled: true, themeMode: ThemeMode.dark);
      expect(names(const AppSettings(), done), [
        'goal_picked {goal: people}',
        'onboarding_finished {goals: 1-3, app_lock: yes}',
      ]);
    });
  });

  group('screens', () {
    const ios = TargetPlatformVariant({TargetPlatform.iOS});
    const both = TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android});

    Future<NavigatorState> pumpHome(WidgetTester tester) async {
      // Again, so its queue runs on the tester's clock.
      Analytics.reset(sink);
      Analytics.setEnabled(true);
      final key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.light),
          navigatorKey: key,
          navigatorObservers: [ScreenObserver()],
          home: const Scaffold(),
        ),
      );
      Analytics.show(AppScreen.vault);
      await tester.pumpAndSettle();
      return key.currentState!;
    }

    testWidgets('opening and closing a page', (tester) async {
      final nav = await pumpHome(tester);
      nav.push(screenRoute<void>(AppScreen.item, (_) => const Scaffold()));
      await tester.pumpAndSettle();
      nav.pop();
      await tester.pumpAndSettle();
      expect(sink.screens, ['vault', 'item', 'vault']);
    });

    testWidgets('a first page that is ready under an open item waits its turn (#135)', (tester) async {
      Analytics.reset(sink);
      Analytics.setEnabled(true);
      final key = GlobalKey<NavigatorState>();
      final home = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.light),
          navigatorKey: key,
          navigatorObservers: [ScreenObserver()],
          home: Scaffold(key: home),
        ),
      );
      final nav = key.currentState!..push(screenRoute<void>(AppScreen.item, (_) => const Scaffold()));
      await tester.pumpAndSettle();
      ScreenObserver.firstPage(ModalRoute.of(home.currentContext!), AppScreen.vault);
      await tester.pumpAndSettle();
      expect(sink.screens, ['item']);
      nav.push(screenRoute<void>(AppScreen.photo, (_) => const Scaffold()));
      await tester.pumpAndSettle();
      nav.pop();
      await tester.pumpAndSettle();
      expect(sink.screens, ['item', 'photo', 'item']);
      nav.pop();
      await tester.pumpAndSettle();
      expect(sink.screens, ['item', 'photo', 'item', 'vault']);
    }, variant: both);

    testWidgets('swapping one sheet for another is one move', (tester) async {
      final nav = await pumpHome(tester);
      nav.push(screenRoute<void>(AppScreen.capture, (_) => const Scaffold()));
      await tester.pumpAndSettle();
      nav.pop();
      nav.push(screenRoute<void>(AppScreen.scan, (_) => const Scaffold()));
      await tester.pumpAndSettle();
      expect(sink.screens, ['vault', 'capture', 'scan']);
    });

    testWidgets('dialogs don’t count', (tester) async {
      final nav = await pumpHome(tester);
      showDialog<void>(context: nav.context, builder: (_) => const AlertDialog());
      await tester.pumpAndSettle();
      nav.pop();
      await tester.pumpAndSettle();
      expect(sink.screens, ['vault']);
    });

    testWidgets('the steps of a flow, and back to where it started', (tester) async {
      final nav = await pumpHome(tester);
      late BuildContext inside;
      presentFlow<void>(nav.context, AppScreen.scan, (c) {
        inside = c;
        return const Scaffold();
      });
      await tester.pumpAndSettle();
      Navigator.of(inside).pushReplacement(
        screenRoute<void>(AppScreen.editor, (c) {
          inside = c;
          return const Scaffold();
        }),
      );
      await tester.pumpAndSettle();
      closeFlow(inside);
      await tester.pumpAndSettle();
      expect(sink.screens, ['vault', 'scan', 'editor', 'vault']);
    }, variant: both);

    testWidgets('a photo opened inside a flow goes back to the flow', (tester) async {
      final nav = await pumpHome(tester);
      presentFlow<void>(nav.context, AppScreen.editor, (_) => const Scaffold());
      await tester.pumpAndSettle();
      nav.push(screenRoute<void>(AppScreen.photo, (_) => const Scaffold()));
      await tester.pumpAndSettle();
      nav.pop();
      await tester.pumpAndSettle();
      expect(sink.screens, ['vault', 'editor', 'photo', 'editor']);
    }, variant: ios);
  });

  group('the question', () {
    Future<ProviderContainer> ask(WidgetTester tester, {bool? choice, bool mustAsk = true}) async {
      initialSettings = AppSettings(onboarded: true, analytics: choice);
      final c = ProviderContainer(overrides: [mustAskProvider.overrideWith((ref) => mustAsk)]);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: Consumer(
              builder: (context, ref, _) => Scaffold(
                body: TextButton(onPressed: () => askAboutUsage(context, ref), child: const Text('go')),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      return c;
    }

    testWidgets('yes and no are both kept', (tester) async {
      var c = await ask(tester);
      await tester.tap(find.text('Yes, share'));
      await tester.pumpAndSettle();
      expect(c.read(settingsProvider).analytics, isTrue);

      c = await ask(tester);
      await tester.tap(find.text('No thanks'));
      await tester.pumpAndSettle();
      expect(c.read(settingsProvider).analytics, isFalse);
    });

    testWidgets('both answers are in view on a short phone with large text', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await ask(tester);
      expect(find.text('Yes, share').hitTestable(), findsOneWidget);
      expect(find.text('No thanks').hitTestable(), findsOneWidget);
    });

    testWidgets('closing it without an answer is a no', (tester) async {
      final c = await ask(tester);
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      expect(c.read(settingsProvider).analytics, isFalse);
    });

    testWidgets('is asked once, and only where it has to be', (tester) async {
      await ask(tester, choice: false);
      expect(find.byType(UsageSheet), findsNothing);
      final c = await ask(tester, mustAsk: false);
      expect(find.byType(UsageSheet), findsNothing);
      expect(c.read(settingsProvider).analytics, isNull);
    });
  });

  group('On iPhone, Firebase', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test("isn't started by a no", () async {
      // There's no Firebase here, so reaching for it throws.
      await FirebaseSink().setEnabled(false, forget: false);
      await expectLater(FirebaseSink().setEnabled(true, forget: false), throwsA(anything));
    });

    test("can't start by itself at launch", () {
      // With this file in the app it would, and register the install with
      // Google before anyone is asked. See firebase_ios.dart.
      final project = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
      expect(project, isNot(contains('GoogleService-Info.plist')));
    });

    test('reports to the same project as Android', () {
      final android = File('android/app/google-services.json').readAsStringSync();
      expect(android, contains('"project_id": "${firebaseIos.projectId}"'));
      expect(android, contains('"project_number": "${firebaseIos.messagingSenderId}"'));
    });
  });
}
