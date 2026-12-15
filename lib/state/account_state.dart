import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';

/// The signed-in account, or null. Always null while accounts are turned off.
final accountProvider = AsyncNotifierProvider<AccountNotifier, Account?>(AccountNotifier.new);

class AccountNotifier extends AsyncNotifier<Account?> {
  @override
  Future<Account?> build() async => AccountService.enabled ? AccountService.current() : null;

  /// True once signed in; false when the person backed out.
  Future<bool> signIn(SignInMethod method) async {
    final account = await AccountService.signIn(method);
    if (account == null) return false;
    state = AsyncData(account);
    Analytics.track(UsageEvent.signedIn(method));
    return true;
  }

  Future<void> signOut() async {
    await AccountService.signOut();
    state = const AsyncData(null);
    Analytics.track(UsageEvent.signedOut());
  }

  /// True once deleted; false when the person backed out.
  Future<bool> delete() async {
    if (!await AccountService.deleteAccount()) return false;
    state = const AsyncData(null);
    Analytics.track(UsageEvent.accountDeleted());
    return true;
  }
}
