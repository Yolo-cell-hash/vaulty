# Paid plan

**Vaulty Plus** gives an account 10 GB for photos and documents instead of 250 MB, or of 500 MB after an invitation
([INVITES.md](INVITES.md)). Nothing else in Vaulty is paid.
Google Play takes the payment on Android and the App Store on iPhone. Prices are set in the stores, never in the code.

It's **off** until a build is made with `--dart-define=BILLING=true` (`Billing.enabled`). Without it the app shows no
trace of the plan and never talks to either store about purchases.

## How it works

1. **You → Account → Get more room** ([plan_screen.dart](lib/screens/plan_screen.dart)) shows the store's own prices.
2. The person pays in the store's sheet. The purchase carries a one-way code made from the account ID (`accountTag`).
3. The app sends the store's proof of purchase to the `checkPurchase` function ([billing.js](functions/billing.js)),
   which asks Google about it, or checks Apple's signature. The phone's word is never enough.
4. The function writes the account's room to `usage/{uid}.quota`. [storage.rules](storage.rules) and the app both read it.
5. The stores tell the server about renewals, cancellations and refunds (`playNotification`, `appStoreNotification`), and
   a daily check catches any that went missing.

Rules worth knowing:

- **Nothing is deleted when a plan ends.** Photos and PDFs stay; new ones wait on the phone until there's room.
- **One purchase, one account.** A second account can't use it until the first is deleted. **Restore purchases** can move
  one that no account is using.
- **Paid, but the server can't be reached:** the app keeps the purchase unfinished and tries again by itself. If no account
  ever gets it, Google refunds it after three days.
- **Deleting an account doesn't cancel the subscription.** Only the store can; the app says so before deleting.
- **Switching between monthly and yearly:** on iPhone, in the App Store's subscription settings. On Android the app has no
  switch yet: cancel, then pick the other once the paid time is over.

## Before you start

**Settle the app's name and ID first.** The store products, the iOS client ID for Google sign-in and `STORE_APP_ID` all
belong to one app ID, and an ID can't be changed after publishing. The product IDs below leave the app's name out on
purpose, because they're permanent too. The name people see (`Plan.name`) can change any time.

## Google Play

1. **Payments profile:** Play Console → set up a payments profile and link it to the developer account.
2. **Upload a build** to any track, internal testing included. Play only lets you create products after it has seen a build
   with its billing library, which every build now has.
3. **Monetize with Play → Products → Subscriptions → Create subscription:** product ID `plus`, with two auto-renewing base
   plans, `monthly` (1 month) and `yearly` (1 year). Set the prices per country and activate both. The app ignores
   discount offers for now.
4. **Let the server ask about purchases:**
   - Turn on the [Google Play Developer API](https://console.developers.google.com/apis/api/androidpublisher.googleapis.com/)
     in the `vaulty-e33af` project.
   - Find the account the functions run as: Google Cloud console → Cloud Run → `checkpurchase` → Security. By default
     it's `483402433543-compute@developer.gserviceaccount.com`.
   - Play Console → **Users and permissions → Invite new users**: that address, with *View financial data, orders, and
     cancellation survey responses* and *Manage orders and subscriptions*.
5. **Notifications** (after the first deploy, which creates the topic):
   - Google Cloud console → Pub/Sub → `play-billing` → Permissions: add
     `google-play-developer-notifications@system.gserviceaccount.com` as **Pub/Sub Publisher**.
   - Play Console → **Monetize with Play → Monetization setup → Real-time developer notifications**: turn them on, topic
     `projects/vaulty-e33af/topics/play-billing`, *Subscriptions and voided purchases only*. Send a test notification.

## App Store

1. **Business:** sign the Paid Apps agreement, and add tax and bank details. Join the
   [Small Business Program](https://developer.apple.com/app-store/small-business-program/) for the 15% rate; it isn't
   automatic.
2. **Subscriptions:** create one group, then two products in it at the same level: `plus_monthly` (1 month) and
   `plus_yearly` (1 year). Set prices per country. The first ones are reviewed together with an app version.
3. **App Information → Apple ID** (a number): put it in `APPLE_APP_NUMBER` in
   [functions/.env.vaulty-e33af](functions/.env.vaulty-e33af). Until then Apple's live notifications are refused.
4. **App Information → App Store Server Notifications:** version 2, with the address the deploy prints for
   `appStoreNotification`, for both production and sandbox.
5. **Leave Family Sharing off** for both products. A family member's copy would count as a second account using one
   purchase.

## Deploy

Before the build that sells the plan reaches anyone. An older app is unaffected.

```bash
firebase deploy --only functions,storage --project vaulty-e33af
```

## Before selling it

Neither store has been tried for real yet. The tests cover the app and the server with stand-ins for both stores, and
Apple's signature check with certificates of our own. With the products set up and a build made with `BILLING=true`, check
on a real phone from an internal test track and from TestFlight, using a test account:

- [ ] Prices show in the right currency, and match the stores.
- [ ] Buying monthly and yearly turns the plan on within seconds, and the storage bar drops.
- [ ] Closing the store's sheet leaves everything as it was.
- [ ] Turning on airplane mode right after paying: the plan turns on by itself once back online.
- [ ] Cancelling in the store changes "Renews on" to "Ends on".
- [ ] Letting a test plan run out (test subscriptions renew in minutes) brings the free room back and deletes nothing.
- [ ] Refunding from the store's console ends the plan.
- [ ] Restore purchases after reinstalling.
- [ ] Restore from a second Vaulty account says the plan is in use.
- [ ] A slow payment method (Play's test cards include one) shows "Waiting for your payment".

Then update the stores' privacy answers ([STORE_PRIVACY.md](STORE_PRIVACY.md)), have the lawyer read section 7 of
[TERMS.md](TERMS.md), and register the two new analytics details ([ANALYTICS.md](ANALYTICS.md)).

## Changing the size

Three places, and a test fails if the first two differ: `PLUS_QUOTA` in [billing.js](functions/billing.js), `Plan` in
[plan.dart](lib/services/plan.dart), and the store descriptions. Never make it smaller for people already paying.
