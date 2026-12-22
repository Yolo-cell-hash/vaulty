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
| [#78](https://github.com/Yolo-cell-hash/vaulty/issues/78) | Import from calendar: the Import button fills the whole screen and hides the list of dates | UI | high | Open | Round 15, Android + iOS |
| [#79](https://github.com/Yolo-cell-hash/vaulty/issues/79) | iPhone calendar sync: a double tap, or on and off quickly, leaves a Vaulty calendar the app forgets. Its titles and dates stay after turning sync off or signing out, and import brings them back as duplicates | functional | high | Open | Round 15, iOS |
| [#80](https://github.com/Yolo-cell-hash/vaulty/issues/80) | Prices with thousands separators are saved wrong (₹2,500 becomes ₹2,50; ₹1,00,000 becomes ₹1,00) | functional | high | Open | Round 15, Android |
| [#81](https://github.com/Yolo-cell-hash/vaulty/issues/81) | Card numbers and some lock codes aren't recognised as private, so they show in titles and notes; Aadhaar numbers are labelled Phone | functional | high | Open | Round 15, Android |
| [#82](https://github.com/Yolo-cell-hash/vaulty/issues/82) | Onboarding: a double tap on Turn on reminders skips the account step | functional | medium | Open | Round 15, Android |
| [#83](https://github.com/Yolo-cell-hash/vaulty/issues/83) | Quick capture misses weekdays ("next Tuesday") and some dates ("renews 5th"), and says appointments expire | functional | medium | Open | Round 15, Android + iOS |
| [#84](https://github.com/Yolo-cell-hash/vaulty/issues/84) | Emoji cut in half ("�") at the end of long group names and titles | UI | low | Open | Round 15, Android + iOS |
| [#85](https://github.com/Yolo-cell-hash/vaulty/issues/85) | Recovery key screen: the Close button does nothing | UI | low | Open | Round 15, Android |
| [#86](https://github.com/Yolo-cell-hash/vaulty/issues/86) | Search: "wifi" doesn't find "Wi-Fi" | functional | low | Open | Round 15, Android |
| [#87](https://github.com/Yolo-cell-hash/vaulty/issues/87) | Templates save their blank details, shown as dots on private items | functional | low | Open | Round 15, iOS |
| [#88](https://github.com/Yolo-cell-hash/vaulty/issues/88) | People & tags: people's photos are squashed into ovals | UI | low | Open | Round 15, iOS |
| [#89](https://github.com/Yolo-cell-hash/vaulty/issues/89) | Small UI, wording and accessibility fixes (list in the issue) | UI | low | Open | Round 15, Android + iOS |
| [#92](https://github.com/Yolo-cell-hash/vaulty/issues/92) | Turning on App lock asks twice, and the app doesn't lock while a prompt is unanswered | functional | medium | Open | Testing renew-by dates, iOS |

Fixed:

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
- Mandatory sign-in on a device: offline read-only mode, the unsynced-changes
  warning at sign-out, and signing in as a second account over another's vault.
  Unit tests cover all three; the device round (6) didn't cut the network.
- Mandatory sign-in on the Android emulator (round 6 ran on iPhone only).
