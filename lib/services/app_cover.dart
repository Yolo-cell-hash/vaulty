import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'settings.dart';

/// Keeps what was open out of the iPhone's app switcher while App lock is on.
///
/// The cover the app draws itself comes too late when the side button is
/// pressed, so iOS puts its own over the window (#129). It stays until the
/// page, or the lock screen, has been drawn again after coming back.
///
/// The other side is `AppCover` in SceneDelegate.swift.
final appCoverProvider = Provider<void>((ref) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  final lifecycle = AppLifecycleListener(onResume: () => unawaited(_lift()));
  ref.onDispose(lifecycle.dispose);
  ref.listen(
    settingsProvider.select((s) => s.lockEnabled),
    (_, on) => unawaited(_tell('use', on)),
    fireImmediately: true,
  );
});

const _channel = MethodChannel('vaulty/cover');

Future<void> _lift() async {
  // The lock goes up in the first frame. By the end of the next one it's on
  // screen, not just built.
  for (var i = 0; i < 2; i++) {
    WidgetsBinding.instance.scheduleFrame();
    await WidgetsBinding.instance.endOfFrame;
  }
  await _tell('lift');
}

Future<void> _tell(String method, [bool? on]) async {
  try {
    await _channel.invokeMethod<void>(method, on);
  } on Object catch (e) {
    debugPrint('app switcher cover: $e');
  }
}
