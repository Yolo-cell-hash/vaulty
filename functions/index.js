// Vaulty's server side: counts each account's photo storage, and clears what a
// deleted account leaves behind. It never sees inside anything: photos and
// items are sealed on the phone (KEYS.md), so all it reads are object names
// and sizes.
//
// usage/{uid}                  { bytes, updated }  storage.rules reads it to refuse uploads past the quota
// usage/{uid}/photos/{photoId} { generation, size, deleted, deletedAt? }
//
// Storage events can arrive twice or out of order, so each photo keeps an
// entry with the object generation it last counted. A repeat changes nothing,
// and an older event than the one already counted is ignored. Uploads are
// write-once (storage.rules), so a newer generation of a photo id only exists
// after the older one was deleted.

import { initializeApp } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { FieldValue, Timestamp, getFirestore } from 'firebase-admin/firestore';
import { getStorage } from 'firebase-admin/storage';
import { defineString } from 'firebase-functions/params';
import { setGlobalOptions } from 'firebase-functions/v2';
import { onSchedule } from 'firebase-functions/v2/scheduler';
import { onObjectDeleted, onObjectFinalized } from 'firebase-functions/v2/storage';
import * as v1 from 'firebase-functions/v1';

/// Must match the Cloud Storage bucket's location, and is Firestore's too.
export const REGION = 'asia-south1';

/// Tombstones for deleted photos are kept this long, longer than any storage
/// event is late, then cleared by the daily sweep.
export const TOMBSTONE_DAYS = 30;

initializeApp();
setGlobalOptions({ region: REGION, maxInstances: 10 });

/// The bucket the app writes photos to (FirebaseStorage.instance), set per
/// project in .env.<projectId>. Named rather than left to the default, which
/// can be the older <project>.appspot.com bucket.
const PHOTO_BUCKET = defineString('PHOTO_BUCKET');
const photoEvents = { bucket: PHOTO_BUCKET };
const bucket = () => getStorage().bucket(PHOTO_BUCKET.value());

const db = () => getFirestore();
const PHOTO = /^vaults\/([^/]+)\/photos\/([^/]+)$/;

/** The account and photo an object name belongs to, or null. */
export function parsePhoto(name) {
  const m = PHOTO.exec(name ?? '');
  return m ? { uid: m[1], photoId: m[2] } : null;
}

const newer = (a, b) => BigInt(a) > BigInt(b);

/** Counts an uploaded photo once, whatever order its events arrive in. */
export async function photoUploaded(uid, photoId, generation, size) {
  const usage = db().doc(`usage/${uid}`);
  const entry = usage.collection('photos').doc(photoId);
  await db().runTransaction(async (tx) => {
    const seen = await tx.get(entry);
    const old = seen.exists ? seen.data() : null;
    // A repeat, or older than what's counted: its delete has been seen.
    if (old && !newer(generation, old.generation)) return;
    const delta = size - (old && !old.deleted ? old.size : 0);
    tx.set(entry, { generation: String(generation), size, deleted: false });
    tx.set(usage, { bytes: FieldValue.increment(delta), updated: FieldValue.serverTimestamp() }, { merge: true });
  });
}

/**
 * Takes a deleted photo off the count. Its tombstone stops a late upload
 * event from counting it again. A count this makes for an account that's
 * gone (its events arriving after the cleanup) is cleared by [sweep].
 */
export async function photoDeleted(uid, photoId, generation) {
  const usage = db().doc(`usage/${uid}`);
  const entry = usage.collection('photos').doc(photoId);
  await db().runTransaction(async (tx) => {
    const [account, seen] = await Promise.all([tx.get(usage), tx.get(entry)]);
    const old = seen.exists ? seen.data() : null;
    // A newer upload of this id is already counted, or this is a repeat.
    if (old && (newer(old.generation, generation) || (old.deleted && old.generation === String(generation)))) return;
    const counted = old && !old.deleted ? old.size : 0;
    tx.set(entry, { generation: String(generation), size: 0, deleted: true, deletedAt: FieldValue.serverTimestamp() });
    // Never below zero, whatever was missed.
    const bytes = Math.max(0, (account.exists ? (account.data().bytes ?? 0) : 0) - counted);
    tx.set(usage, { bytes, updated: FieldValue.serverTimestamp() }, { merge: true });
  });
}

/** Everything an account left: sealed photos, the vault record and its items, the count. */
export async function clearAccount(uid) {
  await bucket().deleteFiles({ prefix: `vaults/${uid}/` });
  await db().recursiveDelete(db().doc(`vaults/${uid}`));
  await db().recursiveDelete(db().doc(`usage/${uid}`));
}

/** Accounts among [uids] that Firebase Authentication no longer has. */
async function gone(uids) {
  const out = [];
  for (let i = 0; i < uids.length; i += 100) {
    const batch = uids.slice(i, i + 100);
    const { notFound } = await getAuth().getUsers(batch.map((uid) => ({ uid })));
    out.push(...notFound.map((n) => n.uid));
  }
  return out;
}

/** Account ids with a folder in the bucket. */
async function bucketAccounts() {
  const uids = [];
  let pageToken;
  do {
    const [, next, response] = await bucket().getFiles({ prefix: 'vaults/', delimiter: '/', autoPaginate: false, pageToken });
    for (const prefix of response?.prefixes ?? []) uids.push(prefix.split('/')[1]);
    pageToken = next?.pageToken;
  } while (pageToken);
  return uids;
}

/**
 * The daily sweep: clears accounts deleted while a cleanup was cut off, and
 * old tombstones. Photos a live account no longer uses are the phone's to
 * clear (PhotoSync.collect): which item names which photo is sealed, so the
 * server can't tell.
 */
export async function sweep(now = new Date()) {
  const counted = (await db().collection('usage').listDocuments()).map((d) => d.id);
  const vaults = (await db().collection('vaults').listDocuments()).map((d) => d.id);
  const all = [...new Set([...counted, ...(await bucketAccounts()), ...vaults])];
  const orphans = await gone(all);
  for (const uid of orphans) await clearAccount(uid);

  const cutoff = Timestamp.fromMillis(now.getTime() - TOMBSTONE_DAYS * 24 * 60 * 60 * 1000);
  let tombstones = 0;
  for (const uid of counted.filter((u) => !orphans.includes(u))) {
    const old = await db().collection(`usage/${uid}/photos`).where('deletedAt', '<', cutoff).get();
    const writer = db().bulkWriter();
    for (const d of old.docs) writer.delete(d.ref);
    await writer.close();
    tombstones += old.size;
  }
  return { orphans: orphans.length, tombstones };
}

export const countPhotoUpload = onObjectFinalized(photoEvents, async (event) => {
  const photo = parsePhoto(event.data.name);
  if (!photo) return;
  await photoUploaded(photo.uid, photo.photoId, event.data.generation, Number(event.data.size));
});

export const countPhotoDelete = onObjectDeleted(photoEvents, async (event) => {
  const photo = parsePhoto(event.data.name);
  if (!photo) return;
  await photoDeleted(photo.uid, photo.photoId, event.data.generation);
});

// The app deletes its server copies before the account (account_state.dart);
// this catches whatever a cut-off deletion left.
export const clearDeletedAccount = v1
  .region(REGION)
  .auth.user()
  .onDelete((user) => clearAccount(user.uid));

export const dailySweep = onSchedule({ schedule: 'every day 03:00', timeZone: 'Asia/Kolkata' }, async () => {
  const result = await sweep();
  console.log('sweep', result);
});
