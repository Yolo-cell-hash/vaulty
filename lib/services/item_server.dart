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

/// The server couldn't be reached. Sync tries again by itself when the
/// connection comes back.
class SyncOffline extends AccountError {
  const SyncOffline() : super('Offline. Changes will sync when you’re back online.');
}

/// Another phone uploaded this item first. Sync again to pick its copy up.
class ItemConflict implements Exception {
  const ItemConflict(this.itemId);
  final String itemId;

  @override
  String toString() => 'ItemConflict($itemId)';
}

/// One reading of the change feed: every item the account has, as the
/// server's listener last saw them.
class RemoteSnapshot {
  const RemoteSnapshot({required this.items, required this.fromServer, this.changed = 0});

  /// Tombstones included.
  final List<RemoteItem> items;

  /// False while the listener only has its offline cache. A cached reading
  /// can be stale, and a stale reading could look like a delete, so sync only
  /// trusts readings from the server.
  final bool fromServer;

  /// How many items changed since the last reading.
  final int changed;
}

/// Where sealed items live: `vaults/{uid}/items/{itemId}`. Rules: firestore.rules.
abstract interface class ItemServer {
  /// Every item the account has, tombstones included.
  Future<List<RemoteItem>> items(String uid);

  /// The change feed: a reading now, then one each time an item changes on
  /// the server or the connection comes and goes. Errors are [AccountError]s.
  Stream<RemoteSnapshot> watch(String uid);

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
  Stream<RemoteSnapshot> watch(String uid) async* {
    final items = await _guard(() => _items(uid));
    // Metadata changes too, so going offline and coming back are both seen.
    yield* items
        .snapshots(includeMetadataChanges: true)
        .map(
          (s) => RemoteSnapshot(
            items: [for (final d in s.docs) ?_item(d.id, d.data())],
            fromServer: !s.metadata.isFromCache && !s.metadata.hasPendingWrites,
            changed: s.docChanges.length,
          ),
        )
        .handleError((Object e) => throw _error(e as FirebaseException), test: (e) => e is FirebaseException);
  }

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
    // Sweeps until a read finds nothing, in case another phone's write landed
    // during the sweep.
    for (var round = 0; round < 5; round++) {
      final docs = (await (await _items(uid)).get()).docs;
      if (docs.isEmpty) return;
      for (final d in docs) {
        await d.reference.delete();
      }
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
      throw _error(e);
    }
  }

  static AccountError _error(FirebaseException e) => switch (e.code) {
    'unavailable' || 'deadline-exceeded' => const SyncOffline(),
    'permission-denied' || 'unauthenticated' => const AccountError('Your sign-in has expired. Sign in again.'),
    _ => const AccountError('Something went wrong with your backup. Try again in a moment.'),
  };
}
