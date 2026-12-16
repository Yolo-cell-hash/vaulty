import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/sync_ledger.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/devices.dart';
import '../services/vault_keys.dart';
import '../services/vault_server.dart';
import '../services/vault_setup.dart';
import 'sync_state.dart';
import 'vault_state.dart';

/// The signed-in account, or null. Always null while accounts are turned off.
final accountProvider = AsyncNotifierProvider<AccountNotifier, Account?>(AccountNotifier.new);

class AccountNotifier extends AsyncNotifier<Account?> {
  @override
  Future<Account?> build() async {
    final account = AccountService.enabled ? await AccountService.current() : null;
    // Already signed in at launch: catch up with the encrypted backup.
    if (account != null) Future(() => ref.read(itemSyncProvider.notifier).soon());
    return account;
  }

  /// Backs up and restores items now that this phone may hold the vault key.
  void _syncNow() => unawaited(ref.read(itemSyncProvider.notifier).now());

  /// Null when the person backed out. Otherwise signed in, with where this
  /// phone stands with the account's vault.
  Future<SignedIn?> signIn(SignInMethod method) async {
    final account = await AccountService.signIn(method);
    if (account == null) return null;
    final VaultStatus vault;
    try {
      vault = await VaultSetup.ensure(account.uid);
    } catch (_) {
      // Signed in without a vault would be a half state: undo the sign-in.
      await AccountService.signOut();
      rethrow;
    }
    state = AsyncData(account);
    Analytics.track(UsageEvent.signedIn(method));
    if (vault is! VaultNeedsRecoveryKey) _syncNow();
    return SignedIn(vault);
  }

  /// Opens the account's vault on this phone. Throws SealError for a wrong key.
  Future<void> restore(RecoveryKey recovery) async {
    await VaultSetup.restore(_uid, recovery);
    _syncNow();
  }

  Future<void> recoveryKeySaved() => VaultSetup.recoveryKeySaved(_uid);

  String get _uid => state.value?.uid ?? (throw StateError('Not signed in'));

  Future<void> signOut() async {
    final uid = state.value?.uid;
    ref.read(itemSyncProvider.notifier).cancel();
    // Off the device list while still signed in to say so.
    if (uid != null) await Devices.signedOut(uid);
    await AccountService.signOut();
    if (uid != null) await VaultSetup.signedOut(uid);
    state = const AsyncData(null);
    Analytics.track(UsageEvent.signedOut());
  }

  /// True once deleted; false when the person backed out.
  Future<bool> delete() async {
    final uid = state.value?.uid;
    ref.read(itemSyncProvider.notifier).cancel();
    if (!await AccountService.deleteAccount(beforeDelete: _deleteServerCopies)) return false;
    if (uid != null) {
      await VaultSetup.deleted(uid);
      await Devices.forget(uid);
      await const DbSyncLedger().forget(uid);
    }
    state = const AsyncData(null);
    Analytics.track(UsageEvent.accountDeleted());
    return true;
  }

  /// Items first, then the vault record, while the account still exists to
  /// authorise both.
  static Future<void> _deleteServerCopies(String uid) async {
    await ItemSyncNotifier.server.deleteAll(uid);
    await VaultSetup.deleteServerCopy(uid);
    // The rules let device records go once the vault record has.
    await Devices.deleteServerCopy(uid);
  }

  /// Brings this phone in step with the device list before a sync: picks up a
  /// new vault key after a removal elsewhere, and clears this phone if it was
  /// the one removed (KEYS.md, "Removing a phone").
  Future<DeviceCheck> checkIn() async {
    final uid = state.value?.uid;
    if (!AccountService.enabled || uid == null) return const DeviceNoKey();
    final check = await Devices.checkIn(uid);
    if (check is DeviceRemoved) await _clearRemoved(uid, check);
    return check;
  }

  /// Taken off the account from another phone: its vault, keys and sign-in go.
  /// The keychain copy stays, since it belongs to the phones that remain.
  Future<void> _clearRemoved(String uid, DeviceRemoved removed) async {
    ref.read(itemSyncProvider.notifier).cancel();
    await ref.read(vaultProvider.notifier).nuke();
    ref.invalidate(vaultProvider);
    await VaultKeyStore.forgetDeviceKey(uid);
    await VaultKeyStore.setRecoveryConfirmed(uid, null);
    await Devices.forget(uid);
    await const DbSyncLedger().forget(uid);
    await AccountService.signOut();
    state = const AsyncData(null);
    ref.read(removedNoticeProvider.notifier).show(removed.at ?? DateTime.now());
  }

  /// Takes lost phones off the account. Needs the recovery key; then the next
  /// sync re-encrypts every item. See [Devices.remove].
  Future<RemovalResult> removeDevices(Set<String> ids, RecoveryKey recovery) async {
    final result = await Devices.remove(_uid, ids, recovery);
    _syncNow();
    return result;
  }

  /// After the person has taken the lost phone off their Apple account.
  Future<void> restoreKeychainCopy() => Devices.restoreKeychainCopy(_uid);

  /// On a new phone: asks a phone with the vault to approve this one.
  Future<PendingApproval> requestApproval({required String device}) async {
    final pending = await VaultSetup.requestApproval(_uid, device: device);
    pending.approved.then((_) => _syncNow(), onError: (Object _) {});
    return pending;
  }

  /// On a phone with the vault: new phones waiting for approval.
  Stream<List<ApprovalRequest>> waitingForApproval() => VaultSetup.waitingForApproval(_uid);

  Future<void> approve(ApprovalRequest request) => VaultSetup.approve(_uid, request);

  Future<void> decline(ApprovalRequest request) => VaultSetup.decline(_uid, request);

  /// A replacement recovery key, to show once.
  Future<RecoveryKey> newRecoveryKey() => VaultSetup.newRecoveryKey(_uid);
}

class SignedIn {
  const SignedIn(this.vault);
  final VaultStatus vault;
}

/// The phones on the signed-in account, for You → Account → Your phones.
final devicesProvider = StreamProvider.autoDispose<List<DeviceView>>((ref) {
  final uid = ref.watch(accountProvider).value?.uid;
  if (!AccountService.enabled || uid == null) return Stream.value(const []);
  return Devices.watch(uid);
});

/// When this phone was taken off the account from another phone, to say so
/// once on You. Null otherwise.
final removedNoticeProvider = NotifierProvider<RemovedNotice, DateTime?>(RemovedNotice.new);

class RemovedNotice extends Notifier<DateTime?> {
  @override
  DateTime? build() => null;

  void show(DateTime at) => state = at;

  void dismiss() => state = null;
}
