# Rules tests

Checks [storage.rules](../storage.rules) against the Firebase Storage emulator. Nothing here touches the real
project; `demo-vaulty` is an emulator-only project id. The emulator needs Java 11 or later.

```bash
cd rules_test
npm install
npm test
```

`npm test` starts the Storage and Firestore emulators (the quota check reads Firestore) with [firebase.json](../firebase.json), runs
[storage.rules.test.mjs](storage.rules.test.mjs) and stops the emulator.
