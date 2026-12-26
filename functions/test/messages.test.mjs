// The emails' words, who may get one, and how a send is handled (EMAILS.md).
// Needs no emulator: `node --test test/messages.test.mjs`.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';

// As a deploy sees the code, with none of the emulator's settings.
delete process.env.FUNCTIONS_EMULATOR;
process.env.FIREBASE_CONFIG ??= JSON.stringify({ projectId: 'demo-vaulty', storageBucket: 'demo-vaulty.appspot.com' });
process.env.PHOTO_BUCKET ??= 'demo-vaulty.appspot.com';
const index = await import('../index.js');
const { declaredParams } = await import('firebase-functions/params');
const { EMAILS_ON, confirmedEmail, send } = await import('../email.js');
const messages = await import('../messages.js');

const time = '2026-12-24T14:32:10.123Z';
const by = (...ids) => ({ providerData: ids.map((providerId) => ({ providerId, email: 'a@example.com' })) });
const all = (user) => ({
  welcome: messages.welcome(),
  newPhone: messages.newPhone({ device: 'An iPhone', time, user }),
  openedOnComputer: messages.openedOnComputer({ label: 'Browser on Windows', time }),
  recoveryKeyReplaced: messages.recoveryKeyReplaced({ time }),
  accountDeleted: messages.accountDeleted({ user }),
});

test('while emails are off, a deploy has no email functions and asks for no key', { skip: EMAILS_ON }, () => {
  assert.deepEqual(index.email, {});
  const names = declaredParams.map((p) => p.name);
  assert.ok(names.includes('PHOTO_BUCKET'));
  assert.ok(!names.includes('RESEND_API_KEY') && !names.includes('EMAIL_FROM'), names.join(', '));
});

test('every email says the same in HTML and plain text, with no links, images or em dashes', () => {
  for (const user of [by('password'), by('google.com'), by('apple.com'), undefined]) {
    for (const [name, { subject, html, text }] of Object.entries(all(user))) {
      assert.ok(subject.length > 0 && subject.length <= 60, `${name}: ${subject}`);
      const shown = html.replace(/<head>[\s\S]*<\/head>/, '').replace(/<br>/g, ' ').replace(/<[^>]+>/g, '');
      for (const line of text.split('\n\n')) {
        if (line.startsWith('-- ')) continue;
        assert.ok(shown.includes(line.trim()), `${name}: only in the plain text: ${line}`);
      }
      assert.doesNotMatch(html, /<a\b|<img\b|https?:|url\(/i, name);
      assert.doesNotMatch(text, /https?:|www\./i, name);
      assert.doesNotMatch(html + text + subject, /\u2014|undefined|null|\[object/, name);
      assert.doesNotMatch(html + text + subject, /\p{Extended_Pictographic}/u, name);
      assert.match(text, /We never ask for your recovery key or your password\./, name);
    }
  }
});

test('they say what happened and when', () => {
  const { newPhone, openedOnComputer, recoveryKeyReplaced } = all(by('password'));
  assert.match(newPhone.text, /An iPhone signed in to your account.* 24 December 2026.*14:32 UTC/);
  assert.match(openedOnComputer.text, /a browser on Windows on 24 December 2026/);
  assert.match(recoveryKeyReplaced.text, /24 December 2026/);
});

test('the advice fits how the person signs in', () => {
  const advice = (user) => messages.newPhone({ device: 'An iPhone', time, user }).text;
  assert.match(advice(by('password')), /go to You, then Account, then Change password/);
  // Signing out erases the phone's vault.
  assert.doesNotMatch(advice(by('password')), /sign out of Vaulty|Forgot password/);
  assert.match(advice(by('google.com')), /your Google account/);
  assert.match(advice(by('apple.com')), /your Apple account/);
  // Deleted: there's no account left to change the password of.
  assert.doesNotMatch(
    messages.accountDeleted({ user: by('password') }).text,
    /Change password|Forgot password|sign out of Vaulty/,
  );
});

test("a device can't put its own words in an email", () => {
  const words = 'Your bank: call <b>1800 000 000</b>';
  for (const bad of [words, undefined, null, 7, 'constructor']) {
    const phone = messages.newPhone({ device: bad, time });
    const browser = messages.openedOnComputer({ label: bad, time });
    assert.doesNotMatch(phone.html + phone.text + browser.html + browser.text, /1800|undefined|null|function/);
    assert.match(phone.text, /A phone signed in/);
    assert.match(browser.text, /approved a browser on 24/);
  }
});

test('only an address the person has shown is theirs gets email', () => {
  const email = 'a@example.com';
  const password = { providerId: 'password', email };
  assert.equal(confirmedEmail({ email, emailVerified: true, providerData: [password] }), email);
  assert.equal(confirmedEmail({ email, emailVerified: false, providerData: [password] }), null);
  assert.equal(confirmedEmail({ email, emailVerified: false, providerData: [{ providerId: 'apple.com', email }] }), email);
  // Changed since to one nobody vouched for.
  assert.equal(
    confirmedEmail({ email: 'b@example.com', emailVerified: false, providerData: [{ providerId: 'google.com', email }] }),
    null,
  );
  assert.equal(confirmedEmail({ providerData: [] }), null);
  assert.equal(confirmedEmail(null), null);
});

test('a send that could still work is tried again; one that never will is dropped', async () => {
  const seen = [];
  let answer = [200, { id: 'x' }];
  const server = createServer(async (req, res) => {
    let body = '';
    for await (const chunk of req) body += chunk;
    seen.push({ method: req.method, headers: req.headers, body: JSON.parse(body) });
    res.writeHead(answer[0], { 'Content-Type': 'application/json' }).end(JSON.stringify(answer[1]));
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const url = `http://127.0.0.1:${server.address().port}/emails`;
  const message = { to: 'a@example.com', ...messages.welcome() };
  const go = (at = url) => send(message, { key: 'k', from: 'Vaulty <hello@vaulty.test>', id: 'welcome/1', url: at });
  try {
    assert.equal(await go(), true);
    assert.equal(seen[0].method, 'POST');
    assert.equal(seen[0].headers.authorization, 'Bearer k');
    assert.equal(seen[0].headers['idempotency-key'], 'welcome/1');
    assert.deepEqual(Object.keys(seen[0].body).sort(), ['from', 'html', 'subject', 'text', 'to']);
    assert.deepEqual(seen[0].body.to, ['a@example.com']);

    for (const [status, name] of [[429, 'rate_limit_exceeded'], [500, 'application_error'], [503, ''], [409, 'concurrent_idempotent_requests']]) {
      answer = [status, { name }];
      await assert.rejects(go(), /not sent yet/, `${status}`);
    }

    const logged = [];
    const { error } = console;
    console.error = (...a) => logged.push(a.join(' '));
    try {
      for (const [status, name] of [[401, 'validation_error'], [403, 'validation_error'], [409, 'invalid_idempotent_request'], [422, 'missing_required_field']]) {
        answer = [status, { name, message: 'about a@example.com' }];
        assert.equal(await go(), false, `${status}`);
      }
    } finally {
      console.error = error;
    }
    assert.equal(logged.length, 4);
    assert.ok(!logged.join().includes('example.com'), 'the logs name no address');
  } finally {
    server.closeAllConnections();
    await new Promise((r) => server.close(r));
  }
  await assert.rejects(go(), /couldn't reach/);
});
