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
  keeps the vault key on the phone and in iCloud Keychain, and shows the recovery key once, asking for its last group
  back. A later sign-in on iPhone restores the key from iCloud Keychain. You → Account → New recovery key replaces a
  lost one. Signing out forgets the phone's copy; deleting the account forgets every copy.
- **Device approval**: a phone without the key asks to be approved and shows a six-digit code; You → Account →
  Approve a new phone on a phone with the vault shows the request and the same code, and Approve hands the key over.
  The recovery key is the fallback.
- **Removing a lost phone** ([devices.dart](lib/services/devices.dart), [KEYS.md](KEYS.md#removing-a-phone)): You →
  Account → Your phones lists each phone on the account with when it was last seen. Removing one asks for the
  recovery key and the phone's lock, makes a new vault key that only the phones that stay receive, and re-encrypts
  every item on the next sync. The removed phone clears its vault and signs out the next time it's online. Until
  then the server already refuses it: each phone works under its own session from the `startDeviceSession` Cloud
  Function ([functions/](functions/), [KEYS.md](KEYS.md#cutting-a-removed-phone-off)), and the rules refuse a
  removed phone's session.
- **Encrypted backup of items** ([item_sync.dart](lib/services/item_sync.dart)): each item is sealed on the phone
  under its own item key and uploaded to `vaults/{uid}/items`; a new phone restores them. It runs a few seconds after
  a change (after the undo window), on sign-in and from You → Account → Back up now, only in the foreground. A local
  ledger (`sync_items`) tells a delete here from a new item there. Deletes leave a tombstone. When two phones edit one
  item, the later edit wins for now. Photos stay on the phone. Deleting the account deletes the backup too.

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
8. **Items:** encrypted upload and restore is built. Still to do: **publish the updated
   [firestore.rules](firestore.rules)** (the items section) in the Firebase console, photo sync, conflict copies
   instead of later-edit-wins, purging tombstones after 30 days (a scheduled Cloud Function), and emulator tests for
   the rules.
9. **Android keychain copy:** a native bridge to Block Store. Until then Android relies on the recovery key.
10. **Phone sessions:** switch the project to the Blaze plan, give the functions' service account the Service
    Account Token Creator role on itself, and deploy the function with the rules: `firebase deploy --only
    functions,firestore:rules`. Deploy them with an app build that has sessions, since the rules refuse older ones.
    `cloud_functions` is a new plugin, so run `pod install` on a Mac to update `ios/Podfile.lock`.
