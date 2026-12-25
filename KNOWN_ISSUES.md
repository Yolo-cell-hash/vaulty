# Known issues

Problems found in testing that aren't fixed yet. Each one has a GitHub issue
labelled `known-issue`; keep the two in step. Close the issue and remove the row
in the pull request that fixes it.

Nature: UI, functional, backend, cloud, config, CI. Severity: critical, high,
medium, low.

| ID | Issue | Nature | Severity | Status | Found in |
|----|-------|--------|----------|--------|----------|
| [#25](https://github.com/Yolo-cell-hash/vaulty/issues/25) | Google sign-in hidden on iPhone until the iOS client ID is set | config | medium | Open | Round 1, iOS |
| [#31](https://github.com/Yolo-cell-hash/vaulty/issues/31) | Accounts not yet checked on real phones (Google, Block Store, email links, Apple delete on Android) | functional | medium | Open | Round 1 |
| [#45](https://github.com/Yolo-cell-hash/vaulty/issues/45) | Website: no `script-src` in the CSP yet. FlutterFire writes inline loader scripts, so a strict policy breaks the vault page; needs nonces or a loader without inline scripts. Analytics' script is skipped. | config | low | Open | Round 2, web |
| [#103](https://github.com/Yolo-cell-hash/vaulty/issues/103) | Small website fixes from Round 16 (list in the issue) | UI | low | Open | Round 16, web |
| [#111](https://github.com/Yolo-cell-hash/vaulty/issues/111) | The app's own example loses its passport number | functional | low | Open | Round 16, Android |
| [#113](https://github.com/Yolo-cell-hash/vaulty/issues/113) | Small Android fixes from Round 16 (list in the issue) | UI | low | Open | Round 16, Android |
| [#121](https://github.com/Yolo-cell-hash/vaulty/issues/121) | Website vault: the page goes blank if a save finishes while the Add window is closing | functional | low | Open | Review of #115, web |
| [#122](https://github.com/Yolo-cell-hash/vaulty/issues/122) | After a time zone change, a reminder update that failed isn't tried again that day | functional | low | Open | Review of #115, app |
| [#123](https://github.com/Yolo-cell-hash/vaulty/issues/123) | If the phone's protected copy fails, a secret is copied without protection | functional | low | Open | Review of #115, app |
| [#124](https://github.com/Yolo-cell-hash/vaulty/issues/124) | Website vault: signing out during a save can leave that item's key in memory | functional | low | Open | Review of #115, web |
| [#125](https://github.com/Yolo-cell-hash/vaulty/issues/125) | Website vault: "Saved" doesn't say when the rest of the page may be out of date | functional | low | Open | Review of #115, web |
| [#126](https://github.com/Yolo-cell-hash/vaulty/issues/126) | The photo clean-up at launch could delete a photo that was just picked | functional | low | Open | Review of #115, app |
| [#127](https://github.com/Yolo-cell-hash/vaulty/issues/127) | Android: a message's icon keeps its old colour when the theme changes while it's showing | UI | low | Open | Review of #115, Android |
| [#132](https://github.com/Yolo-cell-hash/vaulty/issues/132) | The iPhone camera and photo permission texts say "Photos never leave your device", untrue since photos sync | config | medium | Open | PDFs and reminder buttons, iOS |
| [#133](https://github.com/Yolo-cell-hash/vaulty/issues/133) | An item's page that was already open still says "No upcoming reminders" after "Remind me tomorrow". The reminder itself comes | UI | low | Open | Main fc85ae0, iOS |
| [#134](https://github.com/Yolo-cell-hash/vaulty/issues/134) | Android 12: after copying a secret, the keyboard shows it in plain text on its suggestion bar until it is cleared 2 minutes later. Dots only work from Android 13 | UI | low | Open | Main 2d375de, Android 12 |
| [#135](https://github.com/Yolo-cell-hash/vaulty/issues/135) | Usage data counts the vault page once too often when a reminder opens Vaulty from closed | functional | low | Open | PDFs and reminder buttons, iOS |
| [#136](https://github.com/Yolo-cell-hash/vaulty/issues/136) | The eye button is read out as "dimmed" by VoiceOver, though it works | UI | low | Open | PDFs and reminder buttons, iOS |
| [#140](https://github.com/Yolo-cell-hash/vaulty/issues/140) | After signing in on another phone, Vaulty never asks to send notifications, so its reminders stay silent. Saving Default reminders asks | functional | high | Open | Renew-by dates and sharing, Android |
| [#141](https://github.com/Yolo-cell-hash/vaulty/issues/141) | A date read from a photo can lose its year when a zero is read as the letter O ("31 Aug 2O29" became 2027) | functional | medium | Open | Renew-by dates and sharing, Android |
| [#142](https://github.com/Yolo-cell-hash/vaulty/issues/142) | Android: "It opens with your keychain" on the Welcome back page | UI | low | Open | Renew-by dates and sharing, Android |

Fixed:

- The code page for approving a new phone could be left by going back, which opened the app with the vault still locked
  (high): the app now stays on it until the phone is approved, the recovery key is typed, or you sign out. Signing up
  with an account that already has a vault now says so instead of showing the steps that make a new one.
- [#112](https://github.com/Yolo-cell-hash/vaulty/issues/112) Debug builds: unlocking with the recovery key did nothing (low).
- [#129](https://github.com/Yolo-cell-hash/vaulty/issues/129) iPhone: the side button left the open page readable in the app switcher with App lock on (medium): iOS now covers it itself.
- Medium, "Type it" losing or blocking what was typed: [#118](https://github.com/Yolo-cell-hash/vaulty/issues/118) kept text deleted by another "Type it",
  [#119](https://github.com/Yolo-cell-hash/vaulty/issues/119) text lost after "Edit details" and
  [#120](https://github.com/Yolo-cell-hash/vaulty/issues/120) a failed save leaving Save spinning, with no way to close.
- Low, from Round 15: [#84](https://github.com/Yolo-cell-hash/vaulty/issues/84) emoji cut in half,
  [#85](https://github.com/Yolo-cell-hash/vaulty/issues/85) the recovery key's dead Close button,
  [#86](https://github.com/Yolo-cell-hash/vaulty/issues/86) "wifi" not finding "Wi-Fi",
  [#87](https://github.com/Yolo-cell-hash/vaulty/issues/87) blank template details,
  [#88](https://github.com/Yolo-cell-hash/vaulty/issues/88) oval photos in People & tags and
  [#89](https://github.com/Yolo-cell-hash/vaulty/issues/89) small wording, layout and accessibility fixes.
- Medium, from Round 16: on the website, [#100](https://github.com/Yolo-cell-hash/vaulty/issues/100) a failed reload signing the computer out,
  [#101](https://github.com/Yolo-cell-hash/vaulty/issues/101) unsaved changes lost without asking and
  [#102](https://github.com/Yolo-cell-hash/vaulty/issues/102) the home page contradicting the privacy policy. In the app,
  [#105](https://github.com/Yolo-cell-hash/vaulty/issues/105) old countdowns on a later day,
  [#106](https://github.com/Yolo-cell-hash/vaulty/issues/106) readable copies of picked photos left on the phone,
  [#107](https://github.com/Yolo-cell-hash/vaulty/issues/107) reminders keeping the old time zone,
  [#108](https://github.com/Yolo-cell-hash/vaulty/issues/108) copied secrets shown in the clear,
  [#109](https://github.com/Yolo-cell-hash/vaulty/issues/109) "Type it" losing what was typed and
  [#110](https://github.com/Yolo-cell-hash/vaulty/issues/110) the dark theme's unreadable "Undo".
- High, from Round 16: [#104](https://github.com/Yolo-cell-hash/vaulty/issues/104) opening the app or saving cancelled
  reminders that were due but not shown yet, and cleared the ones still showing.
- [#92](https://github.com/Yolo-cell-hash/vaulty/issues/92) Turning on App lock asked twice, and the vault stayed open while a prompt was unanswered (medium): it's asked once, and always locks after 20 seconds away.
- Medium, from Round 15: [#82](https://github.com/Yolo-cell-hash/vaulty/issues/82) a double tap in onboarding skipping a step and
  [#83](https://github.com/Yolo-cell-hash/vaulty/issues/83) dates and times quick capture missed, and appointments that "expire".
- High, from Round 15: [#78](https://github.com/Yolo-cell-hash/vaulty/issues/78) the Import button covering the dates,
  [#79](https://github.com/Yolo-cell-hash/vaulty/issues/79) calendars left behind by iPhone calendar sync,
  [#80](https://github.com/Yolo-cell-hash/vaulty/issues/80) prices with thousands separators and
  [#81](https://github.com/Yolo-cell-hash/vaulty/issues/81) card numbers and lock codes that weren't private.
- [#37](https://github.com/Yolo-cell-hash/vaulty/issues/37) Passwords and other secrets ended up in item titles, shown unmasked on cards (high): the parser keeps them in the masked details.
- [#23](https://github.com/Yolo-cell-hash/vaulty/issues/23) Approve this phone hung on "Asking…" in debug builds (high).
- [#35](https://github.com/Yolo-cell-hash/vaulty/issues/35) Debug builds: saves and deletes could skip sync (medium), fixed by #36.
- A delete made just before a manual backup reached other phones late (low), fixed by #49.
- [#50](https://github.com/Yolo-cell-hash/vaulty/issues/50) iPhone photos showed as blank placeholders after an app update (high): photos are now stored and found by file name.
- [#66](https://github.com/Yolo-cell-hash/vaulty/issues/66) Renaming or removing a person only changed the phone it was done on (medium): the memories that mention them now sync.
- [#26](https://github.com/Yolo-cell-hash/vaulty/issues/26) Approve a new phone and New recovery key failed silently on a locked phone (medium): hidden until the vault is unlocked.
- [#44](https://github.com/Yolo-cell-hash/vaulty/issues/44) Website: blank page on first visit (medium): a loader shows while it downloads.
- [#46](https://github.com/Yolo-cell-hash/vaulty/issues/46) Website: screen readers saw nothing until "Enable accessibility" was pressed (medium).
- [#27](https://github.com/Yolo-cell-hash/vaulty/issues/27) Signing out without a keychain copy didn't warn that the recovery key is needed (medium): the sign-out dialog now says so.
- [#42](https://github.com/Yolo-cell-hash/vaulty/issues/42) Privacy copy said nothing leaves the phone while the vault syncs (medium): accounts are required now, and the copy says the vault is encrypted on the phone before it syncs.
- The lock screen let taps through to the vault underneath and showed it to screen readers (found in review of #34, fixed there).
- Low, fixed together: [#28](https://github.com/Yolo-cell-hash/vaulty/issues/28) lowercased device names,
  [#29](https://github.com/Yolo-cell-hash/vaulty/issues/29) autocorrected names,
  [#30](https://github.com/Yolo-cell-hash/vaulty/issues/30) CI running twice,
  [#38](https://github.com/Yolo-cell-hash/vaulty/issues/38) parser mistakes,
  [#39](https://github.com/Yolo-cell-hash/vaulty/issues/39) the "All" count,
  [#40](https://github.com/Yolo-cell-hash/vaulty/issues/40) two masks,
  [#41](https://github.com/Yolo-cell-hash/vaulty/issues/41) the old icon in onboarding,
  [#43](https://github.com/Yolo-cell-hash/vaulty/issues/43) screen reader grouping and plurals,
  [#47](https://github.com/Yolo-cell-hash/vaulty/issues/47) the website's date format,
  [#48](https://github.com/Yolo-cell-hash/vaulty/issues/48) the theme default,
  [#55](https://github.com/Yolo-cell-hash/vaulty/issues/55) the last account's name after sign-out,
  [#61](https://github.com/Yolo-cell-hash/vaulty/issues/61) "Encrypted on this phone" on items from elsewhere,
  [#67](https://github.com/Yolo-cell-hash/vaulty/issues/67) the greeting ignoring the group filter and
  [#68](https://github.com/Yolo-cell-hash/vaulty/issues/68) the Photo shortcut's title and the silent merge on rename.

## Not tested yet

- Scanning the website's QR code with a real camera. The approval itself was
  tested on an emulator by pasting the code.
- Accounts and sync on real phones (#31).
- Remove a lost device (#20, draft): needs Cloud Functions on the Blaze plan.
- Google sign-in, photos taken with the camera and a release build on Android.
  Round 16 ran a debug build on the Android emulator against local servers. It
  covered email sign-in, offline read-only mode, the unsynced-changes warning at
  sign-out, a second account over another's vault, and reminder buttons.
- PDFs and reminder buttons on real phones and in a release build. Round 16 used
  an older PDF library than the app's. On iPhone also picking a PDF with Apple's
  own file picker, which stays blank for Vaulty on a simulator; the picker was
  replaced for the test.
- #105 (countdowns on a later day) on an iPhone or simulator, and #104, #106, #108,
  #109 and #110 on a real iPhone: those five passed on the iPhone 16 simulator on 24
  December. On a real iPhone, look at the copied recovery key above all: it should
  not reach the person's other Apple devices.
- Changing time zone with Vaulty closed on iPhone (#107): the reminders keep the old
  zone's hour until it's next opened, because iOS doesn't wake apps for it.
