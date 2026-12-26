import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:vaulty/screens/sign_in_gate_screen.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/firebase_ios.dart';
import 'package:vaulty/services/reachability.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/brand_sign_in_buttons.dart';

/// Accounts: on for everyone, and an honest sign-in gate.
void main() {
  // The sign-in gate, which everyone from before accounts meets.
  Future<void> openGate(WidgetTester tester) async {
    FlutterSecureStorage.setMockInitialValues({});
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

  test('accounts are on unless the build turns them off', () async {
    expect(AccountService.enabled, isTrue);
    FlutterSecureStorage.setMockInitialValues({});
    final c = ProviderContainer();
    addTearDown(c.dispose);
    // Nobody signed in on this phone yet: never reaches Firebase, which isn't
    // set up in tests.
    expect(await c.read(accountProvider.future), isNull);
  });

  test('a sign-in has ended only when Firebase has nobody signed in, not when a token is renewed', () async {
    final user = _User();
    expect(await AccountService.ended(_Firebase([user, user])).length, 0);
    expect(await AccountService.ended(_Firebase([user, user, null])).length, 1);
    // Already ended by the time anyone listens.
    expect(await AccountService.ended(_Firebase([null])).length, 1);
  });

  group('once Firebase is done, Google’s own step failing', () {
    late _SignedIn firebase;
    late _Google google;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({'account_method': 'google'});
      AccountService.firebaseForTesting = firebase = _SignedIn();
      AccountService.googleForTesting = google = _Google();
      addTearDown(() => AccountService.firebaseForTesting = AccountService.googleForTesting = null);
      // Google only has something to undo once it was used on this phone.
      google.backsOut = true;
      expect(await AccountService.deleteAccount(), isFalse);
      google.backsOut = false;
      expect(firebase.currentUser, isNotNull);
    });

    Future<String?> method() => const FlutterSecureStorage().read(key: 'account_method');

    test('doesn’t stop a sign-out', () async {
      await AccountService.signOut();
      expect(google.asked, ['signOut']);
      expect(firebase.currentUser, isNull);
      expect(await method(), isNull);
    });

    test('doesn’t stop a deletion', () async {
      final removed = <String>[];
      expect(await AccountService.deleteAccount(beforeDelete: (uid) async => removed.add(uid)), isTrue);
      expect(google.asked, ['disconnect']);
      expect(removed, ['u1']);
      expect(firebase.currentUser, isNull);
      expect(await method(), isNull);
    });

    test('but Firebase refusing does: nothing is over yet', () async {
      firebase.refuses = true;
      await expectLater(AccountService.signOut(), throwsA(isA<FirebaseAuthException>()));
      await expectLater(AccountService.deleteAccount(), throwsA(isA<AccountError>()));
      expect(google.asked, isEmpty);
      expect(await method(), 'google');
    });
  });

  testWidgets('iPhone offers Apple, and Google once its iOS client is set', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await openGate(tester);
    expect(find.text('Continue with Apple'), findsOneWidget);
    expect(find.text('Continue with Google'), AccountService.googleAvailable ? findsOneWidget : findsNothing);
    debugDefaultTargetPlatformOverride = null;
    // Vo’s blink waits on a plain delay; let it lapse once he’s gone.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Android offers Google, and Apple once its Services ID is set up', (tester) async {
    await openGate(tester);
    expect(find.text('Continue with Apple'), AccountService.appleOnAndroidSetUp ? findsOneWidget : findsNothing);
    expect(find.text('Continue with Google'), findsOneWidget);
    // Vo’s blink waits on a plain delay; let it lapse once he’s gone.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('uses Apple\'s and Google\'s own button styles, in light and dark', (tester) async {
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(brightness),
          home: Scaffold(
            body: Column(
              children: [
                AppleSignInButton(onPressed: () {}),
                GoogleSignInButton(onPressed: () {}),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle(); // let MaterialApp's theme change finish animating
      final dark = brightness == Brightness.dark;
      Color fill(Type type) =>
          (tester
                      .widget<Container>(find.descendant(of: find.byType(type), matching: find.byType(Container)).first)
                      .decoration!
                  as BoxDecoration)
              .color!;
      // Apple: black on light, white on dark.
      expect(fill(AppleSignInButton), dark ? Colors.white : Colors.black);
      // Google: its own light and dark fills.
      expect(fill(GoogleSignInButton), dark ? const Color(0xFF131314) : const Color(0xFFFFFFFF));
      expect(find.text('Continue with Apple'), findsOneWidget);
      expect(find.text('Continue with Google'), findsOneWidget);
    }
  });

  test('the iPhone Google client ID and its URL scheme match', () {
    final scheme = RegExp(
      r'^GOOGLE_REVERSED_CLIENT_ID *= *(.*)$',
      multiLine: true,
    ).firstMatch(File('ios/Flutter/GoogleSignIn.xcconfig').readAsStringSync())!.group(1)!.trim();
    // Both empty until Google on iPhone is set up; then one is the other reversed.
    final reversed = googleIosClientId.split('.').reversed.join('.');
    expect(scheme, googleIosClientId.isEmpty ? isEmpty : reversed);
    if (googleIosClientId.isNotEmpty) expect(googleIosClientId, endsWith('.apps.googleusercontent.com'));
  });

  testWidgets('says plainly that we can’t read the vault', (tester) async {
    await openGate(tester);
    expect(find.textContaining('so we can’t read it'), findsWidgets);
    expect(find.textContaining('Everything already here stays'), findsOneWidget);
    // Vo’s blink waits on a plain delay; let it lapse once he’s gone.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('online, there’s no way past it but signing in', (tester) async {
    await openGate(tester);
    expect(find.text('Not now'), findsNothing);
    expect(find.text('Open my vault read-only'), findsNothing);
    // Vo’s blink waits on a plain delay; let it lapse once he’s gone.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('every button stays in view on a short phone with large text', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openGate(tester);
    expect(find.text('Continue with Apple').hitTestable(), findsOneWidget);
    expect(
      find.text('Continue with Google').hitTestable(),
      AccountService.googleAvailable ? findsOneWidget : findsNothing,
    );
    expect(find.text('Continue with email').hitTestable(), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
    // Vo’s blink waits on a plain delay; let it lapse once he’s gone.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}

/// Firebase, telling of these users in turn.
class _Firebase extends Fake implements FirebaseAuth {
  _Firebase(this.users);
  final List<User?> users;

  @override
  Stream<User?> authStateChanges() => Stream.fromIterable(users);
}

class _User extends Fake implements User {}

/// Firebase with someone signed in through Google.
class _SignedIn extends Fake implements FirebaseAuth {
  bool refuses = false;

  @override
  late User? currentUser = _GoogleUser(this);

  @override
  Future<void> signOut() async => over();

  void over() {
    if (refuses) throw FirebaseAuthException(code: 'network-request-failed');
    currentUser = null;
  }
}

class _GoogleUser extends Fake implements User {
  _GoogleUser(this.firebase);
  final _SignedIn firebase;

  @override
  String get uid => 'u1';

  @override
  Future<UserCredential> reauthenticateWithCredential(AuthCredential credential) async => _Credential();

  @override
  Future<void> delete() async => firebase.over();
}

class _Credential extends Fake implements UserCredential {}

/// Google, which confirms who they are but then has no connection.
class _Google extends Fake implements GoogleSignIn {
  bool backsOut = false;
  final asked = <String>[];

  @override
  Future<void> initialize({String? clientId, String? serverClientId, String? nonce, String? hostedDomain}) async {}

  @override
  Future<GoogleSignInAccount> authenticate({List<String> scopeHint = const []}) async {
    if (backsOut) throw const GoogleSignInException(code: GoogleSignInExceptionCode.canceled);
    return _GoogleAccount();
  }

  @override
  Future<void> signOut() => _fail('signOut');

  @override
  Future<void> disconnect() => _fail('disconnect');

  Future<void> _fail(String step) async {
    asked.add(step);
    throw PlatformException(code: 'network');
  }
}

class _GoogleAccount extends Fake implements GoogleSignInAccount {
  @override
  GoogleSignInAuthentication get authentication => const GoogleSignInAuthentication(idToken: 'token');
}
