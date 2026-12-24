import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/memory_repository.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/notification_service.dart';
import 'package:vaulty/services/secure_keys.dart';
import 'package:vaulty/services/settings.dart';

/// The backup feature is gone (the .vault file, its screen, the home card and
/// the reminder). A phone updating from a build that had it may still hold
/// its settings and a scheduled backup reminder; these check that both are
/// cleared and that nothing breaks on the way.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('settings from a build with backups', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({
        'pref_onboarded': '1',
        'pref_name': 'Sam',
        'pref_reminder_minutes': '480',
        'pref_last_backup': '2026-11-02T10:00:00.000',
        'pref_backup_every': '7',
        'pref_backup_snooze': '2026-12-30T10:00:00.000',
      });
    });

    test('load as before, ignoring the old backup keys', () async {
      final s = await AppSettings.load();
      expect(s.onboarded, isTrue);
      expect(s.name, 'Sam');
      expect(s.reminderMinutes, 480);
    });

    test('the next save deletes the old backup keys and keeps the rest', () async {
      await (await AppSettings.load()).save();
      final stored = await SecureKeys.readAll();
      expect(stored.keys, isNot(contains('pref_last_backup')));
      expect(stored.keys, isNot(contains('pref_backup_every')));
      expect(stored.keys, isNot(contains('pref_backup_snooze')));
      expect(stored['pref_name'], 'Sam');
      expect(stored['pref_onboarded'], '1');
      final again = await AppSettings.load();
      expect((again.onboarded, again.name, again.reminderMinutes), (true, 'Sam', 480));
    });
  });

  group('notifications from a build with backups', () {
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final calls = <MethodCall>[];
    late Database db;

    setUp(() async {
      calls.clear();
      FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'initialize' => true,
          'pendingNotificationRequests' => [
            {'id': 41, 'title': 't', 'body': 'b', 'payload': NotificationService.oldBackupPayload},
          ],
          _ => null,
        };
      });
      db = await databaseFactoryFfi.openDatabase(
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
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
        await db.close();
      });
    });

    // Runs first: init only starts up once per run.
    test('starting up removes the old backup reminder channel on Android', () async {
      await NotificationService.init();
      expect(
        calls.where((c) => c.method == 'deleteNotificationChannel').map((c) => c.arguments),
        contains('backup_nudge'),
      );
    });

    test('planning reminders cancels a pending backup reminder first, so it never fires', () async {
      final now = DateTime.now();
      final passport = Memory(
        id: 'passport',
        title: 'Passport',
        expiryDate: DateTime(now.year + 1, now.month, 1),
        createdAt: now,
        updatedAt: now,
      );
      await const MemoryRepository().save(passport);
      await NotificationService.rescheduleAll([passport], const MemoryRepository(), const ReminderDefaults());

      final methods = calls.map((c) => c.method).toList();
      final cancelAt = methods.indexOf('cancel');
      expect(cancelAt, isNonNegative);
      expect((calls[cancelAt].arguments as Map)['id'], 41);
      expect(methods.indexOf('zonedSchedule'), greaterThan(cancelAt), reason: 'scheduled after the cancel');

      final scheduled = [
        for (final c in calls)
          if (c.method == 'zonedSchedule') c.arguments as Map,
      ];
      expect(scheduled, isNotEmpty);
      expect(
        {for (final a in scheduled) NotificationService.memoryIdFrom(a['payload'] as String)},
        {'passport'},
        reason: 'no backup reminder is scheduled',
      );
      final channels = {for (final a in scheduled) ((a['platformSpecifics'] as Map)['channelId'])};
      expect(channels, {'expiry_radar'});
    });
  });

  group('tapping a notification', () {
    test('an old backup reminder opens nothing', () {
      expect(NotificationService.memoryIdFrom(NotificationService.oldBackupPayload), isNull);
      expect(NotificationService.memoryIdFrom('vaulty:backup'), isNull);
    });

    test('an item reminder opens its memory, scheduled by an older build or not', () {
      expect(NotificationService.memoryIdFrom('passport'), 'passport');
    });

    test('no payload opens nothing', () {
      expect(NotificationService.memoryIdFrom(null), isNull);
      expect(NotificationService.memoryIdFrom(''), isNull);
    });
  });
}
