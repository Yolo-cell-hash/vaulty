import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/data/memory_repository.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/notification_service.dart';
import 'package:vaulty/services/reminder_store.dart';

/// A reminder comes at the hour that was picked wherever the phone is (#107).
void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const zones = MethodChannel('flutter_timezone');
  const plugin = MethodChannel('dexterous.com/flutter/local_notifications');

  test('the phone’s zone is looked up again, and reminders are set in the new one', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    final folder = Directory.systemTemp.createTempSync('vaulty_zone');
    ReminderStore.supportDirectory = () async => folder;
    addTearDown(() => folder.deleteSync(recursive: true));

    String? zone = 'Asia/Kolkata';
    final waiting = <int, Map<Object?, Object?>>{};
    messenger.setMockMethodCallHandler(zones, (_) async => zone ?? (throw PlatformException(code: 'no')));
    messenger.setMockMethodCallHandler(plugin, (call) async {
      switch (call.method) {
        case 'initialize':
          return true;
        case 'pendingNotificationRequests':
          return [
            for (final a in waiting.values)
              {'id': a['id'], 'title': a['title'], 'body': a['body'], 'payload': a['payload']},
          ];
        case 'getActiveNotifications':
          return const <Object?>[];
        case 'zonedSchedule':
          waiting[(call.arguments as Map)['id'] as int] = call.arguments as Map;
        case 'cancel':
          waiting.remove((call.arguments as Map)['id']);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(zones, null);
      messenger.setMockMethodCallHandler(plugin, null);
    });

    final now = DateTime.now();
    final passport = Memory(
      id: 'passport',
      title: 'Passport',
      category: MemoryCategory.expiryDoc,
      expiryDate: DateTime(now.year, now.month, now.day + 20),
      reminderOffsets: const [1],
      createdAt: now,
      updatedAt: now,
    );
    Future<void> plan() => NotificationService.rescheduleAll([passport], _Rows(), const ReminderDefaults());

    expect(await NotificationService.timeZoneChanged(), isFalse, reason: 'nothing planned yet');
    await plan();
    final (id, first) = (waiting.keys.single, waiting.values.single);
    expect(first['timeZoneName'], 'Asia/Kolkata');
    expect(await NotificationService.timeZoneChanged(), isFalse);

    zone = 'America/New_York';
    expect(await NotificationService.timeZoneChanged(), isTrue);
    expect(await NotificationService.timeZoneChanged(), isFalse, reason: 'only once per move');
    await plan();
    expect(waiting.keys, [id], reason: 'moved, not added');
    expect(waiting.values.single['timeZoneName'], 'America/New_York');

    zone = null;
    expect(await NotificationService.timeZoneChanged(), isFalse, reason: 'the phone can’t say');
  });

  // TimeZoneReceiver.kt changes what the plugin has stored, so a new version of
  // the plugin that stores it differently has to be noticed.
  group('on Android, without opening Vaulty', () {
    test('the phone tells Vaulty', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
      expect(
        manifest,
        contains(
          '<receiver android:exported="false" android:name=".TimeZoneReceiver"> <intent-filter> '
          '<action android:name="android.intent.action.TIMEZONE_CHANGED"/>',
        ),
      );
    });

    test('the plugin still keeps reminders where the receiver looks', () {
      final config = File('.dart_tool/package_config.json');
      final packages = (jsonDecode(config.readAsStringSync()) as Map)['packages'] as List;
      final root = packages.cast<Map>().singleWhere((p) => p['name'] == 'flutter_local_notifications')['rootUri'];
      final java = config.absolute.uri
          .resolve('$root/')
          .resolve('android/src/main/java/com/dexterous/flutterlocalnotifications/');
      String read(String name) => File.fromUri(java.resolve(name)).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

      final main = read('FlutterLocalNotificationsPlugin.java');
      expect(main, contains('SCHEDULED_NOTIFICATIONS = "scheduled_notifications"'));
      expect(main, contains('context.getSharedPreferences(SCHEDULED_NOTIFICATIONS, Context.MODE_PRIVATE)'));
      expect(main, contains('sharedPreferences.getString(SCHEDULED_NOTIFICATIONS, null)'));
      expect(main, contains('ZoneId.of(notificationDetails.timeZoneName)'));
      expect(read('models/NotificationDetails.java'), contains('public String timeZoneName;'));
      expect(
        read('ScheduledNotificationBootReceiver.java'),
        allOf(
          contains('public class ScheduledNotificationBootReceiver'),
          contains('ACTION_MY_PACKAGE_REPLACED'),
          contains('FlutterLocalNotificationsPlugin.rescheduleNotifications(context)'),
        ),
      );
    });
  });
}

class _Rows extends MemoryRepository {
  @override
  Future<void> replaceAllReminders(List<Reminder> reminders) async {}
}
