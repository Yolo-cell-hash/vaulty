# Store privacy answers

The answers to give in App Store Connect ("App Privacy") and Play Console ("Data safety"), with the reasoning behind each. The public policy is in [PRIVACY.md](PRIVACY.md). Host it at a URL and paste that URL into both consoles.

**The things to account for:**

1. **Google Analytics** (added December 2026) reports how the app is used, on both platforms. [ANALYTICS.md](ANALYTICS.md) lists every event. Google lists what its SDK collects here: [Android](https://support.google.com/analytics/answer/11582702), [iOS](https://support.google.com/analytics/answer/10285841).
2. **Google ML Kit** text recognition is built to send diagnostics to Google: [Android](https://developers.google.com/ml-kit/android-data-disclosure), [iOS](https://developers.google.com/ml-kit/ios-data-disclosure).
3. **Update checks** on iOS ask Apple's App Store lookup for Vaulty's own listing (see [Update checks](#update-checks)).

Nothing from the vault is part of any of them.

## Usage data

- Both platforms ship with collection **off** (`firebase_analytics_collection_enabled` in the Android manifest, `FIREBASE_ANALYTICS_COLLECTION_ENABLED` in Info.plist). The app turns it on once it knows the person's choice: after a yes in the EEA, the UK and Switzerland, and from the start elsewhere. On iOS, Firebase isn't started before that, because starting it already registers a random installation ID with Google.
- No advertising ID, SSAID or IDFV, and ad storage, ad user data and ad personalisation are denied. The merged Android manifest must show no `AD_ID` or `ACCESS_ADSERVICES_*` permission.
- Keep these off in Google Analytics, because each one changes the answers below: Google signals, links to Google Ads, and the account's data sharing settings with Google products.

## ML Kit's diagnostics

| | Android | iOS |
|---|---|---|
| Can they reach the network? | **No.** ML Kit sends them through Google's `datatransport` library, and `android/app/src/main/AndroidManifest.xml` removes that library's only backend (`CctBackendFactory`). | **Yes.** There is nothing equivalent to remove. |

Re-check after any dependency change. `flutter build apk --release`, then check `build/app/intermediates/merged_manifest/release/**/AndroidManifest.xml` (or run `aapt dump permissions` on the APK). It must not contain `CctBackendFactory`, `AD_ID` or `ACCESS_ADSERVICES`. Checked on 14 Dec 2026, the merged release manifest requests:

- `INTERNET`, `WAKE_LOCK` and Google Play's install referrer (`BIND_GET_INSTALL_REFERRER_SERVICE`), all for Analytics
- `USE_BIOMETRIC`
- `USE_FINGERPRINT`
- `RECEIVE_BOOT_COMPLETED`
- `POST_NOTIFICATIONS`
- `VIBRATE`
- `ACCESS_NETWORK_STATE`, for Analytics and ML Kit's library
- `READ_CALENDAR` and `WRITE_CALENDAR` (added October 2026: calendar import, events on the Radar and the optional Vaulty calendar)

---

## Update checks

- **Android** uses Google Play's in-app updates (`in_app_update`) and in-app review (`in_app_review`). Both talk to the Play Store app on the phone, and the Play Store does the networking.
- **iOS** sends `GET https://itunes.apple.com/lookup?bundleId=…&country=…` about once a day, and on **Check for updates**. It carries no user data and nothing from the vault, so it adds no data type to the App Privacy label. The privacy policy describes it.
- To force an update on Android without a server, release with an in-app update priority of 4 or 5 through the Play Developer API (`inAppUpdatePriority` on the track release). Vaulty then shows Play's full-screen update.

## Apple App Store: App Privacy

**Do you or your third-party partners collect data from this app?** Yes. "Third-party partners" includes SDKs: Google Analytics and ML Kit.

Choose these data types and answer the same way for each:

| Data type (Apple's category) | What it covers | Linked to the user? | Used for tracking? | Purpose |
|---|---|---|---|---|
| Usage Data → **Product Interaction** | Analytics: screens, taps, which features are on, rough counts | No | No | Analytics |
| Location → **Coarse Location** | Analytics: Google derives it from the masked IP address. Vaulty never asks for location. | No | No | Analytics |
| Identifiers → **Device ID** | Firebase's app instance and installation IDs and ML Kit's per-installation ID, all random. None is linked to the user; declared to be safe. | No | No | Analytics |
| Diagnostics → **Performance Data** | ML Kit: latency and other performance metrics | No | No | Analytics |
| Diagnostics → **Other Diagnostic Data** | ML Kit: device model and OS, app version, API configuration, event types, error codes | No | No | Analytics |

Everything else: **not collected**. That covers contact info, user content, photos, precise location, financial, health, browsing, search history (only how many results a search found is sent, never the words) and purchases. Calendar events Vaulty reads or writes stay on the phone (or in the user's own calendar account), so they aren't "collected" either.

The resulting label reads **"Data Not Linked to You: Location, Identifiers, Usage Data, Diagnostics"**, with no tracking section.

These match `ios/Runner/PrivacyInfo.xcprivacy`, which Xcode merges with ML Kit's own manifest when it generates the app's privacy report. ML Kit has shipped privacy manifests since its February 2024 release ([release notes](https://developers.google.com/ml-kit/release-notes)). Before submitting, open **Product → Archive → Generate Privacy Report** and confirm the report and the label agree.

Also in App Store Connect:

- **Privacy Policy URL:** the hosted PRIVACY.md.
- **App Tracking Transparency:** not needed. Nothing tracks. The Analytics SDK could read the IDFA, but only after a tracking prompt, and Vaulty never shows one.
- **Encryption / export compliance:** Vaulty uses standard AES-256 through SQLCipher and the `cryptography` package, only to protect the user's own data. Answer the export-compliance questions to match. Once confirmed, you can add `ITSAppUsesNonExemptEncryption` to Info.plist so the question stops appearing on each upload.

## Google Play: Data safety

Play counts data as **collected** only when it is transmitted off the device. The vault, OCR images and results never are. Usage data is.

| Question | Answer |
|---|---|
| Does your app collect or share any of the required user data types? | **Yes** |
| Is all of the user data collected by your app encrypted in transit? | **Yes** |
| Account creation | The app doesn't allow it |
| Do you provide a way for users to request that their data is deleted? | **No**. Turning the switch off resets the analytics ID, but Play means a request to us, and we can't tell whose data is whose. |

| Data type | Collected | Shared | Ephemeral | Required | Purpose |
|---|---|---|---|---|---|
| App activity → App interactions | Yes | No | No | **Optional** | Analytics |
| Location → Approximate location | Yes | No | No | **Optional** | Analytics |
| Device or other IDs | Yes | No | No | **Optional** | Analytics |

- **Optional**, because there is a switch (**You → Share usage data**).
- **Not shared**: Play doesn't count a service provider working for you as sharing.

**If Play asks about ML Kit**, for example because its SDK Index flags it as a data collector:

> Google ML Kit text recognition runs on-device. The app's manifest removes the datatransport backend (CctBackendFactory) that ML Kit logs its diagnostics through, so they are not transmitted. All user content is stored locally, encrypted (SQLCipher AES-256, key in Android Keystore), and is excluded from cloud backup and device transfer.

Other Play Console items:

- **Privacy policy URL:** the hosted PRIVACY.md. Required.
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
| Vault database | Never. The only way out is a user-initiated `.vault` export, protected by a password. |
| Photos and OCR text | Never |
| Your name and reminder times | Never. Stored in the Keychain or Keystore. |
| Usage data: screens, taps, goals, which features are on, rough counts | To Google Analytics, unless the person says no or switches it off |
| Notifications | Local scheduler only. They show titles, never field values. |
| ML Kit diagnostics | Android: never, because their way out is removed. iOS: sent to Google, not linked to the person. |
| Calendar events | Read on the phone when importing or showing them on the Radar, and not saved unless imported. The Vaulty calendar holds titles and dates only: on Android it's local to the phone; on iOS it syncs only if the user's calendars do, and the app says so first. |
| Update check | Android: through the Play Store app. iOS: a lookup to Apple with the app's identifier and store country, nothing else. |
