import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/memory_detail_screen.dart';
import 'package:vaulty/services/analytics.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/notification_service.dart';
import 'package:vaulty/services/reminder_store.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/splash_intro.dart';

/// The buttons on a reminder: "Renewed it" and "Remind me later".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 22, 9, 5);
  DateTime day(int from) => DateTime(now.year, now.month, now.day + from);
  const defaults = ReminderDefaults(offsets: [30, 7, 1, 0], minutes: 9 * 60);

  Memory item(
    String id, {
    DateTime? due,
    Recurrence recurrence = Recurrence.none,
    MemoryCategory category = MemoryCategory.expiryDoc,
    bool remind = true,
    bool archived = false,
  }) => Memory(
    id: id,
    title: 'Passport',
    category: category,
    expiryDate: due ?? day(30),
    recurrence: recurrence,
    remind: remind,
    isArchived: archived,
    createdAt: now,
    updatedAt: now,
  );

  ReminderNote note({
    ReminderKind kind = ReminderKind.expiry,
    int daysLeft = 30,
    bool snoozed = false,
    String id = 'p',
  }) => ReminderNote(
    memoryId: id,
    title: 'Passport',
    kind: kind,
    due: day(daysLeft),
    daysLeft: daysLeft,
    minutes: 9 * 60,
    snoozed: snoozed,
  );

  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('vaulty_reminders_test');
    ReminderStore.supportDirectory = () async => dir;
  });
  tearDown(() => dir.delete(recursive: true));

  group('which buttons', () {
    test('a document can be renewed or put off, a week at a time until the last week', () {
      expect(note(daysLeft: 30).offersRenewed, isTrue);
      expect(note(daysLeft: 30).later, ReminderButton.remindNextWeek);
      expect(note(daysLeft: 8).later, ReminderButton.remindNextWeek);
      expect(note(daysLeft: 7).later, ReminderButton.remindTomorrow);
      expect(note(daysLeft: 0).later, ReminderButton.remindTomorrow, reason: 'still to be sorted');
      expect(note(daysLeft: -2).later, ReminderButton.remindTomorrow);
    });

    test('a bill or a birthday can only be put off while there is time', () {
      for (final kind in [ReminderKind.renewal, ReminderKind.occasion]) {
        expect(note(kind: kind).offersRenewed, isFalse);
        expect(note(kind: kind, daysLeft: 1).later, ReminderButton.remindTomorrow);
        expect(note(kind: kind, daysLeft: 0).later, isNull);
      }
    });
  });

  group('the payload', () {
    test('carries what the reminder said, and nothing else from the item', () {
      final m = item('p').copyWith(
        rawContent: 'NOTES',
        metadata: const [MetaEntry(id: 'x', key: 'Number', value: 'K8812447')],
      );
      final planned = PlannedReminder(m, day(30), 7, DateTime(2027, 1, 14, 9));
      final payload = ReminderNote.of(planned).encode();
      expect(payload, isNot(contains('NOTES')));
      expect(payload, isNot(contains('K8812447')));
      final back = ReminderNote.decode(payload)!;
      expect(
        (back.memoryId, back.title, back.kind, back.due, back.daysLeft, back.minutes, back.snoozed),
        ('p', 'Passport', ReminderKind.expiry, day(30), 7, 540, false),
      );
    });

    test('from an older build still opens its item; anything broken opens nothing', () {
      expect(NotificationService.memoryIdFrom('some-id'), 'some-id');
      expect(NotificationService.memoryIdFrom(note().encode()), 'p');
      expect(NotificationService.memoryIdFrom('{"id":'), isNull);
      expect(ReminderNote.decode('some-id'), isNull);
    });

    test('a tap says whether it was “Renewed it”', () {
      ReminderTap? tap(String? action, String? payload) => NotificationService.tapFrom(
        NotificationResponse(
          notificationResponseType: action == null
              ? NotificationResponseType.selectedNotification
              : NotificationResponseType.selectedNotificationAction,
          actionId: action,
          payload: payload,
        ),
      );
      expect(tap(null, note().encode())!.renewed, isFalse);
      expect(tap(NotificationService.renewId, note().encode())!.renewed, isTrue);
      expect(tap(NotificationService.renewId, 'old-id')!.note, isNull);
      expect(tap(null, null), isNull);
    });
  });

  test('putting off keeps the time of day and counts the days again', () {
    final next = note(daysLeft: 7).putOff(ReminderButton.remindTomorrow, now);
    expect((next.at, next.daysLeft, next.snoozed), (DateTime(2026, 12, 23, 9), 6, true));
    expect(next.words.$1, 'Passport expires in 6 days');
    final late = note(daysLeft: 0).putOff(ReminderButton.remindTomorrow, now);
    expect(late.words.$1, 'Passport expired yesterday');
    expect(late.putOff(ReminderButton.remindTomorrow, day(1)).words.$1, 'Passport expired 2 days ago');
    expect(note(daysLeft: 30).putOff(ReminderButton.remindNextWeek, now).at, DateTime(2026, 12, 29, 9));
  });

  group('planning with a put-off reminder', () {
    Snooze snooze(int inDays, {int due = 30}) =>
        Snooze(memoryId: 'p', due: day(due), at: day(inDays).add(const Duration(hours: 9)));

    List<PlannedReminder> plan(Memory m, Snooze s) =>
        planReminders([m], defaults, now, snoozes: [s]).where((r) => r.snoozed).toList();

    test('brings it back once, on its own day', () {
      final back = plan(item('p'), snooze(5)).single;
      expect((back.at, back.offsetDays), (DateTime(2026, 12, 27, 9), 25));
    });

    test('leaves it out on a day the item reminds anyway', () {
      expect(plan(item('p'), snooze(23)), isEmpty);
    });

    test('forgets it once the item moved on', () {
      expect(plan(item('p', due: day(395)), snooze(5)), isEmpty, reason: 'renewed');
      expect(plan(item('p', archived: true), snooze(5)), isEmpty);
      expect(plan(item('p', remind: false), snooze(5)), isEmpty);
      expect(plan(item('other'), snooze(5)), isEmpty, reason: 'deleted');
      expect(plan(item('p'), snooze(-1)), isEmpty, reason: 'already shown');
    });

    test('comes back for any date of a repeating item, near, far or just gone', () {
      Memory every(Recurrence r, {int from = 0}) => Memory(
        id: 'p',
        title: 'Yoga class',
        rawContent: '',
        category: MemoryCategory.other,
        createdAt: now,
        updatedAt: now,
        expiryDate: day(from),
        recurrence: r,
        reminderOffsets: const [14],
      );
      final weekly = every(Recurrence.weekly);
      for (final due in [14, 21, 0]) {
        expect(snoozeStands(snooze(1, due: due), weekly, now), isTrue, reason: 'due in $due days');
      }
      expect(plan(weekly, snooze(1, due: 14)).single.offsetDays, 13);
      final gone = every(Recurrence.weekly, from: -8);
      expect(plan(gone, snooze(1, due: -1)).single.offsetDays, -2);
      // Moved to another weekday, or not yet started, it has no such date.
      expect(snoozeStands(snooze(1, due: 15), weekly, now), isFalse);
      expect(snoozeStands(snooze(1, due: -7), weekly, now), isFalse);
    });

    test('comes even after the date, for a document that ran out', () {
      final back = plan(item('p', due: day(0)), snooze(1, due: 0)).single;
      expect(back.offsetDays, -1);
    });
  });

  group('“Remind me later” without opening the app', () {
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    var pending = <Map<String, Object?>>[];

    setUp(() {
      calls.clear();
      pending = [];
      FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'pendingNotificationRequests' ? pending : null;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    // The plugin refuses a time that has passed, so these use the real clock.
    final today = DateTime.now();

    /// A reminder that comes [inDays] days from now, about a date in [due].
    ReminderNote live({int due = 30, int inDays = 0, bool snoozed = false}) => ReminderNote(
      memoryId: 'p',
      title: 'Passport',
      kind: ReminderKind.expiry,
      due: DateTime(today.year, today.month, today.day + due),
      daysLeft: due - inDays,
      minutes: 540,
      snoozed: snoozed,
    );
    List<Map> scheduled() => [
      for (final c in calls)
        if (c.method == 'zonedSchedule') c.arguments as Map,
    ];

    test('schedules it, and leaves the app a note of when and that it was tapped', () async {
      await NotificationService.putOff('later_week', live().encode());
      final shown = scheduled().single;
      expect(shown['title'], 'Passport expires in 23 days');
      expect(ReminderNote.decode(shown['payload'] as String)!.snoozed, isTrue);
      final actions = (shown['platformSpecifics'] as Map)['actions'] as List;
      expect(actions.map((a) => (a as Map)['title']), ['Renewed it', 'Remind me next week']);

      final kept = (await ReminderStore.snoozes()).single;
      expect(daysBetween(today, kept.at), 7);
      final onDisk = [for (final f in dir.listSync(recursive: true).whereType<File>()) f.readAsStringSync()].join();
      expect(onDisk, isNot(contains('Passport')), reason: 'no title outside the encrypted vault');
      expect(await ReminderStore.takeTaps(), [(button: ReminderButton.remindNextWeek, daysLeft: 30, snoozed: false)]);
      expect(await ReminderStore.takeTaps(), isEmpty, reason: 'reported once');
    });

    test('a tap is counted once, even when the app looks twice at the same time', () async {
      for (var i = 0; i < 3; i++) {
        await NotificationService.putOff('later_week', live().encode());
      }
      final taken = await Future.wait([for (var i = 0; i < 4; i++) ReminderStore.takeTaps()]);
      expect(taken.expand((t) => t), hasLength(3));
    });

    test('keeps the reminder on screen until the next one is waiting', () async {
      await NotificationService.putOff('later_week', live().encode(), shownId: 12);
      final order = [for (final c in calls) c.method];
      expect(order.last, 'cancel');
      expect((calls.last.arguments as Map)['id'], 12);
      expect(order, contains('zonedSchedule'));
      final actions = ((scheduled().single['platformSpecifics'] as Map)['actions'] as List).cast<Map>();
      expect(
        {for (final a in actions) a['title']: a['cancelNotification']},
        {'Renewed it': true, 'Remind me next week': false},
      );
    });

    test('and leaves it there when the next one couldn’t be scheduled', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'zonedSchedule') throw PlatformException(code: 'no');
        return call.method == 'pendingNotificationRequests' ? pending : null;
      });
      await expectLater(
        NotificationService.putOff('later_week', live().encode(), shownId: 12),
        throwsA(isA<PlatformException>()),
      );
      expect([for (final c in calls) c.method], isNot(contains('cancel')));
      expect(await ReminderStore.snoozes(), hasLength(1), reason: 'the app brings it back when opened');
      expect(await ReminderStore.takeTaps(), isEmpty, reason: 'so a tap can’t be what tells the app');
      expect(await NotificationService.lostSnooze(), isTrue);
    });

    test('the app plans again only for one that nothing is waiting to bring back', () async {
      expect(await NotificationService.lostSnooze(), isFalse);
      expect(calls, isEmpty, reason: 'nothing was put off');
      await NotificationService.putOff('later_week', live().encode());
      for (final (what, waiting, lost) in [
        ('itself', live(inDays: 7, snoozed: true), false),
        ('the item’s own reminder that day', live(inDays: 7), false),
        ('one on another day', live(inDays: 8), true),
      ]) {
        pending = [
          {'id': 4, 'title': 't', 'body': 'b', 'payload': waiting.encode()},
        ];
        expect(await NotificationService.lostSnooze(), lost, reason: what);
      }
      pending = [];
      final after = today.add(const Duration(days: 9));
      expect(await NotificationService.lostSnooze(now: after), isFalse, reason: 'its time has passed');
    });

    test('adds nothing on a day the item reminds anyway', () async {
      pending = [
        {'id': 4, 'title': 't', 'body': 'b', 'payload': live(inDays: 7).encode()},
      ];
      await NotificationService.putOff('later_week', live().encode(), shownId: 12);
      expect(scheduled(), isEmpty);
      expect((calls.last.arguments as Map)['id'], 12, reason: 'still leaves the screen');
    });

    test('on such a day, one put off earlier still goes', () async {
      pending = [
        {'id': 4, 'title': 't', 'body': 'b', 'payload': live(inDays: 7).encode()},
        {'id': 9, 'title': 't', 'body': 'b', 'payload': live(inDays: 1, snoozed: true).encode()},
      ];
      await NotificationService.putOff('later_week', live().encode());
      expect(calls.where((c) => c.method == 'cancel').map((c) => (c.arguments as Map)['id']), [9]);
      expect(scheduled(), isEmpty);
    });

    test('put off again, the new time replaces the old', () async {
      pending = [
        {'id': 9, 'title': 't', 'body': 'b', 'payload': live(inDays: 7, snoozed: true).encode()},
      ];
      await NotificationService.putOff('later_tomorrow', live(due: 5).encode());
      expect(calls.where((c) => c.method == 'cancel').map((c) => (c.arguments as Map)['id']), [9]);
      expect(scheduled(), hasLength(1));
      expect(await ReminderStore.snoozes(), hasLength(1));
    });

    test('ignores anything it doesn’t know', () async {
      await NotificationService.putOff('renew', live().encode());
      await NotificationService.putOff('later_week', 'old-id');
      await NotificationService.putOff(null, null);
      expect(calls, isEmpty);
      expect(await ReminderStore.snoozes(), isEmpty);
    });
  });

  test('clearing reminders leaves nothing behind, and an unreadable note is dropped', () async {
    await ReminderStore.put(Snooze(memoryId: 'a/../b', due: day(3), at: day(1)));
    expect((await ReminderStore.snoozes()).single.memoryId, 'a/../b');
    File('${dir.path}/reminders/snooze-bad').writeAsStringSync('{');
    expect(await ReminderStore.snoozes(), hasLength(1));
    expect(File('${dir.path}/reminders/snooze-bad').existsSync(), isFalse);
    await ReminderStore.clear();
    expect(dir.listSync(), isEmpty);
  });

  group('“Renewed it” opens the item', () {
    /// The vault loads, then the sheet slides up.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    Future<_Lock> pump(WidgetTester tester, {required DateTime about, bool lock = false, Future<void>? opening}) async {
      final unlocked = _Lock();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(() => _Settings(lock)),
            vaultProvider.overrideWith(() => _Vault([item('p', due: day(3))], opening)),
            tagsProvider.overrideWith((ref) async => const <Tag>[]),
            archivedProvider.overrideWith((ref) async => const <Memory>[]),
            biometricProvider.overrideWith((ref) async => Biometric.faceId),
            splashDoneProvider.overrideWith(_SplashOver.new),
            unlockedProvider.overrideWith(() => unlocked),
          ],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: MemoryDetailScreen(memoryId: 'p', renewDue: about),
          ),
        ),
      );
      await settle(tester);
      return unlocked;
    }

    Future<void> finish(WidgetTester tester) async {
      // Vo's blink waits on a plain delay; let it lapse once he's gone.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }

    testWidgets('and asks for the new date', (tester) async {
      await pump(tester, about: day(3));
      expect(find.text('+ 10 years'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('and doesn’t call it gone while the vault opens', (tester) async {
      final opening = Completer<void>();
      await pump(tester, about: day(3), opening: opening.future);
      expect(find.text('Gone'), findsNothing);
      opening.complete();
      await settle(tester);
      expect(find.text('+ 10 years'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('but only once the vault is unlocked', (tester) async {
      final lock = await pump(tester, about: day(3), lock: true);
      expect(find.text('+ 10 years'), findsNothing);
      lock.set(true);
      await settle(tester);
      expect(find.text('+ 10 years'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('and doesn’t ask when it was renewed already', (tester) async {
      await pump(tester, about: day(-362));
      expect(find.text('+ 10 years'), findsNothing);
      await finish(tester);
    });
  });
}

class _Settings extends SettingsNotifier {
  _Settings(this.lock);
  final bool lock;

  @override
  AppSettings build() => AppSettings(onboarded: true, name: 'Sam', lockEnabled: lock);
}

class _Vault extends VaultNotifier {
  _Vault(this._seed, [this._opening]);
  final List<Memory> _seed;
  final Future<void>? _opening;

  @override
  Future<List<Memory>> build() async {
    await _opening;
    return _seed;
  }
}

class _SplashOver extends SplashDone {
  @override
  bool build() => true;
}

class _Lock extends UnlockNotifier {
  @override
  bool build() => false;
}
