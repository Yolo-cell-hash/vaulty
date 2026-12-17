# Vaulty Privacy Policy

_Last updated: 18 December 2026_

Vaulty is a private notebook for facts and dates: sizes, codes, renewals, birthdays. You sign in with an account, which keeps an encrypted copy of your vault so you don't lose it with your phone. Your vault is encrypted on your phone before it leaves, with a key we never have, so we can't read it. Vaulty can send us usage data, such as which screens get opened, and you decide whether it does.

> **Before publishing:** replace `privacy@YOUR-DOMAIN`, `[Developer name]` and `[ACCOUNT-DELETION-URL]` below. Host this page at a public URL; both stores ask for one.

## The short version

- Your vault is stored on your device, encrypted, and a copy is kept in your account, encrypted on your phone first. We can't read that copy: we hold it without the key.
- Vaulty needs an account, with Apple, Google or your email. We keep an account ID, your email address and your name if Apple or Google shares it. See [Accounts](#accounts).
- No ads.
- What you save never reaches us or anyone else in a form that can be read: no titles, details, names, dates, photos or searches.
- Vaulty sends usage data through Google Analytics: which screens and buttons get used, which features are on, and rough counts. In Europe it asks you first; elsewhere it is on until you turn it off, which you can do any time. See [Usage data](#usage-data).
- On iOS, Google's text-recognition library sends anonymous diagnostics to Google. See [Text recognition (ML Kit)](#text-recognition-ml-kit).
- On iOS, Vaulty asks Apple's App Store about once a day whether a newer version exists. See [Updates and ratings](#updates-and-ratings).
- Calendars are only read if you import from them or show their events on the Radar, and only written if you turn on the Vaulty calendar. See [Calendars](#calendars).

## What Vaulty stores, and where

| What | Where it lives | Protection |
|---|---|---|
| Memories: titles, notes, details, dates, people and tags | An SQLCipher database in the app's private storage | AES-256. The key is generated on the device and held in the Android Keystore or iOS Keychain. |
| Photos you attach or scan | Files in the app's private storage | AES-256-GCM, with a key held in the Keystore or Keychain |
| Preferences: your first name (optional), onboarding goals, reminder time, theme, app-lock setting | Android Keystore-backed storage or the iOS Keychain | Encrypted by the operating system |
| Scheduled reminders | Your phone's notification scheduler | Local only |
| Your account: account ID, email address, name if shared, sign-in provider | Firebase Authentication (Google) | Encrypted in transit and at rest by Google |
| The encrypted copy of your vault: each item, its photos, and your vault key | Firestore (Google Cloud, India) and Cloud Storage for Firebase | Encrypted on your phone first, with keys we never have. See [Accounts](#accounts). |

Your preferences and reminders stay on your phone. What goes to your account is either needed to sign you in, or encrypted so that only your phones can read it. The other exception is [usage data](#usage-data), which includes a few preferences, namely your theme, which features are switched on and the goals you picked. Never your name. On Android, the vault on the phone is excluded from Google cloud backup and from device-to-device transfer; to move phones, sign in on the new one. You can also use **You → Backup → Create backup**. That file is encrypted with a password you choose (AES-256-GCM, with the key derived through PBKDF2-SHA256 over 600,000 iterations). You decide where the file goes, and without the password it cannot be read, including by us.

## Permissions

| Permission | Why | When |
|---|---|---|
| Camera | To scan a document, card or label | Only when you tap **Scan a document** |
| Photos | To read text from a picture you pick | Only when you pick one |
| Face ID, fingerprint or device PIN | To lock the app | Only if you turn on app lock. Vaulty gets a yes or no from the system and never sees your biometrics. |
| Notifications | Reminders before something is due, and backup reminders | You can turn them off in the app or in system settings |
| Calendars | To import dates, to show your events on the Radar, and to keep the optional Vaulty calendar | Only when you tap **Import from calendar**, or turn on **Show events on the Radar** or **Show dates in my calendar** |
| Run at startup (Android) | To restore scheduled reminders after a reboot | Automatic |

Scanning and text recognition happen on your device. Images are never uploaded.

Notifications show an item's title and when it is due, for example "Car insurance expires in 7 days". They never show the details stored inside it. You can hide notification content on your lock screen in your phone's settings.

## Accounts

Vaulty needs an account. It's what keeps your vault when you lose or replace your phone, and lets you use it on more than one.

**Signing in.** You sign in with Apple, Google, or your email and a password. We use Firebase Authentication, a Google service, to check who you are. Signing in only proves who you are; it never unlocks your vault by itself.

**Email and password.** If you make an account with your email, Firebase sends you an email to confirm the address, and another if you ask to reset your password. Firebase stores your password only in a scrambled (hashed) form that nobody can read back, including us. Your password is never used to lock or unlock your vault, so resetting it gets you back into your account, not into your vault: the vault reopens with your phone's keychain copy, another phone that has it, or your recovery key. If all of those are lost, nobody can open it, including us.

**What we keep about your account**

- An account ID that Firebase creates.
- Your email address. If you use Apple's **Hide My Email**, we only get the relay address Apple gives us.
- Your name, if Apple or Google shares it. Apple only shares it the first time you sign in.
- Which provider you used, and when you created the account and last signed in.
- If you use email and a password: whether you've confirmed your email, and your password in hashed form.

We use these only to run your account: to sign you in, to show you which account you're using, and to answer you if you write to us. We don't use them for marketing, and we don't link them to your usage data.

**Your vault, encrypted.** Your vault is locked with a key made on your phone. Each item is encrypted on your phone with a key of its own, which is itself locked with the vault key, before it's sent to your account. Photos are encrypted the same way. Our servers hold these sealed copies, with a version number, when each was last changed and whether it was deleted, and nothing they could read. Items are kept in Firestore (Google Cloud, India), photos in Cloud Storage for Firebase.

**Your vault key.** Our server keeps the vault key only after locking it with your recovery key, which never leaves your hands. We can't open it, and neither can Google. A copy of the key also goes to your iCloud Keychain on iPhone, or Google's end-to-end encrypted Block Store backup on Android, in your own Apple or Google account.

**Adding a phone.** A new phone asks to be approved. While it waits, our server holds the new phone's public key, the words "An iPhone" or "An Android phone", and the time. When you approve it from a phone that has your vault, that phone leaves the key there, locked so that only the new phone can open it. The request is deleted once it is used.

**If you used Vaulty before accounts,** it asks you to sign in the next time you open it. Your items stay on your phone and are encrypted before they go up to your account. If you're offline, you can open your vault read-only until you can sign in.

**Signing out** sends any last changes to your account, then erases the vault from that phone: items, photos and reminders. If something hasn't reached your account yet, Vaulty warns you first. Sign in again and it comes back. A phone that holds one account's vault never hands it to another account: signing in with a different account asks to erase the phone first.

**Deleting your account.** Go to **You → Account → Delete account**. Vaulty asks you to confirm with Apple, Google or your password, then deletes your account and everything our server holds for it: the encrypted items, photos and vault key. If you signed in with Apple, Vaulty also tells Apple to stop its sign-in for Vaulty. Your items on the phone stay. You can also ask us to delete it at [ACCOUNT-DELETION-URL] or by email (see [Contact](#contact)).

## Usage data

Vaulty uses **Google Analytics for Firebase** to show us how the app is used, so we can improve the parts that need it.

**What is sent**

- Which screens you open, and which actions you take: adding, editing, searching, importing, backing up.
- Which features are on: calendar, app lock, theme, reminders, backups, and the goals you picked when you started.
- Rough numbers, always as a range. "4-10 items" or "1-3 found", never an exact count.
- For an item you add: its category, how it was added, and whether it has a date, a repeat, a photo, a person or a tag, or is marked secret. Nothing of what it says.
- What Google Analytics adds: phone model, operating system and app version, language, time zone, which store the app came from, when you first opened it, and how long you use it. Google works out your approximate location from your internet address. Vaulty never asks for your location.
- Random IDs for this copy of the app. They aren't your advertising ID, and they aren't linked to your name, email or phone number.

**What is never sent:** titles, notes, details, numbers, dates, names of people or tags, your own name, photos, the text in them, your searches, or your calendar events.

**Your choice**

- If your phone's region or time zone is in the European Union, Iceland, Liechtenstein, Norway, the United Kingdom or Switzerland, Vaulty asks first. Nothing is sent unless you say yes.
- Elsewhere it is on when you start, and the welcome page says so.
- Anywhere, turn it on or off under **You → Share usage data**. Turning it off stops it at once, deletes what hasn't been sent yet and resets the ID your usage is counted under.

We don't use it for advertising, and the advertising features of Google Analytics are turned off. Google processes the data for us and may store it outside your country. See [how Google uses data from apps that use its services](https://policies.google.com/technologies/partner-sites).

## Calendars

- **Import from calendar** reads the events in your calendars for the next year, on your phone, so you can pick which to copy into Vaulty. Nothing you don't pick is kept.
- **Show events on the Radar** lists the next 7 days from your calendars. Vaulty reads them on your phone each time and never saves them.
- **Show dates in my calendar** keeps a calendar called Vaulty with one event per dated item: its title and its day, never the details, numbers or photos inside it. Notifications follow the same rule.
  - On Android that calendar belongs to a local account on the phone, so it is never synced anywhere.
  - On iPhone it goes where your new events go. If that is iCloud (or Google, or Exchange), the calendar syncs there like your other calendars, and Vaulty tells you so before turning it on.
  - Turning it off, or **Erase everything**, deletes the calendar and its events.

## Updates and ratings

- **Android:** update checks and the rating prompt run through the Google Play Store app on your phone.
- **iOS:** about once a day, and when you tap **Check for updates**, Vaulty asks Apple's public App Store lookup (`itunes.apple.com`) for its own listing. The request contains only the app's identifier and your App Store country. Nothing from your vault and no identifier for you is sent, and Apple's reply is used only to offer the update.
- The rating prompt is the system's own. Vaulty shows it rarely, and never sees what you choose.

## Text recognition (ML Kit)

Vaulty reads text from photos with Google ML Kit's on-device text recognition. Your images and the text found in them stay on your phone. ML Kit itself is built to send Google a small amount of diagnostic data, which Google [describes](https://developers.google.com/ml-kit/android-data-disclosure) as follows:

- device information: manufacturer, model, OS version
- app information: package name, app version
- a per-installation identifier. It is not your advertising ID and is not linked to you.
- performance metrics, API configuration, event types and error codes

Google says this data is used "for diagnostics and usage analytics", is encrypted in transit, and is not shared with third parties.

- **Android:** Vaulty removes the part of the library that would send this, so it stays on your phone.
- **iOS:** that part can't be removed, so ML Kit may send this diagnostic data to Google when you use scanning. It contains nothing from your vault.

## What we don't do

- We do not sell or rent data. We share it only with Google, which runs Google Analytics, Firebase Authentication, Firestore and Cloud Storage for us.
- We do not use advertising, cross-app tracking or crash-reporting services.
- We do not combine data with other apps or websites, or try to find out who you are.

## Children

Vaulty is not directed at children under 13.

## Deleting your data

- Delete an item: open it, then choose **More → Delete**. After an 8-second undo window it is permanently removed, along with its photos.
- Delete everything on this phone: go to **You → Erase everything**. Your account keeps its encrypted copy.
- Delete your account and its encrypted copy: **You → Account → Delete account** (see [Accounts](#accounts)).
- Uninstalling the app deletes the vault on that phone. On iOS the system can keep the orphaned key in the Keychain; Vaulty wipes it the next time it is installed, and without the deleted database it unlocks nothing.

We can't read the encrypted copy of your vault, so we can't export it for you; Vaulty on your phone can, with **You → Backup**. Deleting your account deletes it from our servers. To ask instead, use [ACCOUNT-DELETION-URL] or write to us.

Usage data can't be traced to you by name. To stop it and reset the ID it's counted under, turn off **You → Share usage data**. Google Analytics deletes the details of what was done after 2 months, and what it keeps about the ID 14 months after it was last seen. Totals that aren't tied to any ID, such as how many people opened a screen, are kept longer.

## Changes

If this policy changes, we'll update the date above and describe the change in the release notes. Vaulty will never collect what's in your vault in a form anyone but you can read.

## Contact

[Developer name]: privacy@YOUR-DOMAIN
