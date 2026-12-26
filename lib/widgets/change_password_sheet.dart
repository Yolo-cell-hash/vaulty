import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/email_auth.dart';
import '../theme/app_theme.dart';
import 'adaptive.dart';
import 'common.dart';
import 'glyphs.dart';

/// Changes the password of an account that signs in with email. Only the
/// sign-in changes: this phone stays signed in and keeps its vault.
Future<void> showChangePasswordSheet(BuildContext context) =>
    showVSheet<void>(context, (_) => const ChangePasswordSheet(), isScrollControlled: true);

class ChangePasswordSheet extends ConsumerStatefulWidget {
  const ChangePasswordSheet({super.key});

  @override
  ConsumerState<ChangePasswordSheet> createState() => _ChangePasswordSheetState();
}

class _ChangePasswordSheetState extends ConsumerState<ChangePasswordSheet> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _nextFocus = FocusNode();
  String? _currentProblem;
  String? _nextProblem;
  String? _problem;
  bool _busy = false;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _nextFocus.dispose();
    super.dispose();
  }

  bool _checkFields() {
    final current = _current.text.isEmpty ? 'Enter your current password.' : null;
    var next = checkNewPassword(_next.text);
    if (next == null && _next.text == _current.text) next = 'That’s your current password. Choose a new one.';
    setState(() {
      _currentProblem = current;
      _nextProblem = next;
    });
    return current == null && next == null;
  }

  Future<void> _save() async {
    if (_busy || !_checkFields()) return;
    final auth = ref.read(emailAuthProvider);
    final nav = Navigator.of(context);
    final sheet = ModalRoute.of(context);
    final toast = toaster(context);
    setState(() {
      _busy = true;
      _problem = null;
    });
    String? problem;
    try {
      await auth.changePassword(current: _current.text, next: _next.text);
    } on AccountError catch (e) {
      problem = e.message;
    } catch (e) {
      debugPrint('changing the password failed: $e');
      problem = 'Something went wrong. Try again in a moment.';
    }
    // Not once it's been swiped away, even if it's still sliding off: closing
    // it again would close the page underneath.
    final open = sheet?.isCurrent ?? false;
    if (problem == null) {
      Haptics.success();
      if (mounted) TextInput.finishAutofillContext();
      if (open) nav.pop();
      toast('Password changed');
      return;
    }
    Haptics.error();
    if (mounted && open) {
      setState(() {
        _busy = false;
        _problem = problem;
      });
    } else {
      toast(problem, icon: G.warning);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.page, 0, Space.page, MediaQuery.viewInsetsOf(context).bottom + 16),
      child: SafeArea(
        child: SingleChildScrollView(
          child: AutofillGroup(
            // Closed without changing it: a password manager would otherwise
            // offer to save one that was never used.
            onDisposeAction: AutofillContextAction.cancel,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Change password', style: context.type.headline.copyWith(fontSize: 26)),
                const SizedBox(height: 6),
                Text(
                  'Only your sign-in changes. Your vault stays on this phone, and your recovery key still works. '
                  'Your other phones are signed out within an hour and need the new password.',
                  style: context.type.bodySoft,
                ),
                const SizedBox(height: 20),
                if (_problem != null) ...[
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _problem!,
                      key: const Key('change-password-problem'),
                      style: context.type.bodySoft.copyWith(color: context.vc.danger),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                _PasswordField(
                  key: const Key('current-password-field'),
                  controller: _current,
                  label: 'Current password',
                  hint: AutofillHints.password,
                  problem: _currentProblem,
                  readOnly: _busy,
                  autofocus: true,
                  action: TextInputAction.next,
                  // On its own, Next would stop at the eye button.
                  onEditingComplete: _nextFocus.requestFocus,
                  onChanged: () => _currentProblem != null ? setState(() => _currentProblem = null) : null,
                ),
                const SizedBox(height: 12),
                _PasswordField(
                  key: const Key('new-password-field'),
                  controller: _next,
                  focusNode: _nextFocus,
                  label: 'New password',
                  hint: AutofillHints.newPassword,
                  helper: 'At least $minPasswordLength characters',
                  problem: _nextProblem,
                  readOnly: _busy,
                  action: TextInputAction.done,
                  onChanged: () => _nextProblem != null ? setState(() => _nextProblem = null) : null,
                  onSubmitted: _save,
                ),
                const SizedBox(height: 20),
                VButton(label: 'Change password', busy: _busy, onPressed: _busy ? null : _save),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A password, hidden as it's typed until the eye is tapped.
class _PasswordField extends StatefulWidget {
  const _PasswordField({
    super.key,
    required this.controller,
    required this.label,
    required this.hint,
    required this.problem,
    required this.readOnly,
    required this.action,
    required this.onChanged,
    this.helper,
    this.autofocus = false,
    this.focusNode,
    this.onEditingComplete,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final String hint;
  final String? helper;
  final String? problem;
  final bool readOnly;
  final bool autofocus;
  final TextInputAction action;
  final VoidCallback onChanged;
  final FocusNode? focusNode;
  final VoidCallback? onEditingComplete;
  final VoidCallback? onSubmitted;

  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  bool _show = false;

  @override
  Widget build(BuildContext context) => TextField(
    controller: widget.controller,
    focusNode: widget.focusNode,
    autofocus: widget.autofocus,
    readOnly: widget.readOnly,
    obscureText: !_show,
    textInputAction: widget.action,
    autocorrect: false,
    enableSuggestions: false,
    autofillHints: [widget.hint],
    decoration: InputDecoration(
      labelText: widget.label,
      helperText: widget.helper,
      errorText: widget.problem,
      errorMaxLines: 2,
      suffixIcon: IconButton(
        tooltip: _show ? 'Hide ${widget.label.toLowerCase()}' : 'Show ${widget.label.toLowerCase()}',
        icon: VIcon(_show ? G.eyeOff : G.eye, size: 20, color: context.vc.inkSoft),
        onPressed: () => setState(() => _show = !_show),
      ),
    ),
    onChanged: (_) => widget.onChanged(),
    onEditingComplete: widget.onEditingComplete,
    onSubmitted: widget.onSubmitted == null ? null : (_) => widget.onSubmitted!(),
  );
}
