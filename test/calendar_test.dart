import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/capture/draft.dart';
import 'package:vaulty/screens/radar_screen.dart';
import 'package:vaulty/services/calendar_service.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/calendar_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/calendar_events.dart';

/// What goes into Vaulty's calendar, and what comes out of the phone's. The
/// calendar reads and writes themselves are native (CalendarBridge).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);

  Memory item(
    String title, {
    DateTime? date,
    Recurrence recurrence = Recurrence.none,
    bool archived = false,
    MemoryCategory category = MemoryCategory.other,
  }) => Memory(
    id: title,
    title: title,
    category: category,
    expiryDate: date,
    recurrence: recurrence,
    isArchived: archived,
    createdAt: today,
    updatedAt: today,
    metadata: const [MetaEntry(id: 'm', key: 'Passport #', value: 'K1234567')],
  );

  group('Vaulty’s calendar', () {
    test('holds one event per dated, active item', () {
      final entries = calendarEntriesFor([
        item('Passport', date: DateTime(2031, 3, 15, 10, 30)),
        item('Paint colour'),
        item('Old lease', date: DateTime(2025, 1, 1), archived: true),
      ]);
      expect(entries.map((e) => e.memoryId), ['Passport']);
      expect(entries.single.date, DateTime(2031, 3, 15));
    });

    test('titles read like the notifications, and never carry details', () {
      final passport = CalendarEntry.of(item('Passport', date: DateTime(2031, 3, 15)));
      final netflix = CalendarEntry.of(
        item(
          'Netflix',
          date: DateTime(2026, 1, 5),
          recurrence: Recurrence.monthly,
          category: MemoryCategory.subscription,
        ),
      );
      final birthday = CalendarEntry.of(
        item('Joe’s birthday', date: DateTime(1998, 9, 24), recurrence: Recurrence.yearly),
      );
      expect(passport.title, 'Passport expires');
      expect(netflix.title, 'Netflix renews');
      expect(birthday.title, 'Joe’s birthday');
      expect(CalendarEntry.of(item('Dentist', date: DateTime(2027, 1, 5))).title, 'Dentist');
      expect(CalendarEntry.of(item('Electricity bill', date: DateTime(2027, 1, 5))).title, 'Electricity bill due');
      expect(birthday.date, DateTime(1998, 9, 24), reason: 'a series starts on the date entered');
      for (final e in [passport, netflix, birthday]) {
        expect(e.toArgs().values.join(' '), isNot(contains('K1234567')));
      }
    });

    test('the fingerprint changes only when the event must be rewritten', () {
      final a = CalendarEntry.of(item('Passport', date: DateTime(2031, 3, 15)));
      expect(a.fingerprint, CalendarEntry.of(item('Passport', date: DateTime(2031, 3, 15, 18))).fingerprint);
      expect(a.fingerprint, isNot(CalendarEntry.of(item('Passport', date: DateTime(2031, 3, 16))).fingerprint));
      expect(
        a.fingerprint,
        isNot(
          CalendarEntry.of(item('Passport', date: DateTime(2031, 3, 15), recurrence: Recurrence.yearly)).fingerprint,
        ),
      );
    });

    test('repeats that skipped short months are rewritten once after an update', () {
      CalendarEntry entry(DateTime d, Recurrence r) => CalendarEntry.of(item('Rent', date: d, recurrence: r));
      for (final late in [
        entry(DateTime(2026, 1, 29), Recurrence.monthly),
        entry(DateTime(2026, 1, 31), Recurrence.monthly),
        entry(DateTime(2024, 2, 29), Recurrence.yearly),
      ]) {
        expect(late.fallsBackToMonthEnd, isTrue, reason: late.fingerprint);
        expect(late.fingerprint, endsWith('|month-end'));
      }
      // Everything else keeps the fingerprint it was first written with.
      expect(entry(DateTime(2026, 1, 28), Recurrence.monthly).fingerprint, 'Rent due|2026-1-28|MONTHLY');
      expect(entry(DateTime(2026, 1, 31), Recurrence.yearly).fallsBackToMonthEnd, isFalse);
      expect(entry(DateTime(2026, 1, 31), Recurrence.quarterly).fallsBackToMonthEnd, isTrue);
      expect(entry(DateTime(2026, 1, 31), Recurrence.halfYearly).fallsBackToMonthEnd, isTrue);
      expect(entry(DateTime(2026, 1, 31), Recurrence.weekly).fallsBackToMonthEnd, isFalse);
      expect(entry(DateTime(2028, 2, 29), Recurrence.none).fallsBackToMonthEnd, isFalse);
    });
  });

  group('importing', () {
    CalendarEvent event(
      String title, {
      DateTime? date,
      Recurrence recurrence = Recurrence.none,
      String calendar = 'Personal',
      CalendarKind kind = CalendarKind.regular,
    }) => CalendarEvent(
      id: title,
      calendarName: calendar,
      title: title,
      date: date ?? today,
      recurrence: recurrence,
      kind: kind,
    );

    test('iOS’s "32nd Birthday" drops the age but keeps the year it implies', () {
      final next = today.add(const Duration(days: 20));
      final m = memoryFromEvent(
        event('Joe Smith’s 32nd Birthday', date: next, recurrence: Recurrence.yearly, kind: CalendarKind.birthdays),
      );
      expect(m.title, 'Joe Smith’s Birthday');
      expect(m.people.map((p) => p.name), ['Joe Smith']);
      expect(m.expiryDate, DateTime(next.year - 32, next.month, next.day));
      expect(m.nextDate, next);
      expect(m.milestone, 'turns 32');
    });

    test('public holidays are listed but never ticked, even "birthdays" of public figures', () {
      final holidays = [
        event('Republic Day', recurrence: Recurrence.yearly, calendar: 'India Holidays', kind: CalendarKind.subscribed),
        event(
          'Maharishi Valmiki’s Birthday',
          recurrence: Recurrence.yearly,
          calendar: 'India Holidays',
          kind: CalendarKind.subscribed,
        ),
        event('Christmas Day', recurrence: Recurrence.yearly, calendar: 'Holidays in United Kingdom'),
      ];
      for (final e in holidays) {
        expect(suggestedForImport(e), isFalse, reason: e.title);
      }
      expect(suggestedForImport(event('Sam’s birthday', kind: CalendarKind.birthdays)), isTrue);
    });

    test('a contact birthday keeps the whole name and repeats yearly', () {
      final m = memoryFromEvent(event('Joe Smith’s Birthday', recurrence: Recurrence.yearly, calendar: 'Birthdays'));
      expect(m.title, 'Joe Smith’s Birthday');
      expect(m.people.map((p) => p.name), ['Joe Smith']);
      expect(m.recurrence, Recurrence.yearly);
      expect(m.isOccasion, isTrue);
    });

    test('a birthday calendar that titles events with just a name still reads as a birthday', () {
      final m = memoryFromEvent(event('Priya Raman', calendar: 'Contacts’ birthdays'));
      expect(m.title, 'Priya Raman’s birthday');
      expect(m.people.map((p) => p.name), ['Priya Raman']);
      expect(m.recurrence, Recurrence.yearly);
    });

    test('other events are sorted the way a typed capture would be', () {
      final passport = memoryFromEvent(event('Passport expiry', date: DateTime(2031, 3, 15)));
      expect(passport.category, MemoryCategory.expiryDoc);
      expect(passport.recurrence, Recurrence.none);
      expect(passport.expiryDate, DateTime(2031, 3, 15));

      final gym = memoryFromEvent(event('Gym membership', recurrence: Recurrence.monthly));
      expect(gym.category, MemoryCategory.subscription);
      expect(gym.recurrence, Recurrence.monthly);
    });

    test('people already in the vault are linked, not duplicated', () {
      const mom = Tag(id: 'mom', name: 'Mom', kind: TagKind.person);
      final m = memoryFromEvent(event('Mom’s anniversary', recurrence: Recurrence.yearly), known: const [mom]);
      expect(m.people.single.id, 'mom');
    });

    test('suggests dates worth keeping, not meetings', () {
      expect(suggestedForImport(event('Car insurance renewal')), isTrue);
      expect(suggestedForImport(event('Visa appointment')), isTrue);
      expect(suggestedForImport(event('Wedding anniversary', recurrence: Recurrence.yearly)), isTrue);
      expect(suggestedForImport(event('Sam', calendar: 'Birthdays')), isTrue);
      expect(suggestedForImport(event('Team standup')), isFalse);
      expect(suggestedForImport(event('Dinner with Alex')), isFalse);
    });

    test('knows what the vault already has', () {
      final next = today.add(const Duration(days: 40));
      final existing = [item('Passport expiry', date: next)];
      expect(alreadyInVault(memoryFromEvent(event('passport expiry', date: next)), existing), isTrue);
      expect(
        alreadyInVault(memoryFromEvent(event('Passport expiry', date: next.add(const Duration(days: 1)))), existing),
        isFalse,
      );
    });

    test('reads the native bridge’s rows', () {
      final e = CalendarEvent.fromMap({
        'id': '42',
        'title': 'Lease ends',
        'date': '2027-06-30',
        'calendar': 'Home',
        'kind': 'regular',
        'recurrence': 'NONE',
      });
      expect(e.date, DateTime(2027, 6, 30));
      expect(e.recurrence, Recurrence.none);
      expect(e.fromBirthdayCalendar, isFalse);
      expect(
        CalendarEvent.fromMap({'id': '1', 'date': '2027-01-26', 'kind': 'subscribed'}).fromSubscribedCalendar,
        isTrue,
      );
      expect(CalendarEvent.fromMap({'id': '2', 'date': '2027-01-26', 'kind': 'mystery'}).kind, CalendarKind.regular);
    });
  });

  group('events on the Radar', () {
    const channel = MethodChannel('vaulty/calendar');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Map<String, Object?> row(String title, DateTime start, DateTime end, {bool allDay = false}) => {
      'id': title,
      'title': title,
      'date': start.toIso8601String().substring(0, 10),
      'calendar': 'Work',
      'kind': 'regular',
      'recurrence': 'NONE',
      'allDay': allDay,
      'start': start.toIso8601String(),
      'end': end.toIso8601String(),
      'startMillis': start.millisecondsSinceEpoch,
      'endMillis': end.millisecondsSinceEpoch,
      'location': '',
    };

    CalendarOccurrence occurrence(String title, DateTime start, [Duration length = const Duration(minutes: 30)]) =>
        CalendarOccurrence(
          id: title,
          title: title,
          date: DateUtils.dateOnly(start),
          start: start,
          end: start.add(length),
        );

    test('trims to what is still ahead in the next 7 days, by the local day', () async {
      final at = DateTime(2026, 3, 10, 2);
      DateTime d(int day, [int hour = 0]) => DateTime(2026, 3, day, hour);
      late Map<Object?, Object?> asked;
      messenger.setMockMethodCallHandler(channel, (call) async {
        asked = call.arguments as Map<Object?, Object?>;
        return [
          row('Next week', d(16, 9), d(16, 10)),
          row('Yesterday, all day', d(9), d(10), allDay: true),
          row('Today, all day', d(10), d(11), allDay: true),
          row('Over', d(10), d(10, 1)),
          row('Under way', d(9, 23), d(10, 3)),
          row('Too far', d(17), d(18), allDay: true),
        ];
      });
      final events = await CalendarService.upcoming(exclude: '7', now: at);
      expect(events.map((e) => e.title), ['Under way', 'Today, all day', 'Next week']);
      expect(asked['exclude'], '7');
      expect(asked['occurrences'], isTrue);
      // Android's all-day events sit at UTC midnight, so it asks a day wider.
      expect(asked['from'], d(9).millisecondsSinceEpoch);
      expect(asked['to'], d(18).millisecondsSinceEpoch);
    });

    test('opens the occurrence that was tapped, and says if it can’t', () async {
      late Map<Object?, Object?> asked;
      var found = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        asked = call.arguments as Map<Object?, Object?>;
        return found;
      });
      final event = CalendarOccurrence.fromMap(row('Standup', DateTime(2026, 3, 10, 9), DateTime(2026, 3, 10, 9, 15)));
      expect(await CalendarService.open(event), isTrue);
      expect(asked, {'id': 'Standup', 'start': event.startMillis, 'end': event.endMillis});
      found = false;
      expect(await CalendarService.open(event), isFalse);
    });

    test('times read naturally', () {
      final at = DateTime(2026, 3, 10, 9);
      expect(eventTime(occurrence('x', DateTime(2026, 3, 10, 9, 30)), at), '09:30 – 10:00');
      final allDay = CalendarOccurrence.fromMap(row('x', DateTime(2026, 3, 10), DateTime(2026, 3, 10), allDay: true));
      expect(allDay.end, DateTime(2026, 3, 11));
      expect(eventTime(allDay, at), 'All day');
      final overnight = occurrence('x', DateTime(2026, 3, 9, 22), const Duration(hours: 13));
      expect(eventTime(overnight, at), 'Until 11:00');
      expect(eventDay(overnight, at), DateTime(2026, 3, 10));
    });

    testWidgets('folds busy weeks, and leaves out dates the vault already has', (tester) async {
      final tomorrow = DateTime(today.year, today.month, today.day + 1);
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(_Settings.new),
            vaultProvider.overrideWith(() => _Vault([item('Car insurance', date: tomorrow)])),
            upcomingEventsProvider.overrideWith(
              (ref) async => [
                occurrence('Car insurance', tomorrow),
                for (var i = 0; i < 8; i++) occurrence('Meeting $i', tomorrow.add(Duration(hours: 9 + i))),
              ],
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: const Scaffold(body: RadarScreen()),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Car insurance', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('Meeting ', skipOffstage: false), findsNWidgets(CalendarEventList.folded));
      await tester.ensureVisible(find.text('Show all 8'));
      await tester.pump();
      await tester.tap(find.text('Show all 8'));
      await tester.pump();
      expect(find.textContaining('Meeting ', skipOffstage: false), findsNWidgets(8));

      // Vo's blink, from before the vault loads, waits on a plain delay.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });
  });
}

class _Settings extends SettingsNotifier {
  @override
  AppSettings build() => const AppSettings(onboarded: true);
}

class _Vault extends VaultNotifier {
  _Vault(this._seed);

  final List<Memory> _seed;

  @override
  Future<List<Memory>> build() async => _seed;
}
