import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/capture/draft.dart';
import 'package:vaulty/screens/memory_detail_screen.dart';
import 'package:vaulty/screens/memory_editor_screen.dart';
import 'package:vaulty/screens/radar_screen.dart';
import 'package:vaulty/screens/vault_home_screen.dart';
import 'package:vaulty/services/analytics.dart' show ReminderButton;
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/notification_service.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/smart_parser.dart';
import 'package:vaulty/state/calendar_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/web/vault_view.dart' show dueSummary, itemDueText, vaultOrder, webRenewBase;
import 'package:vaulty/widgets/memory_cards.dart';
import 'package:vaulty/widgets/reminder_sheet.dart';
import 'package:vaulty/widgets/renew_sheet.dart';

/// Passports and visas count down to the day they should be renewed by, and
/// warn earlier than everything else.
void main() {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  DateTime inDays(int n) => DateTime(today.year, today.month, today.day + n);
  String fmt(DateTime d) => DateFormat('d MMM yyyy').format(d);

  Memory item(
    String title,
    DateTime? expiry, {
    MemoryCategory category = MemoryCategory.expiryDoc,
    String notes = '',
    List<MetaEntry> metadata = const [],
    Recurrence recurrence = Recurrence.none,
    List<int>? offsets,
    bool remind = true,
    DateTime? added,
  }) => Memory(
    id: title,
    title: title,
    rawContent: notes,
    category: category,
    expiryDate: expiry,
    recurrence: recurrence,
    reminderOffsets: offsets,
    remind: remind,
    metadata: metadata,
    createdAt: added ?? DateTime(today.year - 1, today.month, 1),
    updatedAt: today,
  );

  /// The expiry of a passport to renew by [by]: six calendar months on.
  DateTime? expiryForRenewalOn(DateTime by) => [
    for (var d = 181; d <= 184; d++) DateTime(by.year, by.month, by.day + d),
  ].where((e) => TravelDoc.passport.renewBy(e) == by).firstOrNull;

  /// The day closest to [n] days from now, going by [step], that a passport can
  /// have to be renewed by. Some never are: none expires six months after
  /// 31 March, because September is a day shorter.
  int renewalNear(int n, {int step = 1}) {
    while (expiryForRenewalOn(inDays(n)) == null) {
      n += step;
    }
    return n;
  }

  DateTime expiryForRenewalIn(int n) => expiryForRenewalOn(inDays(n))!;

  // Layouts are checked with the app's own font: the test font is far wider.
  setUpAll(() async {
    final font = FontLoader('InstrumentSans');
    for (final weight in [400, 500, 600, 700]) {
      final bytes = File('assets/fonts/InstrumentSans-$weight.ttf').readAsBytesSync();
      font.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await font.load();
    final mono = FontLoader('DMMono')
      ..addFont(Future.value(ByteData.sublistView(File('assets/fonts/DMMono-Regular.ttf').readAsBytesSync())));
    await mono.load();
  });

  group('which items are one', () {
    void expectDoc(String title, TravelDoc? doc, {String details = ''}) =>
        expect(TravelDoc.of(title, details: details), doc, reason: title);

    test('passports and visas, whoever they belong to', () {
      for (final t in ['Passport', 'passport', "Mom's passport", 'Indian Passport number', 'Passports']) {
        expectDoc(t, TravelDoc.passport);
      }
      for (final t in [
        'Visa',
        'Schengen visa',
        'US B1/B2 Visa',
        'Japan e-visa',
        'eVisa for Vietnam',
        'Work visa',
        'UAE visit visa',
      ]) {
        expectDoc(t, TravelDoc.visa);
      }
    });

    test('not things about one, or a pet’s', () {
      for (final t in [
        'Passport appointment',
        'Passport appt',
        'Visa meeting',
        'Visit to the visa office',
        'Passport renewal',
        'Passport photos',
        'Visa application fee',
        'Visa interview',
        'Dog passport',
        'Pet passport',
        'Passport office',
        'Car insurance',
        'Password',
        'Televisa',
        'Advisable',
      ]) {
        expectDoc(t, null);
      }
    });

    test('not a Visa bank card', () {
      expectDoc('HDFC Visa card', null);
      expectDoc('Visa credit', null);
      expectDoc('My Visa', null, details: 'CVV');
      expectDoc('My Visa', null, details: 'VALID THRU 05/28');
      expectDoc('Visa', null, details: '4111 1111 1111 1111');
      expectDoc('Visa', TravelDoc.visa, details: 'Number of entries MULT. Passport K8812447');

      TravelDoc? withDetail(String key, String value) => item(
        'Visa',
        inDays(300),
        metadata: [MetaEntry(id: 'd', key: key, value: value)],
      ).travelDoc;
      expect(withDetail('Number', '4111 1111 1111 1111'), isNull);
      expect(withDetail('Number', '4111111111111111'), isNull);
      expect(withDetail('Number', 'K8812447'), TravelDoc.visa);
      expect(withDetail('Sponsor', 'Axis Bank'), TravelDoc.visa, reason: 'a work visa');
    });

    test('goes by the title, not by notes that mention one', () {
      final flight = item('Flight to Rome', inDays(200), notes: 'Bring passport and visa');
      expect(flight.travelDoc, isNull);
      expect(flight.renewBy, isNull);
    });

    test('not when it repeats, or has no date', () {
      expect(item('Passport', inDays(300), recurrence: Recurrence.yearly).travelDoc, isNull);
      expect(item('Passport', null).travelDoc, isNull);
      expect(item('Passport', null).renewBy, isNull);
      expect(item('Passport', null).dueDate, isNull);
      expect(item('Passport', null).dueIn, isNull);
    });
  });

  group('the renew-by day', () {
    test('is six calendar months before a passport expires', () {
      expect(TravelDoc.passport.renewBy(DateTime(2027, 10, 5)), DateTime(2027, 4, 5));
      expect(TravelDoc.passport.renewBy(DateTime(2027, 3, 15)), DateTime(2026, 9, 15), reason: 'across a year');
      expect(TravelDoc.passport.renewBy(DateTime(2027, 6, 1)), DateTime(2026, 12, 1), reason: 'to December');
    });

    test('stays inside a shorter month', () {
      expect(TravelDoc.passport.renewBy(DateTime(2027, 8, 31)), DateTime(2027, 2, 28));
      expect(TravelDoc.passport.renewBy(DateTime(2028, 8, 30)), DateTime(2028, 2, 29), reason: 'a leap year');
      expect(TravelDoc.passport.renewBy(DateTime(2027, 5, 31)), DateTime(2026, 11, 30));
    });

    test('is 90 days before a visa expires', () {
      expect(TravelDoc.visa.renewBy(DateTime(2027, 10, 5)), DateTime(2027, 7, 7));
    });

    test('is never set for a visa that started with less time than that', () {
      // The usual short stay is 90 days, so it has just that when it's issued.
      expect(item('Schengen visa', inDays(90), added: now).renewBy, isNull);
      expect(item('Work visa', inDays(91), added: now).renewBy, inDays(1));
      final trip = item('Vietnam e-visa', inDays(30), added: now);
      expect(trip.renewBy, isNull);
      expect(trip.earlyOffsets, isEmpty);
      expect(trip.countdownText, '30 days left');
      final lived = item('Work visa', inDays(30));
      expect(lived.renewBy, inDays(-60));
    });

    test('still applies to a passport added too late', () {
      final p = item('Passport', inDays(100), added: now);
      expect(p.isRenewalLate, isTrue);
      expect(p.needsRenewalNow, isTrue);
    });

    test('the 6 and 9 month reminders never come after those days, in any year', () {
      for (var d = DateTime(2024); d.year < 2033; d = DateTime(d.year, d.month, d.day + 1)) {
        final by = TravelDoc.passport.renewBy(d);
        final six = DateTime(d.year, d.month, d.day - ReminderDefaults.sixMonths);
        expect(six.isAfter(by), isFalse, reason: '$d');
        expect(daysBetween(six, by), lessThanOrEqualTo(3), reason: '$d');
        final nine = DateTime(d.year, d.month, d.day - ReminderDefaults.nineMonths);
        final day = DateTime(d.year, d.month - 9, 1);
        expect(nine.isAfter(DateTime(day.year, day.month, d.day)), isFalse, reason: '$d');
      }
    });
  });

  group('the countdown', () {
    test('runs to the renew-by day while that’s ahead', () {
      final n = renewalNear(20);
      final e = expiryForRenewalIn(n);
      final p = item('Passport', e);
      expect(p.isRenewalAhead, isTrue);
      expect(p.dueDate, inDays(n));
      expect(p.dueIn, n);
      expect(p.daysLeft, daysBetween(today, e), reason: 'the expiry itself is still there');
      expect(p.countdownText, '$n days to renew');
      expect(p.countdownShort, '${n}d to renew');
      expect(p.countdownUnit, 'days to renew');
      expect(p.spokenCountdown, '$n days to renew');
      expect(p.dateCaption(fmt), 'Renew by ${fmt(inDays(n))}');
      expect(p.dateCaptions(fmt), ['Renew by ${fmt(inDays(n))}', 'Expires ${fmt(e)}']);
      expect(p.renewalText(fmt), 'Renew by ${fmt(inDays(n))}. Many countries want 6 months left on a passport.');
    });

    test('has its own words for the last days', () {
      final last = item('Work visa', inDays(90)), tomorrow = item('Work visa', inDays(91));
      expect(last.dueIn, 0);
      expect(last.countdownText, 'Renew today!');
      expect(last.countdownShort, 'Renew today!');
      expect(last.spokenCountdown, 'renew by today');
      expect(tomorrow.countdownText, '1 day to renew');
      expect(tomorrow.countdownUnit, 'day to renew');
      expect(tomorrow.spokenCountdown, 'renew by tomorrow');
    });

    test('says to renew now once that day has gone by', () {
      final p = item('Passport', inDays(170));
      expect(p.isRenewalAhead, isFalse);
      expect(p.needsRenewalNow, isTrue);
      expect(p.dueDate, inDays(170));
      expect(p.countdownText, 'Renew now');
      expect(p.countdownUnit, 'days left');
      expect(p.spokenCountdown, 'renew now, expires in 170 days');
      expect(p.dateCaptions(fmt), ['Expires ${fmt(inDays(170))}']);
      expect(p.renewalNote, startsWith('Less than 6 months left.'));
    });

    test('goes back to the expiry in the last two months, and after it', () {
      final close = item('Passport', inDays(12));
      expect(close.isRenewalLate, isTrue);
      expect(close.needsRenewalNow, isFalse);
      expect(close.countdownText, '12 days left');
      expect(close.renewalNote, isNotNull);
      final gone = item('Passport', inDays(-3));
      expect(gone.isRenewalLate, isFalse);
      expect(gone.countdownText, 'Expired 3d ago');
      expect(gone.renewalNote, isNull);
      expect(gone.renewalExpiry(fmt), isNull);
    });

    test('only the expiry itself is ever red', () {
      expect(item('Work visa', inDays(90 + 200)).urgency, Urgency.chill);
      expect(item('Work visa', inDays(90 + 61)).urgency, Urgency.chill);
      expect(item('Work visa', inDays(90 + 60)).urgency, Urgency.soon);
      expect(item('Work visa', inDays(90)).urgency, Urgency.soon);
      expect(item('Work visa', inDays(89)).urgency, Urgency.soon, reason: 'late');
      expect(item('Work visa', inDays(14)).urgency, Urgency.urgent);
      expect(item('Work visa', inDays(-1)).urgency, Urgency.expired);
    });

    test('everything else is as it was', () {
      final car = item('Car insurance', inDays(40));
      expect(car.dueDate, inDays(40));
      expect(car.dueIn, 40);
      expect(car.countdownText, '40 days left');
      expect(car.dateCaptions(fmt), ['Expires ${fmt(inDays(40))}']);
      expect(car.renewalNote, isNull);
      expect(car.renewalText(fmt), isNull);
      final gym = item('Gym', inDays(40), recurrence: Recurrence.monthly);
      expect(gym.dueDate, gym.nextDate);
    });
  });

  group('reminders', () {
    const defaults = ReminderDefaults();

    test('a passport gets nine and six months on top of the defaults', () {
      final p = item('Passport', inDays(400));
      expect(p.effectiveOffsets(defaults), [276, 184, 90, 30, 7, 1, 0]);
      expect(p.reminderSummary(defaults), '9 months, 6 months, 3 months, 1 month, 1 week, 1 day & on the day · 09:00');
      final plan = planReminders([p], defaults, now);
      expect(plan.first.offsetDays, 276);
      expect(plan.first.at, DateTime(today.year, today.month, today.day + 400 - 276, 9));
    });

    test('a visa gets six and three months, even with shorter defaults', () {
      final v = item('Work visa', inDays(400));
      expect(v.effectiveOffsets(const ReminderDefaults(offsets: [7])), [184, 90, 7]);
      expect(v.effectiveOffsets(defaults), [184, 90, 30, 7, 1, 0], reason: 'three months only once');
    });

    test('its own choice wins, and off means off', () {
      expect(item('Passport', inDays(400), offsets: [30]).effectiveOffsets(defaults), [30]);
      expect(item('Passport', inDays(400), offsets: []).effectiveOffsets(defaults), isEmpty);
      expect(item('Passport', inDays(400), remind: false).effectiveOffsets(defaults), isEmpty);
    });

    test('other documents keep the defaults', () {
      expect(item('Driving licence', inDays(400)).effectiveOffsets(defaults), [90, 30, 7, 1, 0]);
    });

    test('the longer choices have names', () {
      expect(ReminderDefaults.choices, containsAll([ReminderDefaults.sixMonths, ReminderDefaults.nineMonths]));
      expect(offsetShort(184), '6 months');
      expect(offsetLabel(276), '9 months before');
    });

    test('say when to renew by, then why it matters, then the usual', () {
      final due = DateTime(2027, 10, 5);
      final (early, why) = renewalWords('Passport', TravelDoc.passport, due, 276)!;
      expect(early, 'Passport: time to renew');
      expect(why, 'Renew by 5 Apr 2027. It expires 5 Oct 2027, and many countries want 6 months left on a passport.');
      expect(renewalWords('Passport', TravelDoc.passport, due, 184)!, (early, why), reason: 'both say the same');
      final (late, _) = renewalWords('Passport', TravelDoc.passport, due, 90)!;
      expect(late, 'Passport expires in 90 days');
      expect(renewalWords('Work visa', TravelDoc.visa, due, 90)!.$2, startsWith('Renew by 7 Jul 2027. '));
      expect(renewalWords('Work visa', TravelDoc.visa, due, 30)!.$1, 'Work visa expires in 30 days');
      expect(renewalWords('Passport', TravelDoc.passport, due, 7), isNull);
      expect(renewalWords('Car insurance', null, due, 90), isNull);
    });

    test('keep saying so after being put off from the notification', () {
      ReminderNote note(Memory m, int days) => ReminderNote.of(
        PlannedReminder(
          m,
          m.expiryDate!,
          days,
          m.expiryDate!.subtract(Duration(days: days)).add(const Duration(hours: 9)),
        ),
      );
      final p = item('Passport', inDays(276));
      final asked = note(p, 276);
      expect(asked.words.$1, 'Passport: time to renew');
      expect(asked.offersRenewed, isTrue);

      // The button is handled without the vault: all it has is the payload.
      final later = ReminderNote.decode(asked.encode())!.putOff(ReminderButton.remindNextWeek, DateTime.now());
      expect(later.daysLeft, 269);
      expect(later.words, asked.words, reason: 'the same day to renew by');
      expect(ReminderNote.decode(later.encode())!.words, asked.words, reason: 'and when put off again');

      // Put off past the day to renew by, it stops giving that day.
      final late = note(item('Passport', inDays(181)), 181).putOff(ReminderButton.remindNextWeek, DateTime.now());
      expect(late.words.$1, 'Passport expires in 174 days');
      expect(late.words.$2, startsWith('Many countries want 6 months left'));

      // Anything else reads as it did, and so does a reminder from before.
      expect(note(item('Car insurance', inDays(90)), 90).doc, isNull);
      final old = asked.encode().replaceAll(',"doc":"passport"', '');
      expect(old, isNot(contains('doc')));
      expect(ReminderNote.decode(old)!.words.$1, 'Passport expires in 276 days');
    });
  });

  test('days are counted right where the clocks change', () {
    // 23-hour days: a plain difference would lose one.
    expect(daysBetween(DateTime(2027, 3, 1), DateTime(2027, 4, 1)), 31);
    expect(daysBetween(DateTime(2027, 3, 1, 23, 59), DateTime(2027, 3, 2)), 1);
    expect(daysBetween(DateTime(2027, 3, 2), DateTime(2027, 3, 1)), -1);
  });

  group('renewing', () {
    test('a passport counts from today, since it runs from the day it’s issued', () {
      final p = item('Passport', inDays(200));
      expect(renewBase(p, today), today);
      expect(webRenewBase(p, today), today);
    });

    test('anything else carries on from its old date', () {
      final car = item('Car insurance', inDays(20));
      expect(renewBase(car, today), inDays(20));
      expect(webRenewBase(car, today), inDays(20));
      final visa = item('Work visa', inDays(20));
      expect(renewBase(visa, today), inDays(20));
    });
  });

  group('home, radar and the website', () {
    test('home shows a passport by its renew-by day, and while it’s late', () {
      final last = renewalNear(homeDocumentDays, step: -1);
      final after = renewalNear(homeDocumentDays + 1);
      expect(showsOnHome(item('Passport', expiryForRenewalIn(last))), isTrue);
      expect(showsOnHome(item('Passport', expiryForRenewalIn(after))), isFalse);
      expect(showsOnHome(item('Passport', inDays(178))), isTrue, reason: 'late');
      expect(showsOnHome(item('Passport', inDays(178), category: MemoryCategory.other)), isTrue);
      expect(showsOnHome(item('Licence', inDays(178))), isFalse);
    });

    test('the website lists it by the same day', () {
      final n = renewalNear(10);
      final p = item('Passport', expiryForRenewalIn(n));
      final car = item('Car insurance', inDays(40));
      expect(vaultOrder([car, p]).map((m) => m.title), ['Passport', 'Car insurance']);
      expect(itemDueText(p), '${n}d to renew');
      expect(itemDueText(car), 'In 40 days');
      expect(itemDueText(item('Passport', inDays(170))), 'Renew now');
      expect(dueSummary([p, car]), 'One thing is due in the next two weeks.');
    });
  });

  Widget app(Widget home, List<Memory> items) => ProviderScope(
    overrides: [
      settingsProvider.overrideWith(() => _Settings(const AppSettings(onboarded: true))),
      vaultProvider.overrideWith(() => _Vault(items)),
      tagsProvider.overrideWith((ref) async => const <Tag>[]),
      archivedProvider.overrideWith((ref) async => const <Memory>[]),
      remindersProvider.overrideWith((ref, id) async => const <Reminder>[]),
      upcomingEventsProvider.overrideWith((ref) async => const []),
      biometricProvider.overrideWith((ref) async => Biometric.faceId),
    ],
    child: MaterialApp(theme: AppTheme.build(Brightness.light), home: home),
  );

  void window(WidgetTester tester, {double textScale = 1}) {
    tester.view.physicalSize = const Size(320, 2400);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Future<void> show(WidgetTester tester, Widget home, List<Memory> items) async {
    await tester.pumpWidget(app(home, items));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  testWidgets('radar has a Renew now group, and puts a renewal among what’s close', (tester) async {
    window(tester);
    final n = renewalNear(10);
    await show(tester, const Scaffold(body: RadarScreen()), [
      item('Late passport', inDays(170)),
      item('Passport', expiryForRenewalIn(n)),
      item('Car insurance', inDays(40)),
      item('Licence', inDays(170)),
    ]);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(find.text('NEXT 2 WEEKS  ·  1'), findsOneWidget);
    expect(find.text('RENEW NOW  ·  1'), findsOneWidget);
    expect(top('Passport'), lessThan(top('Late passport')));
    expect(top('Late passport'), lessThan(top('Car insurance')));
    expect(top('Car insurance'), lessThan(top('Licence')));
    expect(find.text('${n}d to renew'), findsOneWidget);
    expect(find.text('Renew now'), findsOneWidget);
    expect(find.text('Expires ${fmt(inDays(170))}'), findsOneWidget, reason: 'the late one says when it runs out');
    // Beside its label: a date tile can show a 2 as well.
    final soon = find.ancestor(of: find.text('SOON'), matching: find.byType(Column)).first;
    expect(
      find.descendant(of: soon, matching: find.text('2')),
      findsOneWidget,
      reason: 'Soon counts the late one and the insurance',
    );
    await finish(tester);
  });

  testWidgets('the greeting counts the day to renew by, not only the expiry', (tester) async {
    window(tester);
    final home = Scaffold(
      body: VaultHomeScreen(onOpenRadar: () {}, onOpenSearch: () {}, onOpenMe: () {}),
    );
    for (final (items, says) in [
      ([item('Visa', inDays(19 + 90))], 'Quiet week. 1 coming up in the next 30 days.'),
      ([item('Visa', inDays(5 + 90))], '1 thing needs you this week.'),
      ([item('Passport', inDays(109))], '1 thing needs you this week.'),
      ([item('Passport', expiryForRenewalIn(renewalNear(60)))], 'All clear. Nothing due in the next 30 days.'),
      ([item('Licence', inDays(109))], 'All clear. Nothing due in the next 30 days.'),
    ]) {
      await show(tester, home, items);
      expect(find.text(says), findsOneWidget, reason: '${items.single.title}, ${items.single.dueIn} days');
      await finish(tester);
    }
  });

  for (final width in [320.0, 360.0, 393.0]) {
    testWidgets('a row keeps the whole expiry date beside a name, $width wide', (tester) async {
      window(tester);
      tester.view.physicalSize = Size(width, 2400);
      final p = item('Passport', expiryForRenewalIn(renewalNear(799)));
      final m = p.copyWith(
        tags: const [Tag(id: 'l', name: 'Lina', kind: TagKind.person)],
      );
      await show(
        tester,
        Scaffold(
          body: ListView(
            children: [
              MemoryList(items: [m]),
            ],
          ),
        ),
        [m],
      );
      final line = find.text('Expires ${fmt(p.expiryDate!)}\nLina');
      expect(line, findsOneWidget);
      expect(
        tester
            .renderObject<RenderParagraph>(find.descendant(of: line, matching: find.byType(RichText)))
            .didExceedMaxLines,
        isFalse,
      );
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('an item’s page says when and why, on a narrow phone at ${scale}x text', (tester) async {
      window(tester, textScale: scale);
      final n = renewalNear(20);
      final e = expiryForRenewalIn(n);
      await show(tester, const MemoryDetailScreen(memoryId: 'Passport'), [item('Passport', e)]);
      final long = DateFormat('EEEE, d MMMM yyyy').format(inDays(n));
      expect(find.text('Renew by $long'), findsOneWidget);
      expect(
        find.text('Expires ${DateFormat('d MMMM yyyy').format(e)}. Many countries want 6 months left on a passport.'),
        findsOneWidget,
      );
      expect(find.text('$n'), findsOneWidget);
      expect(find.text('days to renew'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });

    testWidgets('the Up next card and a row fit at ${scale}x text', (tester) async {
      window(tester, textScale: scale);
      final n = renewalNear(20);
      final p = item('Passport', expiryForRenewalIn(n));
      await show(
        tester,
        Scaffold(
          body: ListView(
            children: [
              HeroCard(memory: p),
              MemoryList(items: [p, item('Work visa', inDays(3000))]),
            ],
          ),
        ),
        [p],
      );
      expect(find.text('${n}d to renew'), findsOneWidget);
      expect(find.text('2910d to renew'), findsOneWidget);
      expect(tester.getSize(find.text('Work visa')).width, greaterThan(30), reason: 'the title keeps some room');
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  }

  testWidgets('the Up next card says so once it’s time, though the expiry looks far off', (tester) async {
    window(tester);
    final p = item('Passport', inDays(170));
    await show(tester, Scaffold(body: HeroCard(memory: p)), [p]);
    expect(find.text('Renew now\nExpires ${fmt(inDays(170))}'), findsOneWidget);
    expect(find.text('170'), findsOneWidget);
    expect(find.text('days left'), findsOneWidget);

    final car = item('Car insurance', inDays(40));
    await show(tester, Scaffold(body: HeroCard(memory: car)), [car]);
    expect(find.textContaining('Renew now'), findsNothing);
    await finish(tester);
  });

  testWidgets('the editor goes by what’s typed so far, not by how the item started', (tester) async {
    window(tester);
    final m = item(
      'Car insurance',
      inDays(900),
      metadata: const [MetaEntry(id: 'd', key: 'Card', value: '1')],
    );
    await show(tester, MemoryEditorScreen(initial: m), [m]);
    final why = find.textContaining('start early');
    Future<void> type(String now, String next) async {
      await tester.enterText(find.widgetWithText(TextField, now), next);
      await tester.pump();
    }

    await type('Car insurance', 'Car');
    expect(why, findsNothing);
    await type('Car', 'Work visa');
    expect(why, findsNothing, reason: 'a detail says it’s a bank card');
    await type('Card', 'Document');
    expect(why, findsOneWidget);
    await type('Document', 'Card');
    expect(why, findsNothing);
    await finish(tester);
  });

  testWidgets('the reminder sheet shows the earlier ones, and saves only a change', (tester) async {
    window(tester);
    ReminderChoice? choice;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => choice = await showReminderSheet(
              context,
              defaults: const ReminderDefaults(offsets: [7, 0]),
              early: TravelDoc.passport.earlyOffsets,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Your defaults, plus earlier'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(choice!.offsets, isNull, reason: 'still following the defaults');

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('9 months'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(choice!.offsets, [184, 7, 0], reason: 'one taken off, the rest kept');
  });

  group('beside other kinds of date', () {
    test('a passport still expires, whatever its notes mention', () {
      for (final notes in ['Fee due at the office', 'Before Mom’s birthday', 'Photo appointment on Friday']) {
        final p = item('Passport', inDays(400), notes: notes);
        expect(p.dateKind, DateKind.expiry, reason: notes);
        expect(p.canRenew, isTrue, reason: notes);
        expect(p.dateCaption(fmt), startsWith('Renew by '), reason: notes);
        expect(p.renewalExpiry(fmt), 'Expires ${fmt(inDays(400))}', reason: notes);
      }
    });

    test('a day given as the one to renew by isn’t moved', () {
      Memory typed(String text) => memoryFromParsed(SmartParser().parseText(text));
      for (final text in [
        'Passport due 5 Oct 2037',
        'Passport is due on 5 Oct 2037',
        'Passport due for renewal 5 Oct 2037',
        'My visa is due 5 Oct 2037',
        'Passport renewal due 5 Oct 2037',
        'Passport deadline 5 Oct 2037',
        'Renew passport by 5 Oct 2037',
        'Renew my passport before 5 Oct 2037',
        'Passport must be renewed by 5 Oct 2037',
        'Passport, get renewed by 5 Oct 2037',
      ]) {
        final m = typed(text);
        expect(m.expiryDate, DateTime(2037, 10, 5), reason: text);
        expect(m.renewBy, isNull, reason: text);
        expect(m.dateCaption(fmt), contains(fmt(DateTime(2037, 10, 5))), reason: text);
      }
      for (final text in [
        'Passport expires 5 Oct 2037',
        'Passport 5 Oct 2037',
        'Passport valid until 5 Oct 2037, renewal takes 3 weeks',
        'Passport expires 5 Oct 2037, renew by April',
      ]) {
        expect(typed(text).renewBy, DateTime(2037, 4, 5), reason: text);
      }
      // Notes that only talk about renewing say nothing about the date.
      for (final notes in [
        'Renew online, takes 3 weeks',
        'Renewed on time',
        'Renewed on 1 Jan 2026',
        'Was renewed by post on 1 Jan 2026',
        'Has been renewed on 1 Jan 2026',
        'Fee due at the office',
      ]) {
        expect(item('Passport', inDays(900), notes: notes).renewBy, isNotNull, reason: notes);
      }
    });

    test('appointments and bills never get a renew-by day', () {
      for (final title in ['Visa appointment', 'Passport interview', 'Visa fee', 'Dentist', 'Phone bill']) {
        final m = item(title, inDays(400), category: MemoryCategory.other);
        expect(m.renewBy, isNull, reason: title);
        expect(m.canRenew, isFalse, reason: title);
        expect(m.dateCaption(fmt), isNot(contains('Renew')), reason: title);
        expect(m.countdownText, isNot(contains('renew')), reason: title);
      }
    });
  });
}

class _Settings extends SettingsNotifier {
  _Settings(this._initial);
  final AppSettings _initial;

  @override
  AppSettings build() => _initial;
}

class _Vault extends VaultNotifier {
  _Vault(this._seed);
  final List<Memory> _seed;

  @override
  Future<List<Memory>> build() async => _seed;
}
