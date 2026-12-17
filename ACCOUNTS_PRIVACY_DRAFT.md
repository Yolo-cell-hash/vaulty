# Draft: privacy policy and store labels for accounts

**Status: draft for review. Nothing here is live.** Accounts are off by default (`--dart-define=ACCOUNTS=true`).
When accounts are turned on in a store build, fold section 1 into [PRIVACY.md](PRIVACY.md), use sections 2 and 3 in
App Store Connect and Play Console, and update [STORE_PRIVACY.md](STORE_PRIVACY.md) to match. Then delete this file.

This covers what is built today: sign-in, the sealed vault key and device approval. It does **not** cover item sync,
which isn't built yet. When encrypted item sync ships, revisit every section (marked ⚠️ where it will change).

What accounts add, from the code:

| Where | What | Who can read it |
|---|---|---|
| Firebase Authentication (Google) | User ID, email address, name (if Apple or Google shares it), which provider was used, sign-in times; for email accounts, a hash of the password and whether the email is confirmed | Us, through the Firebase console, and Google as our processor. Nobody can read the password back. |
| Firestore, `asia-south1` | `vaults/{uid}`: the vault key sealed under the recovery key (73 bytes), created and updated times | Only the signed-in account. Nobody, including us, can open the sealed key. |
| Firestore, `asia-south1` | `vaults/{uid}/requests/*`: a new phone's public key, a label ("An iPhone" or "An Android phone"), the time; after approval, the vault key sealed to that phone | Same as above. Deleted once used. |
| iCloud Keychain (iPhone) | A copy of the vault key | Apple's end-to-end encrypted keychain, in the person's own Apple account |
| Usage data | `signed_in` (with `method`), `signed_out`, `account_deleted` | As today. Not linked to the account: Vaulty never sets an Analytics user ID. |

---

## 1. Privacy policy (PRIVACY.md) changes

### Opening paragraph — replace

> Vaulty is a private notebook for facts and dates: sizes, codes, renewals, birthdays. Everything you save stays on
> your phone unless you choose to sign in, and even then we can't read your vault. Vaulty can send us usage data, such
> as which screens get opened, and you decide whether it does.

### "The short version" — replace the second bullet, add one

- Vaulty has no ads. An account is optional: without one, nothing changes and everything stays on your phone.
- If you sign in with Apple, Google or your email, we keep your email address, your name (if Apple or Google shares
  it) and an account ID, so you can use Vaulty on more than one phone. Your vault key is stored with us only in a sealed form
  that we can't open. See [Accounts](#accounts).

### New section, after "Permissions"

> ## Accounts
>
> You can use Vaulty without an account. Signing in is optional, and it's there so you can use Vaulty on more than one
> phone and get your vault back if you lose yours.
>
> **Signing in.** You sign in with Apple, Google, or your email and a password. We use Firebase Authentication, a
> Google service, to check who you are. Signing in only proves who you are; it never unlocks your vault by itself.
>
> **Email and password.** If you make an account with your email, Firebase sends you an email to confirm the address,
> and another if you ask to reset your password. Firebase stores your password only in a scrambled (hashed) form that
> nobody can read back, including us. Your password is never used to lock or unlock your vault.
>
> **What we keep about your account**
>
> - An account ID that Firebase creates.
> - Your email address. If you use Apple's **Hide My Email**, we only get the relay address Apple gives us.
> - Your name, if Apple or Google shares it. Apple only shares it the first time you sign in.
> - Which provider you used, and when you created the account and last signed in.
> - If you use email and a password: whether you've confirmed your email, and your password in hashed form.
>
> We use these only to run your account: to sign you in, to show you which account you're using, and to answer you if
> you write to us. We don't use them for marketing, and we don't link them to your usage data.
>
> **Your vault key.** Your vault is encrypted with a key made on your phone. When you sign in, Vaulty stores that key
> on our server only after locking it with your recovery key, which never leaves your hands. We can't open it, and
> neither can Google. The server is in India (Google Cloud, `asia-south1`). On iPhone, a copy of the key also goes to
> your iCloud Keychain, which Apple encrypts end to end.
>
> **Adding a phone.** A new phone asks to be approved. While it waits, our server holds the new phone's public key, the
> words "An iPhone" or "An Android phone", and the time. When you approve it from a phone that has your vault, that
> phone leaves the key there, locked so that only the new phone can open it. The request is deleted once it is used.
>
> ⚠️ **Your items.** Today your items stay on your phone even when you're signed in. (Update this paragraph when
> encrypted backup and sync ship.)
>
> **Signing out** removes the key from that phone. Your items on the phone stay.
>
> **Deleting your account.** Go to **You → Account → Delete account**. Vaulty asks you to confirm with Apple, Google
> or your password,
> then deletes your account and everything our server holds for it. If you signed in with Apple, Vaulty also tells
> Apple to stop its sign-in for Vaulty. Your items on the phone stay. You can also ask us to delete it at
> [ACCOUNT-DELETION-URL] or by email (see [Contact](#contact)).

### "What Vaulty stores, and where" — add a row

| What | Where it lives | Protection |
|---|---|---|
| If you sign in: account ID, email, name, sealed vault key | Firebase Authentication and Firestore (Google Cloud, India) | Encrypted in transit. The vault key is sealed with your recovery key, which we never see. |

And change "None of this is uploaded, synced or shared by Vaulty, with one exception" to "…with two exceptions: usage
data … and, if you sign in, your account (see [Accounts](#accounts))".

### "What we don't do" — replace the first bullet

- We do not sell or rent data. We share it only with Google, which runs Google Analytics, Firebase Authentication and
  Firestore for us.

### "Deleting your data" — replace the last paragraph

> Your vault itself is never stored with us. If you have an account, **You → Account → Delete account** deletes it and
> everything our server holds for it. To ask instead, use [ACCOUNT-DELETION-URL] or write to us.

### Placeholders to fill

- `[ACCOUNT-DELETION-URL]`: a public web page where someone can ask for their account to be deleted without the app.
  Play requires one for any app that allows account creation.
- `[Developer name]` and `privacy@YOUR-DOMAIN`, already in PRIVACY.md.
- The "Last updated" date.

---

## 2. Apple App Store: App Privacy (App Store Connect)

Keep everything already in STORE_PRIVACY.md, and **add**:

| Data type (Apple's category) | What it covers | Linked to the user? | Used for tracking? | Purpose |
|---|---|---|---|---|
| Contact Info → **Email Address** | Account email from Apple, Google or email sign-up | **Yes** | No | App Functionality |
| Contact Info → **Name** | Name, if Apple or Google shares it | **Yes** | No | App Functionality |
| Identifiers → **User ID** | Firebase account ID | **Yes** | No | App Functionality |

- The label then gains a **"Data Linked to You: Contact Info, Identifiers"** section. "Data Not Linked to You" stays as it is.
- The sealed vault key and device approval requests: Vaulty can't read them. ⚠️ Check Apple's current App Privacy
  guidance on end-to-end encrypted data before deciding not to declare them; if in doubt, declare
  **User Content → Other User Content**, linked, for App Functionality.
- ⚠️ When item sync ships, items uploaded (even encrypted) need the same check.
- Update `ios/Runner/PrivacyInfo.xcprivacy` to list `NSPrivacyCollectedDataTypeEmailAddress`,
  `NSPrivacyCollectedDataTypeName` and `NSPrivacyCollectedDataTypeUserID` (linked, not tracking, App Functionality),
  then compare with **Product → Archive → Generate Privacy Report**.

Also check before submitting:

- **Sign in with Apple** is offered on iPhone next to Google (guideline 4.8). Done in the app.
- **Account deletion in the app** (guideline 5.1.1(v)): You → Account → Delete account. Done in the app, including
  Apple token revocation.
- Review notes: tell App Review accounts are optional, and give them a way to see them (they need an ACCOUNTS=true build).

## 3. Google Play: Data safety (Play Console)

Change these answers:

| Question | New answer |
|---|---|
| Account creation | **My app allows users to create an account** → login via **Username and password** and **OAuth** (Apple and Google) |
| Delete account URL | `[ACCOUNT-DELETION-URL]` (required) |
| Do you provide a way for users to request that their data is deleted? | **Yes** (in the app and at the URL above) |

Add these data types:

| Data type | Collected | Shared | Ephemeral | Required | Purpose |
|---|---|---|---|---|---|
| Personal info → **Name** | Yes | No | No | **Optional** | Account management |
| Personal info → **Email address** | Yes | No | No | **Optional** | Account management |
| Personal info → **User IDs** | Yes | No | No | **Optional** | Account management |

- **Optional**, because the app works fully without signing in.
- **Not shared**: Google runs Firebase for us as a service provider.
- The sealed vault key and approval requests: ⚠️ Play's guidance treats end-to-end encrypted data the sender and
  recipient alone can read as not collected. Confirm it still says so before relying on it.
- ⚠️ Item sync will need a fresh look when it ships.

## 4. STORE_PRIVACY.md "Data flow" — rows to add

| Data | Leaves the device? |
|---|---|
| Account (only if signed in): ID, email, name, provider | To Firebase Authentication |
| Vault key | Only sealed under the recovery key, to Firestore; on iPhone also to iCloud Keychain |
| Device approval request | To Firestore: a public key, "An iPhone"/"An Android phone", a time; deleted after use |
