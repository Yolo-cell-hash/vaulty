import 'package:flutter/foundation.dart';

import 'account_service.dart';
import 'device_server.dart';
import 'device_session.dart';
import 'vault_keys.dart';
import 'vault_server.dart';

/// Where this phone stands after checking in with the account's device list.
sealed class DeviceCheck {
  const DeviceCheck();
}

/// The vault key here is current and this phone is on the list.
class DeviceCurrent extends DeviceCheck {
  const DeviceCurrent({this.newKey = false});

  /// A phone was removed elsewhere and this one just picked up the new key.
  final bool newKey;
}

/// Nothing to check: no vault key on this phone, or no vault on the server.
class DeviceNoKey extends DeviceCheck {
  const DeviceNoKey();
}

/// The vault key changed and nothing was left for this phone: it has to be
/// approved again, or unlocked with the recovery key. Its old key is set aside.
class DeviceNeedsUnlock extends DeviceCheck {
  const DeviceNeedsUnlock();
}

/// A phone holding the vault key took this one off the account. The caller
/// clears this phone's vault and signs out.
class DeviceRemoved extends DeviceCheck {
  const DeviceRemoved({this.at});
  final DateTime? at;
}

/// A phone on the account, for the list under You → Account.
class DeviceView {
  const DeviceView({required this.record, required this.thisPhone, required this.vouched});

  final DeviceRecord record;
  final bool thisPhone;

  /// Its tag checks out under the current vault key. A phone that isn't
  /// vouched for gets no new key at a removal, and must be approved again.
  final bool vouched;

  String get id => record.id;
}

/// What a removal did, for the person.
class RemovalResult {
  const RemovalResult({required this.removed, required this.kept, required this.needApproval});
  final int removed;

  /// Phones that received the new vault key, this one included.
  final int kept;

  /// Phones on the list that weren't vouched for, so got no new key.
  final int needApproval;
}

/// The recovery key typed in doesn't open this account's vault.
class WrongRecoveryKey implements Exception {
  const WrongRecoveryKey();
}

/// The device list and lost-phone removal, following KEYS.md.
abstract final class Devices {
  @visibleForTesting
  static DeviceServer server = const FirestoreDeviceServer();

  /// For the recovery box, which removal replaces.
  @visibleForTesting
  static VaultServer vaultServer = const FirestoreVaultServer();

  @visibleForTesting
  static DeviceSessions sessions = const FirebaseDeviceSessions();

  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  /// How often a phone updates "last seen".
  static const seenEvery = Duration(hours: 6);

  /// This phone's own platform and a name for the list.
  static ({String name, String platform}) get thisPhone => defaultTargetPlatform == TargetPlatform.iOS
      ? (name: 'iPhone', platform: 'ios')
      : (name: 'Android phone', platform: 'android');

  /// Brings this phone in step with the account: picks up a new vault key a
  /// removal left for it, notices when it was removed itself, and keeps its
  /// own record and "last seen" up to date. Run before each sync.
  static Future<DeviceCheck> checkIn(String uid) async {
    var key = await VaultKeyStore.deviceKey(uid);
    if (key == null) return const DeviceNoKey();
    final state = await server.keyState(uid);
    if (state == null) return const DeviceNoKey();
    var identity = await VaultKeyStore.deviceIdentity(uid);
    var mine = await server.device(uid, identity.id);
    var version = await VaultKeyStore.keyVersion(uid);

    if (mine != null && mine.removed) {
      if (await _removalGenuine(uid, mine, key, version)) return DeviceRemoved(at: mine.removedAt);
      // Not a removal a phone with the key made (or this phone's own sign-out
      // left behind): start again as a new phone on the list.
      await VaultKeyStore.forgetDeviceIdentity(uid);
      identity = await VaultKeyStore.deviceIdentity(uid);
      mine = null;
    }

    // First check since getting the key (made, restored or approved): learn
    // which version it is.
    if (version == null &&
        (state.check == null || await KeyRotation.isCurrent(state.check!, key, uid: uid, keyVersion: state.version))) {
      version = state.version;
      await VaultKeyStore.setKeyVersion(uid, version);
    }

    var newKey = false;
    if (version != state.version) {
      final picked = await _pickUp(uid, mine, identity.seed, state);
      if (picked == null) {
        await VaultKeyStore.savePreviousKey(uid, key);
        await VaultKeyStore.forgetDeviceKey(uid);
        await VaultKeyStore.setKeyVersion(uid, null);
        return const DeviceNeedsUnlock();
      }
      // The old key stays until every item is re-encrypted (ItemSync).
      await VaultKeyStore.savePreviousKey(uid, key);
      await VaultKeyStore.saveDeviceKey(uid, picked);
      await VaultKeyStore.setKeyVersion(uid, state.version);
      key = picked;
      version = state.version;
      newKey = true;
    }

    // This phone's own session, before it writes (firestore.rules).
    await _session(uid, identity.id, key);

    final publicKey = await KeyRotation.publicKeyOf(await KeyRotation.devicePair(identity.seed));
    if (mine == null) {
      final me = thisPhone;
      await server.register(
        uid,
        id: identity.id,
        name: me.name,
        platform: me.platform,
        publicKey: publicKey,
        tag: await KeyRotation.deviceTag(
          vaultKey: key,
          uid: uid,
          deviceId: identity.id,
          keyVersion: version!,
          publicKey: publicKey,
        ),
        tagVersion: version,
      );
    } else {
      final tagOk =
          mine.tagVersion == version &&
          await KeyRotation.tagValid(
            mine.tag,
            vaultKey: key,
            uid: uid,
            deviceId: identity.id,
            keyVersion: version!,
            publicKey: publicKey,
          );
      final stale = mine.lastSeen == null || now().difference(mine.lastSeen!) >= seenEvery;
      if (!tagOk) {
        await server.seen(
          uid,
          identity.id,
          tag: await KeyRotation.deviceTag(
            vaultKey: key,
            uid: uid,
            deviceId: identity.id,
            keyVersion: version!,
            publicKey: publicKey,
          ),
          tagVersion: version,
        );
      } else if (stale) {
        await server.seen(uid, identity.id);
      }
    }
    return DeviceCurrent(newKey: newKey);
  }

  /// Signs in again with this phone's own session when the current sign-in
  /// doesn't carry its id: after signing in, or as a new phone on the list.
  static Future<void> _session(String uid, String deviceId, Uint8List key) async {
    if (await sessions.current(uid) == deviceId) return;
    try {
      await sessions.start(
        uid,
        deviceId: deviceId,
        proof: await KeyRotation.sessionProof(key, uid: uid),
      );
    } on SessionRefused {
      throw const AccountError('Vaulty’s server didn’t accept this phone. Sign out and sign in again.');
    }
  }

  /// For a change to the vault record or an approval: checks in, and throws
  /// unless this phone holds the current key and is still on the account.
  static Future<void> ready(String uid) async {
    final check = await checkIn(uid);
    if (check is! DeviceCurrent) throw StateError('This phone can’t open the vault right now');
  }

  /// The proof was made with the vault key this phone holds (or held before
  /// the last removal), so a phone with the key really did remove it.
  static Future<bool> _removalGenuine(String uid, DeviceRecord mine, Uint8List key, int? version) async {
    final proof = mine.removalProof, at = mine.removalVersion;
    if (proof == null || at == null) return false;
    for (final candidate in [key, ?await VaultKeyStore.previousKey(uid)]) {
      if (await KeyRotation.removalValid(proof, vaultKey: candidate, uid: uid, deviceId: mine.id, keyVersion: at)) {
        return true;
      }
    }
    return false;
  }

  static Future<Uint8List?> _pickUp(String uid, DeviceRecord? mine, Uint8List seed, VaultKeyState state) async {
    if (mine == null || mine.rekeyVersion != state.version || mine.rekeyFrom == null || mine.rekeyBox == null) {
      return null;
    }
    try {
      final key = await KeyRotation.openFrom(
        mine: await KeyRotation.devicePair(seed),
        from: mine.rekeyFrom!,
        box: mine.rekeyBox!,
        uid: uid,
        deviceId: mine.id,
        keyVersion: state.version,
      );
      // A box from anyone but a phone with the new key fails here.
      if (state.check != null && !await KeyRotation.isCurrent(state.check!, key, uid: uid, keyVersion: state.version)) {
        return null;
      }
      return key;
    } on SealError {
      return null;
    }
  }

  /// The phones on the account, newest first, without removed ones.
  static Stream<List<DeviceView>> watch(String uid) => server.watchDevices(uid).asyncMap((all) => views(uid, all));

  @visibleForTesting
  static Future<List<DeviceView>> views(String uid, List<DeviceRecord> all) async {
    final key = await VaultKeyStore.deviceKey(uid);
    final version = await VaultKeyStore.keyVersion(uid);
    final me = (await VaultKeyStore.deviceIdentity(uid)).id;
    final out = <DeviceView>[];
    for (final r in all) {
      if (r.removed) continue;
      final vouched =
          key != null &&
          version != null &&
          r.tagVersion == version &&
          await KeyRotation.tagValid(
            r.tag,
            vaultKey: key,
            uid: uid,
            deviceId: r.id,
            keyVersion: version,
            publicKey: r.publicKey,
          );
      out.add(DeviceView(record: r, thisPhone: r.id == me, vouched: vouched));
    }
    out.sort((a, b) {
      if (a.thisPhone != b.thisPhone) return a.thisPhone ? -1 : 1;
      return (b.record.lastSeen ?? DateTime(0)).compareTo(a.record.lastSeen ?? DateTime(0));
    });
    return out;
  }

  /// Takes [ids] off the account (KEYS.md, flow 4). Needs the recovery key:
  /// the new vault key is sealed under the same one, so it keeps working, and
  /// a phone picked up by someone else can't remove the others with only the
  /// app. Then: a new vault key, sealed to every phone that stays and is
  /// vouched for, and the removed phones marked with a proof. Items are
  /// re-encrypted by the next sync. Throws [WrongRecoveryKey],
  /// [KeyRotationConflict] (try again) or AccountError.
  static Future<RemovalResult> remove(String uid, Set<String> ids, RecoveryKey recovery) async {
    if (ids.isEmpty) throw ArgumentError('Nothing to remove');
    if (await checkIn(uid) is! DeviceCurrent) throw StateError('This phone can’t open the vault');
    final key = (await VaultKeyStore.deviceKey(uid))!;
    final version = (await VaultKeyStore.keyVersion(uid))!;
    final me = (await VaultKeyStore.deviceIdentity(uid)).id;
    if (ids.contains(me)) throw ArgumentError('Sign out to take this phone off');

    final box = await vaultServer.recoveryBox(uid);
    if (box == null) throw StateError('This account has no vault');
    try {
      final opened = await VaultCrypto.openVaultKey(box, recovery, uid: uid);
      if (!listEquals(opened, key)) throw const WrongRecoveryKey();
    } on SealError {
      throw const WrongRecoveryKey();
    }

    final newKey = VaultCrypto.newKey();
    final next = version + 1;
    final rekeys = <String, Rekey>{};
    final removals = <String, Uint8List>{};
    var unvouched = 0;
    for (final view in await views(uid, await server.devices(uid))) {
      if (ids.contains(view.id)) {
        removals[view.id] = await KeyRotation.removalProof(
          vaultKey: key,
          uid: uid,
          deviceId: view.id,
          keyVersion: version,
        );
      } else if (view.vouched) {
        final sealed = await KeyRotation.sealTo(
          newKey: newKey,
          devicePublicKey: view.record.publicKey,
          uid: uid,
          deviceId: view.id,
          keyVersion: next,
        );
        rekeys[view.id] = Rekey(
          from: sealed.from,
          box: sealed.box,
          tag: await KeyRotation.deviceTag(
            vaultKey: newKey,
            uid: uid,
            deviceId: view.id,
            keyVersion: next,
            publicKey: view.record.publicKey,
          ),
        );
      } else {
        unvouched++;
      }
    }
    // This phone gets a box too, so a crash after the write can't strand it.
    if (!rekeys.containsKey(me)) throw StateError('This phone isn’t on the list');
    if (removals.length != ids.length) throw StateError('That phone is no longer on the list');

    await server.rotate(
      uid,
      KeyRotationPlan(
        fromVersion: version,
        recoveryBox: await VaultCrypto.sealVaultKey(newKey, recovery, uid: uid),
        keyCheck: await KeyRotation.keyCheck(newKey, uid: uid, keyVersion: next),
        sessionCheck: await KeyRotation.sessionCheck(newKey, uid: uid),
        rekeys: rekeys,
        removals: removals,
      ),
    );
    await VaultKeyStore.savePreviousKey(uid, key);
    await VaultKeyStore.saveDeviceKey(uid, newKey);
    await VaultKeyStore.setKeyVersion(uid, next);
    // The removed phone may share the person's Apple account and so receive
    // the iCloud Keychain copy: take it away until they say it's safe.
    await VaultKeyStore.forgetKeychainKey(uid);
    return RemovalResult(removed: removals.length, kept: rekeys.length, needApproval: unvouched);
  }

  /// Puts the current vault key back in iCloud Keychain, once the person has
  /// taken the lost phone off their Apple account.
  static Future<void> restoreKeychainCopy(String uid) async {
    final key = await VaultKeyStore.deviceKey(uid);
    if (key != null) await VaultKeyStore.saveKeychainKey(uid, key);
  }

  /// Signing out: this phone leaves the list. Best effort; the phone forgets
  /// its identity either way.
  static Future<void> signedOut(String uid) async {
    try {
      final key = await VaultKeyStore.deviceKey(uid);
      final version = await VaultKeyStore.keyVersion(uid);
      final id = (await VaultKeyStore.deviceIdentity(uid)).id;
      if (key != null && version != null && await server.device(uid, id) != null) {
        await server.signedOut(
          uid,
          id,
          proof: await KeyRotation.removalProof(vaultKey: key, uid: uid, deviceId: id, keyVersion: version),
          keyVersion: version,
        );
      }
    } catch (e) {
      debugPrint('leaving the device list failed: $e');
    }
    await forget(uid);
  }

  /// Every device record, at account deletion, after the vault record.
  static Future<void> deleteServerCopy(String uid) => server.deleteAll(uid);

  /// Everything device-related on this phone, at sign-out, removal or account
  /// deletion.
  static Future<void> forget(String uid) async {
    await VaultKeyStore.forgetDeviceIdentity(uid);
    await VaultKeyStore.forgetPreviousKey(uid);
    await VaultKeyStore.setKeyVersion(uid, null);
  }
}
