import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/memory_detail_screen.dart';
import 'package:vaulty/screens/memory_editor_screen.dart';
import 'package:vaulty/services/analytics.dart' show ReminderButton;
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/notification_service.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/common.dart';

/// Appointments, bills and documents each get the right words around their
/// date (#83): a dentist visit doesn't expire, and nobody renews a flight.
void main() {
  final now = DateTime.now();
  DateTime inDays(int days) => DateTime(now.year, now.month, now.day + days);

  Memory item(
    String title, {
    int days = 5,
    String notes = '',
    MemoryCategory category = MemoryCategory.other,
    Recurrence recurrence = Recurrence.none,
  }) => Memory(
    id: 'x',
    title: title,
    rawContent: notes,
    category: category,
    expiryDate: inDays(days),
    recurrence: recurrence,
    createdAt: now,
    updatedAt: now,
  );

  String iso(DateTime d) => '${d.year}-${d.month}-${d.day}';

  group('what a date means', () {
    void check(DateKind kind, List<Memory> items) {
      for (final m in items) {
        expect(m.dateKind, kind, reason: '${m.title} (${m.category.name})');
      }
    }

    test('things that happen', () {
      check(DateKind.event, [
        item('Dentist'),
        item('Flight to Rome'),
        item('Call the bank'),
        item('Google Pay cashback'),
        item('Dinner with Bill'),
        item('Rent a car'),
        item('Joe’s birthday'),
        item('Visa appointment', category: MemoryCategory.expiryDoc),
        item('Lease starts', category: MemoryCategory.expiryDoc),
        // The editor starts everything off as a fact.
        item('Dentist', category: MemoryCategory.staticFact),
        item('Flight to Rome', category: MemoryCategory.staticFact, notes: 'Bring passport'),
      ]);
    });

    test('things to pay or hand in', () {
      check(DateKind.due, [
        item('Phone bill'),
        item('Pay credit card', category: MemoryCategory.expiryDoc),
        item('Rent', recurrence: Recurrence.monthly),
        item('Assignment', notes: 'Assignment due Friday', category: MemoryCategory.expiryDoc),
        item('Netflix bill', category: MemoryCategory.subscription),
      ]);
    });

    test('things that run out or renew', () {
      check(DateKind.expiry, [
        item('Passport', category: MemoryCategory.expiryDoc),
        item('Passport'),
        item('Netflix', category: MemoryCategory.subscription, recurrence: Recurrence.monthly),
        item('Trip insurance', category: MemoryCategory.expiryDoc),
        item('Milk', notes: 'Milk best before 5 Jan'),
        item('Flight voucher', notes: 'Flight voucher expires 5 Jan'),
        item('Locker', category: MemoryCategory.staticFact),
        // A scanned page mentions all sorts of things.
        item(
          'Insurance',
          category: MemoryCategory.expiryDoc,
          notes: 'Call us or visit our website. Bills and payments. Valid until 14 Mar 2027',
        ),
      ]);
    });
  });

  test('a document’s end date is when it runs out, whatever else is due', () {
    DateKind of(String title, String notes) => item(title, notes: notes, category: MemoryCategory.expiryDoc).dateKind;
    expect(of('Residential Lease', 'Rent due on the 1st\nEnd date: 14 March 2027'), DateKind.expiry);
    expect(of('Residential Lease', '15 March 2026 to 14 March 2027\nRent is due on the first'), DateKind.expiry);
    expect(of('Contract', 'Invoices due in 30 days. Ends on 14 March 2027'), DateKind.expiry);
    // Still due: the document itself, a bill, and an appointment stays one.
    expect(of('Car insurance', 'Car insurance due 5 Jan'), DateKind.due);
    expect(of('Lease payment', 'Rent due 5 Jan'), DateKind.due);
    expect(of('Flat', 'Rent due 5 Jan'), DateKind.due);
    expect(of('Lease signing appointment', 'End date: 14 March 2027'), DateKind.event);
  });

  test('words around the date', () {
    final dentist = item('Dentist'), bill = item('Phone bill');
    final passport = item('Passport', category: MemoryCategory.expiryDoc);
    Memory on(Memory m, int days) => m.copyWith(expiryDate: inDays(days));

    expect(dentist.countdownText, 'In 5 days');
    expect(dentist.spokenCountdown, 'in 5 days');
    expect(dentist.countdownUnit, 'days to go');
    expect(dentist.dateCaption(iso), iso(inDays(5)));
    expect(on(dentist, 0).countdownText, 'Today!');
    expect(on(dentist, -1).countdownText, 'Yesterday');
    expect(on(dentist, -3).countdownText, '3d ago');
    expect(on(dentist, -3).spokenCountdown, '3 days ago');
    expect(on(dentist, -1).countdownUnit, 'day ago');

    expect(bill.countdownText, '5 days left');
    expect(bill.spokenCountdown, 'due in 5 days');
    expect(bill.dateCaption(iso), 'Due ${iso(inDays(5))}');
    expect(on(bill, 0).countdownText, 'Due today!');
    expect(on(bill, -1).countdownText, 'Due yesterday');
    expect(on(bill, -3).countdownText, '3d overdue');
    expect(on(bill, -3).dateCaption(iso), 'Was due ${iso(inDays(-3))}');

    expect(passport.countdownText, '5 days left');
    expect(passport.spokenCountdown, 'expires in 5 days');
    expect(passport.dateCaption(iso), 'Expires ${iso(inDays(5))}');
    expect(on(passport, -3).countdownText, 'Expired 3d ago');
    expect(on(passport, -3).dateCaption(iso), 'Expired ${iso(inDays(-3))}');

    final bins = item('Bins', recurrence: Recurrence.weekly);
    expect(bins.dateCaption(iso), iso(inDays(5)));
    expect(bins.spokenCountdown, 'in 5 days');
    final netflix = item('Netflix', category: MemoryCategory.subscription, recurrence: Recurrence.monthly);
    expect(netflix.dateCaption(iso), 'Renews ${iso(inDays(5))}');
  });

  test('only what runs out can be renewed', () {
    expect(item('Passport', category: MemoryCategory.expiryDoc).canRenew, isTrue);
    expect(item('Locker', category: MemoryCategory.staticFact).canRenew, isTrue);
    expect(item('Car insurance', notes: 'Car insurance due 5 Jan').canRenew, isTrue);
    expect(item('Car insurance payment', notes: 'due 5 Jan').canRenew, isFalse);
    expect(item('Dentist').canRenew, isFalse);
    expect(item('Phone bill').canRenew, isFalse);
    expect(item('Joe’s birthday').canRenew, isFalse);
    expect(
      item('Netflix', category: MemoryCategory.subscription, recurrence: Recurrence.monthly).canRenew,
      isFalse,
      reason: 'it rolls over on its own',
    );
  });

  test('reminders use the same words', () {
    String title(Memory m, int days) => ReminderNote.of(PlannedReminder(m, m.nextDate!, days, DateTime.now())).words.$1;
    expect(title(item('Dentist'), 1), 'Dentist is tomorrow');
    expect(title(item('Dentist'), 7), 'Dentist is in 1 week');
    expect(title(item('Phone bill'), 0), 'Phone bill is due today');
    expect(title(item('Phone bill'), -1), 'Phone bill was due yesterday');
    expect(title(item('Phone bill'), -3), 'Phone bill was due 3 days ago');
    expect(title(item('Bins', recurrence: Recurrence.weekly), 1), 'Bins is tomorrow');
    expect(title(item('Passport', category: MemoryCategory.expiryDoc), 1), 'Passport expires tomorrow');
    expect(title(item('Joe’s birthday', recurrence: Recurrence.yearly), 0), 'Joe’s birthday is today');
  });

  test('a reminder read late and put off past its date looks back', () {
    // Left on screen until the day itself, then "Remind me tomorrow".
    (String, String) late(Memory m, {int daysOn = 0}) {
      final due = m.nextDate!;
      return ReminderNote.of(
        PlannedReminder(m, due, 1, DateTime(due.year, due.month, due.day - 1, 9)),
      ).putOff(ReminderButton.remindTomorrow, DateTime(due.year, due.month, due.day + daysOn, 18)).words;
    }

    final birthday = item('Joe’s birthday', recurrence: Recurrence.yearly);
    final netflix = item('Netflix', category: MemoryCategory.subscription, recurrence: Recurrence.monthly);
    expect(late(item('Dentist')).$1, 'Dentist was yesterday');
    expect(late(item('Dentist'), daysOn: 2).$1, 'Dentist was 3 days ago');
    expect(late(birthday).$1, 'Joe’s birthday was yesterday');
    expect(late(birthday, daysOn: 1).$1, 'Joe’s birthday was 2 days ago');
    expect(late(netflix).$1, 'Netflix renewed yesterday');
    expect(late(netflix, daysOn: 1).$1, 'Netflix renewed 2 days ago');
    expect(late(item('Phone bill')).$1, 'Phone bill was due yesterday');
    expect(late(item('Passport', category: MemoryCategory.expiryDoc)).$1, 'Passport expired yesterday');

    // Something that comes round again isn't for deleting.
    expect(late(item('Dentist')).$2, contains('delete it'));
    expect(late(item('Phone bill')).$2, contains('delete it'));
    expect(late(item('Yoga class', recurrence: Recurrence.weekly)).$2, isNot(contains('delete')));
    expect(late(item('Rent', recurrence: Recurrence.monthly)).$2, isNot(contains('delete')));
  });

  test('a reminder’s buttons fit what it’s about', () {
    // Through the payload, as that's all a button has to go by.
    (bool, ReminderButton?) buttons(Memory m, int days) {
      final n = ReminderNote.decode(ReminderNote.of(PlannedReminder(m, m.nextDate!, days, DateTime.now())).encode())!;
      return (n.offersRenewed, n.later);
    }

    const tomorrow = ReminderButton.remindTomorrow;
    // An appointment isn't renewed, and is over once it's been.
    expect(buttons(item('Dentist'), 1), (false, tomorrow));
    expect(buttons(item('Dentist'), 0), (false, null));
    // A bill isn't renewed either, but still has to be paid.
    expect(buttons(item('Phone bill'), 0), (false, tomorrow));
    expect(buttons(item('Phone bill'), -2), (false, tomorrow));
    expect(buttons(item('Rent', recurrence: Recurrence.monthly), 0), (false, null), reason: 'the next one is coming');
    // A passport is, whether it expires or is due.
    expect(buttons(item('Passport', category: MemoryCategory.expiryDoc), 0), (true, tomorrow));
    expect(buttons(item('Passport due', category: MemoryCategory.expiryDoc), 0), (true, tomorrow));
    // Put off, it keeps them.
    final off = ReminderNote.of(
      PlannedReminder(
        item('Passport due', category: MemoryCategory.expiryDoc),
        DateTime(2027, 1, 5),
        0,
        DateTime(2027, 1, 5, 9),
      ),
    ).putOff(tomorrow, DateTime(2027, 1, 5, 9));
    expect((off.offersRenewed, off.words.$1), (true, 'Passport due was due yesterday'));
  });

  group('screens', () {
    Future<void> pump(
      WidgetTester tester,
      Widget home,
      Memory m, {
      Size size = const Size(412, 915),
      double text = 1,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(_Settings.new),
            vaultProvider.overrideWith(() => _Vault([m])),
            tagsProvider.overrideWith((ref) async => const <Tag>[]),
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

    testWidgets('an appointment’s page has no "Expires" and no "Renewed it"', (tester) async {
      await pump(tester, const MemoryDetailScreen(memoryId: 'x'), item('Dentist'));
      expect(find.text('days to go'), findsOneWidget);
      expect(find.textContaining('Expire'), findsNothing);
      expect(find.text('Renewed it'), findsNothing);
      await finish(tester);
    });

    testWidgets('a passport’s page still has both', (tester) async {
      await pump(tester, const MemoryDetailScreen(memoryId: 'x'), item('Passport', category: MemoryCategory.expiryDoc));
      expect(find.textContaining('Expires'), findsOneWidget);
      expect(find.text('Renewed it'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a repeat says how often', (tester) async {
      await pump(
        tester,
        const MemoryDetailScreen(memoryId: 'x'),
        item('Car service', recurrence: Recurrence.halfYearly),
      );
      expect(find.text('Repeats every 6 months'), findsOneWidget);
      expect(find.textContaining('Renews'), findsNothing);
      await finish(tester);
    });

    // An overflow fails these on its own.
    for (final (size, text) in [(const Size(320, 640), 1.0), (const Size(360, 760), 2.0)]) {
      testWidgets('every repeat can be picked at ${size.width.toInt()}pt, text x$text', (tester) async {
        final m = item('Car service');
        await pump(
          tester,
          MemoryEditorScreen(initial: m),
          m,
          size: size,
          text: text,
        );
        for (final r in Recurrence.values) {
          final chip = find.widgetWithText(VChip, r.label);
          await tester.scrollUntilVisible(chip, 120, scrollable: find.byType(Scrollable).first);
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(chip);
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.widget<VChip>(chip).selected, isTrue, reason: r.label);
          final box = tester.getRect(chip);
          expect(box.left >= 0 && box.right <= size.width, isTrue, reason: '${r.label} fits: $box');
        }
        await finish(tester);
      });
    }
  });
}

class _Settings extends SettingsNotifier {
  @override
  AppSettings build() => const AppSettings(onboarded: true, name: 'Sam');
}

class _Vault extends VaultNotifier {
  _Vault(this.items);
  final List<Memory> items;

  @override
  Future<List<Memory>> build() async => items;
}
