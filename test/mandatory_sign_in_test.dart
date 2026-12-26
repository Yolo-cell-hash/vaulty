import 'dart:async';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/app.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/data/vault_owner.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/account_screen.dart';
import 'package:vaulty/screens/email_sign_in_screen.dart';
import 'package:vaulty/screens/home_shell.dart';
import 'package:vaulty/screens/onboarding/onboarding_flow.dart';
import 'package:vaulty/screens/onboarding/personalizing_step.dart';
import 'package:vaulty/screens/recovery_key_screen.dart';
import 'package:vaulty/screens/sign_in_gate_screen.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/photo_sync.dart';
import 'package:vaulty/services/reachability.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/vault_server.dart';
import 'package:vaulty/services/vault_setup.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/state/sync_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/app_lock.dart';
import 'package:vaulty/widgets/read_only.dart';
import 'package:vaulty/widgets/splash_intro.dart';

/// Everyone signs in: onboarding asks for an account, someone from before
/// accounts meets the gate (and can open the vault read-only offline),
/// sign-out erases the phone, and one account's items never go up to another.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late _Auth auth;
  late _VaultServer vaults;
  late Directory files;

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
    files = Directory.systemTemp.createTempSync('vaulty_sign_in');
    AttachmentStore.supportDirectory = () async => files;
    AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
    auth = _Auth();
    AccountNotifier.auth = auth;
    vaults = _VaultServer();
    VaultSetup.server = vaults;
    Reachability.check = () async => true;
    initialSettings = const AppSettings(onboarded: true, name: 'Sam');
    addTearDown(() async {
      (await VaultDatabase.instance).close();
      AccountNotifier.auth = const FirebaseAccountAuth();
      VaultSetup.server = const FirestoreVaultServer();
      AttachmentStore.useKeyForTesting(null);
      files.deleteSync(recursive: true);
    });
  });

  /// An account whose vault is already set up, with its key on this phone:
  /// signing in on this phone opens it straight away.
  Future<void> existingVault(String uid) async {
    final key = VaultCrypto.newKey();
    vaults.boxes[uid] = await VaultCrypto.sealVaultKey(key, RecoveryKey.generate(), uid: uid);
    await VaultKeyStore.saveDeviceKey(uid, key);
  }

  Memory item(String id, {List<Attachment> attachments = const []}) => Memory(
    id: id,
    title: 'Item $id',
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
    attachments: attachments,
  );

  Future<int> itemsInDb() async =>
      (await (await VaultDatabase.instance).rawQuery('SELECT COUNT(*) AS n FROM memories')).first['n'] as int;

  test('accounts are on unless a build turns them off', () {
    expect(AccountService.enabled, isTrue);
  });

  group('sign-out', () {
    late ProviderContainer container;
    late _Sync sync;

    setUp(() async {
      sync = _Sync();
      auth.signedIn = const Account(uid: 'u1', method: SignInMethod.google, email: 'sam@example.com');
      container = ProviderContainer(overrides: [itemSyncProvider.overrideWith(() => sync)]);
      addTearDown(container.dispose);
      expect((await container.read(accountProvider.future))?.uid, 'u1');
      await VaultOwner.claim('u1');
      final photo = await AttachmentStore.importBytes(Uint8List.fromList([1, 2, 3]));
      await container.read(vaultProvider.future);
      await container.read(vaultProvider.notifier).save(item('a', attachments: [photo]));
      expect(Directory('${files.path}/vault_media').listSync(), isNotEmpty);
    });

    test('syncs once more, then erases the vault, photos and owner from this phone', () async {
      expect(await container.read(accountProvider.notifier).signOut(), isTrue);

      expect(sync.nowCalls, 1, reason: 'a last sync before anything is erased');
      expect(auth.signOuts, 1);
      expect(container.read(accountProvider).value, isNull);
      expect(await itemsInDb(), 0);
      expect(await container.read(vaultProvider.future), isEmpty);
      final media = Directory('${files.path}/vault_media');
      expect(!media.existsSync() || media.listSync().isEmpty, isTrue);
      expect(await VaultOwner.read(), isNull);
      // Back to onboarding, at sign-in; the phone's own settings stay.
      final settings = container.read(settingsProvider);
      expect(settings.onboarded, isFalse);
      expect(settings.signedOut, isTrue);
      expect(settings.name, 'Sam');
    });

    group('the name and preferences after sign-out (#55)', () {
      Future<void> signInAs(String uid) async {
        await existingVault(uid);
        auth.next = Account(uid: uid, method: SignInMethod.google, email: '$uid@example.com');
        await container.read(accountProvider.notifier).signIn(SignInMethod.google);
      }

      setUp(() async {
        await container
            .read(settingsProvider.notifier)
            .change((s) => s.copyWith(goals: ['Docs'], reminderMinutes: 7 * 60, hideValues: true, lockEnabled: true));
        expect(await container.read(accountProvider.notifier).signOut(), isTrue);
        expect(container.read(settingsProvider).owner, 'u1', reason: 'signing out records whose they are');
      });

      test('another account on this phone starts fresh; the phone’s own settings stay', () async {
        await signInAs('u2');
        final s = container.read(settingsProvider);
        expect(s.name, isEmpty);
        expect(s.displayName, 'friend');
        expect(s.goals, isEmpty);
        expect(s.reminderMinutes, 9 * 60);
        expect(s.hideValues, isFalse);
        expect(s.lockEnabled, isTrue, reason: 'app lock is the phone’s');
        expect(s.owner, 'u2');
        expect((await AppSettings.load()).name, isEmpty, reason: 'saved, not just in memory');
      });

      test('a hand-over cut short is finished at the next launch', () async {
        // As if the app closed after Firebase signed u2 in, before the
        // preferences changed hands: they're still u1's.
        await existingVault('u2');
        auth.signedIn = const Account(uid: 'u2', method: SignInMethod.google, email: 'u2@example.com');
        initialSettings = container.read(settingsProvider);
        final relaunched = ProviderContainer(overrides: [itemSyncProvider.overrideWith(() => sync)]);
        addTearDown(relaunched.dispose);
        expect((await relaunched.read(accountProvider.future))?.uid, 'u2');
        final s = relaunched.read(settingsProvider);
        expect(s.owner, 'u2');
        expect(s.name, isEmpty);
        expect(s.goals, isEmpty);
      });

      test('the same account signing back in keeps them', () async {
        await signInAs('u1');
        final s = container.read(settingsProvider);
        expect(s.name, 'Sam');
        expect(s.goals, ['Docs']);
        expect(s.reminderMinutes, 7 * 60);
      });
    });

    test('asks before erasing changes that haven’t synced, and No keeps everything', () async {
      sync.unsyncedCount = 2;
      int? asked;
      final out = await container
          .read(accountProvider.notifier)
          .signOut(
            eraseUnsynced: (n) async {
              asked = n;
              return false;
            },
          );
      expect(out, isFalse);
      expect(asked, 2);
      expect(auth.signOuts, 0);
      expect(container.read(accountProvider).value?.uid, 'u1');
      expect(await itemsInDb(), 1);
      expect(container.read(settingsProvider).onboarded, isTrue);

      expect(await container.read(accountProvider.notifier).signOut(eraseUnsynced: (_) async => true), isTrue);
      expect(await itemsInDb(), 0);
    });

    test('a failed last sync counts as unsynced', () async {
      sync.failNext = true;
      int? asked;
      await container
          .read(accountProvider.notifier)
          .signOut(
            eraseUnsynced: (n) async {
              asked = n;
              return false;
            },
          );
      expect(asked, 0, reason: 'couldn’t be checked');
      expect(await itemsInDb(), 1);
    });
  });

  group('whose vault this is', () {
    late ProviderContainer container;
    late _Sync sync;

    setUp(() async {
      sync = _Sync();
      container = ProviderContainer(overrides: [itemSyncProvider.overrideWith(() => sync)]);
      addTearDown(container.dispose);
      expect(await container.read(accountProvider.future), isNull);
      await container.read(vaultProvider.future);
      await container.read(vaultProvider.notifier).save(item('mine'));
      await existingVault('u2');
      auth.next = const Account(uid: 'u2', method: SignInMethod.google, email: 'alex@example.com');
    });

    test('a vault from before accounts goes up to the first account signed in, without asking', () async {
      expect(await VaultOwner.read(), isNull);
      final done = await container
          .read(accountProvider.notifier)
          .signIn(SignInMethod.google, eraseOther: () async => fail('nothing to ask'));
      expect(done!.vault, isA<VaultReady>());
      expect(await VaultOwner.read(), 'u2');
      expect(await itemsInDb(), 1, reason: 'kept, to upload');
      expect(sync.nowCalls, 1, reason: 'uploads straight away');
    });

    test('a sign-in that fails part-way claims nothing', () async {
      vaults.offline = true;
      await expectLater(
        container.read(accountProvider.notifier).signIn(SignInMethod.google),
        throwsA(isA<StateError>()),
      );
      expect(auth.signOuts, 1, reason: 'undone');
      expect(await VaultOwner.read(), isNull, reason: 'still free for whichever account signs in next');
      expect(await itemsInDb(), 1);
    });

    test('another account’s items are never taken up: without a yes, the sign-in is undone', () async {
      await VaultOwner.claim('u1');
      await expectLater(
        container.read(accountProvider.notifier).signIn(SignInMethod.google, eraseOther: () async => false),
        throwsA(isA<OtherAccountsVault>()),
      );
      expect(auth.signOuts, 1);
      expect(container.read(accountProvider).value, isNull);
      expect(await VaultOwner.read(), 'u1');
      expect(await itemsInDb(), 1);
      expect(sync.nowCalls, 0);
    });

    test('with a yes, this phone’s copy is erased and the new account’s vault opens', () async {
      await VaultOwner.claim('u1');
      final done = await container
          .read(accountProvider.notifier)
          .signIn(SignInMethod.google, eraseOther: () async => true);
      expect(done!.account.uid, 'u2');
      expect(await itemsInDb(), 0);
      expect(await VaultOwner.read(), 'u2');
    });

    test('signing back in as the same account asks nothing', () async {
      await VaultOwner.claim('u2');
      await container
          .read(accountProvider.notifier)
          .signIn(SignInMethod.google, eraseOther: () async => fail('nothing to ask'));
      expect(await itemsInDb(), 1);
    });
  });

  test('counts what hasn’t reached the account: new, edited, deleted and photos not uploaded', () {
    final t = DateTime.utc(2026, 1, 1);
    LedgerEntry at(DateTime d) => LedgerEntry(version: 1, updated: d);
    const photo = Attachment(id: 'p', filePath: 'p.vault', mimeType: 'image/jpeg');
    const arriving = Attachment(id: 'q', filePath: '', mimeType: 'image/jpeg');
    final synced = item('synced');
    final known = {'synced': at(t), 'edited': at(t), 'gone': at(t), 'withPhoto': at(t)};
    expect(ItemSync.pending(mine: [synced], known: {'synced': at(t)}), 0);
    final mine = [
      synced,
      item('edited').copyWith(updatedAt: t.add(const Duration(seconds: 5))),
      item('new'),
      item('withPhoto', attachments: [photo, arriving]),
    ];
    // edited, new, gone, and the photo; one still arriving isn't this phone's.
    expect(ItemSync.pending(mine: mine, known: known), 4);
    final uploaded = PhotoRecord(
      id: 'p',
      itemId: 'withPhoto',
      key: Uint8List(32),
      mimeType: 'image/jpeg',
      size: 3,
      uploaded: true,
    );
    expect(ItemSync.pending(mine: mine, known: known, photos: {'p': uploaded}), 3);
  });

  group('the sign-out dialog', () {
    Future<void> openSignOut(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      auth.signedIn = const Account(uid: 'u1', method: SignInMethod.apple, email: 'sam@example.com');
      final container = ProviderContainer(overrides: [itemSyncProvider.overrideWith(_Sync.new)]);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const AccountScreen()),
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('Sign out'));
      await _settle(tester);
    }

    testWidgets('with a keychain copy, says the vault comes back on sign-in', (tester) async {
      await tester.runAsync(() => VaultKeyStore.saveKeychainKey('u1', VaultCrypto.newKey()));
      await openSignOut(tester);
      expect(find.textContaining('comes back when you sign in again'), findsOneWidget);
      expect(find.textContaining('you’ll need your recovery key'), findsNothing);
      await _finish(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('without one, warns that getting back in takes the recovery key', (tester) async {
      await openSignOut(tester);
      expect(find.textContaining('you’ll need your recovery key or another phone'), findsOneWidget);
      await _finish(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });

  group('the account screen on a phone that hasn’t unlocked the vault (#26)', () {
    Future<void> openAccount(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      auth.signedIn = const Account(uid: 'u1', method: SignInMethod.apple, email: 'sam@example.com');
      final container = ProviderContainer(overrides: [itemSyncProvider.overrideWith(_Sync.new)]);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const AccountScreen()),
        ),
      );
      await _settle(tester);
    }

    testWidgets('hides the steps that need the vault key until it’s unlocked', (tester) async {
      await openAccount(tester);
      expect(find.text('Unlock your vault'), findsOneWidget);
      expect(find.text('Approve a new phone'), findsNothing);
      expect(find.text('Open on a computer'), findsNothing);
      expect(find.text('New recovery key'), findsNothing);
      expect(find.text('Sign out'), findsOneWidget);
      await _finish(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('shows them once the phone has the key', (tester) async {
      await tester.runAsync(() => VaultKeyStore.saveDeviceKey('u1', VaultCrypto.newKey()));
      await openAccount(tester);
      expect(find.text('Unlock your vault'), findsNothing);
      expect(find.text('Approve a new phone'), findsOneWidget);
      expect(find.text('Open on a computer'), findsOneWidget);
      expect(find.text('New recovery key'), findsOneWidget);
      await _finish(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });

  group('the sign-in gate', () {
    late _Sync sync;

    Future<ProviderContainer> pumpApp(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      sync = _Sync();
      final container = ProviderContainer(
        overrides: [
          itemSyncProvider.overrideWith(() => sync),
          tagsProvider.overrideWith((ref) async => const <Tag>[]),
          archivedProvider.overrideWith((ref) async => const <Memory>[]),
          biometricProvider.overrideWith((ref) async => Biometric.faceId),
          splashDoneProvider.overrideWith(() => _Splash(true)),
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

    testWidgets('meets someone onboarded before accounts, who isn’t signed in', (tester) async {
      await pumpApp(tester);
      expect(find.byType(SignInGateScreen), findsOneWidget);
      expect(find.byType(HomeShell), findsNothing);
      expect(find.textContaining('Vaulty now keeps an encrypted copy'), findsOneWidget);
      expect(find.text('Continue with email'), findsOneWidget);
      // Online: signing in is the way in.
      expect(find.text('Open my vault read-only'), findsNothing);
      await _finish(tester);
    });

    testWidgets('isn’t there for someone signed in', (tester) async {
      await tester.runAsync(() => existingVault('u1'));
      auth.signedIn = const Account(uid: 'u1', method: SignInMethod.google);
      await pumpApp(tester);
      expect(find.byType(SignInGateScreen), findsNothing);
      expect(find.byType(HomeShell), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('signing in there uploads the vault already on this phone', (tester) async {
      final container = await pumpApp(tester);
      await tester.runAsync(() async {
        await container.read(vaultProvider.notifier).save(item('mine'));
        await existingVault('u1');
      });
      auth.next = const Account(uid: 'u1', method: SignInMethod.google);
      await tester.tap(find.text('Continue with Google'));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(SignInGateScreen), findsNothing);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(sync.nowCalls, greaterThan(0));
      expect(await tester.runAsync(VaultOwner.read), 'u1');
      await _finish(tester);
    });

    testWidgets('offline, opens the vault read-only, and nothing can change until sign-in', (tester) async {
      Reachability.check = () async => false;
      final container = await pumpApp(tester);
      expect(find.text('Connect to the internet to sign in.'), findsOneWidget);
      await tester.tap(find.text('Open my vault read-only'));
      await _settle(tester);
      expect(find.byType(ReadOnlyHome), findsOneWidget);
      expect(find.byType(ReadOnlyBanner), findsOneWidget);
      expect(find.byType(HomeShell), findsOneWidget);

      // The vault itself refuses a change, whatever asks for it.
      await tester.runAsync(
        () => expectLater(container.read(vaultProvider.notifier).save(item('new')), throwsA(isA<ReadOnlyVault>())),
      );
      // The add button says why instead of opening.
      await tester.tap(find.bySemanticsLabel('Add a memory'));
      await tester.pump();
      expect(find.textContaining('read-only until you sign in'), findsOneWidget);

      // The banner leads back to signing in.
      await tester.pump(const Duration(seconds: 4));
      await tester.tap(find.text('Sign in'));
      await _settle(tester);
      expect(find.byType(SignInGateScreen), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('a failed sign-in offers the read-only vault too, so nobody is locked out', (tester) async {
      await pumpApp(tester);
      auth.failWith = const AccountError('Sign-in didn’t work. Try again in a moment.');
      await tester.tap(find.text('Continue with Google'));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Open my vault read-only'), findsOneWidget);
      await _finish(tester);
    });
  });

  group('onboarding', () {
    late _Sync sync;

    Future<ProviderContainer> pumpOnboarding(
      WidgetTester tester, {
      bool startAtSignIn = false,
      AppSettings settings = const AppSettings(),
      Widget? app,
    }) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      initialSettings = settings;
      sync = _Sync();
      final container = ProviderContainer(
        overrides: [
          itemSyncProvider.overrideWith(() => sync),
          settingsProvider.overrideWith(_SlowToSave.new),
          tagsProvider.overrideWith((ref) async => const <Tag>[]),
          archivedProvider.overrideWith((ref) async => const <Memory>[]),
          splashDoneProvider.overrideWith(() => _Splash(true)),
          biometricProvider.overrideWith((ref) async => Biometric.faceId),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child:
              app ??
              MaterialApp(
                theme: AppTheme.build(Brightness.light),
                home: OnboardingFlow(startAtSignIn: startAtSignIn),
              ),
        ),
      );
      await _settle(tester);
      return container;
    }

    Future<void> signInWithGoogle(WidgetTester tester) async {
      await tester.tap(find.text('Continue with Google'));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('"I already have an account" signs in, restores, and skips the questions', (tester) async {
      await tester.runAsync(() => existingVault('u1'));
      auth.next = const Account(uid: 'u1', method: SignInMethod.google);
      final container = await pumpOnboarding(tester);
      await tester.tap(find.text('I already have an account'));
      await _settle(tester);
      expect(find.textContaining('Sign in and your vault comes back'), findsOneWidget);
      await signInWithGoogle(tester);

      final settings = container.read(settingsProvider);
      expect(settings.onboarded, isTrue);
      expect(settings.goals, isEmpty, reason: 'never asked');
      expect(container.read(accountProvider).value?.uid, 'u1');
      expect(sync.nowCalls, greaterThan(0), reason: 'the vault comes down from the account');
      await _finish(tester);
    });

    testWidgets('signing back in with the app lock on doesn’t ask to unlock straight after', (tester) async {
      final prompts = AuthService.fake = _Unanswered();
      addTearDown(() => AuthService.fake = null);
      await tester.runAsync(() => existingVault('u1'));
      auth.next = const Account(uid: 'u1', method: SignInMethod.google);
      final container = await pumpOnboarding(
        tester,
        settings: const AppSettings(name: 'Sam', signedOut: true, lockEnabled: true),
        // The rest of the app too: finishing takes the sign-in screen away.
        app: MaterialApp(
          theme: AppTheme.build(Brightness.light),
          builder: (_, page) => AppLock(child: page!),
          home: const RootGate(),
        ),
      );
      expect(find.textContaining('Sign in and your vault comes back'), findsOneWidget);
      await signInWithGoogle(tester);
      await _settle(tester);
      await _settle(tester);

      expect(find.byType(OnboardingFlow), findsNothing);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(container.read(unlockedProvider), isTrue);
      expect(prompts.asked, isEmpty);
      await _finish(tester);
    });

    testWidgets('after a sign-out it opens at sign-in, with a way to start afresh', (tester) async {
      await pumpOnboarding(tester, startAtSignIn: true);
      expect(find.textContaining('Sign in and your vault comes back'), findsOneWidget);
      // Someone back: email opens on signing in.
      await tester.tap(find.text('Continue with email'));
      await _settle(tester);
      expect(find.byType(EmailSignInScreen), findsOneWidget);
      expect(find.text('Create an account'), findsOneWidget);
      Navigator.of(tester.element(find.byType(EmailSignInScreen))).pop();
      await _settle(tester);
      await tester.tap(find.text('New to Vaulty? Get started'));
      await _settle(tester);
      expect(find.text('Sounds good'), findsOneWidget);
      await _finish(tester);
    });

    // One step at a time, however fast the taps come (#82).
    for (final gap in [0, 40, 150, 300]) {
      testWidgets('a double tap $gap ms apart never skips a step', (tester) async {
        final container = await pumpOnboarding(tester);
        // Twice in the same place, as a finger does, whatever is there by then.
        Future<void> doubleTap(String text) async {
          final at = tester.getCenter(find.text(text));
          await tester.tapAt(at);
          // A frame at a time: the next step only starts to slide in with one.
          for (var t = 0; t < gap; t += 10) {
            await tester.pump(const Duration(milliseconds: 10));
          }
          await tester.tapAt(at);
          await _settle(tester);
        }

        await doubleTap('Get started');
        expect(find.text('Sounds good'), findsOneWidget);
        await doubleTap('Sounds good');
        expect(find.text('What should Vaulty take off your plate?'), findsOneWidget);
        await tester.tap(find.text('Remember sizes & specs'));
        await _settle(tester);
        await doubleTap('Continue');
        expect(find.text('When do reminders suit you best?'), findsOneWidget);
        await doubleTap('Morning, around 9');
        expect(find.text('How much warning do you like?'), findsOneWidget);
        await doubleTap('About a week before');
        expect(find.text('What should we call you?'), findsOneWidget);
        await doubleTap('Skip');
        expect(find.text('Lock it like a diary.'), findsOneWidget);
        await doubleTap('Maybe later');
        expect(find.text('Turn on reminders'), findsOneWidget);
        await doubleTap('Not now');
        expect(find.textContaining('Your account keeps it if you lose your phone'), findsOneWidget);
        expect(container.read(accountProvider).value, isNull, reason: 'the second tap didn’t start a sign-in');
        expect(container.read(settingsProvider).onboarded, isFalse);
        await _finish(tester);
      });
    }

    // An unlock can be answered after its step has been left (#82).
    for (final maybeLater in [true, false]) {
      testWidgets(
        'app lock is ${maybeLater ? 'off after "Maybe later", even if the phone unlocks after it' : 'on once the phone unlocks'}',
        (tester) async {
          await tester.runAsync(() => existingVault('u1'));
          auth.next = const Account(uid: 'u1', method: SignInMethod.google);
          final unlock = Completer<bool>();
          const phone = MethodChannel('plugins.flutter.io/local_auth');
          final messenger = tester.binding.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(
            phone,
            (call) async => call.method == 'authenticate' ? unlock.future : true,
          );
          addTearDown(() => messenger.setMockMethodCallHandler(phone, null));

          final container = await pumpOnboarding(tester);
          for (final text in [
            'Get started',
            'Sounds good',
            'Remember sizes & specs',
            'Continue',
            'Morning, around 9',
            'About a week before',
            'Skip',
            'Use fingerprint',
            if (maybeLater) 'Maybe later',
          ]) {
            await tester.tap(find.text(text));
            await _settle(tester);
          }
          unlock.complete(true);
          await _settle(tester);
          expect(find.text('Turn on reminders'), findsOneWidget);
          await tester.tap(find.text('Not now'));
          await _settle(tester);
          await signInWithGoogle(tester);
          await _settle(tester);
          expect(container.read(settingsProvider).onboarded, isTrue);
          expect(container.read(settingsProvider).lockEnabled, !maybeLater);
          await _finish(tester);
        },
      );
    }

    testWidgets('signing up with an account they already have opens its vault, and makes nothing new', (tester) async {
      await tester.runAsync(() => existingVault('u1'));
      final box = vaults.boxes['u1'];
      auth.next = const Account(uid: 'u1', method: SignInMethod.google);
      final container = await pumpOnboarding(
        tester,
        app: MaterialApp(theme: AppTheme.build(Brightness.light), home: const RootGate()),
      );
      for (final text in [
        'Get started',
        'Sounds good',
        'Remember sizes & specs',
        'Continue',
        'Evening, around 7',
        'About a week before',
        'Skip',
        'Maybe later',
        'Not now',
      ]) {
        await tester.tap(find.text(text));
        await _settle(tester);
      }
      await signInWithGoogle(tester);
      await _settle(tester);
      expect(find.byType(PersonalizingStep), findsNothing, reason: 'it says a vault is being made');
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.text('You already have an account. Welcome back.'), findsOneWidget);
      expect(vaults.boxes, {'u1': box}, reason: 'the same vault');
      // What they answered on the way still counts on this phone.
      expect(container.read(settingsProvider).reminderMinutes, 19 * 60);
      expect(container.read(settingsProvider).goals, hasLength(1));
      await _finish(tester);
    });

    testWidgets('a new vault needs an account before it’s made, with no way to skip', (tester) async {
      auth.next = const Account(uid: 'u1', method: SignInMethod.google);
      final container = await pumpOnboarding(tester);
      Future<void> tap(String text) async {
        await tester.tap(find.text(text));
        await _settle(tester);
      }

      await tap('Get started');
      await tap('Sounds good');
      await tap('Remember sizes & specs');
      await tap('Continue');
      await tap('Morning, around 9');
      await tap('About a week before');
      await tap('Skip');
      await tap('Maybe later');
      await tap('Not now');
      expect(find.textContaining('Your account keeps it if you lose your phone'), findsOneWidget);
      expect(find.text('Skip'), findsNothing);
      expect(find.text('Not now'), findsNothing);
      expect(container.read(settingsProvider).onboarded, isFalse);

      // Someone new: email opens on making an account.
      await tap('Continue with email');
      expect(find.byType(EmailSignInScreen), findsOneWidget);
      expect(find.text('I already have an account'), findsOneWidget);
      Navigator.of(tester.element(find.byType(EmailSignInScreen))).pop();
      await _settle(tester);

      await signInWithGoogle(tester);
      // Making the vault's keys takes a while. The recovery key to save comes first.
      for (var i = 0; i < 100 && find.byType(RecoveryKeyScreen).evaluate().isEmpty; i++) {
        await _settle(tester);
      }
      expect(container.read(accountProvider).value?.uid, 'u1');
      expect(find.byType(RecoveryKeyScreen), findsOneWidget);
      Navigator.of(tester.element(find.byType(RecoveryKeyScreen))).pop(true);
      // On to the personalizing step, which finishes onboarding (it needs the
      // notification plugin, which tests don't have).
      await _settle(tester);
      expect(find.byType(PersonalizingStep), findsOneWidget);
      await _finish(tester);
    });
  });
}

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

/// Saves as slowly as a busy phone, so the screen has moved on by then.
class _SlowToSave extends SettingsNotifier {
  @override
  Future<void> change(AppSettings Function(AppSettings s) edit) async {
    await super.change(edit);
    await Future<void>.delayed(const Duration(milliseconds: 800));
  }
}

/// Unlock prompts nobody answers.
class _Unanswered implements LocalAuthentication {
  final asked = <String>[];

  @override
  Future<bool> isDeviceSupported() async => true;

  @override
  dynamic noSuchMethod(Invocation call) {
    if (call.memberName != #authenticate) return super.noSuchMethod(call);
    asked.add(call.namedArguments[#localizedReason] as String);
    return Completer<bool>().future;
  }
}

class _Auth implements AccountAuth {
  Account? signedIn;
  Account? next;
  AccountError? failWith;
  var signOuts = 0;

  @override
  Future<Account?> current() async => signedIn;

  @override
  Future<Account?> signIn(SignInMethod method) async {
    final fail = failWith;
    if (fail != null) throw fail;
    return signedIn = next;
  }

  @override
  Future<void> signOut() async {
    signOuts++;
    signedIn = null;
  }

  @override
  Future<bool> deleteAccount({
    Future<void> Function(String uid)? beforeDelete,
    Future<String?> Function()? password,
  }) async => true;

  @override
  Stream<void> ended() => const Stream.empty();
}

/// Sync, counted rather than run.
class _Sync extends ItemSyncNotifier {
  var nowCalls = 0;
  var unsyncedCount = 0;
  var failNext = false;

  @override
  Future<SyncResult?> now() async {
    nowCalls++;
    if (failNext) {
      failNext = false;
      state = const SyncStatus(error: 'No connection');
    }
    return null;
  }

  @override
  void soon() {}

  @override
  void resumed() {}

  @override
  Future<int> unsynced(String uid) async => unsyncedCount;
}

class _Splash extends SplashDone {
  _Splash(this._done);

  final bool _done;

  @override
  bool build() => _done;
}

/// Only what signing in needs of the vault server.
class _VaultServer implements VaultServer {
  final boxes = <String, Uint8List>{};
  bool offline = false;

  @override
  Future<Uint8List?> recoveryBox(String uid) async {
    if (offline) throw StateError('offline');
    return boxes[uid];
  }

  @override
  Future<bool> createVault(String uid, Uint8List recoveryBox) async {
    if (boxes.containsKey(uid)) return false;
    boxes[uid] = recoveryBox;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
