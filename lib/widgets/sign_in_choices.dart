import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/email_sign_in_screen.dart';
import '../screens/recovery_key_screen.dart';
import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/vault_keys.dart';
import '../services/vault_setup.dart';
import '../state/account_state.dart';
import '../theme/app_theme.dart';
import 'brand_sign_in_buttons.dart';
import 'common.dart';
import 'glyphs.dart';

/// How a sign-in went, for the screen that offered it.
enum SignInOutcome {
  /// Signed in, with a new vault. Its recovery key has been shown.
  newVault,

  /// Signed in to an account that already has a vault, and it opened here.
  opened,

  /// Signed in to an account that already has a vault, which this phone can't
  /// open yet. The app stays on the page that asks for approval (RootGate).
  needsApproval,

  /// The person backed out.
  cancelled,

  /// It didn't work, and the person was told why.
  failed,

  /// No connection: it can't work until there is one.
  offline,
}

/// Signs in with [method]. For a new vault, the recovery key to save comes
/// next. Problems are shown as toasts.
///
/// [newAccount] says who is most likely asking: someone without an account
/// yet, so email opens on making one (signing in is a tap away there).
///
/// The screen that called this may be gone by the time it returns (the app
/// swaps it for the home screen once signed in), so everything it needs is
/// read up front and the follow-ups go on the root navigator.
Future<SignInOutcome> signInWith(
  BuildContext context,
  WidgetRef ref,
  SignInMethod method, {
  bool newAccount = false,
}) async {
  final toast = toaster(context);
  final nav = Navigator.of(context, rootNavigator: true);
  final notifier = ref.read(accountProvider.notifier);
  try {
    if (method == SignInMethod.email) {
      // Sign in, sign up, confirm the email or reset the password there;
      // true once signed in with a confirmed email.
      final emailDone = await nav.push<bool>(
        screenRoute(
          AppScreen.emailSignIn,
          (_) => EmailSignInScreen(start: newAccount ? EmailStep.create : EmailStep.signIn),
          fullscreenDialog: true,
        ),
      );
      if (emailDone != true) return SignInOutcome.cancelled;
    }
    final done = await notifier.signIn(method, eraseOther: () => _askToErase(nav.context));
    if (done == null) return SignInOutcome.cancelled;
    switch (done.vault) {
      case VaultCreated(:final recovery):
        final keychainCopy = await VaultKeyStore.hasKeychainCopy(done.account.uid);
        await nav.push(
          screenRoute<bool>(
            AppScreen.recoveryKey,
            (_) => RecoveryKeyScreen(
              recovery: recovery,
              keychainCopy: keychainCopy,
              onSaved: () => notifier.recoveryKeySaved(done.account.uid),
            ),
            fullscreenDialog: true,
          ),
        );
        return SignInOutcome.newVault;
      case VaultNeedsRecoveryKey():
        return SignInOutcome.needsApproval;
      case VaultReady():
        return SignInOutcome.opened;
    }
  } on OtherAccountsVault catch (e) {
    toast(e.message, icon: G.warning);
    return SignInOutcome.failed;
  } on AccountError catch (e) {
    toast(e.message, icon: G.warning);
    return e.offline ? SignInOutcome.offline : SignInOutcome.failed;
  } catch (e) {
    debugPrint('sign-in failed: $e');
    toast('Sign-in didn’t work. Try again in a moment.', icon: G.warning);
    return SignInOutcome.failed;
  }
}

Future<bool> _askToErase(BuildContext context) => confirmDialog(
  context,
  title: 'Erase this phone’s vault?',
  message:
      'This phone holds another account’s vault. To sign in with a different account, it’s erased from this phone. '
      'Anything that account hasn’t synced is lost. If that account was deleted, this may be the only copy left, and '
      'nobody can get it back.',
  confirm: 'Erase and sign in',
  destructive: true,
);

/// Apple, Google and email, in the brands' own styles where they ask for one.
class SignInChoices extends StatelessWidget {
  const SignInChoices({super.key, required this.busy, required this.onPick});

  /// The sign-in under way, if any. Every choice waits meanwhile.
  final SignInMethod? busy;
  final ValueChanged<SignInMethod> onPick;

  @override
  Widget build(BuildContext context) {
    final waiting = busy != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (AccountService.appleAvailable) ...[
          AppleSignInButton(
            busy: busy == SignInMethod.apple,
            onPressed: waiting ? null : () => onPick(SignInMethod.apple),
          ),
          const SizedBox(height: 10),
        ],
        if (AccountService.googleAvailable) ...[
          GoogleSignInButton(
            busy: busy == SignInMethod.google,
            onPressed: waiting ? null : () => onPick(SignInMethod.google),
          ),
          const SizedBox(height: 10),
        ],
        if (AccountService.emailAvailable)
          VButton(
            label: 'Continue with email',
            kind: ButtonStyleKind.outline,
            busy: busy == SignInMethod.email,
            onPressed: waiting ? null : () => onPick(SignInMethod.email),
          ),
      ],
    );
  }
}

/// One line on what the account is for, under the sign-in choices.
class AccountPromise extends StatelessWidget {
  const AccountPromise({super.key});

  @override
  Widget build(BuildContext context) => Text(
    'Your account holds an encrypted copy of your vault. It’s locked on this phone first, so we can’t read it.',
    style: context.type.caption,
    textAlign: TextAlign.center,
  );
}
