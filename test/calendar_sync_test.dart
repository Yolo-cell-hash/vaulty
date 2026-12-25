import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/calendar_import_screen.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/calendar_service.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/common.dart';

/// Turning "Show dates in my calendar" on and off, however fast, leaves one
/// Vaulty calendar or none (#79), and the import screen shows its dates (#78).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late _PhoneCalendar phone;
  late ProviderContainer container;
  late Directory files;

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

  final date = DateTime.now().add(const Duration(days: 30));
  Memory item(String id, {String? title}) => Memory(
    id: id,
    title: title ?? 'Item $id',
    expiryDate: DateTime(date.year, date.month, date.day),
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );

  group('calendar sync', () {
    VaultNotifier vault() => container.read(vaultProvider.notifier);
    AppSettings settings() => container.read(settingsProvider);

    /// What the switch does once access is granted.
    Future<int?> turnOn() async {
      await container.read(settingsProvider.notifier).change((s) => s.copyWith(calendarSync: true));
      return vault().syncCalendar();
    }

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      VaultDatabase.useForTesting(await open(), reopen: open);
      files = Directory.systemTemp.createTempSync('vaulty_calendar_sync');
      AttachmentStore.supportDirectory = () async => files;
      initialSettings = const AppSettings(onboarded: true);
      CalendarService.supportedForTesting = true;
      phone = _PhoneCalendar()..listen();
      container = ProviderContainer();
      addTearDown(() async {
        container.dispose();
        (await VaultDatabase.instance).close();
        CalendarService.supportedForTesting = null;
        files.deleteSync(recursive: true);
      });
      await container.read(vaultProvider.future);
      await vault().save(item('a'));
      await vault().save(item('b'));
    });

    test('one tap makes one calendar with one event per date', () async {
      expect(await turnOn(), 2);
      expect(phone.titles.single, unorderedEquals(['Item a expires', 'Item b expires']));
      expect(settings().calendarId, phone.calendars.keys.single);
    });

    test('two at once share one calendar', () async {
      await Future.wait([turnOn(), turnOn()]);
      expect(phone.titles.single, unorderedEquals(['Item a expires', 'Item b expires']));
      expect(phone.made, 1);
    });

    test('a memory saved while the calendar is being made lands in it once', () async {
      final on = turnOn();
      await vault().save(item('c'));
      await on;
      await vault().syncCalendar();
      expect(phone.titles.single, unorderedEquals(['Item a expires', 'Item b expires', 'Item c expires']));
      expect(phone.made, 1);
    });

    test('on and straight off again leaves nothing', () async {
      final on = turnOn();
      await pumpEventQueue(times: 3);
      await vault().stopCalendarSync();
      await on;
      expect(phone.calendars, isEmpty);
      expect(settings().calendarSync, isFalse);
      expect(settings().calendarId, isEmpty);
    });

    test('on, off and on again leaves one calendar', () async {
      final runs = [turnOn(), pumpEventQueue(times: 3).then((_) => vault().stopCalendarSync())];
      await pumpEventQueue(times: 6);
      await Future.wait([...runs, turnOn()]);
      expect(phone.titles.single, unorderedEquals(['Item a expires', 'Item b expires']));
      expect(settings().calendarSync, isTrue);
      expect(settings().calendarId, phone.calendars.keys.single);
    });

    test('a sync that was waiting when it was turned off does nothing', () async {
      final waiting = [turnOn(), vault().syncCalendar()];
      await vault().stopCalendarSync();
      expect((await Future.wait(waiting)).last, isNull);
      expect(phone.calendars, isEmpty);
    });

    test('renames and deletes reach the only copy', () async {
      await Future.wait([turnOn(), turnOn()]);
      await vault().save(item('a', title: 'Dentist'));
      await vault().syncCalendar();
      expect(phone.titles.single, unorderedEquals(['Dentist', 'Item b expires']));
    });

    test('a set-up that fails half way can be cleared', () async {
      phone.failAfter = 1;
      await expectLater(turnOn(), throwsA(isA<PlatformException>()));
      expect(phone.calendars, hasLength(1), reason: 'made, but its id never reached the settings');
      await vault().stopCalendarSync();
      expect(phone.calendars, isEmpty);
    });

    test('turning it off says whether the calendar is gone', () async {
      await turnOn();
      expect(await vault().stopCalendarSync(), isTrue);
      await turnOn();
      phone.access = false;
      expect(await vault().stopCalendarSync(), isFalse);
      expect(phone.calendars, hasLength(1));
    });

    test('a calendar that couldn’t be deleted goes when Vaulty next opens with access', () async {
      await turnOn();
      phone.access = false;
      await vault().stopCalendarSync();

      Future<void> reopen() async {
        initialSettings = settings();
        container.dispose();
        container = ProviderContainer();
        await container.read(vaultProvider.future);
        await pumpEventQueue();
      }

      await reopen();
      expect(phone.calendars, hasLength(1), reason: 'still no access');
      phone.access = true;
      await reopen();
      expect(phone.calendars, isEmpty);
      expect(await CalendarService.leftBehind(), isFalse);
    });

    test('opening Vaulty with sync on keeps its calendar', () async {
      await turnOn();
      initialSettings = settings();
      container.dispose();
      container = ProviderContainer();
      await container.read(vaultProvider.future);
      await pumpEventQueue();
      expect(phone.titles.single, hasLength(2));
      expect(phone.made, 1);
    });

    test('turning it off without calendar access keeps the calendar in mind', () async {
      await turnOn();
      phone.access = false;
      await vault().stopCalendarSync();
      expect(phone.calendars, hasLength(1));
      expect(await CalendarService.leftBehind(), isTrue);
      phone.access = true;
      await turnOn();
      expect(
        phone.titles.single,
        unorderedEquals(['Item a expires', 'Item b expires']),
        reason: 'the old one goes when the new one is made',
      );
    });

    test('signing out removes the calendar, even one left from before', () async {
      await turnOn();
      phone.access = false;
      await vault().stopCalendarSync();
      phone.access = true;
      expect(settings().calendarSync, isFalse);
      await vault().eraseThisPhone();
      expect(phone.calendars, isEmpty);
      expect(await CalendarService.leftBehind(), isFalse);
    });
  });

  group('Import from calendar', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      initialSettings = const AppSettings(onboarded: true);
      CalendarService.supportedForTesting = true;
      phone = _PhoneCalendar()..listen();
      phone.events = [
        for (final title in ['Mom’s birthday', 'Car insurance renewal'])
          {'id': title, 'title': title, 'date': date.toIso8601String().substring(0, 10), 'calendar': 'Home'},
      ];
      addTearDown(() => CalendarService.supportedForTesting = null);
    });

    for (final (name, scale) in [('usual text', 1.0), ('large text', 2.0)]) {
      testWidgets('shows the dates above the button, $name (#78)', (tester) async {
        tester.view.physicalSize = const Size(393 * 3, 852 * 3);
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              vaultProvider.overrideWith(_EmptyVault.new),
              tagsProvider.overrideWith((ref) async => const <Tag>[]),
            ],
            child: MediaQuery.withClampedTextScaling(
              minScaleFactor: scale,
              maxScaleFactor: scale,
              child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const CalendarImportScreen()),
            ),
          ),
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        final button = tester.getRect(find.widgetWithText(VButton, 'Import 2 dates'));
        expect(button.height, lessThan(120));
        expect(button.bottom, greaterThan(780), reason: 'pinned to the bottom');
        // Large text pushes the list down, so it may take a scroll.
        await tester.scrollUntilVisible(
          find.text('Mom’s birthday').hitTestable(),
          80,
          scrollable: find.byType(Scrollable).first,
        );
        expect(tester.getCenter(find.text('Mom’s birthday')).dy, lessThan(button.top));
        final handle = tester.ensureSemantics();
        await tester.pump();
        expect(
          tester.getSemantics(find.text('Mom’s birthday')),
          isSemantics(hasCheckedState: true, isChecked: true, hasEnabledState: true, isEnabled: true),
          reason: 'iOS reads it as dimmed otherwise (#136)',
        );
        handle.dispose();
      });
    }
  });

  testWidgets('a button fills its width, not the height it’s offered', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(
          body: const SizedBox.expand(),
          bottomNavigationBar: VButton(label: 'Save', onPressed: () {}),
        ),
      ),
    );
    final size = tester.getSize(find.byType(VButton));
    expect(size.width, 800);
    expect(size.height, lessThan(80));
  });
}

class _EmptyVault extends VaultNotifier {
  @override
  Future<List<Memory>> build() async => const [];
}

/// The phone's calendars as CalendarBridge.swift works them: a new calendar
/// whenever it isn't given one it knows, and nothing without access.
class _PhoneCalendar {
  final calendars = <String, Map<String, String>>{};
  List<Map<String, Object?>> events = const [];
  int made = 0;
  int _event = 0;
  bool access = true;

  /// Fails every write after this many.
  int? failAfter;

  /// The event titles in each calendar.
  List<List<String>> get titles => [for (final c in calendars.values) c.values.toList()];

  void listen() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('vaulty/calendar'),
    (call) async {
      // Each call takes a moment, so runs that overlap really do.
      await Future<void>.value();
      final args = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
      switch (call.method) {
        case 'hasAccess' || 'requestAccess':
          return access;
        case 'home':
          return {'local': true, 'name': 'this iPhone'};
        case 'ensureCalendar':
          final id = args['id'] as String?;
          if (access && calendars.containsKey(id)) return {'id': id, 'fresh': false};
          final fresh = 'calendar-${++made}';
          calendars[fresh] = {};
          return {'id': fresh, 'fresh': true};
        case 'removeCalendar':
          if (access) calendars.remove(args['id']);
          return null;
        case 'upsertEvent':
          if (failAfter != null && _event >= failAfter!) throw PlatformException(code: 'CALENDAR');
          final id = args['eventId'] as String? ?? 'event-${++_event}';
          calendars[args['calendarId']]![id] = args['title']! as String;
          return id;
        case 'deleteEvent':
          for (final c in calendars.values) {
            c.remove(args['id']);
          }
          return null;
        case 'events':
          return events;
      }
      return null;
    },
  );
}
