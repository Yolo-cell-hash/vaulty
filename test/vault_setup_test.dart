import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vaulty/screens/approve_devices_screen.dart';
import 'package:vaulty/screens/approve_this_phone_screen.dart';
import 'package:vaulty/screens/recovery_key_screen.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/vault_server.dart';
import 'package:vaulty/services/vault_setup.dart';
import 'package:vaulty/theme/app_theme.dart';

/// Putting a vault key on a phone, and handing the person their recovery key.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  late _FakeServer server;
  setUp(() => VaultSetup.server = server = _FakeServer());

  group('Vault setup', () {
    Future<RecoveryKey> created(String uid) async {
      final status = await VaultSetup.ensure(uid);
      expect(status, isA<VaultCreated>());
      return (status as VaultCreated).recovery;
    }

    test('the first sign-in makes a vault, and the server copy opens only with the recovery key', () async {
      final recovery = await created('u1');
      final vaultKey = await VaultKeyStore.deviceKey('u1');
      expect(vaultKey, hasLength(32));
      expect(await VaultCrypto.openVaultKey(server.boxes['u1']!, recovery, uid: 'u1'), vaultKey);
    });

    test('signing in again on the same phone keeps the vault', () async {
      await created('u1');
      await VaultSetup.recoveryKeySaved('u1');
      final before = await VaultKeyStore.deviceKey('u1');
      expect(await VaultSetup.ensure('u1'), isA<VaultReady>());
      expect(await VaultKeyStore.deviceKey('u1'), before);
    });

    test('a recovery key that was never confirmed is replaced at the next sign-in', () async {
      final unseen = await created('u1');
      final status = await VaultSetup.ensure('u1');
      expect(status, isA<VaultCreated>());
      final fresh = (status as VaultCreated).recovery;
      expect(fresh, isNot(unseen));
      final box = server.boxes['u1']!;
      expect(await VaultCrypto.openVaultKey(box, fresh, uid: 'u1'), await VaultKeyStore.deviceKey('u1'));
      expect(VaultCrypto.openVaultKey(box, unseen, uid: 'u1'), throwsA(isA<SealError>()));
    });

    test('a second phone without the key asks for the recovery key, and it opens the same vault', () async {
      final recovery = await created('u1');
      final vaultKey = await VaultKeyStore.deviceKey('u1');
      await VaultSetup.signedOut('u1'); // as if on a new phone
      expect(await VaultSetup.ensure('u1'), isA<VaultNeedsRecoveryKey>());
      expect(VaultSetup.restore('u1', RecoveryKey.generate()), throwsA(isA<SealError>()));
      await VaultSetup.restore('u1', recovery);
      expect(await VaultKeyStore.deviceKey('u1'), vaultKey);
      expect(await VaultSetup.ensure('u1'), isA<VaultReady>());
    });

    test('a phone that loses the race to make the vault joins the other one', () async {
      server.someoneElseCreates = true;
      expect(await VaultSetup.ensure('u1'), isA<VaultNeedsRecoveryKey>());
      expect(await VaultKeyStore.deviceKey('u1'), isNull, reason: 'its own new key is dropped');
    });

    test('a new recovery key reaches the server before it’s shown', () async {
      final old = await created('u1');
      final fresh = await VaultSetup.newRecoveryKey('u1');
      final box = server.boxes['u1']!;
      expect(await VaultCrypto.openVaultKey(box, fresh, uid: 'u1'), await VaultKeyStore.deviceKey('u1'));
      expect(VaultCrypto.openVaultKey(box, old, uid: 'u1'), throwsA(isA<SealError>()));
      server.offline = true;
      expect(VaultSetup.newRecoveryKey('u1'), throwsA(isA<StateError>()));
      expect(await VaultCrypto.openVaultKey(server.boxes['u1']!, fresh, uid: 'u1'), isNotNull);
    });

    test('offline at first sign-in, nothing is half made', () async {
      server.offline = true;
      expect(VaultSetup.ensure('u1'), throwsA(isA<StateError>()));
      expect(server.boxes, isEmpty);
    });

    test('deleting forgets the phone’s key and the server copy', () async {
      await created('u1');
      await VaultSetup.deleteServerCopy('u1');
      await VaultSetup.deleted('u1');
      expect(server.boxes, isEmpty);
      expect(await VaultKeyStore.deviceKey('u1'), isNull);
    });

    test('accounts never share a vault key', () async {
      await created('u1');
      await created('u2');
      expect(await VaultKeyStore.deviceKey('u1'), isNot(await VaultKeyStore.deviceKey('u2')));
    });
  });

  // Tests run as Android, so the keychain copy is the Block Store one.
  group('Block Store copy', () {
    const channel = MethodChannel('vaulty/blockstore');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Map<String, Uint8List> stored;

    setUp(() {
      stored = {};
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map<Object?, Object?>;
        final key = args['key']! as String;
        switch (call.method) {
          case 'save':
            stored[key] = args['bytes']! as Uint8List;
            return true;
          case 'read':
            return stored[key];
          case 'delete':
            return stored.remove(key) != null;
        }
        return null;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('the first sign-in keeps a copy of the vault key in Block Store', () async {
      expect(await VaultSetup.ensure('u1'), isA<VaultCreated>());
      expect(await VaultKeyStore.keychainKey('u1'), await VaultKeyStore.deviceKey('u1'));
    });

    test('a new phone with the Block Store copy opens the vault without the recovery key', () async {
      await VaultSetup.ensure('u1');
      await VaultSetup.recoveryKeySaved('u1');
      final vaultKey = await VaultKeyStore.deviceKey('u1');
      // A new phone: its own storage is empty, but Block Store came across.
      FlutterSecureStorage.setMockInitialValues({});
      expect(await VaultSetup.ensure('u1'), isA<VaultReady>());
      expect(await VaultKeyStore.deviceKey('u1'), vaultKey);
    });

    test('a vault opened by approval or the recovery key is copied to Block Store', () async {
      final recovery = (await VaultSetup.ensure('u1') as VaultCreated).recovery;
      final vaultKey = await VaultKeyStore.deviceKey('u1');
      stored.clear();
      await VaultSetup.signedOut('u1');
      await VaultSetup.restore('u1', recovery);
      expect(await VaultKeyStore.keychainKey('u1'), vaultKey);
    });

    test('signing out keeps the Block Store copy; deleting the account removes it', () async {
      await VaultSetup.ensure('u1');
      await VaultSetup.signedOut('u1');
      expect(await VaultKeyStore.keychainKey('u1'), isNotNull);
      await VaultSetup.deleteServerCopy('u1');
      await VaultSetup.deleted('u1');
      expect(stored, isEmpty);
    });

    test('Block Store failing never stops a sign-in', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'BLOCKSTORE'));
      expect(await VaultSetup.ensure('u1'), isA<VaultCreated>());
      expect(await VaultKeyStore.deviceKey('u1'), hasLength(32));
    });
  });

  group('Device approval', () {
    test('a phone with the vault hands the same key to a new phone', () async {
      await VaultSetup.ensure('u1');
      await VaultSetup.recoveryKeySaved('u1');
      final vaultKey = await VaultKeyStore.deviceKey('u1');
      await VaultSetup.signedOut('u1'); // the new phone has no key…
      final pending = await VaultSetup.requestApproval('u1', device: 'An Android phone');
      expect(pending.code, matches(RegExp(r'^\d{3} \d{3}$')));
      await VaultKeyStore.saveDeviceKey('u1', vaultKey!); // …the old phone has it
      final waiting = await VaultSetup.waitingForApproval('u1').first;
      expect(waiting, hasLength(1));
      expect(waiting.single.device, 'An Android phone');
      expect(await DeviceApproval.code(waiting.single.publicKey), pending.code, reason: 'both screens agree');
      await VaultKeyStore.forgetDeviceKey('u1');
      await VaultKeyStore.saveDeviceKey('u1', vaultKey); // approving side
      await VaultSetup.approve('u1', waiting.single);
      await VaultKeyStore.forgetDeviceKey('u1'); // so we see the new phone save it
      await pending.approved;
      expect(await VaultKeyStore.deviceKey('u1'), vaultKey);
      expect(server.requests, isEmpty, reason: 'tidied up');
    });

    test('a key swapped in on the way shows a different code, and can’t open the vault key', () async {
      await VaultSetup.ensure('u1');
      final vaultKey = (await VaultKeyStore.deviceKey('u1'))!;
      final attacker = await DeviceApproval.newKeyPair();
      server.swapPublicKeyFor = await DeviceApproval.publicKeyOf(attacker);
      final pending = await VaultSetup.requestApproval('u1', device: 'A new phone');
      final seen = (await VaultSetup.waitingForApproval('u1').first).single;
      expect(await DeviceApproval.code(seen.publicKey), isNot(pending.code));
      // Had the person approved anyway, only the attacker's key opens it, and
      // the real new phone refuses the answer.
      await VaultSetup.approve('u1', seen);
      expect(pending.approved, throwsA(isA<SealError>()));
      final answer = server.requests[seen.id]!;
      final stolen = await DeviceApproval.open(
        mine: attacker,
        approverKey: answer.approverKey!,
        box: answer.box!,
        uid: 'u1',
        requestId: seen.id,
      );
      expect(stolen, vaultKey, reason: 'which is why the codes must be compared');
    });

    test('declining tells the new phone', () async {
      await VaultSetup.ensure('u1');
      final pending = await VaultSetup.requestApproval('u1', device: 'A new phone');
      final seen = (await VaultSetup.waitingForApproval('u1').first).single;
      await VaultSetup.decline('u1', seen);
      expect(pending.approved, throwsA(isA<ApprovalDeclined>()));
    });

    test('an answer for one request can’t be used for another', () async {
      await VaultSetup.ensure('u1');
      final vaultKey = (await VaultKeyStore.deviceKey('u1'))!;
      final newPhone = await DeviceApproval.newKeyPair();
      final sealed = await DeviceApproval.sealFor(
        vaultKey: vaultKey,
        devicePublicKey: await DeviceApproval.publicKeyOf(newPhone),
        uid: 'u1',
        requestId: 'r1',
      );
      Future<Uint8List> openAs(String uid, String id) => DeviceApproval.open(
        mine: newPhone,
        approverKey: sealed.approverKey,
        box: sealed.box,
        uid: uid,
        requestId: id,
      );
      expect(await openAs('u1', 'r1'), vaultKey);
      expect(openAs('u1', 'r2'), throwsA(isA<SealError>()));
      expect(openAs('u2', 'r1'), throwsA(isA<SealError>()));
    });

    test('the code is six digits, and the same for the same key', () async {
      final key = await DeviceApproval.publicKeyOf(await DeviceApproval.newKeyPair());
      final code = await DeviceApproval.code(key);
      expect(code, matches(RegExp(r'^\d{3} \d{3}$')));
      expect(await DeviceApproval.code(key), code);
    });

    test('old requests aren’t offered', () {
      final old = ApprovalRequest(
        id: 'r',
        publicKey: Uint8List(32),
        device: 'x',
        created: DateTime.now().subtract(const Duration(minutes: 11)),
      );
      expect(old.isOpen(DateTime.now()), isFalse);
    });

    test('a phone that hasn’t unlocked the vault says so instead of failing silently (#26)', () async {
      await VaultSetup.ensure('u1');
      await VaultSetup.requestApproval('u1', device: 'A new phone');
      final seen = (await VaultSetup.waitingForApproval('u1').first).single;
      await VaultSetup.signedOut('u1'); // signed in again here, before approval or the recovery key
      final locked = isA<AccountError>().having((e) => e.message, 'message', VaultSetup.lockedMessage);
      await expectLater(VaultSetup.newRecoveryKey('u1'), throwsA(locked));
      await expectLater(VaultSetup.approve('u1', seen), throwsA(locked));
      expect(server.requests[seen.id]!.answered, isFalse);
    });

    test('a request that has closed can’t be approved', () async {
      await VaultSetup.ensure('u1');
      await VaultSetup.requestApproval('u1', device: 'A new phone');
      final seen = (await VaultSetup.waitingForApproval('u1').first).single;
      final late = ApprovalRequest(
        id: seen.id,
        publicKey: seen.publicKey,
        device: seen.device,
        created: DateTime.now().subtract(const Duration(minutes: 11)),
      );
      expect(VaultSetup.approve('u1', late), throwsA(isA<AccountError>()));
      expect(server.requests[seen.id]!.answered, isFalse, reason: 'nothing was sealed or sent');
    });
  });

  group('Approve a new phone screen', () {
    testWidgets('shows the waiting phone with its code, and declining removes it', (tester) async {
      late PendingApproval pending;
      await tester.runAsync(() async {
        await VaultSetup.ensure('u1');
        pending = await VaultSetup.requestApproval('u1', device: 'An Android phone');
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [accountProvider.overrideWith(_SignedInAs.new)],
          child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const ApproveDevicesScreen()),
        ),
      );
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(find.text('An Android phone'), findsOneWidget);
      expect(find.text(pending.code), findsOneWidget);
      await tester.ensureVisible(find.text('Decline'));
      await tester.tap(find.text('Decline'));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(server.requests, isEmpty);
      expect(find.text('An Android phone'), findsNothing);
      await tester.runAsync(() => expectLater(pending.approved, throwsA(isA<ApprovalDeclined>())));
    });
  });

  group('Approve this phone screen', () {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('asks for approval as soon as it opens and shows the code (${platform.name})', (tester) async {
        await tester.runAsync(() => VaultSetup.ensure('u1'));
        // The screen opens right after sign-in, so the account is already known.
        final container = ProviderContainer(overrides: [accountProvider.overrideWith(_SignedInAs.new)]);
        addTearDown(container.dispose);
        await tester.runAsync(() => container.read(accountProvider.future));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light).copyWith(platform: platform),
              home: const ApproveThisPhoneScreen(),
            ),
          ),
        );
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump();
        }
        expect(tester.takeException(), isNull);
        expect(server.requests, hasLength(1), reason: 'the request reached the server');
        final waiting = (await tester.runAsync(() => VaultSetup.waitingForApproval('u1').first))!.single;
        final code = (await tester.runAsync(() => DeviceApproval.code(waiting.publicKey)))!;
        expect(find.text(code), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        // Let the request's ten-minute wait run out.
        await tester.pump(ApprovalRequest.lifetime + const Duration(seconds: 1));
      });
    }
  });

  group('Recovery key screen', () {
    Future<bool?> show(WidgetTester tester, RecoveryKey key) async {
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => result = await Navigator.of(
                  context,
                ).push<bool>(MaterialPageRoute(builder: (_) => RecoveryKeyScreen(recovery: key))),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      addTearDown(() => result);
      return result;
    }

    testWidgets('shows all eight groups and can’t be left before saving', (tester) async {
      final key = RecoveryKey.generate();
      await show(tester, key);
      for (final g in key.groups) {
        expect(find.text(g), findsWidgets);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(RecoveryKeyScreen), findsOneWidget);
    });

    testWidgets('asks for the last group, and only the right one lets you go', (tester) async {
      final key = RecoveryKey.generate();
      await show(tester, key);
      await tester.ensureVisible(find.text('I’ve saved it'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('I’ve saved it'));
      await tester.pumpAndSettle();
      final wrong = key.groups.last == 'ZZZZ' ? 'YYYY' : 'ZZZZ';
      await tester.enterText(find.byType(TextField), wrong);
      await tester.ensureVisible(find.text('Check'));
      await tester.tap(find.text('Check'));
      await tester.pumpAndSettle();
      expect(find.textContaining('That’s not it'), findsOneWidget);
      await tester.enterText(find.byType(TextField), key.groups.last.toLowerCase());
      await tester.ensureVisible(find.text('Check'));
      await tester.tap(find.text('Check'));
      await tester.pumpAndSettle();
      expect(find.byType(RecoveryKeyScreen), findsNothing);
    });
  });
}

/// The server, in memory. Offline throws; [someoneElseCreates] makes the next
/// create lose to another phone.
class _FakeServer implements VaultServer {
  final boxes = <String, Uint8List>{};
  bool offline = false;
  bool someoneElseCreates = false;

  void _check() {
    if (offline) throw StateError('offline');
  }

  @override
  Future<Uint8List?> recoveryBox(String uid) async {
    _check();
    return boxes[uid];
  }

  @override
  Future<bool> createVault(String uid, Uint8List recoveryBox) async {
    _check();
    if (someoneElseCreates) {
      someoneElseCreates = false;
      boxes[uid] = await VaultCrypto.sealVaultKey(VaultCrypto.newKey(), RecoveryKey.generate(), uid: uid);
      return false;
    }
    if (boxes.containsKey(uid)) return false;
    boxes[uid] = recoveryBox;
    return true;
  }

  @override
  Future<void> replaceRecoveryBox(String uid, Uint8List recoveryBox) async {
    _check();
    boxes[uid] = recoveryBox;
  }

  @override
  Future<void> deleteVault(String uid) async {
    _check();
    boxes.remove(uid);
  }

  final requests = <String, ApprovalRequest>{};
  final _changes = StreamController<void>.broadcast();
  var _nextId = 0;

  /// What a server in the middle could do: swap the new phone's key for its
  /// own before the approving phone sees it.
  Uint8List? swapPublicKeyFor;

  @override
  Future<String> requestApproval(String uid, {required Uint8List publicKey, required String device}) async {
    _check();
    final id = 'r${_nextId++}';
    requests[id] = ApprovalRequest(
      id: id,
      publicKey: swapPublicKeyFor ?? publicKey,
      device: device,
      created: DateTime.now(),
    );
    _changes.add(null);
    return id;
  }

  /// Listening first, then sending what's there now, the way Firestore's
  /// live updates behave, so no change slips between the two.
  Stream<T> _live<T>(T Function() read) {
    StreamSubscription<void>? sub;
    late final StreamController<T> out;
    out = StreamController<T>(
      onListen: () {
        sub = _changes.stream.listen((_) => out.add(read()));
        out.add(read());
      },
      onCancel: () => sub?.cancel(),
    );
    return out.stream;
  }

  @override
  Stream<ApprovalRequest?> watchRequest(String uid, String requestId) => _live(() => requests[requestId]);

  @override
  Stream<List<ApprovalRequest>> pendingRequests(String uid) => _live(() => requests.values.toList());

  @override
  Future<void> answerRequest(
    String uid,
    String requestId, {
    required Uint8List approverKey,
    required Uint8List box,
  }) async {
    _check();
    final r = requests[requestId]!;
    requests[requestId] = ApprovalRequest(
      id: r.id,
      publicKey: r.publicKey,
      device: r.device,
      created: r.created,
      approverKey: approverKey,
      box: box,
    );
    _changes.add(null);
  }

  @override
  Future<void> removeRequest(String uid, String requestId) async {
    requests.remove(requestId);
    _changes.add(null);
  }
}

class _SignedInAs extends AccountNotifier {
  @override
  Future<Account?> build() async => const Account(uid: 'u1', method: SignInMethod.google, email: 'test@example.com');
}
