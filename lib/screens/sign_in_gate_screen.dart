import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/vault_owner.dart';
import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/reachability.dart';
import '../services/settings.dart';
import '../services/vault_keys.dart';
import '../state/account_state.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/mascot.dart';
import '../widgets/read_only.dart';
import '../widgets/sign_in_choices.dart';
import 'home_shell.dart';
import 'onboarding/onboarding_widgets.dart';

/// For someone who set Vaulty up before accounts, or whose sign-in ended:
/// everyone signs in now. Their items stay on this phone and go up to the
/// account, encrypted, once they do.
///
/// Never a dead end: offline, or when sign-in fails, they can open the vault
/// read-only until it works.
class SignInGateScreen extends ConsumerStatefulWidget {
  const SignInGateScreen({super.key});

  @override
  ConsumerState<SignInGateScreen> createState() => _SignInGateScreenState();
}

class _SignInGateScreenState extends ConsumerState<SignInGateScreen> {
  late final AppLifecycleListener _lifecycle;
  SignInMethod? _busy;
  bool _offline = false;
  bool _failed = false;

  /// An account was signed in on this phone before, so this is someone whose
  /// sign-in ended rather than someone from before accounts. Settled as the
  /// gate opens: signing in here records an owner of its own.
  late bool _returning;

  /// Their sign-in ended before this phone was approved, so it doesn't hold
  /// their vault yet.
  bool _unapproved = false;

  @override
  void initState() {
    super.initState();
    Analytics.show(AppScreen.signInGate);
    _returning = ref.read(settingsProvider).owner.isNotEmpty;
    _checkOwner();
    _lifecycle = AppLifecycleListener(onResume: _checkConnection);
    _checkConnection();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  /// The settings only began to record the account later on, so the vault may
  /// know of one they don't.
  Future<void> _checkOwner() async {
    try {
      final known = ref.read(settingsProvider).owner;
      final owner = known.isNotEmpty ? known : await VaultOwner.read();
      if (owner == null) return;
      final approved = await VaultKeyStore.deviceKey(owner) != null;
      if (!mounted || _busy != null) return;
      setState(() {
        _returning = true;
        _unapproved = !approved;
      });
    } catch (e) {
      debugPrint('reading whose vault this is failed: $e');
    }
  }

  Future<void> _checkConnection() async {
    final online = await Reachability.check();
    if (mounted) setState(() => _offline = !online);
  }

  Future<void> _signIn(SignInMethod method) async {
    setState(() => _busy = method);
    // Someone from before accounts most likely needs one; anyone else has one.
    final outcome = await signInWith(context, ref, method, newAccount: !_returning);
    // Once signed in, the app swaps this screen for the vault.
    if (!mounted) return;
    setState(() {
      _busy = null;
      if (outcome == SignInOutcome.offline) _offline = true;
      if (outcome == SignInOutcome.failed) _failed = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final sides = context.pageInsets + const EdgeInsets.symmetric(horizontal: Space.page);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(top: 16, bottom: Space.l),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  padding: sides,
                  children: [
                    const Align(alignment: Alignment.centerLeft, child: Wordmark()),
                    const SizedBox(height: 28),
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Mascot(size: 96, prop: MascotProp.key),
                    ),
                    const SizedBox(height: 18),
                    Text.rich(
                      TextSpan(
                        children: _returning
                            ? [
                                const TextSpan(text: 'Your sign-in\nhas '),
                                TextSpan(text: 'ended.', style: context.type.accent),
                              ]
                            : [
                                const TextSpan(text: 'Sign in to keep\nyour vault '),
                                TextSpan(text: 'safe.', style: context.type.accent),
                              ],
                      ),
                      style: context.type.headline.copyWith(fontSize: 34),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _unapproved
                          ? 'This can happen after your password is changed or reset, or your account is deleted. If '
                                'you still have the account, sign in to it to finish opening your vault on this phone.'
                          : _returning
                          ? 'This can happen after your password is changed or reset, or your account is deleted. Your '
                                'vault is still on this phone. If you still have the account, sign in to it to open '
                                'your vault again.'
                          : 'Vaulty now keeps an encrypted copy of your vault in your account, so losing this phone '
                                'doesn’t mean losing it. Everything already here stays, and goes up once you sign in.',
                      style: context.type.bodySoft,
                    ),
                    const SizedBox(height: 22),
                    if (_returning) ...[
                      const FeatureLine(glyph: G.phone, text: 'Nothing was erased from this phone'),
                      if (!_unapproved)
                        const FeatureLine(
                          glyph: G.upload,
                          text: 'Changes that haven’t synced go up once you’re back in',
                        ),
                    ] else ...const [
                      FeatureLine(glyph: G.lock, text: 'Encrypted on this phone first, so we can’t read it'),
                      FeatureLine(glyph: G.phone, text: 'Use it on more than one phone'),
                      FeatureLine(glyph: G.key, text: 'Get it back if you lose your phone'),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: sides,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_offline) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(color: c.warnSoft, borderRadius: BorderRadius.circular(14)),
                        child: Row(
                          children: [
                            VIcon(G.warning, size: 18, color: c.ink),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Connect to the internet to sign in.',
                                style: context.type.caption.copyWith(color: c.ink, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    SignInChoices(busy: _busy, onPick: _signIn),
                    if (_offline || _failed) ...[
                      const SizedBox(height: 4),
                      VButton(
                        label: 'Open my vault read-only',
                        kind: ButtonStyleKind.ghost,
                        height: 44,
                        onPressed: _busy != null ? null : () => ref.read(readOnlyProvider.notifier).set(true),
                      ),
                    ],
                    const SizedBox(height: 10),
                    const AccountPromise(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The vault for someone who must sign in and can't yet, or whose phone hasn't
/// been approved yet: everything on this phone to look at, nothing to change,
/// and a banner saying why.
class ReadOnlyHome extends StatelessWidget {
  const ReadOnlyHome({super.key});

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const ReadOnlyBanner(),
      Expanded(
        child: MediaQuery.removePadding(context: context, removeTop: true, child: const HomeShell()),
      ),
    ],
  );
}
