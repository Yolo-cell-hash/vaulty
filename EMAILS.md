# Account emails

Five emails about someone's account, sent by [Cloud Functions](functions/README.md). **They're off.** While `EMAILS_ON`
in [email.js](functions/email.js) is `false`, a deploy leaves them out and asks for nothing.

| Email | Function | Sent when |
|---|---|---|
| Your vault is ready | `email-welcome` | A vault is first made, so after the address is confirmed. Asks them to save the recovery key. |
| A new phone asked to open your vault | `email-newPhone` | A phone without the vault asks to be approved |
| Your vault was opened in a browser | `email-openedOnComputer` | A phone approves a browser |
| Your recovery key was replaced | `email-recoveryKeyReplaced` | A new recovery key takes over, including the one the app makes by itself when it was closed before the first was saved |
| Your Vaulty account was deleted | `email-accountDeleted` | The account is gone |

Firebase sends the confirmation and password reset emails itself.

## Rules they keep

- **Nothing from the vault.** The server can't read titles or dates, so there can be no "your passport expires" email.
- **About the account only.** The privacy policy says addresses aren't used for marketing. News or tips would need an
  opt-in and a new policy.
- **No links, images or open tracking.** Keep click and open tracking off in Resend too.
- **Confirmed addresses only:** the link was opened, or Apple or Google vouches for it.
- **Only words we wrote.** The asking phone or browser picks its own name, so names the app doesn't use become
  "A phone" or "a browser".
- **At most 5 of a kind a day** for each account, counted at `emailsSent/{uid}` (only the server can reach it; cleared by
  the daily sweep and with the account).
- **Once each.** Failed sends are tried again for up to an hour, with an id that stops Resend sending one twice.

The words are in [messages.js](functions/messages.js).

## Before turning them on

1. **Domain:** pick one Vaulty can send from. In [Resend](https://resend.com/domains), add it and put the DNS records
   it shows at the domain's registrar.
2. **Hide My Email:** register the same domain with Apple, or those people get nothing. Apple Developer → Certificates,
   Identifiers & Profiles → Services → Sign in with Apple for Email Communication
   ([Apple's steps](https://developer.apple.com/help/account/capabilities/configure-private-email-relay-service/)).
3. **Privacy policy**, live before the first email. In [PRIVACY.md](PRIVACY.md):
   - "What we keep about your account" says what the address is used for. Add: "and to email you about your account:
     when your vault is made, when a phone or browser asks for it or opens it, when its recovery key changes, and when
     the account is deleted".
   - "Who we share it with" says only Google. Add Resend, which gets the address and the email.
   - "How long we keep it": add the email count (cleared after its day ends), and Resend's copies (30 days on its free
     plan, [as listed](https://resend.com/pricing) in December 2026).
   - "Where your data is stored": add where Resend keeps it, from its data processing terms.

   Then check [STORE_PRIVACY.md](STORE_PRIVACY.md) still matches.
4. **Sender:** add `EMAIL_FROM=Vaulty <hello@your-domain>` to `functions/.env.vaulty-e33af`. Use an address someone
   reads, since people will reply.
5. **Key:** make a Resend API key that can only send, then store it (it asks for the key, and keeps it in Secret
   Manager, never in the repo):

   ```bash
   firebase functions:secrets:set RESEND_API_KEY --project vaulty-e33af
   ```

6. **App:** release the version with Change password on the Account page first. The new phone email sends people there.
7. **Switch:** set `EMAILS_ON` to `true` in [email.js](functions/email.js), then deploy. Say yes when it asks about
   retrying failed functions.

   ```bash
   firebase deploy --only functions --project vaulty-e33af
   ```

8. **Check with testmail:** sign up in the app with a testmail.app address, and go through all five.

Resend's free plan sends 100 emails a day and 3,000 a month. Past that, emails are dropped and the function logs show
`daily_quota_exceeded`. People who already have a vault don't get the welcome.

To stop, set `EMAILS_ON` back to `false` and deploy again. It asks before deleting the five functions.

## Test

`npm test` in `functions` runs them on the emulators ([email.test.mjs](functions/test/email.test.mjs)). From an emulator,
email only ever goes to the tests' own inbox on that computer. The wording and sending rules need no emulator:

```bash
node --test test/messages.test.mjs
```
