// Emails about an account: a welcome when its vault is made, and one for each
// change its owner should know about (messages.js). Sent through Resend.
// EMAILS.md has the setup, and what must be true before turning them on.

import { getAuth } from 'firebase-admin/auth';
import { getFirestore } from 'firebase-admin/firestore';
import { defineSecret, defineString } from 'firebase-functions/params';
import { onDocumentCreated, onDocumentUpdated } from 'firebase-functions/v2/firestore';
import * as v1 from 'firebase-functions/v1';
import { accountDeleted, newPhone, openedOnComputer, recoveryKeyReplaced, welcome } from './messages.js';

/// Off: a deploy leaves the email functions out and asks for no key.
/// TODO(Jay): true once every step in EMAILS.md is done.
export const EMAILS_ON = false;

const emulator = () => process.env.FUNCTIONS_EMULATOR === 'true';

/// The emulators always run them, so the tests can.
export const emailsRun = () => EMAILS_ON || emulator();

/// From an emulator, mail only ever goes to the tests' own inbox on this
/// computer (test/email.test.mjs), whichever project it was started for.
export const TEST_INBOX = 'http://127.0.0.1:9025/emails';
const RESEND = 'https://api.resend.com/emails';

/// Older news than this isn't sent: by then "asked for your vault" would only
/// confuse. Must stay under the 24 hours Resend remembers a key for.
export const LATE_MS = 60 * 60 * 1000;

/// Emails of one kind an account can get in a day (UTC). The free plan sends
/// 100 a day in all, so one account mustn't be able to use them up.
export const DAILY_LIMIT = 5;

/**
 * The address to write to, or null when nobody has shown it's theirs. A
 * password account counts once the link is opened; Apple and Google vouch for
 * the address they gave.
 */
export function confirmedEmail(user) {
  if (!user?.email) return null;
  const vouched = (user.providerData ?? []).some((p) => p.providerId !== 'password' && p.email === user.email);
  return user.emailVerified || vouched ? user.email : null;
}

/**
 * Counts an email against the day's limit at emailsSent/{uid}; false when it's
 * used up. An event that comes round again is let through without counting
 * twice: Resend won't send its email a second time.
 */
export async function countEmail(uid, kind, id, now = new Date()) {
  const doc = getFirestore().doc(`emailsSent/${uid}`);
  const day = now.toISOString().slice(0, 10);
  return getFirestore().runTransaction(async (tx) => {
    const data = (await tx.get(doc)).data();
    const sent = data?.day === day ? data.sent : {};
    const ids = sent[kind] ?? [];
    if (ids.includes(id)) return true;
    if (ids.length >= DAILY_LIMIT) return false;
    tx.set(doc, { day, sent: { ...sent, [kind]: [...ids, id] } });
    return true;
  });
}

/**
 * Hands one email to Resend. Throws when it's worth another try, which makes
 * Google run the event again; false when it never will be. The logs name the
 * problem, never the address.
 */
export async function send({ to, subject, html, text }, { key, from, id, url = emulator() ? TEST_INBOX : RESEND }) {
  let response;
  try {
    response = await fetch(url, {
      method: 'POST',
      headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json', 'Idempotency-Key': id },
      body: JSON.stringify({ from, to: [to], subject, html, text }),
      signal: AbortSignal.timeout(10_000),
    });
  } catch (e) {
    throw new Error("couldn't reach the email service", { cause: e });
  }
  if (response.ok) return true;
  const { name } = await response.json().catch(() => ({}));
  const problem = `${response.status} ${name ?? ''}`.trim();
  if (response.status === 429 || response.status >= 500 || name === 'concurrent_idempotent_requests') {
    throw new Error(`email not sent yet: ${problem}`);
  }
  console.error('email refused', id, problem);
  return false;
}

/**
 * Sends the email for something that happened to an account, and says what
 * became of it. [write] makes the message from the account's user record, and
 * [deliver] sends it. [user] is for an account that's already gone.
 */
export async function notify({ kind, id, time, uid, user }, write, deliver) {
  if (Date.now() - Date.parse(time) > LATE_MS) {
    console.warn('email dropped: too late', kind, id);
    return 'late';
  }
  const account =
    user ??
    (await getAuth()
      .getUser(uid)
      .catch((e) => {
        if (e.code === 'auth/user-not-found') return null;
        throw e;
      }));
  const to = confirmedEmail(account);
  if (!to) return 'no address';
  // A deleted account gets one email ever, and must leave nothing behind.
  if (!user && !(await countEmail(uid, kind, id))) {
    console.warn('email dropped: daily limit', kind, id);
    return 'limit';
  }
  return (await deliver({ to, ...write(account) }, `${kind}/${id}`)) ? 'sent' : 'refused';
}

/**
 * The functions, deployed as email-welcome and so on. Only called when emails
 * run: naming the key and the sender here is what makes a deploy ask for them.
 */
export function emailTriggers(region) {
  const key = defineSecret('RESEND_API_KEY');
  const from = defineString('EMAIL_FROM');
  const deliver = (message, id) => send(message, { key: key.value(), from: from.value(), id });
  const on = (document) => ({ document, secrets: [key], retry: true });
  const about = (kind, event) => ({ kind, id: event.id, time: event.time, uid: event.params.uid });

  return {
    // The vault, not the sign-in: by then the address is confirmed, and the
    // website's anonymous sign-ins never get here.
    welcome: onDocumentCreated(on('vaults/{uid}'), (event) => notify(about('welcome', event), welcome, deliver)),

    newPhone: onDocumentCreated(on('vaults/{uid}/requests/{requestId}'), (event) =>
      notify(
        about('newPhone', event),
        (user) => newPhone({ device: event.data.get('device'), time: event.time, user }),
        deliver,
      ),
    ),

    openedOnComputer: onDocumentCreated(on('vaults/{uid}/webSessions/{linkId}'), (event) =>
      notify(
        about('openedOnComputer', event),
        () => openedOnComputer({ label: event.data.get('label'), time: event.time }),
        deliver,
      ),
    ),

    recoveryKeyReplaced: onDocumentUpdated(on('vaults/{uid}'), async (event) => {
      const [before, after] = [event.data.before.get('recovery'), event.data.after.get('recovery')];
      if (!before || !after || Buffer.compare(before, after) === 0) return;
      await notify(about('recoveryKeyReplaced', event), () => recoveryKeyReplaced({ time: event.time }), deliver);
    }),

    accountDeleted: v1
      .region(region)
      .runWith({ secrets: [key], failurePolicy: true })
      .auth.user()
      .onDelete((user, context) =>
        notify(
          { kind: 'accountDeleted', id: context.eventId, time: context.timestamp, uid: user.uid, user },
          () => accountDeleted({ user }),
          deliver,
        ),
      ),
  };
}
