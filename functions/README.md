# Cloud Functions

One function, `startDeviceSession`, gives each phone its own session so that
`firestore.rules` can refuse a phone that was removed from the account. KEYS.md,
"Cutting a removed phone off", has the design.

## Test

Needs Node 22 and Java 21 (for the emulators).

```sh
cd functions
npm install
npm test
```

`npm test` builds the TypeScript, starts the auth, Firestore and Functions
emulators on the demo project `demo-vaulty` with the repo's `firestore.rules`,
and runs `test/session.test.mjs` against them. Nothing touches a real project.

## Deploy

Needs the Blaze plan. From the repo root:

```sh
firebase deploy --only functions,firestore:rules --project <project-id>
```

Deploy the function and the rules together, with an app build that has device
sessions: the rules refuse older builds. Creating custom tokens needs the
functions' service account to have the Service Account Token Creator role on
itself (Google Cloud console → IAM).
