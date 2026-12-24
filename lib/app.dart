import 'dart:async';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'screens/home_shell.dart';
import 'screens/lock_screen.dart';
import 'screens/memory_detail_screen.dart';
import 'screens/onboarding/onboarding_flow.dart';
import 'screens/sign_in_gate_screen.dart';
import 'services/account_service.dart';
import 'services/analytics.dart';
import 'services/attachment_store.dart';
import 'services/auth_service.dart';
import 'services/notification_service.dart';
import 'services/settings.dart';
import 'state/account_state.dart';
import 'state/calendar_state.dart';
import 'state/sync_state.dart';
import 'state/usage_state.dart';
import 'state/vault_state.dart';
import 'theme/app_theme.dart';
import 'widgets/common.dart';
import 'widgets/flow_sheet.dart';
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
  StreamSubscription<ReminderTap>? _taps;
  bool _obscured = false;
  DateTime? _hiddenAt;

  /// How long the app may sit in the background before it re-locks.
  static const _grace = Duration(seconds: 20);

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
      final tap = NotificationService.takeLaunchTap();
      if (tap != null) _openFromNotification(tap);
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

  void _openFromNotification(ReminderTap tap) {
    if (!ref.read(settingsProvider).onboarded) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final nav = rootNavigatorKey.currentState;
      if (nav == null) return;
      // Back from the item lands on home, not on whatever was open before.
      nav.popUntil((r) => r.isFirst);
      nav.push(
        screenRoute<void>(
          AppScreen.item,
          (_) => MemoryDetailScreen(memoryId: tap.memoryId, renewDue: tap.renewed ? tap.note?.due : null),
        ),
      );
      final note = tap.note;
      Analytics.track(
        tap.renewed && note != null
            ? UsageEvent.reminderButton(ReminderButton.renewed, daysLeft: note.daysLeft, snoozed: note.snoozed)
            : UsageEvent.notificationOpened(NudgeKind.item, snoozed: note?.snoozed ?? false),
      );
    });
  }

  /// A reminder may have been put off from its button while the app was in the
  /// background: say so in usage data, and plan reminders with it.
  Future<void> _pickUpLaterTaps() async {
    if (!ref.read(settingsProvider).onboarded) return;
    // Null until the choice about usage data is known; its first answer picks
    // the taps up instead (usageProvider).
    final tapped = ref.read(usageAllowedProvider) != null && await reportLaterTaps() > 0;
    // One that was saved but never scheduled comes back whatever that choice.
    if (!tapped && !await NotificationService.lostSnooze()) return;
    if (mounted && ref.read(vaultProvider).hasValue) ref.read(vaultProvider.notifier).reschedule();
  }

  void _onLifecycle(AppLifecycleState s) {
    // Meetings move, and calendar access can change, while we're away.
    if (s == AppLifecycleState.resumed) ref.invalidate(calendarAccessProvider);
    // Item sync listens only while the app is open (does nothing with accounts off).
    if (s == AppLifecycleState.resumed) ref.read(itemSyncProvider.notifier).resumed();
    if (s == AppLifecycleState.resumed) unawaited(_pickUpLaterTaps());
    if (s == AppLifecycleState.paused) ref.read(itemSyncProvider.notifier).paused();
    final settings = ref.read(settingsProvider);
    if (!settings.lockEnabled || AuthService.externalFlowActive) {
      if (_obscured) setState(() => _obscured = false);
      return;
    }
    switch (s) {
      case AppLifecycleState.inactive:
        setState(() => _obscured = true);
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        _hiddenAt ??= DateTime.now();
        setState(() => _obscured = true);
      case AppLifecycleState.resumed:
        // Face ID may have been set up in Settings while we were away.
        ref.invalidate(biometricProvider);
        final away = _hiddenAt == null ? Duration.zero : DateTime.now().difference(_hiddenAt!);
        _hiddenAt = null;
        if (away >= _grace) {
          ref.read(unlockedProvider.notifier).set(false);
          AttachmentStore.clearCache();
        }
        setState(() => _obscured = false);
      case AppLifecycleState.detached:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final unlocked = ref.watch(unlockedProvider);
    final locked = settings.onboarded && settings.lockEnabled && !unlocked;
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
              ?child,
              if (locked) const Positioned.fill(child: LockScreen()),
              if (_obscured && !locked) const Positioned.fill(child: _PrivacyCover()),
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

  /// Closes the pages over the sign-in gate once a sign-in ends, so it isn't
  /// missed. A memory being added or changed stays, and so does a page that
  /// can't be backed out of (a recovery key not saved yet). Saving still
  /// works there, on this phone; the rest closes when they're done with it.
  static void _showGate(WidgetRef ref, NavigatorState nav) {
    if (!nav.mounted || ref.read(accountProvider).value != null) return;
    Route<dynamic>? kept;
    nav.popUntil((route) {
      if (route.isFirst) return true;
      if (!isFlow(route) && route.popDisposition != RoutePopDisposition.doNotPop) return false;
      kept = route;
      return true;
    });
    kept?.popped.then((_) => _showGate(ref, nav));
  }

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
      ref.listen(accountProvider, (before, now) {
        // Signing out and deleting the account go back to onboarding first,
        // and close their own pages.
        if (before?.value == null || now.value != null || !ref.read(settingsProvider).onboarded) return;
        final nav = Navigator.of(context);
        WidgetsBinding.instance.addPostFrameCallback((_) => _showGate(ref, nav));
      });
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
      // The gate comes in alone. Were the vault still fading out behind it, a
      // toast from a page that closes at the same moment would show in both.
      layoutBuilder: (current, leaving) =>
          Stack(alignment: Alignment.center, children: [if (child is! SignInGateScreen) ...leaving, ?current]),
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

/// Hides vault contents in the OS app switcher.
class _PrivacyCover extends StatelessWidget {
  const _PrivacyCover();

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
      // Material (not ColoredBox) so the wordmark gets default text styling;
      // this overlay sits above the Navigator.
      child: Material(
        color: c.bg.withValues(alpha: .9),
        child: const Center(child: Wordmark(size: 40)),
      ),
    );
  }
}
