import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'account_service.dart';
import 'firebase_app.dart';

/// One phone signed in to an account, as the server keeps it at
/// `vaults/{uid}/devices/{id}`. Its name, platform and when it was last seen
/// are visible to the server (KEYS.md, "What the server can learn"); the keys
/// and boxes are not useful to it.
class DeviceRecord {
  const DeviceRecord({
    required this.id,
    required this.name,
    required this.platform,
    required this.publicKey,
    required this.tag,
    required this.tagVersion,
    this.added,
    this.lastSeen,
    this.removed = false,
    this.removedAt,
    this.removalProof,
    this.removalVersion,
    this.rekeyVersion,
    this.rekeyFrom,
    this.rekeyBox,
  });

  final String id;

  /// Like "iPhone" or "Android phone". Short; the person can tell phones apart
  /// by platform and when they were last seen.
  final String name;

  /// `ios` or `android`.
  final String platform;

  /// The phone's X25519 public key for receiving a new vault key.
  final Uint8List publicKey;

  /// HMAC under the vault key at [tagVersion], vouching for [publicKey].
  final Uint8List tag;
  final int tagVersion;

  final DateTime? added;
  final DateTime? lastSeen;

  /// Taken off the account, or signed out. A removed record can't come back.
  final bool removed;
  final DateTime? removedAt;

  /// HMAC under the vault key at [removalVersion] that a phone holding the
  /// key removed this one.
  final Uint8List? removalProof;
  final int? removalVersion;

  /// The new vault key sealed to this phone at the last removal.
  final int? rekeyVersion;
  final Uint8List? rekeyFrom;
  final Uint8List? rekeyBox;
}

/// Which vault key is current: its version and a box only it opens.
class VaultKeyState {
  const VaultKeyState({required this.version, this.check});

  final int version;

  /// Null for a vault made before key versions; the first removal adds it.
  final Uint8List? check;
}

/// The new vault key for one phone that stays.
class Rekey {
  const Rekey({required this.from, required this.box, required this.tag});
  final Uint8List from;
  final Uint8List box;

  /// The phone's tag under the new key.
  final Uint8List tag;
}

/// Everything one removal changes, written together or not at all.
class KeyRotationPlan {
  const KeyRotationPlan({
    required this.fromVersion,
    required this.recoveryBox,
    required this.keyCheck,
    required this.sessionCheck,
    required this.rekeys,
    required this.removals,
  });

  /// The version the removing phone holds; the write fails if it moved on.
  final int fromVersion;
  int get toVersion => fromVersion + 1;

  /// The new vault key sealed under the recovery key.
  final Uint8List recoveryBox;
  final Uint8List keyCheck;

  /// SHA-256 of the new key's session proof, for the startDeviceSession
  /// function: from this write on, only phones with the new key get a session.
  final Uint8List sessionCheck;

  /// By device id: phones that stay, this one included.
  final Map<String, Rekey> rekeys;

  /// By device id: proofs for the phones taken off.
  final Map<String, Uint8List> removals;
}

/// Another phone changed the vault key between this phone's read and write.
class KeyRotationConflict implements Exception {
  const KeyRotationConflict();
}

/// Where device records live. Rules: firestore.rules.
abstract interface class DeviceServer {
  /// Null when the account has no vault.
  Future<VaultKeyState?> keyState(String uid);

  Future<DeviceRecord?> device(String uid, String id);

  /// Every record, removed ones included, as it changes.
  Stream<List<DeviceRecord>> watchDevices(String uid);

  Future<List<DeviceRecord>> devices(String uid);

  /// A phone that holds the vault key adds itself.
  Future<void> register(
    String uid, {
    required String id,
    required String name,
    required String platform,
    required Uint8List publicKey,
    required Uint8List tag,
    required int tagVersion,
  });

  /// Marks this phone as seen now, with a fresh tag when the key changed.
  Future<void> seen(String uid, String id, {Uint8List? tag, int? tagVersion});

  /// This phone, signing out: off the list, nothing else changes.
  Future<void> signedOut(String uid, String id, {required Uint8List proof, required int keyVersion});

  /// One removal: a new recovery box and key check, the new key for each phone
  /// that stays, and the removed phones marked, atomically. Throws
  /// [KeyRotationConflict] when the server's key version isn't
  /// [KeyRotationPlan.fromVersion].
  Future<void> rotate(String uid, KeyRotationPlan plan);

  /// Every record, when the account is deleted (after the vault record).
  Future<void> deleteAll(String uid);
}

/// Cloud Firestore, under the vault record in asia-south1.
class FirestoreDeviceServer implements DeviceServer {
  const FirestoreDeviceServer();

  Future<DocumentReference<Map<String, dynamic>>> _vault(String uid) async {
    await startFirebase();
    return FirebaseFirestore.instance.collection('vaults').doc(uid);
  }

  Future<CollectionReference<Map<String, dynamic>>> _devices(String uid) async =>
      (await _vault(uid)).collection('devices');

  static int versionOf(Map<String, dynamic>? data) => data?['keyVersion'] is int ? data!['keyVersion'] as int : 1;

  @override
  Future<VaultKeyState?> keyState(String uid) => _guard(() async {
    final snap = await (await _vault(uid)).get(const GetOptions(source: Source.server));
    if (!snap.exists) return null;
    final check = snap.data()?['keyCheck'];
    return VaultKeyState(version: versionOf(snap.data()), check: check is Blob ? check.bytes : null);
  });

  @override
  Future<DeviceRecord?> device(String uid, String id) => _guard(() async {
    final snap = await (await _devices(uid)).doc(id).get(const GetOptions(source: Source.server));
    return snap.exists ? _record(snap.id, snap.data()!) : null;
  });

  @override
  Stream<List<DeviceRecord>> watchDevices(String uid) async* {
    yield* (await _devices(uid)).snapshots().map((q) => [for (final d in q.docs) ?_record(d.id, d.data())]);
  }

  @override
  Future<List<DeviceRecord>> devices(String uid) => _guard(() async {
    final q = await (await _devices(uid)).get(const GetOptions(source: Source.server));
    return [for (final d in q.docs) ?_record(d.id, d.data())];
  });

  @override
  Future<void> register(
    String uid, {
    required String id,
    required String name,
    required String platform,
    required Uint8List publicKey,
    required Uint8List tag,
    required int tagVersion,
  }) => _guard(() async {
    await (await _devices(uid)).doc(id).set({
      'name': name,
      'platform': platform,
      'publicKey': Blob(publicKey),
      'tag': Blob(tag),
      'tagVersion': tagVersion,
      'added': FieldValue.serverTimestamp(),
      'lastSeen': FieldValue.serverTimestamp(),
    });
  });

  @override
  Future<void> seen(String uid, String id, {Uint8List? tag, int? tagVersion}) => _guard(() async {
    await (await _devices(uid)).doc(id).update({
      'lastSeen': FieldValue.serverTimestamp(),
      if (tag != null) 'tag': Blob(tag),
      'tagVersion': ?tagVersion,
    });
  });

  @override
  Future<void> signedOut(String uid, String id, {required Uint8List proof, required int keyVersion}) =>
      _guard(() async {
        await (await _devices(uid)).doc(id).update(_removal(proof, keyVersion));
      });

  static Map<String, Object> _removal(Uint8List proof, int keyVersion) => {
    'removed': true,
    'removedAt': FieldValue.serverTimestamp(),
    'removalProof': Blob(proof),
    'removalVersion': keyVersion,
    // A removed phone keeps no new key.
    'rekeyVersion': FieldValue.delete(),
    'rekeyFrom': FieldValue.delete(),
    'rekeyBox': FieldValue.delete(),
  };

  @override
  Future<void> rotate(String uid, KeyRotationPlan plan) => _guard(() async {
    final vault = await _vault(uid);
    final devices = await _devices(uid);
    await FirebaseFirestore.instance.runTransaction((tx) async {
      final now = await tx.get(vault);
      if (!now.exists || versionOf(now.data()) != plan.fromVersion) throw const KeyRotationConflict();
      tx.update(vault, {
        'recovery': Blob(plan.recoveryBox),
        'keyVersion': plan.toVersion,
        'keyCheck': Blob(plan.keyCheck),
        'sessionCheck': Blob(plan.sessionCheck),
        'updated': FieldValue.serverTimestamp(),
      });
      for (final e in plan.rekeys.entries) {
        tx.update(devices.doc(e.key), {
          'rekeyVersion': plan.toVersion,
          'rekeyFrom': Blob(e.value.from),
          'rekeyBox': Blob(e.value.box),
          'tag': Blob(e.value.tag),
          'tagVersion': plan.toVersion,
        });
      }
      for (final e in plan.removals.entries) {
        tx.update(devices.doc(e.key), _removal(e.value, plan.fromVersion));
      }
    });
  });

  @override
  Future<void> deleteAll(String uid) => _guard(() async {
    for (final d in (await (await _devices(uid)).get()).docs) {
      await d.reference.delete();
    }
  });

  static DeviceRecord? _record(String id, Map<String, dynamic> data) {
    final key = data['publicKey'], tag = data['tag'], tagVersion = data['tagVersion'];
    if (key is! Blob || tag is! Blob || tagVersion is! int) return null;
    DateTime? time(Object? t) => t is Timestamp ? t.toDate() : null;
    Uint8List? bytes(Object? b) => b is Blob ? b.bytes : null;
    return DeviceRecord(
      id: id,
      name: data['name'] is String ? data['name'] as String : 'A phone',
      platform: data['platform'] is String ? data['platform'] as String : '',
      publicKey: key.bytes,
      tag: tag.bytes,
      tagVersion: tagVersion,
      // Just written, no server time yet: now.
      added: time(data['added']) ?? DateTime.now(),
      lastSeen: time(data['lastSeen']) ?? DateTime.now(),
      removed: data['removed'] == true,
      removedAt: time(data['removedAt']),
      removalProof: bytes(data['removalProof']),
      removalVersion: data['removalVersion'] is int ? data['removalVersion'] as int : null,
      rekeyVersion: data['rekeyVersion'] is int ? data['rekeyVersion'] as int : null,
      rekeyFrom: bytes(data['rekeyFrom']),
      rekeyBox: bytes(data['rekeyBox']),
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
