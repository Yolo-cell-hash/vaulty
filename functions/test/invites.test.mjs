// Runs functions/invites.js on the emulators: who gets more room, when, and
// that nobody gets it twice. Nothing here touches the real project.
import { after, before, beforeEach, test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';

process.env.FIREBASE_CONFIG ??= JSON.stringify({ projectId: 'demo-vaulty', storageBucket: 'demo-vaulty.appspot.com' });
process.env.PHOTO_BUCKET ??= 'demo-vaulty.appspot.com';
const fn = await import('../index.js');
const { FREE_QUOTA, INVITE_BONUS, INVITE_DAYS, INVITE_ITEMS, InviteError, clearInvites, myInvite, settleInvite, sweepInvites, useInvite } =
  await import('../invites.js');
const { getAuth } = await import('firebase-admin/auth');
const { getFirestore } = await import('firebase-admin/firestore');

const DAY = 24 * 60 * 60 * 1000;
const NOW = new Date();
const JOINED = NOW.getTime() - DAY;
const BUCKET = 'gs://demo-vaulty.appspot.com';
const PEOPLE = ['i1', 'i2', 'i3', 'i4'];

const db = () => getFirestore();
const usage = async (uid) => (await db().doc(`usage/${uid}`).get()).data();
const refused = (reason) => (e) => e instanceof InviteError && e.reason === reason;
const rules = (name) => readFileSync(fileURLToPath(new URL(`../../${name}`, import.meta.url)), 'utf8');
const save = (uid, n, more = {}) => db().doc(`vaults/${uid}/items/m${n}`).set({ deleted: false, ...more });
const saveAll = (uid) => Promise.all(Array.from({ length: INVITE_ITEMS }, (_, n) => save(uid, n)));
const enter = async (uid, inviter) => useInvite(uid, (await myInvite(inviter, JOINED)).code, JOINED, NOW);

async function eventually(check, what) {
  for (let i = 0; i < 100; i++) {
    if (await check()) return;
    await new Promise((r) => setTimeout(r, 150));
  }
  assert.fail(`timed out waiting for ${what}`);
}

let env;
before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-vaulty',
    firestore: { rules: rules('firestore.rules') },
    storage: { rules: rules('storage.rules') },
  });
  for (const uid of PEOPLE) await getAuth().createUser({ uid, email: `${uid}@example.com` });
});

beforeEach(async () => {
  for (const name of ['invites', 'referrals', 'usage', 'vaults']) await db().recursiveDelete(db().collection(name));
});

after(async () => {
  await env?.cleanup();
  for (const uid of PEOPLE) await getAuth().deleteUser(uid).catch(() => {});
});

test('an account has one code for good, easy to read out', async () => {
  await db().doc('usage/i1').set({ bytes: 777 });
  const { code } = await myInvite('i1', JOINED);
  assert.match(code, /^[BCDFGHJKMNPQRSTVWXYZ2-9]{8}$/);
  assert.deepEqual(await myInvite('i1', JOINED), { code });
  assert.notEqual((await myInvite('i2', JOINED)).code, code);
  const mine = await usage('i1');
  assert.equal(mine.bytes, 777);
  assert.equal(mine.invite.code, code);
  assert.equal(mine.invite.until.toMillis(), JOINED + INVITE_DAYS * DAY);
  assert.equal((await usage('i2')).bytes, 0);
});

test('both get twice the room, once the friend has saved enough', async () => {
  assert.equal(INVITE_BONUS, FREE_QUOTA);
  assert.deepEqual(await enter('i2', 'i1'), { status: 'waiting' });
  assert.equal((await usage('i2')).invite.used, 'waiting');
  assert.equal((await usage('i2')).bonus, undefined);
  for (let n = 0; n < INVITE_ITEMS - 1; n++) await save('i2', n);
  await save('i2', 'gone', { deleted: true });
  assert.equal(await settleInvite('i2'), 'waiting');
  assert.equal((await usage('i1')).bonus, undefined);
  // The last one, counted by the trigger.
  await save('i2', INVITE_ITEMS);
  await eventually(async () => (await usage('i2')).bonus === INVITE_BONUS, 'the room to double');
  assert.equal((await usage('i2')).invite.used, 'done');
  assert.equal((await usage('i1')).bonus, INVITE_BONUS);
});

test('someone who already saved enough gets it at once', async () => {
  await saveAll('i2');
  assert.deepEqual(await enter('i2', 'i1'), { status: 'done' });
  assert.equal((await usage('i2')).bonus, INVITE_BONUS);
});

test('it doubles once: more friends, or counting again, add nothing to the inviter', async () => {
  for (const friend of ['i2', 'i3']) {
    await saveAll(friend);
    assert.deepEqual(await enter(friend, 'i1'), { status: 'done' });
    assert.equal((await usage(friend)).bonus, INVITE_BONUS);
  }
  assert.equal(await settleInvite('i2'), 'done');
  assert.equal((await usage('i1')).bonus, INVITE_BONUS);
});

test('codes that do not count are refused, each for its own reason', async () => {
  const { code } = await myInvite('i1', JOINED);
  const other = (await myInvite('i3', JOINED)).code;
  await assert.rejects(useInvite('i2', 'BBBBBBBB', JOINED, NOW), refused('unknown'));
  for (const odd of ['', 'a/b', code.toLowerCase(), 42, {}, `${code}/x`]) {
    await assert.rejects(useInvite('i2', odd, JOINED, NOW), refused('unknown'));
  }
  await assert.rejects(useInvite('i1', code, JOINED, NOW), refused('own'));
  await assert.rejects(useInvite('i2', code, NOW.getTime() - (INVITE_DAYS + 1) * DAY, NOW), refused('late'));
  assert.equal(await usage('i2'), undefined);
  // The same code again is the same answer; another one is refused.
  assert.deepEqual(await useInvite('i2', code, JOINED, NOW), { status: 'waiting' });
  assert.deepEqual(await useInvite('i2', code, JOINED, NOW), { status: 'waiting' });
  await assert.rejects(useInvite('i2', other, JOINED, NOW), refused('used'));
  // Doubled by inviting someone: nothing left for a code to add.
  await db().doc('usage/i4').set({ bytes: 0, bonus: INVITE_BONUS });
  await assert.rejects(useInvite('i4', code, JOINED, NOW), refused('used'));
});

test('storage.rules lets a doubled account to twice the room, and not past it', async () => {
  const put = (n, size) =>
    env
      .authenticatedContext('i1')
      .storage(BUCKET)
      .ref(`vaults/i1/photos/5f2b8c1e-1a2b-4c3d-9e8f-${String(n).padStart(12, '0')}`)
      .put(new Uint8Array(size), { contentType: 'application/octet-stream' });
  await db().doc('usage/i1').set({ bytes: FREE_QUOTA });
  await assertFails(put(1, 100));
  await db().doc('usage/i1').set({ bytes: FREE_QUOTA + INVITE_BONUS - 100, bonus: INVITE_BONUS });
  await assertFails(put(1, 101));
  await assertSucceeds(put(2, 100));
});

test('the app cannot give itself room, or read whose code is whose', async () => {
  const { code } = await myInvite('i1', JOINED);
  await enter('i2', 'i1');
  const mine = env.authenticatedContext('i2', { email_verified: true }).firestore();
  await assertSucceeds(mine.doc('usage/i2').get());
  await assertFails(mine.doc('usage/i2').update({ bonus: INVITE_BONUS }));
  await assertFails(mine.doc(`invites/${code}`).get());
  await assertFails(mine.doc('referrals/i2').get());
  await assertFails(mine.doc('referrals/i2').update({ counted: true }));
});

test('deleting an account takes its code and its name off the record; the friend still gets the room', async () => {
  const { code } = await myInvite('i1', JOINED);
  await enter('i2', 'i1');
  await clearInvites('i1');
  await db().doc('usage/i1').delete();
  assert.equal((await db().doc(`invites/${code}`).get()).exists, false);
  assert.equal((await db().doc('referrals/i2').get()).data().inviter, undefined);
  await assert.rejects(useInvite('i3', code, JOINED, NOW), refused('unknown'));
  await saveAll('i2');
  assert.equal(await settleInvite('i2'), 'done');
  assert.equal((await usage('i2')).bonus, INVITE_BONUS);
  assert.equal(await usage('i1'), undefined);
  await clearInvites('i2');
  assert.equal((await db().doc('referrals/i2').get()).exists, false);
});

test('a code entered while its owner is being deleted leaves no trace of them', async () => {
  for (let round = 0; round < 8; round++) {
    const { code } = await myInvite('i1', JOINED);
    await Promise.all([clearInvites('i1'), useInvite('i2', code, JOINED, NOW).catch(refused('unknown'))]);
    assert.equal((await db().doc('referrals/i2').get()).data()?.inviter, undefined);
    await clearInvites('i2');
    await db().recursiveDelete(db().collection('usage'));
  }
});

test('two friends can delete their accounts at the same moment', async () => {
  for (let round = 0; round < 8; round++) {
    await enter('i2', 'i1');
    await Promise.all([clearInvites('i1'), clearInvites('i2')]);
    assert.equal((await db().collection('referrals').get()).size, 0);
    await db().recursiveDelete(db().collection('usage'));
  }
});

test('the sweep counts what the trigger missed', async () => {
  await saveAll('i2');
  await db().doc('usage/i1').set({ bytes: 0 });
  await db().doc('referrals/i2').set({ inviter: 'i1', at: NOW, counted: false });
  await db().doc('referrals/i3').set({ inviter: 'i1', at: NOW, counted: false });
  // Not how many it counted: the trigger above can still get to i2 first.
  await sweepInvites();
  assert.equal((await db().doc('referrals/i2').get()).data().counted, true);
  assert.equal((await db().doc('referrals/i3').get()).data().counted, false);
  assert.equal((await usage('i1')).bonus, INVITE_BONUS);
  assert.equal((await usage('i3'))?.bonus, undefined);
});

// Over HTTP, as the app asks (lib/services/server_call.dart): the emulator
// checks the sign-in, the same way the real one does.
test('the app gets its answers over HTTP, and only signed in', async () => {
  const { functions } = await (await fetch(`http://${process.env.FIREBASE_EMULATOR_HUB}/emulators`)).json();
  const authHost = process.env.FIREBASE_AUTH_EMULATOR_HOST;
  const ask = async (data, token) => {
    const r = await fetch(`http://${functions.host}:${functions.port}/demo-vaulty/asia-south1/invite`, {
      method: 'POST',
      headers: { 'content-type': 'application/json; charset=utf-8', ...(token && { authorization: `Bearer ${token}` }) },
      body: JSON.stringify({ data }),
    });
    return { status: r.status, body: await r.json() };
  };
  const signIn = async (uid) => {
    const r = await fetch(`http://${authHost}/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ email: `${uid}@example.com`, password: 'emulator-only', returnSecureToken: true }),
    });
    return (await r.json()).idToken;
  };
  const nobody = await ask({});
  assert.equal(nobody.status, 401);
  assert.equal(nobody.body.error.status, 'UNAUTHENTICATED');
  for (const uid of ['i1', 'i2']) await getAuth().updateUser(uid, { password: 'emulator-only' });
  const { code } = (await ask({}, await signIn('i1'))).body.result;
  assert.match(code, /^[A-Z2-9]{8}$/);
  const friend = await signIn('i2');
  const wrong = await ask({ code: 'BBBBBBBB' }, friend);
  assert.equal(wrong.body.error.status, 'FAILED_PRECONDITION');
  assert.equal(wrong.body.error.message, 'unknown');
  assert.deepEqual(await ask({ code }, friend), { status: 200, body: { result: { status: 'waiting' } } });
});

test('the numbers match the app', () => {
  const dart = (path, name) =>
    readFileSync(fileURLToPath(new URL(`../../lib/services/${path}`, import.meta.url)), 'utf8').match(
      new RegExp(`static const ${name} = ([^;]+);`),
    )[1];
  assert.equal(dart('photo_sync.dart', 'defaultQuota'), '250 * 1024 * 1024');
  assert.equal(FREE_QUOTA, 250 * 1024 * 1024);
  assert.equal(Number(dart('invites.dart', 'memories')), INVITE_ITEMS);
  assert.equal(typeof fn.invite, 'function');
});
