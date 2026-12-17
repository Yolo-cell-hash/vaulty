import 'package:firebase_core/firebase_core.dart';

/// The Firebase web app the view-only website talks to (project vaulty-e33af).
///
/// The web app's `apiKey` and `appId` come in at build time, so a deploy needs
/// no code change: `--dart-define=FIREBASE_WEB_API_KEY=… --dart-define=
/// FIREBASE_WEB_APP_ID=…` (the deploy workflow passes the repository variables
/// of the same names). Like the Android and iOS values they aren't secret.
/// Restrict the key to the site's domains in Google Cloud. Until both are set,
/// the site says it isn't set up.
const firebaseWeb = FirebaseOptions(
  apiKey: String.fromEnvironment('FIREBASE_WEB_API_KEY'),
  appId: String.fromEnvironment('FIREBASE_WEB_APP_ID'),
  messagingSenderId: '483402433543',
  projectId: 'vaulty-e33af',
  authDomain: 'vaulty-e33af.firebaseapp.com',
  storageBucket: 'vaulty-e33af.firebasestorage.app',
);

bool get firebaseWebConfigured => firebaseWeb.apiKey.isNotEmpty && firebaseWeb.appId.isNotEmpty;

/// The reCAPTCHA Enterprise site key for App Check on the web
/// (`--dart-define=RECAPTCHA_SITE_KEY=…`). Without it the site runs without
/// App Check, which works only until App Check is enforced (APP_CHECK.md).
const recaptchaSiteKey = String.fromEnvironment('RECAPTCHA_SITE_KEY');
