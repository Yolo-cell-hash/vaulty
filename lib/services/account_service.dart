import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'email_auth.dart' show explainPasswordError;
import 'firebase_app.dart';
import 'firebase_ios.dart';
import 'secure_keys.dart';

/// How someone signed in. The names are what usage data reports.
enum SignInMethod {
  apple('Apple'),
  google('Google'),
  email('email');

  const SignInMethod(this.label);
  final String label;
}

/// Who is signed in. Holds no secrets: sign-in only proves who someone is,
/// and never unlocks a vault on its own.
@immutable
class Account {
  const Account({required this.uid, required this.method, this.email, this.name});

  final String uid;
  final SignInMethod method;
  final String? email;
  final String? name;

  /// What to show for this account: the email, else the name.
  String get display => (email?.isNotEmpty ?? false)
      ? email!
      : (name?.isNotEmpty ?? false)
      ? name!
      : 'Your account';
}

/// A sign-in step that failed for a reason worth telling the person.
class AccountError implements Exception {
  const AccountError(this.message, {this.offline = false});
  final String message;

  /// It failed for want of a connection.
  final bool offline;

  @override
  String toString() => message;
}

/// What the account state asks of sign-in. Tests swap in a fake.
abstract interface class AccountAuth {
  Future<Account?> current();
  Future<Account?> signIn(SignInMethod method);
  Future<void> signOut();
  Future<bool> deleteAccount({Future<void> Function(String uid)? beforeDelete, Future<String?> Function()? password});

  /// Says each time nobody is signed in any more, starting with now if that's
  /// so already. See [AccountService.ended].
  Stream<void> ended();
}

/// [AccountService], through Firebase.
class FirebaseAccountAuth implements AccountAuth {
  const FirebaseAccountAuth();

  @override
  Future<Account?> current() => AccountService.current();

  @override
  Future<Account?> signIn(SignInMethod method) => AccountService.signIn(method);

  @override
  Future<void> signOut() => AccountService.signOut();

  @override
  Future<bool> deleteAccount({Future<void> Function(String uid)? beforeDelete, Future<String?> Function()? password}) =>
      AccountService.deleteAccount(beforeDelete: beforeDelete, password: password);

  @override
  Stream<void> ended() => AccountService.ended(FirebaseAuth.instance);
}

/// Sign-in with Apple, Google, or email and password, through Firebase
/// Authentication. The email steps are in email_sign_in_screen.dart; once
/// the email is verified, [signIn] with [SignInMethod.email] records it.
///
/// Firebase starts only once someone signs in, or at launch for someone who
/// already has.
abstract final class AccountService {
  /// Everyone signs in: the account holds the encrypted copy of the vault.
  /// A build can still leave accounts out with `--dart-define=ACCOUNTS=false`,
  /// and tests that don't touch accounts turn them off with [enabledForTesting].
  static bool get enabled => _enabled;
  static bool _enabled = const bool.fromEnvironment('ACCOUNTS', defaultValue: true);

  @visibleForTesting
  static set enabledForTesting(bool on) => _enabled = on;

  /// The web OAuth client of the Firebase project, which Google sign-in on
  /// Android needs for an ID token. Not secret. Copied from
  /// google-services.json (`oauth_client` with `client_type` 3).
  static const googleWebClientId = '483402433543-ckom4or4voobdvh9uisujsk7ljdbfl8q.apps.googleusercontent.com';

  /// Apple sign-in on Android goes through Apple's web sign-in, which needs a
  /// Services ID, a Sign in with Apple key and Firebase's return URL set up
  /// with Apple, then entered under Firebase → Authentication → Apple. Turn
  /// this on once that's done; the app needs nothing else.
  static const appleOnAndroidSetUp = false; // TODO(Jay): true once the Services ID is in Firebase.

  static bool get appleAvailable => switch (defaultTargetPlatform) {
    TargetPlatform.iOS => true,
    TargetPlatform.android => appleOnAndroidSetUp,
    _ => false,
  };

  /// Google on iPhone also needs the iOS OAuth client ID in firebase_ios.dart
  /// (`CLIENT_ID` in Firebase's GoogleService-Info.plist) and its reversed
  /// form as a URL scheme in Info.plist.
  static bool get googleAvailable =>
      googleWebClientId.isNotEmpty &&
      (defaultTargetPlatform != TargetPlatform.iOS || (firebaseIos.iosClientId ?? '').isNotEmpty);

  /// Email and password needs nothing in the app, only the Email/Password
  /// provider turned on under Firebase → Authentication. Until it is, signing
  /// in says so.
  static const emailAvailable = true;

  static const _methodKey = 'account_method';
  static bool _googleReady = false;

  /// Stand in for Firebase and Google, which tests can't start.
  @visibleForTesting
  static FirebaseAuth? firebaseForTesting;
  @visibleForTesting
  static GoogleSignIn? googleForTesting;

  static FirebaseAuth get _firebase => firebaseForTesting ?? FirebaseAuth.instance;
  static GoogleSignIn get _google => googleForTesting ?? GoogleSignIn.instance;

  /// The account on this phone, if someone signed in before.
  static Future<Account?> current() async {
    final method = SignInMethod.values.asNameMap()[await SecureKeys.read(_methodKey) ?? ''];
    if (method == null) return null;
    await startFirebase();
    final user = _firebase.currentUser;
    if (user == null) {
      // Signed out elsewhere, or the session was revoked.
      await SecureKeys.write(_methodKey, null);
      return null;
    }
    return _account(user, method);
  }

  /// Firebase has nobody signed in. Besides [signOut] and [deleteAccount], it
  /// does that by itself, on Android and iPhone alike, once it finds the
  /// sign-in no longer holds: the password was changed or reset on another
  /// phone, or the account was deleted or turned off. It finds out as it
  /// renews this phone's token, within an hour while Vaulty is open.
  ///
  /// A phone that's offline, or that App Check or the rules refuse, stays
  /// signed in, so neither shows up here.
  static Stream<void> ended(FirebaseAuth auth) => auth.authStateChanges().where((user) => user == null);

  /// Null when the person backs out. For [SignInMethod.email], the email
  /// screens have already signed in; this checks the email is verified.
  static Future<Account?> signIn(SignInMethod method) async {
    await startFirebase();
    try {
      final user = switch (method) {
        SignInMethod.apple => (await _firebase.signInWithProvider(_apple())).user,
        SignInMethod.google => (await _signInWithGoogle())?.user,
        SignInMethod.email => _verifiedEmailUser(),
      };
      if (user == null) return null;
      await SecureKeys.write(_methodKey, method.name);
      return _account(user, method);
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return null;
      debugPrint('google sign-in failed: $e');
      throw const AccountError('Google sign-in didn’t work. Try again in a moment.');
    } on FirebaseAuthException catch (e) {
      if (_cancelled(e)) return null;
      debugPrint('sign-in failed: ${e.code} ${e.message}');
      throw AccountError(_explain(e), offline: e.code == 'network-request-failed');
    }
  }

  static Future<void> signOut() async {
    await _firebase.signOut();
    await _tidyUp(_google.signOut);
  }

  /// What's left once Firebase has signed out or deleted the account: Google's
  /// own part, then how they signed in. The sign-in is over by then, so a step
  /// that fails (Google's needs a connection) is only noted. Throwing would
  /// keep the caller from erasing this phone's vault, with nobody signed in to
  /// try again. A method left behind is forgotten by [current].
  static Future<void> _tidyUp(Future<void> Function() google) async {
    try {
      if (_googleReady) await google();
    } catch (e) {
      debugPrint('google’s part of signing out failed: $e');
    }
    try {
      await SecureKeys.write(_methodKey, null);
    } catch (e) {
      debugPrint('forgetting how they signed in failed: $e');
    }
  }

  /// Deletes the account (AccountNotifier.delete then erases this phone). Asks the person to sign in
  /// again first, which Firebase needs for a deletion, and Apple needs so its
  /// sign-in can be revoked as well. An email account confirms with its
  /// password, from [password]. Returns false when they back out.
  static Future<bool> deleteAccount({
    Future<void> Function(String uid)? beforeDelete,
    Future<String?> Function()? password,
  }) async {
    final user = _firebase.currentUser;
    final method = SignInMethod.values.asNameMap()[await SecureKeys.read(_methodKey) ?? ''];
    if (user == null || method == null) {
      await SecureKeys.write(_methodKey, null);
      return true;
    }
    try {
      switch (method) {
        case SignInMethod.apple:
          final again = await user.reauthenticateWithProvider(_apple());
          await _revokeApple(again.additionalUserInfo?.authorizationCode);
        case SignInMethod.google:
          final again = await _googleCredential();
          if (again == null) return false;
          await user.reauthenticateWithCredential(again);
        case SignInMethod.email:
          final typed = await password?.call();
          if (typed == null || typed.isEmpty) return false;
          final email = user.email;
          if (email == null) throw const AccountError('This account has no email to confirm with.');
          await user.reauthenticateWithCredential(EmailAuthProvider.credential(email: email, password: typed));
      }
      await beforeDelete?.call(user.uid);
      await user.delete();
      await _tidyUp(_google.disconnect);
      return true;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return false;
      throw const AccountError('Couldn’t confirm it’s you. Try again in a moment.');
    } on FirebaseAuthException catch (e) {
      if (_cancelled(e)) return false;
      debugPrint('delete failed: ${e.code} ${e.message}');
      throw AccountError(method == SignInMethod.email ? explainPasswordError(e.code) : _explain(e));
    }
  }

  /// Revokes Vaulty's Apple sign-in, which App Review checks on iPhone. On
  /// Android, Apple's web sign-in may not hand back a code, or the revocation
  /// may not be supported; the account is still deleted then.
  static Future<void> _revokeApple(String? code) async {
    if (code == null) return;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await _firebase.revokeTokenWithAuthorizationCode(code);
      return;
    }
    try {
      await _firebase.revokeTokenWithAuthorizationCode(code);
    } catch (e) {
      debugPrint('apple revoke skipped on this platform: $e');
    }
  }

  static AppleAuthProvider _apple() => AppleAuthProvider()
    ..addScope('email')
    ..addScope('name');

  static Future<UserCredential?> _signInWithGoogle() async {
    final credential = await _googleCredential();
    return credential == null ? null : _firebase.signInWithCredential(credential);
  }

  static Future<OAuthCredential?> _googleCredential() async {
    final iosClient = firebaseIos.iosClientId ?? '';
    if (!googleAvailable) {
      throw const AccountError('Google sign-in isn’t set up in this build yet.');
    }
    if (!_googleReady) {
      await _google.initialize(
        clientId: defaultTargetPlatform == TargetPlatform.iOS ? iosClient : null,
        serverClientId: googleWebClientId,
      );
      _googleReady = true;
    }
    final account = await _google.authenticate();
    final idToken = account.authentication.idToken;
    if (idToken == null) throw const AccountError('Google didn’t confirm the account. Try again.');
    return GoogleAuthProvider.credential(idToken: idToken);
  }

  static User _verifiedEmailUser() {
    final user = _firebase.currentUser;
    if (user == null) throw const AccountError('Sign in with your email again.');
    // An unverified address could belong to someone else, so it never gets a
    // vault. The email screens send the link and wait for it.
    if (!user.emailVerified) throw const AccountError('Confirm your email first, with the link we sent you.');
    return user;
  }

  static Account _account(User user, SignInMethod method) =>
      Account(uid: user.uid, method: method, email: user.email, name: user.displayName);

  static bool _cancelled(FirebaseAuthException e) =>
      e.code.contains('cancel') || e.code == 'web-context-canceled' || e.code == 'user-cancelled';

  static String _explain(FirebaseAuthException e) => switch (e.code) {
    'network-request-failed' => 'No connection. Check your internet and try again.',
    'account-exists-with-different-credential' =>
      'This email already has an account with another sign-in. Use that one instead.',
    'user-disabled' => 'This account has been turned off.',
    'too-many-requests' => 'Too many tries. Wait a minute and try again.',
    _ => 'Sign-in didn’t work. Try again in a moment.',
  };
}
