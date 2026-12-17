# Cloud Functions

Vaulty's server side, in [index.js](index.js). It reads only object names and sizes, never contents: photos and items
are sealed on the phone (KEYS.md).

| Function | Runs on | Does |
|---|---|---|
| `countPhotoUpload` / `countPhotoDelete` | A sealed photo added to or removed from `vaults/{uid}/photos/` | Keeps `usage/{uid}.bytes`, the account's stored photo bytes. [storage.rules](../storage.rules) refuses an upload that would pass 500 MiB, and the app reads the count to show how full storage is. |
| `clearDeletedAccount` | A Firebase Authentication account is deleted | Deletes what the app's own cleanup may have left: photos, the vault record and its items, the count. |
| `dailySweep` | 03:00 India time | Clears accounts deleted while their cleanup was cut off, and tombstones older than 30 days. |

Storage events can arrive twice or out of order, so each photo has an entry at `usage/{uid}/photos/{photoId}` with the
object generation it last counted. Repeats and late events change nothing.

The functions run in `asia-south1`. The Cloud Storage bucket must be there too. Deployed functions run on Node 22; the
tests use the Node on this machine (20 or later).

## Deploy

After Cloud Storage is set up (Blaze plan), from the repo root:

```bash
firebase deploy --only functions,firestore:rules,storage --project vaulty-e33af
```

The first deploy of [storage.rules](../storage.rules) asks to let Cloud Storage read Firestore, for the quota check.
Say yes, or every upload is refused.

## Test

These start the Auth, Firestore, Storage and Functions emulators with [firebase.json](../firebase.json) and run
[test/usage.test.mjs](test/usage.test.mjs). Nothing touches the real project; `demo-vaulty` is an emulator-only id.

```bash
cd functions
npm install
npm test
```
