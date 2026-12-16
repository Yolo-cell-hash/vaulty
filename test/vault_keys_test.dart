import 'package:cryptography/cryptography.dart' show Sha256, SimpleKeyPair;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/services/vault_keys.dart';

/// The vault key design (KEYS.md): recovery keys people can type, and boxes
/// that open only with the right key, for the right account and purpose.
void main() {
  group('Recovery key', () {
    test('is eight groups of four characters', () {
      final key = RecoveryKey.generate();
      expect(key.bytes, hasLength(20));
      expect(key.groups, hasLength(8));
      expect(key.groups.every((g) => g.length == 4), isTrue);
      expect(key.formatted, matches(RegExp(r'^([0-9A-HJKMNP-TV-Z]{4}-){7}[0-9A-HJKMNP-TV-Z]{4}$')));
    });

    test('encodes the bits exactly', () {
      expect(RecoveryKey.parse('0' * 32)!.bytes, everyElement(0));
      expect(RecoveryKey.parse('Z' * 32)!.bytes, everyElement(0xff));
      final ones = RecoveryKey.parse('ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ')!;
      expect(ones.formatted, 'ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ');
    });

    test('reads back what it shows', () {
      for (var i = 0; i < 50; i++) {
        final key = RecoveryKey.generate();
        expect(RecoveryKey.parse(key.formatted), key);
      }
    });

    test('forgives case, spacing and look-alike letters', () {
      final key = RecoveryKey.generate();
      final typed = key.groups.join(' ').toLowerCase();
      expect(RecoveryKey.parse(typed), key);
      final withLookAlikes = key.formatted.replaceAll('1', 'l').replaceAll('0', 'O');
      expect(RecoveryKey.parse(withLookAlikes), key);
    });

    test('refuses what can’t be a key', () {
      expect(RecoveryKey.parse(''), isNull);
      expect(RecoveryKey.parse('0' * 31), isNull);
      expect(RecoveryKey.parse('0' * 33), isNull);
      expect(RecoveryKey.parse('U${'0' * 31}'), isNull);
      expect(RecoveryKey.parse('#${'0' * 31}'), isNull);
    });

    test('never prints itself', () {
      final key = RecoveryKey.generate();
      expect('$key', isNot(contains(key.groups.first)));
    });
  });

  group('Sealed box', () {
    final key = VaultCrypto.newKey();
    final secret = Uint8List.fromList(List.generate(32, (i) => i));

    test('opens with the same key and associated data', () async {
      final box = await VaultCrypto.seal(secret, key: key, aad: 'vaulty/v1/test');
      expect(await VaultCrypto.open(box, key: key, aad: 'vaulty/v1/test'), secret);
    });

    test('has the version 1 layout', () async {
      final box = await VaultCrypto.seal(secret, key: key, aad: 'a');
      expect(box.first, 1);
      expect(box, hasLength(1 + 24 + secret.length + 16));
    });

    test('uses a fresh nonce every time', () async {
      final a = await VaultCrypto.seal(secret, key: key, aad: 'a');
      final b = await VaultCrypto.seal(secret, key: key, aad: 'a');
      expect(listEquals(a, b), isFalse);
    });

    test('refuses the wrong key, the wrong purpose, a changed byte or another version', () async {
      final box = await VaultCrypto.seal(secret, key: key, aad: 'a');
      expect(VaultCrypto.open(box, key: VaultCrypto.newKey(), aad: 'a'), throwsA(isA<SealError>()));
      expect(VaultCrypto.open(box, key: key, aad: 'b'), throwsA(isA<SealError>()));
      final changed = Uint8List.fromList(box)..[30] ^= 1;
      expect(VaultCrypto.open(changed, key: key, aad: 'a'), throwsA(isA<SealError>()));
      final otherVersion = Uint8List.fromList(box)..[0] = 2;
      expect(VaultCrypto.open(otherVersion, key: key, aad: 'a'), throwsA(isA<SealError>()));
      expect(VaultCrypto.open(box.sublist(0, 20), key: key, aad: 'a'), throwsA(isA<SealError>()));
    });

    test('names what each box is and whose', () {
      expect(VaultCrypto.recoveryAad('u1'), 'vaulty/v1/recovery/u1');
      expect(VaultCrypto.itemKeyAad('u1', 'i1'), 'vaulty/v1/item-key/u1/i1');
      expect(VaultCrypto.itemAad('u1', 'i1', 3), 'vaulty/v1/item/u1/i1/3');
    });
  });

  group('Items under the vault key', () {
    test('open only for the same account, item and version', () async {
      final vaultKey = VaultCrypto.newKey(), itemKey = VaultCrypto.newKey();
      final keyBox = await VaultCrypto.sealItemKey(itemKey, vaultKey, uid: 'u1', itemId: 'i1');
      expect(keyBox, hasLength(73));
      expect(await VaultCrypto.openItemKey(keyBox, vaultKey, uid: 'u1', itemId: 'i1'), itemKey);
      expect(VaultCrypto.openItemKey(keyBox, vaultKey, uid: 'u1', itemId: 'i2'), throwsA(isA<SealError>()));
      expect(VaultCrypto.openItemKey(keyBox, vaultKey, uid: 'u2', itemId: 'i1'), throwsA(isA<SealError>()));
      expect(VaultCrypto.openItemKey(keyBox, VaultCrypto.newKey(), uid: 'u1', itemId: 'i1'), throwsA(isA<SealError>()));

      final content = Uint8List.fromList('Passport K1234567'.codeUnits);
      final box = await VaultCrypto.sealItem(content, itemKey, uid: 'u1', itemId: 'i1', itemVersion: 3);
      expect(await VaultCrypto.openItem(box, itemKey, uid: 'u1', itemId: 'i1', itemVersion: 3), content);
      expect(VaultCrypto.openItem(box, itemKey, uid: 'u1', itemId: 'i1', itemVersion: 4), throwsA(isA<SealError>()));
      expect(VaultCrypto.openItem(box, itemKey, uid: 'u1', itemId: 'i2', itemVersion: 3), throwsA(isA<SealError>()));
    });

    test('an item key box must hold a whole key', () async {
      final vaultKey = VaultCrypto.newKey();
      final short = await VaultCrypto.seal(Uint8List(16), key: vaultKey, aad: VaultCrypto.itemKeyAad('u1', 'i1'));
      expect(VaultCrypto.openItemKey(short, vaultKey, uid: 'u1', itemId: 'i1'), throwsA(isA<SealError>()));
    });
  });

  group('Vault key under the recovery key', () {
    test('comes back with the recovery key', () async {
      final vaultKey = VaultCrypto.newKey();
      final recovery = RecoveryKey.generate();
      final box = await VaultCrypto.sealVaultKey(vaultKey, recovery, uid: 'u1');
      expect(await VaultCrypto.openVaultKey(box, recovery, uid: 'u1'), vaultKey);
      // Typed back in by hand.
      final typed = RecoveryKey.parse(recovery.groups.join(' ').toLowerCase())!;
      expect(await VaultCrypto.openVaultKey(box, typed, uid: 'u1'), vaultKey);
    });

    test('stays shut for another recovery key or another account', () async {
      final box = await VaultCrypto.sealVaultKey(VaultCrypto.newKey(), RecoveryKey.generate(), uid: 'u1');
      expect(VaultCrypto.openVaultKey(box, RecoveryKey.generate(), uid: 'u1'), throwsA(isA<SealError>()));
      final recovery = RecoveryKey.generate();
      final mine = await VaultCrypto.sealVaultKey(VaultCrypto.newKey(), recovery, uid: 'u1');
      expect(VaultCrypto.openVaultKey(mine, recovery, uid: 'u2'), throwsA(isA<SealError>()));
    });

    test('derives the same wrapping key every time', () async {
      final recovery = RecoveryKey.generate();
      final a = await VaultCrypto.recoveryWrappingKey(recovery);
      final b = await VaultCrypto.recoveryWrappingKey(recovery);
      expect(a, hasLength(32));
      expect(a, b);
      expect(a, isNot(recovery.bytes));
    });
  });

  group('Phone sessions', () {
    test('the session check is the proof’s hash, and only that key and account make the proof', () async {
      final key = VaultCrypto.newKey();
      final proof = await KeyRotation.sessionProof(key, uid: 'u1');
      expect(proof, hasLength(32));
      expect(await KeyRotation.sessionCheck(key, uid: 'u1'), (await Sha256().hash(proof)).bytes);
      expect(await KeyRotation.sessionProof(key, uid: 'u2'), isNot(proof));
      expect(await KeyRotation.sessionProof(VaultCrypto.newKey(), uid: 'u1'), isNot(proof));
      // Not the same value as any other MAC under the vault key.
      expect(await KeyRotation.sessionCheck(key, uid: 'u1'), isNot(proof));
    });
  });

  group('Removing a phone', () {
    final key = VaultCrypto.newKey();
    final pk = Uint8List(32)..fillRange(0, 32, 7);
    const id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

    test('the key check opens only with the current key, account and version', () async {
      final check = await KeyRotation.keyCheck(key, uid: 'u1', keyVersion: 2);
      expect(check, hasLength(57));
      expect(await KeyRotation.isCurrent(check, key, uid: 'u1', keyVersion: 2), isTrue);
      expect(await KeyRotation.isCurrent(check, VaultCrypto.newKey(), uid: 'u1', keyVersion: 2), isFalse);
      expect(await KeyRotation.isCurrent(check, key, uid: 'u2', keyVersion: 2), isFalse);
      expect(await KeyRotation.isCurrent(check, key, uid: 'u1', keyVersion: 1), isFalse);
    });

    test('a device tag is tied to the vault key, the phone, the version and its public key', () async {
      final tag = await KeyRotation.deviceTag(vaultKey: key, uid: 'u1', deviceId: id, keyVersion: 1, publicKey: pk);
      expect(tag, hasLength(32));
      Future<bool> valid({List<int>? k, String uid = 'u1', String d = id, int v = 1, List<int>? p}) =>
          KeyRotation.tagValid(tag, vaultKey: k ?? key, uid: uid, deviceId: d, keyVersion: v, publicKey: p ?? pk);
      expect(await valid(), isTrue);
      expect(await valid(k: VaultCrypto.newKey()), isFalse);
      expect(await valid(uid: 'u2'), isFalse);
      expect(await valid(d: 'b' * 32), isFalse);
      expect(await valid(v: 2), isFalse);
      expect(await valid(p: Uint8List(32)), isFalse);
      expect(await valid(p: Uint8List(31)), isFalse);
    });

    test('a removal proof is tied to the vault key, the phone and the version', () async {
      final proof = await KeyRotation.removalProof(vaultKey: key, uid: 'u1', deviceId: id, keyVersion: 1);
      expect(await KeyRotation.removalValid(proof, vaultKey: key, uid: 'u1', deviceId: id, keyVersion: 1), isTrue);
      expect(
        await KeyRotation.removalValid(proof, vaultKey: key, uid: 'u1', deviceId: 'b' * 32, keyVersion: 1),
        isFalse,
      );
      expect(await KeyRotation.removalValid(proof, vaultKey: key, uid: 'u1', deviceId: id, keyVersion: 2), isFalse);
      expect(
        await KeyRotation.removalValid(proof, vaultKey: VaultCrypto.newKey(), uid: 'u1', deviceId: id, keyVersion: 1),
        isFalse,
      );
      // A tag can't stand in for a proof, or the other way round.
      final tag = await KeyRotation.deviceTag(vaultKey: key, uid: 'u1', deviceId: id, keyVersion: 1, publicKey: pk);
      expect(await KeyRotation.removalValid(tag, vaultKey: key, uid: 'u1', deviceId: id, keyVersion: 1), isFalse);
    });

    test('a new vault key sealed to a phone opens only on that phone, for that version', () async {
      final seed = randomBytes(32);
      final pair = await KeyRotation.devicePair(seed);
      final again = await KeyRotation.devicePair(seed);
      expect(await KeyRotation.publicKeyOf(again), await KeyRotation.publicKeyOf(pair), reason: 'kept as a seed');
      final newKey = VaultCrypto.newKey();
      final sealed = await KeyRotation.sealTo(
        newKey: newKey,
        devicePublicKey: await KeyRotation.publicKeyOf(pair),
        uid: 'u1',
        deviceId: id,
        keyVersion: 2,
      );
      expect((sealed.from.length, sealed.box.length), (32, 73));
      Future<Uint8List> open({SimpleKeyPair? mine, String d = id, int v = 2}) => KeyRotation.openFrom(
        mine: mine ?? pair,
        from: sealed.from,
        box: sealed.box,
        uid: 'u1',
        deviceId: d,
        keyVersion: v,
      );
      expect(await open(), newKey);
      expect(open(mine: await KeyRotation.devicePair(randomBytes(32))), throwsA(isA<SealError>()));
      expect(open(d: 'b' * 32), throwsA(isA<SealError>()));
      expect(open(v: 3), throwsA(isA<SealError>()));
    });
  });

  group('Key store', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test('keeps a device key per account', () async {
      final a = VaultCrypto.newKey(), b = VaultCrypto.newKey();
      await VaultKeyStore.saveDeviceKey('u1', a);
      await VaultKeyStore.saveDeviceKey('u2', b);
      expect(await VaultKeyStore.deviceKey('u1'), a);
      expect(await VaultKeyStore.deviceKey('u2'), b);
      await VaultKeyStore.forgetDeviceKey('u1');
      expect(await VaultKeyStore.deviceKey('u1'), isNull);
      expect(await VaultKeyStore.deviceKey('u2'), b);
    });

    test('keeps the previous key, the key version and this phone’s identity per account', () async {
      final old = VaultCrypto.newKey();
      await VaultKeyStore.savePreviousKey('u1', old);
      await VaultKeyStore.setKeyVersion('u1', 3);
      expect(await VaultKeyStore.previousKey('u1'), old);
      expect(await VaultKeyStore.previousKey('u2'), isNull);
      expect(await VaultKeyStore.keyVersion('u1'), 3);
      await VaultKeyStore.forgetPreviousKey('u1');
      expect(await VaultKeyStore.previousKey('u1'), isNull);

      final me = await VaultKeyStore.deviceIdentity('u1');
      expect(me.id, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(me.seed, hasLength(32));
      final same = await VaultKeyStore.deviceIdentity('u1');
      expect(same.id, me.id);
      expect(same.seed, me.seed);
      expect((await VaultKeyStore.deviceIdentity('u2')).id, isNot(me.id));
      await VaultKeyStore.forgetDeviceIdentity('u1');
      expect((await VaultKeyStore.deviceIdentity('u1')).id, isNot(me.id), reason: 'a new phone after signing out');
    });

    test('Android has no keychain copy until Block Store is bridged', () async {
      expect(VaultKeyStore.keychainCopyAvailable, isFalse);
      await VaultKeyStore.saveKeychainKey('u1', VaultCrypto.newKey());
      expect(await VaultKeyStore.keychainKey('u1'), isNull);
    });
  });
}
