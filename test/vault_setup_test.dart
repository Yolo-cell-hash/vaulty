import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/screens/recovery_key_screen.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/vault_setup.dart';
import 'package:vaulty/theme/app_theme.dart';

/// Putting a vault key on a phone, and handing the person their recovery key.
void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('Vault setup', () {
    test('the first sign-in makes a vault and a recovery key that opens it', () async {
      final recovery = await VaultSetup.ensure('u1');
      expect(recovery, isNotNull);
      final vaultKey = await VaultKeyStore.deviceKey('u1');
      expect(vaultKey, hasLength(32));
      final box = await VaultKeyStore.pendingRecoveryBox('u1');
      expect(await VaultCrypto.openVaultKey(box!, recovery!, uid: 'u1'), vaultKey);
    });

    test('signing in again on the same phone keeps the vault', () async {
      await VaultSetup.ensure('u1');
      final before = await VaultKeyStore.deviceKey('u1');
      expect(await VaultSetup.ensure('u1'), isNull);
      expect(await VaultKeyStore.deviceKey('u1'), before);
    });

    test('a new recovery key replaces the old one for the same vault', () async {
      final old = (await VaultSetup.ensure('u1'))!;
      final vaultKey = await VaultKeyStore.deviceKey('u1');
      final fresh = await VaultSetup.newRecoveryKey('u1');
      final box = (await VaultKeyStore.pendingRecoveryBox('u1'))!;
      expect(await VaultCrypto.openVaultKey(box, fresh, uid: 'u1'), vaultKey);
      expect(VaultCrypto.openVaultKey(box, old, uid: 'u1'), throwsA(isA<SealError>()));
    });

    test('signing out forgets this phone’s key; deleting forgets everything', () async {
      await VaultSetup.ensure('u1');
      await VaultSetup.signedOut('u1');
      expect(await VaultKeyStore.deviceKey('u1'), isNull);
      expect(await VaultKeyStore.pendingRecoveryBox('u1'), isNotNull);
      await VaultSetup.deleted('u1');
      expect(await VaultKeyStore.pendingRecoveryBox('u1'), isNull);
    });

    test('accounts never share a vault key', () async {
      await VaultSetup.ensure('u1');
      await VaultSetup.ensure('u2');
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
