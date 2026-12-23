import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/invites.dart';
import '../services/settings.dart';
import 'account_state.dart';

/// Enters a friend's code, including one typed before signing up. Holds why
/// that one didn't work, for the invite screen to say; null otherwise. Where
/// the invitation stands is on storageProvider. The app keeps it alive.
final inviteProvider = NotifierProvider<InviteNotifier, InviteRefusal?>(InviteNotifier.new);

class InviteNotifier extends Notifier<InviteRefusal?> {
  bool _entering = false;

  @override
  InviteRefusal? build() {
    final uid = AccountService.enabled ? ref.watch(accountProvider.select((a) => a.value?.uid)) : null;
    if (uid != null) Future(enterSaved);
    return null;
  }

  /// Keeps [code] until there's an account to enter it for.
  Future<void> save(String code) => ref.read(settingsProvider.notifier).change((s) => s.copyWith(inviteCode: code));

  /// Enters the code typed before signing up. Kept for the next launch, or the
  /// next look at the invite screen, when the server can't be reached.
  Future<void> enterSaved() async {
    if (!ref.mounted || _entering) return;
    final code = ref.read(settingsProvider).inviteCode;
    if (code.isEmpty || ref.read(accountProvider).value == null) return;
    _entering = true;
    try {
      await enter(code);
    } on InviteRefused catch (e) {
      if (e.reason == InviteRefusal.unreachable) return;
      if (ref.mounted) state = e.reason;
    } finally {
      _entering = false;
    }
    if (ref.mounted) await save('');
  }

  /// Enters a friend's code for the signed-in account. Throws [InviteRefused].
  Future<InviteUse> enter(String code) async {
    final use = await Invite.server.use(code);
    Analytics.track(UsageEvent.inviteEntered());
    if (ref.mounted) state = null;
    return use;
  }
}
