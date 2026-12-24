import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/lock_screen.dart';
import '../services/attachment_store.dart';
import '../services/auth_service.dart';
import '../services/settings.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import 'common.dart';

/// Keeps the lock screen over [child] while the vault is locked, and locks it
/// again once the app has been away for longer than [grace].
class AppLock extends ConsumerStatefulWidget {
  const AppLock({super.key, required this.child, this.now = DateTime.now});

  final Widget child;

  /// The time, so tests can move it.
  final DateTime Function() now;

  /// How long the app may sit in the background before it re-locks.
  static const grace = Duration(seconds: 20);

  @override
  ConsumerState<AppLock> createState() => _AppLockState();
}

class _AppLockState extends ConsumerState<AppLock> {
  late final AppLifecycleListener _lifecycle;
  bool _obscured = false;
  DateTime? _leftAt;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycle);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _onLifecycle(AppLifecycleState s) {
    if (!ref.read(settingsProvider).lockEnabled || AuthService.externalFlowActive) {
      if (_obscured) setState(() => _obscured = false);
      return;
    }
    final prompt = AuthService.prompt;
    switch (s) {
      case AppLifecycleState.inactive:
        // A prompt over the app does this too, and nobody has left.
        if (prompt == null) setState(() => _obscured = true);
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        if (_leftAt == null) {
          _leftAt = widget.now();
          // Android can ask for the PIN on a screen of its own, and pass it
          // before the app is back in front. That's as good as unlocking, so
          // the time away starts again from there.
          prompt?.then((passed) {
            if (passed && _leftAt != null) _leftAt = widget.now();
          });
        }
        setState(() => _obscured = true);
      case AppLifecycleState.resumed:
        // Face ID may have been set up in Settings while we were away.
        ref.invalidate(biometricProvider);
        final away = _leftAt == null ? Duration.zero : widget.now().difference(_leftAt!);
        _leftAt = null;
        if (away >= AppLock.grace) _lock();
        setState(() => _obscured = false);
      case AppLifecycleState.detached:
        break;
    }
  }

  void _lock() {
    // Its own prompt may still be up, and passing that should open the vault.
    if (!ref.read(unlockedProvider)) return;
    AuthService.locked();
    ref.read(unlockedProvider.notifier).set(false);
    AttachmentStore.clearCache();
    // Passing the prompt that's still up is enough to open it again, even if
    // that comes before the lock screen has been drawn and can wait for it.
    AuthService.prompt?.then((passed) {
      if (passed && mounted) ref.read(unlockedProvider.notifier).set(true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final locked = settings.onboarded && settings.lockEnabled && !ref.watch(unlockedProvider);
    return Stack(
      children: [
        // The keyboard would come back over the lock screen, and type into a
        // field nobody can see.
        ExcludeFocus(excluding: locked, child: widget.child),
        if (locked) const Positioned.fill(child: LockScreen()),
        if (_obscured && !locked) const Positioned.fill(child: PrivacyCover()),
      ],
    );
  }
}

/// Hides vault contents in the OS app switcher.
class PrivacyCover extends StatelessWidget {
  const PrivacyCover({super.key});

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
