import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/photo_ledger.dart';
import '../data/sync_ledger.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/photo_server.dart';
import '../services/vault_keys.dart';
import '../services/vault_server.dart';
import '../services/vault_setup.dart';
import 'sync_state.dart';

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
  /// phone stands with the account's vault. For [SignInMethod.email], call
  /// this once the email screens have signed in with a verified email.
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
    await AccountService.signOut();
    if (uid != null) await VaultSetup.signedOut(uid);
    state = const AsyncData(null);
    Analytics.track(UsageEvent.signedOut());
  }

  /// True once deleted; false when the person backed out. An email account
  /// confirms with its password, asked for by [password].
  Future<bool> delete({Future<String?> Function()? password}) async {
    final uid = state.value?.uid;
    ref.read(itemSyncProvider.notifier).cancel();
    if (!await AccountService.deleteAccount(beforeDelete: _deleteServerCopies, password: password)) return false;
    if (uid != null) {
      await VaultSetup.deleted(uid);
      await const DbSyncLedger().forget(uid);
      await const DbPhotoLedger().forgetAccount(uid);
    }
    state = const AsyncData(null);
    Analytics.track(UsageEvent.accountDeleted());
    return true;
  }

  /// The vault record first, then the items and photos, while the account
  /// still exists to authorise them. With the record gone the rules refuse
  /// new items, so another signed-in phone syncing during the sweep can't put
  /// one back.
  static Future<void> _deleteServerCopies(String uid) async {
    await VaultSetup.deleteServerCopy(uid);
    await ItemSyncNotifier.server.deleteAll(uid);
    try {
      await ItemSyncNotifier.photoServer.deleteAll(uid);
    } on PhotoServerException catch (e) {
      throw AccountError(
        e.failure == PhotoFailure.offline
            ? 'Couldn’t reach Vaulty. Check your connection and try again.'
            : 'Couldn’t delete your backed-up photos. Try again in a moment.',
      );
    }
  }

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
