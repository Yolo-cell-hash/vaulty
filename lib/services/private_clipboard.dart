import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Copies what's in the vault without putting it on show.
///
/// Android draws what was copied on the screen, and the keyboard offers it in
/// any app, unless the app says it's private: then both show dots (#108).
/// Before Android 13 they take no notice, so the message says so (#134).
/// Something secret also leaves the clipboard after [lifetime]. On iOS the
/// system sees to that, and keeps it off the person's other devices.
///
/// The other sides are ClipboardBridge.kt and `ClipboardBridge` in
/// AppDelegate.swift.
abstract final class PrivateClipboard {
  static const _channel = MethodChannel('vaulty/clipboard');

  /// Long enough to open a password manager and make an entry. The messages
  /// that mention it say "2 minutes".
  static const lifetime = Duration(minutes: 2);

  /// Said instead of the usual message about a secret when [copy] returns true.
  static const mayShow = 'Copied for 2 minutes. Your keyboard may show it.';

  /// [secret]: the recovery key, or anything in an item marked as a secret.
  ///
  /// True when this phone's keyboard may show what was copied.
  static Future<bool> copy(String text, {required bool secret}) async {
    final native =
        !kIsWeb &&
        switch (defaultTargetPlatform) {
          TargetPlatform.android => true,
          // Nothing shows it there, and what isn't secret may be wanted on a Mac.
          TargetPlatform.iOS => secret,
          _ => false,
        };
    if (native) {
      try {
        return await _channel.invokeMethod<bool>('copy', {'text': text, if (secret) 'seconds': lifetime.inSeconds}) ??
            false;
      } on Object catch (e) {
        debugPrint('private copy failed: $e');
      }
    }
    await Clipboard.setData(ClipboardData(text: text));
    return false;
  }
}
