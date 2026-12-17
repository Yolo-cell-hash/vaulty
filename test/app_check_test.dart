import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/services/firebase_app.dart';

/// Which App Check provider each kind of build uses.
void main() {
  test('debug builds use the debug provider, so dev phones keep working', () {
    final p = appCheckProviders(debug: true);
    expect(p.android, isA<AndroidDebugProvider>());
    expect(p.apple, isA<AppleDebugProvider>());
    expect((p.android as AndroidDebugProvider).debugToken, isNull, reason: 'Firebase logs a new one');
  });

  test('a fixed debug token is passed through', () {
    final p = appCheckProviders(debug: true, debugToken: 'abc');
    expect((p.android as AndroidDebugProvider).debugToken, 'abc');
    expect((p.apple as AppleDebugProvider).debugToken, 'abc');
  });

  test('release builds prove the app with Play Integrity and DeviceCheck', () {
    final p = appCheckProviders(debug: false, debugToken: 'ignored');
    expect(p.android, isA<AndroidPlayIntegrityProvider>());
    expect(p.apple, isA<AppleDeviceCheckProvider>());
  });
}
