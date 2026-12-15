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
| Device key pair | X25519 | On each device | That device's secure storage | Handing the vault key to a new device |

The local SQLCipher database and photo keys stay as they are, and never leave the phone.

## Algorithms

- **Encryption:** XChaCha20-Poly1305 (AEAD) with a random 24-byte nonce for every seal. Random nonces are safe at
  this size; no counters to keep in step across devices.
- **Key from the recovery key:** HKDF-SHA256. The recovery key is 160 random bits, so no slow password hash is
  needed; Argon2id is reserved for anything a person makes up.
- **Device handover (next step):** X25519 key agreement, then HKDF-SHA256, then XChaCha20-Poly1305.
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

**Recovery key as shown:** 32 Crockford base32 characters in eight groups of four, for example
`7K2M-QX4D-…`. Reading it back ignores case, spaces and dashes, reads `I`/`L` as `1` and `O` as `0`, and rejects
anything else. A wrong key fails the AEAD tag check, so there's no separate checksum to leak information.

**Derived wrapping key:** `HKDF-SHA256(ikm = recovery key bytes, salt = "vaulty/v1/recovery-salt", info =
"vaulty/v1/recovery-wrap", length = 32)`.

## Flows

1. **First sign-in:** make the vault key and recovery key; save the vault key on the device and to the Keychain copy;
   seal the vault key under the recovery key and upload that box; show the recovery key once and ask for its last
   group back.
2. **New device:** approve from an existing device (next step), else restore from the Keychain copy, else ask for the
   recovery key and open the box from the server.
3. **Lost device removed:** make a new vault key, re-seal the item keys (not the items), seal the new vault key under
   the recovery key again, and hand it to the remaining devices.
4. **Sign out:** delete the device copy of the vault key. The Keychain copy stays, so signing back in is easy.
5. **Delete account:** delete every box on the server; delete the device copy and the Keychain copy.

## What the server can learn

Account email, sign-in provider, device list, how many items there are, their sizes and when they change. Never a
title, detail, person, date, photo or search, and never a key it can use.

## Open questions for the reviewer

- Is 160 bits right for the recovery key, against the friction of 32 characters?
- Android's Block Store survives reinstall and device setup but not every reset; is that enough as the second way
  back, given the recovery key remains?
- Should signing out also remove the Keychain copy, at the cost of a harder sign-back-in?
