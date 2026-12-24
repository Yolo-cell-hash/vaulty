// Inviting a friend (INVITES.md): both accounts get twice the free room, once
// each, when a new account that entered a friend's code has saved a few
// memories. The server decides all of it; the app only shows it.
//
// invites/{code}    { uid }  whose code it is. Server only.
// referrals/{uid}   { inviter?, at, counted }  the account that entered a code,
//                   and whether it has paid out. Server only.
// usage/{uid}       gains `bonus` (bytes on top of the free quota, read by
//                   storage.rules) once doubled, and `invite` for the app:
//                   { code, until, used?: 'waiting' | 'done' }

import { randomInt } from 'node:crypto';

import { FieldValue, Timestamp, getFirestore } from 'firebase-admin/firestore';

const MIB = 1024 * 1024;
const DAY = 24 * 60 * 60 * 1000;

/// The free room, and what an invitation adds. The first must match
/// PhotoSync.defaultQuota and storage.rules.
export const FREE_QUOTA = 250 * MIB;
export const INVITE_BONUS = 250 * MIB;

/// A code only works on an account this new: it's for people who joined
/// because of it.
export const INVITE_DAYS = 30;

/// Memories a friend saves before it counts, so an empty account made for the
/// room earns nothing. Matches Invite.memories in lib/services/invites.dart.
export const INVITE_ITEMS = 3;

/// Firestore's code for a record that isn't there.
const NOT_FOUND = 5;

const db = () => getFirestore();

export class InviteError extends Error {
  /** @param {'unknown' | 'own' | 'used' | 'late'} reason */
  constructor(reason) {
    super(reason);
    this.reason = reason;
  }
}

/// No vowels, so a code never spells a word, and nothing that reads as
/// something else (0 and O, 1 and I). Matches Invite.tidy in the app.
const LETTERS = 'BCDFGHJKMNPQRSTVWXYZ23456789';
const CODE = new RegExp(`^[${LETTERS}]{8}$`);
const newCode = () => Array.from({ length: 8 }, () => LETTERS[randomInt(LETTERS.length)]).join('');

/** When an account made at [created] (ms) can no longer enter a code. */
const lastDay = (created) => created + INVITE_DAYS * DAY;

/** The account's own code, made the first time it's asked for. */
export async function myInvite(uid, created) {
  const usage = db().doc(`usage/${uid}`);
  for (;;) {
    const code = newCode();
    const made = await db().runTransaction(async (tx) => {
      const [mine, taken] = await Promise.all([tx.get(usage), tx.get(db().doc(`invites/${code}`))]);
      const old = mine.data()?.invite?.code;
      if (old) return old;
      if (taken.exists) return null;
      tx.create(db().doc(`invites/${code}`), { uid });
      const invite = { code, until: Timestamp.fromMillis(lastDay(created)) };
      tx.set(usage, { bytes: FieldValue.increment(0), invite }, { merge: true });
      return code;
    });
    if (made) return { code: made };
  }
}

/** Enters a friend's code for the account [uid], made at [created] (ms). */
export async function useInvite(uid, code, created, now = new Date()) {
  if (typeof code !== 'string' || !CODE.test(code)) throw new InviteError('unknown');
  const referral = db().doc(`referrals/${uid}`);
  const usage = db().doc(`usage/${uid}`);
  await db().runTransaction(async (tx) => {
    const [invite, before, mine] = await Promise.all([
      tx.get(db().doc(`invites/${code}`)),
      tx.get(referral),
      tx.get(usage),
    ]);
    const inviter = invite.data()?.uid;
    // The same code again: the first answer got lost on the way.
    if (before.exists && inviter && before.data().inviter === inviter) return;
    if (before.exists || mine.data()?.bonus) throw new InviteError('used');
    if (!inviter) throw new InviteError('unknown');
    if (inviter === uid) throw new InviteError('own');
    if (now.getTime() > lastDay(created)) throw new InviteError('late');
    tx.set(referral, { inviter, at: Timestamp.fromDate(now), counted: false });
    tx.set(usage, { bytes: FieldValue.increment(0), invite: { used: 'waiting' } }, { merge: true });
  });
  return { status: await settleInvite(uid) };
}

/**
 * Pays out the code [uid] entered once it has saved enough: twice the free
 * room for it and for whoever invited it. Safe to run any number of times,
 * because the bonus is set, never added to.
 */
export async function settleInvite(uid) {
  const referral = db().doc(`referrals/${uid}`);
  const first = await referral.get();
  if (!first.exists) return 'none';
  if (first.data().counted) return 'done';
  // Only a confirmed account can save anything (firestore.rules).
  const saved = await db().collection(`vaults/${uid}/items`).where('deleted', '==', false).limit(INVITE_ITEMS).count().get();
  if (saved.data().count < INVITE_ITEMS) return 'waiting';
  return db().runTransaction(async (tx) => {
    const seen = await tx.get(referral);
    if (!seen.exists) return 'none';
    if (seen.data().counted) return 'done';
    const inviter = seen.data().inviter;
    // An account deleted since has no record, and gets none back.
    const theirs = inviter ? await tx.get(db().doc(`usage/${inviter}`)) : null;
    const bonus = { bytes: FieldValue.increment(0), bonus: INVITE_BONUS };
    tx.update(referral, { counted: true });
    tx.set(db().doc(`usage/${uid}`), { ...bonus, invite: { used: 'done' } }, { merge: true });
    if (theirs?.exists) tx.set(theirs.ref, bonus, { merge: true });
    return 'done';
  });
}

/** What a deleted account leaves: its code, and its place in others' records. */
export async function clearInvites(uid) {
  // The code first: once it's gone nobody can enter it, so the friends found
  // after that are all there will be.
  const codes = await db().collection('invites').where('uid', '==', uid).get();
  await Promise.all([db().doc(`referrals/${uid}`).delete(), ...codes.docs.map((d) => d.ref.delete())]);
  const friends = await db().collection('referrals').where('inviter', '==', uid).get();
  // The friend keeps their room, without a trace of who invited them.
  await Promise.all(
    friends.docs.map((d) =>
      d.ref.update({ inviter: FieldValue.delete() }).catch((e) => {
        // Their account is being deleted too, and this went with it.
        if (e.code !== NOT_FOUND) throw e;
      }),
    ),
  );
}

/** Codes still waiting, in case the moment they counted was missed. */
export async function sweepInvites() {
  const waiting = await db().collection('referrals').where('counted', '==', false).get();
  let counted = 0;
  for (const d of waiting.docs) if ((await settleInvite(d.id)) === 'done') counted++;
  return counted;
}
