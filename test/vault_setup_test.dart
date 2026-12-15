import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/screens/recovery_key_screen.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/vault_server.dart';
import 'package:vaulty/services/vault_setup.dart';
import 'package:vaulty/theme/app_theme.dart';

/// Putting a vault key on a phone, and handing the person their recovery key.
void main() {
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
}
