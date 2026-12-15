import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'account_service.dart';
import 'firebase_app.dart';

/// What the server keeps for an account: only the vault key sealed under the
/// recovery key, which it can't open (KEYS.md). Rules: firestore.rules.
abstract interface class VaultServer {
  /// The sealed vault key, or null when this account has no vault yet.
  Future<Uint8List?> recoveryBox(String uid);

  /// Records a new vault. False when one already exists, for example made a
  /// moment ago on another phone; the caller then joins that one instead.
  Future<bool> createVault(String uid, Uint8List recoveryBox);

  /// After a new recovery key. The old one stops opening anything.
  Future<void> replaceRecoveryBox(String uid, Uint8List recoveryBox);

  Future<void> deleteVault(String uid);
}

/// Cloud Firestore, `vaults/{uid}`, in asia-south1.
class FirestoreVaultServer implements VaultServer {
  const FirestoreVaultServer();

  Future<DocumentReference<Map<String, dynamic>>> _doc(String uid) async {
    await startFirebase();
    return FirebaseFirestore.instance.collection('vaults').doc(uid);
  }

  @override
  Future<Uint8List?> recoveryBox(String uid) => _guard(() async {
    // From the server, never a stale copy: whether a vault exists decides
    // between joining it and making a new one.
    final snap = await (await _doc(uid)).get(const GetOptions(source: Source.server));
    final blob = snap.data()?['recovery'];
    return blob is Blob ? blob.bytes : null;
  });

  @override
  Future<bool> createVault(String uid, Uint8List recoveryBox) => _guard(() async {
    final doc = await _doc(uid);
    return FirebaseFirestore.instance.runTransaction((tx) async {
      if ((await tx.get(doc)).exists) return false;
      tx.set(doc, {
        'version': 1,
        'recovery': Blob(recoveryBox),
        'created': FieldValue.serverTimestamp(),
        'updated': FieldValue.serverTimestamp(),
      });
      return true;
    });
  });

  @override
  Future<void> replaceRecoveryBox(String uid, Uint8List recoveryBox) => _guard(() async {
    await (await _doc(uid)).update({'recovery': Blob(recoveryBox), 'updated': FieldValue.serverTimestamp()});
  });

  @override
  Future<void> deleteVault(String uid) => _guard(() async => (await _doc(uid)).delete());

  static Future<T> _guard<T>(Future<T> Function() job) async {
    try {
      return await job();
    } on FirebaseException catch (e) {
      throw AccountError(switch (e.code) {
        'unavailable' || 'deadline-exceeded' => 'Couldn’t reach Vaulty. Check your connection and try again.',
        'permission-denied' || 'unauthenticated' => 'Your sign-in has expired. Sign in again.',
        _ => 'Something went wrong with your account. Try again in a moment.',
      });
    }
  }
}
