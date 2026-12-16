import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/item_server.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/vault_keys.dart';

/// Encrypted backup and restore of items between phones, against a server in
/// memory that keeps versions the way firestore.rules does.
void main() {
  late _FakeServer server;
  late Uint8List vaultKey;
  late _Phone a, b;
  const uid = 'u1';

  setUp(() {
    server = _FakeServer();
    vaultKey = VaultCrypto.newKey();
    a = _Phone(server, vaultKey);
    b = _Phone(server, vaultKey);
  });

  Memory memory(String id, {String title = 'Passport', DateTime? updated}) => Memory(
    id: id,
    title: title,
    category: MemoryCategory.expiryDoc,
    expiryDate: DateTime(2031, 3, 15),
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: updated ?? DateTime.utc(2026, 1, 1, 9),
    metadata: [MetaEntry(id: 'k-$id', key: 'Passport #', value: 'K1234567')],
    tags: [const Tag(id: 't1', name: 'Mom', kind: TagKind.person)],
  );

  test('the first sync uploads every item, sealed so only the vault key opens it', () async {
    a.put(memory('m1'));
    a.put(memory('m2', title: 'Wi-Fi'));
    final result = await a.sync(uid);
    expect(result.uploaded, 2);
    final stored = server.stored[uid]!['m1']!;
    expect(stored.version, 1);
    expect(stored.keyBox, hasLength(73));
    expect(utf8.decode(stored.box!, allowMalformed: true), isNot(contains('Passport')));
    expect(utf8.decode(stored.box!, allowMalformed: true), isNot(contains('K1234567')));
    // Opens with the vault key, for this account and this item only.
    final itemKey = await VaultCrypto.openItemKey(stored.keyBox!, vaultKey, uid: uid, itemId: 'm1');
    final content = await VaultCrypto.openItem(stored.box!, itemKey, uid: uid, itemId: 'm1', itemVersion: 1);
    expect(ItemSync.decode(content)!.title, 'Passport');
    expect(
      VaultCrypto.openItemKey(stored.keyBox!, VaultCrypto.newKey(), uid: uid, itemId: 'm1'),
      throwsA(isA<SealError>()),
    );
    expect(VaultCrypto.openItemKey(stored.keyBox!, vaultKey, uid: 'u2', itemId: 'm1'), throwsA(isA<SealError>()));
    expect(VaultCrypto.openItemKey(stored.keyBox!, vaultKey, uid: uid, itemId: 'm2'), throwsA(isA<SealError>()));
  });

  test('a new phone restores everything', () async {
    a.put(memory('m1'));
    a.put(memory('m2', title: 'Wi-Fi'));
    await a.sync(uid);
    final result = await b.sync(uid);
    expect(result.restored, 2);
    expect(b.mine['m2']!.title, 'Wi-Fi');
    expect(b.mine['m1']!.metadata.single.value, 'K1234567');
    expect(b.mine['m1']!.people.single.name, 'Mom');
    expect(b.mine['m1']!.updatedAt, a.mine['m1']!.updatedAt, reason: 'restored as it was, not as new');
  });

  test('a second sync with nothing new changes nothing', () async {
    a.put(memory('m1', updated: DateTime.utc(2026, 1, 1, 9, 0, 0, 345)));
    await a.sync(uid);
    await b.sync(uid);
    final again = await a.sync(uid);
    final there = await b.sync(uid);
    expect([again.uploaded, again.restored, there.uploaded, there.restored], [0, 0, 0, 0]);
    expect(server.writes, 1);
  });

  test('local items made before signing in are uploaded on the new phone', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    b.put(memory('m9', title: 'Shoe size'));
    final result = await b.sync(uid);
    expect((result.uploaded, result.restored), (1, 1));
    await a.sync(uid);
    expect(a.mine.keys, containsAll(['m1', 'm9']));
  });

  test('an edit reaches the other phone as a new version under the same item key', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    final firstKeyBox = server.stored[uid]!['m1']!.keyBox!;
    a.put(memory('m1', title: 'Passport (renewed)', updated: DateTime.utc(2026, 2, 1)));
    expect((await a.sync(uid)).uploaded, 1);
    final stored = server.stored[uid]!['m1']!;
    expect(stored.version, 2);
    expect(
      await VaultCrypto.openItemKey(stored.keyBox!, vaultKey, uid: uid, itemId: 'm1'),
      await VaultCrypto.openItemKey(firstKeyBox, vaultKey, uid: uid, itemId: 'm1'),
    );
    expect((await b.sync(uid)).restored, 1);
    expect(b.mine['m1']!.title, 'Passport (renewed)');
  });

  test('a delete reaches the other phone as a tombstone', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.mine.remove('m1');
    expect((await a.sync(uid)).deletedThere, 1);
    final stored = server.stored[uid]!['m1']!;
    expect((stored.deleted, stored.version, stored.keyBox), (true, 2, null));
    expect((await b.sync(uid)).deletedHere, 1);
    expect(b.mine, isEmpty);
    expect(b.ledger.rows[uid], isEmpty);
  });

  test('an edit made after another phone deleted the item wins, and goes back up', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.mine.remove('m1');
    await a.sync(uid);
    b.put(memory('m1', title: 'Still need this', updated: DateTime.utc(2026, 3, 1)));
    final result = await b.sync(uid);
    expect((result.uploaded, result.deletedHere), (1, 0));
    expect(server.stored[uid]!['m1']!.version, 3);
    expect((await a.sync(uid)).restored, 1);
    expect(a.mine['m1']!.title, 'Still need this');
  });

  test('an item deleted here but edited on another phone meanwhile comes back', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'Edited on A', updated: DateTime.utc(2026, 3, 1)));
    await a.sync(uid);
    b.mine.remove('m1');
    final result = await b.sync(uid);
    expect((result.deletedThere, result.restored), (0, 1));
    expect(b.mine['m1']!.title, 'Edited on A');
  });

  test('when both phones edit an item, the later edit wins on both', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'Earlier', updated: DateTime.utc(2026, 4, 1)));
    b.put(memory('m1', title: 'Later', updated: DateTime.utc(2026, 4, 2)));
    await a.sync(uid);
    await b.sync(uid);
    await a.sync(uid);
    expect(a.mine['m1']!.title, 'Later');
    expect(b.mine['m1']!.title, 'Later');
  });

  test('another phone writing first is a conflict, picked up on the retry', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'From A', updated: DateTime.utc(2026, 5, 2)));
    b.put(memory('m1', title: 'From B', updated: DateTime.utc(2026, 5, 1)));
    // B reads, then A uploads before B writes.
    server.beforeNextPut = () => a.sync(uid);
    final result = await b.sync(uid);
    expect(result.conflicts, 0, reason: 'the retry settled it');
    expect(b.mine['m1']!.title, 'From A');
  });

  test('a box moved to another item, or replayed as a newer version, is refused and left alone', () async {
    a.put(memory('m1'));
    a.put(memory('m2', title: 'Wi-Fi'));
    await a.sync(uid);
    final one = server.stored[uid]!['m1']!, two = server.stored[uid]!['m2']!;
    // A server swapping m1's boxes in for m2.
    server.stored[uid]!['m2'] = RemoteItem(id: 'm2', version: two.version, keyBox: one.keyBox, box: one.box);
    // And replaying m1's version 1 content as version 2.
    server.stored[uid]!['m1'] = RemoteItem(id: 'm1', version: 2, keyBox: one.keyBox, box: one.box);
    final result = await b.sync(uid);
    expect(result.unreadable, 2);
    expect(b.mine, isEmpty);
    expect(server.stored[uid]!['m2']!.box, one.box, reason: 'not overwritten');
  });

  test('items from a different vault key are left alone', () async {
    final other = _Phone(server, VaultCrypto.newKey());
    other.put(memory('m1'));
    await other.sync(uid);
    a.put(memory('m1', title: 'Mine', updated: DateTime.utc(2027, 1, 1)));
    final result = await a.sync(uid);
    expect((result.unreadable, result.uploaded), (1, 0));
    expect(a.mine['m1']!.title, 'Mine');
  });

  group('After a phone is removed', () {
    late Uint8List newKey;

    setUp(() async {
      a.put(memory('m1'));
      a.put(memory('m2', title: 'Wi-Fi'));
      await a.sync(uid);
      await b.sync(uid);
      newKey = VaultCrypto.newKey();
      a.newKey(newKey);
    });

    test('every item gets a new item key under the new vault key, and the old key is forgotten', () async {
      final before = {for (final e in server.stored[uid]!.entries) e.key: e.value};
      final result = await a.sync(uid);
      expect((result.reencrypted, result.staleLeft, result.uploaded), (2, 0, 0));
      expect(a.previousKey, isNull);
      for (final id in ['m1', 'm2']) {
        final now = server.stored[uid]![id]!;
        expect(now.version, before[id]!.version + 1);
        final itemKey = await VaultCrypto.openItemKey(now.keyBox!, newKey, uid: uid, itemId: id);
        final oldItemKey = await VaultCrypto.openItemKey(before[id]!.keyBox!, vaultKey, uid: uid, itemId: id);
        expect(itemKey, isNot(oldItemKey), reason: 'the removed phone may have kept the old item keys');
        expect(
          VaultCrypto.openItemKey(now.keyBox!, vaultKey, uid: uid, itemId: id),
          throwsA(isA<SealError>()),
          reason: 'the old vault key no longer opens it',
        );
        final content = await VaultCrypto.openItem(now.box!, itemKey, uid: uid, itemId: id, itemVersion: now.version);
        expect(ItemSync.decode(content)!.id, id);
      }
      // Nothing changes on the next sync.
      final again = await a.sync(uid);
      expect((again.reencrypted, again.uploaded, again.restored), (0, 0, 0));
    });

    test('a phone that stays reads the re-encrypted items, and an edit it made meanwhile isn’t lost', () async {
      b.put(memory('m2', title: 'Home Wi-Fi', updated: DateTime.utc(2027, 1, 1)));
      await a.sync(uid);
      b.newKey(newKey);
      final result = await b.sync(uid);
      expect(result.unreadable, 0);
      expect(b.previousKey, isNull);
      expect(b.mine['m1']!.title, 'Passport');
      await a.sync(uid);
      expect(a.mine['m2']!.title, 'Home Wi-Fi');
      expect(
        await VaultCrypto.openItemKey(server.stored[uid]!['m2']!.keyBox!, newKey, uid: uid, itemId: 'm2'),
        hasLength(32),
      );
    });

    test('a phone still on the old key can’t read the new copies, and what it sends is re-encrypted later', () async {
      await a.sync(uid);
      b.put(memory('m3', title: 'Bike lock'));
      final result = await b.sync(uid);
      expect(result.unreadable, 2);
      expect(server.stored[uid]!['m3'], isNotNull, reason: 'a new item under the old key is still accepted');
      // When b catches up, a re-encrypts the item b sent with the old key.
      a.newKey(newKey);
      a.previousKey = vaultKey;
      final later = await a.sync(uid);
      expect(later.reencrypted, 1);
      expect(
        VaultCrypto.openItemKey(server.stored[uid]!['m3']!.keyBox!, vaultKey, uid: uid, itemId: 'm3'),
        throwsA(isA<SealError>()),
      );
    });

    test('the old key is kept while an item couldn’t be re-encrypted', () async {
      server.beforeNextPut = () async => throw StateError('offline');
      await expectLater(a.sync(uid), throwsA(isA<StateError>()));
      expect(a.previousKey, isNotNull);
      final result = await a.sync(uid);
      expect(result.staleLeft, 0);
      expect(a.previousKey, isNull);
    });
  });

  test('photos stay on the phone', () async {
    const photo = Attachment(id: 'p1', filePath: '/sandbox/p1.bin', mimeType: 'image/jpeg');
    final content = utf8.decode(ItemSync.encode(memory('m1').copyWith(attachments: const [photo])));
    expect(content, isNot(contains('p1')));
    expect(ItemSync.decode(utf8.encode(content))!.attachments, isEmpty);
  });

  test('content in an unknown format is not read', () {
    expect(ItemSync.decode(utf8.encode('{"format":2,"memory":{}}')), isNull);
    expect(ItemSync.decode(utf8.encode('not json')), isNull);
  });

  test('an item too big to send is skipped, and the rest still go', () async {
    a.put(memory('m1').copyWith(rawContent: 'x' * (ItemSync.maxBox + 1)));
    a.put(memory('m2'));
    final result = await a.sync(uid);
    expect((result.tooLarge, result.uploaded), (1, 1));
    expect(server.stored[uid]!.keys, ['m2']);
  });

  test('without the vault key on this phone, nothing is sent', () async {
    final locked = _Phone(server, null);
    locked.put(memory('m1'));
    expect(locked.sync(uid), throwsA(isA<StateError>()));
    expect(server.stored, isEmpty);
  });

  test('accounts keep their items apart', () async {
    a.put(memory('m1'));
    await a.sync('u1');
    await b.sync('u2');
    expect(b.mine, isEmpty);
    expect(server.stored['u2'], isNull);
  });
}

/// One phone: its items (with edit times kept to the second, like its
/// database), its ledger, and the vault key.
class _Phone implements SyncLocal {
  _Phone(this.server, this.vaultKey);

  final ItemServer server;
  Uint8List? vaultKey;

  /// The key before a phone was removed, until every item is re-encrypted.
  Uint8List? previousKey;
  final mine = <String, Memory>{};
  final ledger = _Ledger();

  void put(Memory m) => mine[m.id] = m.copyWith(updatedAt: _toSecond(m.updatedAt));

  /// What a phone that stays does when it picks up a new vault key.
  void newKey(Uint8List key) {
    previousKey = vaultKey;
    vaultKey = key;
  }

  Future<SyncResult> sync(String uid) => ItemSync(
    server: server,
    local: this,
    ledger: ledger,
    vaultKey: (_) async => vaultKey,
    previousKey: (_) async => previousKey,
    forgetPreviousKey: (_) async => previousKey = null,
  ).sync(uid);

  @override
  Future<List<Memory>> items() async => mine.values.toList();

  @override
  Future<void> apply({required List<Memory> changed, required List<String> removed}) async {
    for (final m in changed) {
      put(m);
    }
    removed.forEach(mine.remove);
  }

  static DateTime _toSecond(DateTime d) =>
      DateTime.fromMillisecondsSinceEpoch(d.toUtc().millisecondsSinceEpoch ~/ 1000 * 1000, isUtc: true);
}

class _Ledger implements SyncLedger {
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
class _FakeServer implements ItemServer {
  final stored = <String, Map<String, RemoteItem>>{};
  var writes = 0;
  Future<void> Function()? beforeNextPut;

  @override
  Future<List<RemoteItem>> items(String uid) async => [...?stored[uid]?.values];

  @override
  Future<void> put(String uid, RemoteItem item, {required int? previousVersion}) async {
    final hook = beforeNextPut;
    beforeNextPut = null;
    await hook?.call();
    final now = stored[uid]?[item.id];
    if (now?.version != previousVersion) throw ItemConflict(item.id);
    if (item.version != (now?.version ?? 0) + 1) throw StateError('rules refuse version ${item.version}');
    if (!item.deleted && (item.keyBox!.length != 73 || item.box!.length > ItemSync.maxBox)) {
      throw StateError('rules refuse the shape');
    }
    stored.putIfAbsent(uid, () => {})[item.id] = item;
    writes++;
  }

  @override
  Future<void> deleteAll(String uid) async => stored.remove(uid);
}
