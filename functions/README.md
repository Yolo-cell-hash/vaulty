# Cloud Functions

Vaulty's server side, in [index.js](index.js). It reads only object names and sizes, never contents: photos and items
are sealed on the phone (KEYS.md).

| Function | Runs on | Does |
|---|---|---|
| `countPhotoUpload` / `countPhotoDelete` | A sealed photo added to or removed from `vaults/{uid}/photos/` | Keeps `usage/{uid}.bytes`, the account's stored photo bytes. [storage.rules](../storage.rules) refuses an upload that would pass the account's room (250 MiB plus `usage/{uid}.bonus`, or `usage/{uid}.quota` with a paid plan), and the app reads the count to show how full storage is. |
| `clearDeletedAccount` | A Firebase Authentication account is deleted | Deletes what the app's own cleanup may have left: photos, the vault record and its items, the count, its invitations, the record of its paid plan. Skips the website's anonymous sign-ins, which never have a vault. |
| `dailySweep` | 03:00 India time | Clears accounts deleted while their cleanup was cut off, and tombstones older than 30 days. Asks again about paid plans past their date, in case a store's notification went missing, and counts invitations whose moment was missed. For the website ([WEB.md](../WEB.md)): deletes `webLinks` records more than 24 hours old, `webSessions` records that expired more than 30 days ago, and anonymous sign-ins (no sign-in method, email or phone number) unused for 7 days. Logs the counts. |
| `checkPurchase` | The app, signed in (not the website's anonymous sign-ins) | Checks a purchase with Google Play or against Apple's signature, and gives the account its room. |
| `playNotification` | Google Play, through the Pub/Sub topic `play-billing` | A subscription renewed, ended or was refunded: asks Google about it again. |
| `appStoreNotification` | Apple, over HTTPS | The same from the App Store. Open to anyone, so nothing counts until Apple's signature is checked. |
| `invite` | The app, signed in (not the website's anonymous sign-ins) | Without a code: makes or returns the account's own. With a friend's: enters it. |
| `itemSaved` | An item added to a vault | If the account used a friend's code and has saved enough, gives both accounts more room. For everyone else it reads one record and stops. |

The three about purchases are in [billing.js](billing.js); [BILLING.md](../BILLING.md) has the store setup. The last two
are in [invites.js](invites.js); [INVITES.md](../INVITES.md) says how they work.

The website clean-up queries every `webSessions` collection at once, which needs the collection-group index in
[firestore.indexes.json](../firestore.indexes.json). After a deploy the index takes a few minutes to build; until then
that one step logs an error and the rest of the sweep still runs.

Deleting anonymous sign-ins reads every account once a day. That's fine at today's size; look again at around 100k
accounts (Identity Platform's automatic clean-up of anonymous users is the alternative, but needs the project
upgraded to Identity Platform).

Storage events can arrive twice or out of order, so each photo has an entry at `usage/{uid}/photos/{photoId}` with the
object generation it last counted. Repeats and late events change nothing.

The functions run in `asia-south1`. The Cloud Storage bucket must be there too. Deployed functions run on Node 22; the
tests use the Node on this machine (22 or later).

## Deploy

After Cloud Storage is set up (Blaze plan), from the repo root:

```bash
firebase deploy --only functions,firestore:rules,storage --project vaulty-e33af
```

To deploy only the functions and the Firestore index (the website clean-up):

```bash
functions/node_modules/.bin/firebase deploy --only functions,firestore:indexes --project vaulty-e33af
```

The first deploy of [storage.rules](../storage.rules) asks to let Cloud Storage read Firestore, for the quota check.
Say yes, or every upload is refused.

## Test

These start the Auth, Firestore, Storage and Functions emulators with [firebase.json](../firebase.json) and run
[test/usage.test.mjs](test/usage.test.mjs), [test/web-cleanup.test.mjs](test/web-cleanup.test.mjs),
[test/billing.test.mjs](test/billing.test.mjs) and [test/invites.test.mjs](test/invites.test.mjs), one file at a time, since they run the sweep against the same emulators.
The billing tests use stand-ins for both stores, and need `openssl` to make certificates that sign like Apple's. Nothing touches the real project; `demo-vaulty` is an emulator-only id.

```bash
cd functions
npm install
npm test
```
