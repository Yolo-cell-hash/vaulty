import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'screens/home_shell.dart';
import 'screens/memory_detail_screen.dart';
import 'screens/onboarding/onboarding_flow.dart';
import 'screens/sign_in_gate_screen.dart';
import 'services/account_service.dart';
import 'services/analytics.dart';
import 'services/notification_service.dart';
import 'services/settings.dart';
import 'state/account_state.dart';
import 'state/calendar_state.dart';
import 'state/sync_state.dart';
import 'state/usage_state.dart';
import 'theme/app_theme.dart';
import 'widgets/app_lock.dart';
import 'widgets/splash_intro.dart';

class VaultyApp extends ConsumerStatefulWidget {
  const VaultyApp({super.key});

  @override
  ConsumerState<VaultyApp> createState() => _VaultyAppState();
}

/// Lets services (notification taps) navigate without a BuildContext.
final rootNavigatorKey = GlobalKey<NavigatorState>();

class _VaultyAppState extends ConsumerState<VaultyApp> {
  late final AppLifecycleListener _lifecycle;
  final _screens = ScreenObserver();
  StreamSubscription<String>? _taps;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycle);
    // Tapping a reminder opens the memory it's about, whether the app was
    // running (stream) or launched by the tap.
    _taps = NotificationService.taps.listen(_openFromNotification);
    unawaited(_openLaunchNotification());
  }

  Future<void> _openLaunchNotification() async {
    try {
      await NotificationService.init();
      final payload = NotificationService.takeLaunchPayload();
      if (payload != null) _openFromNotification(payload);
    } catch (e) {
      debugPrint('notifications unavailable: $e');
    }
  }

  @override
  void dispose() {
    _taps?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  void _openFromNotification(String payload) {
    if (!ref.read(settingsProvider).onboarded) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final nav = rootNavigatorKey.currentState;
      if (nav == null) return;
      // Back from the item lands on home, not on whatever was open before.
      nav.popUntil((r) => r.isFirst);
      nav.push(screenRoute<void>(AppScreen.item, (_) => MemoryDetailScreen(memoryId: payload)));
      Analytics.track(UsageEvent.notificationOpened(NudgeKind.item));
    });
  }

  void _onLifecycle(AppLifecycleState s) {
    // Meetings move, and calendar access can change, while we're away.
    if (s == AppLifecycleState.resumed) ref.invalidate(calendarAccessProvider);
    // Item sync listens only while the app is open (does nothing with accounts off).
    if (s == AppLifecycleState.resumed) ref.read(itemSyncProvider.notifier).resumed();
    if (s == AppLifecycleState.paused) ref.read(itemSyncProvider.notifier).paused();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final introDone = ref.watch(splashDoneProvider);
    ref.watch(usageProvider);

    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      navigatorObservers: [_screens],
      title: 'Vaulty',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.build(Brightness.light),
      darkTheme: AppTheme.build(Brightness.dark),
      themeMode: settings.themeMode,
      scrollBehavior: const _ScrollBehavior(),
      home: const RootGate(),
      // Honour the system text size up to 2x; past that the serif display
      // lines stop fitting on a phone. Dense widgets clamp lower themselves.
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        // Status bar text follows the app's theme, not the system's, on pages
        // without an app bar to set it (the tabs, the lock screen). Only the
        // status bar: the navigation bar keeps its own settings.
        value: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarBrightness: context.isDark ? Brightness.dark : Brightness.light,
          statusBarIconBrightness: context.isDark ? Brightness.light : Brightness.dark,
        ),
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 2,
          child: Stack(
            children: [
              AppLock(child: child ?? const SizedBox.shrink()),
              // Launch intro sits above everything and hands off from the native splash.
              if (!introDone)
                Positioned.fill(child: SplashIntro(onDone: () => ref.read(splashDoneProvider.notifier).finish())),
            ],
          ),
        ),
      ),
    );
  }
}

/// Onboarding, then sign-in, then the vault. Everyone signs in: someone who
/// set Vaulty up before accounts, or whose sign-in ended, meets the sign-in
/// gate, and can open the vault read-only while offline.
class RootGate extends ConsumerWidget {
  const RootGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final onboarded = ref.watch(settingsProvider.select((s) => s.onboarded));
    final signedOut = ref.watch(settingsProvider.select((s) => s.signedOut));
    final Widget child;
    if (!onboarded) {
      // After a sign-out, onboarding opens at sign-in.
      child = OnboardingFlow(key: ValueKey(signedOut), startAtSignIn: signedOut && AccountService.enabled);
    } else if (!AccountService.enabled) {
      child = const HomeShell();
    } else {
      final account = ref.watch(accountProvider);
      if (!account.hasValue && account.isLoading) {
        // A moment at launch, under the intro.
        child = const SizedBox.shrink(key: ValueKey('account'));
      } else if (account.value != null) {
        child = const HomeShell();
      } else if (ref.watch(readOnlyProvider)) {
        child = const ReadOnlyHome();
      } else {
        child = const SignInGateScreen();
      }
    }
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 500),
      switchInCurve: Curves.easeOutCubic,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(scale: Tween(begin: .96, end: 1.0).animate(anim), child: child),
      ),
      child: child,
    );
  }
}

/// iOS shows a scroll indicator while a page moves; Android keeps none.
class _ScrollBehavior extends MaterialScrollBehavior {
  const _ScrollBehavior();

  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) {
    if (getPlatform(context) == TargetPlatform.iOS && axisDirectionToAxis(details.direction) == Axis.vertical) {
      return CupertinoScrollbar(controller: details.controller, child: child);
    }
    return super.buildScrollbar(context, child, details);
  }
}
