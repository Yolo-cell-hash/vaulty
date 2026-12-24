// Vaulty's server side: counts each account's photo storage, clears what a
// deleted account leaves behind, and emails people about their account
// (email.js, off for now). It never sees inside anything: photos and items are
// sealed on the phone (KEYS.md), so all it reads are object names and sizes,
// and that something changed.
//
// usage/{uid}                  { bytes, updated, quota?, plan?, bonus?, invite? }  storage.rules reads it to refuse
//                              uploads past the quota. `quota` and `plan` are a paid plan's (billing.js), `bonus`
//                              and `invite` an invitation's (invites.js).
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
import { onDocumentCreated } from 'firebase-functions/v2/firestore';
import { HttpsError, onCall, onRequest } from 'firebase-functions/v2/https';
import { onMessagePublished } from 'firebase-functions/v2/pubsub';
import { onSchedule } from 'firebase-functions/v2/scheduler';
import { onObjectDeleted, onObjectFinalized } from 'firebase-functions/v2/storage';
import * as v1 from 'firebase-functions/v1';

import { PurchaseError, appleNotified, claimPurchase, googleNotified, releasePurchases, sweepPlans } from './billing.js';
import { emailTriggers, emailsRun } from './email.js';
import { InviteError, clearInvites, myInvite, settleInvite, sweepInvites, useInvite } from './invites.js';

/// Must match the Cloud Storage bucket's location, and is Firestore's too.
export const REGION = 'asia-south1';

/// Tombstones for deleted photos are kept this long, longer than any storage
/// event is late, then cleared by the daily sweep.
export const TOMBSTONE_DAYS = 30;

/// The website (WEB.md): a browser's link record (webLinks/{linkId}) is only a
/// mailbox for the phone's answer, read once while the code is on screen, and
/// a session lasts at most an hour. Unanswered links never get `expires`, so
/// links go by `created`.
export const LINK_HOURS = 24;
/// Expired session records (vaults/{uid}/webSessions/{linkId}) stay on the
/// phone's "Open on a computer" list this long (PRIVACY.md).
export const SESSION_DAYS = 30;
/// A browser's anonymous sign-in, unused this long, is deleted.
export const ANONYMOUS_DAYS = 7;

const DAY = 24 * 60 * 60 * 1000;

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

/**
 * Everything an account left: sealed photos, the vault record and its items,
 * the counts, its invitations, and its hold on a store subscription. The
 * subscription itself is the store's: only its owner can cancel it there.
 */
export async function clearAccount(uid) {
  await bucket().deleteFiles({ prefix: `vaults/${uid}/` });
  await db().recursiveDelete(db().doc(`vaults/${uid}`));
  await releasePurchases(uid);
  await clearInvites(uid);
  await db().recursiveDelete(db().doc(`usage/${uid}`));
  // Again, for a purchase or a code that was still being saved the first time.
  // One saved later than this comes with a new usage record, which [sweep] finds.
  await releasePurchases(uid);
  await clearInvites(uid);
  await db().doc(`emailsSent/${uid}`).delete();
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

/**
 * True for the website's anonymous sign-ins: no sign-in method, email or
 * phone number. Every Vaulty account has at least one, so a real account is
 * never taken for one of these.
 */
export function isAnonymous(user) {
  return (user.providerData ?? []).length === 0 && !user.email && !user.phoneNumber;
}

/** When an account last signed in or refreshed its sign-in, in ms. */
function lastSeen(user) {
  const m = user.metadata ?? {};
  const times = [m.lastRefreshTime, m.lastSignInTime, m.creationTime].map((t) => (t ? Date.parse(t) : NaN));
  return Math.max(...times.filter((t) => !Number.isNaN(t)), 0);
}

// gRPC codes for a document changed or gone since the query read it.
const FAILED_PRECONDITION = 9;
const NOT_FOUND = 5;

/**
 * Deletes every document [query] finds, a page at a time. Each delete only
 * goes ahead if the document is as the query read it, so one rewritten
 * meanwhile (a browser making a fresh link with the same id) is kept. Any
 * other failed delete throws, rather than reading the same page forever.
 */
async function deleteAll(query) {
  let count = 0;
  for (;;) {
    const page = await query.limit(500).get();
    if (page.empty) return count;
    const writer = db().bulkWriter();
    // BulkWriter.close() resolves even when deletes fail, so keep each outcome.
    const outcomes = page.docs.map((d) =>
      writer.delete(d.ref, { lastUpdateTime: d.updateTime }).then(
        () => 'deleted',
        (e) => (e.code === FAILED_PRECONDITION || e.code === NOT_FOUND ? 'changed' : e),
      ),
    );
    await writer.close();
    const results = await Promise.all(outcomes);
    const failed = results.filter((r) => r instanceof Error);
    if (failed.length) throw new Error(`${failed.length} of ${page.size} deletes failed`, { cause: failed[0] });
    const deleted = results.filter((r) => r === 'deleted').length;
    count += deleted;
    // Everything on the page changed under us: stop rather than read it again.
    if (deleted === 0) return count;
  }
}

/** Website link records older than [LINK_HOURS]. */
export const sweepLinks = (now) =>
  deleteAll(db().collection('webLinks').where('created', '<', Timestamp.fromMillis(now.getTime() - LINK_HOURS * 60 * 60 * 1000)));

/**
 * Website session records that expired more than [SESSION_DAYS] ago. Needs the
 * collection-group index in firestore.indexes.json.
 */
export const sweepSessions = (now) =>
  deleteAll(
    db().collectionGroup('webSessions').where('expires', '<', Timestamp.fromMillis(now.getTime() - SESSION_DAYS * DAY)),
  );

/** Each account's count of the emails it got (email.js), once its day (UTC) is over. */
export const sweepEmailCounts = (now) =>
  deleteAll(db().collection('emailsSent').where('day', '<', now.toISOString().slice(0, 10)));

/**
 * Anonymous sign-ins (the website's browsers) not seen for [ANONYMOUS_DAYS].
 * One pass over every account a day is fine at today's size. Around 100k
 * accounts, look again: Identity Platform's automatic clean-up of anonymous
 * users is the alternative, but needs the project upgraded to it.
 */
export async function sweepAnonymous(now) {
  const cutoff = now.getTime() - ANONYMOUS_DAYS * DAY;
  const old = [];
  let pageToken;
  do {
    const page = await getAuth().listUsers(1000, pageToken);
    for (const user of page.users) if (isAnonymous(user) && lastSeen(user) < cutoff) old.push(user.uid);
    pageToken = page.pageToken;
  } while (pageToken);
  let deleted = 0;
  for (let i = 0; i < old.length; i += 1000) {
    const result = await getAuth().deleteUsers(old.slice(i, i + 1000));
    deleted += result.successCount;
    for (const e of result.errors) console.warn('anonymous user not deleted', old[i + e.index], e.error?.code);
  }
  return deleted;
}

/** Runs one part of the sweep; a failure is logged and the rest goes on. */
async function step(name, job) {
  try {
    return await job();
  } catch (e) {
    console.error(`sweep: ${name} failed`, e);
    return null;
  }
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
 * The daily sweep: clears accounts deleted while a cleanup was cut off, old
 * tombstones, plans that ended without a word from the store, invitations
 * whose moment was missed, past days' email counts, and what the website leaves
 * behind (old link and session records, unused anonymous sign-ins). Photos a
 * live account no longer uses are the phone's to clear (PhotoSync.collect):
 * which item names which photo is sealed, so the server can't tell.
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
    // close() resolves even when deletes fail; count only what went, and log
    // the rest (the next sweep tries again).
    const outcomes = old.docs.map((d) =>
      writer.delete(d.ref).then(
        () => true,
        (e) => {
          console.warn('tombstone not deleted', uid, d.id, e.code);
          return false;
        },
      ),
    );
    await writer.close();
    tombstones += (await Promise.all(outcomes)).filter(Boolean).length;
  }
  // Each logs and carries on if it fails: the session query, for one, fails
  // until its index has finished building after a deploy.
  const plans = await step('plans', () => sweepPlans(now));
  const invites = await step('invites', () => sweepInvites());
  const links = await step('links', () => sweepLinks(now));
  const sessions = await step('sessions', () => sweepSessions(now));
  const anonymous = await step('anonymous', () => sweepAnonymous(now));
  const emailCounts = await step('email counts', () => sweepEmailCounts(now));
  return { orphans: orphans.length, tombstones, plans, invites, links, sessions, anonymous, emailCounts };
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
// this catches whatever a cut-off deletion left. The website's anonymous
// sign-ins never have a vault, so their deletion (by the browser on sign-out,
// or by the sweep) has nothing to clear.
export const clearDeletedAccount = v1
  .region(REGION)
  .auth.user()
  .onDelete(async (user) => {
    if (isAnonymous(user)) return;
    await clearAccount(user.uid);
  });

export const dailySweep = onSchedule({ schedule: 'every day 03:00', timeZone: 'Asia/Kolkata' }, async () => {
  const result = await sweep();
  console.log('sweep', result);
});

/** The account calling, or a refusal. The website's browsers sign in anonymously and have none. */
function signedIn(request) {
  const provider = request.auth?.token?.firebase?.sign_in_provider;
  if (!request.auth || provider === 'anonymous') throw new HttpsError('unauthenticated', 'sign in first');
  return request.auth.uid;
}

// ── Inviting a friend (invites.js, INVITES.md) ───────────────────────────

/// { code? }: with a friend's code, enters it → { status: 'waiting' | 'done' };
/// without, this account's own → { code }.
export const invite = onCall(async (request) => {
  const uid = signedIn(request);
  const code = request.data?.code;
  const created = Date.parse((await getAuth().getUser(uid)).metadata.creationTime);
  try {
    return code == null ? await myInvite(uid, created) : await useInvite(uid, code, created);
  } catch (e) {
    if (e instanceof InviteError) throw new HttpsError('failed-precondition', e.reason);
    throw e;
  }
});

/// A code counts once the friend has saved a few memories. For everyone else
/// this reads one record and stops.
export const itemSaved = onDocumentCreated('vaults/{uid}/items/{itemId}', async (event) => {
  const status = await settleInvite(event.params.uid);
  if (status !== 'none') console.log('invite', status);
});

// ── The paid plan (billing.js, BILLING.md) ───────────────────────────────

/// The phone sends each purchase here, and again when the app opens.
/// { store: 'google' | 'apple', purchase, restore } → { status: 'active' | 'pending' | 'ended' }
export const checkPurchase = onCall(async (request) => {
  const uid = signedIn(request);
  try {
    return await claimPurchase(uid, request.data ?? {});
  } catch (e) {
    if (e instanceof PurchaseError) {
      console.warn('purchase refused', e.reason, e.message);
      throw new HttpsError(e.reason === 'other_account' ? 'permission-denied' : 'invalid-argument', e.reason);
    }
    // The store couldn't be asked. The phone keeps the purchase and tries again.
    console.error('purchase not checked', e);
    throw new HttpsError('unavailable', 'try again');
  }
});

/// Play Console → Monetization setup → Real-time developer notifications.
export const PLAY_TOPIC = 'play-billing';
export const playNotification = onMessagePublished({ topic: PLAY_TOPIC, retry: true }, async (event) => {
  let message;
  try {
    message = event.data.message.json;
  } catch {
    console.warn('Play notification is not JSON');
    return;
  }
  console.log('Play notification', message?.subscriptionNotification?.notificationType, await googleNotified(message));
});

/// App Store Connect → App Information → App Store Server Notifications (V2).
/// Open to anyone, so nothing in it counts until Apple's signature is checked.
export const appStoreNotification = onRequest(async (request, response) => {
  const payload = request.body?.signedPayload;
  if (request.method !== 'POST' || typeof payload !== 'string') {
    response.status(400).end();
    return;
  }
  try {
    console.log('App Store notification', await appleNotified(payload));
    response.status(200).end();
  } catch (e) {
    if (e instanceof PurchaseError) {
      console.warn('App Store notification refused', e.message);
      response.status(400).end();
      return;
    }
    // Apple sends it again later.
    console.error('App Store notification failed', e);
    response.status(500).end();
  }
});

// email-welcome, email-newPhone, email-openedOnComputer,
// email-recoveryKeyReplaced and email-accountDeleted, or none while emails
// are off.
export const email = emailsRun() ? emailTriggers(REGION) : {};
