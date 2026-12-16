import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'account_service.dart';
import 'firebase_app.dart';

/// One item as the server keeps it: sealed boxes it can't open, plus the
/// version, which it can see (KEYS.md, "What the server can learn").
///
/// A deleted item is a tombstone: its version and nothing else, so other
/// phones learn it's gone. Purging old tombstones (30 days in the plan) is a
/// server task still to come.
class RemoteItem {
  const RemoteItem({required this.id, required this.version, this.keyBox, this.box})
    : assert((keyBox == null) == (box == null));

  const RemoteItem.deleted({required this.id, required this.version}) : keyBox = null, box = null;

  final String id;

  /// Starts at 1 and goes up by one with each upload, new copy or tombstone.
  final int version;

  /// The item key sealed under the vault key.
  final Uint8List? keyBox;

  /// This version's content sealed under the item key.
  final Uint8List? box;

  bool get deleted => box == null;
}

/// Another phone uploaded this item first. Sync again to pick its copy up.
class ItemConflict implements Exception {
  const ItemConflict(this.itemId);
  final String itemId;

  @override
  String toString() => 'ItemConflict($itemId)';
}

/// Where sealed items live: `vaults/{uid}/items/{itemId}`. Rules: firestore.rules.
abstract interface class ItemServer {
  /// Every item the account has, tombstones included.
  Future<List<RemoteItem>> items(String uid);

  /// Writes [item] if the server still holds [previousVersion] (null: no item
  /// yet). Throws [ItemConflict] otherwise.
  Future<void> put(String uid, RemoteItem item, {required int? previousVersion});

  /// Every item, when the account is deleted.
  Future<void> deleteAll(String uid);
}

/// Cloud Firestore, next to the vault record in asia-south1.
class FirestoreItemServer implements ItemServer {
  const FirestoreItemServer();

  Future<CollectionReference<Map<String, dynamic>>> _items(String uid) async {
    await startFirebase();
    return FirebaseFirestore.instance.collection('vaults').doc(uid).collection('items');
  }

  @override
  Future<List<RemoteItem>> items(String uid) => _guard(() async {
    // From the server: a stale cached copy could look like a delete.
    final snap = await (await _items(uid)).get(const GetOptions(source: Source.server));
    return [for (final d in snap.docs) ?_item(d.id, d.data())];
  });

  @override
  Future<void> put(String uid, RemoteItem item, {required int? previousVersion}) => _guard(() async {
    final doc = (await _items(uid)).doc(item.id);
    await FirebaseFirestore.instance.runTransaction((tx) async {
      final now = await tx.get(doc);
      final version = now.data()?['version'];
      if ((now.exists ? version : null) != previousVersion) throw ItemConflict(item.id);
      tx.set(doc, {
        'version': item.version,
        'updated': FieldValue.serverTimestamp(),
        'deleted': item.deleted,
        if (!item.deleted) ...{'key': Blob(item.keyBox!), 'box': Blob(item.box!)},
      });
    });
  });

  @override
  Future<void> deleteAll(String uid) => _guard(() async {
    for (final d in (await (await _items(uid)).get()).docs) {
      await d.reference.delete();
    }
  });

  static RemoteItem? _item(String id, Map<String, dynamic> data) {
    final version = data['version'];
    if (version is! int) return null;
    if (data['deleted'] == true) return RemoteItem.deleted(id: id, version: version);
    final key = data['key'], box = data['box'];
    if (key is! Blob || box is! Blob) return null;
    return RemoteItem(id: id, version: version, keyBox: key.bytes, box: box.bytes);
  }

  static Future<T> _guard<T>(Future<T> Function() job) async {
    try {
      return await job();
    } on FirebaseException catch (e) {
      throw AccountError(switch (e.code) {
        'unavailable' || 'deadline-exceeded' => 'Couldn’t reach Vaulty. Check your connection and try again.',
        'permission-denied' || 'unauthenticated' => 'Your sign-in has expired. Sign in again.',
        _ => 'Something went wrong with your backup. Try again in a moment.',
      });
    }
  }
}
