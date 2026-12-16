import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'account_service.dart';
import 'firebase_app.dart';

/// This phone's own session on the account (KEYS.md, "Cutting a removed phone
/// off"). Every phone signs in as the same account, so firestore.rules can't
/// tell them apart. The startDeviceSession function (functions/) checks that a
/// phone holds the current vault key and that it hasn't been removed, then
/// signs it in again with its device id in the session, which the rules check
/// on every read and write of the vault's contents.
abstract interface class DeviceSessions {
  /// The device id in the current sign-in, or null for a plain sign-in.
  Future<String?> current(String uid);

  /// Swaps the current sign-in for one carrying [deviceId]. Throws
  /// [SessionRefused] when the server won't give one.
  Future<void> start(String uid, {required String deviceId, required Uint8List proof});
}

/// The server didn't accept this phone: it was removed, or the vault key it
/// holds isn't the current one.
class SessionRefused implements Exception {
  const SessionRefused();
}

class FirebaseDeviceSessions implements DeviceSessions {
  const FirebaseDeviceSessions();

  @override
  Future<String?> current(String uid) async {
    await startFirebase();
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || user.uid != uid) return null;
    final claim = (await user.getIdTokenResult()).claims?['device'];
    return claim is String ? claim : null;
  }

  @override
  Future<void> start(String uid, {required String deviceId, required Uint8List proof}) async {
    await startFirebase();
    try {
      final result = await FirebaseFunctions.instanceFor(
        region: 'asia-south1',
      ).httpsCallable('startDeviceSession').call<Object?>({'deviceId': deviceId, 'proof': base64Encode(proof)});
      final data = result.data;
      final token = data is Map ? data['token'] : null;
      if (token is! String) throw const AccountError('Something went wrong with your account. Try again in a moment.');
      final user = (await FirebaseAuth.instance.signInWithCustomToken(token)).user;
      if (user?.uid != uid) throw const AccountError('Your sign-in has expired. Sign in again.');
    } on FirebaseFunctionsException catch (e) {
      if (e.code == 'permission-denied') throw const SessionRefused();
      throw AccountError(switch (e.code) {
        'unavailable' || 'deadline-exceeded' => 'Couldn’t reach Vaulty. Check your connection and try again.',
        'unauthenticated' => 'Your sign-in has expired. Sign in again.',
        _ => 'Something went wrong with your account. Try again in a moment.',
      });
    } on FirebaseAuthException {
      throw const AccountError('Your sign-in has expired. Sign in again.');
    }
  }
}
