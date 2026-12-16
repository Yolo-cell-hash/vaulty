# Accounts

Sign-in with Apple or Google, the first step of the online plan: accounts with end-to-end encryption, where our
servers never hold a readable vault or a key to one. Sign-in only proves who someone is; it never unlocks a vault.

**Off by default.** Accounts stay hidden until encrypted backup ships with them. Turn them on in a build with:

```bash
flutter run --dart-define=ACCOUNTS=true
```

## What's built

- **You → Account**: "Sign in" opens a sheet with Apple (iPhone) and Google; once signed in, the row shows the
  account and opens a page to sign out or delete the account. Items on the phone are never touched.
- **Firebase starts only when needed**: when someone signs in, or at launch for someone who already has.
  People without an account never touch it ([firebase_app.dart](lib/services/firebase_app.dart)).
- **Deleting an account** asks the person to confirm with Apple or Google first, as Firebase requires. For Apple it
  also revokes Vaulty's Apple sign-in, which App Review checks.
- **Usage data**: `signed_in` (with `method`), `signed_out`, `account_deleted`.
- **Vault key** ([KEYS.md](KEYS.md)): the first sign-in on a phone makes the account's vault key and a recovery key,
  keeps the vault key on the phone and in the keychain copy (iCloud Keychain on iPhone, Google's Block Store on Android
  when its backup is end-to-end encrypted), and shows the recovery key once, asking for its last group back. A later
  sign-in on a new phone or after a reinstall restores the key from the keychain copy. You → Account → New recovery key replaces a
  lost one. Signing out forgets the phone's copy; deleting the account forgets every copy.
- **Device approval**: a phone without the key asks to be approved and shows a six-digit code; You → Account →
  Approve a new phone on a phone with the vault shows the request and the same code, and Approve hands the key over.
  The recovery key is the fallback.

Code: [account_service.dart](lib/services/account_service.dart), [account_state.dart](lib/state/account_state.dart),
[sign_in_sheet.dart](lib/widgets/sign_in_sheet.dart), [account_screen.dart](lib/screens/account_screen.dart).

## Set up in Firebase (project `vaulty-e33af`)

- Authentication turned on, with the **Google** and **Apple** providers.
- Public name "Vaulty"; support email tech@budgetify.dev (shown on Google's sign-in screen; change it under
  Project settings when Vaulty has its own address).
- Android debug signing SHA-1 `89:D2:89:…:CA:72` added to the Android app. **Add the release key's SHA-1 too**
  before publishing, or Google sign-in fails in store builds.
- The web OAuth client ID is in `AccountService.googleWebClientId`. Not secret.

## Still to do before accounts can ship

1. **Google on iPhone**: put `CLIENT_ID` from the updated `GoogleService-Info.plist` (Firebase → Project settings →
   Vaulty iOS) into `firebaseIos.iosClientId`, and add `REVERSED_CLIENT_ID` as a URL scheme in Info.plist. Until
   then iPhone shows Apple only. Don't add the plist itself to the app (see ANALYTICS.md).
2. **Apple on Android** needs a Services ID and key from the Apple Developer account, entered in Firebase.
3. **Apple Developer account**: the App ID needs the Sign in with Apple capability. Automatic signing in Xcode adds
   it; the entitlement is in `ios/Runner/Runner.entitlements`.
4. **Official buttons**: Apple and Google require their own button styles and logos; replace the plain buttons.
5. **Privacy policy and store labels**: accounts add email, name and a user ID. Update PRIVACY.md and
   STORE_PRIVACY.md before turning accounts on.
6. **Usage data and sign-in on iPhone**: starting Firebase for an account also starts the Analytics SDK with
   collection off. Check whether it registers the install with Google before a usage-data yes, and disclose it.
7. **Key design review** by someone outside the team (KEYS.md), before any of it ships.
8. **Next:** encrypted backup and sync of items. In place on the server: the vault record and device approval
   requests, Firestore in `asia-south1`, rules in [firestore.rules](firestore.rules).
9. **Android keychain copy:** built ([BlockStoreBridge.kt](android/app/src/main/kotlin/com/apex/vaulty/vaulty/BlockStoreBridge.kt)).
   Test it on real phones before shipping: a restore through device setup, and a reinstall with Google backup on. It
   needs Google Play services; phones without them, or without a screen lock, rely on approval and the recovery key.
