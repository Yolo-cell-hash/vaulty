import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'firebase_ios.dart';

Future<FirebaseApp>? _starting;

/// Starts Firebase the first time something needs it: usage data after a yes,
/// or an account. Never at launch for everyone, because on iOS starting it is
/// enough to register the install with Google (see firebase_ios.dart).
Future<FirebaseApp> startFirebase() => _starting ??= _start().catchError((Object e) {
  // Let the next caller try again.
  _starting = null;
  throw e;
});

Future<FirebaseApp> _start() async {
  final app = await Firebase.initializeApp(options: defaultTargetPlatform == TargetPlatform.iOS ? firebaseIos : null);
  await _startAppCheck();
  return app;
}

/// A fixed debug token for debug builds, registered once in the Firebase
/// console: `flutter run --dart-define=APP_CHECK_DEBUG_TOKEN=<token>`. Without
/// one, each debug install logs a new token to register (APP_CHECK.md).
const _debugToken = String.fromEnvironment('APP_CHECK_DEBUG_TOKEN');

/// App Check proves requests come from this app on a real phone, so the
/// Firebase keys alone can't reach Firestore or Auth. It only blocks anything
/// once enforcement is switched on in the Firebase console (APP_CHECK.md).
Future<void> _startAppCheck() async {
  final providers = appCheckProviders(debug: kDebugMode, debugToken: _debugToken);
  try {
    await FirebaseAppCheck.instance.activate(providerAndroid: providers.android, providerApple: providers.apple);
  } catch (e) {
    // Firebase still works without a token until enforcement is on; once it
    // is, requests fail with permission-denied and the app says so.
    debugPrint('App Check did not start: $e');
  }
}

/// Debug builds use the debug provider, so emulators, simulators and
/// sideloaded builds keep working. Release builds use Play Integrity on
/// Android and DeviceCheck on iPhone (App Attest needs its own capability;
/// see APP_CHECK.md).
({AndroidAppCheckProvider android, AppleAppCheckProvider apple}) appCheckProviders({
  required bool debug,
  String debugToken = '',
}) {
  final token = debugToken.isEmpty ? null : debugToken;
  return debug
      ? (android: AndroidDebugProvider(debugToken: token), apple: AppleDebugProvider(debugToken: token))
      : (android: const AndroidPlayIntegrityProvider(), apple: const AppleDeviceCheckProvider());
}
