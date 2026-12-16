// Rules tests for the phones on an account (firestore.rules, KEYS.md
// "Removing a phone"). Run against the Firestore emulator on port 8085, on a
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

const A = 'a'.repeat(32), B = 'b'.repeat(32), LOST = 'c'.repeat(32);
const created = Timestamp.fromDate(new Date('2026-12-01T00:00:00Z'));
await env.withSecurityRulesDisabled(async (c) => {
  await setDoc(doc(c.firestore(), 'vaults/u1'), { version: 1, recovery: bytes(73, 1), created, updated: Timestamp.now() });
});
const u1 = env.authenticatedContext('u1').firestore();
const u2 = env.authenticatedContext('u2').firestore();
const anon = env.unauthenticatedContext().firestore();
const dev = (db, id, u = 'u1') => doc(db, `vaults/${u}/devices/${id}`);
const vault = (db, u = 'u1') => doc(db, `vaults/${u}`);
const fresh = (over = {}) => ({
  name: 'Android phone', platform: 'android', publicKey: bytes(32, 2), tag: bytes(32, 3), tagVersion: 1,
  added: serverTimestamp(), lastSeen: serverTimestamp(), ...over,
});

// Adding phones.
await t('a phone adds itself', assertSucceeds(setDoc(dev(u1, A), fresh())));
await t('a second and third phone add themselves', assertSucceeds(Promise.all([setDoc(dev(u1, B), fresh()), setDoc(dev(u1, LOST), fresh({ name: 'iPhone', platform: 'ios' }))])));
await t('the owner reads the list', assertSucceeds(getDocs(collection(u1, 'vaults/u1/devices'))));
await t('another account can’t read it', assertFails(getDoc(dev(u2, A))));
await t('signed out can’t read it', assertFails(getDoc(dev(anon, A))));
await t('another account can’t add a phone', assertFails(setDoc(dev(u2, 'd'.repeat(32)), fresh())));
await t('no vault record, no phones', assertFails(setDoc(dev(u2, 'd'.repeat(32), 'u2'), fresh())));
await t('a bad id is refused', assertFails(setDoc(dev(u1, 'D'.repeat(32)), fresh())));
await t('a short id is refused', assertFails(setDoc(dev(u1, 'd'.repeat(31)), fresh())));
await t('a phone’s own time is refused', assertFails(setDoc(dev(u1, 'd'.repeat(32)), fresh({ lastSeen: Timestamp.now() }))));
await t('a wrong key size is refused', assertFails(setDoc(dev(u1, 'd'.repeat(32)), fresh({ publicKey: bytes(33) }))));
await t('an unknown platform is refused', assertFails(setDoc(dev(u1, 'd'.repeat(32)), fresh({ platform: 'web' }))));
await t('a long name is refused', assertFails(setDoc(dev(u1, 'd'.repeat(32)), fresh({ name: 'x'.repeat(41) }))));
await t('extra fields are refused', assertFails(setDoc(dev(u1, 'd'.repeat(32)), fresh({ email: 'x@example.com' }))));
await t('a phone can’t arrive already holding a new key', assertFails(setDoc(dev(u1, 'd'.repeat(32)), fresh({ rekeyVersion: 2, rekeyFrom: bytes(32), rekeyBox: bytes(73) }))));
await t('adding over an existing phone is refused', assertFails(setDoc(dev(u1, A), fresh())));

// Checking in.
await t('checking in moves last seen', assertSucceeds(updateDoc(dev(u1, A), { lastSeen: serverTimestamp() })));
await t('checking in with a phone’s own time is refused', assertFails(updateDoc(dev(u1, A), { lastSeen: Timestamp.now() })));
await t('the public key never changes', assertFails(updateDoc(dev(u1, A), { publicKey: bytes(32, 9), lastSeen: serverTimestamp() })));
await t('the name doesn’t change on check-in', assertFails(updateDoc(dev(u1, A), { name: 'Stolen', lastSeen: serverTimestamp() })));
await t('a new key can’t be slipped in without a new vault key', assertFails(updateDoc(dev(u1, B), { rekeyVersion: 2, rekeyFrom: bytes(32), rekeyBox: bytes(73), tag: bytes(32, 4), tagVersion: 2 })));

// Removing the lost phone: one write for the vault record and the phones.
const removal = (db, { version = 2, check = bytes(57, 5), recovery = bytes(73, 6), proof = bytes(32, 7) } = {}) => {
  const batch = writeBatch(db);
  batch.update(vault(db), { keyVersion: version, keyCheck: check, recovery, updated: serverTimestamp() });
  for (const id of [A, B]) {
    batch.update(dev(db, id), { rekeyVersion: version, rekeyFrom: bytes(32, 8), rekeyBox: bytes(73, 8), tag: bytes(32, 9), tagVersion: version });
  }
  batch.update(dev(db, LOST), { removed: true, removedAt: serverTimestamp(), removalProof: proof, removalVersion: version - 1 });
  return batch.commit();
};
await t('the key version can’t skip ahead', assertFails(removal(u1, { version: 3 })));
await t('a new key version needs a new recovery box', assertFails(updateDoc(vault(u1), { keyVersion: 2, keyCheck: bytes(57, 5), updated: serverTimestamp() })));
await t('a new key version needs a key check', assertFails(updateDoc(vault(u1), { keyVersion: 2, recovery: bytes(73, 6), updated: serverTimestamp() })));
await t('a key check of the wrong size is refused', assertFails(removal(u1, { check: bytes(56) })));
await t('a removal proof of the wrong size is refused', assertFails(removal(u1, { proof: bytes(31) })));
await t('another account can’t remove a phone', assertFails(updateDoc(dev(u2, LOST), { removed: true, removedAt: serverTimestamp(), removalProof: bytes(32), removalVersion: 1 })));
await t('the removal goes through in one write', assertSucceeds(removal(u1)));
let lost;
await env.withSecurityRulesDisabled(async (c) => { lost = (await getDoc(dev(c.firestore(), LOST))).data(); });
await t('the removed phone is marked, with its proof and no new key', (async () => {
  const ok = lost.removed === true && lost.removalVersion === 1 && lost.removalProof.toUint8Array().length === 32 && !('rekeyBox' in lost);
  if (!ok) throw new Error(JSON.stringify(lost));
})());
await t('the key version can’t go back', assertFails(updateDoc(vault(u1), { keyVersion: 1, updated: serverTimestamp() })));
await t('a phone that stays checks in with its new tag', assertSucceeds(updateDoc(dev(u1, B), { lastSeen: serverTimestamp() })));
await t('a phone that stays can’t be handed a box for a version that isn’t new', assertFails(updateDoc(dev(u1, B), { rekeyFrom: bytes(32, 1), rekeyBox: bytes(73, 1) })));

// The removed phone can't come back.
await t('a removed phone can’t check in', assertFails(updateDoc(dev(u1, LOST), { lastSeen: serverTimestamp() })));
await t('a removed phone can’t undo its removal', assertFails(updateDoc(dev(u1, LOST), { removed: false })));
await t('a removed phone can’t take a new key', assertFails(updateDoc(dev(u1, LOST), { rekeyVersion: 2, rekeyFrom: bytes(32), rekeyBox: bytes(73), tag: bytes(32), tagVersion: 2 })));
await t('a removed phone can’t be overwritten', assertFails(setDoc(dev(u1, LOST), fresh())));
await t('a removed record can’t keep a new key', assertFails(updateDoc(dev(u1, A), { removed: true, removedAt: serverTimestamp(), removalProof: bytes(32), removalVersion: 2 })));
await t('signing out marks the phone and drops its new key', assertSucceeds(updateDoc(dev(u1, A), {
  removed: true, removedAt: serverTimestamp(), removalProof: bytes(32), removalVersion: 2,
  rekeyVersion: deleteField(), rekeyFrom: deleteField(), rekeyBox: deleteField(),
})));

// Deleting.
await t('a phone that’s still on the account can’t be deleted', assertFails(deleteDoc(dev(u1, B))));
await t('a removed record can be deleted', assertSucceeds(deleteDoc(dev(u1, LOST))));
await t('another account can’t delete', assertFails(deleteDoc(dev(u2, A))));
await t('once the vault is gone, every record can be deleted', assertSucceeds((async () => {
  await deleteDoc(vault(u1));
  await deleteDoc(dev(u1, B));
})()));

console.log(`${pass} passed, ${fail} failed`);
await env.cleanup();
process.exit(fail ? 1 : 0);
