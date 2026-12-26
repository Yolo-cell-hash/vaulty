# Vaulty

Your private external brain & expiry engine. Built with Flutter for iOS and Android.

Vaulty stores the little facts you keep forgetting (shoe sizes, paint colors, Wi‑Fi codes) and the
things that expire (passports, insurance, subscriptions). It warns you before they lapse, and in today's
builds what you save never leaves the phone. Accounts that sync across devices with end-to-end encryption are
being built behind a switch; see [Accounts and sync](#accounts-and-sync-in-progress).

## Features

- **Smart capture**: type naturally (`Car insurance expires Nov 12, Policy #9812`) and the on-device
  parser pulls out the title, category, expiry date and details. You can also snap a document and ML Kit
  OCR reads it on-device.
- **Expiry Radar**: a bento grid and a full list sorted by urgency, with countdowns.
- **Memory Bank**: micro-cards for static facts, with values in monospace.
- **Ask your vault**: natural-language search backed by SQLite FTS5.
- **Local reminders**: scheduled with the OS only. The defaults are set during onboarding (time of day
  and how much warning) and can be changed under You → Reminders. Each item can pick its own days and
  time, or switch reminders off. Repeating dates default to 30/7/1 days before yearly and 6-monthly dates, 7/1
  before 3-monthly ones, 3/1 before monthly ones and 1 before weekly ones. Tapping a reminder opens its item, whether or not the app was already running.
  Every load and save updates the waiting reminders one by one, never by clearing them all: Android may show one up to an hour
  after its time, so one that's due is shown straight away, and those on screen stay until their item is dealt with.
  They ring at the hour that was picked in any time zone: `TimeZoneReceiver.kt` moves them on Android as soon as the phone
  changes zone. iOS has nothing like it, so there Vaulty does it when it's next opened.
- **Passports and visas**: many countries want six months left on a passport, so it counts down to the day to renew it
  by, six months before it expires. A visa's is three months before. Both dates show everywhere, reminders start
  earlier (9 and 6 months before for a passport, 6 and 3 for a visa, on top of your defaults), and one that's late
  sits under *Renew now* on the Radar. Items are recognised by their title; a Visa bank card isn't one. "Renew
  passport by 5 Oct" keeps the day it gives. Nothing extra is stored: `TravelDoc` in `lib/models/memory.dart` works it
  out from the title and the expiry date.
- **Reminder buttons**: *Renewed it* (on things that run out) opens the item and asks for the new date. *Remind me next
  week*, or *tomorrow* in the last week, brings the reminder back at the same time of day without opening the app. It's
  handled in an isolate of its own that never touches the vault: the reminder's payload carries its words, and
  [reminder_store.dart](lib/services/reminder_store.dart) leaves the app a note to plan it in.
  On iOS the tap starts the whole app out of sight as well, and freezes it a moment later:
  [reminder_wake.dart](lib/services/reminder_wake.dart) asks for time to finish, and holds the app back until someone opens it.
- **PDFs**: add one from Files, up to 25 MB, on its own or to an item. Vaulty reads its text on the phone (pages that are
  scans go through the on-device OCR) to fill in the title and date. It's stored, synced and hidden like a photo, and
  opens inside the app from memory, never from a file on disk. PDFs with a password ask for it each time.
- **Repeating dates**: birthdays and anniversaries repeat yearly, and anything can repeat weekly, monthly,
  every 3 or 6 months, or yearly. They count down to the next occurrence and never show as "expired". With a birth year, the app
  shows "turns 28". A subscription with a date and no stated cadence is assumed to repeat monthly.
- **Words that fit the date**: a passport expires, a bill is due, and a dentist visit just happens. `DateKind` in
  `memory.dart` picks which, for the cards, reminders and calendar. Only things that run out offer *Renewed it*.
- **Everyday dates**: quick capture reads weekdays ("next Tuesday" is the one in next week, Monday to Sunday), "renews
  5th", "every 6 months from 10 Jan" and times like "4pm", which are kept as a detail.
- **"Renewed it"**: when a passport or policy is renewed, tap *Renewed it* on the item (or swipe it right on
  the Radar) and pick +1 month to +10 years or an exact date. The countdown and reminders reset.
- **Undo delete**: deleting shows an Undo toast for 5 seconds. The row is soft-deleted first and removed for good
  after 8. Anything still pending when the app is killed is purged, photos included, on the next launch.
- **Personalised start**: onboarding goals order the capture templates and the "Try saying" examples.
- **People & tags**: "Mom's shoe size" links to Mom automatically, and `#car` becomes a tag. Each person
  and tag has its own page, and you can rename, merge or remove them.
- **Share to Vaulty**: photos, PDFs and text sent from another app's share sheet open as a new item to check and save,
  once the vault is unlocked. See [Sharing from other apps](#sharing-from-other-apps).
- **Zero-trust storage**: SQLCipher AES-256 database, AES-GCM encrypted photos and PDFs, and keys in iOS Keychain /
  Android Keystore. The app locks with Face ID / fingerprint / device PIN, and sensitive items stay blurred
  until you verify.
- **Calendar**: *Import from calendar* lists the next year of events from the phone's calendars, ticks the likely
  ones (birthdays, renewals, documents, yearly dates) and copies the picked titles and days in. *Show dates in my
  calendar* keeps a calendar called Vaulty with one all-day event per dated item, titles and dates only, updated as
  the vault changes. On Android it's a local calendar that never syncs. On iOS it goes where new events go, and the
  app says so before turning it on if that's iCloud or another account. *Show events on the Radar* lists the next
  7 days from every calendar on the phone, read fresh each time and never saved. Tapping one opens it in the phone's
  own calendar screen.
- **Updates**: Android uses Google Play's in-app updates, through the Play Store. iOS asks the App Store lookup and offers the listing. Both run about once a day after unlock, and on demand
  under You → Check for updates.
- **Ratings**: the system's own prompt after a save or a renewal, once the app is 4 days old with 5
  memories, at most every 4 months. *Rate Vaulty* under You goes straight to the store's review page. Fill in
  `appStoreId` in `lib/services/review_service.dart` once the app has an App Store record.
- **Usage data**: which screens and features get used, sent to Google Analytics and never with anything from the vault.
  People in Europe are asked first, and everyone has a switch under You. See [ANALYTICS.md](ANALYTICS.md).
- A privacy cover hides the vault in the app switcher, and the app auto-locks after 20 seconds in the
  background.

## Sharing from other apps

"Vaulty" shows in the share sheet of apps like Mail, WhatsApp and Photos. The share sheet runs outside the app's lock, so
it can put things in but never look inside: it leaves each share in a sealed inbox, and the app takes it out once the
vault is open, signed in and not read-only. Everything in one share goes onto one new item, which opens to be checked.
Closing it without saving throws the share away.

| | Android | iPhone |
|---|---|---|
| Share sheet | `ShareActivity.kt`, on its own so a share never starts a second copy of the app over the same vault | The `ShareExtension` target |
| Inbox | A private folder left out of backups | A folder in the App Group, left out of backups |
| Lock | A fresh key per share, itself locked by a key in the Android Keystore | Sealed to a public key the app leaves there; the private key is in the app's own Keychain, so the extension can't open what it wrote |
| Afterwards | Vaulty opens | iOS doesn't let an extension open its app, so a card says it's ready in Vaulty |

Up to 10 files and 30 MB per share, 25 MB per PDF, and 20 shares waiting. Photos are made as small as the app makes its
own, and lose the place and time they carry. Android only takes files the other app offers it, never a path, which could
point at Vaulty's own. A share that closes the app twice, within seconds of opening, isn't opened again. Signing out
clears the inbox. The layout they share with [share_inbox.dart](lib/services/share_inbox.dart) is described there.

**Before a build for a real iPhone:** the App Group `group.com.apex.vaulty.vaulty` has to be registered with Apple and
switched on for `com.apex.vaulty.vaulty` and `com.apex.vaulty.vaulty.ShareExtension`. Xcode does it once a team is picked
for both targets under **Signing & Capabilities**.

On the website, photos can be dropped on the page or pasted into it.

## Accounts and sync (in progress)

Vaulty is moving from a phone-only vault to accounts that sync across devices, following the
[online architecture plan](https://claude.ai/artifact/FFN3ru3PqeVCrktv7gk6Fr). The one rule: no server, employee or
provider can read a vault or reset its key. Every item is to be sealed on the phone before upload, and the phone's
SQLCipher database stays the source of truth.

- **Sign-in only proves who someone is.** Apple, Google or an email password never unlock a vault. A phone gets the vault key from
  another of the person's phones, from the phone maker's encrypted keychain, or from the recovery key, never from us.
  Lose all three and nobody, us included, can get it back.
- **Required.** Everyone signs in: new people during onboarding, people from before accounts at a sign-in gate on
  their next open (offline, they can open the vault read-only). The same gate shows when a sign-in ends by itself,
  after a password change on another phone, say; the vault stays on the phone. Signing out erases the phone; the
  account keeps the encrypted vault. A build can leave accounts out with `--dart-define=ACCOUNTS=false` (`AccountService.enabled`).
- **What the server holds today:** one Firestore record per account at `vaults/{uid}` (in `asia-south1`) with the
  vault key sealed under the recovery key, short-lived device approval requests, and each item sealed on the phone
  at `vaults/{uid}/items/{itemId}` (a version number, an update time and two sealed boxes, or a tombstone for a
  delete). Photos, once Cloud Storage is set up, go to `vaults/{uid}/photos/{photoId}`, each sealed on the phone
  under its own key, up to 250 MiB per account (twice that after an invitation, [INVITES.md](INVITES.md), or 10 GiB with the paid plan,
  [BILLING.md](BILLING.md)), counted at `usage/{uid}` by [Cloud Functions](functions/README.md).
  [firestore.rules](firestore.rules) and [storage.rules](storage.rules) are the source for the rules; deploy them
  with the functions (ACCOUNTS.md, item 7).

Where the build stands against the plan's phases:

| Phase | Status |
|---|---|
| 0 · Groundwork | Key design written in [KEYS.md](KEYS.md); Firebase Authentication and Firestore set up. **The outside review of the key design is still to do, and nothing ships before it.** |
| 1 · Accounts and encrypted backup | Built behind the switch: sign-in with Apple, Google, or email and password (with email confirmation and password reset), the vault key, the recovery key (shown once, last group typed back, replaceable under You → Account), the keychain copy (iCloud Keychain on iPhone, Block Store on Android phones with a screen lock), sign-out and account deletion, and encrypted upload and restore of items (`item_sync.dart`): each item is sealed on the phone and backed up after changes, on sign-in and from You → Account → Sync now, and a new phone restores them. |
| 2 · Sync across devices | Device approval is built early: a new phone shows a six-digit code, and You → Account → Approve a new phone on a phone with the vault hands the key over. Live sync is built behind the switch: while the app is open, edits reach the other phones within seconds, offline changes catch up when the connection is back, and when two phones change one item at once both versions are kept, the second as a conflict copy the person resolves on the item's page. Encrypted photo sync is built behind the switch (`photo_sync.dart`): photos are sealed on the phone with their own keys, backed up before their item names them, downloaded on other phones, and deleted from the server with their item; it needs Cloud Storage set up and [storage.rules](storage.rules) published first (ACCOUNTS.md). The website approved by QR code is built too: it works like another phone for up to an hour ([WEB.md](WEB.md)). Not yet: removing a lost device. |
| 3 · Launch worldwide | Not started: penetration test (the gate before launch), new privacy policy, terms and store labels, age check, EU and UK representatives, and Free/Plus subscriptions (prices still open). |
| 4 · Smart features | After launch: meaning-based search and answers on the phone first, with cloud AI only as a separate opt-in. |

[ACCOUNTS.md](ACCOUNTS.md) has the Firebase setup and the list of what's left before accounts can ship, including
updating [PRIVACY.md](PRIVACY.md) and [STORE_PRIVACY.md](STORE_PRIVACY.md). [KEYS.md](KEYS.md) has the keys,
algorithms, formats and flows; keep it and `lib/services/vault_keys.dart` in step, and have changes reviewed.

## Project layout

```
lib/
  data/          SQLCipher database, schema, FTS5 index, repository
  models/        Memory, categories, urgency helpers
  services/      parser, OCR, notifications, app lock, secure keys, encrypted attachments, settings,
                 calendar, usage data, updates and ratings, accounts (account_service,
                 vault_keys, vault_setup, vault_server, firebase_app)
  state/         Riverpod providers
  screens/       onboarding, home, radar, search, tags, me, capture, editor, detail, lock,
                 calendar import, account, recovery key, device approval, open on a computer
  web/           the vault on the website, at /open/ (its own entry point, main_web.dart; see WEB.md)
  widgets/       mascot (drawn in code), cards, shared UI kit, sheets (sign-in, usage data, reminders,
                 renew), iOS/Android system pieces (adaptive, flow_sheet, nav_bar, swipe_actions)
  theme/         design tokens: paper/ink palette, type scale, spacing (see DESIGN.md)
  widgets/glyphs.dart   Vaulty Glyphs, the app's own icon set
packages/        google_sign_in_web, an empty stand-in that keeps Google's sign-in script off the website (see WEB.md)
assets/fonts/    Instrument Serif + Instrument Sans + DM Mono (bundled, OFL; no runtime downloads)
firestore.rules  Firestore security rules for the account records (accounts are off by default)
storage.rules    Cloud Storage security rules for sealed photos, with the per-account quota
firebase.json    Hosting for the website, the Cloud Functions, and the Firebase emulators
functions/       Cloud Functions: each account's photo storage count, cleanup after deletion, account emails
                 (off, see EMAILS.md)
rules_test/      Emulator tests for storage.rules (`npm install && npm test`, needs Java)
test_rules/      the rules' tests on the Firestore emulator
web/             the website vault's page and icons
site/            the website's own pages: landing, About, and the layout the policies are shown in (WEB.md)
tool/build_site.dart  builds those pages, and the privacy policy, terms and data deletion page from PRIVACY.md,
                 TERMS.md and DATA_DELETION.md
```

## Design

The UI follows the "Editorial Vault" system in [DESIGN.md](DESIGN.md): serif display type, paper and ink,
one violet brand colour, a lime accent, custom glyph icons, and no emoji, gradients or drop shadows.

The brand looks the same on both platforms, but system pieces take each platform's own form: on iOS that means
alerts, action sheets, pull-down menus, date wheels, stacked sheets for capture and editing, swipe actions, top
toasts and iOS haptics. [DESIGN.md](DESIGN.md#ios-and-android) has the full list.

## Running

```bash
flutter pub get
flutter run
```

- **Android**: minSdk 24; targetSdk is Flutter's default (36 on 3.44). R8 keep rules are in
  `android/app/proguard-rules.pro`. Phones run in portrait. Tablets, foldables and ChromeOS rotate and resize, and
  content keeps to a centred 600dp column (see [DESIGN.md](DESIGN.md)).
- **iOS**: iPhone only, portrait. iPads run it in iPhone compatibility mode (see [DESIGN.md](DESIGN.md)).
  Deployment target 15.5 (required by ML Kit). Build on macOS with Xcode. On a Mac, run
  `cd ios && pod install` the first time.
- Both need Flutter 3.44 or newer (Dart 3.12), as set in `pubspec.yaml`.
- Accounts are on by default (see [ACCOUNTS.md](ACCOUNTS.md)); `--dart-define=ACCOUNTS=false` builds without them.

## App icon

"Peekaboo" Vo. The sources in `assets/icon/` are rendered from the mascot painter:

- iOS: a full-bleed master, plus iOS 18 dark (`icon_ios_dark.png`, Vo on transparency over the system's dark
  backdrop) and tinted (`icon_ios_tinted.png`, a grayscale silhouette) variants. Both are the Android
  foreground and monochrome layers scaled 1.5x about the centre, which is the master's composition.
- Android: an adaptive foreground on the full 108dp canvas, plus a monochrome layer for themed icons.
- Notifications: `ic_stat_vaulty`, a white silhouette.

Regenerate the platform sizes with:

```bash
dart run flutter_launcher_icons
```

## Splash screen

A native splash (Vo on paper, or obsidian in dark mode) covers Android 12+'s SplashScreen API, older
Android and the iOS launch storyboard. It hands off to `SplashIntro` (`lib/widgets/splash_intro.dart`), which
starts from the identical frame and plays a roughly 1.5 s intro: Vo winks, the wordmark rises and the lime
dot pops. Tapping skips it, and it's skipped entirely when the system's reduce-motion setting is on. The lock
screen's biometric prompt waits until the intro ends.

- Native assets come from `assets/splash/splash_vo.png`, a 288 dp canvas at 4x with Vo at 176 dp, which fits
  Android 12's 192 dp icon circle.
- Regenerate them with `dart run flutter_native_splash:create`.
- If you change Vo's size, keep `SplashIntro.mascotSize` in sync so the handoff stays seamless.

## Tests

```bash
flutter test
```

`test/smart_parser_test.dart` covers the natural-language and OCR parsing rules.
`test/recurrence_test.dart` covers repeating dates: leap days, short months and parser cadence detection.
`test/renew_by_test.dart` covers passports and visas: which items count, their renew-by dates, countdowns and reminders.
`test/reminders_test.dart` covers reminder planning: defaults, per-item overrides, "don't remind me" and the
iOS 64-pending cap. `test/reminder_queue_test.dart` checks, on a stand-in for each platform's plugin, that updating the
phone's reminders never loses one that's due, shows it once, and leaves those on screen alone.
`test/time_zone_test.dart` covers planning them again in another time zone, and fails if a new version of the notification
plugin stores them in a way `TimeZoneReceiver.kt` doesn't know. `test/today_test.dart` checks that countdowns and the
greeting follow the clock while the app stays open.
`test/type_it_test.dart` covers closing "Type it" with something typed, and the encrypted draft kept while the app is in
the background. `test/picked_files_test.dart` checks that no readable copy of a picked photo stays behind, and
`test/private_clipboard_test.dart` that what's copied isn't put on show. The copying itself is native (`ClipboardBridge.kt`,
`AppDelegate.swift`), so check it on a device.
`test/database_test.dart` runs the schema migrations on desktop SQLite (`sqflite_common_ffi`): a v1
database upgrades without data loss, migrations are safe to re-run, soft delete/undo/purge behave, the sync
ledger keeps accounts apart, and conflict marks follow their item.
`test/adaptive_test.dart` checks that each platform gets its own dialogs, pickers, toasts, menus and sheets, that
a flow sheet closes whole and holds unsaved changes, and that swipe actions fire.
`test/calendar_test.dart` covers what goes into the Vaulty calendar (never details), how imported events become
memories, and which events the Radar shows. The calendar reads and writes are native (`CalendarBridge.kt`,
`CalendarBridge.swift`), so check them on a device.
`test/store_test.dart` covers version comparison and the update and rating timing rules.
`test/analytics_test.dart` covers usage data: nothing from the vault gets in, nothing is sent without permission, who is
asked first, and which screens are reported.
`test/large_screen_test.dart` checks that pages, sheets and toasts keep to the centred column on tablets and wide
windows, and that every tab fits.
`test/vault_keys_test.dart` covers the recovery key's format, sealed boxes (layout, fresh nonces, wrong key or
account refused) and the per-account key store.
`test/vault_setup_test.dart` covers the sign-in flows from [KEYS.md](KEYS.md) against a fake server: first sign-in,
an unconfirmed recovery key, a second phone, two phones racing to make the vault, offline sign-in, deletion, and device
approval, including a swapped-in key showing a different code. It also covers the recovery key and approval screens.
`test/item_sync_test.dart` covers encrypted sync between two phones against a fake server that keeps
versions as [firestore.rules](firestore.rules) does: first upload, restore on a new phone, edits, deletes and
tombstones, an edit beating a delete, two phones editing one item (a conflict copy, never a lost edit), keeping one
or both versions, an edit made during a sync, a write race, boxes moved or replayed by the server, another vault key,
oversized items and accounts kept apart. The fakes live in `test/support/sync_fakes.dart`.
`test/live_sync_test.dart` covers the change feed with fake timers: an edit reaching the other phone, cached
readings ignored, offline retries and catch-up, pending deletes waiting out the undo window, background, sign-out and
an expired sign-in.
`test/conflict_banner_test.dart` covers the conflict copy banner and its choices on an item's page.
The Firestore rules are tested on the Firestore emulator by scripts kept outside the repo.
`test/photo_sync_test.dart` runs photo sync between two phones the way the app does (upload, items, download, delete):
sealing bound to account and id, photos reaching the other phone, items backed up before photo sync, photos added or
removed on both phones at once, deletes, an item kept after a delete, photos too big or over the account's space,
lost connections and refusals, lost or swapped photos, and accounts kept apart. `test/encrypted_image_test.dart`
covers the placeholder for a photo still downloading. `test/pdf_test.dart` covers PDFs: which files are accepted, names,
reading typed and scanned pages, the v12 upgrade, large files, one still on its way, and how an item's page hides them. `test/reminder_buttons_test.dart` covers the buttons on
reminders: which ones show, putting off, planning and *Renewed it* behind the lock screen. `test/reminder_wake_test.dart`
covers what they need on iOS while the app is closed. [rules_test](rules_test) checks [storage.rules](storage.rules)
against the Storage emulator: own folder only, written once, id shape, sizes, content type and metadata.
`test/account_test.dart` covers the sign-in sheet: accounts stay off unless the build turns them on, and which
providers each platform offers. `test/email_sign_in_test.dart` covers email sign-in against a fake Firebase: sign-up,
sign-in, confirming the email, resending the link, password reset that never reveals who has an account, error
messages, and the password prompt for deleting an account. `test/change_password_test.dart` covers changing the
password: who is offered it, confirming the current one first, dropped connections, and the vault staying put on this
phone and on one it signs out. `test/sign_in_ended_test.dart` covers a sign-in that ends by itself: the sign-in gate
taking over while the app is open, what stays open until it's saved, everything staying on the phone, signing back in,
and what must not count as one.

`test/share_inbox_test.dart` covers sharing: damaged shares, limits that match in Kotlin, Swift and Dart, waiting for the
lock, the launch intro and sign-in, several shares in a row, and one that keeps closing the app.

## Database upgrades

`VaultDatabase.schemaVersion` is the source of truth. Every schema change gets a new `_migrateToVN` step in
`onUpgrade`, which runs each step in order from the installed version. Rules:

- Only add things (columns with defaults, tables, indexes). Never drop or rename in place.
- Use `_addColumn`, which checks `PRAGMA table_info` first, so a half-finished upgrade can be re-run.
- Add a case to `test/database_test.dart` that builds the previous version and upgrades it.

| Version | Change |
|---|---|
| 1 | Memories, metadata, attachments, reminders, FTS5 index |
| 2 | Tags and people |
| 3 | Recurrence |
| 4 | Per-item reminders (`reminder_offsets`, `reminder_minutes`, `remind`) and soft delete (`deleted_at`) |
| 5 | Sync ledger (`sync_items`): the server version each item was last in step with, per account |
| 6 | Conflict copies (`sync_conflicts`): which item each conflict copy came from, and when |

## Privacy and accessibility

- [PRIVACY.md](PRIVACY.md) is the public privacy policy. [STORE_PRIVACY.md](STORE_PRIVACY.md) has the App Store
  privacy label and Play Data safety answers, including how the ML Kit telemetry is handled on each platform.
  [ANALYTICS.md](ANALYTICS.md) lists what usage data is sent and how to add to it. All of these describe today's app
  without accounts; they need updating before accounts are turned on.
- `ios/Runner/PrivacyInfo.xcprivacy` is the app's privacy manifest.
- On Android the vault is excluded from cloud backup and device transfer
  (`res/xml/data_extraction_rules.xml`).
- Every memory card reads as one sentence to TalkBack and VoiceOver (title, category, when it's due, the
  headline value unless hidden, and people). Tabs, chips and options announce their selected state, and
  switch rows read as one control.
- Text scales with the system setting up to 2x. Dense pieces (the nav capsule, tabs, date blocks,
  countdown badges) clamp lower. Text colours meet WCAG AA (4.5:1) in both themes.

## Notes and limitations

- OCR uses Google ML Kit's bundled on-device model on both platforms. It is not Apple Vision.
- Voice capture relies on the keyboard's dictation mic. No speech SDK is bundled, because some of them
  use the network.
- A monthly, 3-monthly or 6-monthly item on the 29th–31st, or a 29 February birthday, falls on the last day of a shorter month. iOS's calendar
  does the same with a plain repeat. Android's skips the month, so `rule` in `CalendarBridge.kt` spells it out. Android
  doesn't read every standard repeat rule, so check changes to it against a real calendar.
- In-app updates and the rating prompt only work in builds installed from Google Play (internal testing counts) or
  the App Store. TestFlight never shows the rating prompt.
