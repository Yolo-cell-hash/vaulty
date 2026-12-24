// Runs functions/index.js on the emulators (see ../README.md): uploads go
// through storage.rules as the app's would, and the storage triggers keep
// the count. Nothing here touches the real project.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';

process.env.FIREBASE_CONFIG ??= JSON.stringify({ projectId: 'demo-vaulty', storageBucket: 'demo-vaulty.appspot.com' });
// As .env.demo-vaulty sets it for the emulator's copy of the functions.
process.env.PHOTO_BUCKET ??= 'demo-vaulty.appspot.com';
const fn = await import('../index.js');
const { getAuth } = await import('firebase-admin/auth');
const { getFirestore } = await import('firebase-admin/firestore');
const { getStorage } = await import('firebase-admin/storage');

const QUOTA = 250 * 1024 * 1024;
// The bucket the functions emulator watches for a demo project.
const BUCKET = 'gs://demo-vaulty.appspot.com';
const sealed = { contentType: 'application/octet-stream' };
const bytes = (n) => new Uint8Array(n);
const photoId = (n) => `3f2b8c1e-1a2b-4c3d-9e8f-${String(n).padStart(12, '0')}`;
const rules = (name) => readFileSync(fileURLToPath(new URL(`../../${name}`, import.meta.url)), 'utf8');

let env;
const db = () => getFirestore();
const bucket = () => getStorage().bucket();
const upload = (uid, n, size) => env.authenticatedContext(uid).storage(BUCKET).ref(`vaults/${uid}/photos/${photoId(n)}`).put(bytes(size), sealed);
const remove = (uid, n) => env.authenticatedContext(uid).storage(BUCKET).ref(`vaults/${uid}/photos/${photoId(n)}`).delete();
const usage = async (uid) => (await db().doc(`usage/${uid}`).get()).data()?.bytes;

/** The triggers run a moment after each change. */
async function eventually(check, what) {
  let last;
  for (let i = 0; i < 100; i++) {
    last = await check();
    if (last) return last;
    await new Promise((r) => setTimeout(r, 150));
  }
  assert.fail(`timed out waiting for ${what}`);
}

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-vaulty',
    firestore: { rules: rules('firestore.rules') },
    storage: { rules: rules('storage.rules') },
  });
  // Real accounts always have a sign-in method; one without would be taken
  // for the website's anonymous sign-in and cleared by the sweep.
  for (const uid of ['u1', 'u2', 'u3', 'u4']) {
    await getAuth().createUser({ uid, email: `${uid}@example.com` });
  }
});

after(() => env?.cleanup());

test('an upload is counted, and a delete takes it off', async () => {
  await assertSucceeds(upload('u1', 1, 5000));
  await eventually(async () => (await usage('u1')) === 5000, 'the first upload');
  await assertSucceeds(upload('u1', 2, 3000));
  await eventually(async () => (await usage('u1')) === 8000, 'the second upload');
  await assertSucceeds(remove('u1', 1));
  await eventually(async () => (await usage('u1')) === 3000, 'the delete');
  const entry = (await db().doc(`usage/u1/photos/${photoId(1)}`).get()).data();
  assert.equal(entry.deleted, true);
});

test('uploads past the quota are refused; up to it are allowed', async () => {
  await env.withSecurityRulesDisabled((c) => c.firestore().doc('usage/u2').set({ bytes: QUOTA - 1000 }));
  await assertFails(upload('u2', 1, 1001));
  await assertSucceeds(upload('u2', 2, 1000));
  await eventually(async () => (await usage('u2')) === QUOTA, 'the count to reach the quota');
  await assertFails(upload('u2', 3, 42));
});

test('the app can read its own count but never write it', async () => {
  const mine = env.authenticatedContext('u1').firestore();
  await assertSucceeds(mine.doc('usage/u1').get());
  await assertFails(mine.doc('usage/u1').set({ bytes: 0 }));
  await assertFails(mine.doc('usage/u1').update({ bytes: 0 }));
  await assertFails(mine.doc(`usage/u1/photos/${photoId(2)}`).get());
  await assertFails(env.authenticatedContext('u2').firestore().doc('usage/u1').get());
});

test('repeated and out-of-order events count each photo once', async () => {
  const id = 'direct-1';
  await fn.photoUploaded('u3', id, '100', 700);
  await fn.photoUploaded('u3', id, '100', 700);
  assert.equal(await usage('u3'), 700);
  await fn.photoDeleted('u3', id, '100');
  await fn.photoDeleted('u3', id, '100');
  assert.equal(await usage('u3'), 0);
  // The same id uploaded again after its delete (an item back from a delete).
  await fn.photoUploaded('u3', id, '200', 900);
  assert.equal(await usage('u3'), 900);
  // A late event about the old copy changes nothing.
  await fn.photoUploaded('u3', id, '100', 700);
  await fn.photoDeleted('u3', id, '100');
  assert.equal(await usage('u3'), 900);
  // A delete that arrives before its upload: the upload isn't counted.
  await fn.photoDeleted('u3', 'direct-2', '300');
  await fn.photoUploaded('u3', 'direct-2', '300', 500);
  assert.equal(await usage('u3'), 900);
  // A missed delete never takes the count below zero.
  await db().doc('usage/u3').update({ bytes: 100 });
  await fn.photoDeleted('u3', id, '200');
  assert.equal(await usage('u3'), 0);
});

test('only photo paths are counted', () => {
  assert.deepEqual(fn.parsePhoto(`vaults/u1/photos/${photoId(1)}`), { uid: 'u1', photoId: photoId(1) });
  assert.equal(fn.parsePhoto('vaults/u1/items/x'), null);
  assert.equal(fn.parsePhoto('vaults/u1/photos/a/b'), null);
  assert.equal(fn.parsePhoto('other.jpg'), null);
});

test('deleting an account clears its photos, vault and count', async () => {
  await assertSucceeds(upload('u4', 1, 4000));
  await eventually(async () => (await usage('u4')) === 4000, 'the upload');
  await db().doc('vaults/u4').set({ version: 1 });
  await db().doc('vaults/u4/items/i1').set({ version: 1 });
  await getAuth().deleteUser('u4');
  await eventually(async () => {
    const [files] = await bucket().getFiles({ prefix: 'vaults/u4/' });
    const vault = await db().doc('vaults/u4').get();
    const items = await db().collection('vaults/u4/items').get();
    return files.length === 0 && !vault.exists && items.empty;
  }, 'the account to be cleared');
});

test('the sweep clears accounts deleted mid-cleanup, and old tombstones', async () => {
  // Left by an account deleted while the cleanup was cut off.
  await bucket().file(`vaults/ghost/photos/${photoId(1)}`).save(Buffer.alloc(100));
  await db().doc('vaults/ghost').set({ version: 1 });
  await db().doc('usage/ghost').set({ bytes: 100 });
  const later = new Date(Date.now() + (fn.TOMBSTONE_DAYS + 1) * 24 * 60 * 60 * 1000);
  const result = await fn.sweep(later);
  assert.ok(result.orphans >= 1);
  const [files] = await bucket().getFiles({ prefix: 'vaults/ghost/' });
  assert.equal(files.length, 0);
  assert.equal((await db().doc('vaults/ghost').get()).exists, false);
  // The photo's own delete event can land after the cleanup and start a new
  // count, which the next sweep clears (photoDeleted).
  await eventually(async () => {
    if (!(await db().doc('usage/ghost').get()).exists) return true;
    await fn.sweep(later);
    return false;
  }, 'the count to be cleared');
  // Live accounts keep their count and photos; only old tombstones go.
  assert.equal(await usage('u1'), 3000);
  const [kept] = await bucket().getFiles({ prefix: 'vaults/u1/' });
  assert.equal(kept.length, 1);
  assert.equal((await db().doc(`usage/u1/photos/${photoId(1)}`).get()).exists, false);
  assert.equal((await db().doc(`usage/u1/photos/${photoId(2)}`).get()).exists, true);
});
