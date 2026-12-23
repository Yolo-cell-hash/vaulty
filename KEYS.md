# Vault keys

How Vaulty encrypts a vault for sync so that our servers never hold anything readable, nor a key to it. This is the
design the [online architecture plan](https://claude.ai/artifact/FFN3ru3PqeVCrktv7gk6Fr) gates on: **have someone
outside the team review it before any of it ships.** Code: [vault_keys.dart](lib/services/vault_keys.dart).

## Keys

| Key | Size | Made | Lives | Protects |
|---|---|---|---|---|
| Vault key | 256 bits, random | On the first signed-in device | Each device's Keychain / Keystore storage, never synced by us; and the memory of a browser tab the phone approved, for at most an hour | Every item key |
| Recovery key | 160 bits, random | With the vault key | Only with the person: shown once, never stored by the app | A second copy of the vault key, kept on our server |
| Keychain copy | (the vault key) | With the vault key | iCloud Keychain (iOS) or Block Store (Android), end-to-end encrypted by Apple or Google | Restore after losing every device |
| Item key | 256 bits, random | Per item, when it's first uploaded | Next to the item, wrapped by the vault key | That item's content, including its photo keys |
| Photo key | 256 bits, random | Per photo, when it's first uploaded | Inside its item's content box | That one photo |
| Approval key pair | X25519, one per request | On a new device, for one approval | Memory only, gone after | Receiving the vault key from an approving device |
| Website key pair | X25519, one per QR code | In the browser, for each code it shows | The browser tab's memory only, dropped once the vault key arrives | Receiving the vault key from the phone that scans the code |

The local SQLCipher database and photo keys stay as they are, and never leave the phone.

## Algorithms

- **Encryption:** XChaCha20-Poly1305 (AEAD) with a random 24-byte nonce for every seal. Random nonces are safe at
  this size; no counters to keep in step across devices.
- **Key from the recovery key:** HKDF-SHA256. The recovery key is 160 random bits, so no slow password hash is
  needed; Argon2id is reserved for anything a person makes up.
- **Device approval:** X25519 key agreement between a throwaway key pair on each side, then HKDF-SHA256 (salt
  `vaulty/v1/approval-salt`, info `vaulty/v1/approval/<request id>`), then XChaCha20-Poly1305.
- **Website:** the same construction as device approval with its own labels: X25519, then HKDF-SHA256
  (salt `vaulty/v1/web-salt`, info `vaulty/v1/web/<link id>`), then XChaCha20-Poly1305.
- **Library:** `package:cryptography` (Dart), already used for photos. No home-made primitives.
- **Randomness:** the platform's secure random generator only.

## Formats

**Sealed box (version 1):** `0x01 ‖ nonce (24 bytes) ‖ ciphertext ‖ tag (16 bytes)`. The first byte lets a later
version change algorithms without guessing.

**Associated data** binds every box to what it is and whose it is, so a box can't be moved to another account or
reused as something else:

| Box | Associated data (UTF-8) |
|---|---|
| Vault key under the recovery key | `vaulty/v1/recovery/<account uid>` |
| Item key under the vault key | `vaulty/v1/item-key/<account uid>/<item id>` |
| Item content under its item key | `vaulty/v1/item/<account uid>/<item id>/<version>` |
| Vault key to an approved device | `vaulty/v1/approval/<account uid>/<request id>` |
| Vault key to a browser | `vaulty/v1/web/<account uid>/<link id>` |
| Photo under its photo key | `vaulty/v1/photo/<account uid>/<photo id>` |

**Recovery key as shown:** 32 Crockford base32 characters in eight groups of four, for example
`7K2M-QX4D-…`. Reading it back ignores case, spaces and dashes, reads `I`/`L` as `1` and `O` as `0`, and rejects
anything else. A wrong key fails the AEAD tag check, so there's no separate checksum to leak information.

**Derived wrapping key:** `HKDF-SHA256(ikm = recovery key bytes, salt = "vaulty/v1/recovery-salt", info =
"vaulty/v1/recovery-wrap", length = 32)`.

## On the server

Cloud Firestore in `asia-south1`, one record per account at `vaults/{uid}`: `version` (1), `recovery` (the vault key
sealed under the recovery key, exactly 73 bytes), `created`, `updated`. [firestore.rules](firestore.rules) lets an
account reach only its own record, checks the shape and size, and shuts everything else.

**Items** at `vaults/{uid}/items/{itemId}`: `version` (1 on create, each write adds exactly 1), `updated` (server
time), `deleted`, and for a live item `key` (the item key sealed under the vault key, 73 bytes) and `box` (the item
sealed under the item key, at most 256 KiB). A delete keeps only `version`, `updated` and `deleted: true`. The item
key is made when the item is first uploaded and kept across its later versions; an edit after a delete gets a new one.
The box holds `{"format": 1, "memory": …, "photos": [{"id", "mimeType", "key", "size", "name"}]}` as JSON: the memory's
fields ([memory_json.dart](lib/services/memory_json.dart)), plus each uploaded photo's id, type, key (base64) and sealed size. **A PDF is a
photo here** with the type `application/pdf`: the same key, the same box, the same path and limits. Only PDFs have a `name`,
their file name, so it's never outside the sealed box; phones from before PDFs drop it, and a phone that still has it
puts it back. Phones from before photo sync ignore `photos`. A conflict copy adds `"conflict": {"of": <original item id>, "at": <time it was
made>}` inside the box, so the server can't tell a copy from any other new item; phones that don't know the field
ignore it. A person's profile (the item that holds their photo, added from the People row) has `"isProfile": true`
inside `memory`, also sealed, so on the server it looks like any other item and its photo like any other photo.
Writes go through a transaction that checks the version it read, so two phones can't silently overwrite each other.

**Live sync:** each signed-in phone keeps a Firestore listener on its own `items` collection while the app is open,
and runs a sync pass when the server reports a change. Only readings the server confirmed are used (never a cached
one), and a reading older than the phone's own record of the last agreed version is replaced by a fresh read. The
listener stops when the app goes to the background and on sign-out.

**Conflicts:** each phone records the version and edit time it last agreed with the server. If both this phone and
the server changed an item since then, and the two versions differ in more than their edit time, nothing is
overwritten: the server's version keeps the item id, and this phone's version becomes a new item (new id, new item
key, the same tags, no photos) marked as a conflict copy. The person keeps one, or both, on the item's page; each
choice is an ordinary edit or delete, so every phone settles on the same result. An edit still beats a delete.
Photos merge on their own: both sides' additions and removals are kept, whichever version keeps the item. A person's
profile never gets a conflict copy, because it's never listed: the server's version stands, with the merged photos.

**Photos** in Cloud Storage at `vaults/{uid}/photos/{photoId}`, one object each: the photo sealed under its own key,
content type `application/octet-stream`, no other metadata. The photo id is a random UUID v4 the phone gave the photo
when it was added. [storage.rules](storage.rules) lets an account reach only its own folder, allows a photo to be
written once (never overwritten), checks the id's shape and the size (more than 41 bytes, at most a 10 MiB photo plus
41), refuses an upload that would take the account past its room for sealed photos (250 MiB, or more with an invitation or
the paid plan), and shuts everything else. A photo
is uploaded before any item names it, and deleted once no item on the server or the phone names it. Code:
[photo_sync.dart](lib/services/photo_sync.dart).

**Photos on the phone and in the account.** Every photo is in the account once it's uploaded, but a phone keeps only
about 150 MB of them ([photo_cache.dart](lib/data/photo_cache.dart), schema v11 `photo_cache`). Past that, the
least recently opened photos leave the phone, and only ones safely in the account: uploaded, listed by their item, and
not too big to back up. People's photos and anything opened in the last ten minutes always stay. A photo that left
keeps its item, title, details and place on the phone; opening it downloads it again, sealed as before, and opens it
with the photo key from its item. A new phone downloads the newest items' photos first, up to the cap, and leaves the
rest in the account until they're opened. The cache changes nothing on the server and no key: it only decides which sealed photos a phone
holds a copy of.

**Storage count** at `usage/{uid}`: the bytes of sealed photos the account stores, kept by Cloud Functions
([functions](functions/README.md)) from photo names and sizes alone. The app can read it and never write it.
The same record holds the account's paid plan and where it stands with invitations ([INVITES.md](INVITES.md)).

**Approval code:** six digits from `SHA-256("vaulty/v1/approval-code" ‖ new device's public key)`, shown on both
phones. A server that swapped in its own public key would make the codes differ, so comparing them is what stops it.

**Website code (QR):** `vaultyweb1:<link id>:<public key, base64url, no padding>:<label, percent-encoded>`. The link id
is the browser's anonymous Firebase uid. The label ("Browser on a Mac") is what the browser says about itself and
proves nothing; it's cut to 40 characters.

**Website bundle** (what the phone seals to the browser): JSON `{"format": 2, "uid", "link", "expires" (ms since
epoch, UTC), "vaultKey" (base64, 32 bytes)}`. The browser checks that `uid` and `link` match the box's associated
data and refuses a bundle whose `expires` has passed. It refuses format 1 (item keys only, from the view-only build).

**Web sessions** at `vaults/{uid}/webSessions/{link id}`: `label`, `created` (server time), `expires`. **Links** at
`webLinks/{link id}`: the browser's `publicKey` and `created`, then the phone's `uid`, `approverKey`, `box` (the
sealed bundle, at most 1,024 bytes) and the same `expires`. While a session record for its own sign-in exists and
hasn't expired, the rules let a browser read, create and update `vaults/{uid}/items` with the same checks as a phone
(so a delete is a tombstone; only a phone removes a document), and fetch and add photos under
[storage.rules](storage.rules) with the same shape and quota checks (it can't list or delete them). Only the account
writes the session record, and only in one batch with the answer to a code less than 5 minutes old, for at most an
hour.

## Flows

1. **First sign-in:** if the server has no record, make the vault key, save it on the phone and to the Keychain copy
   (first, so a crash can't strand it), then create the record with the vault key sealed under a new recovery key. If
   another phone created one a moment before, drop the new key and join that vault. Show the recovery key once; it
   counts as saved only when its last group is typed back, and until then the next sign-in replaces it with a fresh
   one.
2. **New device:** the server has a record. Use the Keychain copy if there is one. Otherwise ask to be approved: the
   new device posts its public key to `vaults/{uid}/requests`, an existing device shows the request and its code, and
   on approval seals the vault key to it. Requests expire after 10 minutes, and the new device deletes its request
   once used. The recovery key is the fallback. A wrong key or a swapped public key fails the AEAD check.
3. **New recovery key:** seal under a new key, replace the record, and only then show it, so a failed upload never
   leaves a key nobody saw in charge of the vault.
4. **Lost device removed:** make a new vault key, re-seal the item keys (not the items or photos), seal the new vault
   key under the recovery key again, and hand it to the remaining devices.
5. **Sign out:** delete the device copy of the vault key. The Keychain copy stays, so signing back in is easy.
6. **Website, as another device:** the browser signs in to Firebase anonymously (kept in memory only), makes a
   website key pair, posts the public half to `webLinks/{link id}` and shows it in a QR code, with a fresh code every
   few minutes. On the phone, You → Account → Open on a computer scans it and asks to approve. The phone seals the
   **vault key** to the public key **read from the camera**, and writes the session record and the answer in one
   batch. The browser opens the bundle and then works like another phone: it reads items and opens their item keys
   with the vault key, saves an edit as the next version under the item's own key, makes a new item key for a new
   item, deletes with a tombstone, and seals each photo it adds under a new photo key before uploading it. A write
   checks the version it read, so a change made on a phone meanwhile is never overwritten; the browser says so and
   reads again. The session lasts up to an hour: the browser drops the vault key and every decrypted item when it
   ends, when the person signs out there, or when the phone signs it out under Open on a computer (deleting the
   session record, which the rules then use to refuse every read and write). Signing a browser out does **not**
   change the vault key; that waits for flow 4.
7. **Delete account:** delete the photos, the items and the server record (while the account still exists to
   authorise it), then the account, the device copy and the Keychain copy.
8. **Photo sync:** upload new photos (sealed, each with a fresh key written to the phone's encrypted database first,
   so a retry after a crash seals with the same key), then sync items, which name only uploaded photos, then download
   photos other phones added (newest items first, up to the phone's photo cache), then delete photos nothing names,
   then take the least recently opened photos past the cache's cap off the phone. When two phones change one item's photos, both
   sides' additions and removals are kept, whichever side's text wins.

## The keychain copy on Android

Google's Block Store ([BlockStoreBridge.kt](android/app/src/main/kotlin/com/apex/vaulty/vaulty/BlockStoreBridge.kt)),
one entry per account named `com.apex.vaulty.vault_key.<account uid>`, holding the raw 32-byte vault key.

- **Written only end-to-end encrypted.** Before each write, the app asks Block Store whether its cloud backup will be
  end-to-end encrypted (Android 9 or later with a screen lock). Only then does it write, with cloud backup on. Otherwise
  it writes nothing, so a phone without a screen lock has no keychain copy and relies on approval or the recovery key.
  This never writes with cloud backup off, which would also delete an earlier backed-up copy.
- **Restores** on a new phone set up from the old one or from a Google backup, and after a reinstall when Google backup
  is on. A copy shorter or longer than 32 bytes is ignored.
- **Never in the way.** Without Google Play services, or when Block Store fails, the copy reads as missing and sign-in
  carries on. Nothing is logged but the failure, never the key.
- Block Store keeps at most 16 entries per app, so at most 16 accounts on one phone get a copy.

## What the server can learn

Account email, sign-in provider, device list, how many items and photos there are, their sizes and when they change,
when each phone has the app open (its live listener), and when a website session was opened, for how long, and
the label its browser gave. Photo sizes are close to the photo's own size, which hints at its dimensions. Never a
title, detail, person, date, photo or search, and never a key it can use.

**Email and password accounts** change none of this. Firebase keeps a hash of the password; the app never derives,
wraps or unlocks a key with it. So a password reset by email, or a leaked password, gets someone into the account but
not the vault: on a new phone without a synced keychain copy (iCloud Keychain on iPhone, which only reaches the
person's own Apple account), they still need an existing phone's approval or the recovery key. The app gives a vault
only to a confirmed email.

## Open questions for the reviewer

- Is a six-digit code enough to compare, given each request lives 10 minutes and a person approves it by hand?

- Is 160 bits right for the recovery key, against the friction of 32 characters?
- Android's Block Store survives reinstall (only with Google backup on) and device setup but not every reset; is that
  enough as the second way back, given the recovery key remains?
- On Android, a phone without a screen lock gets no keychain copy. Google's own guidance would still keep a copy there
  for a direct phone-to-phone transfer, stored by Play services without end-to-end encryption. We chose not to, to keep
  every keychain copy end-to-end encrypted. Is that the right trade?
- Should signing out also remove the Keychain copy, at the cost of a harder sign-back-in?
- Items: the version is in the associated data, so the server can't replay an old box as a newer version or move a
  box to another item or account. It can still hold back new writes, show an older version with its own number, or
  hide an item. Is that acceptable for phase 1, or should a phone keep a signed list of what it last saw?
- Items: box sizes show roughly how long an item is (no padding). Should boxes be padded to size buckets?
- Conflict copies: the mark and the original's id are sealed inside the copy's box, but the server still sees a new
  item appear moments after a refused write to another one, so it can guess which item a copy belongs to. Is that
  acceptable?
- Conflict copies: a copy gets a fresh item key and starts at version 1, so it reads as an ordinary new item. Should
  it instead be bound to the original (for example the original's id in its associated data), so the server can't
  hand a copy to the wrong item? Today the id inside the box is only used to show the link.
- Live sync: the listener tells the server, in real time, when each phone is open, and change timing shows which
  phones edit together. Is that more than phase 1's "when they change" already admits, or should a phone poll at
  set times instead?
- Photos: each photo key sits inside its item's content box rather than wrapped by the vault key on its own. That
  keeps a vault re-key from touching photos and adds no record per photo, but anyone who can open an item can open its
  photos, and a photo moved to another item is only refused if no item names it. Is that the right layering?
- Photos: sealed photos aren't padded, so object sizes leak roughly how big each photo is. Pad to size buckets?
- Photos: the server can withhold a photo, or keep serving one an item no longer names; it can't change one without
  the tag check failing. Is that acceptable for phase 2?
- Photos: the per-account space limit (1 GB) is counted on the phone only for now; a modified app could upload more
  until a server-side check exists. Uploads cut off mid-way can also leave objects no item names, which only a server
  sweep would find. Both need a Cloud Function or a Storage quota before launch.
- **Website** (reviewer, please look at these first; nothing here is deployed):
  - The browser now gets the vault key itself, by product decision: the website is meant to work like another phone,
    and keeping the account safe on a computer the person approved is left to them. A page that kept the key past
    its session could open every item it ever got the boxes for. The rules refuse it every read and write once the
    session ends, so that needs a server breach as well, and signing the browser out doesn't change the key until
    removing a lost device (flow 4) is built. Is that acceptable for launch, or should signing a browser out re-key
    the vault once flow 4 exists?
  - A browser can write: create, edit and tombstone items, and add photos, for up to an hour. It can't remove an item
    document, list or delete photos, or extend its own session. Are those the right limits?
  - The site's own code is the weak point of any end-to-end encrypted website: whoever can change the JavaScript the
    host serves can take the keys after the next approval. Which hosting, Content-Security-Policy and release
    checks (pinned builds, published hashes, Subresource Integrity) should come with it?
  - QR phishing: someone could show a person a code from their own browser and ask them to scan it. The phone takes
    the public key from the camera, so the server can't swap it, but it can't know which site showed the code. The
    phone's wording says to approve only a code on a site you opened yourself. Is that enough, or should the browser
    also show a short code to compare, or the QR carry the site's address for the phone to show?
  - Expiry is enforced twice: the rules refuse reads after `expires`, and the browser drops its keys at the same
    time. A modified page could keep what it already decrypted in memory, and the vault key with it. Is an
    hour short enough, and should the phone offer a shorter session?
  - Anonymous sign-ins and unanswered links no longer pile up: the daily sweep deletes link records after 24 hours,
    expired session records after 30 days and anonymous sign-ins unused for 7 days. Someone can still make many in a
    day; App Check for the web (reCAPTCHA Enterprise) would slow that down. Should it be required before launch?
  - Photos added in the browser aren't shrunk the way the phone shrinks them; they're held to the same 10 MiB and
    quota limits. Storage rules make one Firestore lookup for the session and up to two for the quota per upload.
