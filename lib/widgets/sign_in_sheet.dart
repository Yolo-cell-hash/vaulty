import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/onboarding/onboarding_widgets.dart';
import '../screens/approve_this_phone_screen.dart';
import '../screens/email_sign_in_screen.dart';
import '../screens/recovery_key_screen.dart';
import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/vault_keys.dart';
import '../services/vault_setup.dart';
import '../state/account_state.dart';
import '../theme/app_theme.dart';
import 'adaptive.dart';
import 'brand_sign_in_buttons.dart';
import 'common.dart';
import 'glyphs.dart';
import 'mascot.dart';

/// Offers sign-in. True once signed in.
Future<bool> showSignIn(BuildContext context) async =>
    await showVSheet<bool>(context, (_) => const SignInSheet(), isScrollControlled: true, screen: AppScreen.signIn) ??
    false;

class SignInSheet extends ConsumerStatefulWidget {
  const SignInSheet({super.key});

  @override
  ConsumerState<SignInSheet> createState() => _SignInSheetState();
}

class _SignInSheetState extends ConsumerState<SignInSheet> {
  SignInMethod? _busy;

  Future<void> _signIn(SignInMethod method) async {
    setState(() => _busy = method);
    final toast = toaster(context);
    final nav = Navigator.of(context);
    try {
      if (method == SignInMethod.email) {
        // Sign in, sign up, confirm the email or reset the password there;
        // true once signed in with a confirmed email.
        final emailDone = await nav.push<bool>(
          screenRoute(AppScreen.emailSignIn, (_) => const EmailSignInScreen(), fullscreenDialog: true),
        );
        if (emailDone != true || !mounted) return;
      }
      final done = await ref.read(accountProvider.notifier).signIn(method);
      if (done == null || !mounted) return;
      final notifier = ref.read(accountProvider.notifier);
      // Read before the sheet closes, while ref is still usable.
      final uid = ref.read(accountProvider).value?.uid;
      nav.pop(true);
      switch (done.vault) {
        case VaultCreated(:final recovery):
          final keychainCopy = uid != null && await VaultKeyStore.hasKeychainCopy(uid);
          await nav.push(
            screenRoute<bool>(
              AppScreen.recoveryKey,
              (_) => RecoveryKeyScreen(
                recovery: recovery,
                keychainCopy: keychainCopy,
                onSaved: notifier.recoveryKeySaved,
              ),
              fullscreenDialog: true,
            ),
          );
        case VaultNeedsRecoveryKey():
          await nav.push(
            screenRoute<bool>(
              AppScreen.approveThisPhone,
              (_) => const ApproveThisPhoneScreen(),
              fullscreenDialog: true,
            ),
          );
        case VaultReady():
          break;
      }
    } on AccountError catch (e) {
      toast(e.message, icon: G.warning);
    } catch (e) {
      debugPrint('sign-in failed: $e');
      toast('Sign-in didn’t work. Try again in a moment.', icon: G.warning);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _busy != null;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.page, 8, Space.page, Space.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // On a short screen the text scrolls, so the buttons stay in view.
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Mascot(size: 64, prop: MascotProp.key, animate: false),
                    const SizedBox(height: 14),
                    Text.rich(
                      TextSpan(
                        children: [
                          const TextSpan(text: 'Your vault, on '),
                          TextSpan(text: 'every device.', style: context.type.accent),
                        ],
                      ),
                      style: context.type.headline,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Sign in to back up and use Vaulty on your other phones. Your account proves it’s you; '
                      'it never unlocks your vault by itself.',
                      style: context.type.bodySoft,
                    ),
                    const SizedBox(height: 20),
                    const FeatureLine(glyph: G.lock, text: 'Encrypted on this phone first, so we can’t read it'),
                    const FeatureLine(glyph: G.phone, text: 'Use it on more than one phone'),
                    const FeatureLine(glyph: G.key, text: 'Get it back if you lose your phone'),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            // Apple's and Google's own button styles, which both require.
            if (AccountService.appleAvailable) ...[
              AppleSignInButton(
                busy: _busy == SignInMethod.apple,
                onPressed: busy ? null : () => _signIn(SignInMethod.apple),
              ),
              const SizedBox(height: 10),
            ],
            if (AccountService.googleAvailable) ...[
              GoogleSignInButton(
                busy: _busy == SignInMethod.google,
                onPressed: busy ? null : () => _signIn(SignInMethod.google),
              ),
              const SizedBox(height: 10),
            ],
            if (AccountService.emailAvailable) ...[
              VButton(
                label: 'Continue with email',
                kind: ButtonStyleKind.outline,
                busy: _busy == SignInMethod.email,
                onPressed: busy ? null : () => _signIn(SignInMethod.email),
              ),
              const SizedBox(height: 6),
            ],
            VButton(
              label: 'Not now',
              kind: ButtonStyleKind.ghost,
              onPressed: busy ? null : () => Navigator.pop(context, false),
            ),
            const SizedBox(height: 8),
            Center(
              child: Text(
                'Without an account, everything stays on this phone, as it does now.',
                style: context.type.caption,
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
