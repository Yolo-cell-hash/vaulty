import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';

import '../services/item_server.dart';
import 'firebase_web.dart';

/// The phone's answer to a QR code, waiting in `webLinks/{linkId}`.
class WebLinkAnswer {
  const WebLinkAnswer({required this.uid, required this.approverKey, required this.box});

  final String uid;
  final Uint8List approverKey;
  final Uint8List box;
}

/// The server refused a write because the session is over or was removed.
class ViewerSessionGone implements Exception {
  const ViewerSessionGone();
}

/// The server couldn't be reached, or failed for another reason. Nothing was
/// saved.
class ViewerServerError implements Exception {
  const ViewerServerError(this.message);
  final String message;

  @override
  String toString() => 'ViewerServerError($message)';
}

/// The browser's side on the server. Rules: firestore.rules, storage.rules.
abstract interface class ViewerServer {
  /// False when this build has no Firebase web app to talk to.
  bool get configured;

  /// An anonymous sign-in, held in memory only. Its uid is the link's id.
  Future<String> signIn();

  /// Posts this browser's public key, replacing an earlier code.
  Future<void> openLink(String linkId, Uint8List publicKey);

  /// Null until a phone answers.
  Stream<WebLinkAnswer?> watchLink(String linkId);

  /// Every item of the account, as sealed boxes. Allowed only while the
  /// session record exists and hasn't expired: throws [ViewerSessionGone] once
  /// it's over, and [ViewerServerError] when the server can't be reached.
  Future<List<RemoteItem>> items(String uid);

  /// Writes [item] if the server still holds [previousVersion] (null: no item
  /// yet), the way a phone does. Throws [ItemConflict] when another device
  /// got there first, [ViewerSessionGone] when the session is over, and
  /// [ViewerServerError] otherwise.
  Future<void> put(String uid, RemoteItem item, {required int? previousVersion});

  /// Uploads one sealed photo. Photos are written once and never replaced.
  Future<void> putPhoto(String uid, String photoId, Uint8List sealed);

  /// One sealed photo; null when it isn't there.
  Future<Uint8List?> photo(String uid, String photoId, {required int maxBytes});

  /// True while the phone hasn't removed this session.
  Stream<bool> sessionAlive(String uid, String linkId);

  /// Removes what this browser left on the server and signs out. Never throws.
  Future<void> signOut(String linkId, {String? uid});
}

/// Cloud Firestore and Firebase Authentication, through the web SDK.
class FirestoreViewerServer implements ViewerServer {
  FirestoreViewerServer();

  Future<FirebaseApp>? _starting;

  @override
  bool get configured => firebaseWebConfigured;

  Future<void> _start() => _starting ??= () async {
    final app = await Firebase.initializeApp(options: firebaseWeb);
    if (recaptchaSiteKey.isNotEmpty) {
      await FirebaseAppCheck.instance.activate(providerWeb: ReCaptchaEnterpriseProvider(recaptchaSiteKey));
    }
    // Nothing from this visit outlives the tab: no saved sign-in, no cache.
    await FirebaseAuth.instance.setPersistence(Persistence.NONE);
    FirebaseFirestore.instance.settings = const Settings(persistenceEnabled: false);
    return app;
  }();

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  @override
  Future<String> signIn() async {
    await _start();
    final user = FirebaseAuth.instance.currentUser ?? (await FirebaseAuth.instance.signInAnonymously()).user!;
    return user.uid;
  }

  @override
  Future<void> openLink(String linkId, Uint8List publicKey) async {
    final doc = _db.doc('webLinks/$linkId');
    await doc.delete();
    await doc.set({'publicKey': Blob(publicKey), 'created': FieldValue.serverTimestamp()});
  }

  @override
  Stream<WebLinkAnswer?> watchLink(String linkId) => _db.doc('webLinks/$linkId').snapshots().map((snap) {
    final data = snap.data();
    if (data == null) return null;
    final uid = data['uid'], approver = data['approverKey'], box = data['box'];
    if (uid is! String || approver is! Blob || box is! Blob) return null;
    return WebLinkAnswer(uid: uid, approverKey: approver.bytes, box: box.bytes);
  });

  @override
  Future<List<RemoteItem>> items(String uid) => _guard(() async {
    final snap = await _db.collection('vaults/$uid/items').get(const GetOptions(source: Source.server));
    return [for (final d in snap.docs) ?_item(d.id, d.data())];
  });

  @override
  Future<void> put(String uid, RemoteItem item, {required int? previousVersion}) => _guard(() async {
    final doc = _db.doc('vaults/$uid/items/${item.id}');
    // On the web an exception thrown inside the transaction never reaches
    // this caller (it surfaces as an uncaught JS error and the save hangs),
    // so the transaction answers whether it wrote and the conflict is thrown
    // here instead.
    final wrote = await _db.runTransaction<bool>((tx) async {
      final now = await tx.get(doc);
      final version = now.data()?['version'];
      if ((now.exists ? version : null) != previousVersion) return false;
      tx.set(doc, {
        'version': item.version,
        'updated': FieldValue.serverTimestamp(),
        'deleted': item.deleted,
        if (!item.deleted) ...{'key': Blob(item.keyBox!), 'box': Blob(item.box!)},
      });
      return true;
    });
    if (!wrote) throw ItemConflict(item.id);
  });

  Reference _photo(String uid, String photoId) => FirebaseStorage.instance.ref('vaults/$uid/photos/$photoId');

  @override
  Future<void> putPhoto(String uid, String photoId, Uint8List sealed) =>
      _guard(() => _photo(uid, photoId).putData(sealed, SettableMetadata(contentType: 'application/octet-stream')));

  @override
  Future<Uint8List?> photo(String uid, String photoId, {required int maxBytes}) => _guard(() async {
    try {
      return await _photo(uid, photoId).getData(maxBytes);
    } on FirebaseException catch (e) {
      if (e.code == 'object-not-found') return null;
      rethrow;
    }
  });

  static Future<T> _guard<T>(Future<T> Function() job) async {
    try {
      return await job();
    } on FirebaseException catch (e) {
      throw switch (e.code) {
        'permission-denied' || 'unauthenticated' || 'unauthorized' => const ViewerSessionGone(),
        'quota-exceeded' => const ViewerServerError('Your photo and PDF storage is full.'),
        'unavailable' || 'deadline-exceeded' || 'retry-limit-exceeded' => const ViewerServerError(
          'Couldn’t reach Vaulty. Check your connection and try again.',
        ),
        _ => const ViewerServerError('Something went wrong. Try again in a moment.'),
      };
    }
  }

  // Offline, the library answers from its own memory, where a record it hasn't
  // read yet looks missing. Only the server can say the phone removed it.
  @override
  Stream<bool> sessionAlive(String uid, String linkId) => _db
      .doc('vaults/$uid/webSessions/$linkId')
      .snapshots(includeMetadataChanges: true)
      .where((s) => s.exists || !s.metadata.isFromCache)
      .map((s) => s.exists)
      .handleError((Object _) => false);

  @override
  Future<void> signOut(String linkId, {String? uid}) async {
    if (_starting == null) return;
    Future<void> quietly(Future<void> Function() job) async {
      try {
        await job();
      } on Object catch (e) {
        debugPrint('sign-out step failed: $e');
      }
    }

    if (uid != null) await quietly(() => _db.doc('vaults/$uid/webSessions/$linkId').delete());
    await quietly(() => _db.doc('webLinks/$linkId').delete());
    await quietly(() async {
      final user = FirebaseAuth.instance.currentUser;
      // The anonymous account has nothing else; delete it rather than leave it.
      await user?.delete();
      await FirebaseAuth.instance.signOut();
    });
  }

  static RemoteItem? _item(String id, Map<String, dynamic> data) {
    final version = data['version'];
    if (version is! int) return null;
    if (data['deleted'] == true) return RemoteItem.deleted(id: id, version: version);
    final key = data['key'], box = data['box'];
    if (key is! Blob || box is! Blob) return null;
    return RemoteItem(id: id, version: version, keyBox: key.bytes, box: box.bytes);
  }
}
