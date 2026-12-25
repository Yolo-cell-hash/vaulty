# Vaulty on the web

The website has two parts:

| Address | What | Made from |
|---|---|---|
| `/` | Landing page | [site/pages/home.html](site/pages/home.html) |
| `/about/` | Who we are, how Vaulty keeps a vault private | [site/pages/about.html](site/pages/about.html) |
| `/privacy/` | Privacy policy (DPDP Act and GDPR) | [PRIVACY.md](PRIVACY.md) |
| `/terms/` | Terms of use | [TERMS.md](TERMS.md) |
| `/delete-account/` | How to delete an account and its data, in the app or by asking. Give this address to Google Play and App Store Connect. | [DATA_DELETION.md](DATA_DELETION.md) |
| `/open/` | Your vault on a computer (below) | [lib/web/](lib/web/) |

The pages are built by [tool/build_site.dart](tool/build_site.dart) from the Markdown files, so the repo and the site
say the same thing. They run no scripts, set no cookies and load nothing from other sites (their own Content Security
Policy says so). They're drawn like the app ([DESIGN.md](DESIGN.md)): one stylesheet,
[site/assets/site.css](site/assets/site.css), copies the light and dark tokens from `lib/theme/app_theme.dart` and the
glass, hero and backdrop recipes from `lib/widgets/glass.dart`, the header is a frosted capsule like the tab bar, and
pages place Vaulty Glyphs as `{{g:name}}`, drawn as inline SVG from the same coordinates by
[tool/site_glyphs.dart](tool/site_glyphs.dart). The landing page shows an example home screen built from those pieces.
When you change a token or a glyph in the app, change it there too. **The policies are drafts:** each shows a banner saying it needs a lawyer's review, and every
`[TO FILL: ...]` or `[TO DECIDE: ...]` is highlighted on the page. `dart run tool/build_site.dart` lists how many are
left on each page. [test/site_test.dart](test/site_test.dart) checks the links, the banner and that the privacy
policy keeps the sections a DPDP and GDPR notice needs.

To see the pages locally:

```bash
dart run tool/build_site.dart --out build/site
python3 -m http.server -d build/site 8000   # then open http://localhost:8000
```

## Your vault on a computer

A website that opens someone's vault on a computer and works like another phone, for up to an hour at a time: they can
view, add, change and delete items, and add photos and PDFs, which can also be dropped on the page or pasted. The site
shows a QR code; they scan it on a phone that has the vault (You → Account → Open on a computer) and approve. The phone
hands the browser the vault key, sealed so only that browser can open it, and the browser encrypts and decrypts
everything itself, the way a phone does. The server never sees a key or an item. The browser shows on the phone under
Open on a computer, where Sign out cuts it off at once. The protocol is flow 6 in [KEYS.md](KEYS.md), with the reviewer
questions it raises.

Signing a browser out stops it reading or writing anything, but doesn't change the vault key; that waits for removing
a lost device. Photos and PDFs added in the browser go up as picked (up to 25 MB each, PDF, JPG, PNG, WebP or GIF), without the
phone's resizing.

**Off by default** in the phone app, behind the same switch as accounts. The deployed site is built with it on.

## Build and run

The website is its own entry point, so the phone app's code for the database, camera and notifications never runs
in a browser. The web app's values come in at build time:

```bash
flutter run -d chrome -t lib/web/main_web.dart --dart-define=ACCOUNTS=true \
  --dart-define=FIREBASE_WEB_API_KEY=<apiKey> --dart-define=FIREBASE_WEB_APP_ID=<appId>
```

The deployed site serves it under `/open/`, built with `--base-href /open/ --output build/site/open`.

Without them the site says "This site isn't set up yet". Add `--dart-define=RECAPTCHA_SITE_KEY=<key>` to turn on
App Check for the site.

## Hosting

The site is on Firebase Hosting in project `vaulty-e33af`, at https://vaulty-e33af.web.app once it's set up.
[firebase.json](firebase.json) serves `build/site` (the pages at the root, the vault under `/open/`) with headers that stop other sites framing it.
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
4. **Publish the rules**: from a checkout of main, `firebase deploy --only firestore:rules,storage`. This also
   publishes the items and photo rules. Until then the site can't make a code, and a browser can't add photos.
   Storage asks once to let its rules read Firestore; say yes.
   Then let the site download sealed photos from the bucket (browsers need CORS for that):
   `gcloud storage buckets update gs://vaulty-e33af.firebasestorage.app --cors-file=storage-cors.json`.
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
- **Phone**: reads the public key from the camera (not from the server) and seals the vault key, with the account,
  the link and the end time, to the browser. In one write it adds `vaults/{uid}/webSessions/{link}` and the answer.
- **Browser**: opens the answer and then works like another phone while the session record exists and hasn't
  expired: it reads and opens items, saves edits as the next version, adds items with new item keys, deletes with a
  tombstone, and seals photos before uploading them. A change a phone made meanwhile is never overwritten; the page
  says so and reads again. It drops the vault key and every decrypted item when the session ends, the phone signs it
  out or the person signs out, and closes whatever was open over the page, such as a photo or PDF. While an item's
  details are hidden, its photos and PDFs are covered too, and not downloaded. Phones pick up its changes like any
  other device's.
- **Rules** ([firestore.rules](firestore.rules), [storage.rules](storage.rules)): only the owner's phone can approve,
  once, for up to an hour; while its session record is open the browser can read and write items with the same
  checks as a phone, and fetch and add photos, but it can't remove an item document, list or delete photos, or
  stretch its session.

Code: [web_access.dart](lib/services/web_access.dart) (protocol and the phone's side),
[web_sessions_screen.dart](lib/screens/web_sessions_screen.dart), [lib/web/](lib/web/) (the site). Tests:
[web_access_test.dart](test/web_access_test.dart), [test_rules/](test_rules/) and [rules_test/](rules_test/)
(Firestore and Storage rules on the emulator).

## Still to do before it can ship

1. **Test it on real phones and in browsers.** It was merged untested.
2. **Restrict the API key** to the site's domains in Google Cloud → APIs & Services → Credentials.
3. **App Check for web** before App Check is enforced (APP_CHECK.md): register the web app with reCAPTCHA
   Enterprise in Firebase → App Check, and add its site key as the `RECAPTCHA_SITE_KEY` variable. Once Firestore
   enforcement is on, a site without it stops working.
4. **A full Content Security Policy.** Whatever serves the site's code can read every vault opened there, so this is
   part of the key review: no third-party scripts, and how releases are signed off. Google's sign-in script is kept out
   by an empty stand-in for its package, [packages/google_sign_in_web](packages/google_sign_in_web), as the site has no
   Google sign-in. Fonts still come from `fonts.gstatic.com`, which the privacy policy says; a policy that rules that out
   means serving them from the site (`fontFallbackBaseUrl`).
5. ~~**Clean-up**~~ Done: the daily sweep ([functions/index.js](functions/index.js)) deletes link records more than
   24 hours old, session records that expired more than 30 days ago, and anonymous sign-ins unused for 7 days. It
   needs the `webSessions.expires` index in [firestore.indexes.json](firestore.indexes.json), deployed with the
   functions ([functions/README.md](functions/README.md)).
6. **Key design review** of flow 6, with the reviewer questions in KEYS.md.
7. **Policies**: fill in the `[TO FILL]` items and settle the `[TO DECIDE]` ones in PRIVACY.md, TERMS.md and
   DATA_DELETION.md, have a lawyer review them, then remove the Draft notes (the site's banner comes from `draft: true`
   in tool/build_site.dart). The open decision: the minimum age (13+ in the stores, 18+ in the drafts, because the
   DPDP Act needs a parent's verifiable consent under 18). Decided: website session records are kept 30 days after
   they end, and India gets the same ask-first usage data as Europe once the DPDP Rules take full effect on
   13 May 2027, so `lib/services/consent_region.dart` needs India added before that date.
8. **Browser storage**: check in a browser what the Firebase JavaScript library keeps in IndexedDB on `/open/` (a
   heartbeat record, and an App Check token once that's on). The privacy policy says it may keep small technical
   records; if any of them isn't strictly necessary, it needs consent in the EU.
