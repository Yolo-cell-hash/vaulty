// The words and look of the emails Vaulty sends about an account (EMAILS.md).
//
// Each is written once and drawn as HTML and as plain text. They hold nothing
// from a vault (the server can't read one), no links, no images and nothing
// that tells us whether they were opened. The device and browser names on the
// server are whatever the asking device called itself, so only the ones the
// app uses are repeated: anything else could be someone's own message, sent
// under Vaulty's name.

const DEVICES = new Map([
  ['An iPhone', 'An iPhone'],
  ['An Android phone', 'An Android phone'],
]);

/// browserLabel in lib/web/main_web.dart.
const BROWSERS = new Map([
  ['Browser on a Mac', 'a browser on a Mac'],
  ['Browser on Windows', 'a browser on Windows'],
  ['Browser on Linux', 'a browser on Linux'],
  ['Browser on Android', 'a browser on Android'],
  ['Browser on iPhone or iPad', 'a browser on an iPhone or iPad'],
]);

const clock = new Intl.DateTimeFormat('en-GB', { dateStyle: 'long', timeStyle: 'short', timeZone: 'UTC' });
/// In UTC: the server doesn't know where the person is.
const when = (time) => `${clock.format(new Date(time))} UTC`;

const provider = (user) => {
  const ids = (user?.providerData ?? []).map((p) => p.providerId);
  if (ids.includes('password')) return 'password';
  if (ids.includes('google.com')) return 'Google';
  if (ids.includes('apple.com')) return 'Apple';
  return null;
};

/// What to do when someone else may be able to sign in as this person.
/// Never "sign out", which erases the phone's vault.
function secureAccount(user) {
  const how = provider(user);
  if (how === 'password') {
    return (
      'Someone may know your password. In Vaulty, go to You, then Account, then Change password. Your vault stays on ' +
      'your phone, and your other phones are signed out within an hour.'
    );
  }
  if (how) return `Someone may be using your ${how} account. Check its security, and sign out any device you don’t know.`;
  return 'Someone may be able to sign in as you. Check the security of the account you sign in to Vaulty with.';
}

/** When a vault is first made. */
export const welcome = () =>
  draw({
    subject: 'Your vault is ready',
    preview: 'One thing to do now: save your recovery key.',
    title: ['Your vault is ', 'ready', '.'],
    body: [
      'Vaulty keeps a copy of your vault in your account, so you don’t lose it with your phone. It’s encrypted on ' +
        'your phone first, so nobody else can read it, including us.',
      'That also means we can’t open it for you.',
    ],
    box: {
      title: 'Save your recovery key',
      body: [
        'If you lose your phone, this key gets your vault back. Write it down or keep it in a password manager, ' +
          'not in a photo or a note on your phone.',
        'Didn’t save it? In Vaulty, go to You, then Account, then New recovery key.',
      ],
    },
  });

/** When a phone without the vault asks to be let in. */
export const newPhone = ({ device, time, user }) =>
  draw({
    subject: 'A new phone asked to open your vault',
    preview: 'Only approve it if you’re setting it up yourself.',
    title: ['A new phone asked to open your ', 'vault', '.'],
    body: [
      `${DEVICES.get(device) ?? 'A phone'} signed in to your account and asked for your vault on ${when(time)}. ` +
        'It can’t open it without your approval or your recovery key.',
      'If it’s yours, take a phone that has your vault and go to You, then Account, then Approve a new phone. Check ' +
        'that both show the same code.',
    ],
    box: { title: 'Not you?', body: ['Don’t approve it.', secureAccount(user)] },
  });

/** When a phone lets a browser open the vault. */
export const openedOnComputer = ({ label, time }) =>
  draw({
    subject: 'Your vault was opened in a browser',
    preview: 'It closes by itself within an hour.',
    title: ['Your vault was opened in a ', 'browser', '.'],
    body: [
      `Your phone approved ${BROWSERS.get(label) ?? 'a browser'} on ${when(time)}. It can view, add, change and ` +
        'delete items for up to an hour, then it closes by itself.',
      'To close it sooner, go to You, then Account, then Open on a computer, and sign it out there.',
    ],
    box: {
      title: 'Not you?',
      body: [
        'Sign it out now. Only an unlocked phone with your vault can approve a browser, so check who else can ' +
          'unlock yours.',
      ],
    },
  });

/**
 * When a new recovery key takes over. Also happens by itself when the app was
 * closed before the first key was saved (VaultSetup.ensure).
 */
export const recoveryKeyReplaced = ({ time }) =>
  draw({
    subject: 'Your recovery key was replaced',
    preview: 'The old one no longer works.',
    title: ['Your recovery key was ', 'replaced', '.'],
    body: [
      `Vaulty made a new recovery key for your vault on ${when(time)}. The old one no longer works, so you can throw ` +
        'it away.',
      'Keep the new one somewhere safe. If you didn’t save it, make another: go to You, then Account, then New ' +
        'recovery key. Vaulty also makes a new one if it was closed before you saved the first.',
    ],
    box: {
      title: 'Not you?',
      body: [
        'On a phone that has your vault, make a new recovery key now. That stops the one made without you. Then ' +
          'check who else can unlock your phone.',
      ],
    },
  });

/** When the account is gone. */
export const accountDeleted = ({ user }) => {
  const how = provider(user);
  return draw({
    subject: 'Your Vaulty account was deleted',
    preview: 'Your account and the vault in it are gone.',
    title: ['Your account was ', 'deleted', '.'],
    body: [
      'Your Vaulty account is gone, along with the encrypted vault, photos and PDFs it held. We can’t bring them back.',
      'Thank you for trying Vaulty.',
    ],
    box: {
      title: 'Not you?',
      body: [
        how === 'password' || !how
          ? 'Someone may know your password. If you use it anywhere else, change it there.'
          : `Someone may be using your ${how} account. Check its security, and sign out any device you don’t know.`,
      ],
    },
    reason: 'You’re getting this because this address had a Vaulty account.',
  });
};

const NEVER_ASK = 'We never ask for your recovery key or your password.';

const escape = (s) =>
  s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

function draw({ subject, preview, title, body, box, reason = 'You’re getting this because this address has a Vaulty account.' }) {
  const text = [
    title.join(''),
    ...body,
    box.title,
    ...box.body,
    '-- \nVaulty',
    `${NEVER_ASK} ${reason}`,
  ].join('\n\n');
  return { subject, text: `${text}\n`, html: html({ subject, preview, title, body, box, reason }) };
}

// DESIGN.md's colours, in the shapes mail apps draw reliably: a table for the
// column, inline styles, and a style block for dark mode where it's supported.
const FONT = "font-family:'Instrument Sans',-apple-system,'Segoe UI',Roboto,Helvetica,Arial,sans-serif";

function html({ subject, preview, title, body, box, reason }) {
  const p = (words, cls, colour, gap) =>
    `<p class="${cls}" style="margin:0 0 ${gap}px;font-size:16px;line-height:1.55;color:${colour}">${escape(words)}</p>`;
  const [before, accent, after] = title.map(escape);
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="supported-color-schemes" content="light dark">
<title>${escape(subject)}</title>
<style>
@media (prefers-color-scheme: dark) {
  .bg { background: #09080F !important; }
  .card { background: #17161F !important; border-color: #2E2B3A !important; }
  .box { background: #1F1D29 !important; }
  .ink { color: #F3F1EC !important; }
  .soft { color: #BDB9C6 !important; }
  .faint { color: #A9A5B3 !important; }
  .brand { color: #A99DFF !important; }
}
</style>
</head>
<body class="bg" style="margin:0;padding:0;background:#F1EEFF">
<div style="display:none;max-height:0;overflow:hidden">${escape(preview)}</div>
<table role="presentation" class="bg" width="100%" cellpadding="0" cellspacing="0" border="0" style="background:#F1EEFF">
<tr><td align="center" style="padding:32px 20px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:560px;${FONT}">
<tr><td class="ink" style="padding:0 4px 16px;font-size:24px;font-weight:700;letter-spacing:-1px;color:#151419">Vaulty</td></tr>
<tr><td class="card" style="padding:32px 28px 28px;background:#FFFFFF;border:1px solid #DCD7EC;border-radius:28px">
<h1 class="ink" style="margin:0 0 16px;font-size:28px;line-height:1.2;font-weight:700;letter-spacing:-0.9px;color:#151419">${before}<span class="brand" style="color:#5039E0">${accent}</span>${after}</h1>
${body.map((words) => p(words, 'soft', '#45424D', 16)).join('\n')}
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin-top:8px">
<tr><td class="box" style="padding:20px 20px 8px;background:#ECE9F8;border-radius:16px">
<h2 class="ink" style="margin:0 0 8px;font-size:17px;line-height:1.3;font-weight:700;color:#151419">${escape(box.title)}</h2>
${box.body.map((words) => p(words, 'soft', '#45424D', 12)).join('\n')}
</td></tr>
</table>
</td></tr>
<tr><td class="faint" style="padding:20px 4px 0;font-size:13px;line-height:1.5;color:#56525E">${escape(NEVER_ASK)}<br>${escape(reason)}</td></tr>
</table>
</td></tr>
</table>
</body>
</html>
`;
}
