import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/vault_keys.dart';
import '../services/vault_server.dart';
import '../services/vault_setup.dart';

/// The signed-in account, or null. Always null while accounts are turned off.
final accountProvider = AsyncNotifierProvider<AccountNotifier, Account?>(AccountNotifier.new);

class AccountNotifier extends AsyncNotifier<Account?> {
  @override
  Future<Account?> build() async => AccountService.enabled ? AccountService.current() : null;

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
    return SignedIn(vault);
  }

  /// Opens the account's vault on this phone. Throws SealError for a wrong key.
  Future<void> restore(RecoveryKey recovery) => VaultSetup.restore(_uid, recovery);

  Future<void> recoveryKeySaved() => VaultSetup.recoveryKeySaved(_uid);

  String get _uid => state.value?.uid ?? (throw StateError('Not signed in'));

  Future<void> signOut() async {
    final uid = state.value?.uid;
    await AccountService.signOut();
    if (uid != null) await VaultSetup.signedOut(uid);
    state = const AsyncData(null);
    Analytics.track(UsageEvent.signedOut());
  }

  /// True once deleted; false when the person backed out.
  Future<bool> delete() async {
    final uid = state.value?.uid;
    if (!await AccountService.deleteAccount(beforeDelete: VaultSetup.deleteServerCopy)) return false;
    if (uid != null) await VaultSetup.deleted(uid);
    state = const AsyncData(null);
    Analytics.track(UsageEvent.accountDeleted());
    return true;
  }

  /// On a new phone: asks a phone with the vault to approve this one.
  Future<PendingApproval> requestApproval({required String device}) => VaultSetup.requestApproval(_uid, device: device);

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
