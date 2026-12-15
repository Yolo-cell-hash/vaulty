import 'package:flutter/foundation.dart';

import 'vault_keys.dart';
import 'vault_server.dart';

/// Where a phone stands with an account's vault after signing in.
sealed class VaultStatus {
  const VaultStatus();
}

/// The vault key is on this phone.
class VaultReady extends VaultStatus {
  const VaultReady();
}

/// A new vault was made. Show its recovery key once; the app never keeps it.
class VaultCreated extends VaultStatus {
  const VaultCreated(this.recovery);
  final RecoveryKey recovery;
}

/// The account has a vault this phone can't open yet: ask for the recovery key
/// (approval from another device comes later).
class VaultNeedsRecoveryKey extends VaultStatus {
  const VaultNeedsRecoveryKey();
}

/// Puts an account's vault key on this phone, following KEYS.md.
abstract final class VaultSetup {
  @visibleForTesting
  static VaultServer server = const FirestoreVaultServer();

  static Future<VaultStatus> ensure(String uid) async {
    final onDevice = await VaultKeyStore.deviceKey(uid);
    final synced = await VaultKeyStore.keychainKey(uid);
    if (await server.recoveryBox(uid) != null) {
      final key = onDevice ?? synced;
      if (key == null) return const VaultNeedsRecoveryKey();
      if (onDevice == null) await VaultKeyStore.saveDeviceKey(uid, key);
      // Made here, but its recovery key was never confirmed (the app closed
      // first): hand over a fresh one rather than leave nobody holding it.
      if (await VaultKeyStore.recoveryConfirmed(uid) == false) return VaultCreated(await newRecoveryKey(uid));
      return const VaultReady();
    }
    // No vault on the server. Keep this phone's or the keychain's copy if
    // there is one (a box that never reached the server), else make a vault.
    final existing = onDevice ?? synced;
    final vaultKey = existing ?? VaultCrypto.newKey();
    // On the phone first, so a crash after the upload can't strand the vault.
    await VaultKeyStore.saveDeviceKey(uid, vaultKey);
    await VaultKeyStore.saveKeychainKey(uid, vaultKey);
    await VaultKeyStore.setRecoveryConfirmed(uid, false);
    final recovery = RecoveryKey.generate();
    if (!await server.createVault(uid, await VaultCrypto.sealVaultKey(vaultKey, recovery, uid: uid))) {
      // Another phone made one a moment ago: join that instead.
      if (existing == null) await deleted(uid);
      return ensure(uid);
    }
    return VaultCreated(recovery);
  }

  /// Called once the person has typed back part of the recovery key.
  static Future<void> recoveryKeySaved(String uid) => VaultKeyStore.setRecoveryConfirmed(uid, true);

  /// Opens the account's vault with the recovery key. Throws [SealError] for
  /// the wrong key.
  static Future<void> restore(String uid, RecoveryKey recovery) async {
    final box = await server.recoveryBox(uid);
    if (box == null) throw StateError('This account has no vault');
    final vaultKey = await VaultCrypto.openVaultKey(box, recovery, uid: uid);
    await VaultKeyStore.saveDeviceKey(uid, vaultKey);
    await VaultKeyStore.saveKeychainKey(uid, vaultKey);
    // They just typed it in, so they have it.
    await VaultKeyStore.setRecoveryConfirmed(uid, true);
  }

  /// A replacement for a lost recovery key. The old one stops working. Shown
  /// only once the server has the new box, so a failed upload never leaves a
  /// key nobody saw in charge of the vault.
  static Future<RecoveryKey> newRecoveryKey(String uid) async {
    final vaultKey = await VaultKeyStore.deviceKey(uid);
    if (vaultKey == null) throw StateError('No vault key on this phone');
    final recovery = RecoveryKey.generate();
    await server.replaceRecoveryBox(uid, await VaultCrypto.sealVaultKey(vaultKey, recovery, uid: uid));
    await VaultKeyStore.setRecoveryConfirmed(uid, false);
    return recovery;
  }

  /// Signing out leaves the keychain copy, so signing back in is easy.
  static Future<void> signedOut(String uid) => VaultKeyStore.forgetDeviceKey(uid);

  /// Before the account itself goes: the server copy needs the account to
  /// still exist to be deleted.
  static Future<void> deleteServerCopy(String uid) => server.deleteVault(uid);

  static Future<void> deleted(String uid) async {
    await VaultKeyStore.forgetDeviceKey(uid);
    await VaultKeyStore.forgetKeychainKey(uid);
    await VaultKeyStore.setRecoveryConfirmed(uid, null);
  }
}
