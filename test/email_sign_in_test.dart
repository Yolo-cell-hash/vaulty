import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/screens/email_sign_in_screen.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/email_auth.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/password_prompt.dart';
import 'package:vaulty/screens/sign_in_gate_screen.dart';
import 'package:vaulty/services/reachability.dart';
import 'package:vaulty/services/settings.dart';

/// Stands in for Firebase: records what was asked and answers as told.
class FakeEmailAuth implements EmailAuth {
  bool verified = false;
  String? failWith;
  bool linkFails = false;
  bool resendFails = false;
  Completer<void>? hold;
  final calls = <String>[];

  Future<void> _maybeFail() async {
    final code = failWith;
    if (code != null) throw AccountError(explainEmailError(code));
  }

  @override
  Future<bool> createAccount(String email, String password) async {
    calls.add('create $email');
    await _maybeFail();
    if (linkFails) return false;
    calls.add('verification');
    return true;
  }

  @override
  Future<bool> signIn(String email, String password) async {
    calls.add('signIn $email');
    await hold?.future;
    await _maybeFail();
    return verified;
  }

  @override
  Future<void> sendVerification() async {
    calls.add('verification');
    await _maybeFail();
    if (resendFails) throw AccountError(explainEmailError('too-many-requests'));
  }

  @override
  Future<bool> checkVerified() async {
    calls.add('check');
    return verified;
  }

  @override
  Future<void> sendPasswordReset(String email) async {
    calls.add('reset $email');
    await _maybeFail();
  }

  @override
  Future<void> changePassword({required String current, required String next}) async => calls.add('change');

  @override
  Future<void> cancel() async => calls.add('cancel');
}

void main() {
  group('checks before asking Firebase', () {
    test('email', () {
      expect(checkEmail(''), 'Enter your email.');
      expect(checkEmail('jay'), isNotNull);
      expect(checkEmail('jay@'), isNotNull);
      expect(checkEmail('jay@example'), isNotNull);
      expect(checkEmail('a b@example.com'), isNotNull);
      expect(checkEmail('  jay@example.com  '), isNull);
    });

    test('new password', () {
      expect(checkNewPassword(''), 'Choose a password.');
      expect(checkNewPassword('1234567'), contains('$minPasswordLength'));
      expect(checkNewPassword('12345678'), isNull);
      expect(checkNewPassword('x' * 5000), isNotNull);
    });
  });

  group('Firebase errors in plain words', () {
    test('a wrong password and an unknown email read the same', () {
      final wrong = explainEmailError('wrong-password');
      expect(explainEmailError('user-not-found'), wrong);
      expect(explainEmailError('invalid-credential'), wrong);
      expect(wrong, contains('reset your password'));
    });

    test('the common cases', () {
      expect(explainEmailError('email-already-in-use'), contains('already has a Vaulty account'));
      expect(explainEmailError('weak-password'), contains('stronger password'));
      expect(explainEmailError('password-does-not-meet-requirements'), contains('stronger password'));
      expect(explainEmailError('too-many-requests'), contains('Too many tries'));
      expect(explainEmailError('network-request-failed'), contains('No connection'));
      expect(explainEmailError('operation-not-allowed'), contains('isn’t turned on yet'));
      expect(explainEmailError('something-new'), 'Something went wrong. Try again in a moment.');
    });
  });

  group('email screen', () {
    late FakeEmailAuth auth;
    bool? result;

    setUp(() {
      auth = FakeEmailAuth();
      result = null;
    });

    Future<void> open(WidgetTester tester, {EmailStep start = EmailStep.signIn}) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [emailAuthProvider.overrideWithValue(auth)],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async => result = await Navigator.of(
                    context,
                  ).push<bool>(MaterialPageRoute(builder: (_) => EmailSignInScreen(start: start))),
                  child: const Text('go'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
    }

    Future<void> fill(WidgetTester tester, {String? email, String? password}) async {
      if (email != null) await tester.enterText(find.byKey(const Key('email-field')), email);
      if (password != null) await tester.enterText(find.byKey(const Key('password-field')), password);
    }

    Future<void> press(WidgetTester tester, String label) async {
      await tester.ensureVisible(find.text(label).last);
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    String? problem(WidgetTester tester) {
      final f = find.byKey(const Key('email-problem'));
      return f.evaluate().isEmpty ? null : tester.widget<Text>(f).data;
    }

    String? note(WidgetTester tester) {
      final f = find.byKey(const Key('email-note'));
      return f.evaluate().isEmpty ? null : tester.widget<Text>(f).data;
    }

    testWidgets('signs in with a confirmed email', (tester) async {
      auth.verified = true;
      await open(tester);
      await fill(tester, email: 'jay@example.com', password: 'correct horse');
      await press(tester, 'Sign in');
      expect(auth.calls, ['signIn jay@example.com']);
      expect(result, isTrue);
      expect(find.byType(EmailSignInScreen), findsNothing);
    });

    testWidgets('checks the fields before asking Firebase', (tester) async {
      await open(tester);
      await fill(tester, email: 'not-an-email');
      await press(tester, 'Sign in');
      expect(find.text('That doesn’t look like an email address.'), findsOneWidget);
      expect(find.text('Enter your password.'), findsOneWidget);
      expect(auth.calls, isEmpty);
    });

    testWidgets('a wrong password says so and stays on the screen', (tester) async {
      auth.failWith = 'invalid-credential';
      await open(tester);
      await fill(tester, email: 'jay@example.com', password: 'wrong one');
      await press(tester, 'Sign in');
      expect(problem(tester), contains('don’t match'));
      expect(find.byType(EmailSignInScreen), findsOneWidget);
      expect(result, isNull);
    });

    testWidgets('an unconfirmed email gets a fresh link and waits for it', (tester) async {
      await open(tester);
      await fill(tester, email: 'jay@example.com', password: 'correct horse');
      await press(tester, 'Sign in');
      expect(auth.calls, ['signIn jay@example.com', 'verification']);
      expect(find.text('Check your email'), findsWidgets);
      expect(find.textContaining('We sent a link to jay@example.com'), findsOneWidget);

      await press(tester, 'I’ve confirmed my email');
      expect(problem(tester), startsWith('Not confirmed yet'));
      expect(result, isNull);

      auth.verified = true;
      await press(tester, 'I’ve confirmed my email');
      expect(result, isTrue);
    });

    testWidgets('makes an account, then asks to confirm the email', (tester) async {
      await open(tester);
      await press(tester, 'Create an account');
      expect(find.text('Create account'), findsWidgets);

      await fill(tester, email: 'jay@example.com', password: 'short');
      await press(tester, 'Create account');
      expect(find.text('Use at least $minPasswordLength characters.'), findsOneWidget);
      expect(auth.calls, isEmpty);

      await fill(tester, password: 'long enough');
      await press(tester, 'Create account');
      expect(auth.calls, ['create jay@example.com', 'verification']);
      expect(find.text('Check your email'), findsWidgets);
      expect(result, isNull);
    });

    testWidgets('an email that already has an account is explained', (tester) async {
      auth.failWith = 'email-already-in-use';
      await open(tester, start: EmailStep.create);
      await fill(tester, email: 'jay@example.com', password: 'long enough');
      await press(tester, 'Create account');
      expect(problem(tester), contains('already has a Vaulty account'));
    });

    testWidgets('a second link within 30 seconds isn’t sent', (tester) async {
      await open(tester, start: EmailStep.create);
      await fill(tester, email: 'jay@example.com', password: 'long enough');
      await press(tester, 'Create account');
      await press(tester, 'Send the link again');
      expect(auth.calls.where((c) => c == 'verification'), hasLength(1));
      expect(note(tester), contains('We just sent one'));
    });

    testWidgets('if the first link fails to send, the account still waits for confirmation', (tester) async {
      auth.linkFails = true;
      await open(tester, start: EmailStep.create);
      await fill(tester, email: 'jay@example.com', password: 'long enough');
      await press(tester, 'Create account');
      expect(find.text('Check your email'), findsWidgets);
      expect(problem(tester), contains('didn’t send'));
      // No cooldown: the link was never sent.
      await press(tester, 'Send the link again');
      expect(auth.calls, ['create jay@example.com', 'verification']);
      expect(note(tester), 'Sent a new link to jay@example.com.');
    });

    testWidgets('an unconfirmed sign-in whose link fails still waits on the confirm step', (tester) async {
      auth.resendFails = true;
      await open(tester);
      await fill(tester, email: 'jay@example.com', password: 'correct horse');
      await press(tester, 'Sign in');
      expect(find.text('Check your email'), findsWidgets);
      expect(problem(tester), contains('Too many tries'));
      // Leaving from here signs the unconfirmed email out.
      await tester.tap(find.bySemanticsLabel('Not now'));
      await tester.pumpAndSettle();
      expect(auth.calls.last, 'cancel');
      expect(result, isFalse);
    });

    testWidgets('signing back in to the same address within 30 seconds sends no second link', (tester) async {
      await open(tester, start: EmailStep.create);
      await fill(tester, email: 'jay@example.com', password: 'long enough');
      await press(tester, 'Create account');
      await press(tester, 'Use a different email');
      await fill(tester, email: 'jay@example.com', password: 'long enough');
      await press(tester, 'Sign in');
      expect(auth.calls.where((c) => c == 'verification'), hasLength(1));
      expect(find.text('Check your email'), findsWidgets);
      expect(note(tester), contains('We just sent one'));
    });

    testWidgets('while signing in, a second submit and Back do nothing', (tester) async {
      auth.verified = true;
      auth.hold = Completer<void>();
      await open(tester);
      await fill(tester, email: 'jay@example.com', password: 'correct horse');
      await tester.tap(find.text('Sign in').last);
      await tester.pump();
      // The keyboard's Done key, and Back, while the first sign-in runs.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(auth.calls, ['signIn jay@example.com']);
      expect(find.byType(EmailSignInScreen), findsOneWidget);

      auth.hold!.complete();
      await tester.pumpAndSettle();
      expect(result, isTrue);
      expect(find.text('go'), findsOneWidget);
    });

    testWidgets('forgot password sends the reset email without saying who has an account', (tester) async {
      await open(tester);
      await fill(tester, email: 'jay@example.com');
      await press(tester, 'Forgot password?');
      expect(find.text('Reset password'), findsWidgets);
      // It says what a reset does and doesn't do: the login, never the vault.
      expect(find.textContaining('It resets your sign-in only'), findsOneWidget);
      expect(find.textContaining('another phone that has it, or your recovery key'), findsOneWidget);
      // The email typed on sign-in carries over.
      expect(find.text('jay@example.com'), findsOneWidget);
      await press(tester, 'Send reset link');
      expect(auth.calls, ['reset jay@example.com']);
      expect(note(tester), startsWith('If jay@example.com has a Vaulty account'));
      // Back on sign-in, ready for the new password.
      expect(find.text('Forgot password?'), findsOneWidget);
    });

    testWidgets('forgot password checks the email first', (tester) async {
      await open(tester, start: EmailStep.forgot);
      await press(tester, 'Send reset link');
      expect(find.text('Enter your email.'), findsOneWidget);
      expect(auth.calls, isEmpty);
    });

    testWidgets('reset errors are shown, such as too many tries', (tester) async {
      auth.failWith = 'too-many-requests';
      await open(tester, start: EmailStep.forgot);
      await fill(tester, email: 'jay@example.com');
      await press(tester, 'Send reset link');
      expect(problem(tester), contains('Too many tries'));
      expect(find.text('Reset password'), findsWidgets);
    });

    testWidgets('leaving before confirming signs the unconfirmed email out', (tester) async {
      await open(tester, start: EmailStep.create);
      await fill(tester, email: 'jay@example.com', password: 'long enough');
      await press(tester, 'Create account');
      await tester.tap(find.bySemanticsLabel('Not now'));
      await tester.pumpAndSettle();
      expect(auth.calls.last, 'cancel');
      expect(result, isFalse);
    });

    testWidgets('the password can be shown and hidden', (tester) async {
      await open(tester);
      bool hidden() => tester
          .widget<EditableText>(
            find.descendant(of: find.byKey(const Key('password-field')), matching: find.byType(EditableText)),
          )
          .obscureText;
      expect(hidden(), isTrue);
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(hidden(), isFalse);
    });
  });

  group('sign-in gate', () {
    Future<void> openGate(WidgetTester tester) async {
      Reachability.check = () async => true;
      initialSettings = const AppSettings(onboarded: true);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const SignInGateScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('offers email on Android', (tester) async {
      await openGate(tester);
      expect(find.text('Continue with email'), findsOneWidget);
      // Vo’s blink waits on a plain delay; let it lapse once he’s gone.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('offers email on iPhone', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await openGate(tester);
      expect(find.text('Continue with email'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
      // Vo’s blink waits on a plain delay; let it lapse once he’s gone.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('"Continue with email" opens the email screen, on making an account', (tester) async {
      await openGate(tester);
      await tester.tap(find.text('Continue with email'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byType(EmailSignInScreen), findsOneWidget);
      // Nobody had an account before, so the gate starts on making one.
      expect(find.text('Create account'), findsWidgets);
      expect(find.text('I already have an account'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      // Vo’s blink waits on a plain delay; let it lapse once he’s gone.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('password prompt', () {
    for (final ios in [false, true]) {
      testWidgets('returns what was typed (${ios ? 'iPhone' : 'Android'})', (tester) async {
        String? answer;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.build(
              Brightness.light,
            ).copyWith(platform: ios ? TargetPlatform.iOS : TargetPlatform.android),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async =>
                      answer = await askPassword(context, title: 'Enter your password', confirm: 'Delete'),
                  child: const Text('go'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('go'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('password-prompt-field')), 'secret pass');
        await tester.pump();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        expect(answer, 'secret pass');

        await tester.tap(find.text('go'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(answer, isNull);
      });
    }
  });
}
