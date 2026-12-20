// The daily sweep's website clean-up (WEB.md): old link records, long-expired
// session records and unused anonymous sign-ins go; real accounts and
// everything in them stay. Runs on the emulators; nothing here touches the
// real project.
import { before, test } from 'node:test';
import assert from 'node:assert/strict';

process.env.FIREBASE_CONFIG ??= JSON.stringify({ projectId: 'demo-vaulty', storageBucket: 'demo-vaulty.appspot.com' });
process.env.PHOTO_BUCKET ??= 'demo-vaulty.appspot.com';
const fn = await import('../index.js');
const { getAuth } = await import('firebase-admin/auth');
const { Timestamp, getFirestore } = await import('firebase-admin/firestore');

const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
const NOW = new Date();
const ago = (ms) => Timestamp.fromMillis(NOW.getTime() - ms);
const db = () => getFirestore();
const exists = async (path) => (await db().doc(path).get()).exists;
const user = async (uid) => getAuth().getUser(uid).then(() => true, () => false);

/** The triggers run a moment after each change. */
async function eventually(check, what) {
  for (let i = 0; i < 100; i++) {
    if (await check()) return;
    await new Promise((r) => setTimeout(r, 150));
  }
  assert.fail(`timed out waiting for ${what}`);
}

/** Accounts with their last sign-in set, as the Admin SDK can't set it on createUser. */
async function seedUsers(users) {
  const result = await getAuth().importUsers(
    users.map(({ uid, email, seen }) => ({
      uid,
      ...(email ? { email, providerData: [{ uid: email, email, providerId: 'password' }] } : {}),
      metadata: { creationTime: new Date(NOW.getTime() - seen).toUTCString(), lastSignInTime: new Date(NOW.getTime() - seen).toUTCString() },
    })),
  );
  assert.equal(result.failureCount, 0, JSON.stringify(result.errors));
}

before(async () => {
  await seedUsers([
    { uid: 'anon-fresh', seen: 1 * DAY },
    { uid: 'anon-old', seen: 10 * DAY },
    { uid: 'owner-a', email: 'owner-a@example.com', seen: 2 * DAY },
    { uid: 'owner-b', email: 'owner-b@example.com', seen: 400 * DAY },
  ]);
  // Links: shown and never answered (fresh, 2 days), and answered 2 days ago.
  await db().doc('webLinks/link-fresh').set({ publicKey: Buffer.alloc(32), created: ago(10 * 60 * 1000) });
  await db().doc('webLinks/link-unanswered').set({ publicKey: Buffer.alloc(32), created: ago(2 * DAY) });
  await db().doc('webLinks/link-answered').set({
    publicKey: Buffer.alloc(32),
    created: ago(2 * DAY),
    uid: 'owner-a',
    approverKey: Buffer.alloc(32),
    box: Buffer.alloc(64),
    expires: ago(2 * DAY - HOUR),
  });
  // Sessions in two vaults, expired 1 and 40 days ago.
  for (const uid of ['owner-a', 'owner-b']) {
    await db().doc(`vaults/${uid}`).set({ version: 1 });
    await db().doc(`vaults/${uid}/items/i1`).set({ version: 1 });
  }
  await db().doc('vaults/owner-a/webSessions/s-recent').set({ label: 'Chrome', created: ago(DAY + HOUR), expires: ago(DAY) });
  await db().doc('vaults/owner-a/webSessions/s-old').set({ label: 'Chrome', created: ago(40 * DAY + HOUR), expires: ago(40 * DAY) });
  await db().doc('vaults/owner-b/webSessions/s-recent').set({ label: 'Safari', created: ago(DAY + HOUR), expires: ago(DAY) });
  await db().doc('vaults/owner-b/webSessions/s-old').set({ label: 'Safari', created: ago(40 * DAY + HOUR), expires: ago(40 * DAY) });
});

test('only accounts with no sign-in method count as anonymous', () => {
  assert.equal(fn.isAnonymous({ providerData: [] }), true);
  assert.equal(fn.isAnonymous({}), true);
  assert.equal(fn.isAnonymous({ providerData: [{ providerId: 'apple.com' }] }), false);
  assert.equal(fn.isAnonymous({ providerData: [], email: 'a@example.com' }), false);
  assert.equal(fn.isAnonymous({ providerData: [], phoneNumber: '+10000000000' }), false);
});

test('the sweep clears old website records and anonymous sign-ins, and nothing else', async () => {
  const result = await fn.sweep(NOW);
  assert.equal(result.links, 2);
  assert.equal(result.sessions, 2);
  assert.equal(result.anonymous, 1);

  assert.equal(await exists('webLinks/link-fresh'), true);
  assert.equal(await exists('webLinks/link-unanswered'), false);
  assert.equal(await exists('webLinks/link-answered'), false);

  for (const uid of ['owner-a', 'owner-b']) {
    assert.equal(await exists(`vaults/${uid}/webSessions/s-recent`), true, `${uid}'s recent session`);
    assert.equal(await exists(`vaults/${uid}/webSessions/s-old`), false, `${uid}'s old session`);
  }

  assert.equal(await user('anon-fresh'), true);
  assert.equal(await user('anon-old'), false);
  // An account with a sign-in method stays, however long since it was used,
  // and so does its vault.
  assert.equal(await user('owner-b'), true);
  assert.equal(await exists('vaults/owner-b'), true);
  assert.equal(await exists('vaults/owner-b/items/i1'), true);

  // A second run finds nothing more.
  const again = await fn.sweep(NOW);
  assert.deepEqual([again.links, again.sessions, again.anonymous], [0, 0, 0]);
});

test("deleting an anonymous sign-in doesn't run an account clean-up", async () => {
  // A vault under an anonymous id can't happen (firestore.rules); one is put
  // here only to see whether the clean-up would touch it.
  await seedUsers([{ uid: 'anon-signout', seen: HOUR }, { uid: 'owner-c', email: 'owner-c@example.com', seen: HOUR }]);
  await db().doc('vaults/anon-signout').set({ version: 1 });
  await db().doc('vaults/owner-c').set({ version: 1 });
  await getAuth().deleteUser('anon-signout');
  await getAuth().deleteUser('owner-c');
  await eventually(async () => !(await exists('vaults/owner-c')), "the real account's clean-up");
  await new Promise((r) => setTimeout(r, 2000));
  assert.equal(await exists('vaults/anon-signout'), true);
  await db().doc('vaults/anon-signout').delete();
});
