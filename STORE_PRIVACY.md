# Store privacy answers

The answers to give in App Store Connect ("App Privacy") and Play Console ("Data safety"), with the reasoning behind each. The public policy is in [PRIVACY.md](PRIVACY.md), and the website shows it at `/privacy/` (WEB.md). Paste that URL into both consoles.

**The things to account for:**

1. **Google Analytics** (added December 2026) reports how the app is used, on both platforms. [ANALYTICS.md](ANALYTICS.md) lists every event. Google lists what its SDK collects here: [Android](https://support.google.com/analytics/answer/11582702), [iOS](https://support.google.com/analytics/answer/10285841).
2. **Google ML Kit** text recognition is built to send diagnostics to Google: [Android](https://developers.google.com/ml-kit/android-data-disclosure), [iOS](https://developers.google.com/ml-kit/ios-data-disclosure).
3. **Update checks** on iOS ask Apple's App Store lookup for Vaulty's own listing (see [Update checks](#update-checks)).
4. **Accounts are required** (December 2026, [ACCOUNTS.md](ACCOUNTS.md)): Firebase Authentication keeps an account ID, the email address and the name if Apple or Google shares it. The vault goes to the account only encrypted on the phone, with keys we never hold (KEYS.md): sealed items in Firestore, sealed photos and PDFs in Cloud Storage, the vault key sealed under the recovery key.

5. **The paid plan** (December 2026, [BILLING.md](BILLING.md)): our server keeps which store and plan an account paid with, when it renews or ends, and the store's purchase number. The stores take the payment. The answers below already include it, so they don't change on the day it goes on sale.
6. **Invitations** (December 2026, [INVITES.md](INVITES.md)): our server keeps an account's invite code and which account invited it. Both are part of **User ID** below, used for App Functionality, so they add no new answer.

Nothing readable from the vault is part of any of them.

## Usage data

- Both platforms ship with collection **off** (`firebase_analytics_collection_enabled` in the Android manifest, `FIREBASE_ANALYTICS_COLLECTION_ENABLED` in Info.plist). The app turns it on once it knows the person's choice: after a yes in the EEA, the UK and Switzerland, and from the start elsewhere. On iOS, Firebase isn't started before that, because starting it already registers a random installation ID with Google.
- No advertising ID, SSAID or IDFV, and ad storage, ad user data and ad personalisation are denied. The merged Android manifest must show no `AD_ID` or `ACCESS_ADSERVICES_*` permission.
- Keep these off in Google Analytics, because each one changes the answers below: Google signals, links to Google Ads, and the account's data sharing settings with Google products.

## ML Kit's diagnostics

| | Android | iOS |
|---|---|---|
| Can they reach the network? | **No.** ML Kit sends them through Google's `datatransport` library, and `android/app/src/main/AndroidManifest.xml` removes that library's only backend (`CctBackendFactory`). | **Yes.** There is nothing equivalent to remove. |

Re-check after any dependency change. `flutter build apk --release`, then check `build/app/intermediates/merged_manifest/release/**/AndroidManifest.xml` (or run `aapt dump permissions` on the APK). It must not contain `CctBackendFactory`, `AD_ID` or `ACCESS_ADSERVICES`. Checked on 23 Dec 2026, the merged release manifest requests:

- `INTERNET`, `WAKE_LOCK` and Google Play's install referrer (`BIND_GET_INSTALL_REFERRER_SERVICE`), all for Analytics
- `USE_BIOMETRIC`
- `USE_FINGERPRINT`
- `RECEIVE_BOOT_COMPLETED`
- `POST_NOTIFICATIONS`
- `VIBRATE`
- `ACCESS_NETWORK_STATE`, for Analytics and ML Kit's library
- `READ_CALENDAR` and `WRITE_CALENDAR` (added October 2026: calendar import, events on the Radar and the optional Vaulty calendar)
- `CAMERA`, to scan the code that opens the vault on the website
- `com.android.vending.BILLING`, for the paid plan. It comes with Google's billing library even while the plan is off.
- `READ_GSERVICES`, from the reCAPTCHA library inside App Check

It must not ask for `com.google.android.c2dm.permission.RECEIVE` (push messages). Firebase's Functions library brings that in, which is why the app calls its functions over plain HTTPS.

---

## Update checks

- **Android** uses Google Play's in-app updates (`in_app_update`) and in-app review (`in_app_review`). Both talk to the Play Store app on the phone, and the Play Store does the networking.
- **iOS** sends `GET https://itunes.apple.com/lookup?bundleId=…&country=…` about once a day, and on **Check for updates**. It carries no user data and nothing from the vault, so it adds no data type to the App Privacy label. The privacy policy describes it.
- To force an update on Android without a server, release with an in-app update priority of 4 or 5 through the Play Developer API (`inAppUpdatePriority` on the track release). Vaulty then shows Play's full-screen update.

## Apple App Store: App Privacy

**Do you or your third-party partners collect data from this app?** Yes. "Third-party partners" includes SDKs: Google Analytics and ML Kit.

Choose these data types:

| Data type (Apple's category) | What it covers | Linked to the user? | Used for tracking? | Purpose |
|---|---|---|---|---|
| Contact Info → **Email Address** | Account email from Apple, Google or email sign-up | **Yes** | No | App Functionality |
| Contact Info → **Name** | Name, if Apple or Google shares it | **Yes** | No | App Functionality |
| Identifiers → **User ID** | Firebase account ID | **Yes** | No | App Functionality |
| Purchases → **Purchase History** | The paid plan: store, monthly or yearly, dates, purchase number | **Yes** | No | App Functionality |
| Usage Data → **Product Interaction** | Analytics: screens, taps, which features are on, rough counts | No | No | Analytics |
| Location → **Coarse Location** | Analytics: Google derives it from the masked IP address. Vaulty never asks for location. | No | No | Analytics |
| Identifiers → **Device ID** | Firebase's app instance and installation IDs and ML Kit's per-installation ID, all random. None is linked to the user; declared to be safe. | No | No | Analytics |
| Diagnostics → **Performance Data** | ML Kit: latency and other performance metrics | No | No | Analytics |
| Diagnostics → **Other Diagnostic Data** | ML Kit: device model and OS, app version, API configuration, event types, error codes | No | No | Analytics |

The encrypted vault (sealed items, photos, PDFs and vault key) is stored with us, but we hold no key to it. Apple counts data as collected when the developer can access it, so it is left out. ⚠️ Check Apple's current App Privacy guidance on end-to-end encrypted data before submitting; if in doubt, declare **User Content → Other User Content**, linked, for App Functionality.

Everything else: **not collected**. That covers other contact info, readable user content, photos, PDFs, precise location, financial, health, browsing, search history (only how many results a search found is sent, never the words) and payment details (the store handles those). Calendar events Vaulty reads or writes stay on the phone (or in the user's own calendar account), so they aren't "collected" either.

The resulting label reads **"Data Linked to You: Purchases, Contact Info, Identifiers"** and **"Data Not Linked to You: Location, Identifiers, Usage Data, Diagnostics"**, with no tracking section. Add `NSPrivacyCollectedDataTypeEmailAddress`, `NSPrivacyCollectedDataTypeName` and `NSPrivacyCollectedDataTypeUserID` (linked, not tracking, App Functionality) to `ios/Runner/PrivacyInfo.xcprivacy` to match.

Also for App Review: Sign in with Apple is offered next to Google (guideline 4.8), and **You → Account → Delete account** deletes the account in the app, revoking Apple's sign-in too (guideline 5.1.1(v)). Signing in is required to use the app; give App Review a demo account (an email account) in the review notes.

These match `ios/Runner/PrivacyInfo.xcprivacy`, which Xcode merges with ML Kit's own manifest when it generates the app's privacy report. ML Kit has shipped privacy manifests since its February 2024 release ([release notes](https://developers.google.com/ml-kit/release-notes)). Before submitting, open **Product → Archive → Generate Privacy Report** and confirm the report and the label agree.

Also in App Store Connect:

- **Privacy Policy URL:** the website's `/privacy/` page.
- **App Tracking Transparency:** not needed. Nothing tracks. The Analytics SDK could read the IDFA, but only after a tracking prompt, and Vaulty never shows one.
- **Encryption / export compliance:** Vaulty uses standard AES-256 through SQLCipher and the `cryptography` package, only to protect the user's own data. Answer the export-compliance questions to match. Once confirmed, you can add `ITSAppUsesNonExemptEncryption` to Info.plist so the question stops appearing on each upload.

## Google Play: Data safety

Play counts data as **collected** only when it is transmitted off the device. The account is, and usage data is. The vault goes only end-to-end encrypted, which Play doesn't count as collected; OCR images and results never leave the phone. That covers Play's **Files and docs** type too: a PDF someone adds goes up only sealed, like a photo. ⚠️ Confirm Play's guidance on end-to-end encrypted data still says so before relying on it.

| Question | Answer |
|---|---|
| Does your app collect or share any of the required user data types? | **Yes** |
| Is all of the user data collected by your app encrypted in transit? | **Yes** |
| Account creation | **My app allows users to create an account**: login via **Username and password** and **OAuth** (Apple and Google) |
| Delete account URL | The website's `/delete-account/` page, for now https://vaulty-e33af.web.app/delete-account/ (required) |
| Do you provide a way for users to request that their data is deleted? | **Yes**: in the app (You → Account → Delete account) and at the URL above. **You → Delete all memories** also deletes every item, photo and PDF from the account while keeping the account. Usage data can't be tied to an account; turning the switch off resets its ID. |

| Data type | Collected | Shared | Ephemeral | Required | Purpose |
|---|---|---|---|---|---|
| Personal info → **Name** | Yes | No | No | **Required** | Account management |
| Personal info → **Email address** | Yes | No | No | **Required** | Account management |
| Personal info → **User IDs** | Yes | No | No | **Required** | Account management |
| Financial info → **Purchase history** | Yes | No | No | **Optional** | App functionality |
| App activity → App interactions | Yes | No | No | **Optional** | Analytics |
| Location → Approximate location | Yes | No | No | **Optional** | Analytics |
| Device or other IDs | Yes | No | No | **Optional** | Analytics |

- Account data is **Required**: everyone signs in. (Name is only there when Apple or Google shares it.)
- Purchase history is **Optional**: only people who buy the paid plan have any. Google Play's own payment data isn't ours to declare.
- Usage data is **Optional**, because there is a switch (**You → Share usage data**).
- **Not shared**: Play doesn't count a service provider working for you as sharing.

**If Play asks about ML Kit**, for example because its SDK Index flags it as a data collector:

> Google ML Kit text recognition runs on-device. The app's manifest removes the datatransport backend (CctBackendFactory) that ML Kit logs its diagnostics through, so they are not transmitted. User content is stored on the phone encrypted (SQLCipher AES-256, key in Android Keystore) and excluded from cloud backup and device transfer; the copy in the user's account is end-to-end encrypted on the phone first.

Other Play Console items:

- **Privacy policy URL:** the website's `/privacy/` page. Required.
- **Advertising ID declaration:** the app does **not** use an advertising ID.
- **Permissions declarations:**
  - `USE_BIOMETRIC`: app lock.
  - `POST_NOTIFICATIONS`: reminders.
  - `RECEIVE_BOOT_COMPLETED`: re-arms reminders after a reboot.
  - `READ_CALENDAR` / `WRITE_CALENDAR`: importing dates, showing events on the Radar, and the optional Vaulty calendar, which lives in a local account and never syncs.
  - None of these are restricted permissions.
- **Target audience:** 13+ (see "Children" in the policy).

## Data flow

| Data | Leaves the device? |
|---|---|
| Account: ID, email, name if shared, provider | To Firebase Authentication |
| Vault items | Only sealed on the phone (each under its own key, locked by the vault key), to Firestore, with a version, a change time and a deleted flag. |
| Photos and PDFs | Only sealed on the phone, to Cloud Storage for Firebase. A PDF's file name goes inside its sealed item. |
| Paid plan | The store's proof of purchase goes to our server, which checks it with Google or against Apple's signature and keeps the store, plan, dates and purchase number. The store gets a one-way code made from the account ID. |
| Invitations | A friend's code goes to our server, which keeps the account's own code and which account invited it. The app never reads contacts: sharing goes through the phone's share sheet. |
| Things shared from another app | Never, until saved as an item. Encrypted on the phone while they wait. |
| Vault key | Only sealed under the recovery key, to Firestore; also to iCloud Keychain (iPhone) or Block Store (Android), in the user's own account |
| Device approval request | To Firestore: a public key, "An iPhone"/"An Android phone", a time; deleted after use |
| OCR text | Never, except as part of a sealed item |
| Your name and reminder times | Never. Stored in the Keychain or Keystore. |
| Usage data: screens, taps, goals, which features are on, rough counts | To Google Analytics, unless the person says no or switches it off |
| Notifications | Local scheduler only. They show titles, never field values. Their buttons work on the phone. |
| ML Kit diagnostics | Android: never, because their way out is removed. iOS: sent to Google, not linked to the person. |
| Calendar events | Read on the phone when importing or showing them on the Radar, and not saved unless imported. The Vaulty calendar holds titles and dates only: on Android it's local to the phone; on iOS it syncs only if the user's calendars do, and the app says so first. |
| Update check | Android: through the Play Store app. iOS: a lookup to Apple with the app's identifier and store country, nothing else. |
