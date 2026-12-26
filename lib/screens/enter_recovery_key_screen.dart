import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/vault_keys.dart';
import '../state/account_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';

/// On a phone that can't open the account's vault yet: type the recovery key.
class EnterRecoveryKeyScreen extends ConsumerStatefulWidget {
  const EnterRecoveryKeyScreen({super.key});

  @override
  ConsumerState<EnterRecoveryKeyScreen> createState() => _EnterRecoveryKeyScreenState();
}

class _EnterRecoveryKeyScreenState extends ConsumerState<EnterRecoveryKeyScreen> {
  final _typed = TextEditingController();
  String? _problem;
  bool _busy = false;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    final key = RecoveryKey.parse(_typed.text);
    if (key == null) {
      setState(() => _problem = 'A recovery key is 32 letters and numbers, in eight groups of four.');
      return;
    }
    final nav = Navigator.of(context);
    final page = ModalRoute.of(context);
    final toast = toaster(context);
    setState(() => _busy = true);
    String? problem;
    try {
      await ref.read(accountProvider.notifier).restore(key);
      // The sign-in ending, or another phone's approval, may have closed this
      // page meanwhile. What's there now says how things stand.
      if (page?.isActive ?? false) {
        Haptics.success();
        closePage(nav, page, true);
        toast('Vault unlocked', icon: G.unlock);
      }
    } on SealError {
      problem = 'That key doesn’t open this vault. Check each group.';
    } on AccountError catch (e) {
      problem = e.message;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _problem = problem;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.close, label: 'Not now', onTap: () => Navigator.pop(context, false)),
        largeTitle: 'Recovery key',
      ),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
        children: [
          Text('Unlock your vault', style: context.type.display),
          const SizedBox(height: 8),
          Text(
            'This account already has a vault. Type the recovery key you saved when you made it.',
            style: context.type.bodySoft,
          ),
          const SizedBox(height: 24),
          TextField(
            controller: _typed,
            autofocus: true,
            minLines: 2,
            maxLines: 3,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            enableSuggestions: false,
            style: context.type.mono(20),
            decoration: InputDecoration(hintText: 'XXXX-XXXX-XXXX-XXXX-…', errorText: _problem, errorMaxLines: 3),
            onChanged: (_) => _problem != null ? setState(() => _problem = null) : null,
          ),
          const SizedBox(height: 24),
          VButton(label: 'Unlock', busy: _busy, onPressed: _busy ? null : _unlock),
          const SizedBox(height: 20),
          Text(
            'Lost it? On a phone that still opens your vault, go to You, then Account, then New recovery key.',
            style: context.type.caption,
          ),
        ],
      ),
    );
  }
}
