import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'screens/approve_this_phone_screen.dart';
import 'screens/home_shell.dart';
import 'screens/memory_detail_screen.dart';
import 'screens/onboarding/onboarding_flow.dart';
import 'screens/sign_in_gate_screen.dart';
import 'services/account_service.dart';
import 'services/analytics.dart';
import 'services/app_cover.dart';
import 'services/billing.dart';
import 'services/notification_service.dart';
import 'services/settings.dart';
import 'state/account_state.dart';
import 'state/calendar_state.dart';
import 'state/invite_state.dart';
import 'state/plan_state.dart';
import 'state/sync_state.dart';
import 'state/today_state.dart';
import 'state/usage_state.dart';
import 'state/vault_state.dart';
import 'theme/app_theme.dart';
import 'widgets/app_lock.dart';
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
  StreamSubscription<void>? _putOffs;
  Timer? _nextToday;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycle);
    // Tapping a reminder opens the memory it's about, whether the app was
    // running (stream) or launched by the tap.
    _taps = NotificationService.taps.listen(_openFromNotification);
    _putOffs = NotificationService.putOffs().listen((_) => _onPutOff());
    unawaited(_openLaunchNotification());
    _watchToday();
  }

  /// Keeps countdowns and the greeting right while the app is open over
  /// midnight. In the background the timer stops; [_onLifecycle] looks again.
  void _watchToday() {
    _nextToday?.cancel();
    _nextToday = Timer(TodayNotifier.untilNext(DateTime.now()), () {
      unawaited(_catchUp(newDay: ref.read(todayProvider.notifier).check()));
      _watchToday();
    });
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
    _putOffs?.cancel();
    _nextToday?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _openFromNotification(ReminderTap tap) async {
    if (!ref.read(settingsProvider).onboarded || await _atTheDoor() || !mounted) return;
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

  /// Whether the app is on [SignInGateScreen] or [ApproveThisPhoneScreen].
  /// Nothing opens over those.
  Future<bool> _atTheDoor() async {
    if (!AccountService.enabled) return false;
    try {
      final signedIn = await ref.read(accountProvider.future) != null;
      final unlocked = await ref.read(vaultUnlockedProvider.future);
      return !(signedIn && unlocked) && !ref.read(readOnlyProvider);
    } catch (e) {
      debugPrint('checking the vault is unlocked failed: ${e.runtimeType}');
      return false;
    }
  }

  /// Plans reminders again if something changed since they were planned, mostly
  /// while the app was in the background. One may have been put off from its button, which usage data
  /// hears about too. The phone may be in another time zone. And on a [newDay],
  /// repeating dates have moved on.
  Future<void> _catchUp({required bool newDay}) async {
    if (!ref.read(settingsProvider).onboarded) return;
    // Null until the choice about usage data is known; its first answer picks
    // the taps up instead (usageProvider).
    final tapped = ref.read(usageAllowedProvider) != null && await reportLaterTaps() > 0;
    final moved = await NotificationService.timeZoneChanged();
    // One that was saved but never scheduled comes back whatever that choice.
    if (!newDay && !tapped && !moved && !await NotificationService.lostSnooze()) return;
    if (mounted && ref.read(vaultProvider).hasValue) ref.read(vaultProvider.notifier).reschedule();
  }

  /// Someone pressed "Remind me later" on a banner over the app: whatever is
  /// open lists the new reminder right away (#133). Out of sight there's no
  /// hurry, and [_catchUp] does it once the app is back.
  void _onPutOff() {
    final hidden = switch (WidgetsBinding.instance.lifecycleState) {
      AppLifecycleState.hidden || AppLifecycleState.paused || AppLifecycleState.detached => true,
      _ => false,
    };
    if (hidden || !ref.read(settingsProvider).onboarded || !ref.read(vaultProvider).hasValue) return;
    ref.read(vaultProvider.notifier).reschedule();
  }

  void _onLifecycle(AppLifecycleState s) {
    // Meetings move, and calendar access can change, while we're away.
    if (s == AppLifecycleState.resumed) ref.invalidate(calendarAccessProvider);
    // Item sync listens only while the app is open (does nothing with accounts off).
    if (s == AppLifecycleState.resumed) ref.read(itemSyncProvider.notifier).resumed();
    if (s == AppLifecycleState.resumed) {
      unawaited(_catchUp(newDay: ref.read(todayProvider.notifier).check()));
      _watchToday();
    }
    if (s == AppLifecycleState.paused) {
      ref.read(itemSyncProvider.notifier).paused();
      _nextToday?.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final introDone = ref.watch(splashDoneProvider);
    ref.watch(usageProvider);
    ref.listen(appCoverProvider, (_, _) {});
    // Kept running for as long as the app is open.
    if (AccountService.enabled) {
      ref.listen(roomProvider, (_, _) {});
      ref.listen(inviteProvider, (_, _) {});
    }
    if (Billing.enabled) ref.listen(planProvider, (_, _) {});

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
/// gate, and can open the vault read-only while offline. Signing in doesn't
/// open the account's vault by itself: until this phone has its key, the app
/// stays on [ApproveThisPhoneScreen], also after it's closed and opened again.
class RootGate extends ConsumerStatefulWidget {
  const RootGate({super.key});

  @override
  ConsumerState<RootGate> createState() => _RootGateState();
}

class _RootGateState extends ConsumerState<RootGate> {
  /// The kind of page that's up, and the one it took over from.
  Type? _page, _before;

  /// Closes the pages over the sign-in gate once a sign-in ends, so it isn't
  /// missed. Anything being added or changed stays, and so does a page that
  /// can't be backed out of (a recovery key not saved yet). Saving still
  /// works there, on this phone; the rest closes when they're done with it.
  void _showGate(NavigatorState nav) {
    if (!mounted || !nav.mounted || ref.read(accountProvider).value != null) return;
    Route<dynamic>? kept;
    nav.popUntil((route) {
      if (route.isFirst) return true;
      if (!holdsEdits(route) && route.popDisposition != RoutePopDisposition.doNotPop) return false;
      kept = route;
      return true;
    });
    kept?.popped.then((_) => _showGate(nav));
  }

  @override
  Widget build(BuildContext context) {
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
        WidgetsBinding.instance.addPostFrameCallback((_) => _showGate(nav));
      });
      if (!account.hasValue && account.isLoading) {
        // A moment at launch, under the intro.
        child = const SizedBox.shrink(key: ValueKey('account'));
      } else if (account.value != null) {
        child = _signedIn();
      } else if (ref.watch(readOnlyProvider)) {
        child = const ReadOnlyHome();
      } else {
        child = const SignInGateScreen();
      }
    }
    if (child.runtimeType != _page) {
      _before = _page;
      _page = child.runtimeType;
    }
    // Only the vault crosses over from the page before it, onboarding or
    // sign-in. The others come in alone, or a toast from a page closing just
    // then would show in both. So does the vault after an approval, which
    // says "Vault unlocked", and it never fades into a second copy of itself.
    final crossesOver = child is HomeShell && _before != ApproveThisPhoneScreen && _before != ReadOnlyHome;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 500),
      switchInCurve: Curves.easeOutCubic,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(scale: Tween(begin: .96, end: 1.0).animate(anim), child: child),
      ),
      layoutBuilder: (current, leaving) =>
          Stack(alignment: Alignment.center, children: [if (crossesOver) ...leaving, ?current]),
      child: child,
    );
  }

  Widget _signedIn() {
    final unlocked = ref.watch(vaultUnlockedProvider);
    // Not known yet for this account. Checking again after an unlock keeps
    // the last answer meanwhile, so that isn't this.
    if (unlocked is AsyncLoading && !unlocked.hasError) {
      return const SizedBox.shrink(key: ValueKey('account'));
    }
    // Only a clear no: a phone that can't read its own storage for a moment
    // doesn't take someone's vault away from them.
    if (unlocked.value != false) return const HomeShell();
    return ref.watch(readOnlyProvider) ? const ReadOnlyHome() : const ApproveThisPhoneScreen();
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
