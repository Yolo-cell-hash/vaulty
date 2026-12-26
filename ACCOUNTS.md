# Accounts

Sign-in with Apple, Google, or email and password, the first step of the online plan: accounts with end-to-end encryption, where our
servers never hold a readable vault or a key to one. Sign-in only proves who someone is; it never unlocks a vault.

**Required.** Everyone signs in (December 2026). The account holds the encrypted copy of the vault; the phone keeps
the items in full, encrypted. A build can still leave accounts out with `--dart-define=ACCOUNTS=false`, and tests turn
them off with `AccountService.enabledForTesting`.

## What's built

- **Onboarding** asks for an account after the questions and before the vault is made: Apple and Google, in their own
  button styles, and "Continue with email", with no way to skip. The welcome page also has **I already have an
  account**, which signs in, restores the vault from the account and skips the questions. Signing up with an account
  that already has a vault opens that vault and says so: an account only ever has one. A phone without its key asks to
  be approved first.
- **The sign-in gate** ([sign_in_gate_screen.dart](lib/screens/sign_in_gate_screen.dart)) meets anyone onboarded
  without an account: people from before accounts, on their next open, and anyone whose sign-in ended. Their items
  stay; signing in uploads them, encrypted. Offline, or after a failed sign-in, **Open my vault read-only** shows the
  vault with a "Connect to the internet to sign in" banner, and every change is refused until they sign in (the vault
  notifier itself refuses, as well as the screens). Nobody is locked out.
- **When a sign-in ends by itself**: Firebase signs a phone out when the password was changed or reset elsewhere, or
  when the account was turned off or deleted. While Vaulty is open, `AccountNotifier` hears of it from Firebase
  (`AccountAuth.ended`), stops syncing and moves to the gate, closing the pages over it. Anything being added or
  changed stays open and still saves on the phone: a memory, and the sheets, dialogs and pickers people type or choose
  in (opened with `editing`, see `holdsEdits` in [flow_sheet.dart](lib/widgets/flow_sheet.dart)). So does a recovery
  key not saved yet. The gate shows once they're done. While Vaulty is closed, the next start finds nobody signed in
  and shows the gate.
  - **Nothing on the phone is touched**: the items, their owner, the vault key and changes that haven't synced all
    stay. Signing back in to the same account opens the vault with no approval or recovery key, and sends what was
    waiting.
  - **The gate knows them** by the account recorded in the settings or as the vault's owner. It says their sign-in has
    ended and that their vault is still here, and "Continue with email" opens on Sign in. People from before accounts
    see it as before, with email on Create account.
  - **The account may be gone.** Firebase doesn't say why a sign-in ended, so the gate allows for a deleted account,
    which nobody can sign in to again. The same Google or Apple account then makes a new one, and the question before
    erasing the old vault says this may be the only copy left.
  - **A phone still waiting for approval** meets the gate too, which then doesn't promise a vault that isn't there.
    Signing back in returns to the code, never past it.
  - **Reminders keep coming**, since the items are still on the phone. Tapping one opens nothing over the gate.
  - **What doesn't count**: being offline, App Check or the rules refusing a sync, and the person's own sign-in,
    sign-out or account deletion. Only Firebase having nobody signed in does.
- **Whose vault it is**: the phone's database records the account that owns it (`vault_meta`, schema v9,
  [vault_owner.dart](lib/data/vault_owner.dart)). A vault from before accounts goes to the first account signed in.
  Signing in as another account over a vault that holds items asks to erase it first, and without a yes undoes the
  sign-in, so one account's items never go up to another. Deleting the account erases the vault from the phone, so
  nothing is left to go up to the next account signed in.
- **Signing out** (You → Account) syncs once more, then erases the vault from the phone: items, photos, PDFs, reminders, the
  sync records and the owner. If anything hasn't reached the account (the ledgers show unsent items, deletes or
  photos, or the last sync failed), it warns first. The app returns to onboarding's sign-in; the phone's settings
  stay. Signing back in restores everything. Once Firebase has signed out (or deleted the account), Google's own step
  failing doesn't stop the rest.
- **You → Account** shows the account and opens a page to sync, approve phones, sign out or delete the account.
- **Email and password** ([email_sign_in_screen.dart](lib/screens/email_sign_in_screen.dart),
  [email_auth.dart](lib/services/email_auth.dart)), the same Flutter code on Android and iPhone:
  - **Create an account** with an email and a password of at least 8 characters. Firebase sends a link to confirm
    the email.
  - **Confirm the email** before anything else: an unconfirmed address could belong to someone else, so it never gets
    a vault. "I've confirmed my email" checks with Firebase; "Send the link again" waits 30 seconds between links.
    Signing in with an unconfirmed email sends a fresh link and shows the same step. Leaving it signs out.
  - **Forgot password?** sends Firebase's reset email. The screen never says whether an account exists for the email,
    and treats Firebase's answer the same either way. It says what a reset does: it resets the login only, and the
    vault then reopens from the keychain copy, another phone or the recovery key. With all three lost, the vault is
    gone.
  - **Change password** (You → Account, [change_password_sheet.dart](lib/widgets/change_password_sheet.dart)) shows only
    for accounts signed in with email. It asks for the current password and a new one, confirms the current one with
    Firebase, then changes it, so nobody has to sign out (which erases the vault from the phone) to do it. It needs no
    vault key, so it's there before the phone has unlocked the vault.
    - **This phone** stays signed in, with its vault and its key: nothing about the vault is read or written.
    - **Other phones** are signed out by Firebase. Their sign-in lasts until its token runs out, at most an hour. Then
      the sign-in gate shows, at once if Vaulty is open there and otherwise at its next start. The vault and its key
      stay on that phone, so signing back in to the same account opens it, with no approval or recovery key.
    - **A browser** opened with Open on a computer stays open: it has its own session, ended from that page.
    - If the connection drops part-way, Firebase may already have the new password, so the message says that rather
      than that it failed.
  - **The password never touches a key.** It only signs in to Firebase, like Apple or Google. A reset or a change gets
    someone into the account, not the vault: a new phone still needs another phone's approval or the recovery key.
  - Errors are in plain words: wrong email or password (one message for both, as Firebase's email enumeration
    protection gives), email already used, weak password, too many tries, no connection, provider not turned on.
- **Firebase starts only when needed**: at sign-in, or at launch for someone who already has
  ([firebase_app.dart](lib/services/firebase_app.dart)). Onboarding reaches it only at the account step.
- **Deleting an account** asks the person to confirm with Apple, Google or their
  password, as Firebase requires. For Apple it also revokes Vaulty's Apple sign-in, which App Review checks. Once the
  account is gone, the phone is erased as at sign-out and the app returns to onboarding's sign-in. A delete that fails
  or is cancelled erases nothing.
- **Delete all memories** (You, `VaultNotifier.deleteAll`) deletes every memory, photo, PDF, person and group, archived ones
  and those in their undo window included, and keeps the database, the sync ledgers, the owner, the keys and the
  settings. Sync then sees every id in the ledger as deleted here and sends tombstones, and the photo sweep deletes the
  server photos no item names, so the other phones and the account empty too and nobody needs approving again.
  Offline, it deletes here and the rest follows on the next sync. One edge, as for any delete: an item another phone
  changed after this phone last synced comes back, since that edit is newer than the delete. It's hidden until the
  phone has unlocked the vault, and refused while read-only. Usage data: `vault_deleted_all`.
- **Usage data**: `signed_in` (with `method`: `apple`, `google` or `email`), `signed_out`, `account_deleted`, and the
  `email_sign_in` screen.
- **Vault key** ([KEYS.md](KEYS.md)): the first sign-in on a phone makes the account's vault key and a recovery key,
  keeps the vault key on the phone and in the keychain copy (iCloud Keychain on iPhone, Google's Block Store on Android
  when its backup is end-to-end encrypted), and shows the recovery key once, asking for its last group back. A later
  sign-in on a new phone or after a reinstall restores the key from the keychain copy. You → Account → New recovery key replaces a
  lost one. Signing out forgets the phone's copy; deleting the account forgets every copy.
- **Device approval**: a phone without the key asks to be approved and shows a six-digit code; You → Account →
  Approve a new phone on a phone with the vault shows the request and the same code, and Approve hands the key over.
  The recovery key is the fallback. Until one of them works, the app stays on that page
  ([approve_this_phone_screen.dart](lib/screens/approve_this_phone_screen.dart), shown by `RootGate`): going back or
  opening the app again doesn't pass it, and a tapped reminder or a share doesn't open over it. The ways out are
  signing out or deleting the account. A phone that already held items (from before accounts, say) can open them
  read-only from there; they go up to the account once it's approved.
- **Encrypted backup of items** ([item_sync.dart](lib/services/item_sync.dart)): each item is sealed on the phone
  under its own item key and uploaded to `vaults/{uid}/items`; a new phone restores them. It runs a few seconds after
  a change (after the undo window), on sign-in and from You → Account → Sync now, only in the foreground. A local
  ledger (`sync_items`) tells a delete here from a new item there. Deletes leave a tombstone. Deleting the account
  deletes the backup too.
- **Photo cache** ([photo_cache.dart](lib/data/photo_cache.dart), schema v11): a phone keeps about 150 MB of photos and PDFs.
  Past that, photos not opened for a while leave the phone, but only ones already safe in the account (uploaded,
  listed by their item, not too big to back up); people's photos and anything opened in the last ten minutes stay.
  Opening one downloads it again (a spinner on the usual download placeholder); offline it shows a "cloud off"
  placeholder that tries again when tapped. A new phone downloads the newest items' photos first, up to the cap. The
  storage percentage on the Account screen is the server's count, so the cache doesn't change it. In a debug build,
  `--dart-define=PHOTO_CACHE_MB=2` sets the cap to 2 MB for trying it on an emulator.
- **Live sync** ([live_sync.dart](lib/services/live_sync.dart)): while the app is open, each phone listens for changes
  to its account's items and syncs a couple of seconds after another phone saves, so edits arrive without anyone
  backing up. Offline, it waits and retries (from 15 seconds up to 10 minutes) and catches up as soon as the server
  is reachable. It stops listening in the background and on sign-out.
- **Conflict copies**: when two phones change one item before either has synced, nothing is lost. One version keeps
  the item, the other becomes a "conflict copy" (stored in `sync_conflicts`, schema v6). The item's page shows a
  banner with Keep this version, Keep the other version, Keep both and See the other version, and You → Account lists
  how many copies are waiting. Whatever the person picks reaches the other phones as an ordinary edit or delete.

Code: [account_service.dart](lib/services/account_service.dart), [account_state.dart](lib/state/account_state.dart),
[sign_in_choices.dart](lib/widgets/sign_in_choices.dart), [sign_in_gate_screen.dart](lib/screens/sign_in_gate_screen.dart),
[account_screen.dart](lib/screens/account_screen.dart),
[change_password_sheet.dart](lib/widgets/change_password_sheet.dart),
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

1. **Privacy policy and store labels**: [PRIVACY.md](PRIVACY.md) and [STORE_PRIVACY.md](STORE_PRIVACY.md) now cover
   required accounts: an account ID, email and name, plus the encrypted vault we can't read. Still to do: an account
   deletion web page (the website's `/delete-account/`, made from DATA_DELETION.md), which Play requires, the iOS privacy manifest entries, and a demo
   account for App Review.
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
   the server side ([functions](functions/README.md)): a count of each account's stored photo bytes, a 250 MiB limit
   (more with an invitation or the paid plan) in [storage.rules](storage.rules), and cleanup after account deletion. To turn it on: **set up Cloud Storage** in
   the Firebase console with the bucket in `asia-south1` (Blaze plan, with a budget alert), then deploy:
   `firebase deploy --only functions,firestore:rules,storage --project vaulty-e33af`. The first deploy asks to let
   Cloud Storage read Firestore, for the quota check: say yes. The photo cache (about 150 MB a phone, the rest left in
   the account until opened) is built. Still to do: shrinking photos before sealing, which the plan names as the
   biggest cost lever.
8. **Unconfirmed emails:** done. The rules let an email account into its vault, items and photos only once its email
   is confirmed, and the app refreshes its sign-in token as soon as the email is confirmed.
9. **Website:** register the Firebase web app, turn on Anonymous sign-in, and the rest of the list in
   [WEB.md](WEB.md).
10. **Erase everything:** done. It's now **Delete all memories**, which deletes from every phone and the account,
    and deleting the account erases the phone too.
11. **Account emails:** built and off: a welcome, and one when a phone asks to join, a browser opens the vault, the
    recovery key changes or the account is deleted. [EMAILS.md](EMAILS.md) has the steps to turn them on.
