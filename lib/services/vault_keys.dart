import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/helpers.dart' show constantTimeBytesEquality;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The keys that make sync end-to-end encrypted. KEYS.md is the design; keep
/// the two in step, and have changes reviewed.

/// What a person keeps to get their vault back without any device: 160 random
/// bits, shown as eight groups of four Crockford base32 characters.
class RecoveryKey {
  RecoveryKey._(this.bytes) : assert(bytes.length == length);

  factory RecoveryKey.generate() => RecoveryKey._(randomBytes(length));

  static const length = 20;
  static const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  final Uint8List bytes;

  /// 32 characters, five bits each.
  String get _chars {
    final out = StringBuffer();
    var buffer = 0, bits = 0;
    for (final byte in bytes) {
      buffer = (buffer << 8) | byte;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        out.write(_alphabet[(buffer >> bits) & 31]);
      }
    }
    return out.toString();
  }

  List<String> get groups {
    final s = _chars;
    return [for (var i = 0; i < s.length; i += 4) s.substring(i, i + 4)];
  }

  /// As it's shown and written down: `7K2M-QX4D-…`.
  String get formatted => groups.join('-');

  /// Reads a key back the way people type it: any case, with or without
  /// spaces and dashes, `I`/`L` as `1` and `O` as `0`. Null when it can't be a
  /// key; a key that's merely wrong fails later, when it doesn't open the box.
  static RecoveryKey? parse(String text) {
    final cleaned = text
        .toUpperCase()
        .replaceAll(RegExp(r'[\s\-]'), '')
        .replaceAll(RegExp('[IL]'), '1')
        .replaceAll('O', '0');
    if (cleaned.length != 32) return null;
    final out = <int>[];
    var buffer = 0, bits = 0;
    for (final ch in cleaned.split('')) {
      final value = _alphabet.indexOf(ch);
      if (value < 0) return null;
      buffer = (buffer << 5) | value;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        out.add((buffer >> bits) & 0xff);
      }
    }
    return RecoveryKey._(Uint8List.fromList(out));
  }

  @override
  bool operator ==(Object other) => other is RecoveryKey && listEquals(other.bytes, bytes);

  @override
  int get hashCode => Object.hashAll(bytes);

  /// Never print a key by accident.
  @override
  String toString() => 'RecoveryKey(…)';
}

/// A sealed box that didn't open: the wrong key, the wrong account, or a box
/// that was changed.
class SealError implements Exception {
  const SealError();

  @override
  String toString() => 'That key doesn’t open this.';
}

/// Sealing and opening, version 1: `0x01 ‖ nonce (24) ‖ ciphertext ‖ tag (16)`
/// with XChaCha20-Poly1305, and associated data naming what the box is and
/// whose it is.
abstract final class VaultCrypto {
  static const version = 1;
  static const keyLength = 32;
  static const _nonceLength = 24;
  static const _tagLength = 16;
  static final _aead = Xchacha20.poly1305Aead();

  static String recoveryAad(String uid) => 'vaulty/v1/recovery/$uid';
  static String itemKeyAad(String uid, String itemId) => 'vaulty/v1/item-key/$uid/$itemId';
  static String itemAad(String uid, String itemId, int itemVersion) => 'vaulty/v1/item/$uid/$itemId/$itemVersion';

  static Uint8List newKey() => randomBytes(keyLength);

  static Future<Uint8List> seal(List<int> plaintext, {required List<int> key, required String aad}) async {
    final box = await _aead.encrypt(
      plaintext,
      secretKey: SecretKey(key),
      nonce: randomBytes(_nonceLength),
      aad: utf8.encode(aad),
    );
    return Uint8List.fromList([version, ...box.nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  static Future<Uint8List> open(List<int> sealed, {required List<int> key, required String aad}) async {
    if (sealed.length < 1 + _nonceLength + _tagLength || sealed.first != version) throw const SealError();
    final nonce = sealed.sublist(1, 1 + _nonceLength);
    final cipherText = sealed.sublist(1 + _nonceLength, sealed.length - _tagLength);
    final mac = Mac(sealed.sublist(sealed.length - _tagLength));
    try {
      final plain = await _aead.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: mac),
        secretKey: SecretKey(key),
        aad: utf8.encode(aad),
      );
      return Uint8List.fromList(plain);
    } on SecretBoxAuthenticationError {
      throw const SealError();
    }
  }

  /// The key a recovery key unlocks: HKDF-SHA256 over its 160 random bits.
  static Future<Uint8List> recoveryWrappingKey(RecoveryKey recovery) async {
    final derived = await Hkdf(hmac: Hmac.sha256(), outputLength: keyLength).deriveKey(
      secretKey: SecretKey(recovery.bytes),
      nonce: utf8.encode('vaulty/v1/recovery-salt'),
      info: utf8.encode('vaulty/v1/recovery-wrap'),
    );
    return Uint8List.fromList(await derived.extractBytes());
  }

  /// The vault key sealed under the recovery key, for the server to keep.
  static Future<Uint8List> sealVaultKey(List<int> vaultKey, RecoveryKey recovery, {required String uid}) async =>
      seal(vaultKey, key: await recoveryWrappingKey(recovery), aad: recoveryAad(uid));

  static Future<Uint8List> openVaultKey(List<int> sealed, RecoveryKey recovery, {required String uid}) async {
    final key = await open(sealed, key: await recoveryWrappingKey(recovery), aad: recoveryAad(uid));
    if (key.length != keyLength) throw const SealError();
    return key;
  }

  /// An item's own key sealed under the vault key, to keep next to the item.
  static Future<Uint8List> sealItemKey(
    List<int> itemKey,
    List<int> vaultKey, {
    required String uid,
    required String itemId,
  }) => seal(itemKey, key: vaultKey, aad: itemKeyAad(uid, itemId));

  static Future<Uint8List> openItemKey(
    List<int> sealed,
    List<int> vaultKey, {
    required String uid,
    required String itemId,
  }) async {
    final key = await open(sealed, key: vaultKey, aad: itemKeyAad(uid, itemId));
    if (key.length != keyLength) throw const SealError();
    return key;
  }

  /// One version of an item's content, sealed under that item's key. The
  /// version is in the associated data, so a box can't pass for another version.
  static Future<Uint8List> sealItem(
    List<int> content,
    List<int> itemKey, {
    required String uid,
    required String itemId,
    required int itemVersion,
  }) => seal(content, key: itemKey, aad: itemAad(uid, itemId, itemVersion));

  static Future<Uint8List> openItem(
    List<int> sealed,
    List<int> itemKey, {
    required String uid,
    required String itemId,
    required int itemVersion,
  }) => open(sealed, key: itemKey, aad: itemAad(uid, itemId, itemVersion));
}

/// Handing the vault key to a new phone (KEYS.md, device approval).
///
/// The new phone makes a throwaway X25519 key pair and posts the public half.
/// A phone that has the vault agrees a key with it (X25519, then HKDF-SHA256)
/// and seals the vault key to it. Both screens show a code computed from the
/// new phone's public key, so a person comparing them catches a key swapped in
/// on the way, even by our own server.
abstract final class DeviceApproval {
  static final _x25519 = X25519();
  static const _publicKeyLength = 32;

  static Future<SimpleKeyPair> newKeyPair() => _x25519.newKeyPair();

  static Future<Uint8List> publicKeyOf(SimpleKeyPair pair) async =>
      Uint8List.fromList((await pair.extractPublicKey()).bytes);

  /// Six digits, as `123 456`, from the new phone's public key.
  static Future<String> code(List<int> publicKey) async {
    final hash = (await Sha256().hash(utf8.encode('vaulty/v1/approval-code') + publicKey)).bytes;
    final n = ((hash[0] << 24) | (hash[1] << 16) | (hash[2] << 8) | hash[3]) & 0x7fffffff;
    final digits = (n % 1000000).toString().padLeft(6, '0');
    return '${digits.substring(0, 3)} ${digits.substring(3)}';
  }

  static String aad(String uid, String requestId) => 'vaulty/v1/approval/$uid/$requestId';

  /// On the approving phone: the vault key sealed to the new phone, and the
  /// approving side's public key the new phone needs to open it.
  static Future<({Uint8List approverKey, Uint8List box})> sealFor({
    required List<int> vaultKey,
    required List<int> devicePublicKey,
    required String uid,
    required String requestId,
  }) async {
    if (devicePublicKey.length != _publicKeyLength) throw const SealError();
    final mine = await newKeyPair();
    final key = await _agree(mine, devicePublicKey, requestId);
    return (
      approverKey: await publicKeyOf(mine),
      box: await VaultCrypto.seal(vaultKey, key: key, aad: aad(uid, requestId)),
    );
  }

  /// On the new phone: the vault key, from what the approving phone sent.
  static Future<Uint8List> open({
    required SimpleKeyPair mine,
    required List<int> approverKey,
    required List<int> box,
    required String uid,
    required String requestId,
  }) async {
    if (approverKey.length != _publicKeyLength) throw const SealError();
    final key = await _agree(mine, approverKey, requestId);
    final vaultKey = await VaultCrypto.open(box, key: key, aad: aad(uid, requestId));
    if (vaultKey.length != VaultCrypto.keyLength) throw const SealError();
    return vaultKey;
  }

  static Future<Uint8List> _agree(SimpleKeyPair mine, List<int> theirs, String requestId) async {
    final shared = await _x25519.sharedSecretKey(
      keyPair: mine,
      remotePublicKey: SimplePublicKey(theirs, type: KeyPairType.x25519),
    );
    final derived = await Hkdf(hmac: Hmac.sha256(), outputLength: VaultCrypto.keyLength).deriveKey(
      secretKey: shared,
      nonce: utf8.encode('vaulty/v1/approval-salt'),
      info: utf8.encode('vaulty/v1/approval/$requestId'),
    );
    return Uint8List.fromList(await derived.extractBytes());
  }
}

/// Taking a phone off an account (KEYS.md, "Removing a phone").
///
/// Removing a phone makes a new vault key (key version + 1), seals it to each
/// phone that stays, and re-encrypts every item under fresh item keys, so the
/// removed phone's copy of the old key opens nothing written after. Every
/// phone has a long-lived X25519 key pair for receiving a new vault key, and a
/// tag under the vault key that vouches for its public key: our server can't
/// make one, so it can't slip in a phone of its own to receive the new key.
abstract final class KeyRotation {
  static final _x25519 = X25519();
  static const publicKeyLength = 32;
  static const tagLength = 32;

  /// What the key check box holds: 16 known bytes.
  static final _checkText = utf8.encode('vaulty key check');

  static String keyCheckAad(String uid, int keyVersion) => 'vaulty/v1/key-check/$uid/$keyVersion';
  static String rekeyAad(String uid, String deviceId, int keyVersion) => 'vaulty/v1/rekey/$uid/$deviceId/$keyVersion';

  /// A box only the current vault key opens, stored next to the recovery box
  /// so a phone can tell whether the key it holds is still the current one.
  static Future<Uint8List> keyCheck(List<int> vaultKey, {required String uid, required int keyVersion}) =>
      VaultCrypto.seal(_checkText, key: vaultKey, aad: keyCheckAad(uid, keyVersion));

  static Future<bool> isCurrent(
    List<int> check,
    List<int> vaultKey, {
    required String uid,
    required int keyVersion,
  }) async {
    try {
      final opened = await VaultCrypto.open(check, key: vaultKey, aad: keyCheckAad(uid, keyVersion));
      return constantTimeBytesEquality.equals(opened, _checkText);
    } on SealError {
      return false;
    }
  }

  /// What a phone shows the startDeviceSession function to prove it holds the
  /// current vault key (KEYS.md, "Cutting a removed phone off"). The server
  /// keeps only [sessionCheck], and can't work back to the vault key from
  /// either.
  static Future<Uint8List> sessionProof(List<int> vaultKey, {required String uid}) =>
      _mac(vaultKey, 'vaulty/v1/session', utf8.encode('vaulty/v1/session/$uid'));

  /// SHA-256 of [sessionProof], stored on the vault record.
  static Future<Uint8List> sessionCheck(List<int> vaultKey, {required String uid}) async =>
      Uint8List.fromList((await Sha256().hash(await sessionProof(vaultKey, uid: uid))).bytes);

  /// This phone's key pair for receiving a new vault key, from its stored seed.
  static Future<SimpleKeyPair> devicePair(List<int> seed) => _x25519.newKeyPairFromSeed(seed);

  static Future<Uint8List> publicKeyOf(SimpleKeyPair pair) async =>
      Uint8List.fromList((await pair.extractPublicKey()).bytes);

  /// Vouches that [publicKey] belongs to a phone that held the vault key at
  /// [keyVersion]: HMAC-SHA256 under a key derived from the vault key.
  static Future<Uint8List> deviceTag({
    required List<int> vaultKey,
    required String uid,
    required String deviceId,
    required int keyVersion,
    required List<int> publicKey,
  }) => _mac(vaultKey, 'vaulty/v1/device-tag', [
    ...utf8.encode('vaulty/v1/device/$uid/$deviceId/$keyVersion/'),
    ...publicKey,
  ]);

  static Future<bool> tagValid(
    List<int> tag, {
    required List<int> vaultKey,
    required String uid,
    required String deviceId,
    required int keyVersion,
    required List<int> publicKey,
  }) async =>
      tag.length == tagLength &&
      publicKey.length == publicKeyLength &&
      constantTimeBytesEquality.equals(
        tag,
        await deviceTag(vaultKey: vaultKey, uid: uid, deviceId: deviceId, keyVersion: keyVersion, publicKey: publicKey),
      );

  /// Proof, under the vault key at [keyVersion], that a phone holding it took
  /// [deviceId] off the account. The removed phone checks it before it clears
  /// itself, so our server alone can't make a phone wipe its vault.
  static Future<Uint8List> removalProof({
    required List<int> vaultKey,
    required String uid,
    required String deviceId,
    required int keyVersion,
  }) => _mac(vaultKey, 'vaulty/v1/removal', utf8.encode('vaulty/v1/removed/$uid/$deviceId/$keyVersion'));

  static Future<bool> removalValid(
    List<int> proof, {
    required List<int> vaultKey,
    required String uid,
    required String deviceId,
    required int keyVersion,
  }) async =>
      proof.length == tagLength &&
      constantTimeBytesEquality.equals(
        proof,
        await removalProof(vaultKey: vaultKey, uid: uid, deviceId: deviceId, keyVersion: keyVersion),
      );

  /// Seals a new vault key to a phone that stays: a throwaway X25519 key pair
  /// on this side, HKDF-SHA256, then XChaCha20-Poly1305. [from] is the
  /// throwaway public key the phone needs to open it.
  static Future<({Uint8List from, Uint8List box})> sealTo({
    required List<int> newKey,
    required List<int> devicePublicKey,
    required String uid,
    required String deviceId,
    required int keyVersion,
  }) async {
    if (devicePublicKey.length != publicKeyLength) throw const SealError();
    final mine = await _x25519.newKeyPair();
    final key = await _agree(mine, devicePublicKey, uid, deviceId, keyVersion);
    return (
      from: await publicKeyOf(mine),
      box: await VaultCrypto.seal(newKey, key: key, aad: rekeyAad(uid, deviceId, keyVersion)),
    );
  }

  /// On a phone that stays: the new vault key from what the removing phone left.
  static Future<Uint8List> openFrom({
    required SimpleKeyPair mine,
    required List<int> from,
    required List<int> box,
    required String uid,
    required String deviceId,
    required int keyVersion,
  }) async {
    if (from.length != publicKeyLength) throw const SealError();
    final key = await _agree(mine, from, uid, deviceId, keyVersion);
    final vaultKey = await VaultCrypto.open(box, key: key, aad: rekeyAad(uid, deviceId, keyVersion));
    if (vaultKey.length != VaultCrypto.keyLength) throw const SealError();
    return vaultKey;
  }

  static Future<Uint8List> _agree(
    SimpleKeyPair mine,
    List<int> theirs,
    String uid,
    String deviceId,
    int keyVersion,
  ) async {
    final shared = await _x25519.sharedSecretKey(
      keyPair: mine,
      remotePublicKey: SimplePublicKey(theirs, type: KeyPairType.x25519),
    );
    final derived = await Hkdf(hmac: Hmac.sha256(), outputLength: VaultCrypto.keyLength).deriveKey(
      secretKey: shared,
      nonce: utf8.encode('vaulty/v1/rekey-salt'),
      info: utf8.encode(rekeyAad(uid, deviceId, keyVersion)),
    );
    return Uint8List.fromList(await derived.extractBytes());
  }

  static Future<Uint8List> _mac(List<int> vaultKey, String purpose, List<int> message) async {
    final key = await Hkdf(
      hmac: Hmac.sha256(),
      outputLength: 32,
    ).deriveKey(secretKey: SecretKey(vaultKey), nonce: utf8.encode('vaulty/v1/mac-salt'), info: utf8.encode(purpose));
    final mac = await Hmac.sha256().calculateMac(message, secretKey: key);
    return Uint8List.fromList(mac.bytes);
  }
}

/// Where a vault key lives on this phone, per account.
///
/// The device copy never leaves the phone. The keychain copy is synced,
/// end-to-end encrypted, by Apple's iCloud Keychain so the person can restore
/// after losing every device. It sits apart from Vaulty's other keychain
/// entries, so the wipe on a fresh install (SecureKeys) doesn't take it.
/// Android's Block Store needs a native bridge and comes next; until then
/// Android has no keychain copy.
abstract final class VaultKeyStore {
  static const _device = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );
  static const _synced = FlutterSecureStorage(
    iOptions: IOSOptions(
      accountName: 'vaulty.vault-key.synced',
      accessibility: KeychainAccessibility.first_unlock,
      synchronizable: true,
    ),
  );

  static bool get keychainCopyAvailable => defaultTargetPlatform == TargetPlatform.iOS;

  static String _deviceName(String uid) => 'vault_key/$uid';
  static String _syncedName(String uid) => 'vault_key_synced/$uid';

  static Future<Uint8List?> deviceKey(String uid) async => _decode(await _device.read(key: _deviceName(uid)));

  static Future<void> saveDeviceKey(String uid, List<int> key) =>
      _device.write(key: _deviceName(uid), value: base64Encode(key));

  static Future<void> forgetDeviceKey(String uid) => _device.delete(key: _deviceName(uid));

  static Future<Uint8List?> keychainKey(String uid) async =>
      keychainCopyAvailable ? _decode(await _synced.read(key: _syncedName(uid))) : null;

  static Future<void> saveKeychainKey(String uid, List<int> key) async {
    if (keychainCopyAvailable) await _synced.write(key: _syncedName(uid), value: base64Encode(key));
  }

  static Future<void> forgetKeychainKey(String uid) async {
    if (keychainCopyAvailable) await _synced.delete(key: _syncedName(uid));
  }

  /// The vault key this phone held before the last removal, kept only until
  /// every item has been re-encrypted under the new one.
  static Future<Uint8List?> previousKey(String uid) async => _decode(await _device.read(key: 'vault_key_prev/$uid'));

  static Future<void> savePreviousKey(String uid, List<int> key) =>
      _device.write(key: 'vault_key_prev/$uid', value: base64Encode(key));

  static Future<void> forgetPreviousKey(String uid) => _device.delete(key: 'vault_key_prev/$uid');

  /// Which vault key the device copy is (1 for an account's first, + 1 for
  /// each removal). Null when not yet checked against the server.
  static Future<int?> keyVersion(String uid) async =>
      int.tryParse(await _device.read(key: 'vault_key_version/$uid') ?? '');

  static Future<void> setKeyVersion(String uid, int? version) => version == null
      ? _device.delete(key: 'vault_key_version/$uid')
      : _device.write(key: 'vault_key_version/$uid', value: '$version');

  /// This phone's id and X25519 seed for this account, made on first use. Never
  /// leaves the phone; a new pair after sign-out or removal.
  static Future<({String id, Uint8List seed})> deviceIdentity(String uid) async {
    final id = await _device.read(key: 'device_id/$uid');
    final seed = _decode(await _device.read(key: 'device_seed/$uid'));
    if (id != null && seed != null) return (id: id, seed: seed);
    final fresh = (
      id: [for (final b in randomBytes(16)) b.toRadixString(16).padLeft(2, '0')].join(),
      seed: randomBytes(32),
    );
    await _device.write(key: 'device_seed/$uid', value: base64Encode(fresh.seed));
    await _device.write(key: 'device_id/$uid', value: fresh.id);
    return fresh;
  }

  static Future<void> forgetDeviceIdentity(String uid) async {
    await _device.delete(key: 'device_id/$uid');
    await _device.delete(key: 'device_seed/$uid');
  }

  /// Whether the person confirmed the current recovery key on this phone.
  /// Null when this phone never made one.
  static Future<bool?> recoveryConfirmed(String uid) async => switch (await _device.read(key: 'recovery_ok/$uid')) {
    '1' => true,
    '0' => false,
    _ => null,
  };

  static Future<void> setRecoveryConfirmed(String uid, bool? confirmed) => confirmed == null
      ? _device.delete(key: 'recovery_ok/$uid')
      : _device.write(key: 'recovery_ok/$uid', value: confirmed ? '1' : '0');

  static Uint8List? _decode(String? value) {
    if (value == null) return null;
    try {
      final key = base64Decode(value);
      return key.length == VaultCrypto.keyLength ? key : null;
    } on FormatException {
      return null;
    }
  }
}

Uint8List randomBytes(int n) {
  final rnd = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => rnd.nextInt(256)));
}
