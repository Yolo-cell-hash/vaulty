import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/data/photo_cache.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/item_server.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/photo_server.dart';
import 'package:vaulty/services/photo_sync.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/state/sync_state.dart';

/// Encrypted photo sync between phones, against item and photo servers in
/// memory, running the same steps as the app: upload, items, download,
/// collect.
void main() {
  late _ItemServer items;
  late _PhotoServer photos;
  late Uint8List vaultKey;
  late _Phone a, b;
  const uid = 'u1';
  const p1 = '11111111-1111-4111-8111-111111111111';
  const p2 = '22222222-2222-4222-8222-222222222222';
  const p3 = '33333333-3333-4333-8333-333333333333';

  setUp(() {
    items = _ItemServer();
    photos = _PhotoServer();
    vaultKey = VaultCrypto.newKey();
    a = _Phone(items, photos, vaultKey);
    b = _Phone(items, photos, vaultKey);
  });

  Memory memory(String id, {String title = 'Passport', DateTime? updated}) => Memory(
    id: id,
    title: title,
    category: MemoryCategory.expiryDoc,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: updated ?? DateTime.utc(2026, 1, 1, 9),
  );

  Uint8List jpeg(int fill, [int length = 3000]) => Uint8List(length)..fillRange(0, length, fill);

  group('sealing', () {
    test('a photo opens only with its key, for its account and its id', () async {
      final key = VaultCrypto.newKey();
      final sealed = await VaultCrypto.sealPhoto(jpeg(7), key, uid: uid, photoId: p1);
      expect(sealed.length, 3000 + VaultCrypto.overhead);
      expect(sealed.first, 1);
      expect(await VaultCrypto.openPhoto(sealed, key, uid: uid, photoId: p1), jpeg(7));
      expect(VaultCrypto.openPhoto(sealed, VaultCrypto.newKey(), uid: uid, photoId: p1), throwsA(isA<SealError>()));
      expect(VaultCrypto.openPhoto(sealed, key, uid: 'u2', photoId: p1), throwsA(isA<SealError>()));
      expect(VaultCrypto.openPhoto(sealed, key, uid: uid, photoId: p2), throwsA(isA<SealError>()));
      final tampered = Uint8List.fromList(sealed)..[60] ^= 1;
      expect(VaultCrypto.openPhoto(tampered, key, uid: uid, photoId: p1), throwsA(isA<SealError>()));
    });

    test('an item box can only name well-formed photos', () {
      final key = base64Encode(VaultCrypto.newKey());
      PhotoRef? ref(Map<String, Object> m) => PhotoRef.fromJson(m);
      expect(ref({'id': p1, 'mimeType': 'image/jpeg', 'key': key, 'size': 100}), isNotNull);
      expect(
        ref({
          'id': p1,
          'mimeType': 'image/jpeg',
          'key': base64Encode([1, 2, 3]),
          'size': 100,
        }),
        isNull,
      );
      expect(ref({'id': p1, 'mimeType': 'image/jpeg', 'key': key, 'size': 41}), isNull);
      expect(ref({'id': '', 'mimeType': 'image/jpeg', 'key': key, 'size': 100}), isNull);
      expect(ref({'id': p1, 'mimeType': 'image/jpeg', 'key': 'not base64!', 'size': 100}), isNull);
    });
  });

  test('a photo goes up sealed, and the other phone gets it back', () async {
    a.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2)});
    final first = await a.sync(uid);
    expect(first.up.uploaded, 2);
    expect(photos.stored[uid]!.keys, unorderedEquals([p1, p2]));
    expect(photos.stored[uid]![p1]!.where((x) => x == 1).length, lessThan(100), reason: 'sealed, not the photo');

    // The item names both photos, keys and all, inside its sealed box only.
    final box = items.stored[uid]!['m1']!;
    expect(utf8.decode(box.box!, allowMalformed: true), isNot(contains(p1)));
    final itemKey = await VaultCrypto.openItemKey(box.keyBox!, vaultKey, uid: uid, itemId: 'm1');
    final content = await VaultCrypto.openItem(box.box!, itemKey, uid: uid, itemId: 'm1', itemVersion: box.version);
    expect(ItemSync.decodeItem(content)!.photos.map((p) => p.id), [p1, p2]);

    final second = await b.sync(uid);
    expect(second.down.downloaded, 2);
    expect(b.photoOf('m1', p1), jpeg(1));
    expect(b.photoOf('m1', p2), jpeg(2));
    expect(b.mine['m1']!.attachments.every((x) => !x.isPending), isTrue);
  });

  test('items backed up before photo sync pick their photos up on the next sync', () async {
    a.put(memory('m1'), {p1: jpeg(1)});
    // An item sync without photos, as before this change.
    await ItemSync(server: items, local: a, ledger: a.itemLedger, vaultKey: (_) async => vaultKey).sync(uid);
    await b.sync(uid);
    expect(b.mine['m1']!.attachments, isEmpty);
    await a.sync(uid);
    expect(items.stored[uid]!['m1']!.version, 2);
    await b.sync(uid);
    expect(b.photoOf('m1', p1), jpeg(1));
  });

  test('a photo added on one phone reaches the other without changing the item text', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    await b.sync(uid);
    a.addPhoto('m1', p1, jpeg(5));
    await a.sync(uid);
    final r = await b.sync(uid);
    expect(r.down.downloaded, 1);
    expect(b.photoOf('m1', p1), jpeg(5));
  });

  test('a photo removed on one phone goes on the other, and off the server', () async {
    a.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2)});
    await a.sync(uid);
    await b.sync(uid);
    a.removePhoto('m1', p1);
    final there = await a.sync(uid);
    expect(there.gone.deleted, 1);
    expect(photos.stored[uid]!.keys, [p2]);
    await b.sync(uid);
    expect(b.mine['m1']!.attachments.map((x) => x.id), [p2]);
    expect(b.photoLedger.rows[uid]!.keys, [p2]);
  });

  test('photos added on both phones at once are all kept', () async {
    a.put(memory('m1'), {p1: jpeg(1)});
    await a.sync(uid);
    await b.sync(uid);
    a.addPhoto('m1', p2, jpeg(2));
    b.addPhoto('m1', p3, jpeg(3));
    await a.sync(uid);
    await b.sync(uid);
    await a.sync(uid);
    for (final phone in [a, b]) {
      expect(phone.mine['m1']!.attachments.map((x) => x.id).toSet(), {p1, p2, p3});
      expect(phone.photoOf('m1', p3), jpeg(3));
      expect(phone.photoOf('m1', p2), jpeg(2));
    }
  });

  test('a photo removed on one phone while the other edits the text: both kept, the photo stays removed', () async {
    a.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2)});
    await a.sync(uid);
    await b.sync(uid);
    a.removePhoto('m1', p1);
    b.put(b.mine['m1']!.copyWith(title: 'Renewed', updatedAt: DateTime.utc(2026, 6, 1)));
    await a.sync(uid);
    await b.sync(uid);
    await a.sync(uid);
    // Both phones changed the item, so the second edit becomes a conflict
    // copy (live sync); the photo removal still reaches both phones.
    for (final phone in [a, b]) {
      expect(phone.mine['m1']!.title, 'Passport');
      expect(phone.mine['m1']!.attachments.map((x) => x.id), [p2]);
      final copy = phone.mine.values.singleWhere((m) => m.id != 'm1');
      expect(copy.title, 'Renewed');
      expect(copy.attachments, isEmpty, reason: 'photos stay with the original');
      expect(phone.marks[copy.id]?.originalId, 'm1');
    }
    expect(photos.stored[uid]!.keys, [p2]);
  });

  test('deleting an item deletes its photos from the server and the other phone', () async {
    a.put(memory('m1'), {p1: jpeg(1)});
    a.put(memory('m2'), {p2: jpeg(2)});
    await a.sync(uid);
    await b.sync(uid);
    a.mine.remove('m1');
    final r = await a.sync(uid);
    expect(r.gone.deleted, 1);
    expect(photos.stored[uid]!.keys, [p2]);
    await b.sync(uid);
    expect(b.mine.keys, ['m2']);
    expect(b.files.keys, isNot(contains(p1)));
  });

  test('an item kept after another phone deleted it uploads its photos again', () async {
    a.put(memory('m1'), {p1: jpeg(1)});
    await a.sync(uid);
    await b.sync(uid);
    a.mine.remove('m1');
    await a.sync(uid);
    expect(photos.stored[uid], isEmpty);
    b.put(b.mine['m1']!.copyWith(title: 'Still need this', updatedAt: DateTime.utc(2026, 3, 1)));
    await b.sync(uid);
    await b.sync(uid);
    expect(photos.stored[uid]!.keys, [p1]);
    await a.sync(uid);
    expect(a.photoOf('m1', p1), jpeg(1));
  });

  test('a photo too big to back up stays on this phone, and the rest still go', () async {
    a.put(memory('m1'), {p1: jpeg(1, PhotoSync.maxPhotoBytes + 1), p2: jpeg(2)});
    final r = await a.sync(uid);
    expect((r.up.tooLarge, r.up.uploaded), (1, 1));
    expect(photos.stored[uid]!.keys, [p2]);
    expect(a.mine['m1']!.attachments.map((x) => x.id), [p1, p2], reason: 'kept here');
    expect((await a.sync(uid)).up.tooLarge, 0, reason: 'not tried again each sync');
    await b.sync(uid);
    expect(b.mine['m1']!.attachments.map((x) => x.id), [p2]);
    expect(ItemSyncNotifier.photoNote(r.up, r.down, r.gone), contains('too big'));
  });

  test('a file kept here by a lower limit is backed up once it fits', () async {
    a.put(memory('m1'), {p1: jpeg(1, 1000)});
    await a.photoLedger.put(
      uid,
      PhotoRecord(
        id: p1,
        itemId: 'm1',
        key: VaultCrypto.newKey(),
        mimeType: 'image/jpeg',
        size: 1000 + VaultCrypto.overhead,
        localOnly: true,
      ),
    );
    expect((await a.sync(uid)).up.uploaded, 1);
    expect(photos.stored[uid]!.keys, [p1]);
    await b.sync(uid);
    expect(b.photoOf('m1', p1), jpeg(1, 1000));
  });

  test('a file too big for this version is never lost from its item', () async {
    a.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2)});
    await a.photoSync.upload(uid, a.mine.values.toList());
    // As a newer version with a higher limit would list it.
    final big = (await a.photoLedger.entries(uid))[p1]!.copyWith(size: PhotoSync.maxSealedBytes + 1);
    await a.photoLedger.put(uid, big);
    await a.sync(uid);

    final r = await b.sync(uid);
    expect((r.down.downloaded, r.down.unreadable, r.down.stopped), (1, 1, null), reason: 'the others still arrive');
    expect(b.mine['m1']!.attachments.map((x) => (x.id, x.isPending)), [(p1, true), (p2, false)]);

    b.put(b.mine['m1']!.copyWith(title: 'Renamed here', updatedAt: DateTime.utc(2026, 7, 1)));
    await b.sync(uid);
    await a.sync(uid);
    expect(a.mine['m1']!.title, 'Renamed here');
    expect(a.mine['m1']!.attachments.map((x) => x.id), [p1, p2]);
    expect(photos.stored[uid]!.keys, [p1, p2]);
  });

  group('a PDF', () {
    Attachment pdf(String id, {String? name = 'Lease.pdf', String path = '/f/x'}) =>
        Attachment(id: id, filePath: path, mimeType: Attachment.pdfType, name: name);

    test('reaches the other phone with its name, which only the sealed item holds', () async {
      a.put(memory('m1').copyWith(attachments: [pdf(p1)]));
      a.files[p1] = jpeg(4);
      await a.sync(uid);
      expect(utf8.decode(items.stored[uid]!['m1']!.box!, allowMalformed: true), isNot(contains('Lease')));

      final r = await b.sync(uid);
      expect(r.down.downloaded, 1);
      final got = b.mine['m1']!.attachments.single;
      expect((got.name, got.isPdf, got.isPending), ('Lease.pdf', true, false));
      expect(b.photoOf('m1', p1), jpeg(4));
    });

    test('keeps its name when a phone from before PDFs saves the item without it', () {
      final key = VaultCrypto.newKey();
      final merged = PhotoMerge.merge(
        remote: [PhotoRef(id: p1, mimeType: Attachment.pdfType, key: key, size: 100)],
        local: [pdf(p1)],
        records: const {},
      );
      expect(merged.listing.single.name, 'Lease.pdf');
      expect(merged.local.single.name, 'Lease.pdf');
      final other = PhotoMerge.merge(
        remote: [PhotoRef(id: p1, mimeType: Attachment.pdfType, key: key, size: 100, name: 'Lease.pdf')],
        local: [pdf(p1, name: null)],
        records: const {},
      );
      expect(other.local.single.name, 'Lease.pdf', reason: 'and gets it back from a phone that has it');
    });

    test('gets its name back in the account after such a phone dropped it', () async {
      a.put(memory('m1').copyWith(attachments: [pdf(p1)]));
      a.files[p1] = jpeg(4);
      await a.sync(uid);

      // The other phone's copy, as an older version of the app saves it.
      Future<({Memory memory, Uint8List key, List<PhotoRef> photos})> open(RemoteItem r) async {
        final key = await VaultCrypto.openItemKey(r.keyBox!, vaultKey, uid: uid, itemId: r.id);
        final box = await VaultCrypto.openItem(r.box!, key, uid: uid, itemId: r.id, itemVersion: r.version);
        final item = ItemSync.decodeItem(box)!;
        return (memory: item.memory, key: key, photos: item.photos);
      }

      final before = items.stored[uid]!['m1']!;
      final was = await open(before);
      expect(was.photos.single.name, 'Lease.pdf');
      final edited = ItemSync.encode(
        was.memory.copyWith(title: 'Flat lease', updatedAt: DateTime.utc(2026, 1, 1, 10)),
        photos: [for (final p in was.photos) PhotoRef(id: p.id, mimeType: p.mimeType, key: p.key, size: p.size)],
      );
      final sealed = await VaultCrypto.sealItem(edited, was.key, uid: uid, itemId: 'm1', itemVersion: 2);
      await items.put(uid, RemoteItem(id: 'm1', version: 2, keyBox: before.keyBox, box: sealed), previousVersion: 1);

      await a.sync(uid);
      expect((a.mine['m1']!.title, a.mine['m1']!.attachments.single.name), ('Flat lease', 'Lease.pdf'));
      final after = await open(items.stored[uid]!['m1']!);
      expect((after.memory.title, after.photos.single.name), ('Flat lease', 'Lease.pdf'));
      final version = items.stored[uid]!['m1']!.version;
      await a.sync(uid);
      expect(items.stored[uid]!['m1']!.version, version, reason: 'sent once, not on every sync');

      await b.sync(uid);
      expect(b.mine['m1']!.attachments.single.name, 'Lease.pdf', reason: 'a new phone gets it too');
    });

    test('a name from another device is cleaned before it is shown', () {
      final json = PhotoRef(id: p1, mimeType: Attachment.pdfType, key: VaultCrypto.newKey(), size: 100).toJson();
      expect(json.containsKey('name'), isFalse);
      expect(PhotoRef.fromJson({...json, 'name': '../../a\u202Efdp.pdf'})!.name, 'a fdp.pdf');
      expect(PhotoRef.fromJson({...json, 'name': 7})!.name, isNull);
    });
  });

  test('photos past the account’s space wait on the phone', () async {
    final small = _Phone(items, photos, vaultKey, quota: 2 * (3000 + VaultCrypto.overhead));
    small.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2), p3: jpeg(3)});
    final r = await small.sync(uid);
    expect((r.up.uploaded, r.up.overQuota), (2, 1));
    expect(
      ItemSyncNotifier.photoNote(r.up, r.down, r.gone),
      'Your storage is full, so 1 file stays on this phone for now.',
    );
    small.removePhoto('m1', p1);
    final next = await small.sync(uid);
    expect(next.up.uploaded, 1, reason: 'room again once a photo is removed');
  });

  test('the server’s count includes photos only other phones have sent', () async {
    const one = 3000 + VaultCrypto.overhead;
    final small = _Phone(items, photos, vaultKey, quota: 2 * one);
    photos.elsewhere = one;
    small.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2)});
    final r = await small.sync(uid);
    expect((r.up.uploaded, r.up.overQuota), (1, 1));
  });

  test('a refusal at the limit reads as full storage, not an expired sign-in', () async {
    const one = 3000 + VaultCrypto.overhead;
    final small = _Phone(items, photos, vaultKey, quota: 2 * one);
    photos
      ..quota = 2 * one
      ..elsewhere = one
      // Another phone's photo isn't counted yet when this phone asks.
      ..staleCounts = [0];
    small.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2)});
    final r = await small.sync(uid);
    expect((r.up.uploaded, r.up.overQuota, r.up.stopped), (1, 1, null));
    expect(ItemSyncNotifier.photoNote(r.up, r.down, r.gone), startsWith('Your storage is full'));
  });

  group('a paid plan', () {
    const one = 3000 + VaultCrypto.overhead;
    Map<String, Uint8List> three() => {p1: jpeg(1), p2: jpeg(2), p3: jpeg(3)};

    test('makes room for photos the free limit held back', () async {
      final phone = _Phone(items, photos, vaultKey, quota: one)..put(memory('m1'), three());
      expect((await phone.sync(uid)).up.overQuota, 2);
      photos.planQuota = 3 * one;
      final r = await phone.sync(uid);
      expect((r.up.uploaded, r.up.overQuota), (2, 0));
    });

    test('still counts when the server can’t say how full it is', () async {
      photos.countOffline = true;
      final phone = _Phone(items, photos, vaultKey, quota: one, planQuota: 3 * one)..put(memory('m1'), three());
      expect((await phone.sync(uid)).up.uploaded, 3);
    });

    test('that ended takes nothing away, and new photos wait', () async {
      photos.planQuota = 2 * one;
      // This phone still thinks the plan is on; the server's answer wins.
      final phone = _Phone(items, photos, vaultKey, quota: one, planQuota: 3 * one)
        ..put(memory('m1'), {p1: jpeg(1), p2: jpeg(2)});
      expect((await phone.sync(uid)).up.uploaded, 2);
      photos.planQuota = null;
      phone.put(memory('m2'), {p3: jpeg(3)});
      final r = await phone.sync(uid);
      expect((r.up.uploaded, r.up.overQuota), (0, 1));
      expect(photos.stored[uid]!.keys, unorderedEquals([p1, p2]));
    });
  });

  test('without the server’s count, the phone’s own count stands', () async {
    const one = 3000 + VaultCrypto.overhead;
    final small = _Phone(items, photos, vaultKey, quota: 2 * one);
    photos.countOffline = true;
    small.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2), p3: jpeg(3)});
    final r = await small.sync(uid);
    expect((r.up.uploaded, r.up.overQuota), (2, 1));
  });

  test('storage shows as a percentage, never as bytes', () {
    expect(PhotoSync.defaultQuota, 250 * 1024 * 1024);
    expect(storageLabel(0), 'Nothing stored yet');
    expect(storageLabel(1 / PhotoSync.defaultQuota), 'Less than 1% used');
    expect(storageLabel(.0099), 'Less than 1% used');
    expect(storageLabel(.01), '1% used');
    expect(storageLabel(.125), '12% used');
    expect(storageLabel(.999), '99% used', reason: 'never 100% until it’s full');
    expect(storageLabel(1), 'Full');
    expect(storageLabel(1.02), 'Full');
  });

  test('a lost connection is tried again, then left for the next sync', () async {
    a.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2)});
    photos.failNext = [PhotoFailure.offline];
    final r = await a.sync(uid);
    expect(r.up.uploaded, 2, reason: 'the retry got through');
    expect(a.waits, [PhotoSync.retryWaits.first]);

    a.addPhoto('m1', p3, jpeg(3));
    photos.failNext = List.filled(3, PhotoFailure.offline);
    a.waits.clear();
    final down = await a.sync(uid);
    expect((down.up.uploaded, down.up.waiting, down.up.stopped), (0, 1, PhotoFailure.offline));
    expect(a.waits, PhotoSync.retryWaits);
    expect(ItemSyncNotifier.photoNote(down.up, down.down, down.gone), contains('next time you’re online'));
    await b.sync(uid);
    expect(b.mine['m1']!.attachments.map((x) => x.id), [p1, p2], reason: 'not named before it’s up');

    expect((await a.sync(uid)).up.uploaded, 1);
    await b.sync(uid);
    expect(b.photoOf('m1', p3), jpeg(3));
  });

  test('a refused upload is not tried again in the same sync', () async {
    a.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2)});
    photos.failNext = [PhotoFailure.denied];
    final r = await a.sync(uid);
    expect((r.up.uploaded, r.up.waiting, r.up.stopped), (0, 2, PhotoFailure.denied));
    expect(a.waits, isEmpty);
    expect(ItemSyncNotifier.photoNote(r.up, r.down, r.gone), contains('Sign in again'));
  });

  test('a photo the server lost stays a placeholder, and a swapped one is not opened', () async {
    a.put(memory('m1'), {p1: jpeg(1), p2: jpeg(2)});
    await a.sync(uid);
    photos.stored[uid]!.remove(p1);
    photos.stored[uid]![p2] = await VaultCrypto.sealPhoto(jpeg(9), VaultCrypto.newKey(), uid: uid, photoId: p2);
    final r = await b.sync(uid);
    expect((r.down.downloaded, r.down.missing, r.down.unreadable), (0, 1, 1));
    expect(b.mine['m1']!.attachments.every((x) => x.isPending), isTrue);
    expect(ItemSyncNotifier.photoNote(r.up, r.down, r.gone), isNotNull);
  });

  test('photos are not deleted while another phone’s item can’t be read', () async {
    a.put(memory('m1'), {p1: jpeg(1)});
    await a.sync(uid);
    await b.sync(uid);
    final good = items.stored[uid]!['m1']!;
    items.stored[uid]!['m1'] = RemoteItem(id: 'm1', version: good.version, keyBox: good.keyBox, box: Uint8List(80));
    a.mine.remove('m1');
    final r = await a.sync(uid);
    expect(r.gone.deleted, 0);
    expect(photos.stored[uid]!.keys, [p1]);
  });

  test('accounts keep their photos apart', () async {
    a.put(memory('m1'), {p1: jpeg(1)});
    await a.sync('u1');
    await b.sync('u2');
    expect(b.mine, isEmpty);
    expect(photos.stored['u2'], isNull);
  });

  group('the photo cache', () {
    late MemoryPhotoCache cache;

    setUp(() {
      cache = MemoryPhotoCache();
      b = _Phone(items, photos, vaultKey, cache: cache);
    });

    test('a photo the cache took off isn’t downloaded again by the next sync, and a new one still is', () async {
      a.put(memory('m1'), {p1: jpeg(1)});
      await a.sync(uid);
      await b.sync(uid);
      expect(b.photoOf('m1', p1), jpeg(1));

      await b.evict('m1', p1);
      a.addPhoto('m1', p2, jpeg(2));
      await a.sync(uid);
      final there = await b.sync(uid);

      expect(there.down.downloaded, 1);
      expect(there.down.inAccount, 1);
      expect(b.photoOf('m1', p1), isNull);
      expect(b.photoOf('m1', p2), jpeg(2));
      expect(photos.stored[uid]!.keys, containsAll([p1, p2]), reason: 'still in the account');
    });

    test('opening it brings it back, once, however many ask at the same time', () async {
      a.put(memory('m1'), {p1: jpeg(1)});
      await a.sync(uid);
      await b.sync(uid);
      await b.evict('m1', p1);
      var gets = 0;
      photos.onGet = () => gets++;

      final pending = b.mine['m1']!.attachments.single;
      final results = await Future.wait([
        b.photoSync.fetchOne(uid, 'm1', pending),
        b.photoSync.fetchOne(uid, 'm1', pending),
      ]);

      expect(results, [PhotoFetch.done, PhotoFetch.done]);
      expect(gets, 1);
      expect(b.photoOf('m1', p1), jpeg(1));
      expect(cache.rows[p1]!.place, PhotoPlace.local);
    });

    test('offline, opening it leaves it in the account', () async {
      a.put(memory('m1'), {p1: jpeg(1)});
      await a.sync(uid);
      await b.sync(uid);
      await b.evict('m1', p1);
      photos.failNext = [PhotoFailure.offline];

      final result = await b.photoSync.fetchOne(uid, 'm1', b.mine['m1']!.attachments.single);
      expect(result, PhotoFetch.offline);
      expect(b.photoOf('m1', p1), isNull);
      expect(cache.rows[p1]!.place, PhotoPlace.cloud);
      expect(b.waits, isEmpty, reason: 'an open tries once; tapping tries again');
    });

    test('one too big for this version waits in the account, not "on its way"', () async {
      a.put(memory('m1'), {p1: jpeg(1)});
      await a.photoSync.upload(uid, a.mine.values.toList());
      final record = (await a.photoLedger.entries(uid))[p1]!;
      await a.photoLedger.put(uid, record.copyWith(size: PhotoSync.maxSealedBytes + 1));
      await a.sync(uid);

      await b.sync(uid);
      expect(cache.rows[p1]!.place, PhotoPlace.cloud);
      final pending = b.mine['m1']!.attachments.single;
      expect(await b.photoSync.fetchOne(uid, 'm1', pending), PhotoFetch.unreadable);

      // This version is updated to one with a higher limit.
      await b.photoLedger.put(uid, (await b.photoLedger.entries(uid))[p1]!.copyWith(size: record.size));
      expect(await b.photoSync.fetchOne(uid, 'm1', pending), PhotoFetch.done);
      expect(b.photoOf('m1', p1), jpeg(1));
    });

    test('at most three photos download at once when opened', () async {
      final ids = [for (var i = 0; i < 6; i++) '0000000$i-1111-4111-8111-111111111111'];
      a.put(memory('m1'), {for (final (i, id) in ids.indexed) id: jpeg(i)});
      await a.sync(uid);
      await b.sync(uid);
      for (final id in ids) {
        await b.evict('m1', id);
      }
      var running = 0, most = 0;
      photos.slowGet = () async {
        running++;
        most = running > most ? running : most;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        running--;
      };
      final pending = b.mine['m1']!.attachments;
      final results = await Future.wait([for (final x in pending) b.photoSync.fetchOne(uid, 'm1', x)]);
      expect(results, everyElement(PhotoFetch.done));
      expect(most, 3);
    });

    test('a photo the server lost, or one that doesn’t open, is told apart from offline', () async {
      a.put(memory('m1'), {p1: jpeg(1)});
      await a.sync(uid);
      await b.sync(uid);
      await b.evict('m1', p1);
      final pending = b.mine['m1']!.attachments.single;

      photos.stored[uid]![p1] = Uint8List.fromList([...photos.stored[uid]![p1]!]..[40] ^= 1);
      expect(await b.photoSync.fetchOne(uid, 'm1', pending), PhotoFetch.unreadable);
      photos.stored[uid]!.remove(p1);
      expect(await b.photoSync.fetchOne(uid, 'm1', pending), PhotoFetch.missing);
    });

    test('a new phone downloads the newest items’ photos up to the cap, people’s photos first', () async {
      final ids = [for (var i = 0; i < 10; i++) '0000000$i-1111-4111-8111-111111111111'];
      for (final (i, id) in ids.indexed) {
        a.put(memory('m$i', updated: DateTime.utc(2026, 1, 1 + i)), {id: jpeg(i, 1000)});
      }
      const profilePhoto = '44444444-4444-4444-8444-444444444444';
      a.put(
        Memory(id: 'prof', title: 'Mom', isProfile: true, createdAt: DateTime.utc(2025), updatedAt: DateTime.utc(2025)),
        {profilePhoto: jpeg(99, 1000)},
      );
      await a.sync(uid);
      final sealed = 1000 + VaultCrypto.overhead;
      final fresh = _Phone(items, photos, vaultKey, cache: cache, cacheBytes: sealed * 4);

      final first = await fresh.sync(uid);

      expect(fresh.photoOf('prof', profilePhoto), isNotNull, reason: 'people’s photos come first');
      final here = [for (var i = 0; i < 10; i++) fresh.photoOf('m$i', ids[i]) != null];
      expect(here, [false, false, false, false, false, false, false, true, true, true]);
      expect(first.down.downloaded, 4);
      expect(first.down.inAccount, 7);
      expect(cache.rows.values.where((r) => r.place == PhotoPlace.cloud).length, 7);

      final again = await fresh.sync(uid);
      expect(again.down.downloaded, 0, reason: 'the rest wait in the account until opened');
    });
  });

  group('merging one item’s photo list', () {
    PhotoRecord record(String id, {bool uploaded = true, bool listed = true, bool localOnly = false}) => PhotoRecord(
      id: id,
      itemId: 'm1',
      key: Uint8List(32),
      mimeType: 'image/jpeg',
      size: 100,
      uploaded: uploaded,
      listed: listed,
      localOnly: localOnly,
    );
    Attachment file(String id) => Attachment(id: id, filePath: '/f/$id', mimeType: 'image/jpeg');
    PhotoRef ref(String id) => record(id).ref;

    test('keeps both sides’ additions and removals', () {
      final merged = PhotoMerge.merge(
        remote: [ref('both'), ref('addedThere'), ref('removedHere')],
        local: [file('both'), file('addedHere'), file('removedThere'), file('notUp')],
        records: {
          'both': record('both'),
          'addedHere': record('addedHere', listed: false),
          'removedThere': record('removedThere'),
          'removedHere': record('removedHere'),
          'notUp': record('notUp', uploaded: false, listed: false),
        },
      );
      expect(merged.listing.map((p) => p.id), ['both', 'addedHere', 'addedThere']);
      expect(merged.local.map((x) => x.id), ['both', 'addedHere', 'notUp', 'addedThere']);
      expect(merged.local.last.isPending, isTrue);
    });

    test('a photo too big to upload stays here, unlisted', () {
      final merged = PhotoMerge.merge(
        remote: const [],
        local: [file('big')],
        records: {'big': record('big', listed: false, localOnly: true)},
      );
      expect(merged.listing, isEmpty);
      expect(merged.local.map((x) => x.id), ['big']);
    });
  });
}

/// One phone: items, photo files, both ledgers, and the same steps the app
/// runs in ItemSyncNotifier.
class _Phone implements SyncLocal, PhotoLocal {
  _Phone(
    this.itemServer,
    this.photos,
    this.vaultKey, {
    this.quota = PhotoSync.defaultQuota,
    this.planQuota,
    this.cache,
    this.cacheBytes,
  });

  final ItemServer itemServer;
  final PhotoServer photos;
  final Uint8List vaultKey;
  final int quota;

  /// The paid room this phone last heard of.
  final int? planQuota;

  /// The photo cache, and its cap; no cap without one.
  final MemoryPhotoCache? cache;
  final int? cacheBytes;

  final mine = <String, Memory>{};
  final files = <String, Uint8List>{};
  final itemLedger = _ItemLedger();
  final photoLedger = _PhotoLedger();
  final waits = <Duration>[];

  void put(Memory m, [Map<String, Uint8List> photos = const {}]) {
    photos.forEach((id, bytes) => files[id] = bytes);
    mine[m.id] = m.copyWith(
      updatedAt: _toSecond(m.updatedAt),
      attachments: [
        ...m.attachments,
        for (final id in photos.keys) Attachment(id: id, filePath: '/f/$id', mimeType: 'image/jpeg'),
      ],
    );
  }

  void addPhoto(String itemId, String id, Uint8List bytes) {
    final m = mine[itemId]!;
    files[id] = bytes;
    mine[itemId] = m.copyWith(
      attachments: [
        ...m.attachments,
        Attachment(id: id, filePath: '/f/$id', mimeType: 'image/jpeg'),
      ],
      updatedAt: _toSecond(m.updatedAt.add(const Duration(minutes: 1))),
    );
  }

  void removePhoto(String itemId, String id) {
    final m = mine[itemId]!;
    files.remove(id);
    mine[itemId] = m.copyWith(
      attachments: m.attachments.where((x) => x.id != id).toList(),
      updatedAt: _toSecond(m.updatedAt.add(const Duration(minutes: 1))),
    );
  }

  Uint8List? photoOf(String itemId, String id) {
    final x = mine[itemId]!.attachments.firstWhere((x) => x.id == id);
    return x.isPending ? null : files[id];
  }

  /// One PhotoSync for the phone, like the app's for opened photos.
  late final PhotoSync photoSync = PhotoSync(
    server: photos,
    ledger: photoLedger,
    local: this,
    quotaBytes: quota,
    lastRoomBytes: planQuota,
    cache: cache,
    cacheBytes: cacheBytes ?? PhotoCachePolicy.defaultCacheBytes,
    wait: (d) async => waits.add(d),
  );

  /// What the cache's trim does to one photo: it leaves the phone, and its
  /// item points at no file.
  Future<void> evict(String itemId, String id) async {
    await cache!.markCloud(id);
    files.remove(id);
    final m = mine[itemId]!;
    mine[itemId] = m.copyWith(
      attachments: [
        for (final x in m.attachments) x.id == id ? Attachment(id: x.id, filePath: '', mimeType: x.mimeType) : x,
      ],
    );
  }

  Future<({PhotoResult up, SyncResult items, PhotoResult down, PhotoResult gone})> sync(String uid) async {
    final sync = photoSync;
    final up = await sync.upload(uid, mine.values.toList());
    final result = await ItemSync(
      server: itemServer,
      local: this,
      ledger: itemLedger,
      photos: photoLedger,
      vaultKey: (_) async => vaultKey,
    ).sync(uid);
    final down = await sync.download(uid, mine.values.toList());
    final gone = result.photosComplete
        ? await sync.collect(uid, mine.values.toList(), result.serverPhotos)
        : const PhotoResult();
    return (up: up, items: result, down: down, gone: gone);
  }

  @override
  Future<List<Memory>> items() async => mine.values.toList();

  final marks = <String, ConflictMark>{};

  @override
  Future<Map<String, ConflictMark>> conflicts() async => {...marks};

  /// Like VaultNotifier.applySynced: files no item names any more go. Nothing
  /// changes here during a pass, so nothing is skipped.
  @override
  Future<Set<String>> apply({
    required List<Memory> changed,
    required List<String> removed,
    required Map<String, ConflictMark?> marks,
    required Map<String, DateTime?> seen,
  }) async {
    for (final m in changed) {
      final before = mine[m.id]?.attachments.map((x) => x.id).toSet() ?? {};
      before.difference(m.attachments.map((x) => x.id).toSet()).forEach(files.remove);
      mine[m.id] = m.copyWith(updatedAt: _toSecond(m.updatedAt));
    }
    for (final id in removed) {
      mine.remove(id)?.attachments.forEach((x) => files.remove(x.id));
    }
    marks.forEach((id, mark) => mark == null ? this.marks.remove(id) : this.marks[id] = mark);
    return const {};
  }

  @override
  Future<Uint8List> read(Attachment attachment) async => files[attachment.id] ?? (throw StateError('no file'));

  @override
  Future<void> store(String itemId, Attachment attachment, Uint8List bytes) async {
    await cache?.put(attachment.id, bytes.length + VaultCrypto.overhead);
    files[attachment.id] = bytes;
    final m = mine[itemId]!;
    mine[itemId] = m.copyWith(
      attachments: [
        for (final x in m.attachments)
          x.id == attachment.id ? Attachment(id: x.id, filePath: '/f/${x.id}', mimeType: x.mimeType, name: x.name) : x,
      ],
    );
  }

  static DateTime _toSecond(DateTime d) =>
      DateTime.fromMillisecondsSinceEpoch(d.toUtc().millisecondsSinceEpoch ~/ 1000 * 1000, isUtc: true);
}

class _ItemLedger implements SyncLedger {
  final rows = <String, Map<String, LedgerEntry>>{};

  @override
  Future<Map<String, LedgerEntry>> entries(String uid) async => {...?rows[uid]};

  @override
  Future<void> record(String uid, String itemId, LedgerEntry? entry) async {
    final mine = rows.putIfAbsent(uid, () => {});
    entry == null ? mine.remove(itemId) : mine[itemId] = entry;
  }
}

class _PhotoLedger implements PhotoLedger {
  final rows = <String, Map<String, PhotoRecord>>{};

  @override
  Future<Map<String, PhotoRecord>> entries(String uid) async => {...?rows[uid]};

  @override
  Future<void> put(String uid, PhotoRecord record) async => rows.putIfAbsent(uid, () => {})[record.id] = record;

  @override
  Future<void> forget(String uid, String photoId) async => rows[uid]?.remove(photoId);
}

/// Holds sealed photos the way storage.rules allows: written once, deleted
/// by id. [failNext] fails the next calls, one failure each.
class _PhotoServer implements PhotoServer {
  final stored = <String, Map<String, Uint8List>>{};
  var failNext = <PhotoFailure>[];

  /// The account's space, as storage.rules holds it; null for no limit.
  int? quota;

  /// A paid plan's room, as the server reports it.
  int? planQuota;

  /// Bytes the server counts beyond [stored]: another phone's photos.
  var elsewhere = 0;

  /// Counts to answer first, before the true one: a count that lags.
  var staleCounts = <int>[];

  /// The count can't be reached.
  var countOffline = false;

  int _count(String uid) => elsewhere + (stored[uid]?.values.fold<int>(0, (n, b) => n + b.length) ?? 0);

  @override
  Future<StorageUse> usage(String uid) async {
    if (countOffline) throw const PhotoServerException(PhotoFailure.offline);
    return StorageUse(staleCounts.isNotEmpty ? staleCounts.removeAt(0) : _count(uid), planQuota: planQuota);
  }

  @override
  Stream<StorageUse> watchUsage(String uid) => Stream.value(StorageUse(_count(uid), planQuota: planQuota));

  void _maybeFail() {
    if (failNext.isEmpty) return;
    final f = failNext.first;
    failNext = failNext.sublist(1);
    throw PhotoServerException(f);
  }

  @override
  Future<void> put(String uid, String photoId, Uint8List sealed) async {
    _maybeFail();
    final there = stored[uid]?[photoId];
    if (there != null && there.length != sealed.length) throw const PhotoServerException(PhotoFailure.denied);
    if (sealed.length > PhotoSync.maxSealedBytes) throw const PhotoServerException(PhotoFailure.denied);
    if (there == null && quota != null && _count(uid) + sealed.length > quota!) {
      throw const PhotoServerException(PhotoFailure.denied);
    }
    stored.putIfAbsent(uid, () => {})[photoId] = sealed;
  }

  /// Called on each get, for counting.
  void Function()? onGet;

  /// Runs inside each get, to hold it open for a moment.
  Future<void> Function()? slowGet;

  @override
  Future<Uint8List?> get(String uid, String photoId, {required int maxBytes}) async {
    onGet?.call();
    await slowGet?.call();
    _maybeFail();
    return stored[uid]?[photoId];
  }

  @override
  Future<void> delete(String uid, String photoId) async {
    _maybeFail();
    stored[uid]?.remove(photoId);
  }

  @override
  Future<void> deleteAll(String uid) async => stored.remove(uid);
}

/// Keeps versions as firestore.rules does.
class _ItemServer implements ItemServer {
  final stored = <String, Map<String, RemoteItem>>{};

  @override
  Future<List<RemoteItem>> items(String uid) async => [...?stored[uid]?.values];

  @override
  Future<void> put(String uid, RemoteItem item, {required int? previousVersion}) async {
    final now = stored[uid]?[item.id];
    if (now?.version != previousVersion) throw ItemConflict(item.id);
    if (item.version != (now?.version ?? 0) + 1) throw StateError('rules refuse version ${item.version}');
    stored.putIfAbsent(uid, () => {})[item.id] = item;
  }

  @override
  Future<void> deleteAll(String uid) async => stored.remove(uid);

  @override
  Stream<RemoteSnapshot> watch(String uid) => const Stream.empty();
}
