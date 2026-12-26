import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/billing.dart';
import '../services/vault_keys.dart';
import '../state/account_state.dart';
import '../state/conflict_state.dart';
import '../state/sync_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/change_password_sheet.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';
import '../widgets/password_prompt.dart';
import 'approve_devices_screen.dart';
import 'invite_screen.dart';
import 'memory_detail_screen.dart';
import 'plan_screen.dart';
import 'recovery_key_screen.dart';
import 'web_sessions_screen.dart';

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
    final page = ModalRoute.of(context);
    setState(() => _busy = true);
    try {
      if (await job()) {
        // Another phone approving this one closes this page, and may do so
        // meanwhile. Going back once more would close the app's first page.
        if (page?.isCurrent ?? false) nav.pop();
        toast(done, icon: G.check);
      }
    } on AccountError catch (e) {
      toast(e.message, icon: G.warning);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    final uid = ref.read(accountProvider).value?.uid;
    // Without a keychain copy, signing out forgets the only key on this phone,
    // so getting back in takes the recovery key or another phone.
    final keychainCopy = uid != null && await VaultKeyStore.hasKeychainCopy(uid);
    if (!mounted) return;
    final ok = await confirmDialog(
      context,
      title: 'Sign out?',
      message: keychainCopy
          ? 'Your vault stays in your account and comes back when you sign in again. '
                'Signing out erases it from this phone.'
          : 'Your vault stays in your account, but signing out erases it from this phone. '
                'To open it here again you’ll need your recovery key or another phone that has it.',
      confirm: 'Sign out',
    );
    if (!ok || !mounted) return;
    await _run(
      () => ref.read(accountProvider.notifier).signOut(eraseUnsynced: _eraseUnsynced),
      'Signed out. Your vault is erased from this phone',
    );
  }

  /// Asked when the last sync before signing out left changes behind.
  Future<bool> _eraseUnsynced(int unsynced) async {
    if (!mounted) return false;
    return confirmDialog(
      context,
      title: switch (unsynced) {
        0 => 'Couldn’t check your sync',
        1 => '1 change hasn’t synced',
        _ => '$unsynced changes haven’t synced',
      },
      message:
          'Signing out erases this phone’s vault, so anything not in your account yet is lost. '
          'Connect to the internet and sync first, or sign out anyway.',
      confirm: 'Sign out anyway',
      destructive: true,
    );
  }

  Future<void> _newRecoveryKey() async {
    final ok = await confirmDialog(
      context,
      title: 'Make a new recovery key?',
      message: 'Your old recovery key stops working. You’ll see the new one once, so have somewhere ready to save it.',
      confirm: 'Make new key',
    );
    if (!ok || !mounted) return;
    final uid = ref.read(accountProvider).value?.uid;
    if (uid == null) return;
    final nav = Navigator.of(context);
    final toast = toaster(context);
    final notifier = ref.read(accountProvider.notifier);
    final RecoveryKey recovery;
    try {
      recovery = await notifier.newRecoveryKey();
    } on AccountError catch (e) {
      toast(e.message, icon: G.warning);
      return;
    }
    final keychainCopy = await VaultKeyStore.hasKeychainCopy(uid);
    if (!mounted) return;
    await nav.push(
      screenRoute<bool>(
        AppScreen.recoveryKey,
        (_) => RecoveryKeyScreen(
          recovery: recovery,
          keychainCopy: keychainCopy,
          onSaved: () => notifier.recoveryKeySaved(uid),
        ),
        fullscreenDialog: true,
      ),
    );
  }

  /// Every item is sealed on this phone before it goes, photos and PDFs too.
  static String _syncLine(SyncStatus sync) {
    if (sync.running) return 'Syncing…';
    if (sync.error != null) return sync.error!;
    if (sync.photoNote != null) return sync.photoNote!;
    if (sync.live) return 'Up to date. Changes reach your other phones on their own';
    if (sync.lastSynced != null) return 'Up to date. Items, photos and PDFs are encrypted before they leave this phone';
    return 'Items, photos and PDFs are encrypted before they leave this phone';
  }

  /// Conflict copies to look at, oldest first.
  static List<String> _conflicts(WidgetRef ref) {
    final marks = ref.watch(conflictsProvider).value ?? const {};
    return (marks.entries.toList()..sort((a, b) => a.value.madeAt.compareTo(b.value.madeAt)))
        .map((e) => e.key)
        .toList();
  }

  static String _conflictLine(int n) => n == 1
      ? 'Two phones changed one item at once. Pick a version'
      : 'Two phones changed $n items at once. Pick versions';

  Future<void> _syncNow() async {
    final toast = toaster(context);
    final result = await ref.read(itemSyncProvider.notifier).now();
    if (!mounted) return;
    final error = ref.read(itemSyncProvider).error;
    if (error != null) {
      toast(error, icon: G.warning);
    } else if (result == null) {
      toast('Unlock your vault on this phone first', icon: G.warning);
    } else {
      toast('Synced', icon: G.check);
    }
  }

  Future<void> _delete(Account account) async {
    // Only the store can stop charging, and only for the person who pays.
    final storage = ref.read(storageProvider).value;
    final plan = storage?.plan;
    final String charging;
    if (plan != null && plan.active && plan.renews != false) {
      charging = 'It doesn’t cancel ${Plan.name}: do that in ${plan.store.label}, or it keeps charging you. ';
    } else if (storage == null && Billing.enabled) {
      // The server hasn't said yet, or couldn't be asked.
      charging =
          'If you pay for ${Plan.name}, this doesn’t cancel it: do that in ${StoreKind.google.label} or '
          '${StoreKind.apple.label}, or it keeps charging you. ';
    } else {
      charging = '';
    }
    final confirmWith = account.method == SignInMethod.email ? 'your password' : account.method.label;
    // Asked before the sign-in check, which may open a password prompt or
    // Apple's or Google's own sheet.
    final confirmed = await confirmCannotUndo(
      context,
      title: 'Delete your account?',
      message:
          'This deletes your Vaulty account and everything in it, and erases your vault from this phone. '
          'This can’t be undone. ${charging}You’ll confirm with $confirmWith next.',
      confirm: 'Delete account',
    );
    if (!confirmed || !mounted) return;
    await _run(
      () => ref
          .read(accountProvider.notifier)
          .delete(
            // The screen may have closed while the delete was getting ready.
            password: () async => !mounted
                ? null
                : askPassword(
                    context,
                    title: 'Enter your password',
                    message: 'Confirm it’s you to delete ${account.display}.',
                    confirm: 'Delete',
                    destructive: true,
                  ),
          ),
      'Account deleted. Your vault is erased from this phone',
    );
  }

  /// Back to the page that asks for approval, which is under this one.
  void _unlock() {
    ref.read(readOnlyProvider.notifier).set(false);
    Navigator.of(context).popUntil((route) => route.isFirst);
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
      // Approving a phone, opening the website and a new recovery key all
      // need the vault key, so they wait until this phone has unlocked it.
      body: _body(account, unlocked: ref.watch(vaultUnlockedProvider).value),
    );
  }

  Widget _body(Account? account, {required bool? unlocked}) {
    return ListView(
      padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
      children: [
        Text('Account', style: context.type.display),
        const SizedBox(height: 8),
        if (account != null) ...[
          Text(account.display, style: context.type.item),
          const SizedBox(height: 4),
          Text('Signed in with ${account.method.label}', style: context.type.bodySoft),
          const SizedBox(height: 28),
          if (unlocked == false)
            Padding(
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
            ),
          const _StorageCard(),
          const SizedBox(height: 16),
          const _RoomRows(),
          const SizedBox(height: 16),
          ListGroup(
            children: [
              ListRow(
                title: 'Sync now',
                subtitle: _syncLine(ref.watch(itemSyncProvider)),
                glyph: G.lock,
                chevron: false,
                onTap: _busy || ref.watch(itemSyncProvider).running ? null : _syncNow,
              ),
              if (_conflicts(ref).isNotEmpty)
                ListRow(
                  title: 'Conflict copies',
                  subtitle: _conflictLine(_conflicts(ref).length),
                  glyph: G.warning,
                  onTap: () {
                    // Fixed now: the list empties once the copy is resolved,
                    // and a route can be rebuilt after that.
                    final id = _conflicts(ref).first;
                    Navigator.of(
                      context,
                    ).push(screenRoute<void>(AppScreen.item, (_) => MemoryDetailScreen(memoryId: id)));
                  },
                ),
              if (unlocked != false)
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
              if (unlocked != false)
                ListRow(
                  title: 'Open on a computer',
                  subtitle: 'Scan the code on Vaulty’s website to use your vault there',
                  glyph: G.scan,
                  onTap: _busy
                      ? null
                      : () => Navigator.of(
                          context,
                        ).push(screenRoute<void>(AppScreen.webSessions, (_) => const WebSessionsScreen())),
                ),
              if (unlocked != false)
                ListRow(
                  title: 'New recovery key',
                  subtitle: 'If you’ve lost the one you saved',
                  glyph: G.key,
                  onTap: _busy ? null : _newRecoveryKey,
                ),
              // Only an email account has a password of Vaulty's own. It never
              // opens the vault, so it doesn't wait for this phone to unlock.
              if (account.method == SignInMethod.email)
                ListRow(
                  title: 'Change password',
                  subtitle: 'Your vault stays on this phone',
                  glyph: G.shield,
                  onTap: _busy ? null : () => showChangePasswordSheet(context),
                ),
              ListRow(title: 'Sign out', glyph: G.arrowRight, chevron: false, onTap: _busy ? null : _signOut),
              ListRow(
                title: 'Delete account',
                subtitle: 'Deletes your account and everything in it',
                glyph: G.trash,
                danger: true,
                chevron: false,
                onTap: _busy ? null : () => _delete(account),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// How full photo and PDF storage is, as a percentage only.
class _StorageCard extends ConsumerWidget {
  const _StorageCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final use = ref.watch(storageProvider).value;
    if (use == null) return const SizedBox.shrink();
    final used = storageUsed(use);
    final c = context.vc;
    final label = storageLabel(used);
    final color = used >= 1 ? c.danger : (used >= .8 ? c.warn : c.ink);
    return Semantics(
      container: true,
      label: 'Storage, $label',
      child: ExcludeSemantics(
        child: VCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('Storage', style: context.type.item.copyWith(fontWeight: FontWeight.w500)),
                  ),
                  Text(label, style: context.type.caption.copyWith(color: used >= .8 ? color : null)),
                ],
              ),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: used.clamp(0, 1).toDouble(),
                  minHeight: 6,
                  backgroundColor: c.line,
                  color: color,
                ),
              ),
              if (used >= .8) ...[
                const SizedBox(height: 10),
                Text(
                  used >= 1
                      ? Billing.enabled && use.planQuota == null
                            ? 'New photos and PDFs stay on this phone until you remove some or get more room.'
                            : 'New photos and PDFs stay on this phone until you remove some.'
                      : use.doubled || use.planQuota != null
                      ? 'Storage is almost full. Removing photos and PDFs you no longer need frees space.'
                      : 'Storage is almost full. Invite a friend to double it, or remove photos and PDFs you no longer need.',
                  style: context.type.caption,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The ways to more room: inviting a friend, and the paid plan, or the one the
/// account has.
class _RoomRows extends ConsumerWidget {
  const _RoomRows();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final use = ref.watch(storageProvider).value;
    final plan = use?.plan;
    final active = plan != null && plan.active;
    void open(AppScreen screen, Widget page) => Navigator.of(context).push(screenRoute<void>(screen, (_) => page));
    return ListGroup(
      children: [
        ListRow(
          title: 'Invite a friend',
          subtitle: inviteLine(use),
          glyph: G.people,
          onTap: () => open(AppScreen.invite, const InviteScreen()),
        ),
        if (Billing.enabled)
          ListRow(
            title: active ? Plan.name : 'Get more room',
            subtitle: active ? planLine(plan) : '${Plan.storage} for photos and documents with ${Plan.name}',
            glyph: G.sparkle,
            onTap: () => open(AppScreen.plan, const PlanScreen()),
          ),
      ],
    );
  }
}
