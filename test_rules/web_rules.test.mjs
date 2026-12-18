// The website's rules (KEYS.md, flow 6): a browser the phone approved reads
// and writes items like another phone while its session is open; that items
// stay the owner's otherwise, that email accounts write only once confirmed, and that
// the photo storage count is the server's to keep.
import { after, before, beforeEach, test } from 'node:test';
import { readFileSync } from 'node:fs';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import {
  Bytes,
  Timestamp,
  collection,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  serverTimestamp,
  setDoc,
  updateDoc,
  writeBatch,
} from 'firebase/firestore';

let env;
const OWNER = 'owner1';
const OTHER = 'other1';
const BROWSER = 'browserAnon1';

const bytes = (n) => Bytes.fromUint8Array(new Uint8Array(n).fill(7));
const inMinutes = (m) => Timestamp.fromMillis(Math.floor((Date.now() + m * 60000) / 1000) * 1000);

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-vaulty',
    // Host and port come from the emulator (firebase emulators:exec).
    firestore: { rules: readFileSync(new URL('../firestore.rules', import.meta.url), 'utf8') },
  });
});
after(() => env.cleanup());

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    for (const uid of [OWNER, OTHER]) {
      await setDoc(doc(db, `vaults/${uid}`), { version: 1, recovery: bytes(73), created: Timestamp.now(), updated: Timestamp.now() });
    }
    await setDoc(doc(db, `vaults/${OWNER}/items/a`), { version: 1, updated: Timestamp.now(), deleted: false, key: bytes(73), box: bytes(60) });
  });
});

const as = (uid) => env.authenticatedContext(uid).firestore();

async function browserPostsCode(createdAgo = 0) {
  if (createdAgo === 0) {
    await assertSucceeds(setDoc(doc(as(BROWSER), `webLinks/${BROWSER}`), { publicKey: bytes(32), created: serverTimestamp() }));
  } else {
    await env.withSecurityRulesDisabled((ctx) =>
      setDoc(doc(ctx.firestore(), `webLinks/${BROWSER}`), {
        publicKey: bytes(32),
        created: Timestamp.fromMillis(Date.now() - createdAgo * 60000),
      }),
    );
  }
}

function approve(db, { uid = OWNER, link = BROWSER, expires = inMinutes(15), linkExpires, box = bytes(200), session = true, label = 'Browser on a Mac' } = {}) {
  const batch = writeBatch(db);
  if (session) batch.set(doc(db, `vaults/${uid}/webSessions/${link}`), { label, created: serverTimestamp(), expires });
  batch.update(doc(db, `webLinks/${link}`), { uid, approverKey: bytes(32), box, expires: linkExpires ?? expires });
  return batch.commit();
}

test('a browser posts its own code, and only it can read the answer', async () => {
  await browserPostsCode();
  await assertFails(setDoc(doc(as(OTHER), `webLinks/${BROWSER}x`), { publicKey: bytes(32), created: serverTimestamp() }));
  await assertFails(setDoc(doc(as(BROWSER), `webLinks/${BROWSER}`), { publicKey: bytes(31), created: serverTimestamp() }));
  await assertFails(getDoc(doc(as(OWNER), `webLinks/${BROWSER}`)));
  await assertSucceeds(getDoc(doc(as(BROWSER), `webLinks/${BROWSER}`)));
  await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(), `webLinks/${BROWSER}`)));
});

test('the phone approves once, with the session record in the same batch', async () => {
  await browserPostsCode();
  await assertFails(approve(as(OWNER), { session: false }));
  await assertSucceeds(approve(as(OWNER)));
  await assertFails(approve(as(OTHER)), 'a second answer');
});

test('an approval is turned away when it breaks the limits', async () => {
  await browserPostsCode();
  await assertFails(approve(as(OWNER), { expires: inMinutes(61) }), 'longer than an hour');
  await assertFails(approve(as(OWNER), { expires: inMinutes(-1) }), 'already over');
  await assertFails(approve(as(OWNER), { expires: inMinutes(15), linkExpires: inMinutes(30) }), 'two different ends');
  await assertFails(approve(as(OWNER), { box: bytes(40) }), 'a box too small to be sealed');
  await assertFails(approve(as(OWNER), { box: bytes(1025) }), 'a box bigger than a vault key needs');
  await assertFails(approve(as(OWNER), { label: 'x'.repeat(41) }));
  await assertFails(approve(as(OWNER), { uid: OTHER }), 'into someone else’s vault');
  await assertFails(approve(as(BROWSER), { uid: BROWSER }), 'the browser approving itself');
  await assertFails(approve(as('novault1'), { uid: 'novault1' }), 'an account with no vault');
});

test('a code older than 5 minutes can’t be answered', async () => {
  await browserPostsCode(6);
  await assertFails(approve(as(OWNER)));
});

test('a session record can’t be made without answering a code', async () => {
  await assertFails(
    setDoc(doc(as(OWNER), `vaults/${OWNER}/webSessions/${BROWSER}`), { label: 'x', created: serverTimestamp(), expires: inMinutes(15) }),
  );
});

test('the browser reads items only while its session is open', async () => {
  await browserPostsCode();
  await assertFails(getDocs(collection(as(BROWSER), `vaults/${OWNER}/items`)), 'before approval');
  await assertSucceeds(approve(as(OWNER)));
  await assertSucceeds(getDocs(collection(as(BROWSER), `vaults/${OWNER}/items`)));
  await assertSucceeds(getDoc(doc(as(BROWSER), `vaults/${OWNER}/webSessions/${BROWSER}`)));
  await assertFails(getDoc(doc(as(BROWSER), `vaults/${OWNER}`)), 'not the vault record');
  await assertFails(getDocs(collection(as(BROWSER), `vaults/${OTHER}/items`)), 'not another vault');
  await assertFails(getDocs(collection(as(BROWSER), `vaults/${OWNER}/webSessions`)), 'not the list of sessions');
  await assertFails(
    updateDoc(doc(as(BROWSER), `vaults/${OWNER}/webSessions/${BROWSER}`), { expires: inMinutes(50) }),
    'can’t stretch its own session',
  );
});

test('an approved browser adds, changes and deletes items like a phone', async () => {
  const item = (version) => ({ version, updated: serverTimestamp(), deleted: false, key: bytes(73), box: bytes(60) });
  await browserPostsCode();
  await assertFails(setDoc(doc(as(BROWSER), `vaults/${OWNER}/items/b`), item(1)), 'before approval');
  await assertSucceeds(approve(as(OWNER)));
  await assertSucceeds(setDoc(doc(as(BROWSER), `vaults/${OWNER}/items/b`), item(1)));
  await assertSucceeds(setDoc(doc(as(BROWSER), `vaults/${OWNER}/items/a`), item(2)));
  await assertFails(setDoc(doc(as(BROWSER), `vaults/${OWNER}/items/a`), item(2)), 'over a version it hasn’t seen');
  await assertFails(setDoc(doc(as(BROWSER), `vaults/${OWNER}/items/a`), { ...item(3), box: bytes(262145) }), 'too big');
  await assertSucceeds(setDoc(doc(as(BROWSER), `vaults/${OWNER}/items/a`), { version: 3, updated: serverTimestamp(), deleted: true }));
  await assertFails(deleteDoc(doc(as(BROWSER), `vaults/${OWNER}/items/b`)), 'only a phone removes a document');
  await assertFails(setDoc(doc(as(BROWSER), `vaults/${OTHER}/items/c`), item(1)), 'not another vault');
  await assertSucceeds(deleteDoc(doc(as(OWNER), `vaults/${OWNER}/webSessions/${BROWSER}`)));
  await assertFails(setDoc(doc(as(BROWSER), `vaults/${OWNER}/items/b`), item(2)), 'after the phone signs it out');
});

test('the phone signs a browser out, and its reads stop', async () => {
  await browserPostsCode();
  await assertSucceeds(approve(as(OWNER)));
  await assertSucceeds(getDocs(collection(as(OWNER), `vaults/${OWNER}/webSessions`)));
  await assertSucceeds(deleteDoc(doc(as(OWNER), `vaults/${OWNER}/webSessions/${BROWSER}`)));
  await assertSucceeds(deleteDoc(doc(as(OWNER), `webLinks/${BROWSER}`)));
  await assertFails(getDocs(collection(as(BROWSER), `vaults/${OWNER}/items`)));
});

test('an expired session reads and writes nothing', async () => {
  await env.withSecurityRulesDisabled((ctx) =>
    setDoc(doc(ctx.firestore(), `vaults/${OWNER}/webSessions/${BROWSER}`), {
      label: 'x',
      created: Timestamp.fromMillis(Date.now() - 20 * 60000),
      expires: Timestamp.fromMillis(Date.now() - 60000),
    }),
  );
  await assertFails(getDocs(collection(as(BROWSER), `vaults/${OWNER}/items`)));
  await assertFails(
    setDoc(doc(as(BROWSER), `vaults/${OWNER}/items/a`), { version: 2, updated: serverTimestamp(), deleted: true }),
  );
});

test('the browser signs itself out; nobody else can touch its session', async () => {
  await browserPostsCode();
  await assertSucceeds(approve(as(OWNER)));
  await assertFails(deleteDoc(doc(as(OTHER), `vaults/${OWNER}/webSessions/${BROWSER}`)));
  await assertFails(deleteDoc(doc(as(OTHER), `webLinks/${BROWSER}`)));
  await assertSucceeds(deleteDoc(doc(as(BROWSER), `vaults/${OWNER}/webSessions/${BROWSER}`)));
  await assertSucceeds(deleteDoc(doc(as(BROWSER), `webLinks/${BROWSER}`)));
});

test('items are still the owner’s to read and write', async () => {
  const db = as(OWNER);
  await assertSucceeds(getDocs(collection(db, `vaults/${OWNER}/items`)));
  await assertSucceeds(setDoc(doc(db, `vaults/${OWNER}/items/b`), { version: 1, updated: serverTimestamp(), deleted: false, key: bytes(73), box: bytes(60) }));
  await assertSucceeds(setDoc(doc(db, `vaults/${OWNER}/items/a`), { version: 2, updated: serverTimestamp(), deleted: true }));
  await assertFails(getDocs(collection(as(OTHER), `vaults/${OWNER}/items`)));
  await assertFails(setDoc(doc(as(OTHER), `vaults/${OWNER}/items/c`), { version: 1, updated: serverTimestamp(), deleted: true }));
});

const emailAccount = (uid, confirmed) =>
  env.authenticatedContext(uid, { firebase: { sign_in_provider: 'password' }, email_verified: confirmed }).firestore();

test('an email account reaches its vault only once the email is confirmed', async () => {
  const item = { version: 1, updated: serverTimestamp(), deleted: false, key: bytes(73), box: bytes(60) };
  const waiting = emailAccount(OWNER, false);
  await assertFails(getDoc(doc(waiting, `vaults/${OWNER}`)));
  await assertFails(setDoc(doc(waiting, `vaults/${OWNER}/items/b`), item));
  const confirmed = emailAccount(OWNER, true);
  await assertSucceeds(getDoc(doc(confirmed, `vaults/${OWNER}`)));
  await assertSucceeds(setDoc(doc(confirmed, `vaults/${OWNER}/items/b`), item));
  // Apple and Google confirm the email themselves.
  const google = env.authenticatedContext(OWNER, { firebase: { sign_in_provider: 'google.com' } }).firestore();
  await assertSucceeds(getDoc(doc(google, `vaults/${OWNER}`)));
});

test('the photo storage count is read by its owner and written only by the server', async () => {
  await env.withSecurityRulesDisabled((ctx) => setDoc(doc(ctx.firestore(), `usage/${OWNER}`), { bytes: 1000 }));
  await assertSucceeds(getDoc(doc(as(OWNER), `usage/${OWNER}`)));
  await assertFails(setDoc(doc(as(OWNER), `usage/${OWNER}`), { bytes: 0 }));
  await assertFails(updateDoc(doc(as(OWNER), `usage/${OWNER}`), { bytes: 0 }));
  await assertFails(deleteDoc(doc(as(OWNER), `usage/${OWNER}`)));
  await assertFails(setDoc(doc(as(OWNER), `usage/${OWNER}/photos/p1`), { size: 0 }));
  await assertFails(getDoc(doc(as(OTHER), `usage/${OWNER}`)));
  await assertFails(getDoc(doc(emailAccount(OWNER, false), `usage/${OWNER}`)));
});
