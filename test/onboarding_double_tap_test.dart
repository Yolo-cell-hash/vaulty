import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/screens/onboarding/onboarding_flow.dart';
import 'package:vaulty/services/analytics.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/personalization.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';

/// A double tap moves onboarding on by one step, never two (#82).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    initialSettings = const AppSettings();
    final container = ProviderContainer(overrides: [biometricProvider.overrideWith((ref) async => Biometric.faceId)]);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const OnboardingFlow()),
      ),
    );
    await settle(tester);
  }

  /// Two taps on the same spot [gap] apart, as a quick thumb does.
  Future<void> doubleTap(WidgetTester tester, String label, {Duration gap = const Duration(milliseconds: 150)}) async {
    final at = tester.getCenter(find.text(label));
    await tester.tapAt(at);
    await tester.pump(gap);
    await tester.tapAt(at);
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await settle(tester);
  }

  Future<void> done(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  /// Up to the reminders step, one tap a step.
  Future<void> toReminders(WidgetTester tester) async {
    await tap(tester, 'Get started');
    await tap(tester, 'Sounds good');
    await tap(tester, Goals.expiries);
    await tap(tester, 'Continue');
    await tap(tester, reminderTimeChoices.first.$1);
    await tap(tester, leadTimeChoices.first.$1);
    await tap(tester, 'Skip');
    await tap(tester, 'Maybe later');
    expect(Analytics.shown, AppScreen.onboardingNotifications);
  }

  testWidgets('every step before the account moves on by one', (tester) async {
    await open(tester);
    await doubleTap(tester, 'Get started');
    expect(Analytics.shown, AppScreen.onboardingBeforeAfter);
    await doubleTap(tester, 'Sounds good');
    expect(Analytics.shown, AppScreen.onboardingGoals);
    await tap(tester, Goals.expiries);
    await doubleTap(tester, 'Continue');
    expect(Analytics.shown, AppScreen.onboardingReminderTime);
    await doubleTap(tester, reminderTimeChoices.first.$1);
    expect(Analytics.shown, AppScreen.onboardingLeadTime);
    await doubleTap(tester, leadTimeChoices.first.$1);
    expect(Analytics.shown, AppScreen.onboardingName);
    await doubleTap(tester, 'Skip');
    expect(Analytics.shown, AppScreen.onboardingLock);
    await doubleTap(tester, 'Maybe later');
    expect(Analytics.shown, AppScreen.onboardingNotifications);
    await doubleTap(tester, 'Not now');
    expect(Analytics.shown, AppScreen.onboardingAccount, reason: 'the account step is never skipped');
    await done(tester);
  });

  testWidgets('Turn on reminders tapped twice while the phone asks still stops at the account', (tester) async {
    // The phone's own prompt: up until it's answered.
    final answered = Completer<void>();
    var asked = 0;
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'initialize') return null;
      asked++;
      await answered.future;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    AndroidFlutterLocalNotificationsPlugin.registerWith();

    await open(tester);
    await toReminders(tester);
    await doubleTap(tester, 'Turn on reminders');
    expect(Analytics.shown, AppScreen.onboardingNotifications, reason: 'waiting for the answer');
    answered.complete();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await settle(tester);
    expect(asked, 1, reason: 'asked once');
    expect(Analytics.shown, AppScreen.onboardingAccount);
    await done(tester);
  });

  testWidgets('back goes back one step, however fast it is tapped', (tester) async {
    await open(tester);
    await toReminders(tester);
    final at = tester.getCenter(find.bySemanticsLabel('Back'));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tapAt(at);
    await settle(tester);
    expect(Analytics.shown, AppScreen.onboardingLock);
    await done(tester);
  });
}
