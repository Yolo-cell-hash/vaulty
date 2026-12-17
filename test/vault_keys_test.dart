import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/services/vault_keys.dart';

/// The vault key design (KEYS.md): recovery keys people can type, and boxes
/// that open only with the right key, for the right account and purpose.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
  });

  // Tests run as Android, so the keychain copy goes through Block Store.
  group('Block Store copy (Android)', () {
    const channel = MethodChannel('vaulty/blockstore');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Map<String, Uint8List> stored;
    late List<MethodCall> calls;

    /// Block Store as the native bridge behaves: `save` answers false and keeps
    /// nothing when its backup wouldn't be end-to-end encrypted.
    void fakeBlockStore({bool endToEnd = true}) => messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final args = call.arguments as Map<Object?, Object?>;
      final key = args['key']! as String;
      switch (call.method) {
        case 'save':
          if (!endToEnd) return false;
          stored[key] = args['bytes']! as Uint8List;
          return true;
        case 'read':
          return stored[key];
        case 'delete':
          return stored.remove(key) != null;
      }
      return null;
    });

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      stored = {};
      calls = [];
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('keeps one copy per account, and forgets it', () async {
      fakeBlockStore();
      final a = VaultCrypto.newKey(), b = VaultCrypto.newKey();
      await VaultKeyStore.saveKeychainKey('u1', a);
      await VaultKeyStore.saveKeychainKey('u2', b);
      expect(stored.keys, {BlockStore.entryName('u1'), BlockStore.entryName('u2')});
      expect(await VaultKeyStore.keychainKey('u1'), a);
      expect(await VaultKeyStore.keychainKey('u2'), b);
      expect(await VaultKeyStore.hasKeychainCopy('u1'), isTrue);
      await VaultKeyStore.forgetKeychainKey('u1');
      expect(await VaultKeyStore.keychainKey('u1'), isNull);
      expect(await VaultKeyStore.keychainKey('u2'), b);
    });

    test('sends the raw key under a name for the account', () async {
      fakeBlockStore();
      final key = VaultCrypto.newKey();
      expect(await BlockStore.save('abc123', key), isTrue);
      final save = calls.single;
      expect(save.method, 'save');
      expect((save.arguments as Map)['key'], 'com.apex.vaulty.vault_key.abc123');
      expect((save.arguments as Map)['bytes'], key);
    });

    test('a phone whose backup isn’t end-to-end encrypted keeps no copy', () async {
      fakeBlockStore(endToEnd: false);
      expect(await BlockStore.save('u1', VaultCrypto.newKey()), isFalse);
      expect(await VaultKeyStore.keychainKey('u1'), isNull);
      expect(await VaultKeyStore.hasKeychainCopy('u1'), isFalse);
    });

    test('ignores anything that isn’t a whole vault key', () async {
      fakeBlockStore();
      stored[BlockStore.entryName('u1')] = Uint8List(16);
      expect(await VaultKeyStore.keychainKey('u1'), isNull);
    });

    test('a Block Store error reads as no copy and never throws', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'BLOCKSTORE'));
      await VaultKeyStore.saveKeychainKey('u1', VaultCrypto.newKey());
      expect(await VaultKeyStore.keychainKey('u1'), isNull);
      await VaultKeyStore.forgetKeychainKey('u1');
    });

    test('a phone without Google Play services reads as no copy', () async {
      // No handler: the channel isn't there.
      expect(await BlockStore.save('u1', VaultCrypto.newKey()), isFalse);
      expect(await VaultKeyStore.keychainKey('u1'), isNull);
      await VaultKeyStore.forgetKeychainKey('u1');
    });
  });
}
