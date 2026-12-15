import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/vault_keys.dart';
import '../services/vault_setup.dart';

/// The signed-in account, or null. Always null while accounts are turned off.
final accountProvider = AsyncNotifierProvider<AccountNotifier, Account?>(AccountNotifier.new);

class AccountNotifier extends AsyncNotifier<Account?> {
  @override
  Future<Account?> build() async => AccountService.enabled ? AccountService.current() : null;

  /// Null when the person backed out. Otherwise signed in, with the vault
  /// key on this phone, and the recovery key to show if a new vault was made.
  Future<SignedIn?> signIn(SignInMethod method) async {
    final account = await AccountService.signIn(method);
    if (account == null) return null;
    final recovery = await VaultSetup.ensure(account.uid);
    state = AsyncData(account);
    Analytics.track(UsageEvent.signedIn(method));
    return SignedIn(newRecoveryKey: recovery);
  }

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
    if (!await AccountService.deleteAccount()) return false;
    if (uid != null) await VaultSetup.deleted(uid);
    state = const AsyncData(null);
    Analytics.track(UsageEvent.accountDeleted());
    return true;
  }

  /// A replacement recovery key, to show once.
  Future<RecoveryKey> newRecoveryKey() async {
    final uid = state.value?.uid;
    if (uid == null) throw StateError('Not signed in');
    return VaultSetup.newRecoveryKey(uid);
  }
}

class SignedIn {
  const SignedIn({this.newRecoveryKey});

  /// Set when this sign-in made a new vault.
  final RecoveryKey? newRecoveryKey;
}
