import 'dart:async';
import 'dart:typed_data';

import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/item_server.dart';
import 'package:vaulty/services/item_sync.dart';

/// One phone: its items (with edit times kept to the second, like its
/// database), its conflict marks, its ledger, and the vault key.
class FakePhone implements SyncLocal {
  FakePhone(this.server, this.vaultKey, {this.name = 'phone'});

  final ItemServer server;
  final Uint8List? vaultKey;
  final String name;
  final mine = <String, Memory>{};
  final marks = <String, ConflictMark>{};
  final ledger = FakeLedger();
  var _ids = 0;

  /// Runs just before sync saves what it found: an edit made mid-sync.
  void Function()? beforeApply;

  void put(Memory m) => mine[m.id] = m.copyWith(updatedAt: toSecond(m.updatedAt));

  ItemSync syncer() => ItemSync(
    server: server,
    local: this,
    ledger: ledger,
    vaultKey: (_) async => vaultKey,
    newId: () => '$name-copy-${++_ids}',
    clock: () => DateTime.utc(2026, 12, 16, 12),
  );

  Future<SyncResult> sync(String uid, {List<RemoteItem>? remote}) => syncer().sync(uid, remote: remote);

  /// Conflict copies on this phone, by the item they're a copy of.
  Map<String, List<Memory>> get copies {
    final out = <String, List<Memory>>{};
    for (final e in marks.entries) {
      out.putIfAbsent(e.value.originalId, () => []).add(mine[e.key]!);
    }
    return out;
  }

  @override
  Future<List<Memory>> items() async => mine.values.toList();

  @override
  Future<Map<String, ConflictMark>> conflicts() async => {...marks};

  @override
  Future<Set<String>> apply({
    required List<Memory> changed,
    required List<String> removed,
    required Map<String, ConflictMark?> marks,
    required Map<String, DateTime?> seen,
  }) async {
    final hook = beforeApply;
    beforeApply = null;
    hook?.call();
    final skipped = {
      for (final id in seen.keys)
        if (mine[id]?.updatedAt.millisecondsSinceEpoch != seen[id]?.millisecondsSinceEpoch) id,
    };
    for (final m in changed) {
      if (!skipped.contains(m.id)) put(m);
    }
    for (final id in removed) {
      if (!skipped.contains(id)) mine.remove(id);
    }
    for (final e in marks.entries) {
      if (skipped.contains(e.key)) continue;
      final mark = e.value;
      mark == null ? this.marks.remove(e.key) : this.marks[e.key] = mark;
    }
    return skipped;
  }

  static DateTime toSecond(DateTime d) =>
      DateTime.fromMillisecondsSinceEpoch(d.toUtc().millisecondsSinceEpoch ~/ 1000 * 1000, isUtc: true);
}

class FakeLedger implements SyncLedger {
  final rows = <String, Map<String, LedgerEntry>>{};

  @override
  Future<Map<String, LedgerEntry>> entries(String uid) async => {...?rows[uid]};

  @override
  Future<void> record(String uid, String itemId, LedgerEntry? entry) async {
    final mine = rows.putIfAbsent(uid, () => {});
    entry == null ? mine.remove(itemId) : mine[itemId] = entry;
  }
}

/// Keeps versions as firestore.rules does: a new item starts at 1, each write
/// adds exactly one, and a write over a version it didn't see is refused.
/// Its change feed sends a reading after every write, like a Firestore
/// listener, and can be taken offline.
class FakeItemServer implements ItemServer {
  final stored = <String, Map<String, RemoteItem>>{};
  var writes = 0, reads = 0;
  Future<void> Function()? beforeNextPut;

  /// While true, reads and writes fail as offline, and feeds send readings
  /// from the cache only.
  bool offline = false;
  final _feeds = <String, List<StreamController<RemoteSnapshot>>>{};

  int listeners(String uid) => _feeds[uid]?.length ?? 0;

  @override
  Future<List<RemoteItem>> items(String uid) async {
    if (offline) throw const SyncOffline();
    reads++;
    return [...?stored[uid]?.values];
  }

  @override
  Stream<RemoteSnapshot> watch(String uid) {
    late final StreamController<RemoteSnapshot> c;
    c = StreamController<RemoteSnapshot>(
      onListen: () {
        _feeds.putIfAbsent(uid, () => []).add(c);
        c.add(_reading(uid, changed: stored[uid]?.length ?? 0));
      },
      onCancel: () => _feeds[uid]?.remove(c),
    );
    return c.stream;
  }

  RemoteSnapshot _reading(String uid, {required int changed}) =>
      RemoteSnapshot(items: [...?stored[uid]?.values], fromServer: !offline, changed: changed);

  /// Sends every listener of [uid] a reading, as the connection changes.
  void announce(String uid, {int changed = 0}) {
    for (final c in [...?_feeds[uid]]) {
      c.add(_reading(uid, changed: changed));
    }
  }

  /// Breaks every feed of [uid] with [error].
  void fail(String uid, Object error) {
    for (final c in [...?_feeds[uid]]) {
      c.addError(error);
    }
  }

  @override
  Future<void> put(String uid, RemoteItem item, {required int? previousVersion}) async {
    final hook = beforeNextPut;
    beforeNextPut = null;
    await hook?.call();
    if (offline) throw const SyncOffline();
    final now = stored[uid]?[item.id];
    if (now?.version != previousVersion) throw ItemConflict(item.id);
    if (item.version != (now?.version ?? 0) + 1) throw StateError('rules refuse version ${item.version}');
    if (!item.deleted && (item.keyBox!.length != 73 || item.box!.length > ItemSync.maxBox)) {
      throw StateError('rules refuse the shape');
    }
    stored.putIfAbsent(uid, () => {})[item.id] = item;
    writes++;
    announce(uid, changed: 1);
  }

  @override
  Future<void> deleteAll(String uid) async => stored.remove(uid);
}
