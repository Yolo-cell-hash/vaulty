# Firestore rules tests

These run `../firestore.rules` on the Firestore emulator, which needs Node 20
or later and Java 21 or later. Nothing here talks to the real project.

```sh
cd test_rules
npm install
npm test
```
