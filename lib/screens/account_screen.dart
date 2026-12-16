import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/vault_keys.dart';
import '../state/account_state.dart';
import '../state/sync_state.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';
import 'approve_devices_screen.dart';
import 'approve_this_phone_screen.dart';
import 'devices_screen.dart';
import 'recovery_key_screen.dart';

/// Who is signed in, with signing out and deleting the account.
class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key});

  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen> {
  bool _busy = false;

  Future<void> _run(Future<bool> Function() job, String done) async {
    final toast = toaster(context);
    final nav = Navigator.of(context);
    setState(() => _busy = true);
    try {
      if (await job()) {
        nav.pop();
        toast(done, icon: G.check);
      }
    } on AccountError catch (e) {
      toast(e.message, icon: G.warning);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    final ok = await confirmDialog(
      context,
      title: 'Sign out?',
      message: 'Everything stays on this phone. Sign in again any time.',
      confirm: 'Sign out',
    );
    if (!ok || !mounted) return;
    await _run(() async {
      await ref.read(accountProvider.notifier).signOut();
      return true;
    }, 'Signed out');
  }

  Future<void> _newRecoveryKey() async {
    final ok = await confirmDialog(
      context,
      title: 'Make a new recovery key?',
      message: 'Your old recovery key stops working. You’ll see the new one once, so have somewhere ready to save it.',
      confirm: 'Make new key',
    );
    if (!ok || !mounted) return;
    final nav = Navigator.of(context);
    final toast = toaster(context);
    final RecoveryKey recovery;
    try {
      recovery = await ref.read(accountProvider.notifier).newRecoveryKey();
    } on AccountError catch (e) {
      toast(e.message, icon: G.warning);
      return;
    }
    await nav.push(
      screenRoute<bool>(
        AppScreen.recoveryKey,
        (_) => RecoveryKeyScreen(
          recovery: recovery,
          keychainCopy: VaultKeyStore.keychainCopyAvailable,
          onSaved: ref.read(accountProvider.notifier).recoveryKeySaved,
        ),
        fullscreenDialog: true,
      ),
    );
  }

  /// Every item is sealed on this phone before it goes; photos stay here.
  static String _backupLine(SyncStatus sync) {
    if (sync.running) return 'Backing up…';
    if (sync.error != null) return sync.error!;
    if (sync.lastSynced != null) return 'Up to date. Items are encrypted before they leave this phone';
    return 'Items are encrypted before they leave this phone';
  }

  Future<void> _backUp() async {
    final toast = toaster(context);
    final result = await ref.read(itemSyncProvider.notifier).now();
    if (!mounted) return;
    final error = ref.read(itemSyncProvider).error;
    if (error != null) {
      toast(error, icon: G.warning);
    } else if (result == null) {
      toast('Unlock your vault on this phone first', icon: G.warning);
    } else {
      toast('Backed up', icon: G.check);
    }
  }

  Future<void> _delete(Account account) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete your account?',
      message:
          'This deletes your Vaulty account and its encrypted backup. Items on this phone stay. '
          'You’ll confirm with ${account.method.label} first.',
      confirm: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await _run(() => ref.read(accountProvider.notifier).delete(), 'Account deleted');
  }

  /// This phone holds the vault key but iCloud Keychain doesn't: a removal
  /// turned it off (KEYS.md, "Removing a phone").
  static Future<bool> _keychainCopyMissing(String uid) async =>
      await VaultKeyStore.deviceKey(uid) != null && await VaultKeyStore.keychainKey(uid) == null;

  Future<void> _restoreKeychainCopy() async {
    final ok = await confirmDialog(
      context,
      title: 'Turn on restore from iCloud Keychain?',
      message:
          'Your vault key goes back into iCloud Keychain, where every device on your Apple account can read it. '
          'Only turn this on once the phone you removed is off your Apple account.',
      confirm: 'Turn on',
    );
    if (!ok || !mounted) return;
    final toast = toaster(context);
    await ref.read(accountProvider.notifier).restoreKeychainCopy();
    if (!mounted) return;
    setState(() {});
    toast('Restore from iCloud Keychain is on', icon: G.check);
  }

  Future<void> _unlock() async {
    final done = await Navigator.of(context).push<bool>(
      screenRoute(AppScreen.approveThisPhone, (_) => const ApproveThisPhoneScreen(), fullscreenDialog: true),
    );
    if (done == true && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountProvider).value;
    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        largeTitle: 'Account',
      ),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
        children: [
          Text('Account', style: context.type.display),
          const SizedBox(height: 8),
          if (account != null) ...[
            Text(account.display, style: context.type.item),
            const SizedBox(height: 4),
            Text('Signed in with ${account.method.label}', style: context.type.bodySoft),
            const SizedBox(height: 28),
            FutureBuilder<bool>(
              future: VaultKeyStore.deviceKey(account.uid).then((k) => k != null),
              builder: (context, unlocked) => unlocked.data == false
                  ? Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: ListGroup(
                        children: [
                          ListRow(
                            title: 'Unlock your vault',
                            subtitle: 'Approve it from another phone, or use your recovery key',
                            glyph: G.unlock,
                            onTap: _unlock,
                          ),
                        ],
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            if (VaultKeyStore.keychainCopyAvailable)
              FutureBuilder<bool>(
                future: _keychainCopyMissing(account.uid),
                builder: (context, missing) => missing.data == true
                    ? Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: ListGroup(
                          children: [
                            ListRow(
                              title: 'Turn on restore from iCloud Keychain',
                              subtitle: 'Off since a phone was removed. Turn on once it’s off your Apple account',
                              glyph: G.key,
                              onTap: _busy ? null : _restoreKeychainCopy,
                            ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ListGroup(
              children: [
                ListRow(
                  title: 'Back up now',
                  subtitle: _backupLine(ref.watch(itemSyncProvider)),
                  glyph: G.lock,
                  chevron: false,
                  onTap: _busy || ref.watch(itemSyncProvider).running ? null : _backUp,
                ),
                ListRow(
                  title: 'Approve a new phone',
                  subtitle: 'Let another phone open your vault',
                  glyph: G.phone,
                  onTap: _busy
                      ? null
                      : () => Navigator.of(
                          context,
                        ).push(screenRoute<void>(AppScreen.approveDevices, (_) => const ApproveDevicesScreen())),
                ),
                ListRow(
                  title: 'Your phones',
                  subtitle: 'Where you’re signed in. Remove a lost phone',
                  glyph: G.phone,
                  onTap: _busy
                      ? null
                      : () => Navigator.of(
                          context,
                        ).push(screenRoute<void>(AppScreen.devices, (_) => const DevicesScreen())),
                ),
                ListRow(
                  title: 'New recovery key',
                  subtitle: 'If you’ve lost the one you saved',
                  glyph: G.key,
                  onTap: _busy ? null : _newRecoveryKey,
                ),
                ListRow(title: 'Sign out', glyph: G.arrowRight, chevron: false, onTap: _busy ? null : _signOut),
                ListRow(
                  title: 'Delete account',
                  subtitle: 'Items on this phone stay',
                  glyph: G.trash,
                  danger: true,
                  chevron: false,
                  onTap: _busy ? null : () => _delete(account),
                ),
              ],
            ),
          ] else
            Text('Not signed in.', style: context.type.bodySoft),
        ],
      ),
    );
  }
}
