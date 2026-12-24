import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import '../models/memory.dart' show cutText;
import 'account_service.dart';
import 'firebase_app.dart';
import 'vault_keys.dart';

/// Vaulty on the web (KEYS.md, "The website"): a computer shows a QR code, a
/// phone with the vault scans it, and the phone hands that one browser the
/// vault key, sealed so only that browser opens it. From then on the browser
/// works like another device: it reads, adds, edits and deletes items and
/// photos, until the session ends or the phone signs it out.
///
/// The browser keeps the key in the tab's memory only. Its access to the
/// server is cut off by the rules when the session ends or the phone removes
/// it.

/// What the QR code on the website says: which browser is asking (its
/// anonymous sign-in, which is also the link's id), the public half of the
/// browser's throwaway X25519 key pair, and a short label for the phone to show.
///
/// The phone takes the public key from the camera, not from the server, so a
/// server that swapped in its own key would only lock itself out.
@immutable
class WebLinkCode {
  const WebLinkCode({required this.linkId, required this.publicKey, required this.label});

  static const prefix = 'vaultyweb1';
  static const maxLabel = 40;

  final String linkId;
  final Uint8List publicKey;

  /// "Browser on Mac". The browser says it about itself; it proves nothing.
  final String label;

  String encode() => '$prefix:$linkId:${_b64url(publicKey)}:${Uri.encodeComponent(label)}';

  /// Null for anything that isn't a vaulty website code.
  static WebLinkCode? parse(String text) {
    final parts = text.trim().split(':');
    if (parts.length != 4 || parts[0] != prefix) return null;
    final linkId = parts[1];
    if (!validLinkId(linkId)) return null;
    final Uint8List key;
    try {
      key = base64Url.decode(base64Url.normalize(parts[2]));
    } on FormatException {
      return null;
    }
    if (key.length != 32) return null;
    String label;
    try {
      label = Uri.decodeComponent(parts[3]);
    } on ArgumentError {
      return null;
    }
    label = label.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
    if (label.isEmpty) label = 'A browser';
    label = cutText(label, maxLabel);
    return WebLinkCode(linkId: linkId, publicKey: key, label: label);
  }

  /// Firebase Auth uids: letters and digits, 28 of them today.
  static bool validLinkId(String id) => id.length >= 6 && id.length <= 128 && RegExp(r'^[A-Za-z0-9]+$').hasMatch(id);

  static String _b64url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
}

/// What the browser opens: whose vault, until when, and the vault key.
///
/// Format 1 carried item keys only, for a view-only website; a browser of
/// this build refuses it.
class WebBundle {
  const WebBundle({required this.uid, required this.linkId, required this.expires, required this.vaultKey});

  static const format = 2;

  final String uid;
  final String linkId;
  final DateTime expires;
  final Uint8List vaultKey;

  Uint8List encode() => utf8.encode(
    jsonEncode({
      'format': format,
      'uid': uid,
      'link': linkId,
      'expires': expires.toUtc().millisecondsSinceEpoch,
      'vaultKey': base64Encode(vaultKey),
    }),
  );

  static WebBundle? decode(List<int> bytes) {
    try {
      final root = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (root['format'] != format) return null;
      final key = base64Decode(root['vaultKey'] as String);
      if (key.length != VaultCrypto.keyLength) return null;
      return WebBundle(
        uid: root['uid'] as String,
        linkId: root['link'] as String,
        expires: DateTime.fromMillisecondsSinceEpoch(root['expires'] as int, isUtc: true),
        vaultKey: key,
      );
    } on Object {
      return null;
    }
  }
}

/// Sealing the bundle to one browser: X25519 between a throwaway key pair on
/// each side, HKDF-SHA256, then XChaCha20-Poly1305 with the account and link in
/// the associated data. The same construction as device approval, with its own
/// labels so a box from one can't pass for the other.
abstract final class WebAccess {
  static final _x25519 = X25519();

  /// How long a session lasts once approved. firestore.rules allows at most
  /// [maxLifetime]; the browser ends it on its own at this time too, and
  /// closing the tab ends it sooner.
  static const lifetime = Duration(minutes: 60);
  static const maxLifetime = Duration(minutes: 60);

  /// How long a QR code can be answered. The website shows a fresh one after.
  static const linkWindow = Duration(minutes: 5);

  /// Largest sealed bundle; firestore.rules has the same limit. Today's is
  /// about 200 bytes.
  static const maxBox = 1024;

  static String aad(String uid, String linkId) => 'vaulty/v1/web/$uid/$linkId';

  static Future<SimpleKeyPair> newKeyPair() => _x25519.newKeyPair();

  /// On the phone: [bundle] sealed to the browser whose public key the QR
  /// code showed, and the phone's public key the browser needs to open it.
  static Future<({Uint8List approverKey, Uint8List box})> seal(
    WebBundle bundle, {
    required List<int> browserKey,
  }) async {
    if (browserKey.length != 32) throw const SealError();
    final mine = await newKeyPair();
    final key = await _agree(mine, browserKey, bundle.linkId);
    return (
      approverKey: Uint8List.fromList((await mine.extractPublicKey()).bytes),
      box: await VaultCrypto.seal(bundle.encode(), key: key, aad: aad(bundle.uid, bundle.linkId)),
    );
  }

  /// In the browser: the bundle, checked to be for this account and link.
  static Future<WebBundle> open({
    required SimpleKeyPair mine,
    required List<int> approverKey,
    required List<int> box,
    required String uid,
    required String linkId,
  }) async {
    if (approverKey.length != 32) throw const SealError();
    final key = await _agree(mine, approverKey, linkId);
    final bundle = WebBundle.decode(await VaultCrypto.open(box, key: key, aad: aad(uid, linkId)));
    if (bundle == null || bundle.uid != uid || bundle.linkId != linkId) throw const SealError();
    return bundle;
  }

  static Future<Uint8List> _agree(SimpleKeyPair mine, List<int> theirs, String linkId) async {
    final shared = await _x25519.sharedSecretKey(
      keyPair: mine,
      remotePublicKey: SimplePublicKey(theirs, type: KeyPairType.x25519),
    );
    final derived = await Hkdf(hmac: Hmac.sha256(), outputLength: VaultCrypto.keyLength).deriveKey(
      secretKey: shared,
      nonce: utf8.encode('vaulty/v1/web-salt'),
      info: utf8.encode('vaulty/v1/web/$linkId'),
    );
    return Uint8List.fromList(await derived.extractBytes());
  }
}

/// A browser that has the vault open, as the phone lists it.
@immutable
class WebSession {
  const WebSession({required this.linkId, required this.label, required this.created, required this.expires});

  final String linkId;
  final String label;
  final DateTime created;
  final DateTime expires;

  bool isOpen(DateTime now) => now.isBefore(expires);
}

/// The phone's side on the server: `vaults/{uid}/webSessions/{linkId}`, which
/// is what lets a browser in, and `webLinks/{linkId}`, where the browser
/// waits for its sealed bundle. Rules: firestore.rules.
abstract interface class WebSessionServer {
  /// Writes both at once. Fails when the code is older than
  /// [WebAccess.linkWindow] or was already answered.
  Future<void> grant(
    String uid,
    String linkId, {
    required Uint8List approverKey,
    required Uint8List box,
    required DateTime expires,
    required String label,
  });

  /// Sessions, newest first, ended ones included until removed.
  Stream<List<WebSession>> sessions(String uid);

  /// Cuts the browser off at once: without its session record the rules stop
  /// every read and write.
  Future<void> revoke(String uid, String linkId);
}

/// Approving a browser from the phone.
abstract final class WebApproval {
  @visibleForTesting
  static WebSessionServer server = const FirestoreWebSessionServer();

  @visibleForTesting
  static Future<Uint8List?> Function(String uid) vaultKey = VaultKeyStore.deviceKey;

  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  /// Seals the vault key to the browser in [code] and lets it in for
  /// [WebAccess.lifetime]. Returns when the session ends.
  static Future<DateTime> approve(String uid, WebLinkCode code) async {
    final key = await vaultKey(uid);
    if (key == null) throw const AccountError('Unlock your vault on this phone first.');
    // Rounded down to the second, as Firestore keeps it.
    final now = clock().toUtc();
    final expires = DateTime.fromMillisecondsSinceEpoch(
      (now.add(WebAccess.lifetime).millisecondsSinceEpoch ~/ 1000) * 1000,
      isUtc: true,
    );
    final sealed = await WebAccess.seal(
      WebBundle(uid: uid, linkId: code.linkId, expires: expires, vaultKey: key),
      browserKey: code.publicKey,
    );
    await server.grant(
      uid,
      code.linkId,
      approverKey: sealed.approverKey,
      box: sealed.box,
      expires: expires,
      label: code.label,
    );
    return expires;
  }

  static Stream<List<WebSession>> sessions(String uid) => server.sessions(uid);

  static Future<void> revoke(String uid, String linkId) => server.revoke(uid, linkId);
}

/// Cloud Firestore, in asia-south1 with the rest of the vault.
class FirestoreWebSessionServer implements WebSessionServer {
  const FirestoreWebSessionServer();

  Future<FirebaseFirestore> get _db async {
    await startFirebase();
    return FirebaseFirestore.instance;
  }

  @override
  Future<void> grant(
    String uid,
    String linkId, {
    required Uint8List approverKey,
    required Uint8List box,
    required DateTime expires,
    required String label,
  }) => _guard(() async {
    final db = await _db;
    final at = Timestamp.fromDate(expires);
    final batch = db.batch()
      ..set(db.doc('vaults/$uid/webSessions/$linkId'), {
        'label': label,
        'created': FieldValue.serverTimestamp(),
        'expires': at,
      })
      ..update(db.doc('webLinks/$linkId'), {
        'uid': uid,
        'approverKey': Blob(approverKey),
        'box': Blob(box),
        'expires': at,
      });
    await batch.commit();
  });

  @override
  Stream<List<WebSession>> sessions(String uid) async* {
    final query = (await _db).collection('vaults/$uid/webSessions').orderBy('created', descending: true).limit(20);
    yield* query.snapshots().map((q) => [for (final d in q.docs) ?_session(d.id, d.data())]);
  }

  @override
  Future<void> revoke(String uid, String linkId) => _guard(() async {
    final db = await _db;
    await db.doc('vaults/$uid/webSessions/$linkId').delete();
    // Tidying up the browser's mailbox; the session record is what counts.
    try {
      await db.doc('webLinks/$linkId').delete();
    } on FirebaseException catch (e) {
      debugPrint('web link not removed: ${e.code}');
    }
  });

  static WebSession? _session(String id, Map<String, dynamic> data) {
    final expires = data['expires'], created = data['created'];
    if (expires is! Timestamp) return null;
    return WebSession(
      linkId: id,
      label: data['label'] is String ? data['label'] as String : 'A browser',
      created: created is Timestamp ? created.toDate() : DateTime.now(),
      expires: expires.toDate(),
    );
  }

  static Future<T> _guard<T>(Future<T> Function() job) async {
    try {
      return await job();
    } on FirebaseException catch (e) {
      throw AccountError(switch (e.code) {
        'unavailable' || 'deadline-exceeded' => 'Couldn’t reach Vaulty. Check your connection and try again.',
        'permission-denied' ||
        'not-found' => 'That code has expired. Refresh the page on your computer and scan again.',
        'unauthenticated' => 'Your sign-in has expired. Sign in again.',
        _ => 'Something went wrong. Try again in a moment.',
      });
    }
  }
}
