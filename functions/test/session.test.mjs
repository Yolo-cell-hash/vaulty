// The startDeviceSession function and firestore.rules together, on the auth,
// Firestore and Functions emulators: `npm test` from functions/ (README there).
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { createRequire } from "node:module";

import { initializeApp as adminApp } from "firebase-admin/app";
import { getAuth as adminAuth } from "firebase-admin/auth";
import { getFirestore as adminFirestore } from "firebase-admin/firestore";
import { initializeApp, deleteApp } from "firebase/app";
import {
  connectAuthEmulator, getAuth, GoogleAuthProvider, signInWithCredential, signInWithCustomToken, signOut,
} from "firebase/auth";
import {
  connectFirestoreEmulator, deleteDoc, doc, getDoc, getFirestore, setDoc, setLogLevel, terminate, Bytes, serverTimestamp,
} from "firebase/firestore";
import { connectFunctionsEmulator, getFunctions, httpsCallable } from "firebase/functions";

const require = createRequire(import.meta.url);
const { issueDeviceSession } = require("../lib/session.js");

const projectId = process.env.GCLOUD_PROJECT ?? "demo-vaulty";
const uid = "u1";
const phoneA = "a".repeat(32);
const lostPhone = "b".repeat(32);

const admin = adminApp({ projectId });
const db = adminFirestore(admin);
const auth = adminAuth(admin);

const client = initializeApp({ projectId, apiKey: "fake-api-key" }, "client");
const clientAuth = getAuth(client);
connectAuthEmulator(clientAuth, "http://127.0.0.1:9099", { disableWarnings: true });
setLogLevel("silent");
const clientDb = getFirestore(client);
connectFirestoreEmulator(clientDb, "127.0.0.1", 8085);
const functions = getFunctions(client, "asia-south1");
connectFunctionsEmulator(functions, "127.0.0.1", 5001);
const startDeviceSession = httpsCallable(functions, "startDeviceSession");

const proof = (seed) => createHash("sha256").update(seed).digest(); // stands in for the HMAC
const hash = (bytes) => createHash("sha256").update(bytes).digest();
const b64 = (bytes) => Buffer.from(bytes).toString("base64");

const currentKeyProof = proof("current key");
const oldKeyProof = proof("old key");

async function clearFirestore() {
  const res = await fetch(`http://127.0.0.1:8085/emulator/v1/projects/${projectId}/databases/(default)/documents`, {
    method: "DELETE",
  });
  assert.ok(res.ok);
}

async function seedVault({ sessionCheck = hash(currentKeyProof), uid: user = uid } = {}) {
  const vault = { version: 1, recovery: randomBytes(73), created: new Date(), updated: new Date(), keyVersion: 1 };
  if (sessionCheck) vault.sessionCheck = sessionCheck;
  await db.doc(`vaults/${user}`).set(vault);
  for (const id of [phoneA, lostPhone]) {
    await db.doc(`vaults/${user}/devices/${id}`).set({
      name: "Phone", platform: "android", publicKey: randomBytes(32), tag: randomBytes(32), tagVersion: 1,
      added: new Date(), lastSeen: new Date(),
    });
  }
  await db.doc(`vaults/${user}/items/i1`).set({ version: 1, updated: new Date(), deleted: true });
}

/** A plain sign-in, as after Google or Apple, with no phone in it. */
async function plainSignIn() {
  await signInWithCustomToken(clientAuth, await auth.createCustomToken(uid));
}

/** Like device_session.dart: asks the function, then signs in with its token. */
async function phoneSession(deviceId, p) {
  const { data } = await startDeviceSession({ deviceId, proof: b64(p) });
  await signInWithCustomToken(clientAuth, data.token);
}

const readItem = () => getDoc(doc(clientDb, `vaults/${uid}/items/i1`));

async function refused(promise, code) {
  await assert.rejects(promise, (e) => {
    assert.match(String(e.code), new RegExp(code));
    return true;
  });
}

before(async () => {
  await auth.createUser({ uid }).catch(() => {});
});

after(async () => {
  await signOut(clientAuth);
  await terminate(clientDb);
  await deleteApp(client);
});

test("a phone with the current key gets a session carrying its id", async () => {
  await clearFirestore();
  await seedVault();
  await plainSignIn();
  await phoneSession(phoneA, currentKeyProof);
  const claims = (await clientAuth.currentUser.getIdTokenResult(true)).claims;
  assert.equal(claims.device, phoneA, "the claim survives a token refresh");
});

test("the rules: a sign-in with no phone in it reads nothing in the vault, a phone session does", async () => {
  await clearFirestore();
  await seedVault();
  await plainSignIn();
  await refused(readItem(), "permission-denied");
  await phoneSession(phoneA, currentKeyProof);
  assert.ok((await readItem()).exists());
});

test("a removed phone loses its session at once and can't get a new one", async () => {
  await clearFirestore();
  await seedVault();
  await plainSignIn();
  await phoneSession(lostPhone, oldKeyProof).catch(() => {}); // not yet: wrong key
  await phoneSession(lostPhone, currentKeyProof);
  assert.ok((await readItem()).exists());

  // Removal from phone A: new key, so a new session check, and the record marked.
  await db.doc(`vaults/${uid}`).update({ keyVersion: 2, sessionCheck: hash(proof("new key")) });
  await db.doc(`vaults/${uid}/devices/${lostPhone}`).update({ removed: true });

  await refused(readItem(), "permission-denied");
  await refused(
    setDoc(doc(clientDb, `vaults/${uid}/items/i2`), { version: 1, updated: serverTimestamp(), deleted: true }),
    "permission-denied",
  );
  // Under its own id, and posing as a new phone with the key it still has.
  await refused(phoneSession(lostPhone, currentKeyProof), "permission-denied");
  await refused(phoneSession("c".repeat(32), currentKeyProof), "permission-denied");
});

test("a phone session can't pass for the fresh sign-in that account deletion uses", async () => {
  await clearFirestore();
  await seedVault();
  await plainSignIn();
  await phoneSession(lostPhone, currentKeyProof);
  await db.doc(`vaults/${uid}/devices/${lostPhone}`).update({ removed: true });
  // Its session started seconds ago, but it's still refused.
  await refused(readItem(), "permission-denied");
});

test("a phone may add its own record only with the session for that id", async () => {
  await clearFirestore();
  await seedVault();
  const record = (id) => setDoc(doc(clientDb, `vaults/${uid}/devices/${id}`), {
    name: "New phone", platform: "ios", publicKey: Bytes.fromUint8Array(randomBytes(32)),
    tag: Bytes.fromUint8Array(randomBytes(32)), tagVersion: 1, added: serverTimestamp(), lastSeen: serverTimestamp(),
  });
  const newPhone = "d".repeat(32);
  await plainSignIn();
  await refused(record(newPhone), "permission-denied");
  await phoneSession(newPhone, currentKeyProof);
  await refused(record("e".repeat(32)), "permission-denied");
  await record(newPhone);
});

test("the wrong key, no sign-in or a malformed call is refused", async () => {
  await clearFirestore();
  await seedVault();
  await signOut(clientAuth);
  await refused(startDeviceSession({ deviceId: phoneA, proof: b64(currentKeyProof) }), "unauthenticated");
  await plainSignIn();
  await refused(phoneSession(phoneA, oldKeyProof), "permission-denied");
  await refused(startDeviceSession({ deviceId: "not-hex", proof: b64(currentKeyProof) }), "invalid-argument");
  await refused(startDeviceSession({ deviceId: phoneA, proof: b64(randomBytes(16)) }), "invalid-argument");
  await refused(startDeviceSession({ deviceId: phoneA }), "invalid-argument");
});

test("no vault yet: no session", async () => {
  await clearFirestore();
  await plainSignIn();
  await refused(phoneSession(phoneA, currentKeyProof), "failed-precondition");
});

test("a vault from before sessions takes the first phone's check, then holds to it", async () => {
  await clearFirestore();
  await seedVault({ sessionCheck: null });
  const first = await issueDeviceSession(db, auth, uid, { deviceId: phoneA, proof: b64(currentKeyProof) });
  assert.ok(first.token);
  assert.deepEqual(Buffer.from((await db.doc(`vaults/${uid}`).get()).get("sessionCheck")), hash(currentKeyProof));
  await assert.rejects(
    issueDeviceSession(db, auth, uid, { deviceId: lostPhone, proof: b64(oldKeyProof) }),
    (e) => e.code === "permission-denied",
  );
});

test("a fresh Google or Apple sign-in may clear the server copy, for account deletion", async () => {
  await clearFirestore();
  const google = GoogleAuthProvider.credential(JSON.stringify({ sub: "g1", email: "g1@example.com", email_verified: true }));
  const { user } = await signInWithCredential(clientAuth, google);
  await seedVault({ uid: user.uid });
  await deleteDoc(doc(clientDb, `vaults/${user.uid}/items/i1`));
  await deleteDoc(doc(clientDb, `vaults/${user.uid}`));
  await deleteDoc(doc(clientDb, `vaults/${user.uid}/devices/${phoneA}`));
});
