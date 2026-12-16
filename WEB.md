# Vaulty on the web (view only)

A website that shows someone's vault on a computer, read-only, for 15 minutes at a time. The site shows a QR code;
they scan it on a phone that has the vault (You → Account → Open on a computer) and approve. The phone hands the
browser the keys to the items it can show, sealed so only that browser can open them, and the browser decrypts the
items itself. The server never sees a key or an item. The protocol is flow 6 in [KEYS.md](KEYS.md), with the
reviewer questions it raises.

**Off by default**, behind the same switch as accounts. Nothing is deployed.

## Build and run

The website is its own entry point, so the phone app's code for the database, camera and notifications never runs
in a browser:

```bash
flutter build web -t lib/web/main_web.dart --dart-define=ACCOUNTS=true
flutter run -d chrome -t lib/web/main_web.dart --dart-define=ACCOUNTS=true
```

Until the Firebase web app exists (below), the site says "This site isn't set up yet".

## How it works

- **Browser**: signs in anonymously (kept in memory only, nothing in local storage), makes a throwaway X25519 key
  pair, posts the public half to `webLinks/{its uid}` and shows `vaultyweb1:<uid>:<public key>:<label>` as a QR
  code. A new code replaces it every 4½ minutes; the phone can answer a code for 5.
- **Phone**: reads the public key from the camera (not from the server), backs up first, opens the item key of each
  live item and seals them, with the account, the link and the end time, to the browser. In one write it adds
  `vaults/{uid}/webSessions/{link}` and the answer.
- **Browser**: opens the answer, reads the items while the session record exists and hasn't expired, and drops every
  key and decrypted item when the session ends, the phone signs it out or the person signs out. Items saved after
  the approval stay hidden until the next one; edits to approved items show on Refresh.
- **Rules** ([firestore.rules](firestore.rules)): only the owner's phone can approve, once, for up to an hour; the
  browser can read items only while its session record is open, and can't write anything in the vault.

Code: [web_access.dart](lib/services/web_access.dart) (protocol and the phone's side),
[web_sessions_screen.dart](lib/screens/web_sessions_screen.dart), [lib/web/](lib/web/) (the site). Tests:
[web_access_test.dart](test/web_access_test.dart) and [test_rules/](test_rules/) (rules on the emulator).

## Still to do before it can ship

1. **Register a web app** in Firebase (project settings) and put its `apiKey` and `appId` into
   [firebase_web.dart](lib/web/firebase_web.dart). Restrict the API key to the site's domain.
2. **Turn on Anonymous sign-in** in Firebase Authentication, and add the site's domain to the authorized domains.
3. **Choose where the site is hosted** and its domain (Firebase Hosting or elsewhere). Whatever serves the site's
   code can read every vault opened there, so this choice is part of the key review: a strict Content Security
   Policy, no third-party scripts, and how releases are signed off.
4. **Publish the updated [firestore.rules](firestore.rules)** (the web section).
5. **Clean-up**: a TTL policy on `webLinks.expires` and `webSessions.expires`, and removing old anonymous users
   (Identity Platform's automatic clean-up, or a scheduled function).
6. **App Check for web** (reCAPTCHA Enterprise), so only the real site can create links.
7. **Key design review** of flow 6, with the reviewer questions in KEYS.md.
8. Privacy policy: the server learns when a vault was opened on the web, the browser's label and how many items it
   could show.
