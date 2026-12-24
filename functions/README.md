# Cloud Functions

Vaulty's server side, in [index.js](index.js). It reads only object names and sizes, never contents: photos and items
are sealed on the phone (KEYS.md). The account emails, in [email.js](email.js), are off: [EMAILS.md](../EMAILS.md) has
what they are and how to turn them on.

| Function | Runs on | Does |
|---|---|---|
| `countPhotoUpload` / `countPhotoDelete` | A sealed photo added to or removed from `vaults/{uid}/photos/` | Keeps `usage/{uid}.bytes`, the account's stored photo bytes. [storage.rules](../storage.rules) refuses an upload that would pass 500 MiB, and the app reads the count to show how full storage is. |
| `clearDeletedAccount` | A Firebase Authentication account is deleted | Deletes what the app's own cleanup may have left: photos, the vault record and its items, the counts. Skips the website's anonymous sign-ins, which never have a vault. |
| `dailySweep` | 03:00 India time | Clears accounts deleted while their cleanup was cut off, tombstones older than 30 days, and past days' email counts. For the website ([WEB.md](../WEB.md)): deletes `webLinks` records more than 24 hours old, `webSessions` records that expired more than 30 days ago, and anonymous sign-ins (no sign-in method, email or phone number) unused for 7 days. Logs the counts. |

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
the files in [test](test), one at a time, since several run the sweep or count emails against the same emulators. Nothing touches the real project; `demo-vaulty` is an emulator-only id.

```bash
cd functions
npm install
npm test
```
