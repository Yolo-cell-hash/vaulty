import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/account_service.dart';
import '../../services/analytics.dart';
import '../../services/auth_service.dart';
import '../../services/invites.dart';
import '../../services/notification_service.dart';
import '../../services/personalization.dart';
import '../../services/settings.dart';
import '../../state/invite_state.dart';
import '../../state/usage_state.dart';
import '../../state/vault_state.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive.dart';
import '../../widgets/common.dart';
import '../../widgets/glyphs.dart';
import '../../widgets/invite_code_prompt.dart';
import '../../widgets/mascot.dart';
import '../../widgets/sign_in_choices.dart';
import 'onboarding_widgets.dart';
import 'personalizing_step.dart';

class OnboardingFlow extends ConsumerStatefulWidget {
  const OnboardingFlow({super.key, this.startAtSignIn = false});

  /// Opens at sign-in for someone with an account (after a sign-out), not at
  /// the welcome.
  final bool startAtSignIn;

  @override
  ConsumerState<OnboardingFlow> createState() => _OnboardingFlowState();
}

class _OnboardingFlowState extends ConsumerState<OnboardingFlow> {
  late int _step = widget.startAtSignIn ? _signInStep : 0;
  bool _forward = true;
  final Set<String> _goals = {};
  int? _reminderMinutes;
  List<int>? _leadOffsets;
  final _name = TextEditingController();
  bool _lock = false;

  /// The sign-in under way, if any.
  SignInMethod? _busy;

  /// Steps that show the progress rule (goals → account).
  static const _firstCounted = 2, _lastCounted = 8;

  /// The required account step, then the personalizing animation.
  static const _accountStep = 8, _personalizingStep = 9;

  /// "I already have an account": sign in, and skip the questions.
  static const _signInStep = 10;

  static const _goalOptions = [
    (G.clock, Goals.expiries),
    (G.ruler, Goals.sizes),
    (G.document, Goals.documents),
    (G.repeat, Goals.subscriptions),
    (G.cake, Goals.people),
    (G.search, Goals.lookups),
    (G.lock, Goals.privacy),
  ];

  /// A screen per step, to see where people give up.
  static const _screens = [
    AppScreen.onboardingWelcome,
    AppScreen.onboardingBeforeAfter,
    AppScreen.onboardingGoals,
    AppScreen.onboardingReminderTime,
    AppScreen.onboardingLeadTime,
    AppScreen.onboardingName,
    AppScreen.onboardingLock,
    AppScreen.onboardingNotifications,
    AppScreen.onboardingAccount,
    AppScreen.onboardingPersonalizing,
    AppScreen.onboardingSignIn,
  ];

  @override
  void initState() {
    super.initState();
    Analytics.show(_screens[_step]);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _go(int step) {
    FocusScope.of(context).unfocus();
    setState(() {
      _forward = step > _step;
      _step = step;
    });
    Analytics.show(_screens[step]);
  }

  /// Moves on from the step being built. It does nothing once that step has
  /// been left, so a second tap, or one still waiting for an answer from the
  /// phone, can't skip the step after it (#82).
  VoidCallback get _next {
    final from = _step;
    return () {
      if (!mounted || _step != from) return;
      // A build without accounts goes straight from the questions to the end.
      _go(from + 1 == _accountStep && !AccountService.enabled ? _personalizingStep : from + 1);
    };
  }

  /// Asks the phone for something (a permission, an unlock), one at a time: a
  /// second tap meanwhile would ask twice.
  bool _asking = false;
  Future<void> _askPhone(Future<void> Function() ask) async {
    if (_asking) return;
    _asking = true;
    try {
      await ask();
    } finally {
      _asking = false;
    }
  }

  void _back() => _go(_step == _signInStep ? 0 : _step - 1);

  Future<void> _signIn(SignInMethod method, {required bool returning}) async {
    final toast = toaster(context);
    setState(() => _busy = method);
    final outcome = await signInWith(context, ref, method, newAccount: !returning);
    if (!mounted) return;
    setState(() => _busy = null);
    switch (outcome) {
      case SignInOutcome.cancelled || SignInOutcome.failed || SignInOutcome.offline:
        return;
      case _ when returning:
        await _finishReturning();
      case SignInOutcome.newVault:
        _go(_personalizingStep);
      case SignInOutcome.opened || SignInOutcome.needsApproval:
        // Signing up to an account they already have: nothing is made, so
        // there's no step that says so.
        await _finish();
        toast('You already have an account. Welcome back.', icon: G.check);
    }
  }

  /// Back in an account that already has a vault: it restores from there,
  /// and the questions are skipped. This phone's own settings stay as they are.
  Future<void> _finishReturning() async {
    // First, or a phone with the lock on would ask for it here.
    ref.read(unlockedProvider.notifier).set(true);
    await ref
        .read(settingsProvider.notifier)
        .change((s) => s.copyWith(onboarded: true, signedOut: false).withStreakTick(DateTime.now()));
  }

  Future<void> _finish() async {
    // First, or a lock turned on here would ask again right away.
    ref.read(unlockedProvider.notifier).set(true);
    await ref
        .read(settingsProvider.notifier)
        .change(
          (s) => s
              .copyWith(
                onboarded: true,
                name: _name.text.trim(),
                // Keep the order they appear on screen so the home screen and
                // templates lead with the first thing picked.
                goals: [
                  for (final (_, g) in _goalOptions)
                    if (_goals.contains(g)) g,
                ],
                lockEnabled: _lock,
                reminderMinutes: _reminderMinutes,
                reminderOffsets: _leadOffsets,
                signedOut: false,
              )
              .withStreakTick(DateTime.now()),
        );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _step == 0 || (_step == _signInStep && widget.startAtSignIn),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _busy != null) return;
        if ((_step > 0 && _step < _personalizingStep) || _step == _signInStep) _back();
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: AnimatedSwitcher(
          duration: const Duration(milliseconds: 380),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, anim) {
            final incoming = child.key == ValueKey(_step);
            final dx = (incoming == _forward) ? .08 : -.08;
            return FadeTransition(
              opacity: anim,
              child: SlideTransition(
                position: Tween(begin: Offset(dx, 0), end: Offset.zero).animate(anim),
                // Neither step takes taps while they change places: the next
                // one's button is often right under the finger (#82).
                child: AnimatedBuilder(
                  animation: anim,
                  builder: (_, child) => IgnorePointer(ignoring: !anim.isCompleted, child: child),
                  child: child,
                ),
              ),
            );
          },
          child: KeyedSubtree(key: ValueKey(_step), child: _buildStep()),
        ),
      ),
    );
  }

  Widget _buildStep() => switch (_step) {
    0 => _welcome(),
    1 => _beforeAfter(),
    2 => _goalsStep(),
    3 => _question(
      question: 'When do reminders suit you best?',
      hint: 'Every nudge arrives at this time. You can change it per item.',
      options: [for (final (label, _) in reminderTimeChoices) label],
      selected: reminderTimeChoices.indexWhere((c) => c.$2 == _reminderMinutes),
      onPick: (i) => _reminderMinutes = reminderTimeChoices[i].$2,
      prop: MascotProp.sparkles,
    ),
    4 => _question(
      question: 'How much warning do you like?',
      hint: 'For passports, policies and anything else that runs out.',
      options: [for (final (label, _) in leadTimeChoices) label],
      selected: leadTimeChoices.indexWhere((c) => listEquals(c.$2, _leadOffsets)),
      onPick: (i) => _leadOffsets = leadTimeChoices[i].$2,
      prop: MascotProp.magnifier,
    ),
    5 => _nameStep(),
    6 => _lockStep(),
    7 => _notifyStep(),
    _accountStep => _accountStepView(),
    _signInStep => _signInStepView(),
    _ => PersonalizingStep(onDone: _finish),
  };

  /// Common frame: progress rule, scrollable body, pinned actions.
  Widget _frame({required List<Widget> body, required List<Widget> actions, bool progress = true}) {
    // All of it keeps to the page column, but the body scrolls from anywhere.
    final sides = context.pageInsets + const EdgeInsets.symmetric(horizontal: Space.page);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.only(top: 8, bottom: Space.l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (progress)
              Padding(
                padding: sides,
                child: StepProgress(
                  step: _step - _firstCounted + 1,
                  total: _lastCounted - _firstCounted + 1,
                  onBack: _back,
                ),
              ),
            Expanded(
              child: ListView(padding: sides + const EdgeInsets.only(top: 28, bottom: 16), children: body),
            ),
            Padding(
              padding: sides,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: actions,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- steps --

  Widget _welcome() {
    // Spaced out to fill the screen, and scrolls on one too short for it.
    return SafeArea(
      child: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 16, Space.page, Space.l),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight - 16 - Space.l),
            child: IntrinsicHeight(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Wordmark(),
                  const Spacer(),
                  const Mascot(size: 150, wave: true),
                  const SizedBox(height: 22),
                  Text.rich(
                    TextSpan(
                      children: [
                        const TextSpan(text: 'Your second brain,\n'),
                        TextSpan(text: 'locked tight.', style: context.type.accent),
                      ],
                    ),
                    style: context.type.display.copyWith(fontSize: 44),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Sizes, codes, renewals and birthdays. Locked on your phone, remembered on time.',
                    style: context.type.bodySoft,
                  ),
                  const SizedBox(height: 26),
                  const FeatureLine(glyph: G.shield, text: 'Encrypted on this phone, so only you can read it'),
                  const FeatureLine(glyph: G.sparkle, text: 'Understands plain English'),
                  const FeatureLine(glyph: G.bell, text: 'Reminds you before things lapse'),
                  const Spacer(),
                  VButton(label: 'Get started', icon: G.arrowRight, onPressed: _next),
                  if (AccountService.enabled) ...[
                    const SizedBox(height: 4),
                    VButton(
                      label: 'I already have an account',
                      kind: ButtonStyleKind.ghost,
                      height: 44,
                      onPressed: () => _go(_signInStep),
                    ),
                  ],
                  // Where people are asked first, the home screen asks (see usage_sheet.dart).
                  if (ref.watch(usageAllowedProvider) ?? false) ...[
                    const SizedBox(height: 6),
                    Center(
                      child: Text(
                        'Vaulty counts screens and taps to get better, never what you save. You can turn that off under You.',
                        style: context.type.caption.copyWith(color: context.vc.inkFaint),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _beforeAfter() {
    return _frame(
      progress: false,
      body: [
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(text: 'Less '),
              TextSpan(text: 'remembering', style: context.type.accent),
              const TextSpan(text: ',\nmore living.'),
            ],
          ),
          style: context.type.display,
        ),
        const SizedBox(height: 32),
        const BeforeAfter(),
      ],
      actions: [VButton(label: 'Sounds good', onPressed: _next)],
    );
  }

  Widget _goalsStep() {
    return _frame(
      body: [
        Text('What should Vaulty take off your plate?', style: context.type.headline),
        const SizedBox(height: 8),
        Text('Pick as many as you like.', style: context.type.bodySoft),
        const SizedBox(height: 22),
        for (final (glyph, label) in _goalOptions)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: OptionTile(
              glyph: glyph,
              label: label,
              multi: true,
              selected: _goals.contains(label),
              onTap: () => setState(() => _goals.contains(label) ? _goals.remove(label) : _goals.add(label)),
            ),
          ),
      ],
      actions: [VButton(label: 'Continue', onPressed: _goals.isEmpty ? null : _next)],
    );
  }

  Widget _question({
    required String question,
    required String hint,
    required List<String> options,
    required int selected,
    required ValueChanged<int> onPick,
    required MascotProp prop,
  }) {
    final next = _next;
    return _frame(
      body: [
        Mascot(size: 72, prop: prop),
        const SizedBox(height: 14),
        Text(question, style: context.type.headline),
        const SizedBox(height: 8),
        Text(hint, style: context.type.bodySoft),
        const SizedBox(height: 24),
        for (var i = 0; i < options.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: OptionTile(
              index: i,
              label: options[i],
              selected: selected == i,
              onTap: () async {
                setState(() => onPick(i));
                await Future<void>.delayed(const Duration(milliseconds: 240));
                next();
              },
            ),
          ),
      ],
      actions: const [],
    );
  }

  Widget _nameStep() {
    final c = context.vc;
    final next = _next;
    return _frame(
      body: [
        Text('What should we call you?', style: context.type.headline),
        const SizedBox(height: 8),
        Text('It stays on this phone.', style: context.type.bodySoft),
        const SizedBox(height: 28),
        TextField(
          controller: _name,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          // Keyboards "correct" names ("Noor" to "Ron").
          autocorrect: false,
          enableSuggestions: false,
          maxLength: 24,
          style: context.type.display.copyWith(fontSize: 36),
          decoration: InputDecoration(
            hintText: 'Your name',
            hintStyle: context.type.display.copyWith(fontSize: 36, color: c.inkFaint),
            counterText: '',
            filled: false,
            contentPadding: const EdgeInsets.only(bottom: 8),
            border: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.ink, width: 1.4)),
          ),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => next(),
        ),
      ],
      actions: [VButton(label: _name.text.trim().isEmpty ? 'Skip' : 'Continue', onPressed: next)],
    );
  }

  Widget _lockStep() {
    final next = _next;
    final lockStep = _step;
    // iOS names the unlock this phone has: Face ID, Touch ID or the passcode.
    final ios = context.isCupertino;
    final biometric = ref.watch(biometricProvider).value ?? Biometric.faceId;
    final opener = !ios
        ? 'Your fingerprint or PIN'
        : (biometric == Biometric.passcode ? 'Your passcode' : '${biometric.label} or your passcode');
    return _frame(
      body: [
        const Mascot(size: 120, prop: MascotProp.key),
        const SizedBox(height: 16),
        Text('Lock it like a diary.', style: context.type.headline),
        const SizedBox(height: 8),
        Text('$opener opens the vault. Nobody else gets in, not even us.', style: context.type.bodySoft),
      ],
      actions: [
        VButton(
          label: ios ? 'Use ${biometric.label}' : 'Use fingerprint',
          icon: ios ? biometric.glyph : G.fingerprint,
          onPressed: () => _askPhone(() async {
            final toast = toaster(context);
            if (!await AuthService.isAvailable()) {
              toast('Set up a screen lock on your phone first', icon: G.lock);
              return;
            }
            final ok = await AuthService.authenticate('Turn on Vaulty app lock');
            // "Maybe later", tapped before the phone asked, stands.
            if (!mounted || !ok || _step != lockStep) return;
            Haptics.success();
            _lock = true;
            next();
          }),
        ),
        const SizedBox(height: 8),
        VButton(
          label: 'Maybe later',
          kind: ButtonStyleKind.ghost,
          height: 44,
          onPressed: () {
            _lock = false;
            next();
          },
        ),
      ],
    );
  }

  Widget _notifyStep() {
    final next = _next;
    return _frame(
      body: [
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(text: 'A nudge before\nit’s '),
              TextSpan(text: 'too late.', style: context.type.accent),
            ],
          ),
          style: context.type.headline.copyWith(fontSize: 34),
        ),
        const SizedBox(height: 10),
        Text('Reminders are scheduled on your phone. No servers involved.', style: context.type.bodySoft),
        const SizedBox(height: 26),
        NotificationPreview(minutes: _reminderMinutes ?? const AppSettings().reminderMinutes),
      ],
      actions: [
        VButton(
          label: 'Turn on reminders',
          icon: G.bell,
          onPressed: () => _askPhone(() async {
            await AuthService.guardExternal(NotificationService.requestPermission);
            next();
          }),
        ),
        const SizedBox(height: 8),
        VButton(label: 'Not now', kind: ButtonStyleKind.ghost, height: 44, onPressed: next),
      ],
    );
  }

  /// Required: the account holds the encrypted copy of the vault.
  Widget _accountStepView() {
    return _frame(
      body: [
        const Mascot(size: 96, prop: MascotProp.key),
        const SizedBox(height: 16),
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(text: 'Keep it safe in\nyour '),
              TextSpan(text: 'account.', style: context.type.accent),
            ],
          ),
          style: context.type.headline.copyWith(fontSize: 34),
        ),
        const SizedBox(height: 10),
        Text(
          'Your vault is encrypted on this phone before it’s backed up, so only you can open it. '
          'Your account keeps it if you lose your phone, and lets you use it on more than one.',
          style: context.type.bodySoft,
        ),
      ],
      actions: [
        SignInChoices(busy: _busy, onPick: (m) => _signIn(m, returning: false)),
        const SizedBox(height: 10),
        const AccountPromise(),
        const SizedBox(height: 4),
        _inviteCode(),
      ],
    );
  }

  /// A friend's code, entered for the account once there is one.
  Widget _inviteCode() {
    // Not one that's still waiting for the account that was here before.
    final code = ref.watch(settingsProvider.select((s) => s.inviteFor.isEmpty ? s.inviteCode : ''));
    return VButton(
      label: code.isEmpty ? 'I have an invite code' : 'Invite code ${Invite.pretty(code)}',
      icon: code.isEmpty ? null : G.check,
      kind: ButtonStyleKind.ghost,
      height: 44,
      onPressed: _busy != null
          ? null
          : () async {
              final invites = ref.read(inviteProvider.notifier);
              final typed = await askInviteCode(context);
              if (typed != null) await invites.save(typed);
            },
    );
  }

  /// "I already have an account": straight to sign-in, then the vault.
  Widget _signInStepView() {
    return _frame(
      progress: false,
      body: [
        if (!widget.startAtSignIn)
          Align(
            alignment: Alignment.centerLeft,
            child: VIconButton(G.chevronLeft, label: 'Back', onTap: _busy == null ? _back : null),
          )
        else
          const Wordmark(),
        const SizedBox(height: 22),
        const Mascot(size: 96, wave: true),
        const SizedBox(height: 16),
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(text: 'Welcome '),
              TextSpan(text: 'back.', style: context.type.accent),
            ],
          ),
          style: context.type.headline.copyWith(fontSize: 34),
        ),
        const SizedBox(height: 10),
        Text(
          'Sign in and your vault comes back to this phone. It opens with your keychain, another phone, '
          'or your recovery key.',
          style: context.type.bodySoft,
        ),
      ],
      actions: [
        SignInChoices(busy: _busy, onPick: (m) => _signIn(m, returning: true)),
        if (widget.startAtSignIn) ...[
          const SizedBox(height: 4),
          VButton(
            label: 'New to Vaulty? Get started',
            kind: ButtonStyleKind.ghost,
            height: 44,
            onPressed: _busy == null ? () => _go(1) : null,
          ),
        ],
      ],
    );
  }
}
