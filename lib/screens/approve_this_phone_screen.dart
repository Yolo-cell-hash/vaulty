import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
import 'enter_recovery_key_screen.dart';

/// On a new phone: asks a phone that already has the vault to approve this
/// one, showing the code to compare. The recovery key is the fallback.
class ApproveThisPhoneScreen extends ConsumerStatefulWidget {
  const ApproveThisPhoneScreen({super.key});

  @override
  ConsumerState<ApproveThisPhoneScreen> createState() => _ApproveThisPhoneScreenState();
}

class _ApproveThisPhoneScreenState extends ConsumerState<ApproveThisPhoneScreen> {
  PendingApproval? _pending;
  String? _problem;
  bool _done = false;

  @override
  void initState() {
    super.initState();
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
      nav.pop(true);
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
    if (mounted) setState(() => _problem = why);
  }

  Future<void> _useRecoveryKey() async {
    final nav = Navigator.of(context);
    final done = await nav.push<bool>(
      screenRoute(AppScreen.enterRecoveryKey, (_) => const EnterRecoveryKeyScreen(), fullscreenDialog: true),
    );
    if (done == true) {
      _done = true;
      await _pending?.cancel().catchError((Object _) {});
      nav.pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final code = _pending?.code;
    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.close, label: 'Not now', onTap: () => Navigator.pop(context, false)),
        largeTitle: 'New phone',
      ),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
        children: [
          Text('Approve this phone', style: context.type.display),
          const SizedBox(height: 8),
          Text(
            'This account already has a vault. On a phone that has it, open Vaulty and go to You, then Account, '
            'then Approve a new phone.',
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
        ],
      ),
    );
  }
}
