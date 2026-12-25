import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/lock_screen.dart';
import 'package:vaulty/screens/me_screen.dart';
import 'package:vaulty/screens/onboarding/onboarding_flow.dart';
import 'package:vaulty/screens/onboarding/onboarding_widgets.dart';
import 'package:vaulty/screens/onboarding/personalizing_step.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/app_lock.dart';
import 'package:vaulty/widgets/splash_intro.dart';

/// The vault locks again after 20 seconds away, whatever was on screen when
/// the person left, and turning the lock on asks for Face ID once.
void main() {
  late _Prompts prompts;
  late DateTime now;
  late ProviderContainer container;

  setUp(() {
    AuthService.fake = prompts = _Prompts();
    AuthService.externalFlowActive = false;
    now = DateTime(2026, 12, 22, 9);
  });
  tearDown(() => AuthService.fake = null);

  Future<void> pump(WidgetTester tester, {bool lockEnabled = true, bool onboarded = true, Widget? child}) async {
    tester.view.physicalSize = const Size(412, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(
      overrides: [
        settingsProvider.overrideWith(() => _Settings(lockEnabled: lockEnabled, onboarded: onboarded)),
        vaultProvider.overrideWith(_Vault.new),
        tagsProvider.overrideWith((ref) async => const <Tag>[]),
        archivedProvider.overrideWith((ref) async => const <Memory>[]),
        biometricProvider.overrideWith((ref) async => Biometric.faceId),
        splashDoneProvider.overrideWith(_IntroOver.new),
      ],
    );
    addTearDown(container.dispose);
    if (lockEnabled) container.read(unlockedProvider.notifier).set(true);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.build(Brightness.light),
          builder: (_, page) => AppLock(now: () => now, child: page!),
          home: Scaffold(body: child ?? const Text('Passport number K8812447')),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
  }

  /// Half a second as a phone draws it. In one jump, whatever only shows for a
  /// few frames would be missed.
  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 32; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> go(WidgetTester tester, List<AppLifecycleState> through) async {
    through.forEach(tester.binding.handleAppLifecycleStateChanged);
    await frames(tester);
  }

  Future<void> leave(WidgetTester tester) =>
      go(tester, const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);

  Future<void> comeBack(WidgetTester tester, {required Duration after}) {
    now = now.add(after);
    return go(tester, const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
  }

  Future<void> answer(WidgetTester tester, {required bool passed}) async {
    prompts.answer(passed);
    await frames(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    // The prompt belongs to the whole app, so none is left for the next test.
    if (prompts.up) await answer(tester, passed: false);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  final locked = find.byType(LockScreen);
  final covered = find.byType(PrivacyCover);
  const longAway = Duration(seconds: 70);
  const shortAway = Duration(seconds: 5);

  testWidgets('locks after a long time away, not after a short one', (tester) async {
    await pump(tester);
    await leave(tester);
    await comeBack(tester, after: shortAway);
    expect(locked, findsNothing);
    expect(covered, findsNothing);

    await leave(tester);
    await comeBack(tester, after: longAway);
    expect(locked, findsOneWidget);
    expect(prompts.asked, ['Unlock Vaulty']);
    await finish(tester);
  });

  testWidgets('nothing can be typed into the vault while it is locked', (tester) async {
    final text = TextEditingController(text: 'passport');
    addTearDown(text.dispose);
    await pump(tester, child: TextField(controller: text));
    await tester.showKeyboard(find.byType(TextField));
    expect(tester.testTextInput.isVisible, isTrue);

    await leave(tester);
    await comeBack(tester, after: shortAway);
    expect(tester.testTextInput.isVisible, isTrue);

    await leave(tester);
    await comeBack(tester, after: longAway);
    await answer(tester, passed: false);
    expect(locked, findsOneWidget);
    // It would cover the Unlock button, and type into a field nobody can see.
    expect(tester.testTextInput.isVisible, isFalse);
    expect(FocusManager.instance.primaryFocus?.context?.widget, isNot(isA<EditableText>()));

    await tester.tap(find.descendant(of: locked, matching: find.textContaining('Unlock')).last);
    await frames(tester);
    await answer(tester, passed: true);
    expect(locked, findsNothing);
    expect(text.text, 'passport');
    await tester.showKeyboard(find.byType(TextField));
    expect(tester.testTextInput.isVisible, isTrue);
    await finish(tester);
  });

  testWidgets('covers the vault in the app switcher', (tester) async {
    await pump(tester);
    await go(tester, const [AppLifecycleState.inactive]);
    expect(covered, findsOneWidget);
    await go(tester, const [AppLifecycleState.resumed]);
    expect(covered, findsNothing);
    await finish(tester);
  });

  testWidgets('a prompt over the app is no reason to cover it', (tester) async {
    await pump(tester);
    unawaited(AuthService.authenticate('Reveal this secret'));
    await go(tester, const [AppLifecycleState.inactive]);
    expect(covered, findsNothing);
    await answer(tester, passed: true);
    await go(tester, const [AppLifecycleState.resumed]);
    expect(covered, findsNothing);
    expect(locked, findsNothing);
    await finish(tester);
  });

  group('left with a prompt unanswered', () {
    late Future<bool> revealed;

    Future<void> leaveMidPrompt(WidgetTester tester) async {
      await pump(tester);
      revealed = AuthService.authenticate('Reveal this secret');
      await go(tester, const [AppLifecycleState.inactive]);
      await go(tester, const [AppLifecycleState.hidden, AppLifecycleState.paused]);
    }

    testWidgets('locks after a long time away', (tester) async {
      await leaveMidPrompt(tester);
      await comeBack(tester, after: longAway);
      expect(locked, findsOneWidget);
      expect(container.read(unlockedProvider), isFalse);

      await answer(tester, passed: false);
      expect(locked, findsOneWidget);
      expect(prompts.asked, ['Reveal this secret']);
      // And the lock screen can ask for itself.
      await tester.tap(find.textContaining('Unlock'));
      await tester.pump();
      expect(prompts.asked, ['Reveal this secret', 'Unlock Vaulty']);
      await answer(tester, passed: true);
      expect(locked, findsNothing);
      await finish(tester);
    });

    testWidgets('passing it after that opens the vault and nothing else', (tester) async {
      await leaveMidPrompt(tester);
      await comeBack(tester, after: longAway);
      await answer(tester, passed: true);
      expect(locked, findsNothing);
      expect(covered, findsNothing);
      expect(prompts.asked, ['Reveal this secret']);
      expect(await revealed, isFalse);
      await finish(tester);
    });

    testWidgets('leaving again from the lock screen keeps its prompt good', (tester) async {
      await leaveMidPrompt(tester);
      await comeBack(tester, after: longAway);
      await leave(tester);
      await comeBack(tester, after: longAway);
      expect(locked, findsOneWidget);
      await answer(tester, passed: true);
      expect(locked, findsNothing);
      await finish(tester);
    });

    testWidgets('passing it as the app comes back is enough, with no second prompt', (tester) async {
      await leaveMidPrompt(tester);
      now = now.add(longAway);
      // The answer lands before the lock screen is even drawn.
      const [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ].forEach(tester.binding.handleAppLifecycleStateChanged);
      await answer(tester, passed: true);
      expect(prompts.asked, ['Reveal this secret']);
      expect(locked, findsNothing);
      expect(await revealed, isFalse);
      await finish(tester);
    });

    testWidgets('carries on after a short time away', (tester) async {
      await leaveMidPrompt(tester);
      await comeBack(tester, after: shortAway);
      expect(covered, findsNothing);
      expect(locked, findsNothing);
      await answer(tester, passed: true);
      expect(await revealed, isTrue);
      await finish(tester);
    });

    testWidgets('passed on a screen of its own, the time away starts from there', (tester) async {
      await leaveMidPrompt(tester);
      now = now.add(longAway);
      await answer(tester, passed: true);
      await comeBack(tester, after: shortAway);
      expect(locked, findsNothing);
      expect(covered, findsNothing);
      expect(await revealed, isTrue);

      await leaveMidPrompt(tester);
      await answer(tester, passed: true);
      await comeBack(tester, after: longAway);
      expect(locked, findsOneWidget);
      await finish(tester);
    });
  });

  testWidgets('the camera and photo picker still don\'t lock', (tester) async {
    await pump(tester);
    final picking = Completer<void>();
    unawaited(AuthService.guardExternal(() => picking.future));
    await leave(tester);
    await comeBack(tester, after: longAway);
    expect(locked, findsNothing);
    picking.complete();
    await finish(tester);
  });

  testWidgets('turning the lock on asks once and leaves the vault open', (tester) async {
    await pump(tester, lockEnabled: false, child: const MeScreen());
    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    expect(prompts.asked, ['Turn on app lock']);

    await answer(tester, passed: true);
    expect(container.read(settingsProvider).lockEnabled, isTrue);
    expect(locked, findsNothing);
    expect(prompts.asked, ['Turn on app lock']);
    expect(AuthService.prompt, isNull);

    // And it locks from then on.
    await leave(tester);
    await comeBack(tester, after: longAway);
    expect(locked, findsOneWidget);
    await finish(tester);
  });

  testWidgets('turning the lock on during setup asks once too', (tester) async {
    final accounts = AccountService.enabled;
    AccountService.enabledForTesting = false;
    addTearDown(() => AccountService.enabledForTesting = accounts);
    await pump(tester, lockEnabled: false, onboarded: false, child: const OnboardingFlow());

    Future<void> tap(Finder button) async {
      await tester.tap(button);
      await frames(tester);
      await frames(tester);
    }

    await tap(find.text('Get started'));
    await tap(find.text('Sounds good'));
    await tap(find.byType(OptionTile).first);
    await tap(find.text('Continue'));
    // When to remind, and how early: picking one moves on.
    await tap(find.byType(OptionTile).first);
    await tap(find.byType(OptionTile).first);
    await tap(find.text('Skip'));
    await tap(find.text('Use fingerprint'));
    expect(prompts.asked, ['Turn on Vaulty app lock']);
    await answer(tester, passed: true);
    await tap(find.text('Not now'));
    // The keys and database it makes here need a real phone, so finish for it.
    unawaited(tester.widget<PersonalizingStep>(find.byType(PersonalizingStep)).onDone());
    await frames(tester);

    expect(container.read(settingsProvider).onboarded, isTrue);
    expect(container.read(settingsProvider).lockEnabled, isTrue);
    expect(locked, findsNothing);
    expect(prompts.asked, ['Turn on Vaulty app lock']);
    await finish(tester);
  });

  testWidgets('asking while a prompt is up waits for that one', (tester) async {
    final first = AuthService.authenticate('Unlock Vaulty');
    await tester.pump();
    final second = AuthService.authenticate('Reveal this secret');
    await tester.pump();
    expect(prompts.asked, ['Unlock Vaulty']);
    prompts.answer(true);
    expect(await first, isTrue);
    expect(await second, isTrue);
    expect(AuthService.prompt, isNull);
  });
}

/// The system's prompts: one at a time, and up until answered.
class _Prompts implements LocalAuthentication {
  final asked = <String>[];
  Completer<bool>? _up;
  bool get up => _up != null;

  void answer(bool passed) {
    final up = _up!;
    _up = null;
    passed ? up.complete(true) : up.completeError(PlatformException(code: 'canceled'));
  }

  @override
  Future<bool> authenticate({
    required String localizedReason,
    Iterable<Object> authMessages = const [],
    bool biometricOnly = false,
    bool sensitiveTransaction = true,
    bool persistAcrossBackgrounding = false,
  }) {
    if (_up != null) return Future.error(PlatformException(code: 'auth_in_progress'));
    asked.add(localizedReason);
    return (_up = Completer<bool>()).future;
  }

  @override
  Future<bool> isDeviceSupported() async => true;

  @override
  Future<bool> get canCheckBiometrics async => true;

  @override
  Future<List<BiometricType>> getAvailableBiometrics() async => const [BiometricType.face];

  @override
  Future<bool> stopAuthentication() async => true;
}

class _Settings extends SettingsNotifier {
  _Settings({required this.lockEnabled, required this.onboarded});

  final bool lockEnabled;
  final bool onboarded;

  @override
  AppSettings build() => AppSettings(onboarded: onboarded, lockEnabled: lockEnabled, name: 'Sam');

  /// Saving takes a moment, and the screen redraws meanwhile.
  @override
  Future<void> change(AppSettings Function(AppSettings s) edit) async {
    state = edit(state);
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

class _Vault extends VaultNotifier {
  @override
  Future<List<Memory>> build() async => const [];
}

class _IntroOver extends SplashDone {
  @override
  bool build() => true;
}
