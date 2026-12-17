import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/item_server.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/vault_keys.dart';

import 'support/sync_fakes.dart';

/// Encrypted backup and restore of items between phones, against a server in
/// memory that keeps versions the way firestore.rules does.
void main() {
  late FakeItemServer server;
  late Uint8List vaultKey;
  late FakePhone a, b;
  const uid = 'u1';

  setUp(() {
    server = FakeItemServer();
    vaultKey = VaultCrypto.newKey();
    a = FakePhone(server, vaultKey);
    b = FakePhone(server, vaultKey);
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

  test('when both phones edit an item, both versions are kept: one as a conflict copy', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'Earlier', updated: DateTime.utc(2026, 4, 1)));
    b.put(memory('m1', title: 'Later', updated: DateTime.utc(2026, 4, 2)));
    await a.sync(uid);
    final there = await b.sync(uid);
    expect(there.conflictCopies, 1);
    // The server's copy keeps the item; B's own edit becomes the copy.
    expect(b.mine['m1']!.title, 'Earlier');
    final copy = b.copies['m1']!.single;
    expect(copy.title, 'Later');
    expect(copy.updatedAt, DateTime.utc(2026, 4, 2), reason: 'keeps when it was edited');
    expect(b.marks[copy.id], ConflictMark(originalId: 'm1', madeAt: DateTime.utc(2026, 12, 16, 12)));
    // The copy goes up like any item, mark sealed inside, and reaches A.
    expect(server.stored[uid]![copy.id]!.version, 1);
    expect((await a.sync(uid)).restored, 1);
    expect(a.mine['m1']!.title, 'Earlier');
    expect(a.copies['m1']!.single.title, 'Later');
    expect(a.marks[copy.id]!.originalId, 'm1');
    // Settled: nothing more to send or make on either phone.
    final writes = server.writes;
    final again = [await a.sync(uid), await b.sync(uid)];
    expect(again.map((r) => r.uploaded + r.restored + r.conflictCopies), [0, 0]);
    expect(server.writes, writes);
  });

  test('another phone writing first is a conflict, and the retry keeps both versions', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'From A', updated: DateTime.utc(2026, 5, 2)));
    b.put(memory('m1', title: 'From B', updated: DateTime.utc(2026, 5, 1)));
    // B reads, then A uploads before B writes.
    server.beforeNextPut = () => a.sync(uid);
    final result = await b.sync(uid);
    expect(result.conflicts, 0, reason: 'the retry settled it');
    expect(result.conflictCopies, 1);
    expect(b.mine['m1']!.title, 'From A');
    expect(b.copies['m1']!.single.title, 'From B');
  });

  test('a pass that stops after sending a conflict copy makes no second copy when it tries again', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'From A', updated: DateTime.utc(2026, 5, 2)));
    await a.sync(uid);
    b.put(memory('m1', title: 'From B', updated: DateTime.utc(2026, 5, 1)));
    b.put(memory('zz', title: 'New on B'));
    // The copy goes up, then the connection drops before B saves anything.
    server.beforeNextPut = () async => server.beforeNextPut = () async => server.offline = true;
    await expectLater(b.sync(uid), throwsA(isA<SyncOffline>()));
    expect(b.copies, isEmpty);
    server.offline = false;
    await b.sync(uid);
    expect(b.mine['m1']!.title, 'From A');
    expect(b.copies['m1']!.single.title, 'From B');
    expect(server.stored[uid]!.length, 3, reason: 'm1, one copy, and zz');
    await a.sync(uid);
    expect(a.copies['m1']!.single.title, 'From B');
  });

  test('the same edit on both phones is not a conflict', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'Renewed', updated: DateTime.utc(2026, 6, 1)));
    b.put(memory('m1', title: 'Renewed', updated: DateTime.utc(2026, 6, 2)));
    await a.sync(uid);
    final result = await b.sync(uid);
    expect((result.conflictCopies, result.uploaded), (0, 0));
    expect(b.marks, isEmpty);
    expect((await b.sync(uid)).uploaded, 0, reason: 'in step now');
  });

  test('copies that were never in step and differ are both kept', () async {
    // Both phones restored the same backup file, and B changed one item.
    a.put(memory('m1'));
    b.put(memory('m1', title: 'Changed before signing in', updated: DateTime.utc(2026, 1, 2)));
    await a.sync(uid);
    final result = await b.sync(uid);
    expect(result.conflictCopies, 1);
    expect(b.mine['m1']!.title, 'Passport');
    expect(b.copies['m1']!.single.title, 'Changed before signing in');
  });

  test('a conflict copy has its own detail rows and no photos', () async {
    const photo = Attachment(id: 'p1', filePath: '/sandbox/p1.bin', mimeType: 'image/jpeg');
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'A', updated: DateTime.utc(2026, 4, 1)));
    b.put(memory('m1', title: 'B', updated: DateTime.utc(2026, 4, 2)).copyWith(attachments: const [photo]));
    await a.sync(uid);
    await b.sync(uid);
    final copy = b.copies['m1']!.single;
    expect(copy.attachments, isEmpty);
    expect(copy.metadata.single.value, 'K1234567');
    expect(copy.metadata.single.id, isNot('k-m1'));
    expect(copy.people.single.name, 'Mom', reason: 'people are shared, not copied');
  });

  test('keeping both clears the mark on every phone', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'A', updated: DateTime.utc(2026, 4, 1)));
    b.put(memory('m1', title: 'B', updated: DateTime.utc(2026, 4, 2)));
    await a.sync(uid);
    await b.sync(uid);
    await a.sync(uid);
    final copy = b.copies['m1']!.single;
    // "Keep both" on A: the mark goes, as an ordinary edit.
    a.marks.remove(copy.id);
    a.put(a.mine[copy.id]!.copyWith(updatedAt: DateTime.utc(2026, 7, 1)));
    expect((await a.sync(uid)).uploaded, 1);
    expect((await b.sync(uid)).restored, 1);
    expect(b.marks, isEmpty);
    expect(b.mine.keys, containsAll(['m1', copy.id]));
  });

  test('keeping one version settles every phone on it', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'A', updated: DateTime.utc(2026, 4, 1)));
    b.put(memory('m1', title: 'B', updated: DateTime.utc(2026, 4, 2)));
    await a.sync(uid);
    await b.sync(uid);
    await a.sync(uid);
    final copy = a.copies['m1']!.single;
    // "Keep this version" on A: B's text moves into m1, and the copy goes.
    a.put(a.mine['m1']!.copyWith(title: copy.title, updatedAt: DateTime.utc(2026, 7, 1)));
    a.mine.remove(copy.id);
    a.marks.remove(copy.id);
    final up = await a.sync(uid);
    expect((up.uploaded, up.deletedThere), (1, 1));
    final down = await b.sync(uid);
    expect((down.restored, down.deletedHere, down.conflictCopies), (1, 1, 0));
    expect(b.mine.keys, ['m1']);
    expect(b.mine['m1']!.title, 'B');
    expect(b.marks, isEmpty);
  });

  test('an edit made while sync runs is never overwritten, and becomes a conflict copy', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.put(memory('m1', title: 'From A', updated: DateTime.utc(2026, 4, 1)));
    await a.sync(uid);
    // B starts taking A's edit, and the person edits m1 on B meanwhile.
    b.beforeApply = () => b.put(memory('m1', title: 'Typed on B', updated: DateTime.utc(2026, 4, 2)));
    final result = await b.sync(uid);
    expect(result.restored, 1, reason: 'counted, but skipped on apply');
    expect(b.mine['m1']!.title, 'Typed on B');
    expect(b.ledger.rows[uid]!['m1']!.version, 1, reason: 'still not in step');
    final next = await b.sync(uid);
    expect(next.conflictCopies, 1);
    expect(b.mine['m1']!.title, 'From A');
    expect(b.copies['m1']!.single.title, 'Typed on B');
  });

  test('a pass can use the feed\'s reading instead of reading every item', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    final reading = await server.items(uid);
    final before = server.reads;
    expect((await b.sync(uid, remote: reading)).restored, 1);
    expect(server.reads, before, reason: 'no read of its own');
  });

  test('a feed reading older than this phone\'s last write is not trusted', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    final stale = await server.items(uid);
    a.put(memory('m1', title: 'Newer', updated: DateTime.utc(2026, 4, 1)));
    await a.sync(uid);
    final before = server.reads;
    // The feed hasn't caught up with A's own write yet.
    final result = await a.sync(uid, remote: stale);
    expect(server.reads, before + 1, reason: 'read the server instead');
    expect((result.restored, result.uploaded), (0, 0));
    expect(a.mine['m1']!.title, 'Newer');
  });

  test('a conflict mark is sealed with the item, and phones without conflict copies still read it', () {
    final mark = ConflictMark(originalId: 'm1', madeAt: DateTime.utc(2026, 12, 16));
    final content = ItemSync.encode(memory('c1'), conflict: mark);
    expect(ItemSync.decodeItem(content)!.conflict, mark);
    expect(ItemSync.decode(content)!.id, 'c1');
    expect(ItemSync.decodeItem(ItemSync.encode(memory('m1')))!.conflict, isNull);
    expect(ConflictMark.fromJson({'of': 1, 'at': 'x'}), isNull);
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
    final other = FakePhone(server, VaultCrypto.newKey());
    other.put(memory('m1'));
    await other.sync(uid);
    a.put(memory('m1', title: 'Mine', updated: DateTime.utc(2027, 1, 1)));
    final result = await a.sync(uid);
    expect((result.unreadable, result.uploaded), (1, 0));
    expect(a.mine['m1']!.title, 'Mine');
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
    final locked = FakePhone(server, null);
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
