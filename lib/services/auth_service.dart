import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';

/// What the system unlock is called on this phone.
enum Biometric {
  faceId('Face ID'),
  touchId('Touch ID'),
  passcode('passcode');

  const Biometric(this.label);

  /// How iOS names it in sentences ("Unlock with Face ID").
  final String label;
}

/// Face ID / Touch ID / fingerprint with device PIN fallback.
class AuthService {
  AuthService._();

  static final _system = LocalAuthentication();

  /// Stands in for the system's prompts in tests.
  @visibleForTesting
  static LocalAuthentication? fake;

  static LocalAuthentication get _auth => fake ?? _system;

  /// True while a system sheet (camera, photo picker) is up. The app lock
  /// ignores the pause and resume those cause.
  static bool externalFlowActive = false;

  /// The unlock prompt that's up, if any: whether it ends up passed. It stays
  /// up when someone leaves the app without answering it.
  static Future<bool>? get prompt => _prompt;
  static Future<bool>? _prompt;

  static Future<bool> isAvailable() async {
    try {
      return await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hasBiometrics() async {
    try {
      final list = await _auth.getAvailableBiometrics();
      return list.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Face ID, Touch ID, or just the passcode when neither is set up. iOS
  /// reports exactly one kind; Android copy stays generic.
  static Future<Biometric> biometric() async {
    try {
      final types = await _auth.getAvailableBiometrics();
      if (types.contains(BiometricType.face)) return Biometric.faceId;
      if (types.contains(BiometricType.fingerprint)) return Biometric.touchId;
    } catch (_) {}
    return Biometric.passcode;
  }

  /// Asks for the phone's unlock. The system shows one prompt at a time, so
  /// asking while one is up waits for the answer to that one.
  static Future<bool> authenticate(String reason) async {
    final locks = _locks;
    final passed = await (_prompt ??= _ask(reason).whenComplete(() {
      _prompt = null;
    }));
    return passed && locks == _locks;
  }

  /// The vault locked. What was asked before then no longer goes ahead: passing
  /// that prompt now opens the vault, and does nothing else.
  static void locked() => _locks++;
  static int _locks = 0;

  static Future<bool> _ask(String reason) async {
    if (!await isAvailable()) return true; // No secure lock screen to defer to.
    try {
      return await _auth.authenticate(localizedReason: reason, biometricOnly: false, persistAcrossBackgrounding: true);
    } catch (e) {
      debugPrint('auth failed: $e');
      return false;
    }
  }

  /// Runs [action] (camera, picker…) without tripping the auto-lock.
  static Future<T> guardExternal<T>(Future<T> Function() action) async {
    externalFlowActive = true;
    try {
      return await action();
    } finally {
      externalFlowActive = false;
    }
  }
}
