import 'package:flutter/material.dart';

import '../services/invites.dart';
import '../theme/app_theme.dart';
import 'adaptive.dart';
import 'common.dart';

/// Asks for a friend's code, typed or pasted with the message around it. The
/// code, or null when closed.
Future<String?> askInviteCode(BuildContext context) =>
    showVSheet<String>(context, (_) => const _InviteCodeSheet(), isScrollControlled: true);

class _InviteCodeSheet extends StatefulWidget {
  const _InviteCodeSheet();

  @override
  State<_InviteCodeSheet> createState() => _InviteCodeSheetState();
}

class _InviteCodeSheetState extends State<_InviteCodeSheet> {
  final _text = TextEditingController();
  bool _wrong = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final code = Invite.tidy(_text.text);
    if (code == null) return setState(() => _wrong = true);
    Navigator.pop(context, code);
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(Space.page, 0, Space.page, MediaQuery.viewInsetsOf(context).bottom + 16),
    child: SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Your friend’s code', style: context.type.headline.copyWith(fontSize: 26)),
          const SizedBox(height: 16),
          TextField(
            controller: _text,
            autofocus: true,
            style: context.type.body,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              hintText: 'BCDF-2345',
              errorText: _wrong ? 'A code is 8 letters and numbers, like BCDF-2345' : null,
              errorMaxLines: 3,
            ),
            onChanged: (_) {
              if (_wrong) setState(() => _wrong = false);
            },
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: 16),
          VButton(label: 'Use this code', onPressed: _submit),
        ],
      ),
    ),
  );
}
