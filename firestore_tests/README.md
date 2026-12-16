# Firestore rules tests

Tests for `../firestore.rules` against the Firestore emulator. They never
touch a real Firebase project: the project id `vaulty-rules` exists only in
the emulator.

Needs Node 20 or later and Java 17 or later.

```sh
cd firestore_tests
npm install
npm test
```

`npm test` starts a fresh emulator on port 8085, runs the tests and stops it.
Each run needs a fresh emulator, because the tests build on what earlier
steps wrote.

- `devices.test.mjs`: the phones on an account, removing a lost one, and the
  phone sessions that cut a removed phone off (KEYS.md, "Removing a phone" and
  "Cutting a removed phone off"). Sessions are simulated with a `device` claim;
  `functions/` tests the function that issues them.
