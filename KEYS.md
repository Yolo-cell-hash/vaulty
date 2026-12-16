# Vault keys

How Vaulty encrypts a vault for sync so that our servers never hold anything readable, nor a key to it. This is the
design the [online architecture plan](https://claude.ai/artifact/FFN3ru3PqeVCrktv7gk6Fr) gates on: **have someone
outside the team review it before any of it ships.** Code: [vault_keys.dart](lib/services/vault_keys.dart).

## Keys

| Key | Size | Made | Lives | Protects |
|---|---|---|---|---|
| Vault key | 256 bits, random | On the first signed-in device | Each device's Keychain / Keystore storage, never synced by us | Every item key |
| Recovery key | 160 bits, random | With the vault key | Only with the person: shown once, never stored by the app | A second copy of the vault key, kept on our server |
| Keychain copy | (the vault key) | With the vault key | iCloud Keychain (iOS) or Block Store (Android), end-to-end encrypted by Apple or Google | Restore after losing every device |
| Item key | 256 bits, random | Per item and per photo, when it's first uploaded | Next to the item, wrapped by the vault key | That item's content |
| Approval key pair | X25519, one per request | On a new device, for one approval | Memory only, gone after | Receiving the vault key from an approving device |
| Device key pair | X25519, from a 32-byte random seed | When a phone first checks in with the vault key | The seed in the phone's Keychain / Keystore storage, never synced | Receiving a new vault key when another phone is removed |
| Previous vault key | (the vault key before a removal) | At a removal | The phone's Keychain / Keystore storage, until every item is re-encrypted | Reading items not yet re-encrypted |

The local SQLCipher database and photo keys stay as they are, and never leave the phone.

## Algorithms

- **Encryption:** XChaCha20-Poly1305 (AEAD) with a random 24-byte nonce for every seal. Random nonces are safe at
  this size; no counters to keep in step across devices.
- **Key from the recovery key:** HKDF-SHA256. The recovery key is 160 random bits, so no slow password hash is
  needed; Argon2id is reserved for anything a person makes up.
- **Device approval:** X25519 key agreement between a throwaway key pair on each side, then HKDF-SHA256 (salt
  `vaulty/v1/approval-salt`, info `vaulty/v1/approval/<request id>`), then XChaCha20-Poly1305.
- **Removing a phone:** X25519 between a throwaway key pair on the removing phone and each remaining phone's
  device key pair, then HKDF-SHA256 (salt `vaulty/v1/rekey-salt`, info = the associated data below), then
  XChaCha20-Poly1305. Device tags and removal proofs are HMAC-SHA256 under keys derived from the vault key with
  HKDF-SHA256 (salt `vaulty/v1/mac-salt`, info `vaulty/v1/device-tag` or `vaulty/v1/removal`).
- **Library:** `package:cryptography` (Dart), already used for backups and photos. No home-made primitives.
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
| New vault key to a phone that stays | `vaulty/v1/rekey/<account uid>/<device id>/<key version>` |
| Key check under the vault key | `vaulty/v1/key-check/<account uid>/<key version>` |

**Device tag:** `HMAC(device-tag key, "vaulty/v1/device/<uid>/<device id>/<key version>/" ‖ device public key)`,
32 bytes. Only a phone holding the vault key can make one, so the server can't add a phone of its own to the list
and have it handed the next key.

**Removal proof:** `HMAC(removal key, "vaulty/v1/removed/<uid>/<device id>/<key version>")`, 32 bytes, under the
vault key the removed phone holds. The removed phone checks it before it clears itself.

**Key check:** the 16 bytes `vaulty key check` sealed under the current vault key (57 bytes). A phone opens it to
learn whether the key it holds is the current one.

**Session proof:** `HMAC(session key, "vaulty/v1/session/<uid>")`, 32 bytes, where the session key is
`HKDF-SHA256(ikm = vault key, salt = "vaulty/v1/mac-salt", info = "vaulty/v1/session")`. The vault record keeps only
its SHA-256, the **session check** (32 bytes), so the server can check a proof without being able to make one or work
back to the vault key.

**Recovery key as shown:** 32 Crockford base32 characters in eight groups of four, for example
`7K2M-QX4D-…`. Reading it back ignores case, spaces and dashes, reads `I`/`L` as `1` and `O` as `0`, and rejects
anything else. A wrong key fails the AEAD tag check, so there's no separate checksum to leak information.

**Derived wrapping key:** `HKDF-SHA256(ikm = recovery key bytes, salt = "vaulty/v1/recovery-salt", info =
"vaulty/v1/recovery-wrap", length = 32)`.

## On the server

Cloud Firestore in `asia-south1`, one record per account at `vaults/{uid}`: `version` (1), `recovery` (the vault key
sealed under the recovery key, exactly 73 bytes), `sessionCheck` (32 bytes), `created`, `updated`.
[firestore.rules](firestore.rules) lets an account reach only its own record, checks the shape and size, and shuts
everything else. Within an account, reading or writing items, changing the vault record, answering an approval
request and changing a phone's record need that phone's own session, for a phone still on the list
([Cutting a removed phone off](#cutting-a-removed-phone-off)).

**Items** at `vaults/{uid}/items/{itemId}`: `version` (1 on create, each write adds exactly 1), `updated` (server
time), `deleted`, and for a live item `key` (the item key sealed under the vault key, 73 bytes) and `box` (the item
sealed under the item key, at most 256 KiB). A delete keeps only `version`, `updated` and `deleted: true`. The item
key is made when the item is first uploaded and kept across its later versions; an edit after a delete gets a new one.
The box holds `{"format": 1, "memory": …}` as JSON, the same item shape as the `.vault` backup, without photos.
Writes go through a transaction that checks the version it read, so two phones can't silently overwrite each other.

**Phones** at `vaults/{uid}/devices/{deviceId}` ([Removing a phone](#removing-a-phone)): a random 32-hex
id per phone and account, `name` ("iPhone" or "Android phone"), `platform`, `publicKey` (32 bytes), `tag` and
`tagVersion`, `added` and `lastSeen` (server time, updated at most every 6 hours). After a removal: `rekeyVersion`,
`rekeyFrom` (32 bytes) and `rekeyBox` (73 bytes) on each phone that stays; `removed`, `removedAt`, `removalProof`
(32 bytes) and `removalVersion` on each removed phone. The vault record gains `keyVersion` (starts at 1, goes up one
per removal) and `keyCheck`. A removed record never comes back, and a new key version must come with a new recovery
box, key check and session check, in the same write as the new boxes. A removed record stays until the account is
deleted.

**Approval code:** six digits from `SHA-256("vaulty/v1/approval-code" ‖ new device's public key)`, shown on both
phones. A server that swapped in its own public key would make the codes differ, so comparing them is what stops it.

## Flows

1. **First sign-in:** if the server has no record, make the vault key, save it on the phone and to the Keychain copy
   (first, so a crash can't strand it), then create the record with the vault key sealed under a new recovery key. If
   another phone created one a moment before, drop the new key and join that vault. Show the recovery key once; it
   counts as saved only when its last group is typed back, and until then the next sign-in replaces it with a fresh
   one. The record carries the session check from the start, and the phone then gets its session and joins the list.
2. **New device:** the server has a record. Use the Keychain copy if there is one. Otherwise ask to be approved: the
   new device posts its public key to `vaults/{uid}/requests`, an existing device shows the request and its code, and
   on approval seals the vault key to it. Requests expire after 10 minutes, and the new device deletes its request
   once used. The recovery key is the fallback. A wrong key or a swapped public key fails the AEAD check.
3. **New recovery key:** seal under a new key, replace the record, and only then show it, so a failed upload never
   leaves a key nobody saw in charge of the vault.
4. **Lost device removed:** see [Removing a phone](#removing-a-phone).
5. **Sign out:** mark this phone's own record removed (with a proof), forget its device key pair, and delete the
   device copy of the vault key. The Keychain copy stays, so signing back in is easy; the phone then joins the list
   as a new phone.
6. **Delete account:** sign in again with Google or Apple, delete the items, the server record and then the phones'
   records (while the account still exists to authorise it), then the account, the device copy and the Keychain copy.
   The rules accept the deletes from a sign-in made in the last five minutes, so a phone without the vault key can
   still delete the account.

## Removing a phone

Under You → Account → Your phones: each phone signed in to the account, with "This phone" first and the others by
when they were last seen. Tapping another phone offers **Remove**. It needs the recovery key and the phone's own
lock (Face ID, fingerprint or passcode). A phone can't remove itself; that's signing out.

**Why a new vault key, and why the recovery key.** The lost phone holds the vault key, and every item key is
sealed under it. Deleting its record changes nothing it can read, so removal has to stop the key it holds from
opening anything new. The remaining phones don't hold the recovery key (it's never stored), so the only way to put
the new vault key in the recovery box is for the person to type it. That also means a stranger holding an unlocked
phone with Vaulty open can't remove the owner's other phones.

**The removal, on the phone doing it:**

1. Check in (below), so this phone holds the current key. Open the server's recovery box with the typed key and
   check it holds the same vault key; otherwise stop with "That key doesn't open this vault".
2. Make a new vault key, version + 1.
3. For each phone on the list except the removed one, check its device tag under the current key. Seal the new
   vault key to each phone whose tag checks out (this phone included, so a crash after the write can't strand it),
   with a new tag under the new key. A phone whose tag doesn't check out gets nothing and must be approved again;
   that's how a record the server made up is kept out.
4. For the removed phone, make a removal proof under the current key.
5. In one transaction: the new recovery box, key check and key version on the vault record, the new boxes on the
   phones that stay, the proof on the removed phone. The transaction checks the key version it read, so two phones
   removing at once can't both win; the loser is asked to try again.
6. Keep the old key as the previous key, save the new one, and delete the iCloud Keychain copy, because the lost
   phone may share the person's Apple account. Account then offers "Turn on restore from iCloud Keychain" once
   they've taken the lost phone off their Apple account.
7. The next sync re-encrypts every item: an item that opens only with the previous key gets a **new item key**,
   sealed under the new vault key, and a new version. A new item key matters because the lost phone may have kept the
   old ones. The previous key is forgotten once no item needs it.

**Checking in,** before every sync: a phone reads the vault record's key version and its own record.

- Its own record is removed and the proof checks out under the key it holds (or held before): it clears the local
  vault, forgets its keys, its device key pair and its sync ledger, signs out, and shows "This phone was removed from
  your account" on the Me screen. The iCloud Keychain copy is left alone (another phone may need it).
- Its own record is removed but the proof doesn't check out (the server made it up, or it's left over from this
  phone's own sign-out): it ignores the record and joins the list as a new phone. The server alone can't make a phone
  wipe itself.
- The key version moved on: it opens the box left for it with its device key pair and checks the result against the
  key check. If that works it keeps the old key as the previous key and carries on; otherwise it forgets the vault key
  and asks to be approved again or for the recovery key, like a new phone.
- Otherwise it updates its tag if needed, and "last seen" at most every 6 hours.

**What removal can and can't do.**

- It can: stop the lost phone from opening anything written after the removal, including every item, once
  re-encrypted; make it clear its own vault the next time it's online with Vaulty open, unless someone has changed
  the app; take it off the list for good.
- It can't: take back what the lost phone already holds. Its local vault (SQLCipher, on the phone) stays readable to
  whoever can unlock that phone and the app, until Vaulty on it next checks in. A changed app can skip the wipe.
- The server cuts the lost phone off at the same moment ([next section](#cutting-a-removed-phone-off)): from the
  removal's write on, it can't read or write the items, change the vault record, approve a phone or touch the list.
  It still holds the account's sign-in, so it can read the vault record and the list of phones (sealed boxes and
  generic names), and ask to be approved like any new phone, which a person would have to accept.

## Cutting a removed phone off

Every phone signs in as the same Firebase account, so the rules can't tell phones apart from the sign-in alone. A
small Cloud Function, `startDeviceSession` in [functions/](functions/) (`asia-south1`), gives each phone a session of
its own:

1. At check-in, once the phone holds the current vault key and before it writes anything, it asks for a session if
   its current sign-in doesn't already carry its device id. It sends its device id and a session proof.
2. The function checks, in one transaction, that the caller is signed in to the account, that the proof's SHA-256
   matches the vault record's session check, and that the phone's record isn't marked removed. It then returns a
   custom token for the same account with the claim `device: <device id>`, and the phone signs in with it. The claim
   stays in the sign-in's tokens as they refresh.
3. The rules allow the vault's contents only to a session whose device id names a record that exists and isn't
   removed. A phone may add its own record only with the session for that id.

A removal writes the new key's session check in the same transaction that marks the phone removed. So at that
moment the removed phone's session stops working, because its record is removed, and it can't get another under any
id, because the only key it holds no longer matches. Revoking refresh tokens instead would sign every phone out
and still let the lost phone sign in again with the same account.

A removed record can't be deleted while the vault exists; otherwise the lost phone could delete it and ask again
under the same id. Deleting the account doesn't need a session: a Google or Apple sign-in from the last five minutes
may delete the items, the vault record and then the phones' records. A phone session never counts as such a sign-in,
because a removed phone could have started one just before its removal.

A vault made before sessions has no session check. The first phone to ask sets it, from whatever key it holds. That
only matters for accounts made during testing; every new vault has one from the start.

**Deploying** needs the Blaze plan. Deploy the function and the rules together (`firebase deploy --only
functions,firestore:rules`), with an app build that has sessions, because the rules refuse older builds. The
functions' service account needs the Service Account Token Creator role on itself to create custom tokens.

## What the server can learn

Account email, sign-in provider, the phones on the account (a generic name, iOS or Android, when each was added and
last seen to within 6 hours, and when one was removed), how many items there are, their sizes and when they change. Never a
title, detail, person, date, photo or search, and never a key it can use.

## Open questions for the reviewer

- Is a six-digit code enough to compare, given each request lives 10 minutes and a person approves it by hand?

- Is 160 bits right for the recovery key, against the friction of 32 characters?
- Android's Block Store survives reinstall and device setup but not every reset; is that enough as the second way
  back, given the recovery key remains?
- Should signing out also remove the Keychain copy, at the cost of a harder sign-back-in?
- Items: the version is in the associated data, so the server can't replay an old box as a newer version or move a
  box to another item or account. It can still hold back new writes, show an older version with its own number, or
  hide an item. Is that acceptable for phase 1, or should a phone keep a signed list of what it last saw?
- Items: the later edit wins by the phones' own clocks, to the second. Box sizes show roughly how long an item is
  (no padding). Should boxes be padded to size buckets?

**Removing a phone**

- Phone sessions answer the earlier question of the lost phone's sign-in. But while the lost phone still held the
  key, before the removal, it could have added more phones of its own to the list, each with a valid tag. The list
  shows every phone, and the removal screen lets the person pick several. Should the screen point out phones added
  recently, or phones never seen since they were added?
- A vault from before sessions trusts the first phone that asks (above). Should the function refuse instead and
  make such accounts remove and re-add a phone?
- A fresh Google or Apple sign-in can delete the account's server copy without a phone session, and for five
  minutes could also read the sealed items. That needs the account's password, which could delete the account
  anyway; reading also needs a key that opens them. Is that acceptable, or should deletion go through the function?
- Items written before the removal under the previous key are still accepted until every phone has re-encrypted.
  After the removal only phones on the list can write, so the window ends at the removal. Should items still carry an
  author tag?
- App Check isn't enforced on the function yet; the proof is what protects it. Should it be enforced once App Check
  is in the apps?
- Removal needs the recovery key, because phones don't hold it. Someone who lost a phone and their recovery key must
  first make a new recovery key on a phone they still have. "New recovery key" doesn't ask for the phone's lock
  today; should it, since it's the gate to removal? Alternatively, an asymmetric recovery key would let phones seal
  under its public half without the person typing it.
- Any phone holding the vault key can remove any other, including one the person still has. Is that acceptable,
  given the recovery key and the phone's lock are both needed?
- The wipe on the removed phone deletes items it hadn't synced yet. Should it upload them first, under the new key it
  can't have, or is losing them the right trade?
- Phones that weren't vouched for (tag missing or stale) must be approved again after a removal. Should a removal also
  re-vouch phones that check in later under the old key, using the previous key, for a grace period?
- The iCloud Keychain copy is deleted at removal and comes back only when the person turns it on. Android's Block
  Store copy (PR #14) needs the same pause. Photo sync, when it lands, must move photo keys to the new vault key.
- Device names are generic ("iPhone", "Android phone") so the server learns no more than the platform. Is that enough
  for people to tell two phones apart, or should a phone send its model name?
