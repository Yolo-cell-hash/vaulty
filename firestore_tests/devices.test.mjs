// Rules tests for the phones on an account (firestore.rules, KEYS.md
// "Removing a phone" and "Cutting a removed phone off"). Run against the Firestore emulator on port 8085, on a
// fresh emulator each time (README.md in this folder).
import { initializeTestEnvironment, assertSucceeds, assertFails } from '@firebase/rules-unit-testing';
import { doc, setDoc, getDoc, getDocs, deleteDoc, updateDoc, collection, serverTimestamp, deleteField, Bytes, writeBatch, Timestamp, setLogLevel } from 'firebase/firestore';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

setLogLevel('silent');
const rules = readFileSync(fileURLToPath(new URL('../firestore.rules', import.meta.url)), 'utf8');
const env = await initializeTestEnvironment({ projectId: 'vaulty-rules', firestore: { rules, host: '127.0.0.1', port: 8085 } });

const bytes = (n, fill = 0) => Bytes.fromUint8Array(new Uint8Array(n).fill(fill));
let pass = 0, fail = 0;
async function t(name, p) {
  try { await p; pass++; console.log('ok  ', name); } catch (e) { fail++; console.log('FAIL', name, e.message); }
}

const A = 'a'.repeat(32), B = 'b'.repeat(32), LOST = 'c'.repeat(32), D = 'd'.repeat(32);
const created = Timestamp.fromDate(new Date('2026-12-01T00:00:00Z'));
await env.withSecurityRulesDisabled(async (c) => {
  const db = c.firestore();
  await setDoc(doc(db, 'vaults/u1'), { version: 1, recovery: bytes(73, 1), created, updated: Timestamp.now(), sessionCheck: bytes(32, 4) });
  await setDoc(doc(db, 'vaults/u1/items/i1'), { version: 1, updated: Timestamp.now(), deleted: true });
});
// A phone's session from the startDeviceSession function carries its id.
const custom = { sign_in_provider: 'custom', identities: {} };
const phone = (id) => env.authenticatedContext('u1', { device: id, firebase: custom }).firestore();
const [a, b, lostPhone, d] = [phone(A), phone(B), phone(LOST), phone(D)];
// Signed in with no phone in the session (as right after Google or Apple, or
// a phone that never proved it holds the key).
const plain = env.authenticatedContext('u1', { firebase: custom }).firestore();
const now = Math.floor(Date.now() / 1000);
const google = (authTime) => env.authenticatedContext('u1', { auth_time: authTime, firebase: { sign_in_provider: 'google.com', identities: {} } }).firestore();
const u2 = env.authenticatedContext('u2', { device: A }).firestore();
const anon = env.unauthenticatedContext().firestore();
const dev = (db, id, u = 'u1') => doc(db, `vaults/${u}/devices/${id}`);
const vault = (db, u = 'u1') => doc(db, `vaults/${u}`);
const item = (db, id = 'i1') => doc(db, `vaults/u1/items/${id}`);
const tombstone = () => ({ version: 1, updated: serverTimestamp(), deleted: true });
const fresh = (over = {}) => ({
  name: 'Android phone', platform: 'android', publicKey: bytes(32, 2), tag: bytes(32, 3), tagVersion: 1,
  added: serverTimestamp(), lastSeen: serverTimestamp(), ...over,
});

// Adding phones.
await t('a phone adds itself with its own session', assertSucceeds(setDoc(dev(a, A), fresh())));
await t('a second and third phone add themselves', assertSucceeds(Promise.all([setDoc(dev(b, B), fresh()), setDoc(dev(lostPhone, LOST), fresh({ name: 'iPhone', platform: 'ios' }))])));
await t('a sign-in with no phone session can’t add a phone', assertFails(setDoc(dev(plain, D), fresh())));
await t('a session for one phone can’t add another', assertFails(setDoc(dev(a, D), fresh())));
await t('the owner reads the list', assertSucceeds(getDocs(collection(plain, 'vaults/u1/devices'))));
await t('another account can’t read it', assertFails(getDoc(dev(u2, A))));
await t('signed out can’t read it', assertFails(getDoc(dev(anon, A))));
await t('another account can’t add a phone', assertFails(setDoc(dev(u2, A), fresh())));
await t('no vault record, no phones', assertFails(setDoc(dev(env.authenticatedContext('u2', { device: D }).firestore(), D, 'u2'), fresh())));
await t('a bad id is refused', assertFails(setDoc(dev(phone('D'.repeat(32)), 'D'.repeat(32)), fresh())));
await t('a short id is refused', assertFails(setDoc(dev(phone('d'.repeat(31)), 'd'.repeat(31)), fresh())));
await t('a phone’s own time is refused', assertFails(setDoc(dev(d, D), fresh({ lastSeen: Timestamp.now() }))));
await t('a wrong key size is refused', assertFails(setDoc(dev(d, D), fresh({ publicKey: bytes(33) }))));
await t('an unknown platform is refused', assertFails(setDoc(dev(d, D), fresh({ platform: 'web' }))));
await t('a long name is refused', assertFails(setDoc(dev(d, D), fresh({ name: 'x'.repeat(41) }))));
await t('extra fields are refused', assertFails(setDoc(dev(d, D), fresh({ email: 'x@example.com' }))));
await t('a phone can’t arrive already holding a new key', assertFails(setDoc(dev(d, D), fresh({ rekeyVersion: 2, rekeyFrom: bytes(32), rekeyBox: bytes(73) }))));
await t('adding over an existing phone is refused', assertFails(setDoc(dev(a, A), fresh())));

// The vault's contents need a phone session.
await t('a phone on the list reads and writes items', assertSucceeds((async () => {
  await getDoc(item(lostPhone));
  await setDoc(item(a, 'i2'), tombstone());
})()));
await t('a sign-in with no phone session can’t read items', assertFails(getDoc(item(plain))));
await t('a sign-in with no phone session can’t write items', assertFails(setDoc(item(plain, 'i3'), tombstone())));
await t('a session for a phone that isn’t on the list can’t read items', assertFails(getDoc(item(d))));
await t('a sign-in with no phone session can’t change the vault record', assertFails(updateDoc(vault(plain), { recovery: bytes(73, 2), updated: serverTimestamp() })));
await t('a phone can replace the recovery box', assertSucceeds(updateDoc(vault(a), { recovery: bytes(73, 1), updated: serverTimestamp() })));
await t('the session check doesn’t change without a new key', assertFails(updateDoc(vault(a), { sessionCheck: bytes(32, 9), updated: serverTimestamp() })));

// Approving a new phone.
await t('a new phone asks with only its sign-in', assertSucceeds(setDoc(doc(plain, 'vaults/u1/requests/r1'), { publicKey: bytes(32, 1), device: 'Pixel', created: serverTimestamp() })));
await t('a sign-in with no phone session can’t answer', assertFails(updateDoc(doc(plain, 'vaults/u1/requests/r1'), { approverKey: bytes(32, 2), box: bytes(73, 2) })));
await t('a phone on the list answers', assertSucceeds(updateDoc(doc(a, 'vaults/u1/requests/r1'), { approverKey: bytes(32, 2), box: bytes(73, 2) })));

// Checking in.
await t('checking in moves last seen', assertSucceeds(updateDoc(dev(a, A), { lastSeen: serverTimestamp() })));
await t('checking in for another phone is refused without a session', assertFails(updateDoc(dev(plain, A), { lastSeen: serverTimestamp() })));
await t('checking in with a phone’s own time is refused', assertFails(updateDoc(dev(a, A), { lastSeen: Timestamp.now() })));
await t('the public key never changes', assertFails(updateDoc(dev(a, A), { publicKey: bytes(32, 9), lastSeen: serverTimestamp() })));
await t('the name doesn’t change on check-in', assertFails(updateDoc(dev(a, A), { name: 'Stolen', lastSeen: serverTimestamp() })));
await t('a new key can’t be slipped in without a new vault key', assertFails(updateDoc(dev(a, B), { rekeyVersion: 2, rekeyFrom: bytes(32), rekeyBox: bytes(73), tag: bytes(32, 4), tagVersion: 2 })));

// Removing the lost phone: one write for the vault record and the phones.
const removal = (db, { version = 2, check = bytes(57, 5), recovery = bytes(73, 6), proof = bytes(32, 7), session = bytes(32, 5) } = {}) => {
  const batch = writeBatch(db);
  const record = { keyVersion: version, keyCheck: check, recovery, updated: serverTimestamp() };
  if (session) record.sessionCheck = session;
  batch.update(vault(db), record);
  for (const id of [A, B]) {
    batch.update(dev(db, id), { rekeyVersion: version, rekeyFrom: bytes(32, 8), rekeyBox: bytes(73, 8), tag: bytes(32, 9), tagVersion: version });
  }
  batch.update(dev(db, LOST), { removed: true, removedAt: serverTimestamp(), removalProof: proof, removalVersion: version - 1 });
  return batch.commit();
};
await t('the key version can’t skip ahead', assertFails(removal(a, { version: 3 })));
await t('a new key version needs a new recovery box', assertFails(updateDoc(vault(a), { keyVersion: 2, keyCheck: bytes(57, 5), sessionCheck: bytes(32, 5), updated: serverTimestamp() })));
await t('a new key version needs a key check', assertFails(updateDoc(vault(a), { keyVersion: 2, recovery: bytes(73, 6), sessionCheck: bytes(32, 5), updated: serverTimestamp() })));
await t('a new key version needs a new session check', assertFails(removal(a, { session: null })));
await t('a session check of the wrong size is refused', assertFails(removal(a, { session: bytes(31) })));
await t('a key check of the wrong size is refused', assertFails(removal(a, { check: bytes(56) })));
await t('a removal proof of the wrong size is refused', assertFails(removal(a, { proof: bytes(31) })));
await t('a sign-in with no phone session can’t remove a phone', assertFails(removal(plain)));
await t('another account can’t remove a phone', assertFails(updateDoc(dev(u2, LOST), { removed: true, removedAt: serverTimestamp(), removalProof: bytes(32), removalVersion: 1 })));
await t('the removal goes through in one write', assertSucceeds(removal(a)));
let lost;
await env.withSecurityRulesDisabled(async (c) => { lost = (await getDoc(dev(c.firestore(), LOST))).data(); });
await t('the removed phone is marked, with its proof and no new key', (async () => {
  const ok = lost.removed === true && lost.removalVersion === 1 && lost.removalProof.toUint8Array().length === 32 && !('rekeyBox' in lost);
  if (!ok) throw new Error(JSON.stringify(lost));
})());
await t('the key version can’t go back', assertFails(updateDoc(vault(a), { keyVersion: 1, updated: serverTimestamp() })));
await t('a phone that stays checks in with its new tag', assertSucceeds(updateDoc(dev(b, B), { lastSeen: serverTimestamp() })));
await t('a phone that stays still reads items', assertSucceeds(getDoc(item(b))));
await t('a phone that stays can’t be handed a box for a version that isn’t new', assertFails(updateDoc(dev(b, B), { rekeyFrom: bytes(32, 1), rekeyBox: bytes(73, 1) })));

// The removed phone is cut off, though its session is still signed in.
await t('a removed phone can’t read items', assertFails(getDoc(item(lostPhone))));
await t('a removed phone can’t write items', assertFails(setDoc(item(lostPhone, 'i4'), tombstone())));
await t('a removed phone can’t delete items', assertFails(deleteDoc(item(lostPhone))));
await t('a removed phone can’t change the vault record', assertFails(updateDoc(vault(lostPhone), { recovery: bytes(73, 3), updated: serverTimestamp() })));
await t('a removed phone can’t delete the vault record', assertFails(deleteDoc(vault(lostPhone))));
await t('a removed phone can’t approve a new phone', assertFails(updateDoc(doc(lostPhone, 'vaults/u1/requests/r1'), { approverKey: bytes(32, 3), box: bytes(73, 3) })));
await t('a removed phone can’t check in', assertFails(updateDoc(dev(lostPhone, LOST), { lastSeen: serverTimestamp() })));
await t('a removed phone can’t undo its removal', assertFails(updateDoc(dev(lostPhone, LOST), { removed: false })));
await t('a removed phone can’t mark the others removed', assertFails(updateDoc(dev(lostPhone, B), { removed: true, removedAt: serverTimestamp(), removalProof: bytes(32), removalVersion: 2 })));
await t('a removed phone can’t take a new key', assertFails(updateDoc(dev(a, LOST), { rekeyVersion: 2, rekeyFrom: bytes(32), rekeyBox: bytes(73), tag: bytes(32), tagVersion: 2 })));
await t('a removed phone can’t be overwritten', assertFails(setDoc(dev(lostPhone, LOST), fresh())));
await t('a removed phone can’t delete its record to start over', assertFails(deleteDoc(dev(lostPhone, LOST))));
await t('a removed record can’t keep a new key', assertFails(updateDoc(dev(a, A), { removed: true, removedAt: serverTimestamp(), removalProof: bytes(32), removalVersion: 2 })));
await t('signing out marks the phone and drops its new key', assertSucceeds(updateDoc(dev(a, A), {
  removed: true, removedAt: serverTimestamp(), removalProof: bytes(32), removalVersion: 2,
  rekeyVersion: deleteField(), rekeyFrom: deleteField(), rekeyBox: deleteField(),
})));
await t('a signed-out phone’s session reads nothing more', assertFails(getDoc(item(a))));

// Deleting the account.
await t('a phone that’s still on the account can’t be deleted', assertFails(deleteDoc(dev(b, B))));
await t('a sign-in from more than five minutes ago can’t delete the vault', assertFails(deleteDoc(vault(google(now - 600)))));
await t('a phone session doesn’t count as signing in again', assertFails(deleteDoc(vault(env.authenticatedContext('u1', { device: LOST, auth_time: now, firebase: custom }).firestore()))));
await t('another account can’t delete', assertFails(deleteDoc(vault(env.authenticatedContext('u2', { firebase: { sign_in_provider: 'google.com', identities: {} } }).firestore(), 'u1'))));
await t('a fresh Google or Apple sign-in clears items, then the vault record', assertSucceeds((async () => {
  const again = google(now);
  for (const id of ['i1', 'i2']) await deleteDoc(item(again, id));
  await deleteDoc(vault(again));
})()));
await t('once the vault is gone, every record can be deleted', assertSucceeds((async () => {
  for (const id of [A, B, LOST]) await deleteDoc(dev(plain, id));
})()));

console.log(`${pass} passed, ${fail} failed`);
await env.cleanup();
process.exit(fail ? 1 : 0);
