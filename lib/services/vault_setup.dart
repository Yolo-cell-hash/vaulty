import 'vault_keys.dart';

/// Puts an account's vault key on this phone, following KEYS.md.
abstract final class VaultSetup {
  /// Makes sure this phone holds the account's vault key: from this phone,
  /// else from the keychain copy, else a new vault. Returns the new recovery
  /// key when a new vault was made. Show it once; the app never keeps it.
  static Future<RecoveryKey?> ensure(String uid) async {
    if (await VaultKeyStore.deviceKey(uid) != null) return null;
    final synced = await VaultKeyStore.keychainKey(uid);
    if (synced != null) {
      await VaultKeyStore.saveDeviceKey(uid, synced);
      return null;
    }
    // Once sync exists: ask the server whether this account already has a
    // vault (then approve from another device or use the recovery key)
    // before making a new one.
    final vaultKey = VaultCrypto.newKey();
    final recovery = await _seal(uid, vaultKey);
    await VaultKeyStore.saveDeviceKey(uid, vaultKey);
    await VaultKeyStore.saveKeychainKey(uid, vaultKey);
    return recovery;
  }

  /// A replacement for a lost recovery key. The old one stops working once
  /// the new box reaches the server.
  static Future<RecoveryKey> newRecoveryKey(String uid) async {
    final vaultKey = await VaultKeyStore.deviceKey(uid);
    if (vaultKey == null) throw StateError('No vault key on this phone');
    return _seal(uid, vaultKey);
  }

  /// Signing out leaves the keychain copy, so signing back in is easy.
  static Future<void> signedOut(String uid) => VaultKeyStore.forgetDeviceKey(uid);

  static Future<void> deleted(String uid) async {
    await VaultKeyStore.forgetDeviceKey(uid);
    await VaultKeyStore.forgetKeychainKey(uid);
    await VaultKeyStore.forgetPendingRecoveryBox(uid);
  }

  static Future<RecoveryKey> _seal(String uid, List<int> vaultKey) async {
    final recovery = RecoveryKey.generate();
    await VaultKeyStore.savePendingRecoveryBox(uid, await VaultCrypto.sealVaultKey(vaultKey, recovery, uid: uid));
    return recovery;
  }
}
