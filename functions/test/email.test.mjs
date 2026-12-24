// The account emails (email.js) on the emulators: people's own writes go
// through firestore.rules as the app's would, the triggers run, and what they
// send lands in an inbox here instead of at Resend. Nothing leaves this
// computer or touches the real project.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import { Bytes, Timestamp as ClientTimestamp, serverTimestamp } from 'firebase/firestore';

process.env.FIREBASE_CONFIG ??= JSON.stringify({ projectId: 'demo-vaulty', storageBucket: 'demo-vaulty.appspot.com' });
process.env.PHOTO_BUCKET ??= 'demo-vaulty.appspot.com';
const fn = await import('../index.js');
const { DAILY_LIMIT, LATE_MS, TEST_INBOX, countEmail, notify } = await import('../email.js');
const { getAuth } = await import('firebase-admin/auth');
const { getFirestore } = await import('firebase-admin/firestore');

const DAY = 24 * 60 * 60 * 1000;
const db = () => getFirestore();
const box = (n, fill = 1) => Bytes.fromUint8Array(new Uint8Array(n).fill(fill));
const address = (uid) => `${uid}@example.com`;

let env;
let server;
const inbox = [];
const mailTo = (uid) => inbox.filter((m) => m.to[0] === address(uid));

async function eventually(check, what) {
  for (let i = 0; i < 100; i++) {
    const got = await check();
    if (got) return got;
    await new Promise((r) => setTimeout(r, 150));
  }
  assert.fail(`timed out waiting for ${what}`);
}
/** Waits for [uid]'s [n]th email and returns it. */
const mail = (uid, n, what) => eventually(() => mailTo(uid)[n - 1], what);

/** An account as Firebase has it, and its phone, held to the rules. */
async function person(uid, { providerId = 'google.com', verified = true } = {}) {
  const result = await getAuth().importUsers([
    { uid, email: address(uid), emailVerified: verified, providerData: [{ uid: address(uid), email: address(uid), providerId }] },
  ]);
  assert.equal(result.failureCount, 0, JSON.stringify(result.errors));
  return env
    .authenticatedContext(uid, { email: address(uid), email_verified: verified, firebase: { sign_in_provider: providerId } })
    .firestore();
}
const makeVault = (phone, uid) =>
  phone.doc(`vaults/${uid}`).set({ version: 1, recovery: box(73), created: serverTimestamp(), updated: serverTimestamp() });
const askToJoin = (phone, uid, device) =>
  phone.collection(`vaults/${uid}/requests`).add({ publicKey: box(32), device, created: serverTimestamp() });

before(async () => {
  server = createServer(async (req, res) => {
    let body = '';
    for await (const chunk of req) body += chunk;
    inbox.push({ ...JSON.parse(body), key: req.headers['idempotency-key'], auth: req.headers.authorization });
    res.writeHead(200, { 'Content-Type': 'application/json' }).end('{"id":"test"}');
  });
  await new Promise((ok, no) => server.once('error', no).listen(Number(new URL(TEST_INBOX).port), '127.0.0.1', ok));
  env = await initializeTestEnvironment({
    projectId: 'demo-vaulty',
    firestore: { rules: readFileSync(fileURLToPath(new URL('../../firestore.rules', import.meta.url)), 'utf8') },
  });
});

after(async () => {
  await env?.cleanup();
  server?.closeAllConnections();
  server?.close();
});

test('an account gets one email for each thing that happens to it', async () => {
  const uid = 'mail-all';
  const phone = await person(uid);

  await assertSucceeds(makeVault(phone, uid));
  const first = await mail(uid, 1, 'the welcome');
  assert.equal(first.subject, 'Your vault is ready');
  assert.equal(first.from, 'Vaulty <hello@vaulty.test>');
  assert.equal(first.auth, 'Bearer emulator-only');
  assert.match(first.key, /^welcome\/.+/);

  await assertSucceeds(askToJoin(phone, uid, 'An Android phone'));
  const second = await mail(uid, 2, 'the new phone');
  assert.equal(second.subject, 'A new phone asked to open your vault');
  assert.match(second.text, /An Android phone signed in/);
  assert.match(second.text, /your Google account/);

  // As web_access.dart does it: the session and the answer in one batch.
  const linkId = 'mail-browser';
  const browser = env.authenticatedContext(linkId, { firebase: { sign_in_provider: 'anonymous' } }).firestore();
  await assertSucceeds(browser.doc(`webLinks/${linkId}`).set({ publicKey: box(32), created: serverTimestamp() }));
  const expires = ClientTimestamp.fromMillis(Math.floor((Date.now() + 50 * 60 * 1000) / 1000) * 1000);
  const batch = phone.batch();
  batch.set(phone.doc(`vaults/${uid}/webSessions/${linkId}`), { label: 'Browser on Windows', created: serverTimestamp(), expires });
  batch.update(phone.doc(`webLinks/${linkId}`), { uid, approverKey: box(32), box: box(73), expires });
  await assertSucceeds(batch.commit());
  const third = await mail(uid, 3, 'the browser');
  assert.equal(third.subject, 'Your vault was opened in a browser');
  assert.match(third.text, /a browser on Windows/);

  await assertSucceeds(phone.doc(`vaults/${uid}`).update({ recovery: box(73, 2), updated: serverTimestamp() }));
  const fourth = await mail(uid, 4, 'the recovery key');
  assert.equal(fourth.subject, 'Your recovery key was replaced');

  await getAuth().deleteUser(uid);
  const fifth = await mail(uid, 5, 'the deletion');
  assert.equal(fifth.subject, 'Your Vaulty account was deleted');
  assert.match(fifth.text, /your Google account/);
  // Nothing about the emails outlives the account.
  await eventually(async () => !(await db().doc(`emailsSent/${uid}`).get()).exists, 'its email count to go');

  // One each, and nothing else set any off.
  await new Promise((r) => setTimeout(r, 1500));
  assert.equal(mailTo(uid).length, 5);
  assert.equal(new Set(mailTo(uid).map((m) => m.key)).size, 5);
});

test('nothing goes to an unconfirmed address, or to a browser signing out', async () => {
  await person('mail-unconfirmed', { providerId: 'password', verified: false });
  await getAuth().importUsers([{ uid: 'mail-anon' }]);
  const start = inbox.length;
  // The rules refuse it a vault; made here anyway, to see what would happen.
  await db().doc('vaults/mail-unconfirmed').set({ version: 1, recovery: Buffer.alloc(73) });
  await getAuth().deleteUser('mail-unconfirmed');
  await getAuth().deleteUser('mail-anon');
  await eventually(async () => !(await db().doc('vaults/mail-unconfirmed').get()).exists, 'the clean-up');
  // Items coming and going, and a vault saved with the same key, say nothing.
  const phone = await person('mail-quiet', { providerId: 'password' });
  await assertSucceeds(makeVault(phone, 'mail-quiet'));
  await mail('mail-quiet', 1, 'the welcome');
  await assertSucceeds(phone.doc('vaults/mail-quiet').update({ updated: serverTimestamp() }));
  await assertSucceeds(
    phone.doc('vaults/mail-quiet/items/i1').set({ version: 1, updated: serverTimestamp(), deleted: false, key: box(73), box: box(64) }),
  );
  await new Promise((r) => setTimeout(r, 2500));
  assert.equal(inbox.length, start + 1);
});

test('an account gets only so many of a kind a day, and a repeat counts once', async () => {
  const uid = 'mail-limit';
  await person(uid);
  const sent = [];
  const deliver = async (message, id) => sent.push(id) > 0;
  const event = (kind, id, time = new Date().toISOString()) => ({ kind, id, time, uid });
  const write = () => ({ subject: 's', html: 'h', text: 't' });

  for (let i = 0; i < DAILY_LIMIT; i++) assert.equal(await notify(event('newPhone', `e${i}`), write, deliver), 'sent');
  assert.equal(await notify(event('newPhone', 'one-more'), write, deliver), 'limit');
  // Google can run an event twice; Resend knows it by its id.
  assert.equal(await notify(event('newPhone', 'e0'), write, deliver), 'sent');
  // Using up one kind leaves the others.
  assert.equal(await notify(event('recoveryKeyReplaced', 'r0'), write, deliver), 'sent');
  assert.equal(sent.at(-1), 'recoveryKeyReplaced/r0');
  // A new day starts again.
  assert.equal(await countEmail(uid, 'newPhone', 'tomorrow', new Date(Date.now() + DAY)), true);

  const old = new Date(Date.now() - LATE_MS - 1000).toISOString();
  assert.equal(await notify(event('welcome', 'late', old), write, deliver), 'late');
  assert.equal(await notify({ ...event('welcome', 'gone'), uid: 'mail-nobody' }, write, deliver), 'no address');
  // A send worth another try has to fail the event, or Google won't run it again.
  await assert.rejects(notify(event('welcome', 'down'), write, async () => { throw new Error('email not sent yet'); }), /not sent yet/);
});

test("the count is the server's own, and the sweep clears it once its day is over", async () => {
  const mine = env.authenticatedContext('mail-count', { firebase: { sign_in_provider: 'google.com' } }).firestore();
  await countEmail('mail-count', 'welcome', 'w1');
  await assertFails(mine.doc('emailsSent/mail-count').get());
  await assertFails(mine.doc('emailsSent/mail-count').delete());
  await fn.sweepEmailCounts(new Date());
  assert.equal((await db().doc('emailsSent/mail-count').get()).exists, true);
  await fn.sweepEmailCounts(new Date(Date.now() + 2 * DAY));
  assert.equal((await db().doc('emailsSent/mail-count').get()).exists, false);
});
