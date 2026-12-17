// Checks storage.rules against the Storage emulator: each account reaches only
// its own sealed photos, a photo is written once, and sizes and shapes are
// held to what the app sends. See README.md in this folder to run it.
import { initializeTestEnvironment, assertSucceeds, assertFails } from '@firebase/rules-unit-testing';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const rules = readFileSync(fileURLToPath(new URL('../storage.rules', import.meta.url)), 'utf8');
const env = await initializeTestEnvironment({
  projectId: 'demo-vaulty',
  storage: { rules, host: '127.0.0.1', port: 9199 },
});

const MAX = 10 * 1024 * 1024 + 41; // PhotoSync.maxSealedBytes
const bytes = (n) => new Uint8Array(n);
const sealed = { contentType: 'application/octet-stream' };
const u1 = env.authenticatedContext('u1').storage();
const u2 = env.authenticatedContext('u2').storage();
const anon = env.unauthenticatedContext().storage();
const id = '3f2b8c1e-1a2b-4c3d-9e8f-0a1b2c3d4e5f';
const photo = (s, i = id, u = 'u1') => s.ref(`vaults/${u}/photos/${i}`);
const fresh = (n) => `3f2b8c1e-1a2b-4c3d-9e8f-${String(n).padStart(12, '0')}`;

let pass = 0, fail = 0;
async function t(name, check) {
  try {
    await check;
    pass++;
    console.log('ok  ', name);
  } catch (e) {
    fail++;
    console.log('FAIL', name, e?.message ?? e);
  }
}

await t('owner uploads a sealed photo', assertSucceeds(photo(u1).put(bytes(5000), sealed)));
await t('owner reads it', assertSucceeds(photo(u1).getMetadata()));
await t('owner downloads it', assertSucceeds(photo(u1).getDownloadURL()));
await t('another account cannot read', assertFails(photo(u2).getMetadata()));
await t('signed out cannot read', assertFails(photo(anon).getMetadata()));
await t('another account cannot write into it', assertFails(photo(u2, fresh(1)).put(bytes(5000), sealed)));
await t('signed out cannot write', assertFails(photo(anon, fresh(2)).put(bytes(5000), sealed)));
await t('a photo is never overwritten', assertFails(photo(u1).put(bytes(5000), sealed)));
await t('owner lists own photos', assertSucceeds(u1.ref('vaults/u1/photos').listAll()));
await t('another account cannot list them', assertFails(u2.ref('vaults/u1/photos').listAll()));
await t('largest photo accepted', assertSucceeds(photo(u1, fresh(3)).put(bytes(MAX), sealed)));
await t('one byte over refused', assertFails(photo(u1, fresh(4)).put(bytes(MAX + 1), sealed)));
await t('smallest box accepted', assertSucceeds(photo(u1, fresh(5)).put(bytes(42), sealed)));
await t('smaller than a sealed box refused', assertFails(photo(u1, fresh(6)).put(bytes(41), sealed)));
await t('image type refused (photos go up sealed)', assertFails(photo(u1, fresh(7)).put(bytes(5000), { contentType: 'image/jpeg' })));
await t('custom metadata refused', assertFails(photo(u1, fresh(8)).put(bytes(5000), { ...sealed, customMetadata: { name: 'passport.jpg' } })));
await t('id that is not a UUID refused', assertFails(photo(u1, 'passport.jpg').put(bytes(5000), sealed)));
await t('uppercase id refused', assertFails(photo(u1, id.toUpperCase()).put(bytes(5000), sealed)));
await t('other folders are shut', assertFails(u1.ref(`vaults/u1/items/${id}`).put(bytes(5000), sealed)));
await t('bucket root is shut', assertFails(u1.ref(`${id}`).put(bytes(5000), sealed)));
await t('another account cannot delete', assertFails(photo(u2).delete()));
await t('signed out cannot delete', assertFails(photo(anon).delete()));
await t('owner deletes', assertSucceeds(photo(u1).delete()));
await t('a deleted id can be uploaded again (an item back from a delete)', assertSucceeds(photo(u1).put(bytes(5000), sealed)));

await env.cleanup();
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
