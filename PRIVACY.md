# Vaulty Privacy Policy

_Last updated: 24 December 2026_

Vaulty is a private notebook for facts and dates: sizes, codes, renewals, birthdays. You sign in with an account, which keeps an encrypted copy of your vault so you don't lose it with your phone. Your vault is encrypted on your phone before it leaves, with a key we never have, so we can't read it. Vaulty can send us usage data, such as which screens get opened, and you decide whether it does.

This policy covers the Vaulty apps for iPhone and Android and the Vaulty website, including the page that opens your vault on a computer.

## Who we are

Vaulty is run by [TO FILL: legal name of the company or person], [TO FILL: registered address]. We decide why and how your personal data is used, which makes us the **data fiduciary** under India's DPDP Act and the **controller** under the GDPR.

- Questions, requests and complaints about your data: [TO FILL: contact email]. See [Contact and complaints](#contact-and-complaints).
- Grievance officer for India: [TO FILL: name and contact].
- Representative in the EU: [TO FILL: name and address of an EU representative, or TO DECIDE whether one is needed (GDPR Article 27)].

> **Draft.** This policy is written to cover India's Digital Personal Data Protection Act 2023 and the EU and UK GDPR, and it needs a lawyer's review before Vaulty launches. Items marked [TO FILL] or [TO DECIDE] are still open. The website shows this file at /privacy/, and both app stores ask for that address.

## The short version

- Your vault is stored on your device, encrypted, and a copy is kept in your account, encrypted on your phone first. We can't read that copy: we hold it without the key.
- Vaulty needs an account, with Apple, Google or your email. We keep an account ID, your email address and your name if Apple or Google shares it. See [Accounts](#accounts).
- No ads.
- What you save never reaches us or anyone else in a form that can be read: no titles, details, names, dates, photos, PDFs or searches.
- Vaulty sends usage data through Google Analytics: which screens and buttons get used, which features are on, and rough counts. In Europe it asks you first, and in India it will from 13 May 2027; elsewhere it is on until you turn it off, which you can do any time. See [Usage data](#usage-data).
- On iOS, Google's text-recognition library sends anonymous diagnostics to Google. See [Text recognition (ML Kit)](#text-recognition-ml-kit).
- On iOS, Vaulty asks Apple's App Store about once a day whether a newer version exists. See [Updates and ratings](#updates-and-ratings).
- Calendars are only read if you import from them or show their events on the Radar, and only written if you turn on the Vaulty calendar. See [Calendars](#calendars).
- The website sets no cookies and keeps your vault only in the open tab, for at most an hour after you approve it on your phone. See [The website](#the-website).
- You can see, correct, export and delete your data, and complain to us or to a regulator. See [Your rights](#your-rights).

## What Vaulty stores, and where

| What | Where it lives | Protection |
|---|---|---|
| Memories: titles, notes, details, dates, people and tags | An SQLCipher database in the app's private storage | AES-256. The key is generated on the device and held in the Android Keystore or iOS Keychain. |
| Photos and PDFs you attach or scan | Files in the app's private storage. Once there are more than about 150 MB of them, ones you haven't opened for a while may leave the phone if they're already in your account, and come back from your account when you open them. | AES-256-GCM, with a key held in the Keystore or Keychain |
| Text you're still typing into **Type it**, if you leave the app before saving | A file in the app's private storage, deleted once you save or discard the text | AES-256-GCM, with the same key as your photos |
| Things you share to Vaulty from another app, until you save them or turn them down | A separate folder in the app's private storage | Encrypted as soon as they arrive, with a key held in the Keystore or Keychain. Left out of backups, and erased when you sign out. |
| Preferences: your first name (optional), onboarding goals, reminder time, theme, app-lock setting | Android Keystore-backed storage or the iOS Keychain | Encrypted by the operating system |
| Scheduled reminders | Your phone's notification scheduler, which holds each reminder's words: the item's title and when it's due. If you put a reminder off, a small file in the app's private storage notes when to bring it back, without the title. | Local only |
| Your account: account ID, email address, name if shared, sign-in provider | Firebase Authentication (Google) | Encrypted in transit and at rest by Google |
| Your paid plan, if you have one: which store, monthly or yearly, when it renews or ends, and the store's purchase number | Firestore (Google Cloud, India) | Encrypted in transit and at rest by Google. See [Paid plan](#paid-plan). |
| Your invitations, if you use them: your invite code, and which account invited yours | Firestore (Google Cloud, India) | Encrypted in transit and at rest by Google. See [Inviting a friend](#inviting-a-friend). |
| The encrypted copy of your vault: each item, its photos and PDFs, and your vault key | Firestore (Google Cloud, India) and Cloud Storage for Firebase | Encrypted on your phone first, with keys we never have. See [Accounts](#accounts). |

Your preferences and reminders stay on your phone. What goes to your account is either needed to sign you in, or encrypted so that only your phones can read it. The other exception is [usage data](#usage-data), which includes a few preferences, namely your theme, which features are switched on and the goals you picked. Never your name. On Android, the vault on the phone is excluded from Google cloud backup and from device-to-device transfer; to move phones, sign in on the new one.

## Permissions

| Permission | Why | When |
|---|---|---|
| Camera | To scan a document, card or label | Only when you tap **Scan a document** |
| Photos | To read text from a picture you pick. Vaulty removes the temporary copies your phone makes of it. | Only when you pick one |
| Files | To add a PDF. Vaulty gets the file you pick and no others, and removes the temporary copy your phone makes for it. | Only when you pick one. Your phone's own file picker asks, so there is no permission to grant. |
| Share sheet | To add photos, files or text you send to Vaulty from another app | Only when you pick **Vaulty** there. Vaulty gets what you shared and nothing else from that app. |
| Face ID, fingerprint or device PIN | To lock the app | Only if you turn on app lock. Vaulty gets a yes or no from the system and never sees your biometrics. |
| Notifications | Reminders before something is due | You can turn them off in the app or in system settings |
| Calendars | To import dates, to show your events on the Radar, and to keep the optional Vaulty calendar | Only when you tap **Import from calendar**, or turn on **Show events on the Radar** or **Show dates in my calendar** |
| Run at startup (Android) | To restore scheduled reminders after a reboot | Automatic |

Scanning and text recognition happen on your device. Images and PDFs only leave it encrypted, as part of your vault (see [Accounts](#accounts)).

Notifications show an item's title and when it is due, for example "Car insurance expires in 7 days". They never show the details stored inside it. Their buttons, **Renewed it** and **Remind me tomorrow** or **next week**, work on your phone: the first opens Vaulty, the others only move the reminder. You can hide notification content on your lock screen in your phone's settings.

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

**Your vault, encrypted.** Your vault is locked with a key made on your phone. Each item is encrypted on your phone with a key of its own, which is itself locked with the vault key, before it's sent to your account. Photos and PDFs are encrypted the same way, and a PDF's file name is encrypted with its item. Our servers hold these sealed copies, with a version number, when each was last changed and whether it was deleted, and nothing they could read. Items are kept in Firestore (Google Cloud, India), photos and PDFs in Cloud Storage for Firebase.

**Your vault key.** Our server keeps the vault key only after locking it with your recovery key, which never leaves your hands. We can't open it, and neither can Google. A copy of the key also goes to your iCloud Keychain on iPhone, or Google's end-to-end encrypted Block Store backup on Android, in your own Apple or Google account.

**Adding a phone.** A new phone asks to be approved. While it waits, our server holds the new phone's public key, the words "An iPhone" or "An Android phone", and the time. When you approve it from a phone that has your vault, that phone leaves the key there, locked so that only the new phone can open it. The request is deleted once it is used.

**If you used Vaulty before accounts,** it asks you to sign in the next time you open it. Your items stay on your phone and are encrypted before they go up to your account. If you're offline, you can open your vault read-only until you can sign in.

**Signing out** sends any last changes to your account, then erases the vault from that phone: items, photos, PDFs and reminders. If something hasn't reached your account yet, Vaulty warns you first. Sign in again and it comes back. A phone that holds one account's vault never hands it to another account: signing in with a different account asks to erase the phone first.

**Deleting your account.** Go to **You → Account → Delete account**. Vaulty asks you to confirm with Apple, Google or your password, then deletes your account and everything our server holds for it: the encrypted items, photos, PDFs and vault key. If you signed in with Apple, Vaulty also tells Apple to stop its sign-in for Vaulty. It also erases your vault from that phone. You can also ask us to delete it without the app: see [Delete your data](/delete-account/).

## Paid plan

Vaulty Plus is optional, and gives your account more room for photos and documents. You buy it from the App Store or Google Play, and that store takes the payment. We never get your name, card or address from it.

- **What the store gets from us:** a code made from your account ID, so that the purchase can be matched to your account. It can't be turned back into your account ID, name or email.
- **What we keep:** which store you used, whether you pay by the month or the year, when you bought it, when it renews or ends, whether you've cancelled, and the store's number for the purchase. We use it only to give your account its room. We don't keep the price.
- **How we check it:** your phone sends us the store's proof of purchase and we check it with Google or against Apple's signature. The stores also tell us when a plan renews, ends or is refunded.

Deleting your account deletes this record, but doesn't cancel the subscription. Cancel it in the store, or it keeps charging you.

## Inviting a friend

If you invite a friend, or sign up with a friend's code, you both get more room.

- **What we keep:** your invite code, which account's code yours used, when, and whether it has counted. We count how many items the new account has saved, never what's in them.
- **What your friend sees:** nothing about you, and you see nothing about them. You're not told who used your code.
- **Sharing:** Vaulty opens your phone's share sheet and you choose where the message goes. We don't see your contacts or who you send it to.

Deleting your account deletes your code and the record of who invited you, and takes your account off the records of friends you invited.

## The website

The website has two parts: these information pages, and **Open your vault**, which opens your vault on a computer, like another phone, after you approve it on your phone.

**Information pages** set no cookies, run no scripts and load nothing from other sites. The website doesn't use Google Analytics.

**Open your vault**

- The page signs in to Firebase Authentication with a temporary anonymous account. It has a random ID and no name, email or password, and it is not linked to your Vaulty account.
- It makes a one-time key pair in the browser and stores a record at our server with the public half and the time. This link record is deleted by a daily clean-up once it's a day old. The QR code shows that public key, the temporary ID and a label such as "Browser on Windows", which the browser reports about its own system.
- When you scan and approve on your phone, your phone adds a record to your account with that label, when you approved it and when it ends, and leaves your vault key in the link record, sealed so that only that browser can open it. We can't open it.
- The browser then reads your sealed items and opens them in the tab. You can add, change and delete items and add photos and PDFs there, as on a phone: the browser seals each change before it sends it, so our server still holds only sealed copies.
- The session ends after an hour, when you sign out on the computer, or when you sign it out from your phone under **You → Account → Open on a computer**. The browser then drops every key and item. It keeps nothing in cookies or local storage. The Firebase library it uses may keep small technical records in the browser's storage, such as when it last ran; they hold nothing from your vault.
- The page loads two things from Google's servers instead of ours: the Firebase library (`www.gstatic.com`), and letters (`fonts.gstatic.com`). It fetches one basic font when it opens, and more only when something on the page needs them, such as an emoji or a word in Hindi or Chinese. Like any web server, Google's then receives your IP address and the details your browser sends, and which fonts were asked for, which can show which scripts your items use. It never receives the text.

From this, our server learns when your vault was opened on the web, the browser's label, and when the session ended. It can see which sealed items, photos and PDFs the browser read or wrote, and their sizes, but not what they say.

**Hosting.** The site is served by Firebase Hosting, a Google service. Like any web server, it receives your IP address and the details your browser sends with each request, so it can deliver the pages and keep the service secure.

## Usage data

Vaulty uses **Google Analytics for Firebase** to show us how the app is used, so we can improve the parts that need it.

**What is sent**

- Which screens you open, and which actions you take: adding, editing, searching, importing, opening a PDF, or tapping a button on a reminder. If you put a reminder off without opening Vaulty, that tap is noted on your phone and sent the next time you open the app, or dropped if usage data is off.
- Which features are on: calendar, app lock, theme, reminders, and the goals you picked when you started.
- Rough numbers, always as a range. "4-10 items" or "1-3 found", never an exact count.
- For an item you add: its category, how it was added, and whether it has a date, a repeat, a photo, a PDF, a person or a tag, or is marked secret. Nothing of what it says.
- For a PDF: whether it could be read and opened, whether it was a scan, and whether it has a password. Never its name or contents.
- For a button on a reminder: which one, and roughly how many days were left. Never which item.
- What Google Analytics adds: phone model, operating system and app version, language, time zone, which store the app came from, when you first opened it, and how long you use it. Google works out your approximate location from your internet address. Vaulty never asks for your location.
- Random IDs for this copy of the app. They aren't your advertising ID, and they aren't linked to your name, email or phone number.

**What is never sent:** titles, notes, details, numbers, dates, names of people or tags, your own name, photos, PDFs, their file names, the text in them, your searches, or your calendar events.

**Your choice**

- If your phone's region or time zone is in the European Union, Iceland, Liechtenstein, Norway, the United Kingdom or Switzerland, Vaulty asks first. Nothing is sent unless you say yes.
- Elsewhere it is on when you start, and the welcome page says so.
- In India, Vaulty will ask first, as in Europe, once the consent rules under India's DPDP Act take effect (13 May 2027). Until then it works as it does elsewhere. This goes by the date, so it applies from 13 May 2027 whichever version of Vaulty you have. If your phone's region or time zone is in India and you haven't chosen yet, nothing more is sent from that day until you say yes, and Vaulty asks you once. If you've already turned it on or off, your choice stays.
- Anywhere, turn it on or off under **You → Share usage data**. Turning it off stops it at once, deletes what hasn't been sent yet and resets the ID your usage is counted under.

We don't use it for advertising, and the advertising features of Google Analytics are turned off. Google processes the data for us and may store it outside your country. See [how Google uses data from apps that use its services](https://policies.google.com/technologies/partner-sites).

## Calendars

- **Import from calendar** reads the events in your calendars for the next year, on your phone, so you can pick which to copy into Vaulty. Nothing you don't pick is kept.
- **Show events on the Radar** lists the next 7 days from your calendars. Vaulty reads them on your phone each time and never saves them.
- **Show dates in my calendar** keeps a calendar called Vaulty with one event per dated item: its title and its day, never the details, numbers, photos or PDFs inside it. Notifications follow the same rule.
  - On Android that calendar belongs to a local account on the phone, so it is never synced anywhere.
  - On iPhone it goes where your new events go. If that is iCloud (or Google, or Exchange), the calendar syncs there like your other calendars, and Vaulty tells you so before turning it on.
  - Turning it off, signing out or deleting your account deletes the calendar and its events. **Delete all memories** removes its events.

## Updates and ratings

- **Android:** update checks and the rating prompt run through the Google Play Store app on your phone.
- **iOS:** about once a day, and when you tap **Check for updates**, Vaulty asks Apple's public App Store lookup (`itunes.apple.com`) for its own listing. The request contains only the app's identifier and your App Store country. Nothing from your vault and no identifier for you is sent, and Apple's reply is used only to offer the update.
- The rating prompt is the system's own. Vaulty shows it rarely, and never sees what you choose.

## Text recognition (ML Kit)

Vaulty reads text from photos, and from PDFs that are scans, with Google ML Kit's on-device text recognition. Your images and the text found in them stay on your phone. ML Kit itself is built to send Google a small amount of diagnostic data, which Google [describes](https://developers.google.com/ml-kit/android-data-disclosure) as follows:

- device information: manufacturer, model, OS version
- app information: package name, app version
- a per-installation identifier. It is not your advertising ID and is not linked to you.
- performance metrics, API configuration, event types and error codes

Google says this data is used "for diagnostics and usage analytics", is encrypted in transit, and is not shared with third parties.

- **Android:** Vaulty removes the part of the library that would send this, so it stays on your phone.
- **iOS:** that part can't be removed, so ML Kit may send this diagnostic data to Google when you use scanning. It contains nothing from your vault.

## Why we use your data

| What | Why | Legal basis (GDPR) | Under the DPDP Act |
|---|---|---|---|
| Account: ID, email, name if shared, sign-in provider | To create your account, sign you in, keep your encrypted vault and answer you | Performing our contract with you (Art. 6(1)(b)) | Your consent, given when you create the account |
| Encrypted vault, photos, PDFs, device approvals, website sessions | To store and sync your vault between your phones and the website | Contract (Art. 6(1)(b)) | Your consent, given when you create the account |
| Your paid plan, if you buy one | To give your account the room you paid for | Contract (Art. 6(1)(b)) | Your consent, given when you buy it |
| Your invitations, if you use them | To give you and your friend more room, once each | Contract (Art. 6(1)(b)) | Your consent, given when you use a code |
| Usage data | To learn which parts of Vaulty get used and improve them | Your consent (Art. 6(1)(a)), asked first in Europe | Your consent, which you can withdraw any time |
| App Check and request logs | To keep the service secure and stop abuse | Our legitimate interest in a secure service (Art. 6(1)(f)) | Part of the service you consent to when you create the account |
| What the law requires us to keep or disclose | To meet legal obligations | Legal obligation (Art. 6(1)(c)) | Compliance with law (Section 7) |

You can withdraw consent at any time, as easily as you gave it: turn off **You → Share usage data**, or delete your account. Withdrawing doesn't affect what was done before. If you don't give the account details, you can't use Vaulty, because the app needs an account.

We don't make decisions about you by automated means that have legal or similarly significant effects.

## Where your data is stored

- Your encrypted vault, photos and PDFs: Firestore and Cloud Storage for Firebase in Google Cloud's Mumbai region (asia-south1), India.
- Your account: Firebase Authentication, which Google runs on its global infrastructure, including in the United States.
- Usage data: Google Analytics, which Google may process outside your country.

When data goes from the EU, the UK or Switzerland to a country without an adequacy decision, Google's data processing terms for Firebase apply, including the European Commission's standard contractual clauses. [TO FILL: confirm against the current Firebase and Google Analytics data processing terms.]

## How long we keep it

| What | How long |
|---|---|
| Account details | Until you delete your account |
| Encrypted items, photos and PDFs | Until you delete them, or your account |
| Your paid plan's record | Until you delete your account |
| Your invite code and who invited you | Until you delete your account |
| Records that a photo or PDF was deleted | 30 days, then cleared automatically |
| Records that an item was deleted (its ID and version number, nothing it said) | Until you delete your account. [TO DECIDE: 30 days, once automatic clean-up of these records is in place.] |
| Device approval requests | Deleted once used |
| Website sessions in your account | 30 days after the session ends, then cleared by the next daily clean-up that runs successfully, or sooner when you delete your account |
| The website's link record | 24 hours, then cleared by the next daily clean-up that runs successfully (usually within 2 days in all) |
| The website's temporary account | We try to delete it when you sign out on the computer. Otherwise 7 days after it was last used, then cleared by the next daily clean-up that runs successfully |
| Usage data | Event details 2 months, data about the random ID 14 months after it was last seen (Google Analytics settings) |

When you delete your account, everything our server holds for it is deleted straight away, and a daily job clears anything a cut-off deletion left behind. Google may take a limited time to remove deleted data from its own systems and backups.

## Security, and if something goes wrong

Your vault is encrypted on your phone with keys we never have, data is encrypted in transit, and access to our Firebase project is limited to the people who run Vaulty. If a breach affects your personal data, we'll tell you without delay what happened, what it may mean for you and what you can do, and report it to the authorities the law requires, including India's Data Protection Board and, where the GDPR applies, the relevant supervisory authority within 72 hours.

## Your rights

Wherever you live, you can ask us to:

- **See your data**: a summary of what we hold about you and how we use it, and who we've shared it with.
- **Correct it**: fix or complete details that are wrong. You can change most of them in the app.
- **Delete it**: see [Delete your data](/delete-account/).
- **Export it**: we can't read the copy of your vault on our servers, so we can't export it for you; we can send you your account details.
- **Withdraw consent**: for usage data, under **You → Share usage data**.
- **Object or restrict** how we use your data, where the GDPR gives you that right.
- **Nominate someone** to act for you if you die or can't act yourself (DPDP Act, Section 14).

Write to [TO FILL: contact email] from the email address on your account. We may ask you to confirm it's you. We reply within one month, and tell you if we need longer.

**Complaints.** Tell us first, and we'll try to put it right. In India, if you're not satisfied with our answer, you can complain to the Data Protection Board of India. In the EU, the UK or Switzerland, you can complain to your local data protection authority at any time.

## Who we share it with

- We do not sell or rent data. We share it only with Google, which runs Firebase Authentication, Firestore, Cloud Storage, Cloud Functions, App Check, Firebase Hosting and Google Analytics for us, under its data processing terms. Apple and Google also handle your sign-in if you choose them, and your payment if you buy Vaulty Plus.
- We disclose data to authorities only when the law requires it, and the encrypted vault stays unreadable to us and to them.
- We do not use advertising, cross-app tracking or crash-reporting services.
- We do not combine data with other apps or websites, or try to find out who you are.

## Children

Vaulty is for adults. You must be 18 or older to use it. We don't knowingly hold data about anyone younger; if you think we do, write to us and we'll delete it.

[TO DECIDE: the store listings say 13+. India's DPDP Act needs a parent's verifiable consent for anyone under 18, which Vaulty can't collect, so this draft says 18+. Match the store ratings to whichever you choose.]

## Deleting your data

- Delete an item: open it, then choose **More → Delete**. After an 8-second undo window it is permanently removed, along with its photos and PDFs.
- Delete every memory but keep your account: go to **You → Delete all memories**. Every memory, photo, PDF, person and group is deleted on this phone, on your other phones and from your account. Your account, recovery key and settings stay.
- Remove your vault from one phone only: **You → Account → Sign out**. Your account keeps its encrypted copy.
- Delete your account and its encrypted copy: **You → Account → Delete account** (see [Accounts](#accounts)).
- Uninstalling the app deletes the vault on that phone. On iOS the system can keep the orphaned key in the Keychain; Vaulty wipes it the next time it is installed, and without the deleted database it unlocks nothing.

We can't read the encrypted copy of your vault, so we can't export it for you. Deleting your account deletes it from our servers. To ask instead, follow [Delete your data](/delete-account/).

Usage data can't be traced to you by name. To stop it and reset the ID it's counted under, turn off **You → Share usage data**. Google Analytics deletes the details of what was done after 2 months, and what it keeps about the ID 14 months after it was last seen. Totals that aren't tied to any ID, such as how many people opened a screen, are kept longer.

## Changes

If this policy changes, we'll update the date above and describe the change in the release notes, and tell you in the app before a change that affects how your data is used. Where a change needs your consent, we'll ask for it. Vaulty will never collect what's in your vault in a form anyone but you can read.

## Contact and complaints

[TO FILL: legal name], [TO FILL: registered address]

- Email: [TO FILL: contact email]
- Grievance officer (India): [TO FILL: name, email]
- EU representative: [TO FILL, if needed]

You can ask for this policy in any of the languages in the Eighth Schedule of India's Constitution. [TO DECIDE: how you'll provide translations on request.]
