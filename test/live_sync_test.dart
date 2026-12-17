import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/item_server.dart';
import 'package:vaulty/services/live_sync.dart';
import 'package:vaulty/services/vault_keys.dart';

import 'support/sync_fakes.dart';

/// The change feed: edits reach the other phone on their own, offline and
/// back, the undo window, and the foreground only.
void main() {
  const uid = 'u1';
  late FakeItemServer server;
  late Uint8List vaultKey;
  late FakePhone a, b;
  final live = <LiveSync>[];

  setUp(() {
    server = FakeItemServer();
    vaultKey = VaultCrypto.newKey();
    a = FakePhone(server, vaultKey, name: 'a');
    b = FakePhone(server, vaultKey, name: 'b');
  });

  tearDown(() {
    for (final l in live) {
      l.stop();
    }
    live.clear();
  });

  Memory memory(String id, {String title = 'Passport', DateTime? updated}) => Memory(
    id: id,
    title: title,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: updated ?? DateTime.utc(2026, 1, 1, 9),
  );

  LiveSync liveFor(
    FakePhone phone, {
    bool Function()? deletesPending,
    bool hasKey = true,
    List<SyncStatus>? statuses,
    Duration firstRetry = const Duration(milliseconds: 20),
  }) {
    final l = LiveSync(
      uid: uid,
      server: server,
      pass: ({remote}) => phone.sync(uid, remote: remote),
      hasKey: () async => hasKey,
      deletesPending: deletesPending ?? () => false,
      onStatus: (s) => statuses?.add(s),
      localDelay: const Duration(milliseconds: 30),
      feedDelay: const Duration(milliseconds: 5),
      firstRetry: firstRetry,
      maxRetry: const Duration(milliseconds: 80),
    );
    live.add(l);
    return l;
  }

  Future<void> eventually(bool Function() done, {String? reason}) async {
    final until = DateTime.now().add(const Duration(seconds: 3));
    while (!done()) {
      if (DateTime.now().isAfter(until)) fail(reason ?? 'condition not met in time');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<void> quiet() => Future<void>.delayed(const Duration(milliseconds: 120));

  test('an edit on one phone reaches the other on its own', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    final onB = liveFor(b);
    await onB.resume();
    expect(b.mine['m1']!.title, 'Passport');
    expect(onB.feedOpen, isTrue);
    await eventually(() => onB.status.live);

    a.put(memory('m1', title: 'Renewed', updated: DateTime.utc(2026, 2, 1)));
    a.put(memory('m2', title: 'Wi-Fi'));
    await a.sync(uid);
    await eventually(() => b.mine['m1']?.title == 'Renewed' && b.mine.containsKey('m2'));
  });

  test('a pass started by the feed uses its reading, and our own writes coming back change nothing', () async {
    final onB = liveFor(b);
    await onB.resume();
    await eventually(() => onB.status.live);
    final reads = server.reads;
    a.put(memory('m1'));
    await a.sync(uid);
    await eventually(() => b.mine.containsKey('m1'));
    expect(server.reads, reads + 1, reason: 'only A\'s own read; B used the feed');

    final writes = server.writes;
    b.put(memory('m3', title: 'Shoe size'));
    onB.changedHere();
    await eventually(() => server.stored[uid]!.containsKey('m3'));
    await quiet();
    expect(server.writes, writes + 1, reason: 'the echo of B\'s own write sent nothing more');
  });

  test('both phones editing at once ends with the same two items on both', () async {
    a.put(memory('m1'));
    await a.sync(uid);
    final onA = liveFor(a), onB = liveFor(b);
    await onA.resume();
    await onB.resume();
    await eventually(() => onA.status.live && onB.status.live && b.mine.containsKey('m1'));
    a.put(memory('m1', title: 'From A', updated: DateTime.utc(2026, 3, 1)));
    b.put(memory('m1', title: 'From B', updated: DateTime.utc(2026, 3, 2)));
    onA.changedHere();
    onB.changedHere();
    await eventually(
      () => a.mine.length == 2 && b.mine.length == 2 && a.marks.length == 1 && b.marks.length == 1,
      reason: 'both phones hold the item and one conflict copy',
    );
    await quiet();
    expect({for (final m in a.mine.values) m.title}, {'From A', 'From B'});
    expect({for (final m in b.mine.values) m.title}, {'From A', 'From B'});
    expect(a.marks.keys, b.marks.keys);
  });

  test('offline: the error shows, and sync resumes when the feed hears from the server', () async {
    final statuses = <SyncStatus>[];
    final onB = liveFor(b, statuses: statuses, firstRetry: const Duration(seconds: 30));
    await onB.resume();
    await eventually(() => onB.status.live);

    server.offline = true;
    server.announce(uid); // the listener falls back to its cache
    await eventually(() => !onB.status.live);
    b.put(memory('m1', title: 'Typed offline'));
    expect(await onB.now(), isNull);
    expect(onB.status.offline, isTrue);
    expect(onB.status.error, const SyncOffline().message);

    server.offline = false;
    server.announce(uid); // back: a reading from the server again
    await eventually(() => server.stored[uid]?.containsKey('m1') ?? false);
    await eventually(() => onB.status.live && !onB.status.offline && onB.status.error == null);
    expect(statuses.any((s) => s.offline), isTrue);
  });

  test('offline with no word from the feed: it tries again by itself', () async {
    final onB = liveFor(b);
    server.offline = true;
    b.put(memory('m1'));
    expect(await onB.now(), isNull);
    expect(onB.status.offline, isTrue);
    server.offline = false;
    await eventually(() => server.stored[uid]?.containsKey('m1') ?? false, reason: 'the retry timer sent it');
  });

  test('a reading from the cache alone is never used', () async {
    final onB = liveFor(b);
    await onB.resume();
    await eventually(() => onB.status.live);
    server.offline = true;
    // A cached reading that lacks an item B has agreed on must not delete it.
    b.put(memory('m1'));
    server.offline = false;
    await onB.now();
    server.offline = true;
    server.stored[uid]!.clear();
    server.announce(uid, changed: 1);
    await quiet();
    expect(b.mine.containsKey('m1'), isTrue);
    expect(onB.status.live, isFalse);
  });

  test('a change from the feed waits while a delete here can still be undone', () async {
    var pending = true;
    final onB = liveFor(b, deletesPending: () => pending);
    await onB.now();
    await eventually(() => onB.status.live);
    a.put(memory('m1'));
    await a.sync(uid);
    await quiet();
    expect(b.mine, isEmpty, reason: 'held back during the undo window');
    pending = false;
    await eventually(() => b.mine.containsKey('m1'));
  });

  test('in the background it stops listening, and catches up when back', () async {
    final onB = liveFor(b);
    await onB.resume();
    await eventually(() => server.listeners(uid) == 1);
    onB.pause();
    expect(server.listeners(uid), 0);
    expect(onB.status.live, isFalse);
    a.put(memory('m1'));
    await a.sync(uid);
    await quiet();
    expect(b.mine, isEmpty);
    await onB.resume();
    expect(b.mine.containsKey('m1'), isTrue);
    await eventually(() => server.listeners(uid) == 1);
  });

  test('without the vault key on this phone, nothing runs and nothing listens', () async {
    final onB = liveFor(b, hasKey: false);
    expect(await onB.resume(), isNull);
    expect(onB.feedOpen, isFalse);
    expect(server.listeners(uid), 0);
  });

  test('a sign-in that expired closes the feed and says so', () async {
    final onB = liveFor(b);
    await onB.resume();
    await eventually(() => onB.status.live);
    await quiet(); // the catch-up pass from the first reading
    server.fail(uid, const AccountError('Your sign-in has expired. Sign in again.'));
    await eventually(() => !onB.feedOpen);
    expect(server.listeners(uid), 0);
    expect(onB.status.error, 'Your sign-in has expired. Sign in again.');
    expect(onB.status.live, isFalse);
  });

  test('after stop, nothing more happens', () async {
    final statuses = <SyncStatus>[];
    final onB = liveFor(b, statuses: statuses);
    await onB.resume();
    onB.stop();
    final count = statuses.length;
    a.put(memory('m1'));
    await a.sync(uid);
    onB.changedHere();
    await quiet();
    expect(statuses.length, count);
    expect(b.mine, isEmpty);
    expect(server.listeners(uid), 0);
  });

  test('changes while a pass runs get a pass of their own', () async {
    final onB = liveFor(b);
    final gate = Completer<void>();
    server.beforeNextPut = () => gate.future;
    b.put(memory('m1'));
    final first = onB.now();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    b.put(memory('m2', title: 'Wi-Fi'));
    onB.changedHere();
    gate.complete();
    await first;
    await eventually(() => server.stored[uid]?.containsKey('m2') ?? false);
  });

  test('a change while a pass runs waits for the foreground if the app goes to the background', () async {
    final onB = liveFor(b);
    final gate = Completer<void>();
    server.beforeNextPut = () => gate.future;
    b.put(memory('m1'));
    final first = onB.now();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    b.put(memory('m2', title: 'Wi-Fi'));
    onB.changedHere();
    onB.pause();
    gate.complete();
    await first;
    await quiet();
    expect(server.stored[uid]!.containsKey('m2'), isFalse, reason: 'no pass in the background');
    await onB.resume();
    expect(server.stored[uid]!.containsKey('m2'), isTrue);
  });
}
