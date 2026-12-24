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
  /// Accounts whose saved code is on its way to the server.
  final _entering = <String>{};

  @override
  InviteRefusal? build() {
    final uid = AccountService.enabled ? ref.watch(accountProvider.select((a) => a.value?.uid)) : null;
    if (uid != null) Future(enterSaved);
    return null;
  }

  /// Who's signed in now. An answer for an account that has since signed out
  /// says nothing about this one.
  String? get _uid => ref.mounted ? ref.read(accountProvider).value?.uid : null;

  /// Keeps [code] until there's an account to enter it for.
  Future<void> save(String code) =>
      ref.read(settingsProvider.notifier).change((s) => s.copyWith(inviteCode: code, inviteFor: ''));

  /// Enters the code typed before signing up. Kept for the next launch, or the
  /// next look at the invite screen, when the server can't be reached.
  Future<void> enterSaved() async {
    final uid = _uid;
    if (uid == null) return;
    final settings = ref.read(settingsProvider);
    final code = settings.inviteCode;
    if (code.isEmpty || (settings.inviteFor.isNotEmpty && settings.inviteFor != uid)) return;
    if (!_entering.add(uid)) return;
    InviteRefusal? refused;
    try {
      // This account's from here on, whoever signs in next.
      if (settings.inviteFor != uid) {
        await ref.read(settingsProvider.notifier).change((s) => s.copyWith(inviteFor: uid));
      }
      await enter(code);
    } on InviteRefused catch (e) {
      if (e.reason == InviteRefusal.unreachable) return;
      refused = e.reason;
    } finally {
      _entering.remove(uid);
    }
    if (_uid != uid) return;
    if (refused != null) state = refused;
    await ref
        .read(settingsProvider.notifier)
        .change((s) => s.inviteCode == code ? s.copyWith(inviteCode: '', inviteFor: '') : s);
  }

  /// Enters a friend's code for the signed-in account. Throws [InviteRefused].
  Future<InviteUse> enter(String code) async {
    final uid = _uid;
    final use = await Invite.server.use(code);
    Analytics.track(UsageEvent.inviteEntered());
    if (uid != null && _uid == uid) state = null;
    return use;
  }
}
