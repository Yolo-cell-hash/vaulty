import 'package:firebase_core/firebase_core.dart';

/// Which Firebase project the iPhone app reports to. None of this is secret.
///
/// These are the values in Firebase's `GoogleService-Info.plist`, kept here on
/// purpose: with that file in the app, Firebase starts by itself at launch and
/// registers the install with Google before anyone has been asked. Don't add it.
const firebaseIos = FirebaseOptions(
  apiKey: 'AIzaSyDnu0DaSkC64PHERPwkOYJgHi7b-9ajyvw',
  appId: '1:483402433543:ios:f9ef069e69edbdeed996a2',
  messagingSenderId: '483402433543',
  projectId: 'vaulty-e33af',
  storageBucket: 'vaulty-e33af.firebasestorage.app',
  iosBundleId: 'com.apex.vaulty.vaulty',
);
