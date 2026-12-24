// Vaulty's paid plan, sold through Google Play and the App Store (BILLING.md).
// The stores take the money and decide who has paid. This checks each purchase
// with the store it came from and gives the account its room. The phone's word
// is never enough, and no card, price or name ever reaches it.
//
// purchases/{id}  one store subscription and the account using it. Server only.
//   { uid, store, product, active, until, renews, test, checked, due, ... }
//   `due` is `until` while the plan is active, else null: what the sweep reads.
// usage/{uid}     gains `quota` (bytes, read by storage.rules) while a plan is
//                 active, and `plan` for the app to show.
//
// A plan that ends takes nothing away: the photos stay, and new ones wait
// until there's room under the free quota again.

import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';

import { Environment, SignedDataVerifier } from '@apple/app-store-server-library';
import { getAuth } from 'firebase-admin/auth';
import { FieldValue, Timestamp, getFirestore } from 'firebase-admin/firestore';
import { defineInt, defineString } from 'firebase-functions/params';
import { GoogleAuth } from 'google-auth-library';

const GIB = 1024 * 1024 * 1024;
const DAY = 24 * 60 * 60 * 1000;

/// What each store product gives. Google Play has one subscription with a
/// monthly and a yearly base plan; the App Store has a product for each. The
/// ids are permanent once made in the stores, so they leave the app's name out.
/// The size must match Plan.quotaBytes in lib/services/plan.dart.
export const PLUS_QUOTA = 10 * GIB;
export const PRODUCTS = {
  google: { plus: { quota: PLUS_QUOTA } },
  apple: { plus_monthly: { quota: PLUS_QUOTA }, plus_yearly: { quota: PLUS_QUOTA } },
};

/// A renewal the App Store hasn't told us about yet keeps its plan this long
/// past the date. The app sends the new one when it's next opened.
export const LATE_DAYS = 3;

/// Times to ask Google about a purchase when news of it keeps being saved
/// meanwhile.
const ASKS = 5;

/// The app's id in both stores.
const STORE_APP_ID = defineString('STORE_APP_ID', { default: 'com.apex.vaulty.vaulty' });
/// The app's number in App Store Connect (App Information, "Apple ID"). Apple's
/// live notifications are refused until it's set.
const APPLE_APP_NUMBER = defineInt('APPLE_APP_NUMBER', { default: 0 });

const db = () => getFirestore();

/** Something wrong with a purchase, as opposed to with reaching the store. */
export class PurchaseError extends Error {
  /** @param {'invalid' | 'other_account'} reason */
  constructor(reason, message) {
    super(message ?? reason);
    this.reason = reason;
  }
}

// ── Which account a purchase was made for ────────────────────────────────

const TAG_NAMESPACE = 'b0a6b0f2-6f0e-4d0c-9a51-3f3a5b1f7c2e';

/**
 * The account tag the app attaches to a purchase: a version 5 UUID of the
 * account id, which the App Store requires to be a UUID. The stores can't turn
 * it back into the account. Same as `accountTag` in lib/services/billing.dart.
 */
export function accountTag(uid) {
  const hash = createHash('sha1').update(Buffer.from(TAG_NAMESPACE.replaceAll('-', ''), 'hex')).update(uid).digest();
  hash[6] = (hash[6] & 0x0f) | 0x50;
  hash[8] = (hash[8] & 0x3f) | 0x80;
  const h = hash.subarray(0, 16).toString('hex');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

// ── Google Play ──────────────────────────────────────────────────────────

const PLAY = 'https://androidpublisher.googleapis.com/androidpublisher/v3/applications';
let auth;

async function play(method, path) {
  auth ??= new GoogleAuth({ scopes: ['https://www.googleapis.com/auth/androidpublisher'] });
  const token = await auth.getAccessToken();
  const response = await fetch(`${PLAY}/${encodeURIComponent(STORE_APP_ID.value())}/purchases/${path}`, {
    method,
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: method === 'POST' ? '{}' : undefined,
    signal: AbortSignal.timeout(20000),
  });
  if (response.ok) return response.status === 204 ? null : response.json().catch(() => null);
  const text = await response.text();
  // 400 and 404: no such purchase in this app. 410: gone, long after it ended.
  if ([400, 404, 410].includes(response.status)) throw new PurchaseError('invalid', `Google Play ${response.status}`);
  // Anything else is ours or Google's to fix, and the caller tries again.
  throw new Error(`Google Play ${response.status}: ${text.slice(0, 300)}`);
}

/// The two stores, swapped for fakes in the tests.
export const stores = {
  google: {
    subscription: (token) => play('GET', `subscriptionsv2/tokens/${encodeURIComponent(token)}`),
    acknowledge: (product, token) =>
      play('POST', `subscriptions/${encodeURIComponent(product)}/tokens/${encodeURIComponent(token)}:acknowledge`),
  },
  apple: {
    transaction: (jws) => appleVerifier(jws).verifyAndDecodeTransaction(jws),
    renewal: (jws) => appleVerifier(jws).verifyAndDecodeRenewalInfo(jws),
    notification: (jws) => appleVerifier(jws).verifyAndDecodeNotification(jws),
  },
};

// Google's states that still have room. Canceled means it won't renew, but is
// paid up to its date. On hold, paused and expired have none.
const GOOGLE_ACTIVE = [
  'SUBSCRIPTION_STATE_ACTIVE',
  'SUBSCRIPTION_STATE_CANCELED',
  'SUBSCRIPTION_STATE_IN_GRACE_PERIOD',
];

/** A Play subscription as a purchases record, or throws if it isn't one of ours. */
export function readGoogle(sub, now) {
  const items = (sub?.lineItems ?? []).filter((i) => PRODUCTS.google[i.productId]);
  if (!items.length) throw new PurchaseError('invalid', 'not a Vaulty plan');
  const item = items.reduce((a, b) => (Date.parse(b.expiryTime ?? 0) > Date.parse(a.expiryTime ?? 0) ? b : a));
  const until = item.expiryTime ? Date.parse(item.expiryTime) : 0;
  return {
    product: item.productId,
    period: item.offerDetails?.basePlanId ?? null,
    pending: sub.subscriptionState === 'SUBSCRIPTION_STATE_PENDING',
    active: GOOGLE_ACTIVE.includes(sub.subscriptionState) && until > now.getTime(),
    until,
    renews: item.autoRenewingPlan?.autoRenewEnabled === true,
    test: sub.testPurchase != null,
    tag: sub.externalAccountIdentifiers?.obfuscatedExternalAccountId ?? null,
    acknowledged: sub.acknowledgementState === 'ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED',
    replaces: sub.linkedPurchaseToken ?? null,
  };
}

// ── The App Store ────────────────────────────────────────────────────────

/// Apple Root CA - G3, which signs every App Store purchase
/// (https://www.apple.com/certificateauthority/), and whether to ask Apple if a
/// certificate has been withdrawn.
const APPLE_ROOT = readFileSync(new URL('./certs/AppleRootCA-G3.pem', import.meta.url));
let trust = { roots: [APPLE_ROOT], online: true };
let verifiers = {};

/** For the tests, which sign with certificates of their own. */
export function setAppleTrust({ roots = [APPLE_ROOT], online = true } = {}) {
  trust = { roots, online };
  verifiers = {};
}

/**
 * Apple's own check of a signed purchase: the signature, the certificate chain
 * up to Apple's root, and that it's for this app. TestFlight and App Review buy
 * in the sandbox, so both environments count. Nothing else does: the library
 * doesn't check signatures for Xcode's local testing.
 */
function appleVerifier(jws) {
  const environment = appleEnvironment(jws);
  verifiers[environment] ??= new SignedDataVerifier(
    trust.roots,
    trust.online,
    environment,
    STORE_APP_ID.value(),
    APPLE_APP_NUMBER.value(),
  );
  return verifiers[environment];
}

/** Which environment a signed purchase says it's from. Not trusted until checked. */
export function appleEnvironment(jws) {
  let body;
  try {
    body = JSON.parse(Buffer.from(String(jws).split('.')[1], 'base64url').toString());
  } catch {
    throw new PurchaseError('invalid', 'not a signed purchase');
  }
  const environment = body?.environment ?? body?.data?.environment;
  if (environment !== Environment.PRODUCTION && environment !== Environment.SANDBOX) {
    throw new PurchaseError('invalid', `environment ${environment}`);
  }
  return environment;
}

/** Runs one of Apple's checks; a purchase that fails it is a [PurchaseError]. */
async function checkApple(check, jws) {
  try {
    return await check(jws);
  } catch (e) {
    if (e instanceof PurchaseError) throw e;
    // VerificationStatus.RETRYABLE_VERIFICATION_FAILURE: Apple's certificate
    // status couldn't be fetched just now.
    if (e?.status === 2) throw new Error('App Store check unavailable', { cause: e });
    throw new PurchaseError('invalid', `App Store check failed (${e?.status ?? e?.message})`);
  }
}

/** An App Store transaction, with what a notification adds, as a purchases record. */
export function readApple(t, now, { renewal, ended = false } = {}) {
  if (!PRODUCTS.apple[t?.productId] || !t.originalTransactionId) {
    throw new PurchaseError('invalid', 'not a Vaulty plan');
  }
  const until = Math.max(t.expiresDate ?? 0, renewal?.gracePeriodExpiresDate ?? 0);
  return {
    product: t.productId,
    period: t.productId === 'plus_yearly' ? 'yearly' : 'monthly',
    pending: false,
    active: !ended && t.revocationDate == null && until > now.getTime(),
    revoked: t.revocationDate != null,
    until,
    // Only notifications carry it. Null: not known yet.
    renews: renewal ? renewal.autoRenewStatus === 1 : null,
    test: t.environment !== Environment.PRODUCTION,
    tag: t.appAccountToken?.toLowerCase() ?? null,
    bought: t.purchaseDate ?? 0,
    signed: Math.max(t.signedDate ?? 0, renewal?.signedDate ?? 0),
  };
}

// ── Purchase records ─────────────────────────────────────────────────────

// A Play token is too long and too free-form to be a document id.
const googleId = (token) => `google_${createHash('sha256').update(token).digest('hex')}`;
const appleId = (original) => `apple_${original}`;

/**
 * Whether [next] is older news than the [old] record. Apple's are signed notes
 * that can arrive in any order, or be sent again by a phone: an earlier period,
 * or an older note about the same one (from before a refund, say), changes
 * nothing. Google's answers don't say how old they are: [updateGoogle] asks
 * again instead.
 */
function stale(old, next) {
  if (!old || next.store === 'google') return false;
  if (next.bought !== old.bought) return next.bought < old.bought;
  return next.signed < old.signed;
}

function document(uid, next, old) {
  const { pending, acknowledged, replaces, revoked, checked, ...record } = next;
  // The phone's copy of an App Store purchase doesn't say whether it renews or
  // has a grace period, so keep what a notification said about the same period.
  if (old && next.store === 'apple' && next.renews === null && old.bought === next.bought) {
    record.renews = old.renews ?? null;
    record.until = Math.max(next.until, old.until.toMillis());
    record.active = !revoked && record.until > checked;
  }
  const until = Timestamp.fromMillis(record.until);
  return { ...record, uid, until, due: record.active ? until : null, checked: Timestamp.fromMillis(checked) };
}

/** The plan an account's records add up to, as fields of usage/{uid}. */
function planFields(records) {
  if (!records.length) return { quota: FieldValue.delete(), plan: FieldValue.delete() };
  const active = records.filter((r) => r.active);
  const best = (active.length ? active : records).reduce((a, b) => (b.until.toMillis() > a.until.toMillis() ? b : a));
  const quotas = active.map((r) => PRODUCTS[r.store][r.product]?.quota ?? 0);
  return {
    quota: active.length ? Math.max(...quotas) : FieldValue.delete(),
    plan: {
      store: best.store,
      period: best.period,
      active: best.active,
      until: best.until,
      renews: best.renews ?? null,
    },
  };
}

/** Whether a record is still as it was in the snapshot [before]. */
const unchanged = (before, now) =>
  before.exists === now.exists && (!now.exists || before.updateTime.isEqual(now.updateTime));

/**
 * Saves what a store said about one subscription, and gives its account the
 * room that adds up to.
 *
 * [claim] is a signed-in phone asking for it: { uid, restore }. Without it
 * (a notification, the sweep) only a subscription already in use is updated.
 * One subscription is one account's at a time. It's free again when that
 * account is deleted.
 *
 * [before] is the record from before the store was asked. If it has changed
 * since, [next] may be older than what's there: nothing is saved, and the
 * status is 'overtaken'.
 */
async function save(id, next, { claim, before } = {}) {
  const ref = db().doc(`purchases/${id}`);
  const result = await db().runTransaction(async (tx) => {
    const seen = await tx.get(ref);
    if (before && !unchanged(before, seen)) return { status: 'overtaken' };
    const old = seen.exists ? seen.data() : null;
    if (!old && !claim) return { status: 'unknown' };
    if (old && claim && old.uid !== claim.uid) throw new PurchaseError('other_account');
    // Bought for another account and not in use: take it only when asked to
    // (Restore purchases), not because this phone happens to hold it.
    if (!old && next.tag && next.tag !== accountTag(claim.uid) && !claim.restore) {
      throw new PurchaseError('other_account');
    }
    if (next.pending) return { status: 'pending' };
    const uid = old?.uid ?? claim.uid;
    const records = await tx.get(db().collection('purchases').where('uid', '==', uid));
    const kept = stale(old, next) ? old : document(uid, next, old);
    const replaced = next.replaces ? googleId(next.replaces) : null;
    const others = records.docs.filter((d) => d.id !== id && d.id !== replaced).map((d) => d.data());

    if (kept !== old) tx.set(ref, kept);
    // A plan change or a re-subscribe on Play is a new purchase in place of the old.
    if (replaced && records.docs.some((d) => d.id === replaced)) tx.delete(db().doc(`purchases/${replaced}`));
    tx.set(
      db().doc(`usage/${uid}`),
      { bytes: FieldValue.increment(0), ...planFields([kept, ...others]), updated: FieldValue.serverTimestamp() },
      { merge: true },
    );
    return { status: kept.active ? 'active' : 'ended' };
  });
  // A phone stays signed in for up to an hour after its account is deleted, so
  // this can come after the clean-up (clearAccount in index.js) let go of the
  // purchase. Let go again, or nobody else could use it.
  if (claim && (await accountGone(claim.uid))) {
    await releasePurchases(claim.uid);
    throw new PurchaseError('invalid', 'account deleted');
  }
  return result;
}

const accountGone = async (uid) => (await getAuth().getUsers([{ uid }])).notFound.length > 0;

/**
 * Asks Google Play about a subscription and saves the answer. Two questions at
 * once can be answered in either order, so an answer only counts when nothing
 * was saved since before it was asked for. Otherwise Google is asked again.
 */
export async function updateGoogle(token, { claim, now = new Date() } = {}) {
  const id = googleId(token);
  let next, result;
  for (let asks = 0; !result || result.status === 'overtaken'; asks++) {
    // The caller tries again later.
    if (asks === ASKS) throw new Error('purchase kept changing while Google Play was asked');
    const before = await db().doc(`purchases/${id}`).get();
    const sub = await stores.google.subscription(token);
    next = { store: 'google', token, checked: now.getTime(), ...readGoogle(sub, now) };
    result = await save(id, next, { claim, before });
  }
  // Google refunds a purchase nobody acknowledges within three days. Only once
  // an account has it, so a purchase that gave nobody room is refunded.
  if (result.status === 'active' && !next.acknowledged) {
    try {
      await stores.google.acknowledge(next.product, token);
    } catch (e) {
      // The app acknowledges it as well, and asks again when it's next opened.
      console.error('purchase not acknowledged', e);
    }
  }
  return result;
}

/** Checks a signed App Store purchase and saves it. */
export async function updateApple(jws, { claim, now = new Date(), renewalJws, ended } = {}) {
  const t = await checkApple(stores.apple.transaction, jws);
  const renewal = renewalJws ? await checkApple(stores.apple.renewal, renewalJws) : undefined;
  const next = { store: 'apple', checked: now.getTime(), ...readApple(t, now, { renewal, ended }) };
  return save(appleId(t.originalTransactionId), next, { claim });
}

/** A phone's purchase, for the account signed in on it. */
export async function claimPurchase(uid, { store, purchase, restore } = {}, now = new Date()) {
  if (typeof purchase !== 'string' || !purchase || purchase.length > 20000) throw new PurchaseError('invalid');
  const claim = { uid, restore: restore === true };
  if (store === 'google') return updateGoogle(purchase, { claim, now });
  if (store === 'apple') return updateApple(purchase, { claim, now });
  throw new PurchaseError('invalid', 'unknown store');
}

/**
 * Lets go of a deleted account's purchases, so its owner can use them on a new
 * one. In one go: with two clean-ups at once, the slower one could otherwise
 * delete a purchase that another account has taken over by then.
 */
export async function releasePurchases(uid) {
  await db().runTransaction(async (tx) => {
    const mine = await tx.get(db().collection('purchases').where('uid', '==', uid));
    for (const d of mine.docs) tx.delete(d.ref);
  });
}

// ── News from the stores ─────────────────────────────────────────────────

/** A Google Play notification: a hint to ask Google again, nothing more. */
export async function googleNotified(message, now = new Date()) {
  if (message?.packageName && message.packageName !== STORE_APP_ID.value()) return 'other app';
  const token = message?.subscriptionNotification?.purchaseToken ?? message?.voidedPurchaseNotification?.purchaseToken;
  if (!token) return 'nothing to do';
  try {
    return (await updateGoogle(token, { now })).status;
  } catch (e) {
    // Not a plan, or gone: asking again gives the same answer.
    if (e instanceof PurchaseError) return e.message;
    throw e;
  }
}

/** An App Store notification, signed by Apple and holding the latest purchase. */
export async function appleNotified(signedPayload, now = new Date()) {
  const note = await checkApple(stores.apple.notification, signedPayload);
  const jws = note.data?.signedTransactionInfo;
  if (!jws) return 'nothing to do';
  const ended = ['EXPIRED', 'GRACE_PERIOD_EXPIRED', 'REFUND', 'REVOKE'].includes(note.notificationType);
  try {
    return (await updateApple(jws, { now, renewalJws: note.data.signedRenewalInfo, ended })).status;
  } catch (e) {
    if (e instanceof PurchaseError) return e.message;
    throw e;
  }
}

/**
 * Plans past their date that still count as active, for when a notification
 * went missing: asks Google again, and ends an App Store plan [LATE_DAYS]
 * after its date (the phone brings a renewal when the app is next opened).
 */
export async function sweepPlans(now) {
  const late = await db().collection('purchases').where('due', '<', Timestamp.fromDate(now)).get();
  let ended = 0;
  for (const doc of late.docs) {
    const old = doc.data();
    try {
      let status;
      if (old.store === 'google') {
        status = await updateGoogle(old.token, { now }).then(
          (r) => r.status,
          (e) => {
            if (e instanceof PurchaseError) return end(doc, now);
            throw e;
          },
        );
      } else if (old.until.toMillis() < now.getTime() - LATE_DAYS * DAY) {
        status = await end(doc, now);
      }
      if (status === 'ended') ended++;
    } catch (e) {
      console.error('plan not checked', doc.id, e);
    }
  }
  return ended;
}

/** Ends a plan on its date, without news from the store. Not if some came since [before] was read. */
async function end(before, now) {
  const old = before.data();
  const next = { ...old, active: false, renews: false, until: old.until.toMillis(), checked: now.getTime() };
  return (await save(before.id, next, { before })).status;
}
