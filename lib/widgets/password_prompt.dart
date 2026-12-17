import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'common.dart';

/// Asks for the account password, hidden as it's typed. Null when cancelled.
Future<String?> askPassword(
  BuildContext context, {
  required String title,
  String? message,
  String confirm = 'Continue',
  bool destructive = false,
}) => context.isCupertino
    ? showCupertinoDialog<String>(
        context: context,
        builder: (_) => _PasswordPrompt(
          title: title,
          message: message,
          confirm: confirm,
          destructive: destructive,
          cupertino: true,
        ),
      )
    : showDialog<String>(
        context: context,
        builder: (_) => _PasswordPrompt(
          title: title,
          message: message,
          confirm: confirm,
          destructive: destructive,
          cupertino: false,
        ),
      );

class _PasswordPrompt extends StatefulWidget {
  const _PasswordPrompt({
    required this.title,
    required this.message,
    required this.confirm,
    required this.destructive,
    required this.cupertino,
  });

  final String title;
  final String? message;
  final String confirm;
  final bool destructive;
  final bool cupertino;

  @override
  State<_PasswordPrompt> createState() => _PasswordPromptState();
}

class _PasswordPromptState extends State<_PasswordPrompt> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  bool get _valid => _text.text.isNotEmpty;

  void _submit() {
    if (_valid) Navigator.pop(context, _text.text);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.cupertino) {
      return CupertinoAlertDialog(
        title: Text(widget.title),
        content: Column(
          children: [
            if (widget.message != null) ...[Text(widget.message!), const SizedBox(height: 12)],
            CupertinoTextField(
              key: const Key('password-prompt-field'),
              controller: _text,
              autofocus: true,
              obscureText: true,
              placeholder: 'Password',
              autofillHints: const [AutofillHints.password],
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          CupertinoDialogAction(
            isDefaultAction: !widget.destructive,
            isDestructiveAction: widget.destructive,
            onPressed: _valid ? _submit : null,
            child: Text(widget.confirm),
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.message != null) ...[Text(widget.message!), const SizedBox(height: 12)],
          TextField(
            key: const Key('password-prompt-field'),
            controller: _text,
            autofocus: true,
            obscureText: true,
            autofillHints: const [AutofillHints.password],
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(labelText: 'Password'),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      actions: [
        Row(
          children: [
            Expanded(
              child: VButton(
                label: 'Cancel',
                kind: ButtonStyleKind.outline,
                height: 48,
                onPressed: () => Navigator.pop(context),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: VButton(
                label: widget.confirm,
                kind: widget.destructive ? ButtonStyleKind.danger : ButtonStyleKind.ink,
                height: 48,
                onPressed: _valid ? _submit : null,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
