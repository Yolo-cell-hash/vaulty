import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// What "Remind me later" needs from iOS when Vaulty isn't open. Android does
/// both on its own. The other side is `ReminderWake` in AppDelegate.swift.
abstract final class ReminderWake {
  static const _channel = MethodChannel('vaulty/reminders');

  static bool get _iOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// Holds the app back until someone opens it.
  ///
  /// To hand over a tap on "Remind me later", iOS starts all of Vaulty out of
  /// sight, next to the isolate that saves the new reminder. Going on would
  /// plan reminders while that isolate does, and count a day and a visit for
  /// someone who never opened the app.
  static Future<void> untilOpened() async {
    if (!_iOS) return;
    final opened = Completer<void>();
    final listener = AppLifecycleListener(
      // Not "inactive": iOS reports that for an app nobody can see, too.
      onResume: () {
        if (!opened.isCompleted) opened.complete();
      },
    );
    try {
      final hidden = await _channel.invokeMethod<bool>('hidden') ?? false;
      if (hidden && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) await opened.future;
    } on Object catch (e) {
      // Never keep the app from starting over this.
      debugPrint('could not tell whether the app is open: $e');
    } finally {
      listener.dispose();
    }
  }

  /// Lets iOS put the app back to sleep: the tap is dealt with.
  static Future<void> done() async {
    if (!_iOS) return;
    try {
      await _channel.invokeMethod<void>('done');
    } on Object catch (e) {
      // It goes back to sleep by itself when its time is up.
      debugPrint('could not report the reminder saved: $e');
    }
  }
}
