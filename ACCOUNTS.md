# Accounts

Sign-in with Apple, Google, or email and password, the first step of the online plan: accounts with end-to-end encryption, where our
servers never hold a readable vault or a key to one. Sign-in only proves who someone is; it never unlocks a vault.

**Off by default.** Accounts stay hidden until encrypted backup ships with them. Turn them on in a build with:

```bash
flutter run --dart-define=ACCOUNTS=true
```

## What's built

- **You → Account**: "Sign in" opens a sheet with Apple and Google, in their own button styles, and "Continue with
  email"; once signed in, the row shows the account and opens a page to sign out or delete the account. Items on the
  phone are never touched.
- **Email and password** ([email_sign_in_screen.dart](lib/screens/email_sign_in_screen.dart),
  [email_auth.dart](lib/services/email_auth.dart)), the same Flutter code on Android and iPhone:
  - **Create an account** with an email and a password of at least 8 characters. Firebase sends a link to confirm
    the email.
  - **Confirm the email** before anything else: an unconfirmed address could belong to someone else, so it never gets
    a vault. "I've confirmed my email" checks with Firebase; "Send the link again" waits 30 seconds between links.
    Signing in with an unconfirmed email sends a fresh link and shows the same step. Leaving it signs out.
  - **Forgot password?** sends Firebase's reset email. The screen never says whether an account exists for the email,
    and treats Firebase's answer the same either way.
  - **The password never touches a key.** It only signs in to Firebase, like Apple or Google. A reset gets someone
    into the account, not the vault: a new phone still needs another phone's approval or the recovery key.
  - Errors are in plain words: wrong email or password (one message for both, as Firebase's email enumeration
    protection gives), email already used, weak password, too many tries, no connection, provider not turned on.
- **Firebase starts only when needed**: when someone signs in, or at launch for someone who already has.
  People without an account never touch it ([firebase_app.dart](lib/services/firebase_app.dart)).
- **Deleting an account** asks the person to confirm with Apple, Google or their password first, as Firebase
  requires. For Apple it also revokes Vaulty's Apple sign-in, which App Review checks.
- **Usage data**: `signed_in` (with `method`: `apple`, `google` or `email`), `signed_out`, `account_deleted`, and the
  `email_sign_in` screen.
- **Vault key** ([KEYS.md](KEYS.md)): the first sign-in on a phone makes the account's vault key and a recovery key,
  keeps the vault key on the phone and in the keychain copy (iCloud Keychain on iPhone, Google's Block Store on Android
  when its backup is end-to-end encrypted), and shows the recovery key once, asking for its last group back. A later
  sign-in on a new phone or after a reinstall restores the key from the keychain copy. You → Account → New recovery key replaces a
  lost one. Signing out forgets the phone's copy; deleting the account forgets every copy.
- **Device approval**: a phone without the key asks to be approved and shows a six-digit code; You → Account →
  Approve a new phone on a phone with the vault shows the request and the same code, and Approve hands the key over.
  The recovery key is the fallback.
- **Encrypted backup of items** ([item_sync.dart](lib/services/item_sync.dart)): each item is sealed on the phone
  under its own item key and uploaded to `vaults/{uid}/items`; a new phone restores them. It runs a few seconds after
  a change (after the undo window), on sign-in and from You → Account → Sync now, only in the foreground. A local
  ledger (`sync_items`) tells a delete here from a new item there. Deletes leave a tombstone. Photos stay on the
  phone. Deleting the account deletes the backup too.
- **Live sync** ([live_sync.dart](lib/services/live_sync.dart)): while the app is open, each phone listens for changes
  to its account's items and syncs a couple of seconds after another phone saves, so edits arrive without anyone
  backing up. Offline, it waits and retries (from 15 seconds up to 10 minutes) and catches up as soon as the server
  is reachable. It stops listening in the background and on sign-out.
- **Conflict copies**: when two phones change one item before either has synced, nothing is lost. One version keeps
  the item, the other becomes a "conflict copy" (stored in `sync_conflicts`, schema v6). The item's page shows a
  banner with Keep this version, Keep the other version, Keep both and See the other version, and You → Account lists
  how many copies are waiting. Whatever the person picks reaches the other phones as an ordinary edit or delete.

Code: [account_service.dart](lib/services/account_service.dart), [account_state.dart](lib/state/account_state.dart),
[sign_in_sheet.dart](lib/widgets/sign_in_sheet.dart), [account_screen.dart](lib/screens/account_screen.dart),
[email_auth.dart](lib/services/email_auth.dart), [email_sign_in_screen.dart](lib/screens/email_sign_in_screen.dart).

## Set up in Firebase (project `vaulty-e33af`)

- Authentication turned on, with the **Google** and **Apple** providers.
- **Email/Password provider: to turn on.** Firebase → Authentication → Sign-in method → Add new provider →
  Email/Password → Enable (leave "Email link" off). Until then the app says email sign-in isn't turned on yet. Keep
  **Email enumeration protection** on (Authentication → Settings → User actions; on by default for new projects).
  Optional: under Authentication → Templates, set the sender name and wording of the verification and password reset
  emails, and a custom domain for the link. The app works with Firebase's default pages.
- Public name "Vaulty"; support email tech@budgetify.dev (shown on Google's sign-in screen; change it under
  Project settings when Vaulty has its own address).
- Android debug signing SHA-1 `89:D2:89:…:CA:72` added to the Android app. The release and Play signing SHA-1s are
  still to add (see Android below).
- The web OAuth client ID is in `AccountService.googleWebClientId`. Not secret.

## Sign-in setup, per platform

The app side is done for both platforms: Apple and Google sign-in in Flutter, with Apple's and Google's own button
styles ([brand_sign_in_buttons.dart](lib/widgets/brand_sign_in_buttons.dart)). What's left are values and console
steps only you can do.

**iPhone**

1. **Google**: from the latest `GoogleService-Info.plist` (Firebase → Project settings → Vaulty iOS), put `CLIENT_ID`
   in `googleIosClientId` ([firebase_ios.dart](lib/services/firebase_ios.dart)) and `REVERSED_CLIENT_ID` in
   [ios/Flutter/GoogleSignIn.xcconfig](ios/Flutter/GoogleSignIn.xcconfig). Info.plist reads the second as a URL
   scheme, and `test/account_test.dart` checks the two match. Until then iPhone shows Apple only. Don't add the plist
   itself to the app (see ANALYTICS.md).
2. **Apple**: the App ID needs the Sign in with Apple capability in the Apple Developer account. Automatic signing in
   Xcode adds it; the entitlement is in `ios/Runner/Runner.entitlements`.

**Android**

1. **Google**: release builds now sign with your upload key from `android/key.properties` (copy
   [key.properties.example](android/key.properties.example); never commit the real one). Add that key's SHA-1, and
   Play's **app signing key** SHA-1 (Play Console → Test and release → App integrity), to the Android app in Firebase.
   Get the upload key's with `keytool -list -v -keystore <your.jks> -alias <alias>`, or `./gradlew signingReport` in
   `android/`. Without them Google sign-in fails in store builds.
2. **Apple**: Apple sign-in on Android uses Apple's web sign-in. In the Apple Developer account, make a **Services
   ID**, turn on Sign in with Apple for it with Firebase's return URL (shown under Firebase → Authentication → Apple)
   and the domain, and make a **Sign in with Apple key**. Enter the Services ID, Team ID, key ID and key in Firebase →
   Authentication → Apple. Then set `AccountService.appleOnAndroidSetUp` to `true`.

## Still to do before accounts can ship

1. **Privacy policy and store labels**: accounts add email, name and a user ID. A draft is in
   [ACCOUNTS_PRIVACY_DRAFT.md](ACCOUNTS_PRIVACY_DRAFT.md); fold it into PRIVACY.md and STORE_PRIVACY.md, and set up an
   account deletion web page, which Play requires, before turning accounts on.
2. **Usage data and sign-in on iPhone**: starting Firebase for an account also starts the Analytics SDK with
   collection off. Check whether it registers the install with Google before a usage-data yes, and disclose it.
3. **Key design review** by someone outside the team (KEYS.md), before any of it ships.
4. **Items:** encrypted upload and restore is built. Still to do: **publish the updated
   [firestore.rules](firestore.rules)** (the items section) in the Firebase console, purging tombstones after 30 days
   (a scheduled Cloud Function), and emulator tests for the rules.
5. **Android keychain copy:** built ([BlockStoreBridge.kt](android/app/src/main/kotlin/com/apex/vaulty/vaulty/BlockStoreBridge.kt)).
   Test it on real phones before shipping: a restore through device setup, and a reinstall with Google backup on. It
   needs Google Play services, a screen lock and a Google account on the phone; without them Android relies on
   approval and the recovery key.
6. **Check on a real phone** after the setup above: every sign-in on both platforms, the email links (confirm and
   reset) opening and working, and deleting an Apple account on Android (Apple's token revocation may not be
   available there; the account is still deleted).
7. **Photos:** encrypted photo sync is built (KEYS.md, [photo_sync.dart](lib/services/photo_sync.dart)), and so is
   the server side ([functions](functions/README.md)): a count of each account's stored photo bytes, a 500 MiB limit
   in [storage.rules](storage.rules), and cleanup after account deletion. To turn it on: **set up Cloud Storage** in
   the Firebase console with the bucket in `asia-south1` (Blaze plan, with a budget alert), then deploy:
   `firebase deploy --only functions,firestore:rules,storage --project vaulty-e33af`. The first deploy asks to let
   Cloud Storage read Firestore, for the quota check: say yes. Still to do: shrinking photos before sealing, which the
   plan names as the biggest cost lever.
8. **Unconfirmed emails:** done. The rules let an email account into its vault, items and photos only once its email
   is confirmed, and the app refreshes its sign-in token as soon as the email is confirmed.
9. **View-only website:** register the Firebase web app, turn on Anonymous sign-in, and the rest of the list in
   [WEB.md](WEB.md).
