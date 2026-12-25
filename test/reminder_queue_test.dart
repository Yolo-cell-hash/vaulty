import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/memory_repository.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/analytics.dart' show ReminderButton;
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/notification_service.dart';
import 'package:vaulty/services/reminder_store.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';

/// Bringing the phone's reminders in line with the vault must never lose one
/// that's due (#104), on Android or on iOS.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const defaults = ReminderDefaults(offsets: [30, 7, 1, 0], minutes: 9 * 60);

  Memory item(
    String id,
    DateTime due, {
    String? title,
    MemoryCategory category = MemoryCategory.expiryDoc,
    Recurrence recurrence = Recurrence.none,
    List<int>? offsets,
    int? minutes,
    bool remind = true,
    bool archived = false,
  }) => Memory(
    id: id,
    title: title ?? id,
    category: category,
    expiryDate: due,
    recurrence: recurrence,
    reminderOffsets: offsets,
    reminderMinutes: minutes,
    remind: remind,
    isArchived: archived,
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );

  /// The reminder [daysLeft] days before [m]'s date.
  ReminderNote noteFor(Memory m, int daysLeft, {bool snoozed = false}) {
    final d = m.expiryDate!, minutes = m.effectiveMinutes(defaults);
    final at = DateTime(d.year, d.month, d.day - daysLeft, minutes ~/ 60, minutes % 60);
    return ReminderNote.of(PlannedReminder(m, d, daysLeft, at, snoozed: snoozed));
  }

  group('which reminders are late', () {
    final now = DateTime(2026, 12, 22, 9, 5);
    DateTime day(int from) => DateTime(now.year, now.month, now.day + from);

    Map<int, PlannedReminder> late(Map<int, ReminderNote> waiting, List<Memory> items) =>
        lateReminders(waiting, items, defaults, now, planned: planReminders(items, defaults, now));

    test('one whose time has come and that is still waiting', () {
      final passport = item('passport', day(7)), visa = item('visa', day(8));
      final found = late({1: noteFor(passport, 7), 2: noteFor(passport, 1), 3: noteFor(visa, 7)}, [passport, visa]);
      expect(found.keys, [1], reason: 'the others are still to come');
      final note = ReminderNote.of(found[1]!);
      expect((note.words.$1, note.daysLeft, note.minutes), ('passport expires in a week', 7, 540));
    });

    test('says how many days are left today, not when it should have come', () {
      final m = item('Passport', day(5));
      expect(ReminderNote.of(late({1: noteFor(m, 7)}, [m])[1]!).words.$1, 'Passport expires in 5 days');
      final gone = item('Passport', day(-1));
      expect(ReminderNote.of(late({1: noteFor(gone, 0)}, [gone])[1]!).words.$1, 'Passport expired yesterday');
    });

    test('goes by the item as it is now', () {
      final before = item('p', day(0), title: 'Pasport');
      final after = item('p', day(0), title: 'Passport');
      expect(late({1: noteFor(before, 0)}, [after])[1]!.memory.title, 'Passport');
    });

    test('only the latest of an item’s, and none from over a week ago', () {
      final m = item('p', day(1));
      expect(late({1: noteFor(m, 7), 2: noteFor(m, 1), 3: noteFor(m, 30)}, [m]).keys, [2]);
      expect(late({2: noteFor(m, 1), 1: noteFor(m, 7)}, [m]).keys, [2], reason: 'in any order');
      expect(late({3: noteFor(m, 30)}, [m]), isEmpty);
    });

    test('not when the item is dealt with, or asks for something else', () {
      final m = item('p', day(0));
      final waiting = {1: noteFor(m, 0)};
      expect(late(waiting, [m]).keys, [1]);
      for (final (what, items) in [
        ('deleted', <Memory>[]),
        ('renewed', [item('p', day(365))]),
        ('muted', [item('p', day(0), remind: false)]),
        ('archived', [item('p', day(0), archived: true)]),
        (
          'no reminder on the day any more',
          [
            item('p', day(0), offsets: [7]),
          ],
        ),
        ('moved to later today', [item('p', day(0), minutes: 20 * 60)]),
      ]) {
        expect(late(waiting, items), isEmpty, reason: what);
      }
    });

    test('one that was put off counts too, whatever days the item reminds on', () {
      final m = item('p', day(3));
      final found = late({1: noteFor(m, 3, snoozed: true)}, [m]);
      expect(found[1]!.snoozed, isTrue);
      expect(late({1: noteFor(m, 3)}, [m]), isEmpty);
    });

    test('any date of a repeating item', () {
      final m = item('Rent', DateTime(2026, 1, 22), recurrence: Recurrence.monthly, offsets: [0]);
      final waiting = {1: ReminderNote.of(PlannedReminder(m, day(0), 0, DateTime(2026, 12, 22, 9)))};
      expect(late(waiting, [m]).keys, [1]);
    });
  });

  test('a tag tells the item and the date, and nothing else reads as one', () {
    final n = noteFor(item('a|b', DateTime(2027, 1, 5)), 0);
    expect(ReminderNote.aboutTag(n.tag), ('a|b', DateTime(2027, 1, 5)));
    for (final other in [null, '', 'ranker_group', '2027-01-05', '2027-01-05|', 'not-a-date|x']) {
      expect(ReminderNote.aboutTag(other), isNull, reason: '$other');
    }
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    group('on ${platform.name}', () {
      late _Phone phone;
      late Directory dir;
      final rows = _Rows();
      // The plugin goes by the real clock, so these do too.
      late DateTime today, due;
      late int minutes;

      setUp(() {
        debugDefaultTargetPlatformOverride = platform;
        phone = _Phone(android: platform == TargetPlatform.android);
        FlutterLocalNotificationsPlatform.instance = phone.android
            ? AndroidFlutterLocalNotificationsPlugin()
            : IOSFlutterLocalNotificationsPlugin();
        messenger.setMockMethodCallHandler(_Phone.channel, phone.handle);
        dir = Directory.systemTemp.createTempSync('reminders');
        ReminderStore.supportDirectory = () async => dir;
        rows.last = null;
        final now = DateTime.now();
        today = DateTime(now.year, now.month, now.day);
        // Its reminders came five minutes ago.
        final came = now.subtract(const Duration(minutes: 5));
        due = DateTime(came.year, came.month, came.day);
        minutes = came.hour * 60 + came.minute;
      });
      tearDown(() {
        messenger.setMockMethodCallHandler(_Phone.channel, null);
        debugDefaultTargetPlatformOverride = null;
        dir.deleteSync(recursive: true);
      });

      Future<void> reschedule(List<Memory> items) => NotificationService.rescheduleAll(items, rows, defaults);
      DateTime inDays(int n) => DateTime(today.year, today.month, today.day + n);

      test('one that is due but not shown yet is shown, once, and nothing else is lost', () async {
        final dentist = item('dentist', due, minutes: minutes);
        final passport = item('passport', inDays(60));
        phone
          ..waits(1, noteFor(dentist, 0))
          ..waits(2, noteFor(passport, 30));
        await reschedule([dentist, passport]);
        expect(phone.shownItems, ['dentist']);
        expect(phone.waitingItems, everyElement('passport'));
        expect(phone.waiting, hasLength(4));

        await reschedule([dentist, passport]);
        expect(phone.shownItems, ['dentist'], reason: 'not again');
        expect(phone.shows, 1);
      });

      test('shows it before letting go of the one that waits', () async {
        final m = item('p', due, minutes: minutes);
        phone.waits(1, noteFor(m, 0));
        await reschedule([m]);
        expect(phone.calls.indexOf('show'), lessThan(phone.calls.indexOf('cancel')));
        expect(phone.calls, isNot(contains('cancelAll')));
      });

      test('keeps it waiting when it can’t be shown', () async {
        final m = item('p', due, minutes: minutes);
        phone
          ..waits(1, noteFor(m, 0))
          ..failing = 'show';
        await reschedule([m]);
        expect(phone.waiting.keys, contains(phone.id(1)));
        phone.failing = null;
        await reschedule([m]);
        expect(phone.shownItems, ['p']);
      });

      test('two runs at once show it once', () async {
        final m = item('p', due, minutes: minutes), other = item('q', inDays(60));
        phone.waits(1, noteFor(m, 0));
        await Future.wait([
          for (var i = 0; i < 3; i++) reschedule([m, other]),
        ]);
        expect(phone.shows, 1);
        expect(phone.waiting, hasLength(4), reason: 'and leave no doubles');
      });

      test('those on screen stay, until their item is dealt with', () async {
        final items = [
          for (final id in ['a', 'renewed', 'deleted', 'muted', 'archived']) item(id, today),
        ];
        for (final (i, m) in items.indexed) {
          phone.onScreen(i + 1, noteFor(m, 0));
        }
        await reschedule(items);
        expect(phone.shownItems, ['a', 'renewed', 'deleted', 'muted', 'archived']);
        await reschedule([
          items[0],
          item('renewed', inDays(365)),
          item('muted', today, remind: false),
          item('archived', today, archived: true),
        ]);
        expect(phone.shownItems, ['a']);
      });

      test('leaves alone what it doesn’t know on screen', () async {
        phone.shown[(77, phone.android ? 'ranker_group' : null)] = {'id': 77};
        await reschedule([]);
        expect(phone.shown, hasLength(1));
      });

      test('a waiting one keeps its place, with its new words', () async {
        final before = item('p', inDays(60), title: 'Pasport'), after = item('p', inDays(60), title: 'Passport');
        await reschedule([before]);
        final ids = phone.waiting.keys.toSet();
        expect(ids, hasLength(4));
        phone.calls.clear();
        await reschedule([after]);
        expect(phone.waiting.keys.toSet(), ids);
        expect(phone.calls, isNot(contains('cancel')));
        expect(phone.waiting.values.map((a) => a['title']), everyElement(startsWith('Passport')));
        expect({for (final r in rows.last!) r.notificationId}, {for (final id in ids) '$id'});
      });

      test('never has more than 60 waiting, even when all of them change', () async {
        List<Memory> many(String name) => [for (var i = 0; i < 30; i++) item('$name$i', inDays(40 + i))];
        await reschedule(many('a'));
        expect(phone.waiting, hasLength(60));
        await reschedule(many('b'));
        expect(phone.waitingItems, everyElement(startsWith('b')));
        expect((phone.waiting.length, phone.mostWaiting), (60, 60));
      });

      test('a reminder nobody can read, such as an old backup one, goes', () async {
        phone.waiting[9] = {'id': 9, 'title': 't', 'body': 'b', 'payload': NotificationService.oldBackupPayload};
        phone.waiting[10] = {'id': 10, 'title': 't', 'body': 'b', 'payload': 'passport'};
        await reschedule([item('passport', inDays(10))]);
        expect(phone.waiting, hasLength(3));
        expect(phone.waiting.keys, isNot(anyOf(contains(9), contains(10))));
        expect(phone.shown, isEmpty);
      });

      test('leaves them waiting when the phone can’t say which do, and catches up later', () async {
        final m = item('p', due, minutes: minutes), other = item('q', inDays(60)), gone = item('gone', today);
        phone
          ..waits(1, noteFor(m, 0))
          ..waits(2, noteFor(other, 30))
          ..onScreen(3, noteFor(gone, 0))
          ..failing = 'pendingNotificationRequests';
        await reschedule([m, other]);
        expect(phone.waiting.keys, [phone.id(1), phone.id(2)], reason: 'none lost, no doubles');
        expect(phone.shown, isEmpty, reason: 'the deleted one’s still goes');
        expect(rows.last, isNull, reason: 'the list of what waits still holds');

        phone.failing = null;
        await reschedule([m, other]);
        expect(phone.shownItems, ['p']);
        expect(phone.waitingItems, ['q', 'q', 'q', 'q']);
      });

      test('an older run stops for a newer one, which knows what was deleted', () async {
        final gone = item('gone', inDays(60)), kept = item('kept', inDays(60));
        final first = reschedule([gone, kept]);
        // Well into the first run.
        while (phone.waiting.length < 2) {
          await Future<void>.delayed(Duration.zero);
        }
        await reschedule([kept]);
        await first;
        expect(phone.waitingItems, everyElement('kept'));
        expect(phone.waiting, hasLength(4));
        expect({for (final r in rows.last!) r.memoryId}, {'kept'});
      });

      test('clearing them all isn’t undone by a run still going', () async {
        phone.onScreen(5, noteFor(item('p', today), 0));
        final run = reschedule([item('p', inDays(60))]);
        while (phone.waiting.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        await NotificationService.cancelAll();
        await run;
        expect(phone.waiting, isEmpty);
        expect(phone.shown, isEmpty);
      });

      test('“Remind me tomorrow” takes the one on screen down, by an older build or not', () async {
        final m = item('p', today);
        phone.onScreen(5, noteFor(m, 0));
        await NotificationService.putOff('later_tomorrow', noteFor(m, 0).encode(), shownId: phone.id(5));
        expect(phone.shown, isEmpty);
        expect(phone.waitingItems, ['p']);
        phone.shown[(6, null)] = {'id': 6};
        await NotificationService.putOff('later_tomorrow', noteFor(m, 0).encode(), shownId: 6);
        expect(phone.shown, isEmpty);
        expect(phone.waiting, hasLength(1));
      });

      test('one put off whose time has come is shown too', () async {
        final m = item('p', DateTime(due.year, due.month, due.day + 3), minutes: minutes);
        final note = noteFor(m, 4).putOff(ReminderButton.remindTomorrow, due.subtract(const Duration(days: 1)));
        phone.waits(1, note);
        await reschedule([m]);
        expect(phone.shownItems, ['p']);
        expect(ReminderNote.decode(phone.shown.values.single['payload'] as String)!.snoozed, isTrue);
      });
    });
  }

  test('“Renewed it” takes its reminder down on Android', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final phone = _Phone(android: true);
    FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(_Phone.channel, phone.handle);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(_Phone.channel, null);
    });
    await NotificationService.init();
    final passport = noteFor(item('passport', DateTime(2027)), 0), visa = noteFor(item('visa', DateTime(2027)), 0);
    phone
      ..onScreen(5, passport)
      ..onScreen(6, visa);
    final tap = NotificationService.taps.first;
    await messenger.handlePlatformMessage(
      _Phone.channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('didReceiveNotificationResponse', {
          'notificationId': phone.id(5),
          'actionId': NotificationService.renewId,
          'notificationResponseType': NotificationResponseType.selectedNotificationAction.index,
          'payload': passport.encode(),
        }),
      ),
      (_) {},
    );
    expect((await tap).renewed, isTrue);
    await pumpEventQueue();
    expect(phone.shownItems, ['visa']);
  });

  test('an app that’s open hears of a reminder put off from its button (#133)', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final phone = _Phone(android: false);
    FlutterLocalNotificationsPlatform.instance = IOSFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(_Phone.channel, phone.handle);
    final dir = Directory.systemTemp.createTempSync('reminders');
    ReminderStore.supportDirectory = () async => dir;
    addTearDown(() {
      messenger.setMockMethodCallHandler(_Phone.channel, null);
      debugDefaultTargetPlatformOverride = null;
      dir.deleteSync(recursive: true);
    });
    final saved = <int>[];
    final app = NotificationService.putOffs().listen((_) async => saved.add((await ReminderStore.snoozes()).length));
    addTearDown(app.cancel);
    final bill = noteFor(item('bill', DateTime(2027)), 0);
    await onReminderButton(
      NotificationResponse(
        notificationResponseType: NotificationResponseType.selectedNotificationAction,
        id: phone.id(1),
        actionId: 'later_tomorrow',
        payload: bill.encode(),
      ),
    );
    await pumpEventQueue();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(saved, [1], reason: 'told once, after it was saved');
  });

  test('an open item lists a reminder that was put off from its button (#133)', () async {
    sqfliteFfiInit();
    Future<Database> open() => databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: VaultDatabase.schemaVersion,
        onConfigure: VaultDatabase.onConfigure,
        onCreate: VaultDatabase.onCreate,
        onUpgrade: VaultDatabase.onUpgrade,
        onOpen: VaultDatabase.onOpen,
      ),
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    FlutterSecureStorage.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('reminders');
    ReminderStore.supportDirectory = () async => dir;
    AttachmentStore.supportDirectory = () async => dir;
    VaultDatabase.useForTesting(await open(), reopen: open);
    initialSettings = const AppSettings(onboarded: true);
    final phone = _Phone(android: false);
    FlutterLocalNotificationsPlatform.instance = IOSFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(_Phone.channel, phone.handle);
    final container = ProviderContainer();
    addTearDown(() async {
      container.dispose();
      (await VaultDatabase.instance).close();
      messenger.setMockMethodCallHandler(_Phone.channel, null);
      debugDefaultTargetPlatformOverride = null;
      dir.deleteSync(recursive: true);
    });

    final now = DateTime.now();
    final bill = item('bill', DateTime(now.year, now.month, now.day - 2));
    await container.read(vaultProvider.future);
    final vault = container.read(vaultProvider.notifier);
    await vault.save(bill);
    // The page, open all along.
    container.listen(remindersProvider('bill'), (_, _) {});
    expect(await container.read(remindersProvider('bill').future), isEmpty, reason: 'all of them have passed');

    await NotificationService.putOff('later_tomorrow', noteFor(bill, 0).encode(), shownId: phone.id(1));
    // What coming back to the app does.
    vault.reschedule();
    final listed = (await container.read(remindersProvider('bill').future)).single.scheduledFor;
    expect(DateTime(listed.year, listed.month, listed.day), DateTime(now.year, now.month, now.day + 1));
  });
}

class _Rows extends MemoryRepository {
  List<Reminder>? last;

  @override
  Future<void> replaceAllReminders(List<Reminder> reminders) async => last = reminders;
}

/// Stands in for the plugin's native side. Android finds a reminder on screen
/// by its id and tag, and hands back the tag; iOS goes by the id alone, and
/// hands back the payload.
class _Phone {
  _Phone({required this.android});

  static const channel = MethodChannel('dexterous.com/flutter/local_notifications');

  final bool android;
  final waiting = <int, Map<Object?, Object?>>{};
  final shown = <(int, String?), Map<Object?, Object?>>{};
  final calls = <String>[];
  int shows = 0, mostWaiting = 0;

  /// A method that throws.
  String? failing;

  /// Every id is used once, as on a phone: the service remembers some.
  static int _phones = 0;
  final int _base = ++_phones * 1000;
  int id(int n) => _base + n;

  void waits(int n, ReminderNote r) => waiting[id(n)] = _args(id(n), r);
  void onScreen(int n, ReminderNote r) => shown[(id(n), android ? r.tag : null)] = _args(id(n), r);

  Map<Object?, Object?> _args(int id, ReminderNote n) => {
    'id': id,
    'title': n.words.$1,
    'body': n.words.$2,
    'payload': n.encode(),
  };

  static List<String> _items(Iterable<Map<Object?, Object?>> of) => [
    for (final a in of) NotificationService.memoryIdFrom(a['payload'] as String?)!,
  ];
  List<String> get waitingItems => _items(waiting.values);
  List<String> get shownItems => _items(shown.values);

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    if (call.method == failing) throw PlatformException(code: 'no');
    final args = call.arguments;
    switch (call.method) {
      case 'initialize':
        return true;
      case 'pendingNotificationRequests':
        return [
          for (final a in waiting.values)
            {'id': a['id'], 'title': a['title'], 'body': a['body'], 'payload': a['payload']},
        ];
      case 'getActiveNotifications':
        return [
          for (final MapEntry(key: (id, tag), value: a) in shown.entries)
            {'id': id, 'title': a['title'], 'body': a['body'], if (android) 'tag': tag else 'payload': a['payload']},
        ];
      case 'zonedSchedule':
        waiting[(args as Map)['id'] as int] = args;
        if (waiting.length > mostWaiting) mostWaiting = waiting.length;
      case 'show':
        shows++;
        final tag = ((args as Map)['platformSpecifics'] as Map?)?['tag'] as String?;
        shown[(args['id'] as int, android ? tag : null)] = args;
      case 'cancel':
        final id = (android ? (args as Map)['id'] : args) as int;
        waiting.remove(id);
        shown.remove((id, android ? (args as Map)['tag'] as String? : null));
      case 'cancelAll':
        waiting.clear();
        shown.clear();
      case 'cancelAllPendingNotifications':
        waiting.clear();
    }
    return null;
  }
}
