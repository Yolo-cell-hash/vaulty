import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';

import 'firebase_app.dart';

/// Why a photo transfer didn't go through.
enum PhotoFailure {
  /// No connection, or the server didn't answer in time. Worth trying again.
  offline,

  /// The sign-in expired, or the rules refused the request.
  denied,

  /// The server's storage is full (the project's quota, not the person's).
  full,

  /// Anything else.
  other,
}

class PhotoServerException implements Exception {
  const PhotoServerException(this.failure, [this.detail]);

  final PhotoFailure failure;
  final String? detail;

  @override
  String toString() => 'PhotoServerException(${failure.name}${detail == null ? '' : ': $detail'})';
}

/// Where sealed photos live: one object per photo at `vaults/{uid}/photos/{photoId}`,
/// readable and writable only by that account (storage.rules). An object is
/// written once and never changed, because a photo never changes.
abstract interface class PhotoServer {
  /// Stores [sealed] as photo [photoId]. Succeeds when the same photo is
  /// already there, so a retry after a lost answer is safe.
  Future<void> put(String uid, String photoId, Uint8List sealed);

  /// The sealed photo, or null when the server has no such photo (yet). Refuses
  /// anything bigger than [maxBytes].
  Future<Uint8List?> get(String uid, String photoId, {required int maxBytes});

  /// Deletes one photo. A photo that's already gone counts as deleted.
  Future<void> delete(String uid, String photoId);

  /// Every photo, when the account is deleted.
  Future<void> deleteAll(String uid);

  /// Bytes of sealed photos the server holds for this account, as it counts
  /// them (`usage/{uid}`, kept by functions/index.js). 0 before the first.
  Future<int> usedBytes(String uid);

  /// [usedBytes], again each time it changes.
  Stream<int> watchUsedBytes(String uid);
}

/// Cloud Storage for Firebase (the project's default bucket).
class FirebasePhotoServer implements PhotoServer {
  const FirebasePhotoServer();

  static const _contentType = 'application/octet-stream';

  Future<Reference> _ref(String uid, [String? photoId]) async {
    await startFirebase();
    final storage = FirebaseStorage.instance
      // The SDK otherwise keeps retrying for minutes; PhotoSync retries itself
      // and finishes the rest on the next sync.
      ..setMaxUploadRetryTime(const Duration(seconds: 30))
      ..setMaxDownloadRetryTime(const Duration(seconds: 30))
      ..setMaxOperationRetryTime(const Duration(seconds: 30));
    final folder = storage.ref('vaults/$uid/photos');
    return photoId == null ? folder : folder.child(photoId);
  }

  @override
  Future<void> put(String uid, String photoId, Uint8List sealed) => _guard(() async {
    final ref = await _ref(uid, photoId);
    try {
      await ref.putData(sealed, SettableMetadata(contentType: _contentType));
    } on FirebaseException catch (e) {
      // The rules refuse to overwrite. If it's there at the same size, an
      // earlier try got through and only its answer was lost.
      if (e.code != 'unauthorized') rethrow;
      final there = await ref.getMetadata().then<FullMetadata?>((m) => m, onError: (Object _) => null);
      if (there?.size != sealed.length) rethrow;
    }
  });

  @override
  Future<Uint8List?> get(String uid, String photoId, {required int maxBytes}) => _guard(() async {
    try {
      return await (await _ref(uid, photoId)).getData(maxBytes);
    } on FirebaseException catch (e) {
      if (e.code == 'object-not-found') return null;
      rethrow;
    }
  });

  @override
  Future<void> delete(String uid, String photoId) => _guard(() async {
    try {
      await (await _ref(uid, photoId)).delete();
    } on FirebaseException catch (e) {
      if (e.code != 'object-not-found') rethrow;
    }
  });

  @override
  Future<void> deleteAll(String uid) => _guard(() async {
    final listed = await (await _ref(uid)).listAll();
    for (final item in listed.items) {
      try {
        await item.delete();
      } on FirebaseException catch (e) {
        if (e.code != 'object-not-found') rethrow;
      }
    }
  });

  static Future<DocumentReference<Map<String, dynamic>>> _usage(String uid) async {
    await startFirebase();
    return FirebaseFirestore.instance.collection('usage').doc(uid);
  }

  static int _bytes(DocumentSnapshot<Map<String, dynamic>> snap) {
    final bytes = snap.data()?['bytes'];
    return bytes is num ? bytes.toInt() : 0;
  }

  @override
  Future<int> usedBytes(String uid) =>
      _guard(() async => _bytes(await (await _usage(uid)).get(const GetOptions(source: Source.server))));

  @override
  Stream<int> watchUsedBytes(String uid) async* {
    yield* (await _usage(uid)).snapshots().map(_bytes);
  }

  static Future<T> _guard<T>(Future<T> Function() job) async {
    try {
      return await job();
    } on FirebaseException catch (e) {
      throw PhotoServerException(failureFor(e.code), e.code);
    }
  }

  /// Storage's error codes, sorted by what Vaulty does about them.
  static PhotoFailure failureFor(String code) => switch (code) {
    'retry-limit-exceeded' || 'canceled' || 'unavailable' || 'deadline-exceeded' => PhotoFailure.offline,
    'unauthenticated' || 'unauthorized' || 'permission-denied' => PhotoFailure.denied,
    'quota-exceeded' => PhotoFailure.full,
    _ => PhotoFailure.other,
  };
}
