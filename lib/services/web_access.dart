import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'account_service.dart';
import 'firebase_app.dart';
import 'item_server.dart';
import 'vault_keys.dart';

/// The view-only website (KEYS.md, "View-only website"): a computer shows a QR
/// code, a phone with the vault scans it, and the phone hands that one browser
/// the keys of the items it may show, sealed so only that browser opens them.
///
/// The browser never gets the vault key. Its read access is cut off by the
/// server rules when the session ends or the phone removes it.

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
    if (label.length > maxLabel) label = label.substring(0, maxLabel);
    return WebLinkCode(linkId: linkId, publicKey: key, label: label);
  }

  /// Firebase Auth uids: letters and digits, 28 of them today.
  static bool validLinkId(String id) => id.length >= 6 && id.length <= 128 && RegExp(r'^[A-Za-z0-9]+$').hasMatch(id);

  static String _b64url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
}

/// What the browser opens: whose vault, until when, and each item's key.
class WebBundle {
  const WebBundle({required this.uid, required this.linkId, required this.expires, required this.itemKeys});

  static const format = 1;

  final String uid;
  final String linkId;
  final DateTime expires;
  final Map<String, Uint8List> itemKeys;

  Uint8List encode() => utf8.encode(
    jsonEncode({
      'format': format,
      'uid': uid,
      'link': linkId,
      'expires': expires.toUtc().millisecondsSinceEpoch,
      'keys': {for (final e in itemKeys.entries) e.key: base64Encode(e.value)},
    }),
  );

  static WebBundle? decode(List<int> bytes) {
    try {
      final root = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (root['format'] != format) return null;
      final keys = <String, Uint8List>{};
      for (final e in (root['keys'] as Map<String, dynamic>).entries) {
        final key = base64Decode(e.value as String);
        if (key.length != VaultCrypto.keyLength) return null;
        keys[e.key] = key;
      }
      return WebBundle(
        uid: root['uid'] as String,
        linkId: root['link'] as String,
        expires: DateTime.fromMillisecondsSinceEpoch(root['expires'] as int, isUtc: true),
        itemKeys: keys,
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
  /// [maxLifetime]; the browser ends it on its own at this time too.
  static const lifetime = Duration(minutes: 15);
  static const maxLifetime = Duration(minutes: 60);

  /// How long a QR code can be answered. The website shows a fresh one after.
  static const linkWindow = Duration(minutes: 5);

  /// Largest sealed bundle; firestore.rules has the same limit. About 9,000
  /// items' keys.
  static const maxBox = 1000000;

  static String aad(String uid, String linkId) => 'vaulty/v1/web/$uid/$linkId';

  static Future<SimpleKeyPair> newKeyPair() => _x25519.newKeyPair();

  /// On the phone: [bundle] sealed to the browser whose public key the QR
  /// code showed, and the phone's public key the browser needs to open it.
  static Future<({Uint8List approverKey, Uint8List box})> seal(WebBundle bundle, {required List<int> browserKey}) async {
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

/// A browser that can see the vault, as the phone lists it.
@immutable
class WebSession {
  const WebSession({required this.linkId, required this.label, required this.created, required this.expires});

  final String linkId;
  final String label;
  final DateTime created;
  final DateTime expires;

  bool isOpen(DateTime now) => now.isBefore(expires);
}

/// The website asked for a vault that has more items than one bundle carries.
class WebBundleTooLarge implements Exception {
  const WebBundleTooLarge();
}

/// The phone's side on the server: `vaults/{uid}/webSessions/{linkId}`, which
/// is what lets a browser read, and `webLinks/{linkId}`, where the browser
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
  /// every read.
  Future<void> revoke(String uid, String linkId);
}

/// Approving a browser from the phone.
abstract final class WebApproval {
  @visibleForTesting
  static WebSessionServer server = const FirestoreWebSessionServer();

  @visibleForTesting
  static ItemServer items = const FirestoreItemServer();

  @visibleForTesting
  static Future<Uint8List?> Function(String uid) vaultKey = VaultKeyStore.deviceKey;

  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  /// Seals the keys of every live item on the server to the browser in
  /// [code] and lets it read for [WebAccess.lifetime]. Items not backed up
  /// yet aren't included, so back up first. Returns when the session ends.
  static Future<DateTime> approve(String uid, WebLinkCode code) async {
    final key = await vaultKey(uid);
    if (key == null) throw const AccountError('Unlock your vault on this phone first.');
    final itemKeys = <String, Uint8List>{};
    for (final item in await items.items(uid)) {
      if (item.deleted) continue;
      try {
        itemKeys[item.id] = await VaultCrypto.openItemKey(item.keyBox!, key, uid: uid, itemId: item.id);
      } on SealError {
        // Not this vault key's: the website couldn't open it either.
      }
    }
    // Rounded down to the second, as Firestore keeps it.
    final now = clock().toUtc();
    final expires = DateTime.fromMillisecondsSinceEpoch(
      (now.add(WebAccess.lifetime).millisecondsSinceEpoch ~/ 1000) * 1000,
      isUtc: true,
    );
    final sealed = await WebAccess.seal(
      WebBundle(uid: uid, linkId: code.linkId, expires: expires, itemKeys: itemKeys),
      browserKey: code.publicKey,
    );
    if (sealed.box.length > WebAccess.maxBox) throw const WebBundleTooLarge();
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
        'permission-denied' || 'not-found' => 'That code has expired. Refresh the page on your computer and scan again.',
        'unauthenticated' => 'Your sign-in has expired. Sign in again.',
        _ => 'Something went wrong. Try again in a moment.',
      });
    }
  }
}
