# Inviting a friend

Everyone starts with 250 MB for photos and documents. When a friend signs up with your code, **you both get twice that**,
once each. The app never says how many megabytes it is, only how full storage is and that it doubles.

## How it works

1. **You → Account → Invite a friend** ([invite_screen.dart](lib/screens/invite_screen.dart)) makes the account's code
   the first time it's opened. **Share your code** opens the phone's share sheet with a short message, the website's
   address and the code.
2. The friend taps **I have an invite code** on the sign-up step, or enters it later on the Invite a friend screen. They can
   paste the whole message. A code typed before signing up is kept on the phone until the server has had it, and only
   for the account that signed up with it. If it turns out to be wrong, the app says so on the home screen.
3. It counts once the friend's account is confirmed and has **3 memories** saved. The `itemSaved` function sees to it.
4. The server adds the room to both accounts (`usage/{uid}.bonus`). [storage.rules](storage.rules) and the app both read
   it, and photos that were waiting for room go up by themselves.

Rules worth knowing:

- **It doubles once.** An account has 250 MB or 500 MB, however many friends it invites and whichever side it was on. A
  friend still gets theirs from someone who's already doubled.
- **A code works in an account's first 30 days**, and an account can enter one code.
- **The server decides everything.** A changed app can't give itself room, or look up whose code is whose.
- **A paid plan replaces the free room while it lasts** ([BILLING.md](BILLING.md)). When it ends, the doubled room is
  still there.
- **Deleting an account** deletes its code and takes its name off its friends' records. Both keep the room they have.

Someone can still make a second account with another email address to double their own room. The three memories make that
a chore, and it only works once, so the most it can cost is 250 MB an account.

## Where it lives

| What | Where |
|---|---|
| The rules, the numbers and the code's letters | [functions/invites.js](functions/invites.js) |
| Codes: `invites/{code}` → `{ uid }` | Firestore, server only |
| Who used one: `referrals/{uid}` → `{ inviter, at, counted }` | Firestore, server only |
| What the app shows: `usage/{uid}.invite` → `{ code, until, used }` | Firestore, read by its owner |
| The app's side | [invites.dart](lib/services/invites.dart), [invite_state.dart](lib/state/invite_state.dart) |

The free size is set in three places that have to match: `FREE_QUOTA` in `functions/invites.js`, `PhotoSync.defaultQuota`
and [storage.rules](storage.rules). The tests check that they do.

## Going live

Deploy the functions and rules **before** releasing an app build that has the screen:

```bash
firebase deploy --only functions,firestore:rules,storage --project vaulty-e33af
```

That's also when existing accounts go from 500 MB to 250 MB. Nothing is deleted: an account with more than that keeps its
photos, and new ones wait on the phone until there's room.

The message links to the website, so the website needs its store links first. The code isn't in the link: the friend types
or pastes it.
