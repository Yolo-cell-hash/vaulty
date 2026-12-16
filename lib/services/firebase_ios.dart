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
  iosClientId: googleIosClientId,
);

/// Google sign-in on iPhone: `CLIENT_ID` from the latest
/// `GoogleService-Info.plist` (Firebase → Project settings → Vaulty iOS), which
/// ends in `.apps.googleusercontent.com`. Not secret.
///
/// Its reversed form (`REVERSED_CLIENT_ID` in the same file) goes in
/// ios/Flutter/GoogleSignIn.xcconfig, which Info.plist reads as a URL scheme.
/// A test checks the two match. While this is empty, iPhone offers Apple only.
const googleIosClientId = ''; // TODO(Jay): paste CLIENT_ID here.
