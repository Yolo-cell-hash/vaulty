import 'dart:async';
import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/data/vault_owner.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/account_screen.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/email_auth.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/vault_server.dart';
import 'package:vaulty/services/vault_setup.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/state/sync_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/change_password_sheet.dart';
import 'package:vaulty/widgets/common.dart';

/// You, then Account, then Change password: for email accounts only. It
/// changes the sign-in and nothing about the vault, here or on another phone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('asking Firebase', () {
    late _User user;
    late _Firebase firebase;

    setUp(() {
      user = _User();
      firebase = _Firebase(user);
    });

    Future<void> change() =>
        FirebaseEmailAuth.using(firebase).changePassword(current: 'old password', next: 'new password');

    Matcher says(String text) => throwsA(isA<AccountError>().having((e) => e.message, 'message', contains(text)));

    test('confirms the current password first, then sets the new one', () async {
      await change();
      expect(user.calls, ['confirm jay@example.com old password', 'update new password']);
      // Any sign-out would fail the test: _Firebase doesn't have one.
    });

    test('a wrong current password changes nothing, and says which password', () async {
      for (final code in ['invalid-credential', 'wrong-password', 'invalid-login-credentials']) {
        user = _User()..refuseConfirm = code;
        firebase = _Firebase(user);
        await expectLater(change(), says('That isn’t your current password.'));
        expect(user.calls, hasLength(1), reason: 'never reached the update ($code)');
      }
    });

    test('offline or after too many tries, nothing is changed', () async {
      user.refuseConfirm = 'network-request-failed';
      await expectLater(change(), says('No connection'));
      user.refuseConfirm = 'too-many-requests';
      await expectLater(change(), says('Too many tries'));
      expect(user.calls.where((c) => c.startsWith('update')), isEmpty);
    });

    test('a password Firebase finds too weak is explained', () async {
      user.refuseUpdate = 'weak-password';
      await expectLater(change(), says('stronger password'));
    });

    test('a connection lost during the change doesn’t claim it failed', () async {
      user.refuseUpdate = 'network-request-failed';
      await expectLater(change(), says('may already have changed'));
    });

    test('with nobody signed in any more, says so', () async {
      firebase = _Firebase(null);
      await expectLater(change(), says('Your sign-in has expired'));
    });
  });

  test('deleting an account and changing its password explain a wrong password alone', () {
    expect(explainPasswordError('wrong-password'), 'That password isn’t right.');
    expect(explainPasswordError('invalid-credential'), 'That password isn’t right.');
    expect(explainPasswordError('too-many-requests'), explainEmailError('too-many-requests'));
  });

  group('the sheet', () {
    late _EmailAuth auth;

    setUp(() => auth = _EmailAuth());

    Future<void> open(WidgetTester tester, {TargetPlatform platform = TargetPlatform.android}) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [emailAuthProvider.overrideWithValue(auth)],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light).copyWith(platform: platform),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(onPressed: () => showChangePasswordSheet(context), child: const Text('go')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
    }

    testWidgets('says what changes and what doesn’t', (tester) async {
      await open(tester);
      expect(find.textContaining('Your vault stays on this phone'), findsOneWidget);
      expect(find.textContaining('your recovery key still works'), findsOneWidget);
      expect(find.textContaining('signed out within an hour'), findsOneWidget);
    });

    testWidgets('checks both passwords before asking Firebase', (tester) async {
      await open(tester);
      await _submit(tester);
      expect(find.text('Enter your current password.'), findsOneWidget);
      expect(find.text('Choose a password.'), findsOneWidget);

      await _fill(tester, current: 'old password', next: 'short');
      await _submit(tester);
      expect(find.text('Enter your current password.'), findsNothing);
      expect(find.text('Use at least $minPasswordLength characters.'), findsOneWidget);

      await _fill(tester, next: 'old password');
      await _submit(tester);
      expect(find.text('That’s your current password. Choose a new one.'), findsOneWidget);
      expect(auth.changes, isEmpty);
    });

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('changes it, closes and says so (${platform.name})', (tester) async {
        await open(tester, platform: platform);
        await _fill(tester, current: 'old password', next: 'new password');
        await _submit(tester);
        await tester.pump(const Duration(milliseconds: 500));
        expect(auth.changes, [('old password', 'new password')]);
        expect(find.byType(ChangePasswordSheet), findsNothing);
        expect(find.text('Password changed'), findsOneWidget);
        expect(find.text('go'), findsOneWidget);
        await tester.pumpAndSettle(const Duration(seconds: 5));
      });
    }

    testWidgets('a wrong current password stays on the sheet, to try again', (tester) async {
      auth.failWith = const AccountError('That isn’t your current password.');
      await open(tester);
      await _fill(tester, current: 'wrong one', next: 'new password');
      await _submit(tester);
      expect(find.text('That isn’t your current password.'), findsOneWidget);
      expect(find.text('Password changed'), findsNothing);

      auth.failWith = null;
      await _fill(tester, current: 'old password');
      await _submit(tester);
      expect(auth.changes.last, ('old password', 'new password'));
      expect(find.byType(ChangePasswordSheet), findsNothing);
    });

    testWidgets('a second tap while it’s changing does nothing', (tester) async {
      auth.hold = Completer<void>();
      await open(tester);
      await _fill(tester, current: 'old password', next: 'new password');
      await tester.tap(_button);
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(auth.changes, hasLength(1));
      auth.hold!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(ChangePasswordSheet), findsNothing);
    });

    for (final fails in [false, true]) {
      testWidgets('closed while it’s changing, still says it ${fails ? 'failed' : 'worked'}, and closes nothing else', (
        tester,
      ) async {
        auth.hold = Completer<void>();
        if (fails) auth.failWith = const AccountError('That isn’t your current password.');
        await open(tester);
        await _fill(tester, current: 'old password', next: 'new password');
        await tester.tap(_button);
        await tester.pump();
        // Outside the sheet, as a swipe down would.
        await tester.tapAt(const Offset(10, 10));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(ChangePasswordSheet), findsNothing);
        auth.hold!.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text(fails ? 'That isn’t your current password.' : 'Password changed'), findsOneWidget);
        expect(find.text('go'), findsOneWidget);
      });
    }

    for (final fails in [false, true]) {
      testWidgets('still sliding away when it ${fails ? 'fails' : 'works'}, says so, and closes nothing else', (
        tester,
      ) async {
        auth.hold = Completer<void>();
        if (fails) auth.failWith = const AccountError('That isn’t your current password.');
        await open(tester);
        await _fill(tester, current: 'old password', next: 'new password');
        await tester.tap(_button);
        await tester.pump();
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.byType(ChangePasswordSheet), findsOneWidget, reason: 'on its way out');
        auth.hold!.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(ChangePasswordSheet), findsNothing);
        expect(find.text('go'), findsOneWidget);
        expect(find.text(fails ? 'That isn’t your current password.' : 'Password changed'), findsOneWidget);
      });
    }

    testWidgets('a password manager is offered the new password only once it’s in place', (tester) async {
      List<Object?> offered() => [
        for (final call in tester.testTextInput.log)
          if (call.method == 'TextInput.finishAutofillContext') call.arguments,
      ];
      await open(tester);
      await _fill(tester, current: 'old password', next: 'new password');
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byType(ChangePasswordSheet), findsNothing);
      expect(offered(), [false], reason: 'closed without changing it');

      tester.testTextInput.log.clear();
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await _fill(tester, current: 'old password', next: 'new password');
      await _submit(tester);
      expect(offered().first, isTrue);
    });

    testWidgets('the keyboard’s Next key goes on to the new password', (tester) async {
      await open(tester);
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pump();
      final field = find.descendant(
        of: find.byKey(const Key('new-password-field')),
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    });

    testWidgets('each password shows only when its own eye is tapped', (tester) async {
      await open(tester);
      bool hidden(String key) => tester
          .widget<EditableText>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(EditableText)))
          .obscureText;
      expect(hidden('current-password-field'), isTrue);
      expect(hidden('new-password-field'), isTrue);
      await tester.tap(find.byTooltip('Show new password'));
      await tester.pump();
      expect(hidden('current-password-field'), isTrue);
      expect(hidden('new-password-field'), isFalse);
    });

    testWidgets('fits a short phone with large text and the keyboard up', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(tester);
      expect(tester.takeException(), isNull);
      await _fill(tester, current: 'old password', next: 'new password');
      await _submit(tester);
      expect(auth.changes, hasLength(1));
    });
  });

  group('the account and its vault', () {
    late _AccountAuth account;
    late _EmailAuth email;
    late Uint8List key;

    const jay = Account(uid: 'u1', method: SignInMethod.email, email: 'jay@example.com');

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      Future<Database> open() => databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: VaultDatabase.schemaVersion,
          onConfigure: VaultDatabase.onConfigure,
          onCreate: VaultDatabase.onCreate,
          onUpgrade: VaultDatabase.onUpgrade,
          onOpen: VaultDatabase.onOpen,
        ),
      );
      VaultDatabase.useForTesting(await open(), reopen: open);
      AccountNotifier.auth = account = _AccountAuth();
      email = _EmailAuth();
      initialSettings = const AppSettings(onboarded: true, name: 'Jay', owner: 'u1');
      key = VaultCrypto.newKey();
      VaultSetup.server = _VaultServer(await VaultCrypto.sealVaultKey(key, RecoveryKey.generate(), uid: 'u1'));
      await VaultKeyStore.saveDeviceKey('u1', key);
      addTearDown(() async {
        (await VaultDatabase.instance).close();
        AccountNotifier.auth = const FirebaseAccountAuth();
        VaultSetup.server = const FirestoreVaultServer();
      });
    });

    ProviderContainer container() {
      final c = ProviderContainer(
        overrides: [itemSyncProvider.overrideWith(_Sync.new), emailAuthProvider.overrideWithValue(email)],
      );
      addTearDown(c.dispose);
      return c;
    }

    Future<void> saveItem(ProviderContainer c) async {
      await VaultOwner.claim('u1');
      await c.read(vaultProvider.future);
      await c
          .read(vaultProvider.notifier)
          .save(
            Memory(
              id: 'a',
              title: 'Passport',
              createdAt: DateTime.utc(2026, 1, 1),
              updatedAt: DateTime.utc(2026, 1, 1),
            ),
          );
    }

    /// Everything a vault on a phone is: the item, whose it is, and its key.
    Future<void> expectVaultKept() async {
      final rows = await (await VaultDatabase.instance).rawQuery('SELECT id FROM memories');
      expect(rows.map((r) => r['id']), ['a']);
      expect(await VaultOwner.read(), 'u1');
      expect(await VaultKeyStore.deviceKey('u1'), key);
    }

    Future<ProviderContainer> openAccount(WidgetTester tester, Account who, {bool withItem = false}) async {
      tester.view.physicalSize = const Size(412, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      account.signedIn = who;
      final c = container();
      // Before the page is up: the vault loads in real time, not the test's.
      if (withItem) await tester.runAsync(() => saveItem(c));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const AccountScreen()),
        ),
      );
      await _settle(tester);
      return c;
    }

    for (final method in SignInMethod.values) {
      final offered = method == SignInMethod.email;
      testWidgets('${method.label} accounts ${offered ? 'can' : 'aren’t offered to'} change a password', (
        tester,
      ) async {
        await openAccount(tester, Account(uid: 'u1', method: method, email: 'jay@example.com'));
        expect(find.text('Sign out'), findsOneWidget, reason: 'the page is up');
        expect(find.text('Change password'), offered ? findsOneWidget : findsNothing);
        await _finish(tester);
      });
    }

    testWidgets('it’s there before this phone has unlocked the vault, since it needs no key', (tester) async {
      await tester.runAsync(() => VaultKeyStore.forgetDeviceKey('u1'));
      await openAccount(tester, jay);
      expect(find.text('Unlock your vault'), findsOneWidget);
      expect(find.text('Change password'), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('changing it keeps this phone signed in, with its vault and key', (tester) async {
      final c = await openAccount(tester, jay, withItem: true);
      await tester.tap(find.text('Change password'));
      await _settle(tester);
      await _fill(tester, current: 'old password', next: 'new password');
      await _submit(tester, settle: false);
      await _settle(tester);

      expect(email.changes, [('old password', 'new password')]);
      expect(find.text('Password changed'), findsOneWidget);
      expect(find.byType(AccountScreen), findsOneWidget);
      expect(c.read(accountProvider).value, same(jay));
      expect(account.signOuts, 0);
      expect(c.read(settingsProvider).onboarded, isTrue);
      await tester.runAsync(expectVaultKept);
      await _finish(tester);
    });

    test('another phone it signs out keeps its vault, and signing back in there opens it', () async {
      // Firebase has ended this phone's sign-in, so [AccountService.current]
      // finds nobody. The phone still has its items and its key.
      account.signedIn = null;
      final c = container();
      expect(await c.read(accountProvider.future), isNull, reason: 'the sign-in gate');
      await saveItem(c);
      await expectVaultKept();

      account.next = jay;
      final back = await c
          .read(accountProvider.notifier)
          .signIn(SignInMethod.email, eraseOther: () async => fail('nothing to erase'));
      expect(back!.vault, isA<VaultReady>(), reason: 'no approval or recovery key needed');
      expect(account.signOuts, 0);
      await expectVaultKept();
    });
  });
}

Future<void> _fill(WidgetTester tester, {String? current, String? next}) async {
  if (current != null) await tester.enterText(find.byKey(const Key('current-password-field')), current);
  if (next != null) await tester.enterText(find.byKey(const Key('new-password-field')), next);
  await tester.pump();
}

/// The sheet's button; its title and the account's row say the same.
final _button = find.descendant(of: find.byType(ChangePasswordSheet), matching: find.byType(VButton));

Future<void> _submit(WidgetTester tester, {bool settle = true}) async {
  await tester.ensureVisible(_button);
  await tester.pump();
  await tester.tap(_button);
  if (settle) await tester.pumpAndSettle();
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// The page and its toast leave timers behind; let them lapse once it's gone.
Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 5));
}

/// Firebase with someone signed in. Anything else asked of it, such as a
/// sign-out, fails the test.
class _Firebase extends Fake implements FirebaseAuth {
  _Firebase(this.currentUser);

  @override
  final User? currentUser;
}

class _User extends Fake implements User {
  String? refuseConfirm;
  String? refuseUpdate;
  final calls = <String>[];

  @override
  String get email => 'jay@example.com';

  @override
  Future<UserCredential> reauthenticateWithCredential(AuthCredential credential) async {
    final typed = credential as EmailAuthCredential;
    calls.add('confirm ${typed.email} ${typed.password}');
    if (refuseConfirm != null) throw FirebaseAuthException(code: refuseConfirm!);
    return _Credential();
  }

  @override
  Future<void> updatePassword(String newPassword) async {
    calls.add('update $newPassword');
    if (refuseUpdate != null) throw FirebaseAuthException(code: refuseUpdate!);
  }
}

class _Credential extends Fake implements UserCredential {}

class _EmailAuth extends Fake implements EmailAuth {
  AccountError? failWith;
  Completer<void>? hold;
  final changes = <(String, String)>[];

  @override
  Future<void> changePassword({required String current, required String next}) async {
    changes.add((current, next));
    await hold?.future;
    if (failWith != null) throw failWith!;
  }
}

class _AccountAuth extends Fake implements AccountAuth {
  Account? signedIn;
  Account? next;
  var signOuts = 0;

  @override
  Future<Account?> current() async => signedIn;

  @override
  Future<Account?> signIn(SignInMethod method) async => signedIn = next;

  @override
  Future<void> signOut() async => signOuts++;

  @override
  Stream<void> ended() => const Stream.empty();
}

/// The account's vault record, read only: writing to it fails the test.
class _VaultServer extends Fake implements VaultServer {
  _VaultServer(this.box);
  final Uint8List box;

  @override
  Future<Uint8List?> recoveryBox(String uid) async => box;
}

class _Sync extends ItemSyncNotifier {
  @override
  Future<SyncResult?> now() async => null;

  @override
  void soon() {}
}
