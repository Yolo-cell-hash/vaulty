import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/email_auth.dart';
import '../services/vault_keys.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';

/// What the email screen is showing.
enum EmailStep { signIn, create, forgot, verify }

/// Email and password: sign in, make an account, confirm the email, or reset
/// a forgotten password. Pops true once signed in with a verified email; the
/// sign-in sheet then sets up the vault as for Apple and Google.
class EmailSignInScreen extends ConsumerStatefulWidget {
  const EmailSignInScreen({super.key, this.start = EmailStep.signIn});

  final EmailStep start;

  @override
  ConsumerState<EmailSignInScreen> createState() => _EmailSignInScreenState();
}

class _EmailSignInScreenState extends ConsumerState<EmailSignInScreen> {
  late EmailStep _step = widget.start;
  final _email = TextEditingController();
  final _password = TextEditingController();
  String? _emailProblem;
  String? _passwordProblem;
  String? _problem;
  String? _note;
  bool _busy = false;
  bool _showPassword = false;
  DateTime? _lastLinkSent;
  String? _lastLinkTo;

  /// How long before another verification email can be asked for.
  static const _resendGap = Duration(seconds: 30);

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  EmailAuth get _auth => ref.read(emailAuthProvider);

  void _go(EmailStep step, {String? note}) => setState(() {
    _step = step;
    _problem = null;
    _emailProblem = null;
    _passwordProblem = null;
    _note = note;
  });

  /// Runs [job] with the screen busy, showing an [AccountError] in place.
  Future<void> _work(Future<void> Function() job) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
      _note = null;
    });
    try {
      await job();
    } on AccountError catch (e) {
      Haptics.error();
      if (mounted) setState(() => _problem = e.message);
    } catch (e) {
      debugPrint('email sign-in failed: $e');
      Haptics.error();
      if (mounted) setState(() => _problem = 'Something went wrong. Try again in a moment.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _checkFields({required bool newPassword}) {
    final emailProblem = checkEmail(_email.text);
    final passwordProblem = newPassword
        ? checkNewPassword(_password.text)
        : (_password.text.isEmpty ? 'Enter your password.' : null);
    setState(() {
      _emailProblem = emailProblem;
      _passwordProblem = passwordProblem;
    });
    return emailProblem == null && passwordProblem == null;
  }

  /// Whether a verification link went to [email] too recently to send another.
  bool _justSent(String email) {
    final last = _lastLinkSent;
    return last != null && _lastLinkTo == email && DateTime.now().difference(last) < _resendGap;
  }

  void _linkSent(String email) {
    _lastLinkSent = DateTime.now();
    _lastLinkTo = email;
  }

  static const _justSentNote = 'We just sent one. It can take a minute to arrive, so check spam too.';

  void _done() {
    TextInput.finishAutofillContext();
    Haptics.success();
    Navigator.pop(context, true);
  }

  Future<void> _signIn() async {
    if (!_checkFields(newPassword: false)) return;
    final email = _email.text.trim();
    await _work(() async {
      final verified = await _auth.signIn(email, _password.text);
      if (!mounted) return;
      if (verified) return _done();
      // Signed in, but the address isn't confirmed: send a fresh link, unless
      // one just went to this address.
      if (_justSent(email)) return _go(EmailStep.verify, note: _justSentNote);
      // Show the confirm step first, so a failed send leaves Send the link
      // again and a signed-out exit within reach.
      _go(EmailStep.verify);
      await _auth.sendVerification();
      _linkSent(email);
    });
  }

  Future<void> _create() async {
    if (!_checkFields(newPassword: true)) return;
    final email = _email.text.trim();
    await _work(() async {
      final sent = await _auth.createAccount(email, _password.text);
      if (sent) _linkSent(email);
      TextInput.finishAutofillContext();
      if (!mounted) return;
      _go(EmailStep.verify);
      // The account exists either way; the link can be sent again from here.
      if (!sent) {
        setState(
          () => _problem = 'Your account is made, but the confirmation email didn’t send. Tap Send the link again.',
        );
      }
    });
  }

  Future<void> _checkVerified() => _work(() async {
    if (await _auth.checkVerified()) {
      if (mounted) _done();
    } else if (mounted) {
      setState(() => _problem = 'Not confirmed yet. Open the link in the email, then try again.');
    }
  });

  Future<void> _resend() async {
    final email = _email.text.trim();
    if (_justSent(email)) {
      setState(() {
        _problem = null;
        _note = _justSentNote;
      });
      return;
    }
    await _work(() async {
      await _auth.sendVerification();
      _linkSent(email);
      if (mounted) setState(() => _note = 'Sent a new link to $email.');
    });
  }

  Future<void> _sendReset() async {
    final problem = checkEmail(_email.text);
    setState(() => _emailProblem = problem);
    if (problem != null) return;
    final email = _email.text.trim();
    await _work(() async {
      await _auth.sendPasswordReset(email);
      if (!mounted) return;
      _password.clear();
      // Firebase doesn't say whether the account exists, and neither do we.
      _go(
        EmailStep.signIn,
        note:
            'If $email has a Vaulty account, a link to reset its password is on its way. '
            'Check spam too, then sign in with the new password.',
      );
    });
  }

  /// Leaving an unconfirmed sign-in signs it out, so nothing half-done stays.
  /// While busy (signing in, or already leaving) it does nothing, so a second
  /// tap can't pop the screen underneath.
  Future<void> _close() async {
    if (_busy) return;
    final nav = Navigator.of(context);
    if (_step == EmailStep.verify) {
      setState(() => _busy = true);
      await _auth.cancel().catchError((_) {});
      if (!mounted) return;
    }
    nav.pop(false);
  }

  Future<void> _useAnotherEmail() async {
    if (_busy) return;
    setState(() => _busy = true);
    await _auth.cancel().catchError((_) {});
    if (!mounted) return;
    _password.clear();
    _busy = false;
    _go(EmailStep.signIn);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // No leaving mid-request: a sign-in that finished after the screen
      // closed would stay signed in with nobody to sign it out.
      canPop: _step != EmailStep.verify && !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        appBar: vAppBar(
          context,
          leading: VIconButton(G.close, label: 'Not now', onTap: _busy ? null : _close),
          largeTitle: _title,
        ),
        body: AutofillGroup(
          child: ListView(
            padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
            children: [
              Text(_title, style: context.type.display),
              const SizedBox(height: 8),
              ...switch (_step) {
                EmailStep.signIn => _signInForm(context),
                EmailStep.create => _createForm(context),
                EmailStep.forgot => _forgotForm(context),
                EmailStep.verify => _verifyStep(context),
              },
            ],
          ),
        ),
      ),
    );
  }

  String get _title => switch (_step) {
    EmailStep.signIn => 'Sign in',
    EmailStep.create => 'Create account',
    EmailStep.forgot => 'Reset password',
    EmailStep.verify => 'Check your email',
  };

  List<Widget> _messages(BuildContext context) => [
    if (_note != null) ...[
      Text(_note!, key: const Key('email-note'), style: context.type.bodySoft),
      const SizedBox(height: 16),
    ],
    if (_problem != null) ...[
      Text(
        _problem!,
        key: const Key('email-problem'),
        style: context.type.bodySoft.copyWith(color: context.vc.danger),
      ),
      const SizedBox(height: 16),
    ],
  ];

  Widget _emailField({bool autofocus = true, TextInputAction action = TextInputAction.next, VoidCallback? submit}) =>
      TextField(
        key: const Key('email-field'),
        controller: _email,
        autofocus: autofocus,
        readOnly: _busy,
        keyboardType: TextInputType.emailAddress,
        textInputAction: action,
        autocorrect: false,
        enableSuggestions: false,
        autofillHints: const [AutofillHints.email, AutofillHints.username],
        decoration: InputDecoration(labelText: 'Email', errorText: _emailProblem, errorMaxLines: 2),
        onChanged: (_) => _emailProblem != null ? setState(() => _emailProblem = null) : null,
        onSubmitted: submit == null ? null : (_) => _busy ? null : submit(),
      );

  Widget _passwordField({required bool isNew, required VoidCallback submit}) => TextField(
    key: const Key('password-field'),
    controller: _password,
    readOnly: _busy,
    obscureText: !_showPassword,
    textInputAction: TextInputAction.done,
    autocorrect: false,
    enableSuggestions: false,
    autofillHints: [isNew ? AutofillHints.newPassword : AutofillHints.password],
    decoration: InputDecoration(
      labelText: 'Password',
      helperText: isNew ? 'At least $minPasswordLength characters' : null,
      errorText: _passwordProblem,
      errorMaxLines: 2,
      suffixIcon: IconButton(
        tooltip: _showPassword ? 'Hide password' : 'Show password',
        icon: VIcon(_showPassword ? G.eyeOff : G.eye, size: 20, color: context.vc.inkSoft),
        onPressed: () => setState(() => _showPassword = !_showPassword),
      ),
    ),
    onChanged: (_) => _passwordProblem != null ? setState(() => _passwordProblem = null) : null,
    onSubmitted: (_) => _busy ? null : submit(),
  );

  List<Widget> _signInForm(BuildContext context) => [
    Text('Use the email and password you made your Vaulty account with.', style: context.type.bodySoft),
    const SizedBox(height: 24),
    ..._messages(context),
    _emailField(),
    const SizedBox(height: 12),
    _passwordField(isNew: false, submit: _signIn),
    Align(
      alignment: Alignment.centerRight,
      child: TextButton(onPressed: _busy ? null : () => _go(EmailStep.forgot), child: const Text('Forgot password?')),
    ),
    const SizedBox(height: 8),
    VButton(label: 'Sign in', busy: _busy, onPressed: _busy ? null : _signIn),
    const SizedBox(height: 10),
    VButton(
      label: 'Create an account',
      kind: ButtonStyleKind.ghost,
      onPressed: _busy ? null : () => _go(EmailStep.create),
    ),
  ];

  List<Widget> _createForm(BuildContext context) => [
    Text(
      'We’ll send a link to confirm your email. Your password signs you in; it never unlocks your vault by itself.',
      style: context.type.bodySoft,
    ),
    const SizedBox(height: 24),
    ..._messages(context),
    _emailField(),
    const SizedBox(height: 12),
    _passwordField(isNew: true, submit: _create),
    const SizedBox(height: 24),
    VButton(label: 'Create account', busy: _busy, onPressed: _busy ? null : _create),
    const SizedBox(height: 10),
    VButton(
      label: 'I already have an account',
      kind: ButtonStyleKind.ghost,
      onPressed: _busy ? null : () => _go(EmailStep.signIn),
    ),
  ];

  List<Widget> _forgotForm(BuildContext context) => [
    Text(
      'Enter your account’s email and we’ll send a link to choose a new password. It resets your sign-in only: '
      'your vault is locked with its own key, which a password never opens.',
      style: context.type.bodySoft,
    ),
    const SizedBox(height: 24),
    ..._messages(context),
    _emailField(action: TextInputAction.done, submit: _sendReset),
    const SizedBox(height: 24),
    VButton(label: 'Send reset link', busy: _busy, onPressed: _busy ? null : _sendReset),
    const SizedBox(height: 10),
    VButton(
      label: 'Back to sign in',
      kind: ButtonStyleKind.ghost,
      onPressed: _busy ? null : () => _go(EmailStep.signIn),
    ),
    const SizedBox(height: 20),
    Text(
      'Once you’re signed in, your vault reopens from your ${VaultKeyStore.keychainCopyName}, another phone that '
      'has it, or your recovery key. Without any of them it can’t be opened, by you or by us.',
      style: context.type.caption,
    ),
  ];

  List<Widget> _verifyStep(BuildContext context) => [
    Text(
      'We sent a link to ${_email.text.trim()}. Open it to confirm your email, then come back here.',
      style: context.type.bodySoft,
    ),
    const SizedBox(height: 24),
    ..._messages(context),
    VButton(label: 'I’ve confirmed my email', busy: _busy, onPressed: _busy ? null : _checkVerified),
    const SizedBox(height: 10),
    VButton(label: 'Send the link again', kind: ButtonStyleKind.outline, onPressed: _busy ? null : _resend),
    const SizedBox(height: 10),
    VButton(label: 'Use a different email', kind: ButtonStyleKind.ghost, onPressed: _busy ? null : _useAnotherEmail),
  ];
}
