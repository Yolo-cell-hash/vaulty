# App Check

App Check makes Firestore and Firebase Auth answer only Vaulty itself, on a real phone. The Google API keys in
`android/app/google-services.json` and `lib/services/firebase_ios.dart` ship inside the app and can't be hidden, so
App Check (with the keys restricted in Google Cloud) is what stops someone reusing them.

The app starts App Check with Firebase in `lib/services/firebase_app.dart`, on both platforms:

| Build | Android | iPhone |
| --- | --- | --- |
| Debug (`flutter run`) | Debug provider | Debug provider |
| Release | Play Integrity | DeviceCheck |

Nothing is blocked until enforcement is switched on in the Firebase console, so turning it on is a console step,
not an app release.

## Set up in the consoles

1. **Firebase → App Check → Apps → Vaulty Android → Play Integrity:** register it, with the app's release SHA-256
   (Play Console → Test and release → App integrity → App signing key) and the upload key's SHA-256 for test builds.
   In Play Console → App integrity → Play Integrity API, link the same Google Cloud project.
2. **Firebase → App Check → Apps → Vaulty iOS → DeviceCheck:** create a DeviceCheck key in the Apple Developer
   account (Certificates, Identifiers & Profiles → Keys), and enter its `.p8` file, Key ID and Team ID.
3. **Debug tokens:** a debug build prints `Firebase App Check debug token: …` (Android logcat, Xcode console) on its
   first run. Add it under App Check → Apps → ⋮ → Manage debug tokens. To keep one token for every debug install, run
   with `flutter run --dart-define=APP_CHECK_DEBUG_TOKEN=<token>`. Never ship a debug token.
4. **Watch, then enforce:** App Check → APIs shows verified and unverified requests for Cloud Firestore and
   Authentication. Once nearly all requests come from current builds (after the release with App Check is out and
   updated), press Enforce on both. Old builds without App Check stop working at that point.

## Later

App Attest is Apple's newer check. To move to it, add the App Attest capability to the App ID, add
`com.apple.developer.devicecheck.appattest-environment` (`production`) to `ios/Runner/Runner.entitlements`, register
App Attest in Firebase, and switch the release provider to `AppleAppAttestWithDeviceCheckFallbackProvider`.
