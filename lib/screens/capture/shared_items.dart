import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/analytics.dart';
import '../../services/secure_keys.dart';
import '../../services/settings.dart';
import '../../services/share_inbox.dart';
import '../../state/account_state.dart';
import '../../state/vault_state.dart';
import '../../widgets/common.dart';
import '../../widgets/flow_sheet.dart';
import '../../widgets/glyphs.dart';
import '../../widgets/splash_intro.dart';
import 'quick_capture_screen.dart';
import 'scan_screen.dart';

/// Opens what was shared to Vaulty from other apps, one share at a time, as a
/// new item to check and save. Nothing is saved without the person seeing it.
///
/// It sits around the home tabs, so there's a set-up, signed-in vault under it.
/// Shares wait until that vault is unlocked, and while it's read-only.
class SharedItems extends ConsumerStatefulWidget {
  const SharedItems({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<SharedItems> createState() => SharedItemsState();
}

class SharedItemsState extends ConsumerState<SharedItems> {
  /// The one that opens shares. When one home page takes over from another,
  /// the new one is here before the old one has gone.
  static SharedItemsState? _newest;

  late final AppLifecycleListener _lifecycle;
  final _tries = _Tries();
  Timer? _survived;
  Future<void>? _running;
  bool _again = false;
  bool _saidReadOnly = false;

  /// Done once nothing shared is on the screen or about to be, so questions
  /// that wait for a quiet moment don't land on top of it.
  Future<void> get settled async {
    await WidgetsBinding.instance.endOfFrame;
    await _running;
  }

  @override
  void initState() {
    super.initState();
    _newest = this;
    _lifecycle = AppLifecycleListener(onResume: _check);
    ShareInbox.instance.listen(_check);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    _survived?.cancel();
    _lifecycle.dispose();
    if (_newest == this) {
      _newest = null;
      ShareInbox.instance.listen(null);
    }
    super.dispose();
  }

  /// Unlocked and past the launch intro. Anything opened sooner would sit
  /// under the lock screen, where it can't be seen.
  bool get _open {
    if (!mounted || _newest != this || !ref.read(splashDoneProvider)) return false;
    return !ref.read(settingsProvider).lockEnabled || ref.read(unlockedProvider);
  }

  void _check() {
    if (!mounted) return;
    if (_running != null) {
      _again = true;
      return;
    }
    if (!_open) return;
    _running = _openAll().catchError((Object e) => debugPrint('shared item not opened: ${e.runtimeType}')).whenComplete(
      () {
        _running = null;
        if (_again) {
          _again = false;
          _check();
        }
      },
    );
  }

  Future<void> _openAll() async {
    while (_open) {
      final share = await ShareInbox.instance.next();
      if (share == null) return;
      // Leaving the read-only vault leads here too, on the way to signing in
      // or having this phone approved. By the next frame this is gone then,
      // and the share waits, with nothing counted against it.
      await WidgetsBinding.instance.endOfFrame;
      if (!_open) return;
      if (ref.read(readOnlyProvider)) return _sayReadOnly();
      if (!await _tries.another(share.id)) {
        await ShareInbox.instance.remove(share.id);
        continue;
      }
      if (!_open) return;
      // Whatever closes the app from here on, it wasn't opening the share.
      _survived = Timer(const Duration(seconds: 10), _tries.done);
      await _add(share);
      _survived?.cancel();
      // Saved, or turned down. If the app is closed instead, it's still here
      // the next time.
      await ShareInbox.instance.remove(share.id);
      await _tries.done();
    }
  }

  void _sayReadOnly() {
    if (_saidReadOnly) return;
    _saidReadOnly = true;
    final first = ref.read(accountProvider).value == null ? 'Sign in' : 'Approve this phone';
    showToast(context, '$first to add what you shared. It’s waiting for you.', icon: G.lock);
  }

  Future<void> _add(Share share) {
    Analytics.track(UsageEvent.captureStarted(CaptureSource.shared));
    // A line or two reads like something typed. Longer text, like an email,
    // is read the way a document is.
    if (share.files.isEmpty && share.text.length <= 200 && '\n'.allMatches(share.text).length < 3) {
      return presentFlow<void>(
        context,
        AppScreen.quickCapture,
        (_) => QuickCaptureScreen(initialText: share.text, source: CaptureSource.shared),
      );
    }
    return presentFlow<void>(context, AppScreen.scan, (_) => ScanScreen.shared(share));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(splashDoneProvider, (_, _) => _check());
    ref.listen(unlockedProvider, (_, _) => _check());
    ref.listen(readOnlyProvider, (_, _) {
      _saidReadOnly = false;
      _check();
    });
    return widget.child;
  }
}

/// How often opening the same share closed the app. A file that crashes it
/// would otherwise do so again at every launch, so it isn't opened a third
/// time.
class _Tries {
  static const _key = 'share_opened';
  static const _most = 2;

  Future<bool> another(String id) async {
    final [last, count, ...] = [...(await SecureKeys.read(_key) ?? '').split(' '), ''];
    final tries = last == id ? int.tryParse(count) ?? 0 : 0;
    if (tries >= _most) return false;
    await SecureKeys.write(_key, '$id ${tries + 1}');
    return true;
  }

  Future<void> done() => SecureKeys.write(_key, null);
}
