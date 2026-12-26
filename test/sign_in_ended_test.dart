import 'dart:async';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/app.dart';
import 'package:vaulty/data/sync_ledger.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/data/vault_owner.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/account_screen.dart';
import 'package:vaulty/screens/capture/quick_capture_screen.dart';
import 'package:vaulty/screens/email_sign_in_screen.dart';
import 'package:vaulty/screens/enter_recovery_key_screen.dart';
import 'package:vaulty/screens/home_shell.dart';
import 'package:vaulty/screens/memory_editor_screen.dart';
import 'package:vaulty/screens/recovery_key_screen.dart';
import 'package:vaulty/screens/sign_in_gate_screen.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/analytics.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/item_server.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/reachability.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/vault_server.dart';
import 'package:vaulty/services/vault_setup.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/state/sync_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/adaptive.dart';
import 'package:vaulty/widgets/common.dart';
import 'package:vaulty/widgets/flow_sheet.dart';
import 'package:vaulty/widgets/group_widgets.dart';
import 'package:vaulty/widgets/person_widgets.dart';
import 'package:vaulty/widgets/splash_intro.dart';

/// Firebase ends this phone's sign-in from elsewhere, as it does within an
/// hour of a password change on another phone. The vault here is untouched,
/// the sign-in gate says what happened, and the same account opens it again.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  const sam = Account(uid: 'u1', method: SignInMethod.email, email: 'sam@example.com');

  late _Auth auth;
  late _VaultServer vaults;
  late _Sync sync;
  late Uint8List vaultKey;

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
    final files = Directory.systemTemp.createTempSync('vaulty_sign_in_ended');
    AttachmentStore.supportDirectory = () async => files;
    AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
    AccountNotifier.auth = auth = _Auth()..signedIn = sam;
    VaultSetup.server = vaults = _VaultServer();
    Reachability.check = () async => true;
    initialSettings = const AppSettings(onboarded: true, name: 'Sam', owner: 'u1');

    // This phone holds Sam's vault and its key.
    vaultKey = VaultCrypto.newKey();
    vaults.boxes['u1'] = await VaultCrypto.sealVaultKey(vaultKey, RecoveryKey.generate(), uid: 'u1');
    await VaultKeyStore.saveDeviceKey('u1', vaultKey);
    await VaultOwner.claim('u1');

    addTearDown(() async {
      (await VaultDatabase.instance).close();
      AccountNotifier.auth = const FirebaseAccountAuth();
      VaultSetup.server = const FirestoreVaultServer();
      AttachmentStore.useKeyForTesting(null);
      files.deleteSync(recursive: true);
    });
  });

  Memory item(String id) =>
      Memory(id: id, title: 'Item $id', createdAt: DateTime.utc(2026, 1, 1), updatedAt: DateTime.utc(2026, 1, 1));

  /// How many changes the account still hasn't had, from the real records.
  Future<int> unsynced(ProviderContainer c) async => ItemSync.pending(
    mine: await c.read(vaultProvider.notifier).syncSnapshot(),
    known: await const DbSyncLedger().entries('u1'),
  );

  Future<void> expectVaultKept(ProviderContainer c, {required int items}) async {
    expect(await c.read(vaultProvider.notifier).snapshot(), hasLength(items));
    expect(await VaultOwner.read(), 'u1');
    expect(await VaultKeyStore.deviceKey('u1'), vaultKey);
  }

  group('while Vaulty is open', () {
    late ProviderContainer container;

    /// Every account this phone went through, with whether it was onboarded.
    late List<(String?, bool)> seen;

    Future<void> turn() => Future<void>.delayed(const Duration(milliseconds: 20));

    setUp(() async {
      sync = _Sync();
      container = ProviderContainer(overrides: [itemSyncProvider.overrideWith(() => sync)]);
      addTearDown(container.dispose);
      expect((await container.read(accountProvider.future))?.uid, 'u1');
      seen = [];
      container.listen(
        accountProvider,
        (_, now) => seen.add((now.value?.uid, container.read(settingsProvider).onboarded)),
      );
      await container.read(vaultProvider.future);
      await container.read(vaultProvider.notifier).save(item('a'));
      await turn();
    });

    test('nobody is signed in any more, and the vault, owner, key and unsynced changes stay', () async {
      expect(await unsynced(container), 1);
      auth.endElsewhere();
      await turn();

      expect(container.read(accountProvider).value, isNull);
      expect(sync.cancels, 1, reason: 'nothing to sync with');
      expect(auth.signOuts, 0);
      await expectVaultKept(container, items: 1);
      expect(await unsynced(container), 1);
      final settings = container.read(settingsProvider);
      expect(settings.onboarded, isTrue, reason: 'the gate, not onboarding');
      expect(settings.signedOut, isFalse);
      expect((settings.name, settings.owner), ('Sam', 'u1'));
    });

    test('signing back in opens it with no approval or recovery key, and sends what was waiting', () async {
      auth.endElsewhere();
      await turn();
      auth.next = sam;
      final back = await container
          .read(accountProvider.notifier)
          .signIn(SignInMethod.email, eraseOther: () async => fail('nothing to erase'));
      expect(back!.vault, isA<VaultReady>());
      expect(sync.nowCalls, 1);
      await expectVaultKept(container, items: 1);

      // And it's watched again from there.
      auth.endElsewhere();
      await turn();
      expect(container.read(accountProvider).value, isNull);
    });

    test('a passing report changes nothing while Firebase still has them signed in', () async {
      auth.report();
      await turn();
      expect(container.read(accountProvider).value, sam);
      expect(sync.cancels, 0);
    });

    test('their own sign-out isn’t taken for one', () async {
      expect(await container.read(accountProvider.notifier).signOut(), isTrue);
      await turn();
      expect(seen, [(null, false)], reason: 'straight back to onboarding, never by way of the gate');
    });

    test('nor is deleting the account', () async {
      expect(await container.read(accountProvider.notifier).delete(), isTrue);
      await turn();
      expect(seen, [(null, false)]);
    });

    test('nor is a sign-in that gets undone', () async {
      auth.endElsewhere();
      await turn();
      seen.clear();
      vaults.offline = true;
      auth.next = sam;
      await expectLater(container.read(accountProvider.notifier).signIn(SignInMethod.email), throwsStateError);
      await turn();
      expect(seen, isEmpty);
      await expectVaultKept(container, items: 1);
    });

    test('one that ends during a sign-out they think better of is still noticed, with nothing erased', () async {
      sync.unsyncedCount = 1;
      final out = await container
          .read(accountProvider.notifier)
          .signOut(
            eraseUnsynced: (_) async {
              auth.endElsewhere();
              await turn();
              expect(container.read(accountProvider).value, sam, reason: 'not while they’re deciding');
              return false;
            },
          );
      expect(out, isFalse);
      await turn();
      expect(container.read(accountProvider).value, isNull);
      expect(container.read(settingsProvider).onboarded, isTrue);
      await expectVaultKept(container, items: 1);
    });
  });

  for (final (why, error) in const [
    ('being offline', SyncOffline()),
    ('App Check or the rules refusing', AccountError('Your sign-in has expired. Sign in again.')),
  ]) {
    test('$why doesn’t sign anyone out', () async {
      ItemSyncNotifier.server = _RefusingServer(error);
      addTearDown(() => ItemSyncNotifier.server = const FirestoreItemServer());
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(accountProvider.future);
      await container.read(vaultProvider.future);
      await container.read(itemSyncProvider.notifier).now();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(itemSyncProvider).error, error.message, reason: 'sync says so');
      expect(container.read(accountProvider).value, sam);
      container.read(itemSyncProvider.notifier).cancel();
    });
  }

  group('the sign-in gate', () {
    Future<ProviderContainer> pumpApp(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      sync = _Sync();
      final container = ProviderContainer(
        overrides: [
          itemSyncProvider.overrideWith(() => sync),
          storageProvider.overrideWith((ref) => Stream.value(null)),
          tagsProvider.overrideWith((ref) async => const <Tag>[]),
          archivedProvider.overrideWith((ref) async => const <Memory>[]),
          biometricProvider.overrideWith((ref) async => Biometric.faceId),
          splashDoneProvider.overrideWith(_Splash.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const RootGate()),
        ),
      );
      await _settle(tester);
      return container;
    }

    NavigatorState navigator(WidgetTester tester) => tester.state<NavigatorState>(find.byType(Navigator).first);

    void expectReturningGate() {
      expect(find.byType(SignInGateScreen), findsOneWidget);
      expect(find.textContaining('Your sign-in\nhas ended.', findRichText: true), findsOneWidget);
      expect(find.textContaining('Your vault is still on this phone'), findsOneWidget);
      expect(find.textContaining('Vaulty now keeps an encrypted copy'), findsNothing);
    }

    testWidgets('takes over from an open page, says the sign-in ended, and opens email on Sign in', (tester) async {
      final container = await pumpApp(tester);
      expect(find.byType(HomeShell), findsOneWidget);
      unawaited(navigator(tester).push(screenRoute<void>(AppScreen.account, (_) => const AccountScreen())));
      await _settle(tester);
      expect(find.byType(AccountScreen), findsOneWidget);

      auth.endElsewhere();
      await _settle(tester);
      expect(find.byType(AccountScreen), findsNothing);
      expect(find.byType(HomeShell), findsNothing);
      expectReturningGate();

      await tester.tap(find.text('Continue with email'));
      await _settle(tester);
      expect(tester.widget<EmailSignInScreen>(find.byType(EmailSignInScreen)).start, EmailStep.signIn);
      expect(find.text('Create an account'), findsOneWidget, reason: 'still a tap away');
      navigator(tester).pop(true);
      auth.next = sam;
      await _settle(tester);
      await _settle(tester);
      expect(find.byType(SignInGateScreen), findsNothing);
      expect(find.byType(RecoveryKeyScreen), findsNothing);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(container.read(accountProvider).value, sam);
      await _finish(tester);
    }, variant: _phones);

    testWidgets('meets them at the next launch too', (tester) async {
      auth.signedIn = null;
      await pumpApp(tester);
      expectReturningGate();
      await _finish(tester);
    });

    testWidgets('knows them by the vault when the settings have no account yet', (tester) async {
      initialSettings = const AppSettings(onboarded: true, name: 'Sam');
      auth.signedIn = null;
      await pumpApp(tester);
      expectReturningGate();
      await _finish(tester);
    });

    testWidgets('someone from before accounts is met as before, with email on making one', (tester) async {
      await tester.runAsync(VaultOwner.release);
      initialSettings = const AppSettings(onboarded: true, name: 'Sam');
      auth.signedIn = null;
      await pumpApp(tester);
      expect(find.textContaining('Vaulty now keeps an encrypted copy'), findsOneWidget);
      expect(find.textContaining('has ended', findRichText: true), findsNothing);
      await tester.tap(find.text('Continue with email'));
      await _settle(tester);
      expect(tester.widget<EmailSignInScreen>(find.byType(EmailSignInScreen)).start, EmailStep.create);
      await _finish(tester);
    });

    testWidgets('waits for a memory being added, which still saves', (tester) async {
      final container = await pumpApp(tester);
      unawaited(navigator(tester).push(screenRoute<void>(AppScreen.account, (_) => const AccountScreen())));
      await _settle(tester);
      unawaited(
        presentFlow<void>(
          tester.element(find.byType(AccountScreen)),
          AppScreen.editor,
          (_) => MemoryEditorScreen(initial: item('new'), isNew: true),
        ),
      );
      await _settle(tester);
      await tester.enterText(find.byType(TextField).first, 'Boiler service');

      auth.endElsewhere();
      await _settle(tester);
      expect(container.read(accountProvider).value, isNull);
      expect(find.byType(MemoryEditorScreen), findsOneWidget);
      expect(find.text('Boiler service'), findsOneWidget);

      await tester.tap(find.text('Save to vault'));
      await _settle(tester);
      await _settle(tester);
      expect(find.byType(MemoryEditorScreen), findsNothing);
      expect(find.byType(AccountScreen), findsNothing, reason: 'the page under it goes with it');
      expectReturningGate();
      final kept = await tester.runAsync(() => container.read(vaultProvider.notifier).snapshot());
      expect(kept!.map((m) => m.title), ['Boiler service']);
      await _finish(tester);
    }, variant: _phones);

    testWidgets('waits through every step of adding a memory', (tester) async {
      await pumpApp(tester);
      unawaited(
        presentFlow<void>(
          tester.element(find.byType(HomeShell)),
          AppScreen.quickCapture,
          (_) => const QuickCaptureScreen(initialText: 'Boiler service on 3 March 2031'),
        ),
      );
      await _settle(tester);
      auth.endElsewhere();
      await _settle(tester);
      expect(find.byType(QuickCaptureScreen), findsOneWidget);
      await tester.ensureVisible(find.text('Edit details'));
      await tester.tap(find.text('Edit details'));
      await _settle(tester);
      expect(find.byType(QuickCaptureScreen), findsNothing);
      expect(find.byType(MemoryEditorScreen), findsOneWidget, reason: 'the next step, not the gate');
      await tester.tap(find.text('Save to vault'));
      await _settle(tester);
      await _settle(tester);
      expect(find.byType(MemoryEditorScreen), findsNothing);
      expectReturningGate();
      await _finish(tester);
    }, variant: _phones);

    /// Reads the vault as it is on this phone.
    Future<List<Memory>> onThisPhone(WidgetTester tester, ProviderContainer c) async =>
        (await tester.runAsync(() => c.read(vaultProvider.notifier).snapshot()))!;

    for (final right in [true, false]) {
      testWidgets('stays when a ${right ? 'right' : 'wrong'} recovery key is checked after it took over', (
        tester,
      ) async {
        // This phone isn't approved yet, so it asks for the key.
        await tester.runAsync(() => VaultKeyStore.forgetDeviceKey('u1'));
        final key = RecoveryKey.generate();
        vaults.boxes['u1'] = (await tester.runAsync(() => VaultCrypto.sealVaultKey(vaultKey, key, uid: 'u1')))!;
        await pumpApp(tester);
        unawaited(
          navigator(tester).push(screenRoute<bool>(AppScreen.enterRecoveryKey, (_) => const EnterRecoveryKeyScreen())),
        );
        await _settle(tester);
        await tester.enterText(find.byType(TextField), (right ? key : RecoveryKey.generate()).formatted);
        vaults.hold = Completer<void>();
        await tester.tap(find.text('Unlock'));
        await tester.pump();

        auth.endElsewhere();
        await _settle(tester);
        expect(find.byType(EnterRecoveryKeyScreen), findsNothing);
        expect(find.byType(SignInGateScreen), findsOneWidget);
        vaults.hold!.complete();
        await _settle(tester);
        await _settle(tester);
        expect(find.byType(SignInGateScreen), findsOneWidget, reason: 'closing it would leave a blank screen');
        expect(find.text('Vault unlocked'), findsNothing);
        expect(tester.takeException(), isNull);
        await _finish(tester);
      });
    }

    testWidgets('waits for a person being added, who still saves', (tester) async {
      await pumpApp(tester);
      unawaited(showAddPersonSheet(tester.element(find.byType(HomeShell))));
      await _settle(tester);
      await tester.enterText(find.byType(TextField).last, 'Grandma Rose');
      auth.endElsewhere();
      await _settle(tester);
      expect(find.byType(PersonSheet), findsOneWidget);
      expect(find.text('Grandma Rose'), findsWidgets);

      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      await _settle(tester);
      expect(find.byType(PersonSheet), findsNothing);
      expectReturningGate();
      final people = await tester.runAsync(() => repository.loadTags());
      expect(people!.map((t) => t.name), ['Grandma Rose']);
      await _finish(tester);
    }, variant: _phones);

    testWidgets('waits for a person being added over a memory, and then for the memory', (tester) async {
      await pumpApp(tester);
      unawaited(
        presentFlow<void>(
          tester.element(find.byType(HomeShell)),
          AppScreen.editor,
          (_) => MemoryEditorScreen(initial: item('n'), isNew: true),
        ),
      );
      await _settle(tester);
      unawaited(showAddPersonSheet(tester.element(find.byType(MemoryEditorScreen))));
      await _settle(tester);
      auth.endElsewhere();
      await _settle(tester);
      expect(find.byType(PersonSheet), findsOneWidget);
      navigator(tester).pop();
      await _settle(tester);
      expect(find.byType(PersonSheet), findsNothing);
      expect(find.byType(MemoryEditorScreen), findsOneWidget);
      await _finish(tester);
    }, variant: _phones);

    testWidgets('waits for a renewal, which still saves with the page under it gone', (tester) async {
      final container = await pumpApp(tester);
      final soon = DateUtils.dateOnly(DateTime.now().add(const Duration(days: 20)));
      await tester.runAsync(
        () => container.read(vaultProvider.notifier).save(item('a').copyWith(title: 'Car insurance', expiryDate: soon)),
      );
      await _settle(tester);
      await tester.tap(find.text('Radar'));
      await _settle(tester);
      await tester.drag(find.text('Car insurance').last, const Offset(400, 0));
      await _settle(tester);
      await _settle(tester);
      expect(find.text('Save new date'), findsOneWidget);

      auth.endElsewhere();
      await _settle(tester);
      expect(find.byType(HomeShell), findsNothing);
      expect(find.text('Save new date'), findsOneWidget);
      await tester.tap(find.text('+ 2 years'));
      await tester.pump();
      await tester.tap(find.text('Save new date'));
      await _settle(tester);
      await _settle(tester);
      expectReturningGate();
      expect((await onThisPhone(tester, container)).single.expiryDate!.year, soon.year + 2);
      expect(tester.takeException(), isNull);
      await _finish(tester);
    }, variant: _phones);

    testWidgets('waits for their name being changed, which still saves', (tester) async {
      final container = await pumpApp(tester);
      await tester.tap(find.text('You'));
      await _settle(tester);
      await tester.tap(find.byWidgetPredicate((w) => w is VIconButton && w.label == 'Edit name'));
      await _settle(tester);
      final field = defaultTargetPlatform == TargetPlatform.iOS
          ? find.byType(CupertinoTextField)
          : find.byType(TextField);
      await tester.enterText(field.last, 'Samira');
      auth.endElsewhere();
      await _settle(tester);
      expect(find.text('Samira'), findsWidgets);
      await tester.tap(find.text('Save'));
      await _settle(tester);
      await _settle(tester);
      expectReturningGate();
      expect(container.read(settingsProvider).name, 'Samira');
      expect(tester.takeException(), isNull);
      await _finish(tester);
    }, variant: _phones);

    testWidgets('waits for a date being picked', (tester) async {
      await pumpApp(tester);
      DateTime? picked;
      final day = DateTime(2031, 3, 3);
      unawaited(
        pickDate(
          tester.element(find.byType(HomeShell)),
          initial: day,
          first: DateTime(2030),
          last: DateTime(2032),
          title: 'Pick a date',
        ).then((d) => picked = d),
      );
      await _settle(tester);
      auth.endElsewhere();
      await _settle(tester);
      await tester.tap(find.text(defaultTargetPlatform == TargetPlatform.iOS ? 'Done' : 'OK'));
      await _settle(tester);
      expect(picked, day);
      expectReturningGate();
      await _finish(tester);
    }, variant: _phones);

    testWidgets('doesn’t wait for a sheet with nothing typed in it', (tester) async {
      await pumpApp(tester);
      unawaited(showGroupsSheet(tester.element(find.byType(HomeShell))));
      await _settle(tester);
      expect(find.byType(GroupsSheet), findsOneWidget);
      auth.endElsewhere();
      await _settle(tester);
      expect(find.byType(GroupsSheet), findsNothing);
      expectReturningGate();
      await _finish(tester);
    }, variant: _phones);

    testWidgets('promises the vault back only to someone who still has the account', (tester) async {
      final container = await pumpApp(tester);
      await tester.runAsync(() => container.read(vaultProvider.notifier).save(item('a')));
      auth.endElsewhere();
      await _settle(tester);
      expectReturningGate();
      expect(find.textContaining('or your account is deleted'), findsOneWidget);
      expect(find.textContaining('If you still have the account'), findsOneWidget);

      // Deleted on another phone: the same Google account makes a new one.
      auth.next = const Account(uid: 'u9', method: SignInMethod.google, email: 'sam@example.com');
      await tester.tap(find.text('Continue with Google'));
      await _settle(tester);
      expect(find.textContaining('this may be the only copy left'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(await onThisPhone(tester, container), hasLength(1));
      await _finish(tester);
    });

    testWidgets('waits for a recovery key to be saved, since it’s shown only once', (tester) async {
      // An account with no vault yet: signing in makes one, and its key.
      auth.signedIn = null;
      auth.next = const Account(uid: 'u2', method: SignInMethod.google);
      await tester.runAsync(VaultOwner.release);
      await pumpApp(tester);
      await tester.tap(find.text('Continue with Google'));
      await _settle(tester);
      await _settle(tester);
      expect(find.byType(RecoveryKeyScreen), findsOneWidget);

      auth.endElsewhere();
      await _settle(tester);
      final page = tester.widget<RecoveryKeyScreen>(find.byType(RecoveryKeyScreen));
      await tester.runAsync(() => page.onSaved!());
      expect(await tester.runAsync(() => VaultKeyStore.recoveryConfirmed('u2')), isTrue);
      navigator(tester).pop(true);
      await _settle(tester);
      expectReturningGate();
      await _finish(tester);
    });
  });
}

const _phones = TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS});

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// Vo's blink waits on a plain delay; let it lapse once he's gone.
Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 5));
}

/// Reports nobody signed in as Firebase does: after any sign-out, its own
/// included, and at once to someone who starts listening late.
class _Auth implements AccountAuth {
  Account? signedIn;
  Account? next;
  var signOuts = 0;
  final _nobody = StreamController<void>.broadcast();

  /// The password was changed on another phone, and Firebase just found out.
  void endElsewhere() {
    signedIn = null;
    report();
  }

  void report() => _nobody.add(null);

  @override
  Stream<void> ended() async* {
    if (signedIn == null) yield null;
    yield* _nobody.stream;
  }

  @override
  Future<Account?> current() async => signedIn;

  @override
  Future<Account?> signIn(SignInMethod method) async => signedIn = next;

  @override
  Future<void> signOut() async {
    signOuts++;
    endElsewhere();
  }

  @override
  Future<bool> deleteAccount({
    Future<void> Function(String uid)? beforeDelete,
    Future<String?> Function()? password,
  }) async {
    endElsewhere();
    return true;
  }
}

/// Sync, counted rather than run.
class _Sync extends ItemSyncNotifier {
  var nowCalls = 0;
  var cancels = 0;
  var unsyncedCount = 0;

  @override
  Future<SyncResult?> now() async {
    nowCalls++;
    return null;
  }

  @override
  void soon() {}

  @override
  void resumed() {}

  @override
  void cancel() => cancels++;

  @override
  Future<int> unsynced(String uid) async => unsyncedCount;
}

/// An item server that answers every sync with [error], and whose change feed
/// has nothing to say.
class _RefusingServer extends Fake implements ItemServer {
  _RefusingServer(this.error);
  final AccountError error;

  @override
  Future<List<RemoteItem>> items(String uid) async => throw error;

  @override
  Stream<RemoteSnapshot> watch(String uid) => const Stream.empty();
}

class _Splash extends SplashDone {
  @override
  bool build() => true;
}

/// Only what signing in needs of the vault server.
class _VaultServer extends Fake implements VaultServer {
  final boxes = <String, Uint8List>{};
  bool offline = false;

  /// Holds the answer about the vault up until it completes.
  Completer<void>? hold;

  @override
  Future<Uint8List?> recoveryBox(String uid) async {
    await hold?.future;
    if (offline) throw StateError('offline');
    return boxes[uid];
  }

  /// Nobody to approve this phone: only the recovery key opens the vault.
  @override
  Future<String> requestApproval(String uid, {required Uint8List publicKey, required String device}) async =>
      throw const AccountError('No connection.');

  @override
  Future<bool> createVault(String uid, Uint8List recoveryBox) async {
    if (boxes.containsKey(uid)) return false;
    boxes[uid] = recoveryBox;
    return true;
  }
}
