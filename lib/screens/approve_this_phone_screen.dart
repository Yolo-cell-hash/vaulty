import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/vault_owner.dart';
import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/vault_keys.dart';
import '../services/vault_setup.dart';
import '../state/account_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';
import 'account_screen.dart';
import 'enter_recovery_key_screen.dart';

/// Signed in, on a phone that can't open the account's vault yet: asks a phone
/// that has it to approve this one, showing the code to compare. The recovery
/// key is the fallback.
///
/// The app stays here until one of them works (RootGate), so there's no way to
/// close it. The ways out are signing out, and looking at items this phone
/// already held, which can't be changed meanwhile.
class ApproveThisPhoneScreen extends ConsumerStatefulWidget {
  const ApproveThisPhoneScreen({super.key});

  @override
  ConsumerState<ApproveThisPhoneScreen> createState() => _ApproveThisPhoneScreenState();
}

class _ApproveThisPhoneScreenState extends ConsumerState<ApproveThisPhoneScreen> {
  PendingApproval? _pending;
  String? _problem;
  bool _done = false;
  bool _holdsItems = false;

  @override
  void initState() {
    super.initState();
    Analytics.show(AppScreen.approveThisPhone);
    unawaited(_lookForItems());
    // _start reads the theme (for its toast), which isn't allowed until
    // initState has finished, so ask once the first frame is in.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _start();
    });
  }

  @override
  void dispose() {
    if (!_done) unawaited(_pending?.cancel().catchError((Object _) {}));
    super.dispose();
  }

  /// Items from before accounts, say. The account's own can't be here yet.
  Future<void> _lookForItems() async {
    try {
      final any = await VaultOwner.holdsItems();
      if (mounted) setState(() => _holdsItems = any);
    } catch (e) {
      debugPrint('looking for items on this phone failed: ${e.runtimeType}');
    }
  }

  Future<void> _start() async {
    setState(() {
      _problem = null;
      _pending = null;
    });
    final nav = Navigator.of(context);
    final toast = toaster(context);
    try {
      final pending = await ref
          .read(accountProvider.notifier)
          .requestApproval(device: Platform.isIOS ? 'An iPhone' : 'An Android phone');
      if (!mounted) return unawaited(pending.cancel());
      setState(() => _pending = pending);
      await pending.approved;
      _done = true;
      Haptics.success();
      // Whatever was opened from here goes too: the vault is under it now.
      nav.popUntil((route) => route.isFirst);
      toast('Vault unlocked', icon: G.unlock);
    } on ApprovalDeclined {
      _fail('That request was declined.');
    } on TimeoutException {
      _fail('No one approved it in time.');
    } on SealError {
      _fail('That approval didn’t match this phone. Try again, and check the codes match before approving.');
    } on AccountError catch (e) {
      _fail(e.message);
    }
  }

  void _fail(String why) {
    if (mounted && !_done) setState(() => _problem = why);
  }

  Future<void> _useRecoveryKey() async {
    final done = await Navigator.of(context).push<bool>(
      screenRoute(AppScreen.enterRecoveryKey, (_) => const EnterRecoveryKeyScreen(), fullscreenDialog: true),
    );
    if (done != true) return;
    _done = true;
    await _pending?.cancel().catchError((Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final code = _pending?.code;
    final email = ref.watch(accountProvider).value?.email ?? '';
    return Scaffold(
      appBar: vAppBar(context, largeTitle: 'New phone', closable: false),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
        children: [
          Text('Approve this phone', style: context.type.display),
          const SizedBox(height: 8),
          Text(
            '${email.isEmpty ? 'Your account' : email} already has a vault. To open it here, open Vaulty on a phone '
            'that has it and go to You, then Account, then Approve a new phone.',
            style: context.type.bodySoft,
          ),
          const SizedBox(height: 24),
          VCard(
            padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
            child: Column(
              children: [
                const Eyebrow('Code'),
                const SizedBox(height: 10),
                if (code != null)
                  Semantics(
                    label: 'Code ${code.replaceAll(' ', '').split('').join(' ')}',
                    excludeSemantics: true,
                    child: Text(code, style: context.type.mono(40)),
                  )
                else if (_problem == null)
                  const Spinner()
                else
                  Text('No code', style: context.type.mono(28)),
                const SizedBox(height: 12),
                Text(
                  _problem ??
                      (code == null ? 'Asking…' : 'Waiting for approval. The other phone should show the same code.'),
                  style: context.type.caption.copyWith(color: _problem != null ? context.vc.danger : null),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          if (_problem != null) ...[VButton(label: 'Try again', onPressed: _start), const SizedBox(height: 10)],
          VButton(label: 'Use my recovery key instead', kind: ButtonStyleKind.outline, onPressed: _useRecoveryKey),
          const SizedBox(height: 4),
          if (_holdsItems)
            VButton(
              label: 'Open this phone’s items read-only',
              kind: ButtonStyleKind.ghost,
              height: 44,
              onPressed: () => ref.read(readOnlyProvider.notifier).set(true),
            ),
          VButton(
            label: 'Sign out or delete account',
            kind: ButtonStyleKind.ghost,
            height: 44,
            onPressed: () =>
                Navigator.of(context).push(screenRoute<void>(AppScreen.account, (_) => const AccountScreen())),
          ),
        ],
      ),
    );
  }
}
