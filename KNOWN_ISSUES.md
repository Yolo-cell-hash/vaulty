# Known issues

Problems found in testing that aren't fixed yet. Each one has a GitHub issue
labelled `known-issue`; keep the two in step. Close the issue and remove the row
in the pull request that fixes it.

Nature: UI, functional, backend, cloud, config, CI. Severity: critical, high,
medium, low.

| ID | Issue | Nature | Severity | Status | Found in |
|----|-------|--------|----------|--------|----------|
| [#37](https://github.com/Yolo-cell-hash/vaulty/issues/37) | Secret values end up in the title and show on cards ("Wifi password at home is Sunflower-42") | functional | high | Open | Round 2, Android |
| [#25](https://github.com/Yolo-cell-hash/vaulty/issues/25) | Google sign-in hidden on iPhone until the iOS client ID is set | config | medium | Open | Round 1, iOS |
| [#31](https://github.com/Yolo-cell-hash/vaulty/issues/31) | Accounts not yet checked on real phones (Google, Block Store, email links, Apple delete on Android) | functional | medium | Open | Round 1 |
| [#55](https://github.com/Yolo-cell-hash/vaulty/issues/55) | Signing out keeps this phone's name and preferences, so the next account sees them | functional | low | Open | Round 6, iOS |
| [#28](https://github.com/Yolo-cell-hash/vaulty/issues/28) | Approve dialogs lowercase the device or browser name | UI | low | Open | Rounds 1–2 |
| [#29](https://github.com/Yolo-cell-hash/vaulty/issues/29) | Name fields let the keyboard autocorrect people's names | UI | low | Open | Round 1 |
| [#30](https://github.com/Yolo-cell-hash/vaulty/issues/30) | CI runs twice on every pull request | CI | low | Open | Round 1 |
| [#38](https://github.com/Yolo-cell-hash/vaulty/issues/38) | Parser mistakes: price in the title, locker code as a subscription, "Occasion" vs "Other" | functional | low | Open | Rounds 1–2 |
| [#39](https://github.com/Yolo-cell-hash/vaulty/issues/39) | Memory bank "All" count leaves out dated items | UI | low | Open | Rounds 1–2 |
| [#40](https://github.com/Yolo-cell-hash/vaulty/issues/40) | Two different masks for hidden text ("...." vs "• • • •") | UI | low | Open | Round 2, with #34 |
| [#41](https://github.com/Yolo-cell-hash/vaulty/issues/41) | Onboarding's sample notification shows the old serif "v" icon | UI | low | Open | Round 2, with #34 |
| [#43](https://github.com/Yolo-cell-hash/vaulty/issues/43) | Accessibility: buttons merged into their row's label; "1 memories"; countdown read as "35, 238 days to go" | UI, a11y | low | Open | Rounds 2–3, Android |
| [#45](https://github.com/Yolo-cell-hash/vaulty/issues/45) | Website loads Google Sign-In and Analytics scripts it doesn't need; CSP has no script-src | config | low | Open | Round 2, web |
| [#47](https://github.com/Yolo-cell-hash/vaulty/issues/47) | Website: US date format; live site needs a redeploy after #34 | UI | low | Open | Round 2, web |
| [#48](https://github.com/Yolo-cell-hash/vaulty/issues/48) | Theme defaults to Light instead of following the system | UI | low | Open | Round 2, iOS |

Fixed:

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

## Not tested yet

- Scanning the website's QR code with a real camera. The approval itself was
  tested on an emulator by pasting the code.
- Accounts and sync on real phones (#31).
- Remove a lost device (#20, draft): needs Cloud Functions on the Blaze plan.
- Mandatory sign-in on a device: offline read-only mode, the unsynced-changes
  warning at sign-out, and signing in as a second account over another's vault.
  Unit tests cover all three; the device round (6) didn't cut the network.
- Mandatory sign-in on the Android emulator (round 6 ran on iPhone only).
