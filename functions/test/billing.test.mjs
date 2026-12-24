// Runs functions/billing.js on the emulators: what a purchase gives an account,
// who may use it, and how it ends. Google Play and the App Store are fakes
// here, except Apple's signature check, which runs for real on certificates
// made below. Nothing here touches the stores or the real project.
import { after, before, beforeEach, test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { X509Certificate, createPrivateKey, sign } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';

process.env.FIREBASE_CONFIG ??= JSON.stringify({ projectId: 'demo-vaulty', storageBucket: 'demo-vaulty.appspot.com' });
process.env.PHOTO_BUCKET ??= 'demo-vaulty.appspot.com';
process.env.STORE_APP_ID ??= 'com.apex.vaulty.vaulty';
process.env.APPLE_APP_NUMBER ??= '1234567890';
const fn = await import('../index.js');
const billing = await import('../billing.js');
const { getAuth } = await import('firebase-admin/auth');
const { getFirestore } = await import('firebase-admin/firestore');

const { PLUS_QUOTA, PurchaseError, accountTag, claimPurchase, googleNotified, appleNotified, releasePurchases, stores, sweepPlans } = billing;
const FREE = 250 * 1024 * 1024;
const DAY = 24 * 60 * 60 * 1000;
const NOW = new Date('2027-01-10T12:00:00Z');
const later = (days) => new Date(NOW.getTime() + days * DAY);

const db = () => getFirestore();
const usage = async (uid) => (await db().doc(`usage/${uid}`).get()).data();
const purchases = async () => (await db().collection('purchases').get()).docs.map((d) => d.data());
const refused = (reason) => (e) => e instanceof PurchaseError && e.reason === reason;
const rules = (name) => readFileSync(fileURLToPath(new URL(`../../${name}`, import.meta.url)), 'utf8');

// ── A pretend Google Play ──
let play;
let acknowledged;
const realStores = { google: { ...stores.google }, apple: { ...stores.apple } };
const playSub = (uid, { state = 'ACTIVE', until = later(30), renews = true, ...more } = {}) => ({
  subscriptionState: `SUBSCRIPTION_STATE_${state}`,
  acknowledgementState: 'ACKNOWLEDGEMENT_STATE_PENDING',
  externalAccountIdentifiers: uid ? { obfuscatedExternalAccountId: accountTag(uid) } : undefined,
  lineItems: [
    {
      productId: 'plus',
      expiryTime: until.toISOString(),
      autoRenewingPlan: { autoRenewEnabled: renews },
      offerDetails: { basePlanId: 'monthly' },
    },
  ],
  ...more,
});

// ── A pretend App Store: a "signed" purchase is its JSON ──
const signed = (o) => JSON.stringify(o);
const appleBuy = (uid, { bought = NOW, until = later(30), signedDate = bought, ...more } = {}) => ({
  environment: 'Production',
  bundleId: 'com.apex.vaulty.vaulty',
  productId: 'plus_monthly',
  originalTransactionId: '9001',
  purchaseDate: bought.getTime(),
  expiresDate: until.getTime(),
  signedDate: signedDate.getTime(),
  appAccountToken: uid ? accountTag(uid).toUpperCase() : undefined,
  ...more,
});
const note = (notificationType, transaction, renewal) =>
  signed({
    notificationType,
    data: { signedTransactionInfo: signed(transaction), signedRenewalInfo: renewal && signed(renewal) },
  });

let env;
before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-vaulty',
    firestore: { rules: rules('firestore.rules') },
    storage: { rules: rules('storage.rules') },
  });
  for (const uid of ['b1', 'b2', 'b3']) await getAuth().createUser({ uid, email: `${uid}@example.com` });
});

beforeEach(async () => {
  for (const name of ['purchases', 'usage']) await db().recursiveDelete(db().collection(name));
  play = {};
  acknowledged = [];
  stores.google.subscription = async (token) => {
    if (play[token] instanceof Error) throw play[token];
    if (!play[token]) throw new PurchaseError('invalid', 'Google Play 404');
    return play[token];
  };
  stores.google.acknowledge = async (product, token) => {
    acknowledged.push(`${product}/${token}`);
    play[token].acknowledgementState = 'ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED';
  };
  for (const kind of ['transaction', 'renewal', 'notification']) stores.apple[kind] = async (jws) => JSON.parse(jws);
});

after(async () => {
  await env?.cleanup();
  for (const uid of ['b1', 'b2', 'b3']) await getAuth().deleteUser(uid).catch(() => {});
});

const buyOnPlay = (uid, token = 't1', sub = playSub(uid)) => {
  play[token] = sub;
  return claimPurchase(uid, { store: 'google', purchase: token }, NOW);
};
const buyOnApple = (uid, t = appleBuy(uid), more = {}) =>
  claimPurchase(uid, { store: 'apple', purchase: signed(t), ...more }, NOW);

test('the account tag is a version 5 UUID and matches the app', () => {
  // The same value as in test/billing_test.dart.
  assert.equal(accountTag('u1'), readFileSync(fileURLToPath(new URL('../../test/fixtures/account_tag_u1.txt', import.meta.url)), 'utf8').trim());
  assert.match(accountTag('b1'), /^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
  assert.notEqual(accountTag('b1'), accountTag('b2'));
});

test('a Play purchase gives the account its room, and is acknowledged once', async () => {
  assert.deepEqual(await buyOnPlay('b1'), { status: 'active' });
  const u = await usage('b1');
  assert.equal(u.quota, PLUS_QUOTA);
  assert.equal(u.bytes, 0);
  assert.equal(u.plan.active, true);
  assert.equal(u.plan.store, 'google');
  assert.equal(u.plan.period, 'monthly');
  assert.equal(u.plan.renews, true);
  assert.equal(u.plan.until.toMillis(), later(30).getTime());
  assert.deepEqual(acknowledged, ['plus/t1']);
  assert.deepEqual(await claimPurchase('b1', { store: 'google', purchase: 't1' }, NOW), { status: 'active' });
  assert.equal(acknowledged.length, 1);
});

test('an App Store purchase gives the account its room and keeps its photo count', async () => {
  await db().doc('usage/b1').set({ bytes: 12345 });
  assert.deepEqual(await buyOnApple('b1'), { status: 'active' });
  const u = await usage('b1');
  assert.equal(u.quota, PLUS_QUOTA);
  assert.equal(u.bytes, 12345);
  assert.equal(u.plan.renews, null);
});

test('storage.rules lets a paying account past the free quota, and not past its own', async () => {
  const id = (n) => `3f2b8c1e-1a2b-4c3d-9e8f-${String(n).padStart(12, '0')}`;
  const put = (uid, n) =>
    env.authenticatedContext(uid).storage('gs://demo-vaulty.appspot.com').ref(`vaults/${uid}/photos/${id(n)}`)
      .put(new Uint8Array(5000), { contentType: 'application/octet-stream' });
  await db().doc('usage/b1').set({ bytes: FREE });
  await assertFails(put('b1', 1));
  await buyOnPlay('b1');
  await assertSucceeds(put('b1', 2));
  await db().doc('usage/b1').set({ bytes: PLUS_QUOTA - 4999 }, { merge: true });
  await assertFails(put('b1', 3));
  // Paid before the first photo, so there's a plan and no count yet.
  await db().doc('usage/b2').set({ quota: PLUS_QUOTA });
  await assertSucceeds(put('b2', 4));
});

test('the app reads its plan but never writes it, and never sees purchases', async () => {
  await buyOnPlay('b1');
  const mine = env.authenticatedContext('b1').firestore();
  await assertSucceeds(mine.doc('usage/b1').get());
  await assertFails(mine.doc('usage/b1').set({ quota: 1e15 }, { merge: true }));
  await assertFails(mine.collection('purchases').where('uid', '==', 'b1').get());
  await assertFails(mine.doc('purchases/google_x').set({ uid: 'b1', active: true }));
});

test('a payment still going through gives nothing and is not acknowledged', async () => {
  assert.deepEqual(await buyOnPlay('b1', 't1', playSub('b1', { state: 'PENDING' })), { status: 'pending' });
  assert.equal(await usage('b1'), undefined);
  assert.deepEqual(acknowledged, []);
  play.t1 = playSub('b1');
  assert.deepEqual(await claimPurchase('b1', { store: 'google', purchase: 't1' }, NOW), { status: 'active' });
});

test('made-up purchases and other products are refused', async () => {
  await assert.rejects(claimPurchase('b1', { store: 'google', purchase: 'nope' }, NOW), refused('invalid'));
  await assert.rejects(claimPurchase('b1', { store: 'paypal', purchase: 'x' }, NOW), refused('invalid'));
  await assert.rejects(claimPurchase('b1', { store: 'google' }, NOW), refused('invalid'));
  await assert.rejects(claimPurchase('b1', undefined, NOW), refused('invalid'));
  const other = playSub('b1');
  other.lineItems[0].productId = 'something_else';
  await assert.rejects(buyOnPlay('b1', 't2', other), refused('invalid'));
  await assert.rejects(buyOnApple('b1', appleBuy('b1', { productId: 'coins' })), refused('invalid'));
  assert.deepEqual(await purchases(), []);
});

test('one purchase is one account at a time, until that account is deleted', async () => {
  await buyOnPlay('b1');
  for (const restore of [false, true]) {
    await assert.rejects(claimPurchase('b2', { store: 'google', purchase: 't1', restore }, NOW), refused('other_account'));
  }
  assert.equal(await usage('b2'), undefined);
  await fn.clearAccount('b1');
  assert.deepEqual(await purchases(), []);
  // Not just because the phone holds it; only when Restore is pressed.
  await assert.rejects(claimPurchase('b2', { store: 'google', purchase: 't1' }, NOW), refused('other_account'));
  assert.deepEqual(await claimPurchase('b2', { store: 'google', purchase: 't1', restore: true }, NOW), { status: 'active' });
  assert.equal((await usage('b2')).quota, PLUS_QUOTA);
});

test('a canceled Play plan keeps its room until its date, then loses it; the photos stay counted', async () => {
  await buyOnPlay('b1');
  await db().doc('usage/b1').set({ bytes: 3 * FREE }, { merge: true });
  play.t1 = playSub('b1', { state: 'CANCELED', renews: false });
  assert.equal(await googleNotified({ subscriptionNotification: { purchaseToken: 't1', notificationType: 3 } }, later(1)), 'active');
  assert.equal((await usage('b1')).plan.renews, false);
  play.t1 = playSub('b1', { state: 'EXPIRED', renews: false });
  assert.equal(await googleNotified({ subscriptionNotification: { purchaseToken: 't1', notificationType: 13 } }, later(31)), 'ended');
  const u = await usage('b1');
  assert.equal(u.quota, undefined);
  assert.equal(u.plan.active, false);
  assert.equal(u.bytes, 3 * FREE);
});

test('a late answer from Google never undoes a newer one, whichever way round they come', async () => {
  const told = (now) => googleNotified({ subscriptionNotification: { purchaseToken: 't1' } }, now);
  const ask = stores.google.subscription;
  const expired = playSub('b1', { state: 'EXPIRED', until: later(-1), renews: false });
  const renewed = playSub('b1', { until: later(60) });
  for (const lateIs of ['expired', 'renewed']) {
    await buyOnPlay('b1');
    // The first question is answered at once, but its answer is slow to arrive.
    let arrive;
    const slow = new Promise((resolve) => (arrive = resolve));
    let asked;
    const reached = new Promise((resolve) => (asked = resolve));
    let calls = 0;
    stores.google.subscription = async (token) => {
      if (++calls > 1) return ask(token);
      asked();
      await slow;
      return lateIs === 'expired' ? expired : renewed;
    };
    const late = told(later(1));
    await reached;
    play.t1 = lateIs === 'expired' ? renewed : expired;
    // The clock is no help: the second question's time can be either side of the first's.
    assert.equal(await told(lateIs === 'expired' ? NOW : later(2)), lateIs === 'expired' ? 'active' : 'ended');
    // What Google says by then.
    play.t1 = renewed;
    arrive();
    assert.equal(await late, 'active', lateIs);
    assert.equal(calls, 3, 'the late answer was dropped and Google asked again');
    const u = await usage('b1');
    assert.equal(u.quota, PLUS_QUOTA, lateIs);
    assert.equal(u.plan.until.toMillis(), later(60).getTime());
    stores.google.subscription = ask;
  }
});

test('a purchase that never stops changing is left for later', async () => {
  await buyOnPlay('b1');
  const ref = (await db().collection('purchases').get()).docs[0].ref;
  let calls = 0;
  stores.google.subscription = async () => {
    await ref.update({ checked: later(++calls) });
    return playSub('b1', { state: 'EXPIRED' });
  };
  await assert.rejects(claimPurchase('b1', { store: 'google', purchase: 't1' }, NOW), /kept changing/);
  assert.equal(calls, 5);
  assert.equal((await usage('b1')).quota, PLUS_QUOTA);
});

test('a phone still signed in to a deleted account cannot hold on to its plan', async () => {
  await getAuth().createUser({ uid: 'b4', email: 'b4@example.com' });
  await buyOnPlay('b4');
  await buyOnApple('b4');
  await getAuth().deleteUser('b4');
  await fn.clearAccount('b4');
  play.t1 = playSub('b4');
  acknowledged = [];
  await assert.rejects(claimPurchase('b4', { store: 'google', purchase: 't1' }, NOW), refused('invalid'));
  await assert.rejects(buyOnApple('b4'), refused('invalid'));
  assert.deepEqual(await purchases(), []);
  assert.deepEqual(acknowledged, [], 'Google refunds what nobody could use');
  assert.deepEqual(await claimPurchase('b1', { store: 'google', purchase: 't1', restore: true }, NOW), { status: 'active' });
});

/** Starts [work] and holds it for a moment right after the first thing it looks up. */
async function heldAfterReading(work) {
  const query = Object.getPrototypeOf(db().collection('purchases').where('uid', '==', ''));
  const transaction = await db().runTransaction(async (tx) => Object.getPrototypeOf(tx));
  const real = [query, transaction].map((proto) => [proto, proto.get]);
  const putBack = () => real.forEach(([proto, get]) => (proto.get = get));
  let done;
  try {
    await new Promise((read, failed) => {
      for (const [proto, get] of real) {
        proto.get = async function (...args) {
          putBack();
          const found = await get.apply(this, args);
          read();
          await new Promise((r) => setTimeout(r, 500));
          return found;
        };
      }
      done = work();
      done.catch(failed);
    });
  } finally {
    putBack();
  }
  return { done };
}

test('a slow clean-up never takes a purchase another account has restored since', async () => {
  await buyOnPlay('b1');
  const slow = await heldAfterReading(() => releasePurchases('b1'));
  await releasePurchases('b1');
  await claimPurchase('b2', { store: 'google', purchase: 't1', restore: true }, NOW);
  await slow.done;
  assert.deepEqual((await purchases()).map((p) => p.uid), ['b2']);
});

test('on hold and paused have no room; a grace period does', async () => {
  for (const [state, status] of [['ON_HOLD', 'ended'], ['PAUSED', 'ended'], ['IN_GRACE_PERIOD', 'active']]) {
    assert.deepEqual(await buyOnPlay('b1', `t-${state}`, playSub('b1', { state })), { status });
  }
});

test('changing plan on Play replaces the old purchase', async () => {
  await buyOnPlay('b1');
  await buyOnPlay('b1', 't2', playSub('b1', { until: later(365), linkedPurchaseToken: 't1' }));
  assert.deepEqual((await purchases()).map((p) => p.token), ['t2']);
  assert.equal((await usage('b1')).plan.until.toMillis(), later(365).getTime());
});

test('Play notifications: unknown purchases, other apps and tests change nothing', async () => {
  play.t9 = playSub('b1');
  assert.equal(await googleNotified({ subscriptionNotification: { purchaseToken: 't9' } }, NOW), 'unknown');
  assert.equal(await googleNotified({ subscriptionNotification: { purchaseToken: 'gone' } }, NOW), 'Google Play 404');
  assert.equal(await googleNotified({ testNotification: { version: '1.0' } }, NOW), 'nothing to do');
  assert.equal(await googleNotified({ packageName: 'com.other', subscriptionNotification: { purchaseToken: 't9' } }, NOW), 'other app');
  assert.equal(await googleNotified(undefined, NOW), 'nothing to do');
  // Google can't be reached: thrown, so the notification is sent again.
  play.t9 = new Error('Google Play 503');
  await assert.rejects(googleNotified({ subscriptionNotification: { purchaseToken: 't9' } }, NOW), /503/);
  assert.deepEqual(await purchases(), []);
  assert.deepEqual(acknowledged, []);
});

test('an App Store renewal, then not renewing, then the end', async () => {
  await buyOnApple('b1');
  const renewed = appleBuy('b1', { bought: later(30), until: later(60) });
  assert.equal(await appleNotified(note('DID_RENEW', renewed, { autoRenewStatus: 1 }), later(30)), 'active');
  assert.equal((await usage('b1')).plan.until.toMillis(), later(60).getTime());
  assert.equal((await usage('b1')).plan.renews, true);
  assert.equal(await appleNotified(note('DID_CHANGE_RENEWAL_STATUS', { ...renewed, signedDate: later(40).getTime() }, { autoRenewStatus: 0 }), later(40)), 'active');
  assert.equal((await usage('b1')).plan.renews, false);
  // The phone's copy doesn't know about renewing, and doesn't undo that.
  await claimPurchase('b1', { store: 'apple', purchase: signed({ ...renewed, signedDate: later(41).getTime() }) }, later(41));
  assert.equal((await usage('b1')).plan.renews, false);
  assert.equal(await appleNotified(note('EXPIRED', { ...renewed, signedDate: later(60).getTime() }, { autoRenewStatus: 0 }), later(60)), 'ended');
  assert.equal((await usage('b1')).quota, undefined);
});

test('an App Store refund ends the plan, and an older signed copy does not bring it back', async () => {
  const bought = appleBuy('b1');
  await buyOnApple('b1', bought);
  const back = { ...bought, revocationDate: later(2).getTime(), signedDate: later(2).getTime() };
  assert.equal(await appleNotified(note('REFUND', back), later(2)), 'ended');
  assert.deepEqual(await claimPurchase('b1', { store: 'apple', purchase: signed(bought) }, later(3)), { status: 'ended' });
  assert.equal((await usage('b1')).quota, undefined);
});

test('a refund of an earlier month leaves the current one alone', async () => {
  const first = appleBuy('b1');
  await buyOnApple('b1', first);
  await appleNotified(note('DID_RENEW', appleBuy('b1', { bought: later(30), until: later(60) }), { autoRenewStatus: 1 }), later(30));
  await appleNotified(note('REFUND', { ...first, revocationDate: later(35).getTime(), signedDate: later(35).getTime() }), later(35));
  const u = await usage('b1');
  assert.equal(u.quota, PLUS_QUOTA);
  assert.equal(u.plan.until.toMillis(), later(60).getTime());
});

test('an App Store grace period keeps the plan, even when the phone sends its own copy', async () => {
  const bought = appleBuy('b1');
  await buyOnApple('b1', bought);
  const failed = note('DID_FAIL_TO_RENEW', { ...bought, signedDate: later(30).getTime() }, { autoRenewStatus: 1, gracePeriodExpiresDate: later(46).getTime() });
  assert.equal(await appleNotified(failed, later(30.5)), 'active');
  assert.deepEqual(await claimPurchase('b1', { store: 'apple', purchase: signed({ ...bought, signedDate: later(31).getTime() }) }, later(31)), { status: 'active' });
  assert.equal((await usage('b1')).plan.until.toMillis(), later(46).getTime());
  assert.equal(await appleNotified(note('GRACE_PERIOD_EXPIRED', { ...bought, signedDate: later(46).getTime() }, { autoRenewStatus: 1 }), later(46)), 'ended');
});

test('the sweep asks Google about late plans and gives the App Store a few days', async () => {
  await buyOnPlay('b1');
  await buyOnApple('b2');
  await buyOnPlay('b3', 't3');
  play.t1 = playSub('b1', { until: later(60) }); // renewed, and nobody said
  play.t3 = new PurchaseError('invalid', 'Google Play 410');
  assert.equal(await sweepPlans(later(29)), 0);
  assert.equal(await sweepPlans(later(31)), 1);
  assert.equal((await usage('b1')).plan.until.toMillis(), later(60).getTime());
  assert.equal((await usage('b2')).quota, PLUS_QUOTA);
  assert.equal((await usage('b3')).quota, undefined);
  assert.equal(await sweepPlans(later(34)), 1);
  assert.equal((await usage('b2')).quota, undefined);
  assert.equal((await usage('b2')).plan.active, false);
  // The renewal turns up with the phone.
  await claimPurchase('b2', { store: 'apple', purchase: signed(appleBuy('b2', { bought: later(30), until: later(60) })) }, later(35));
  assert.equal((await usage('b2')).quota, PLUS_QUOTA);
});

test('a plan in both stores counts once, for as long as either lasts', async () => {
  await buyOnPlay('b1');
  await buyOnApple('b1', appleBuy('b1', { until: later(90) }));
  play.t1 = playSub('b1', { state: 'EXPIRED' });
  await googleNotified({ subscriptionNotification: { purchaseToken: 't1' } }, later(31));
  const u = await usage('b1');
  assert.equal(u.quota, PLUS_QUOTA);
  assert.equal(u.plan.store, 'apple');
});

// ── Apple's signatures, for real ─────────────────────────────────────────

/** A certificate chain like Apple's (root, intermediate, leaf), made with openssl. */
function makeChain(dir, name) {
  const ssl = (...args) => execFileSync('openssl', args, { cwd: dir, stdio: 'pipe' });
  const key = (k) => ssl('ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', `${name}-${k}.key`);
  const f = (s) => `${name}-${s}`;
  writeFileSync(join(dir, f('inter.ext')), 'basicConstraints=critical,CA:TRUE\n1.2.840.113635.100.6.2.1=ASN1:NULL\n');
  writeFileSync(join(dir, f('leaf.ext')), 'basicConstraints=critical,CA:FALSE\n1.2.840.113635.100.6.11.1=ASN1:NULL\n');
  key('root');
  ssl('req', '-x509', '-new', '-key', f('root.key'), '-subj', `/CN=${name} root`, '-days', '30', '-out', f('root.pem'));
  for (const [k, by] of [['inter', 'root'], ['leaf', 'inter']]) {
    key(k);
    ssl('req', '-new', '-key', f(`${k}.key`), '-subj', `/CN=${name} ${k}`, '-out', f(`${k}.csr`));
    ssl('x509', '-req', '-in', f(`${k}.csr`), '-CA', f(`${by}.pem`), '-CAkey', f(`${by}.key`), '-set_serial', '7', '-days', '20', '-extfile', f(`${k}.ext`), '-out', f(`${k}.pem`));
  }
  const pem = (k) => readFileSync(join(dir, f(`${k}.pem`)));
  const x5c = ['leaf', 'inter', 'root'].map((k) => new X509Certificate(pem(k)).raw.toString('base64'));
  const leafKey = createPrivateKey(readFileSync(join(dir, f('leaf.key'))));
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  return {
    root: pem('root'),
    sign(payload) {
      const body = `${b64({ alg: 'ES256', x5c })}.${b64(payload)}`;
      return `${body}.${sign('sha256', Buffer.from(body), { key: leafKey, dsaEncoding: 'ieee-p1363' }).toString('base64url')}`;
    },
  };
}

test('only purchases signed by the App Store, for this app, count', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'vaulty-billing-'));
  Object.assign(stores.apple, realStores.apple);
  try {
    const real = makeChain(dir, 'store');
    const forged = makeChain(dir, 'forged');
    const today = new Date();
    const t = appleBuy('b1', { bought: today, until: new Date(today.getTime() + 30 * DAY) });
    const send = (jws) => claimPurchase('b1', { store: 'apple', purchase: jws }, today);

    // With Apple's real root in place, a chain of our own is refused.
    billing.setAppleTrust({ online: false });
    await assert.rejects(send(forged.sign(t)), refused('invalid'));

    billing.setAppleTrust({ roots: [real.root], online: false });
    await assert.rejects(send(forged.sign(t)), refused('invalid'));
    await assert.rejects(send(real.sign({ ...t, bundleId: 'com.other.app' })), refused('invalid'));
    // The library skips the signature for these, so they must never get in.
    for (const environment of ['Xcode', 'LocalTesting', undefined]) {
      await assert.rejects(send(real.sign({ ...t, environment })), refused('invalid'));
    }
    const [head, , signature] = real.sign(t).split('.');
    const swapped = Buffer.from(JSON.stringify({ ...t, expiresDate: 4e12 })).toString('base64url');
    await assert.rejects(send([head, swapped, signature].join('.')), refused('invalid'));
    for (const junk of ['x', 'a.b.c', '..']) await assert.rejects(send(junk), refused('invalid'));
    assert.deepEqual(await purchases(), []);

    assert.deepEqual(await send(real.sign(t)), { status: 'active' });
    // App Review and TestFlight buy in the sandbox.
    assert.deepEqual(await send(real.sign({ ...t, environment: 'Sandbox', originalTransactionId: '9002' })), { status: 'active' });
    assert.equal((await purchases()).find((p) => p.test)?.product, 'plus_monthly');

    // A whole notification, sealed three times over.
    const gone = { ...t, revocationDate: today.getTime() + 1000, signedDate: today.getTime() + 1000 };
    const refund = (appAppleId, bundleId = 'com.apex.vaulty.vaulty') =>
      real.sign({
        notificationType: 'REFUND',
        notificationUUID: 'n1',
        version: '2.0',
        signedDate: today.getTime() + 1000,
        data: { appAppleId, bundleId, environment: 'Production', signedTransactionInfo: real.sign(gone) },
      });
    await assert.rejects(appleNotified(refund(42), today), refused('invalid'));
    await assert.rejects(appleNotified(refund(1234567890, 'com.other.app'), today), refused('invalid'));
    assert.equal(await appleNotified(refund(1234567890), today), 'ended');
  } finally {
    billing.setAppleTrust();
    rmSync(dir, { recursive: true, force: true });
  }
});
