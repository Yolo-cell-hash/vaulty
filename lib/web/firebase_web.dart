import 'package:firebase_core/firebase_core.dart';

/// The Firebase web app the view-only website talks to (project vaulty-e33af).
///
/// Empty until a web app is registered in the Firebase console (Project
/// settings → Your apps → Add app → Web). Copy its `apiKey` and `appId` here;
/// like the Android and iOS values, they aren't secret. Restrict the key to the
/// site's domain in Google Cloud, and add that domain under Authentication →
/// Settings → Authorized domains. Until then the site says it isn't set up.
const firebaseWeb = FirebaseOptions(
  apiKey: '',
  appId: '',
  messagingSenderId: '483402433543',
  projectId: 'vaulty-e33af',
  authDomain: 'vaulty-e33af.firebaseapp.com',
  storageBucket: 'vaulty-e33af.firebasestorage.app',
);

bool get firebaseWebConfigured => firebaseWeb.apiKey.isNotEmpty && firebaseWeb.appId.isNotEmpty;
