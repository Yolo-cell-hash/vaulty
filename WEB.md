# Vaulty on the web (view only)

A website that shows someone's vault on a computer, read-only, for 15 minutes at a time. The site shows a QR code;
they scan it on a phone that has the vault (You → Account → Open on a computer) and approve. The phone hands the
browser the keys to the items it can show, sealed so only that browser can open them, and the browser decrypts the
items itself. The server never sees a key or an item. The protocol is flow 6 in [KEYS.md](KEYS.md), with the
reviewer questions it raises.

**Off by default** in the phone app, behind the same switch as accounts. The deployed site is built with it on.

## Build and run

The website is its own entry point, so the phone app's code for the database, camera and notifications never runs
in a browser. The web app's values come in at build time:

```bash
flutter run -d chrome -t lib/web/main_web.dart --dart-define=ACCOUNTS=true \
  --dart-define=FIREBASE_WEB_API_KEY=<apiKey> --dart-define=FIREBASE_WEB_APP_ID=<appId>
```

Without them the site says "This site isn't set up yet". Add `--dart-define=RECAPTCHA_SITE_KEY=<key>` to turn on
App Check for the site.

## Hosting

The site is on Firebase Hosting in project `vaulty-e33af`, at https://vaulty-e33af.web.app once it's set up.
[firebase.json](firebase.json) serves `build/web` with headers that stop other sites framing it.
[firebase-hosting-merge.yml](.github/workflows/firebase-hosting-merge.yml) builds the site and deploys it on each push
to main, and can be run by hand from the Actions tab. It deploys the site only, never the Firestore rules.
It signs in to Google without a key (Workload Identity Federation), so there's no deploy secret in GitHub: Google trusts
GitHub's token only from this repository (ID `1383327220`) on main, and lets it act as the `github-web-deploy` service
account, which has Firebase Hosting Admin and Service Usage Consumer and nothing else. The budgetify.dev organization
blocks service account keys, which is why `firebase init hosting:github` can't be used.

One-time setup, signed in to Firebase as the account that owns the project:

1. **Register the web app**: Firebase console → Project settings → Your apps → Add app → Web, named "Vaulty web".
   Leave the Hosting box unticked.
2. **Give the workflow the web app's values**: in GitHub, vaulty → Settings → Secrets and variables → Actions →
   Variables, add `FIREBASE_WEB_API_KEY` and `FIREBASE_WEB_APP_ID` from the config the console shows. They aren't
   secret, so they go under Variables.
3. **Turn on Anonymous sign-in**: Authentication → Sign-in method → Add new provider → Anonymous. The site's domains
   (`vaulty-e33af.web.app`, `vaulty-e33af.firebaseapp.com`) are authorized already.
4. **Publish the rules**: from a checkout of main, `firebase deploy --only firestore:rules`. This also publishes the
   items rules. Until then the site can't make a code.
5. **Let GitHub deploy without a key**, in the Google Cloud console for vaulty-e33af (done once, December 2026):
   - APIs and services: enable the IAM Service Account Credentials API and the Security Token Service API.
   - Service accounts: create `github-web-deploy` with the roles Firebase Hosting Admin and Service Usage Consumer.
   - Workload Identity Federation: create the pool `github-actions` with an OpenID Connect provider `github`, issuer
     `https://token.actions.githubusercontent.com`, default audience, mappings `google.subject = assertion.sub`,
     `attribute.repository_id = assertion.repository_id`, `attribute.repository = assertion.repository`, and the
     condition `assertion.repository_id == '1383327220' && assertion.ref == 'refs/heads/main'`.
   - In the pool, Grant access → service account impersonation → `github-web-deploy`, principals with
     `repository_id` = `1383327220`.

   The workflow names the provider and the service account; neither is secret.
6. **Deploy**: Actions → Deploy website → Run workflow, or push to main.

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

1. **Test it on real phones and in browsers.** It was merged untested.
2. **Restrict the API key** to the site's domains in Google Cloud → APIs & Services → Credentials.
3. **App Check for web** before App Check is enforced (APP_CHECK.md): register the web app with reCAPTCHA
   Enterprise in Firebase → App Check, and add its site key as the `RECAPTCHA_SITE_KEY` variable. Once Firestore
   enforcement is on, a site without it stops working.
4. **A full Content Security Policy.** Whatever serves the site's code can read every vault opened there, so this is
   part of the key review: no third-party scripts, and how releases are signed off.
5. **Clean-up**: a TTL policy on `webLinks.expires` and `webSessions.expires`, and removing old anonymous users
   (Identity Platform's automatic clean-up, or a scheduled function).
6. **Key design review** of flow 6, with the reviewer questions in KEYS.md.
7. Privacy policy: the server learns when a vault was opened on the web, the browser's label and how many items it
   could show.
