import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/memory.dart';
import 'backup_service.dart';
import 'item_server.dart';
import 'vault_keys.dart';

/// Encrypted backup and restore of items (phase 1 of the online plan).
///
/// Every item is sealed on the phone before it leaves (KEYS.md): its content
/// under its own random item key, with the item id and version in the
/// associated data, and the item key under the vault key. The server keeps
/// both boxes and a version number, nothing it can read.
///
/// One pass compares three things for each item: this phone's copy, the
/// server's, and the ledger, which remembers the version this phone last
/// agreed with the server. The ledger is what tells a delete on this phone
/// apart from an item another phone added. Where both phones changed an item,
/// the later edit wins; keeping the other as a conflict copy comes with the
/// change feed in phase 2. Photos stay on the phone for now.
class ItemSync {
  ItemSync({
    required this.server,
    required this.local,
    required this.ledger,
    Future<Uint8List?> Function(String)? vaultKey,
    Future<Uint8List?> Function(String)? previousKey,
    Future<void> Function(String)? forgetPreviousKey,
  }) : _vaultKey = vaultKey ?? VaultKeyStore.deviceKey,
       _previousKey = previousKey ?? VaultKeyStore.previousKey,
       _forgetPreviousKey = forgetPreviousKey ?? VaultKeyStore.forgetPreviousKey;

  final ItemServer server;
  final SyncLocal local;
  final SyncLedger ledger;
  final Future<Uint8List?> Function(String uid) _vaultKey;

  /// The vault key from before the last removal (KEYS.md, "Removing a
  /// phone"). An item still sealed under it is re-encrypted under a fresh item
  /// key and the current vault key, and the old key is dropped once none is
  /// left.
  final Future<Uint8List?> Function(String uid) _previousKey;
  final Future<void> Function(String uid) _forgetPreviousKey;

  /// Content format inside an item box. A later format can be told apart.
  static const contentFormat = 1;

  /// Largest content box sent; firestore.rules has the same limit.
  static const maxBox = 256 * 1024;

  /// Brings the server and this phone into step for account [uid]. Throws
  /// [StateError] when this phone doesn't hold the vault key.
  Future<SyncResult> sync(String uid) async {
    final vaultKey = await _vaultKey(uid);
    if (vaultKey == null) throw StateError('No vault key on this phone');
    final previous = await _previousKey(uid);
    var result = await _pass(uid, vaultKey, previous);
    // Another phone wrote an item between our read and our write: read again
    // and go once more, which picks its copy up.
    if (result.conflicts > 0) result = result.then(await _pass(uid, vaultKey, previous));
    if (previous != null && result.staleLeft == 0 && result.conflicts == 0) await _forgetPreviousKey(uid);
    return result;
  }

  Future<SyncResult> _pass(String uid, Uint8List vaultKey, Uint8List? previous) async {
    final remote = {for (final r in await server.items(uid)) r.id: r};
    final mine = {for (final m in await local.items()) m.id: m};
    final known = await ledger.entries(uid);

    var uploaded = 0, deletedThere = 0, unreadable = 0, tooLarge = 0, conflicts = 0, reencrypted = 0, staleLeft = 0;
    final changed = <Memory>[];
    final removed = <String>[];
    final agreed = <String, LedgerEntry?>{};

    /// True once the server has this copy.
    Future<bool> upload(Memory m, RemoteItem? previous, Uint8List? itemKey) async {
      final version = (previous?.version ?? 0) + 1;
      final key = itemKey ?? VaultCrypto.newKey();
      final box = await VaultCrypto.sealItem(encode(m), key, uid: uid, itemId: m.id, itemVersion: version);
      if (box.length > maxBox) {
        tooLarge++;
        return false;
      }
      final item = RemoteItem(
        id: m.id,
        version: version,
        keyBox: await VaultCrypto.sealItemKey(key, vaultKey, uid: uid, itemId: m.id),
        box: box,
      );
      try {
        await server.put(uid, item, previousVersion: previous?.version);
      } on ItemConflict {
        conflicts++;
        return false;
      }
      uploaded++;
      agreed[m.id] = LedgerEntry(version: version, updated: m.updatedAt);
      return true;
    }

    /// Sealed under the old vault key: a fresh item key and the current vault
    /// key, so a removed phone's copy of the old key opens nothing new.
    Future<void> reencrypt(Memory m, RemoteItem r) async {
      if (await upload(m, r, null)) {
        uploaded--;
        reencrypted++;
      } else {
        staleLeft++;
      }
    }

    Future<void> tombstone(RemoteItem previous) async {
      try {
        await server.put(
          uid,
          RemoteItem.deleted(id: previous.id, version: previous.version + 1),
          previousVersion: previous.version,
        );
      } on ItemConflict {
        conflicts++;
        return;
      }
      deletedThere++;
      agreed[previous.id] = null;
    }

    for (final id in {...remote.keys, ...mine.keys, ...known.keys}) {
      final r = remote[id], m = mine[id], e = known[id];

      if (r == null) {
        // The server has never had it, or no longer does: send this copy.
        if (m != null) {
          await upload(m, null, null);
        } else if (e != null) {
          agreed[id] = null;
        }
        continue;
      }

      if (r.deleted) {
        if (m == null) {
          if (e != null) agreed[id] = null;
        } else if (e != null && e.version < r.version && !_newer(m.updatedAt, e.updated)) {
          // Deleted on another phone, and not changed here since: delete here.
          removed.add(id);
          agreed[id] = null;
        } else {
          // Changed here after the delete, or never synced: this copy stays.
          await upload(m, r, null);
        }
        continue;
      }

      ({Memory memory, Uint8List itemKey})? theirs;
      var stale = false;
      try {
        theirs = await _open(uid, vaultKey, r);
      } on SealError {
        if (previous != null) {
          try {
            theirs = await _open(uid, previous, r);
            stale = true;
          } on SealError {
            theirs = null;
          }
        }
      }
      if (theirs == null) {
        // Not ours to judge: leave it as it is on both sides.
        unreadable++;
        continue;
      }

      if (m == null) {
        if (e != null && e.version == r.version) {
          // Deleted on this phone, and nobody changed it since. The tombstone
          // also clears the old-key copy.
          await tombstone(r);
        } else {
          // New from another phone, or edited there after this phone deleted it.
          changed.add(theirs.memory);
          agreed[id] = LedgerEntry(version: r.version, updated: theirs.memory.updatedAt);
          if (stale) await reencrypt(theirs.memory, r);
        }
      } else if (_newer(m.updatedAt, theirs.memory.updatedAt)) {
        // Never reuse an item key the old vault key could open.
        if (stale) {
          await reencrypt(m, r);
        } else {
          await upload(m, r, theirs.itemKey);
        }
      } else if (_newer(theirs.memory.updatedAt, m.updatedAt)) {
        changed.add(theirs.memory);
        agreed[id] = LedgerEntry(version: r.version, updated: theirs.memory.updatedAt);
        if (stale) await reencrypt(theirs.memory, r);
      } else {
        if (e?.version != r.version) agreed[id] = LedgerEntry(version: r.version, updated: m.updatedAt);
        if (stale) await reencrypt(m, r);
      }
    }

    if (changed.isNotEmpty || removed.isNotEmpty) await local.apply(changed: changed, removed: removed);
    for (final a in agreed.entries) {
      await ledger.record(uid, a.key, a.value);
    }
    return SyncResult(
      uploaded: uploaded,
      deletedThere: deletedThere,
      restored: changed.length,
      deletedHere: removed.length,
      unreadable: unreadable,
      tooLarge: tooLarge,
      conflicts: conflicts,
      reencrypted: reencrypted,
      staleLeft: staleLeft,
    );
  }

  Future<({Memory memory, Uint8List itemKey})> _open(String uid, Uint8List vaultKey, RemoteItem r) async {
    final itemKey = await VaultCrypto.openItemKey(r.keyBox!, vaultKey, uid: uid, itemId: r.id);
    final content = await VaultCrypto.openItem(r.box!, itemKey, uid: uid, itemId: r.id, itemVersion: r.version);
    final memory = decode(content);
    // The associated data already binds the id; a mismatch means a bad writer.
    if (memory == null || memory.id != r.id) throw const SealError();
    return (memory: memory, itemKey: itemKey);
  }

  /// An item's content before sealing: the backup file's JSON for one memory,
  /// without photos.
  @visibleForTesting
  static Uint8List encode(Memory m) =>
      utf8.encode(jsonEncode({'format': contentFormat, 'memory': VaultBackup.memoryToJson(m, const {})}));

  @visibleForTesting
  static Memory? decode(List<int> content) {
    try {
      final root = jsonDecode(utf8.decode(content)) as Map<String, dynamic>;
      if (root['format'] != contentFormat) return null;
      return VaultBackup.memoryFromJson(root['memory'] as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  /// Compared to the second: that's what the phone's database keeps.
  static bool _newer(DateTime a, DateTime b) => _seconds(a) > _seconds(b);
  static int _seconds(DateTime d) => d.toUtc().millisecondsSinceEpoch ~/ 1000;
}

/// This phone's side of sync.
abstract interface class SyncLocal {
  /// Every item, archived ones included.
  Future<List<Memory>> items();

  /// Saves copies from the server as they are (keeping their edit times and
  /// this phone's photos) and removes items deleted on another phone.
  Future<void> apply({required List<Memory> changed, required List<String> removed});
}

/// The version of each item this phone last agreed with the server, per account.
abstract interface class SyncLedger {
  Future<Map<String, LedgerEntry>> entries(String uid);

  /// Null forgets the item.
  Future<void> record(String uid, String itemId, LedgerEntry? entry);
}

class LedgerEntry {
  const LedgerEntry({required this.version, required this.updated});

  final int version;

  /// When the agreed copy was last edited.
  final DateTime updated;
}

class SyncResult {
  const SyncResult({
    this.uploaded = 0,
    this.deletedThere = 0,
    this.restored = 0,
    this.deletedHere = 0,
    this.unreadable = 0,
    this.tooLarge = 0,
    this.conflicts = 0,
    this.reencrypted = 0,
    this.staleLeft = 0,
  });

  /// New copies sent to the server.
  final int uploaded;

  /// Deletes on this phone passed on to the server.
  final int deletedThere;

  /// Copies from the server saved on this phone.
  final int restored;

  /// Items deleted on another phone and removed here.
  final int deletedHere;

  /// Server items that didn't open with this vault key; left alone.
  final int unreadable;

  /// Items too big to send.
  final int tooLarge;

  /// Items another phone wrote first, still to pick up.
  final int conflicts;

  /// Items moved from the old vault key to the current one after a removal.
  final int reencrypted;

  /// Items still under the old vault key (too big, or another phone wrote
  /// first); the old key stays until there are none.
  final int staleLeft;

  /// This pass followed by [next], the retry after a conflict.
  SyncResult then(SyncResult next) => SyncResult(
    uploaded: uploaded + next.uploaded,
    deletedThere: deletedThere + next.deletedThere,
    restored: restored + next.restored,
    deletedHere: deletedHere + next.deletedHere,
    unreadable: next.unreadable,
    tooLarge: next.tooLarge,
    conflicts: next.conflicts,
    reencrypted: reencrypted + next.reencrypted,
    staleLeft: next.staleLeft,
  );
}
