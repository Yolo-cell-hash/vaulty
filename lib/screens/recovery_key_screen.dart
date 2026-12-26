import 'package:flutter/material.dart';

import '../services/private_clipboard.dart';
import '../services/vault_keys.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';

/// Shows a new recovery key once, then asks for its last group back before
/// letting the person leave. The app never keeps the key.
class RecoveryKeyScreen extends StatefulWidget {
  const RecoveryKeyScreen({super.key, required this.recovery, this.keychainCopy = false, this.onSaved});

  final RecoveryKey recovery;

  /// Called once the person has typed back the last group.
  final Future<void> Function()? onSaved;

  /// Whether the vault key is also in the phone maker's keychain.
  final bool keychainCopy;

  @override
  State<RecoveryKeyScreen> createState() => _RecoveryKeyScreenState();
}

class _RecoveryKeyScreenState extends State<RecoveryKeyScreen> {
  static String get _keychainNote =>
      ' Your vault key is also kept in your ${VaultKeyStore.keychainCopyName}, '
      'so most of the time you won’t need this.';

  bool _checking = false;
  bool _wrong = false;
  final _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    final toast = toaster(context);
    final mayShow = await PrivateClipboard.copy(widget.recovery.formatted, secret: true);
    toast(
      mayShow ? PrivateClipboard.mayShow : 'Copied. Paste it into your password manager within 2 minutes.',
      icon: G.copy,
    );
  }

  Future<void> _check() async {
    final last = RecoveryKey.parse('${'0' * 28}${_typed.text}');
    final expected = RecoveryKey.parse('${'0' * 28}${widget.recovery.groups.last}');
    if (last != null && last == expected) {
      final nav = Navigator.of(context);
      final toast = toaster(context);
      await widget.onSaved?.call();
      Haptics.success();
      toast('Recovery key saved', icon: G.check);
      nav.pop(true);
    } else {
      setState(() => _wrong = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final groups = widget.recovery.groups;
    return PopScope(
      // No way out until it's been saved: there's no second chance to see it.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_checking) return setState(() => _checking = false);
        showToast(context, 'Save your recovery key first. You won’t see it again.', icon: G.key);
      },
      child: Scaffold(
        appBar: vAppBar(
          context,
          leading: _checking
              ? VIconButton(G.chevronLeft, label: 'Back', onTap: () => setState(() => _checking = false))
              : null,
          // A Close button here would do nothing (#85).
          closable: false,
          largeTitle: 'Recovery key',
        ),
        body: ListView(
          padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
          children: [
            Text(_checking ? 'Check you saved it' : 'Save your recovery key', style: context.type.display),
            const SizedBox(height: 8),
            Text(
              _checking
                  ? 'Type the last four characters of your recovery key.'
                  : 'If you lose this phone, this key gets your vault back. Only you have it: we can’t see it '
                        'or reset it.${widget.keychainCopy ? _keychainNote : ''}',
              style: context.type.bodySoft,
            ),
            const SizedBox(height: 24),
            if (!_checking) ...[
              VCard(
                padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
                child: Semantics(
                  label: 'Recovery key: ${groups.map((g) => g.split('').join(' ')).join(', ')}',
                  excludeSemantics: true,
                  child: Column(
                    children: [
                      for (var row = 0; row < 4; row++)
                        Padding(
                          padding: EdgeInsets.only(bottom: row < 3 ? 12 : 0),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              Text(groups[row * 2], style: context.type.mono(24)),
                              Text(groups[row * 2 + 1], style: context.type.mono(24)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Write it down, or keep it in a password manager. Not in a photo or a note on this phone.',
                style: context.type.caption,
              ),
              const SizedBox(height: 24),
              VButton(label: 'Copy', icon: G.copy, kind: ButtonStyleKind.outline, onPressed: _copy),
              const SizedBox(height: 10),
              VButton(label: 'I’ve saved it', onPressed: () => setState(() => _checking = true)),
            ] else ...[
              TextField(
                controller: _typed,
                autofocus: true,
                textCapitalization: TextCapitalization.characters,
                autocorrect: false,
                enableSuggestions: false,
                maxLength: 4,
                style: context.type.mono(24),
                decoration: InputDecoration(
                  hintText: 'Last four',
                  errorText: _wrong ? 'That’s not it. Check the last group.' : null,
                  counterText: '',
                ),
                onChanged: (_) => _wrong ? setState(() => _wrong = false) : null,
                onSubmitted: (_) => _check(),
              ),
              const SizedBox(height: 24),
              VButton(label: 'Check', onPressed: _check),
            ],
          ],
        ),
      ),
    );
  }
}
