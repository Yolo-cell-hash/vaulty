import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'account_service.dart' show AccountError;
import 'firebase_app.dart';

/// Email and password sign-in through Firebase Authentication.
///
/// Like Apple and Google, the password only proves who someone is. It never
/// derives, wraps or unlocks a key (see KEYS.md), so resetting it by email
/// gets someone into the account, never into the vault.
abstract class EmailAuth {
  /// Makes the account and sends the first verification email. False when the
  /// account was made but that email couldn't be sent; the account stays
  /// signed in, so the link can be sent again.
  Future<bool> createAccount(String email, String password);

  /// Signs in. True when the email is already verified.
  Future<bool> signIn(String email, String password);

  /// Sends the verification email again to whoever is signed in.
  Future<void> sendVerification();

  /// Asks Firebase again whether the signed-in email is verified yet.
  Future<bool> checkVerified();

  /// Sends Firebase's reset email. Says nothing about whether an account
  /// exists for [email], so the screen mustn't either.
  Future<void> sendPasswordReset(String email);

  /// Changes the signed-in account's password, once [current] is confirmed.
  /// This phone stays signed in; Firebase ends every other phone's sign-in.
  /// Nothing about the vault or its keys changes.
  Future<void> changePassword({required String current, required String next});

  /// Signs out of a half-finished email sign-in, such as an unverified one.
  Future<void> cancel();
}

final emailAuthProvider = Provider<EmailAuth>((_) => const FirebaseEmailAuth());

/// The shortest password Vaulty accepts. Firebase's own floor is 6; turning
/// on a stricter password policy in the console is fine, and its error is
/// explained like any other.
const minPasswordLength = 8;

final _emailShape = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

/// Null when [email] looks like an address, else what to fix.
String? checkEmail(String email) {
  final e = email.trim();
  if (e.isEmpty) return 'Enter your email.';
  if (!_emailShape.hasMatch(e)) return 'That doesn’t look like an email address.';
  return null;
}

/// Null when [password] is long enough for a new account, else what to fix.
String? checkNewPassword(String password) {
  if (password.isEmpty) return 'Choose a password.';
  if (password.length < minPasswordLength) return 'Use at least $minPasswordLength characters.';
  if (password.length > 4096) return 'That password is too long.';
  return null;
}

/// What to tell the person for a Firebase Authentication error code.
String explainEmailError(String code) => switch (code) {
  // With email enumeration protection on, Firebase answers a wrong password
  // and an unknown email the same way, as `invalid-credential`.
  'invalid-credential' ||
  'wrong-password' ||
  'user-not-found' ||
  'invalid-login-credentials' => 'That email and password don’t match. Check both, or reset your password.',
  'invalid-email' => 'That doesn’t look like an email address.',
  'email-already-in-use' =>
    'This email already has a Vaulty account. Sign in instead, or use Apple or Google if you signed up that way.',
  'weak-password' || 'password-does-not-meet-requirements' =>
    'Choose a stronger password, with at least '
        '$minPasswordLength characters.',
  'user-disabled' => 'This account has been turned off.',
  'too-many-requests' => 'Too many tries. Wait a few minutes and try again.',
  'network-request-failed' => 'No connection. Check your internet and try again.',
  'operation-not-allowed' => 'Email sign-in isn’t turned on yet. Use Apple or Google for now.',
  'requires-recent-login' => 'For your safety, sign in again first.',
  'user-mismatch' => 'That password belongs to a different account.',
  _ => 'Something went wrong. Try again in a moment.',
};

/// The same, where only a password was asked for: a wrong one is just that.
/// [wrong] says which, on a form that asks for more than one.
String explainPasswordError(String code, {String wrong = 'That password isn’t right.'}) => switch (code) {
  'invalid-credential' || 'wrong-password' || 'invalid-login-credentials' => wrong,
  _ => explainEmailError(code),
};

class FirebaseEmailAuth implements EmailAuth {
  const FirebaseEmailAuth() : _given = null;

  /// Stands in for Firebase, which tests can't start.
  @visibleForTesting
  const FirebaseEmailAuth.using(FirebaseAuth this._given);

  final FirebaseAuth? _given;

  FirebaseAuth get _auth => _given ?? FirebaseAuth.instance;

  @override
  Future<bool> createAccount(String email, String password) => _run(() async {
    final made = await _auth.createUserWithEmailAndPassword(email: email.trim(), password: password);
    try {
      await made.user?.sendEmailVerification();
      return true;
    } on FirebaseAuthException catch (e) {
      debugPrint('verification email failed: ${e.code}');
      return false;
    }
  });

  @override
  Future<bool> signIn(String email, String password) => _run(() async {
    final signed = await _auth.signInWithEmailAndPassword(email: email.trim(), password: password);
    return signed.user?.emailVerified ?? false;
  });

  @override
  Future<void> sendVerification() => _run(() async {
    final user = _auth.currentUser;
    if (user == null) throw const AccountError('Sign in again to get a new link.');
    await user.sendEmailVerification();
  });

  @override
  Future<bool> checkVerified() => _run(() async {
    final user = _auth.currentUser;
    if (user == null) return false;
    await user.reload();
    final verified = _auth.currentUser?.emailVerified ?? false;
    // The rules let an email account in only once its token says it's
    // confirmed, and the token from before the link still says it isn't.
    if (verified) await _auth.currentUser?.getIdToken(true);
    return verified;
  });

  @override
  Future<void> sendPasswordReset(String email) => _run(() async {
    try {
      await _auth.sendPasswordResetEmail(email: email.trim());
    } on FirebaseAuthException catch (e) {
      // Without enumeration protection Firebase reports an unknown email.
      // Answer as if it worked, so the screen never reveals who has an account.
      if (e.code == 'user-not-found') return;
      rethrow;
    }
  });

  @override
  Future<void> changePassword({required String current, required String next}) => _run(() async {
    final user = _auth.currentUser;
    final email = user?.email;
    if (user == null || email == null) throw const AccountError('Your sign-in has expired. Sign in again.');
    // Firebase changes a password only soon after a sign-in, and whoever holds
    // an open phone shouldn't be able to change it without knowing it.
    try {
      await user.reauthenticateWithCredential(EmailAuthProvider.credential(email: email, password: current));
    } on FirebaseAuthException catch (e) {
      debugPrint('confirming the password failed: ${e.code}');
      throw AccountError(explainPasswordError(e.code, wrong: 'That isn’t your current password.'));
    }
    try {
      await user.updatePassword(next);
    } on FirebaseAuthException catch (e) {
      // The connection can drop after Firebase took the new password: on the
      // way back, or in the reload the plugin does next. Don't claim either.
      if (e.code != 'network-request-failed') rethrow;
      throw const AccountError(
        'The connection dropped, so your password may already have changed. Try again. '
        'If your current password is refused, the new one is in place.',
      );
    }
  });

  @override
  Future<void> cancel() async {
    await _start();
    await _auth.signOut();
  }

  Future<void> _start() async {
    if (_given == null) await startFirebase();
  }

  Future<T> _run<T>(Future<T> Function() job) async {
    await _start();
    try {
      return await job();
    } on FirebaseAuthException catch (e) {
      debugPrint('email auth failed: ${e.code}');
      throw AccountError(explainEmailError(e.code));
    }
  }
}
