import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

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
/// apart from an item another phone added, and an edit here from an edit
/// there. Where both phones changed an item since they last agreed, nothing is
/// thrown away: the server's copy keeps the item, and this phone's copy
/// becomes a new item marked as a conflict copy, which goes up like any other
/// so every phone shows both until the person picks (phase 2). Photos stay on
/// the phone for now.
class ItemSync {
  ItemSync({
    required this.server,
    required this.local,
    required this.ledger,
    Future<Uint8List?> Function(String)? vaultKey,
    String Function()? newId,
    DateTime Function()? clock,
  }) : _vaultKey = vaultKey ?? VaultKeyStore.deviceKey,
       _newId = newId ?? const Uuid().v4,
       _clock = clock ?? DateTime.now;

  final ItemServer server;
  final SyncLocal local;
  final SyncLedger ledger;
  final Future<Uint8List?> Function(String uid) _vaultKey;
  final String Function() _newId;
  final DateTime Function() _clock;

  /// Content format inside an item box. A later format can be told apart.
  static const contentFormat = 1;

  /// Largest content box sent; firestore.rules has the same limit.
  static const maxBox = 256 * 1024;

  /// Brings the server and this phone into step for account [uid]. Throws
  /// [StateError] when this phone doesn't hold the vault key.
  ///
  /// [remote] is the change feed's latest reading from the server, which saves
  /// reading every item again; without it the pass reads them itself.
  Future<SyncResult> sync(String uid, {List<RemoteItem>? remote}) async {
    final vaultKey = await _vaultKey(uid);
    if (vaultKey == null) throw StateError('No vault key on this phone');
    var result = await _pass(uid, vaultKey, remote);
    // Another phone wrote an item between our read and our write: read again
    // from the server (the feed may be behind) and go once more, which picks
    // its copy up, as a conflict copy if this phone changed it too.
    if (result.conflicts > 0) result = result.then(await _pass(uid, vaultKey, null));
    return result;
  }

  Future<SyncResult> _pass(String uid, Uint8List vaultKey, List<RemoteItem>? given) async {
    final known = await ledger.entries(uid);
    var remote = {for (final r in given ?? await server.items(uid)) r.id: r};
    // A feed reading older than what this phone last agreed (from before our
    // own write reached the listener): read the server instead.
    if (given != null && remote.values.any((r) => r.version < (known[r.id]?.version ?? 0))) {
      remote = {for (final r in await server.items(uid)) r.id: r};
    }
    final mine = {for (final m in await local.items()) m.id: m};
    final marks = await local.conflicts();

    var uploaded = 0, deletedThere = 0, unreadable = 0, tooLarge = 0, conflicts = 0, copies = 0;
    final changed = <Memory>[];
    final removed = <String>[];
    final marksOut = <String, ConflictMark?>{};
    final seen = <String, DateTime?>{};
    final agreed = <String, LedgerEntry?>{};

    Future<void> upload(Memory m, RemoteItem? previous, Uint8List? itemKey, ConflictMark? mark) async {
      final version = (previous?.version ?? 0) + 1;
      final key = itemKey ?? VaultCrypto.newKey();
      final box = await VaultCrypto.sealItem(
        encode(m, conflict: mark),
        key,
        uid: uid,
        itemId: m.id,
        itemVersion: version,
      );
      if (box.length > maxBox) {
        tooLarge++;
        return;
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
        return;
      }
      uploaded++;
      agreed[m.id] = LedgerEntry(version: version, updated: m.updatedAt);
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

    /// Saves the server's copy here, unless this phone's copy changes while
    /// the pass runs.
    void take(String id, Memory? m, RemoteItem r, ({Memory memory, ConflictMark? conflict, Uint8List itemKey}) theirs) {
      changed.add(theirs.memory);
      marksOut[id] = theirs.conflict;
      seen[id] = m?.updatedAt;
      agreed[id] = LedgerEntry(version: r.version, updated: theirs.memory.updatedAt);
    }

    for (final id in {...remote.keys, ...mine.keys, ...known.keys}) {
      final r = remote[id], m = mine[id], e = known[id];

      if (r == null) {
        // The server has never had it, or no longer does: send this copy.
        if (m != null) {
          await upload(m, null, null, marks[id]);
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
          marksOut[id] = null;
          seen[id] = m.updatedAt;
          agreed[id] = null;
        } else {
          // Changed here after the delete, or never synced: this copy stays.
          await upload(m, r, null, marks[id]);
        }
        continue;
      }

      // Neither side changed since they last agreed: nothing to open.
      if (m != null && e != null && e.version == r.version && !_newer(m.updatedAt, e.updated)) continue;

      final ({Memory memory, ConflictMark? conflict, Uint8List itemKey})? theirs;
      try {
        theirs = await _open(uid, vaultKey, r);
      } on SealError {
        // Not ours to judge: leave it as it is on both sides.
        unreadable++;
        continue;
      }

      if (m == null) {
        if (e != null && e.version == r.version) {
          // Deleted on this phone, and nobody changed it since.
          await tombstone(r);
        } else {
          // New from another phone, or edited there after this phone deleted it.
          take(id, null, r, theirs);
        }
        continue;
      }

      if (listEquals(_body(m, marks[id]), _body(theirs.memory, theirs.conflict))) {
        // The same item both sides, at most a different edit time.
        if (_newer(theirs.memory.updatedAt, m.updatedAt)) {
          take(id, m, r, theirs);
        } else if (e?.version != r.version || _newer(m.updatedAt, e!.updated)) {
          agreed[id] = LedgerEntry(version: r.version, updated: m.updatedAt);
        }
        continue;
      }

      final changedHere = e == null || _newer(m.updatedAt, e.updated);
      final changedThere = e == null || e.version != r.version;
      if (!changedThere) {
        await upload(m, r, theirs.itemKey, marks[id]);
      } else if (!changedHere) {
        take(id, m, r, theirs);
      } else {
        // Both phones changed it. The server's copy keeps the item; this
        // phone's becomes a conflict copy, so neither edit is lost.
        take(id, m, r, theirs);
        // The copy's id comes from this edit and the server version it met,
        // so a pass that stopped after uploading the copy makes the same one
        // again. Once the server has it, it comes back like any new item.
        final copyId = conflictCopyId(id, m.updatedAt, r.version);
        if (remote.containsKey(copyId)) continue;
        final copy = _copyOf(m, copyId);
        final mark = ConflictMark(originalId: id, madeAt: _clock());
        changed.add(copy);
        marksOut[copy.id] = mark;
        seen[copy.id] = null;
        copies++;
        await upload(copy, null, null, mark);
      }
    }

    final skipped = changed.isEmpty && removed.isEmpty
        ? const <String>{}
        : await local.apply(changed: changed, removed: removed, marks: marksOut, seen: seen);
    for (final a in agreed.entries) {
      // Edited here while the pass ran: the next pass compares again.
      if (skipped.contains(a.key)) continue;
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
      conflictCopies: copies,
    );
  }

  Future<({Memory memory, ConflictMark? conflict, Uint8List itemKey})> _open(
    String uid,
    Uint8List vaultKey,
    RemoteItem r,
  ) async {
    final itemKey = await VaultCrypto.openItemKey(r.keyBox!, vaultKey, uid: uid, itemId: r.id);
    final content = await VaultCrypto.openItem(r.box!, itemKey, uid: uid, itemId: r.id, itemVersion: r.version);
    final opened = decodeItem(content);
    // The associated data already binds the id; a mismatch means a bad writer.
    if (opened == null || opened.memory.id != r.id) throw const SealError();
    return (memory: opened.memory, conflict: opened.conflict, itemKey: itemKey);
  }

  /// The id of the conflict copy made from this phone's version of [itemId],
  /// edited at [edited], when the server had moved on to [serverVersion].
  @visibleForTesting
  static String conflictCopyId(String itemId, DateTime edited, int serverVersion) => const Uuid().v5(
    Namespace.url.value,
    'https://vaulty.invalid/conflict-copy/$itemId/${edited.toUtc().millisecondsSinceEpoch ~/ 1000}/$serverVersion',
  );

  /// This phone's copy under [id], for a conflict copy. Its photos stay with
  /// the original, and its detail rows get ids of their own.
  Memory _copyOf(Memory m, String id) => Memory(
    id: id,
    title: m.title,
    rawContent: m.rawContent,
    category: m.category,
    isSensitive: m.isSensitive,
    expiryDate: m.expiryDate,
    recurrence: m.recurrence,
    reminderOffsets: m.reminderOffsets,
    reminderMinutes: m.reminderMinutes,
    remind: m.remind,
    isArchived: m.isArchived,
    createdAt: m.createdAt,
    updatedAt: m.updatedAt,
    metadata: [for (final e in m.metadata) MetaEntry(id: _newId(), key: e.key, value: e.value)],
    tags: m.tags,
  );

  /// An item's content before sealing: the backup file's JSON for one memory,
  /// without photos, and its conflict mark when it's a conflict copy. Phones
  /// from before conflict copies read the memory and ignore the mark.
  @visibleForTesting
  static Uint8List encode(Memory m, {ConflictMark? conflict}) => utf8.encode(
    jsonEncode({
      'format': contentFormat,
      'memory': VaultBackup.memoryToJson(m, const {}),
      if (conflict != null) 'conflict': conflict.toJson(),
    }),
  );

  /// The reverse of [encode]; null for a format this build doesn't know. The
  /// view-only website opens items with it too.
  static Memory? decode(List<int> content) => decodeItem(content)?.memory;

  @visibleForTesting
  static ({Memory memory, ConflictMark? conflict})? decodeItem(List<int> content) {
    try {
      final root = jsonDecode(utf8.decode(content)) as Map<String, dynamic>;
      if (root['format'] != contentFormat) return null;
      return (
        memory: VaultBackup.memoryFromJson(root['memory'] as Map<String, dynamic>),
        conflict: ConflictMark.fromJson(root['conflict']),
      );
    } on Object {
      return null;
    }
  }

  /// What two copies are compared on: everything but the edit time.
  static Uint8List _body(Memory m, ConflictMark? mark) => encode(
    m.copyWith(updatedAt: DateTime.utc(2000), attachments: const []),
    conflict: mark,
  );

  /// Compared to the second: that's what the phone's database keeps.
  static bool _newer(DateTime a, DateTime b) => _seconds(a) > _seconds(b);
  static int _seconds(DateTime d) => d.toUtc().millisecondsSinceEpoch ~/ 1000;
}

/// Marks an item as a conflict copy: two phones changed [originalId] before
/// either saw the other's edit, and this is the version that lost the race.
/// It travels inside the sealed box, so the server never sees it.
@immutable
class ConflictMark {
  const ConflictMark({required this.originalId, required this.madeAt});

  /// The item both phones changed, which kept the other version.
  final String originalId;

  /// When the conflict was found.
  final DateTime madeAt;

  Map<String, Object> toJson() => {'of': originalId, 'at': madeAt.toUtc().toIso8601String()};

  static ConflictMark? fromJson(Object? json) {
    if (json is! Map) return null;
    final of = json['of'], at = json['at'];
    if (of is! String || at is! String) return null;
    final when = DateTime.tryParse(at);
    return when == null ? null : ConflictMark(originalId: of, madeAt: when.toUtc());
  }

  @override
  bool operator ==(Object other) =>
      other is ConflictMark && other.originalId == originalId && other.madeAt.isAtSameMomentAs(madeAt);

  @override
  int get hashCode => Object.hash(originalId, madeAt.millisecondsSinceEpoch);
}

/// This phone's side of sync.
abstract interface class SyncLocal {
  /// Every item, archived ones included.
  Future<List<Memory>> items();

  /// Which items are conflict copies.
  Future<Map<String, ConflictMark>> conflicts();

  /// Saves copies from the server as they are (keeping their edit times and
  /// this phone's photos), sets or clears their conflict marks from [marks],
  /// and removes items deleted on another phone.
  ///
  /// [seen] holds each item's edit time when the pass read it (null: it
  /// wasn't here). An item edited here since is left alone, so an edit made
  /// while sync runs is never overwritten; its id is returned and the next
  /// pass compares it again.
  Future<Set<String>> apply({
    required List<Memory> changed,
    required List<String> removed,
    required Map<String, ConflictMark?> marks,
    required Map<String, DateTime?> seen,
  });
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
    this.conflictCopies = 0,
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

  /// Items both phones changed, kept as a conflict copy here.
  final int conflictCopies;

  /// This pass followed by [next], the retry after a conflict.
  SyncResult then(SyncResult next) => SyncResult(
    uploaded: uploaded + next.uploaded,
    deletedThere: deletedThere + next.deletedThere,
    restored: restored + next.restored,
    deletedHere: deletedHere + next.deletedHere,
    unreadable: next.unreadable,
    tooLarge: next.tooLarge,
    conflicts: next.conflicts,
    conflictCopies: conflictCopies + next.conflictCopies,
  );
}
