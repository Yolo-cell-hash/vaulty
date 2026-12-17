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

  /// A new phone asking to be approved. Returns the request's id.
  Future<String> requestApproval(String uid, {required Uint8List publicKey, required String device});

  /// One request as it changes, until it's answered or removed (null).
  Stream<ApprovalRequest?> watchRequest(String uid, String requestId);

  /// Requests still waiting, newest first, for an approving phone to show.
  Stream<List<ApprovalRequest>> pendingRequests(String uid);

  Future<void> answerRequest(String uid, String requestId, {required Uint8List approverKey, required Uint8List box});

  /// Declining, cancelling, or tidying up after the answer was used.
  Future<void> removeRequest(String uid, String requestId);
}

/// A new phone waiting for approval. [box] and [approverKey] arrive once a
/// phone with the vault approves it.
class ApprovalRequest {
  const ApprovalRequest({
    required this.id,
    required this.publicKey,
    required this.device,
    required this.created,
    this.approverKey,
    this.box,
  });

  /// How long a request stays open.
  static const lifetime = Duration(minutes: 10);

  static const closedMessage = 'This request has closed. Ask the new phone to try again.';

  final String id;
  final Uint8List publicKey;
  final String device;
  final DateTime created;
  final Uint8List? approverKey;
  final Uint8List? box;

  bool get answered => approverKey != null && box != null;
  bool isOpen(DateTime now) => !answered && now.difference(created) < lifetime;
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
  Future<void> deleteVault(String uid) => _guard(() async {
    final doc = await _doc(uid);
    for (final request in (await doc.collection('requests').get()).docs) {
      await request.reference.delete();
    }
    // Browsers with the vault open lose it with the account.
    for (final session in (await doc.collection('webSessions').get()).docs) {
      await session.reference.delete();
      await FirebaseFirestore.instance.doc('webLinks/${session.id}').delete().catchError((Object _) {});
    }
    await doc.delete();
  });

  Future<CollectionReference<Map<String, dynamic>>> _requests(String uid) async =>
      (await _doc(uid)).collection('requests');

  @override
  Future<String> requestApproval(String uid, {required Uint8List publicKey, required String device}) =>
      _guard(() async {
        final ref = await (await _requests(
          uid,
        )).add({'publicKey': Blob(publicKey), 'device': device, 'created': FieldValue.serverTimestamp()});
        return ref.id;
      });

  @override
  Stream<ApprovalRequest?> watchRequest(String uid, String requestId) async* {
    final ref = (await _requests(uid)).doc(requestId);
    yield* ref.snapshots().map((snap) => snap.exists ? _request(snap.id, snap.data()!) : null);
  }

  @override
  Stream<List<ApprovalRequest>> pendingRequests(String uid) async* {
    final query = (await _requests(uid)).orderBy('created', descending: true).limit(10);
    yield* query.snapshots().map((q) => [for (final d in q.docs) ?_request(d.id, d.data())]);
  }

  @override
  Future<void> answerRequest(String uid, String requestId, {required Uint8List approverKey, required Uint8List box}) =>
      _guard(() async {
        try {
          await (await _requests(uid)).doc(requestId).update({'approverKey': Blob(approverKey), 'box': Blob(box)});
        } on FirebaseException catch (e) {
          // The rules refuse an answer once the request is over 10 minutes old,
          // even if this phone's clock says otherwise.
          if (e.code == 'permission-denied') throw const AccountError(ApprovalRequest.closedMessage);
          rethrow;
        }
      });

  @override
  Future<void> removeRequest(String uid, String requestId) =>
      _guard(() async => (await _requests(uid)).doc(requestId).delete());

  static ApprovalRequest? _request(String id, Map<String, dynamic> data) {
    final key = data['publicKey'], created = data['created'];
    if (key is! Blob) return null;
    final approver = data['approverKey'], box = data['box'];
    return ApprovalRequest(
      id: id,
      publicKey: key.bytes,
      device: data['device'] is String ? data['device'] as String : 'A new phone',
      // A request just written has no server time yet: it was made just now.
      created: created is Timestamp ? created.toDate() : DateTime.now(),
      approverKey: approver is Blob ? approver.bytes : null,
      box: box is Blob ? box.bytes : null,
    );
  }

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
