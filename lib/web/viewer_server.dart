import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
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

/// The browser's side on the server. Rules: firestore.rules.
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
  /// session record exists and hasn't expired.
  Future<List<RemoteItem>> items(String uid);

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
  Future<List<RemoteItem>> items(String uid) async {
    final snap = await _db.collection('vaults/$uid/items').get(const GetOptions(source: Source.server));
    return [for (final d in snap.docs) ?_item(d.id, d.data())];
  }

  @override
  Stream<bool> sessionAlive(String uid, String linkId) =>
      _db.doc('vaults/$uid/webSessions/$linkId').snapshots().map((s) => s.exists).handleError((Object _) => false);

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
