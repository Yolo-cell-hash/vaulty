import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../state/account_state.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';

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

  Future<void> _delete(Account account) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete your account?',
      message:
          'This deletes your Vaulty account. Items on this phone stay. '
          'You’ll confirm with ${account.method.label} first.',
      confirm: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await _run(() => ref.read(accountProvider.notifier).delete(), 'Account deleted');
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
            ListGroup(
              children: [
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
