import 'dart:async';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show Sha256;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/screens/devices_screen.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/device_server.dart';
import 'package:vaulty/services/device_session.dart';
import 'package:vaulty/services/devices.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/vault_server.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/theme/app_theme.dart';

/// The device list and taking a lost phone off the account, across several
/// phones, against a server in memory that behaves like firestore.rules.
void main() {
  const uid = 'u1';
  late _World world;
  late _Sessions sessions;
  late RecoveryKey recovery;
  late Uint8List firstKey;

  /// Each phone has its own secure storage.
  final phones = <String, Map<String, String>>{};
  void on(String phone) {
    FlutterSecureStorage.setMockInitialValues(phones.putIfAbsent(phone, () => {}));
    sessions.phone = phone;
  }

  setUp(() async {
    phones.clear();
    world = _World();
    Devices.server = world;
    Devices.vaultServer = world;
    Devices.sessions = sessions = _Sessions(world);
    Devices.now = DateTime.now;
    recovery = RecoveryKey.generate();
    firstKey = VaultCrypto.newKey();
    world.recovery = await VaultCrypto.sealVaultKey(firstKey, recovery, uid: uid);
    world.sessionCheck = await KeyRotation.sessionCheck(firstKey, uid: uid);
    // Three phones that hold the vault key, as if approved.
    for (final p in ['a', 'b', 'lost']) {
      on(p);
      await VaultKeyStore.saveDeviceKey(uid, firstKey);
      expect(await Devices.checkIn(uid), isA<DeviceCurrent>());
    }
    on('a');
  });

  Future<String> idOf(String phone) async {
    on(phone);
    final id = (await VaultKeyStore.deviceIdentity(uid)).id;
    on('a');
    return id;
  }

  group('Device list', () {
    test('each phone adds itself with a tag only the vault key could make', () async {
      expect(world.records, hasLength(3));
      for (final r in world.records.values) {
        expect(r.tagVersion, 1);
        expect(
          await KeyRotation.tagValid(
            r.tag,
            vaultKey: firstKey,
            uid: uid,
            deviceId: r.id,
            keyVersion: 1,
            publicKey: r.publicKey,
          ),
          isTrue,
        );
      }
      expect(await VaultKeyStore.keyVersion(uid), 1);
    });

    test('lists this phone first, and doesn’t vouch for a phone the server added itself', () async {
      final planted = DeviceRecord(
        id: 'f' * 32,
        name: 'iPhone',
        platform: 'ios',
        publicKey: randomBytes(32),
        tag: randomBytes(32),
        tagVersion: 1,
        lastSeen: DateTime.now(),
      );
      world.records[planted.id] = planted;
      final views = await Devices.views(uid, world.records.values.toList());
      expect(views.first.thisPhone, isTrue);
      expect(views.first.id, await idOf('a'));
      expect(views.where((v) => v.vouched), hasLength(3));
      expect(views.singleWhere((v) => v.id == planted.id).vouched, isFalse);
    });

    test('updates last seen only every few hours', () async {
      final before = world.seenWrites;
      await Devices.checkIn(uid);
      expect(world.seenWrites, before, reason: 'just seen');
      Devices.now = () => DateTime.now().add(const Duration(hours: 7));
      await Devices.checkIn(uid);
      expect(world.seenWrites, before + 1);
    });

    test('signing out leaves the list and starts as a new phone next time', () async {
      final old = await idOf('b');
      on('b');
      await Devices.signedOut(uid);
      expect(world.records[old]!.removed, isTrue);
      expect(await VaultKeyStore.keyVersion(uid), isNull);
      // Signs in again, still holding the key (as from the keychain copy): not
      // treated as removed, and a new record.
      expect(await Devices.checkIn(uid), isA<DeviceCurrent>());
      expect((await VaultKeyStore.deviceIdentity(uid)).id, isNot(old));
    });
  });

  group('Removing a phone', () {
    test('needs the right recovery key, and changes nothing without it', () async {
      final lost = await idOf('lost');
      await expectLater(Devices.remove(uid, {lost}, RecoveryKey.generate()), throwsA(isA<WrongRecoveryKey>()));
      expect(world.version, 1);
      expect(world.records[lost]!.removed, isFalse);
    });

    test('can’t remove this phone; that’s signing out', () async {
      expect(Devices.remove(uid, {await idOf('a')}, recovery), throwsArgumentError);
    });

    test('makes a new vault key that the same recovery key opens and the removed phone never gets', () async {
      final lost = await idOf('lost'), b = await idOf('b');
      final result = await Devices.remove(uid, {lost}, recovery);
      expect((result.removed, result.kept, result.needApproval), (1, 2, 0));

      final newKey = (await VaultKeyStore.deviceKey(uid))!;
      expect(newKey, isNot(firstKey));
      expect(await VaultKeyStore.previousKey(uid), firstKey, reason: 'kept until items are re-encrypted');
      expect(await VaultKeyStore.keyVersion(uid), 2);
      expect(world.version, 2);
      expect(await VaultCrypto.openVaultKey(world.recovery, recovery, uid: uid), newKey);
      expect(await KeyRotation.isCurrent(world.check!, newKey, uid: uid, keyVersion: 2), isTrue);
      expect(await KeyRotation.isCurrent(world.check!, firstKey, uid: uid, keyVersion: 2), isFalse);

      final removed = world.records[lost]!;
      expect(removed.removed, isTrue);
      expect(removed.rekeyBox, isNull, reason: 'a removed phone keeps no new key');
      expect(world.records[b]!.rekeyVersion, 2);
    });

    test('a phone that stays picks up the new key and keeps the old one for re-encryption', () async {
      await Devices.remove(uid, {await idOf('lost')}, recovery);
      final newKey = await VaultKeyStore.deviceKey(uid);
      on('b');
      final check = await Devices.checkIn(uid);
      expect(check, isA<DeviceCurrent>());
      expect((check as DeviceCurrent).newKey, isTrue);
      expect(await VaultKeyStore.deviceKey(uid), newKey);
      expect(await VaultKeyStore.previousKey(uid), firstKey);
      expect(await VaultKeyStore.keyVersion(uid), 2);
      // Checking in again changes nothing.
      expect(((await Devices.checkIn(uid)) as DeviceCurrent).newKey, isFalse);
    });

    test('the removed phone learns it was removed, with a proof it can check', () async {
      await Devices.remove(uid, {await idOf('lost')}, recovery);
      on('lost');
      expect(await Devices.checkIn(uid), isA<DeviceRemoved>());
      expect(await VaultKeyStore.deviceKey(uid), firstKey, reason: 'the caller clears it');
    });

    test('the server alone can’t make a phone wipe itself', () async {
      final b = await idOf('b');
      // Marked removed without a proof any phone with the key made.
      final r = world.records[b]!;
      world.records[b] = _copy(r, removed: true, removalProof: randomBytes(32), removalVersion: 1);
      on('b');
      expect(await Devices.checkIn(uid), isA<DeviceCurrent>());
      expect(await VaultKeyStore.deviceKey(uid), firstKey);
      expect((await VaultKeyStore.deviceIdentity(uid)).id, isNot(b), reason: 'starts again as a new phone');
    });

    test('a box made by anyone but a phone with the new key is refused', () async {
      await Devices.remove(uid, {await idOf('lost')}, recovery);
      final b = await idOf('b');
      final r = world.records[b]!;
      // The server swaps in a key of its own, sealed properly to phone b.
      final sealed = await KeyRotation.sealTo(
        newKey: VaultCrypto.newKey(),
        devicePublicKey: r.publicKey,
        uid: uid,
        deviceId: b,
        keyVersion: 2,
      );
      world.records[b] = _copy(r, rekeyFrom: sealed.from, rekeyBox: sealed.box);
      on('b');
      expect(await Devices.checkIn(uid), isA<DeviceNeedsUnlock>());
      expect(await VaultKeyStore.deviceKey(uid), isNull);
    });

    test('a phone the removal couldn’t vouch for has to be unlocked again', () async {
      final b = await idOf('b');
      final r = world.records[b]!;
      world.records[b] = _copy(r, tag: randomBytes(32));
      final result = await Devices.remove(uid, {await idOf('lost')}, recovery);
      expect(result.needApproval, 1);
      on('b');
      expect(await Devices.checkIn(uid), isA<DeviceNeedsUnlock>());
      expect(await VaultKeyStore.deviceKey(uid), isNull);
      expect(await VaultKeyStore.previousKey(uid), firstKey);
    });

    test('two removals at once: the second phone is told to try again', () async {
      world.beforeRotate = () => world.version++;
      expect(Devices.remove(uid, {await idOf('lost')}, recovery), throwsA(isA<KeyRotationConflict>()));
    });
  });

  group('Server sessions', () {
    test('each phone signs in once with its own id in the session', () async {
      expect(sessions.started.toSet(), {await idOf('a'), await idOf('b'), await idOf('lost')});
      expect(sessions.started, hasLength(3));
      await Devices.checkIn(uid);
      expect(sessions.started, hasLength(3), reason: 'the session already carries this phone’s id');
    });

    test('a removal moves the server’s check to the new key, so the old key gets no session', () async {
      await Devices.remove(uid, {await idOf('lost')}, recovery);
      final newKey = (await VaultKeyStore.deviceKey(uid))!;
      expect(world.sessionCheck, await KeyRotation.sessionCheck(newKey, uid: uid));
      expect(world.sessionCheck, isNot(await KeyRotation.sessionCheck(firstKey, uid: uid)));
      // The lost phone, skipping its wipe and posing as a new phone.
      await expectLater(
        sessions.start(
          uid,
          deviceId: 'f' * 32,
          proof: await KeyRotation.sessionProof(firstKey, uid: uid),
        ),
        throwsA(isA<SessionRefused>()),
      );
    });

    test('a phone that stays picks up the new key before asking for a session', () async {
      await Devices.remove(uid, {await idOf('lost')}, recovery);
      on('b');
      sessions.claims.remove('b'); // signed in again since
      expect(await Devices.checkIn(uid), isA<DeviceCurrent>());
      expect(sessions.claims['b'], await idOf('b'));
    });

    test('a refused session stops the check-in', () async {
      on('b');
      sessions.claims.remove('b');
      world.sessionCheck = randomBytes(32);
      expect(Devices.checkIn(uid), throwsA(isA<AccountError>()));
    });
  });

  group('Your phones screen', () {
    test('says when a phone was last seen, no finer than it reports in', () {
      final now = DateTime(2026, 12, 16, 12);
      expect(DevicesScreen.seenLabel(now.subtract(const Duration(minutes: 5)), now), 'Seen in the last hour');
      expect(DevicesScreen.seenLabel(now.subtract(const Duration(hours: 1)), now), 'Seen 1 hour ago');
      expect(DevicesScreen.seenLabel(now.subtract(const Duration(hours: 5)), now), 'Seen 5 hours ago');
      expect(DevicesScreen.seenLabel(now.subtract(const Duration(days: 3)), now), 'Seen 3 days ago');
      expect(DevicesScreen.seenLabel(now.subtract(const Duration(days: 40)), now), 'Not seen for over a month');
      expect(DevicesScreen.seenLabel(null, now), 'Not seen yet');
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
    }

    Future<void> showList(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [accountProvider.overrideWith(_SignedInAs.new)],
          child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const DevicesScreen()),
        ),
      );
      // The list streams from the account, which isn't on in tests.
      await settle(tester);
    }

    testWidgets('lists the phones, and removing one needs the recovery key', (tester) async {
      RemoveDeviceScreen.confirmOwner = (_) async => true;
      final lost = world.records[await tester.runAsync(() => idOf('lost'))]!;
      final names = {for (final r in world.records.values) r.id: r.name};
      expect(names.values.toSet(), {'Android phone'});

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            accountProvider.overrideWith(_SignedInAs.new),
            devicesProvider.overrideWith((ref) => Devices.watch(uid)),
          ],
          // In the app the Me screen keeps the account loaded.
          child: Consumer(
            builder: (context, ref, _) {
              ref.watch(accountProvider);
              return MaterialApp(theme: AppTheme.build(Brightness.light), home: const DevicesScreen());
            },
          ),
        ),
      );
      await settle(tester);
      expect(find.text('This phone'), findsOneWidget);
      expect(find.text('Seen in the last hour'), findsNWidgets(2));

      await tester.tap(find.text('Seen in the last hour').first);
      await settle(tester);
      await tester.pumpAndSettle();
      expect(find.byType(RemoveDeviceScreen), findsOneWidget);

      await tester.enterText(find.byType(TextField), RecoveryKey.generate().formatted);
      await tester.ensureVisible(find.text('Remove Android phone'));
      await tester.tap(find.text('Remove Android phone'));
      await settle(tester);
      expect(find.textContaining('doesn’t open this vault'), findsOneWidget);
      expect(world.version, 1);

      await tester.enterText(find.byType(TextField), recovery.formatted.toLowerCase());
      await tester.ensureVisible(find.text('Remove Android phone'));
      await tester.tap(find.text('Remove Android phone'));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(world.version, 2);
      expect(find.byType(RemoveDeviceScreen), findsNothing);
      expect(find.textContaining('re-encrypted'), findsOneWidget);
      // Whichever phone was tapped, one is now off the list.
      expect(world.records.values.where((r) => r.removed), hasLength(1));
      expect(lost.name, 'Android phone');
      await settle(tester);
      expect(find.text('Seen in the last hour'), findsOneWidget);
    });

    testWidgets('shows nothing to remove while signed out', (tester) async {
      await showList(tester);
      expect(find.text('This phone'), findsNothing);
      expect(find.textContaining('sign out'), findsOneWidget);
    });
  });
}

DeviceRecord _copy(
  DeviceRecord r, {
  bool? removed,
  Uint8List? removalProof,
  int? removalVersion,
  Uint8List? rekeyFrom,
  Uint8List? rekeyBox,
  Uint8List? tag,
}) => DeviceRecord(
  id: r.id,
  name: r.name,
  platform: r.platform,
  publicKey: r.publicKey,
  tag: tag ?? r.tag,
  tagVersion: r.tagVersion,
  added: r.added,
  lastSeen: r.lastSeen,
  removed: removed ?? r.removed,
  removedAt: removed == true ? DateTime.now() : r.removedAt,
  removalProof: removalProof ?? r.removalProof,
  removalVersion: removalVersion ?? r.removalVersion,
  rekeyVersion: rekeyBox != null ? 2 : r.rekeyVersion,
  rekeyFrom: rekeyFrom ?? r.rekeyFrom,
  rekeyBox: rekeyBox ?? r.rekeyBox,
);

/// The vault record and device records, keeping to firestore.rules: removed
/// records stay removed, and a rotation happens only from the current version.
class _World implements DeviceServer, VaultServer {
  final records = <String, DeviceRecord>{};
  Uint8List recovery = Uint8List(0);
  int version = 1;
  Uint8List? check;
  Uint8List sessionCheck = Uint8List(0);
  int seenWrites = 0;
  void Function()? beforeRotate;
  final _changes = StreamController<void>.broadcast();

  @override
  Future<VaultKeyState?> keyState(String uid) async => VaultKeyState(version: version, check: check);

  @override
  Future<DeviceRecord?> device(String uid, String id) async => records[id];

  @override
  Future<List<DeviceRecord>> devices(String uid) async => records.values.toList();

  @override
  Stream<List<DeviceRecord>> watchDevices(String uid) {
    StreamSubscription<void>? sub;
    late final StreamController<List<DeviceRecord>> out;
    out = StreamController(
      onListen: () {
        sub = _changes.stream.listen((_) => out.add(records.values.toList()));
        out.add(records.values.toList());
      },
      onCancel: () => sub?.cancel(),
    );
    return out.stream;
  }

  @override
  Future<void> register(
    String uid, {
    required String id,
    required String name,
    required String platform,
    required Uint8List publicKey,
    required Uint8List tag,
    required int tagVersion,
  }) async {
    if (records.containsKey(id)) throw StateError('rules refuse: exists');
    records[id] = DeviceRecord(
      id: id,
      name: name,
      platform: platform,
      publicKey: publicKey,
      tag: tag,
      tagVersion: tagVersion,
      added: DateTime.now(),
      lastSeen: DateTime.now(),
    );
    _changes.add(null);
  }

  @override
  Future<void> seen(String uid, String id, {Uint8List? tag, int? tagVersion}) async {
    final r = records[id]!;
    if (r.removed) throw StateError('rules refuse: removed');
    seenWrites++;
    records[id] = DeviceRecord(
      id: r.id,
      name: r.name,
      platform: r.platform,
      publicKey: r.publicKey,
      tag: tag ?? r.tag,
      tagVersion: tagVersion ?? r.tagVersion,
      added: r.added,
      lastSeen: DateTime.now(),
      rekeyVersion: r.rekeyVersion,
      rekeyFrom: r.rekeyFrom,
      rekeyBox: r.rekeyBox,
    );
  }

  DeviceRecord _removed(DeviceRecord r, Uint8List proof, int keyVersion) {
    if (r.removed) throw StateError('rules refuse: removed');
    return DeviceRecord(
      id: r.id,
      name: r.name,
      platform: r.platform,
      publicKey: r.publicKey,
      tag: r.tag,
      tagVersion: r.tagVersion,
      added: r.added,
      lastSeen: r.lastSeen,
      removed: true,
      removedAt: DateTime.now(),
      removalProof: proof,
      removalVersion: keyVersion,
    );
  }

  @override
  Future<void> signedOut(String uid, String id, {required Uint8List proof, required int keyVersion}) async {
    records[id] = _removed(records[id]!, proof, keyVersion);
    _changes.add(null);
  }

  @override
  Future<void> rotate(String uid, KeyRotationPlan plan) async {
    beforeRotate?.call();
    if (plan.fromVersion != version) throw const KeyRotationConflict();
    version = plan.toVersion;
    recovery = plan.recoveryBox;
    check = plan.keyCheck;
    sessionCheck = plan.sessionCheck;
    for (final e in plan.rekeys.entries) {
      final r = records[e.key]!;
      if (r.removed) throw StateError('rules refuse: removed');
      records[e.key] = DeviceRecord(
        id: r.id,
        name: r.name,
        platform: r.platform,
        publicKey: r.publicKey,
        tag: e.value.tag,
        tagVersion: plan.toVersion,
        added: r.added,
        lastSeen: r.lastSeen,
        rekeyVersion: plan.toVersion,
        rekeyFrom: e.value.from,
        rekeyBox: e.value.box,
      );
    }
    for (final e in plan.removals.entries) {
      records[e.key] = _removed(records[e.key]!, e.value, plan.fromVersion);
    }
    _changes.add(null);
  }

  @override
  Future<void> deleteAll(String uid) async => records.clear();

  // VaultServer: only the recovery box matters here.
  @override
  Future<Uint8List?> recoveryBox(String uid) async => recovery;

  @override
  Future<bool> createVault(String uid, Uint8List recoveryBox, {required Uint8List sessionCheck}) async => false;

  @override
  Future<void> replaceRecoveryBox(String uid, Uint8List recoveryBox) async => recovery = recoveryBox;

  @override
  Future<void> deleteVault(String uid) async {}

  @override
  Future<String> requestApproval(String uid, {required Uint8List publicKey, required String device}) =>
      throw UnimplementedError();

  @override
  Stream<ApprovalRequest?> watchRequest(String uid, String requestId) => const Stream.empty();

  @override
  Stream<List<ApprovalRequest>> pendingRequests(String uid) => const Stream.empty();

  @override
  Future<void> answerRequest(String uid, String requestId, {required Uint8List approverKey, required Uint8List box}) =>
      throw UnimplementedError();

  @override
  Future<void> removeRequest(String uid, String requestId) async {}
}

class _SignedInAs extends AccountNotifier {
  @override
  Future<Account?> build() async => const Account(uid: 'u1', method: SignInMethod.google, email: 'test@example.com');
}

/// Like the startDeviceSession function: a session for a phone that proves it
/// holds the current vault key and isn't removed. One sign-in per phone.
class _Sessions implements DeviceSessions {
  _Sessions(this.world);

  final _World world;
  String phone = 'a';
  final claims = <String, String>{};
  final started = <String>[];

  @override
  Future<String?> current(String uid) async => claims[phone];

  @override
  Future<void> start(String uid, {required String deviceId, required Uint8List proof}) async {
    final hash = Uint8List.fromList((await Sha256().hash(proof)).bytes);
    if (!_same(hash, world.sessionCheck) || (world.records[deviceId]?.removed ?? false)) {
      throw const SessionRefused();
    }
    claims[phone] = deviceId;
    started.add(deviceId);
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
