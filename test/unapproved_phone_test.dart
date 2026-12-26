import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/app.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/data/vault_owner.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/account_screen.dart';
import 'package:vaulty/screens/approve_this_phone_screen.dart';
import 'package:vaulty/screens/capture/quick_capture_screen.dart';
import 'package:vaulty/screens/enter_recovery_key_screen.dart';
import 'package:vaulty/screens/home_shell.dart';
import 'package:vaulty/screens/memory_detail_screen.dart';
import 'package:vaulty/screens/onboarding/onboarding_flow.dart';
import 'package:vaulty/screens/sign_in_gate_screen.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/draft_store.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/notification_service.dart';
import 'package:vaulty/services/reachability.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/share_inbox.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/vault_server.dart';
import 'package:vaulty/services/vault_setup.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/state/sync_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/splash_intro.dart';

/// Signing in on another phone to an account that already has a vault: the
/// app stays on "Approve this phone" until a phone with the vault approves
/// this one, or the recovery key opens it. Nothing gets past it: not going
/// back, and not closing the app.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  const account = Account(uid: 'u1', method: SignInMethod.google, email: 'sam@example.com');
  final both = TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android});

  late _Auth auth;
  late _Server server;
  late _Sync sync;
  late Uint8List vaultKey;
  late RecoveryKey recovery;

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
    final files = Directory.systemTemp.createTempSync('vaulty_unapproved');
    AttachmentStore.supportDirectory = () async => files;
    DraftStore.forgetTurns();
    AccountNotifier.auth = auth = _Auth()..next = account;
    VaultSetup.server = server = _Server();
    Reachability.check = () async => true;
    // Made on the first phone. This one has no copy of the key.
    vaultKey = VaultCrypto.newKey();
    recovery = RecoveryKey.generate();
    server.boxes['u1'] = await VaultCrypto.sealVaultKey(vaultKey, recovery, uid: 'u1');
    addTearDown(() async {
      (await VaultDatabase.instance).close();
      AccountNotifier.auth = const FirebaseAccountAuth();
      VaultSetup.server = const FirestoreVaultServer();
      files.deleteSync(recursive: true);
    });
  });

  test('a phone that signs in again after a sign-out is asked again', () async {
    await VaultKeyStore.saveDeviceKey('u1', vaultKey);
    auth.signedIn = account;
    initialSettings = const AppSettings(onboarded: true, owner: 'u1');
    final container = ProviderContainer(overrides: [itemSyncProvider.overrideWith(_Sync.new)]);
    addTearDown(container.dispose);
    await container.read(accountProvider.future);
    expect(await container.read(vaultUnlockedProvider.future), isTrue);
    await container.read(accountProvider.notifier).signOut();
    final done = await container.read(accountProvider.notifier).signIn(SignInMethod.google);
    expect(done!.vault, isA<VaultNeedsRecoveryKey>());
    expect(await container.read(vaultUnlockedProvider.future), isFalse);
  });

  Future<ProviderContainer> open(WidgetTester tester, AppSettings settings, {Widget? app, bool settle = true}) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    initialSettings = settings;
    sync = _Sync();
    final container = ProviderContainer(
      overrides: [
        itemSyncProvider.overrideWith(() => sync),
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
        child: app ?? MaterialApp(theme: AppTheme.build(Brightness.light), home: const RootGate()),
      ),
    );
    if (settle) await _settle(tester);
    return container;
  }

  /// Tests have no Google sign-in for iPhone.
  Finder signInButton() =>
      find.text(defaultTargetPlatform == TargetPlatform.iOS ? 'Continue with Apple' : 'Continue with Google');

  /// "I already have an account", up to where the code shows.
  Future<ProviderContainer> signIn(WidgetTester tester) async {
    final container = await open(tester, const AppSettings());
    await tester.tap(find.text('I already have an account'));
    await _settle(tester);
    await tester.tap(signInButton());
    await _settle(tester);
    await _settle(tester);
    expect(container.read(accountProvider).value?.uid, 'u1');
    expect(find.text('Approve this phone'), findsOneWidget);
    return container;
  }

  /// Already signed in, as after closing the app on that page.
  Future<ProviderContainer> relaunch(WidgetTester tester, {Widget? app, bool settle = true}) {
    auth.signedIn = account;
    return open(
      tester,
      const AppSettings(onboarded: true, owner: 'u1'),
      app: app,
      settle: settle,
    );
  }

  void expectStillAsking(WidgetTester tester) {
    expect(find.text('Approve this phone'), findsOneWidget);
    expect(find.byType(HomeShell), findsNothing);
    expect(find.byType(HomeShell, skipOffstage: false), findsNothing, reason: 'not even behind it');
  }

  group('nothing gets past the code:', () {
    testWidgets('swiping back or Android’s Back', (tester) async {
      await signIn(tester);
      // iOS: from the left edge across the screen.
      await tester.dragFrom(const Offset(4, 400), const Offset(380, 0));
      await _settle(tester);
      expectStillAsking(tester);
      // Android: with nothing to go back to, it leaves the app.
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expectStillAsking(tester);
      await _finish(tester);
    }, variant: both);

    testWidgets('the sign-in ending there, and signing in again', (tester) async {
      final container = await relaunch(tester);
      expectStillAsking(tester);
      auth.endElsewhere();
      await _settle(tester);
      expect(find.byType(SignInGateScreen), findsOneWidget);
      expect(find.byType(HomeShell, skipOffstage: false), findsNothing);
      expect(find.textContaining('to finish opening your vault on this phone'), findsOneWidget);
      expect(find.textContaining('Your vault is still on this phone'), findsNothing, reason: 'it never was');

      auth.next = account;
      await tester.runAsync(() => container.read(accountProvider.notifier).signIn(SignInMethod.google));
      await _settle(tester);
      expect(container.read(accountProvider).value, account);
      expectStillAsking(tester);
      await _finish(tester);
    }, variant: both);

    testWidgets('a button', (tester) async {
      await signIn(tester);
      expect(find.bySemanticsLabel('Not now'), findsNothing);
      expect(find.byTooltip('Not now'), findsNothing);
      await _finish(tester);
    }, variant: both);

    testWidgets('closing the app and opening it again', (tester) async {
      await relaunch(tester);
      expectStillAsking(tester);
      await _finish(tester);
    }, variant: both);

    testWidgets('backing out of the recovery key', (tester) async {
      await signIn(tester);
      await tester.tap(find.text('Use my recovery key instead'));
      await _settle(tester);
      expect(find.byType(EnterRecoveryKeyScreen), findsOneWidget);
      Navigator.of(tester.element(find.byType(EnterRecoveryKeyScreen))).pop();
      await _settle(tester);
      expectStillAsking(tester);
      await _finish(tester);
    });

    testWidgets('a wrong recovery key', (tester) async {
      await signIn(tester);
      await tester.tap(find.text('Use my recovery key instead'));
      await _settle(tester);
      await tester.enterText(find.byType(TextField), RecoveryKey.generate().formatted);
      await tester.tap(find.text('Unlock'));
      await _settle(tester);
      expect(find.textContaining('doesn’t open this vault'), findsOneWidget);
      expect(find.byType(HomeShell, skipOffstage: false), findsNothing);
      await _finish(tester);
    });

    testWidgets('a request the other phone turned down', (tester) async {
      await signIn(tester);
      server.decline();
      await _settle(tester);
      expect(find.text('That request was declined.'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expectStillAsking(tester);
      await _finish(tester);
    });
  });

  group('opens the vault', () {
    testWidgets('once the other phone approves', (tester) async {
      final container = await signIn(tester);
      expect(sync.nowCalls, 0, reason: 'nothing comes down before that');
      await tester.runAsync(() => server.approve('u1', vaultKey));
      await _settle(tester);
      await _settle(tester);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.text('Approve this phone'), findsNothing);
      expect(await tester.runAsync(() => VaultKeyStore.deviceKey('u1')), vaultKey);
      expect(sync.nowCalls, greaterThan(0));
      expect(container.read(settingsProvider).onboarded, isTrue);
      await _finish(tester);
    }, variant: both);

    testWidgets('with the recovery key, and the request is taken back', (tester) async {
      await signIn(tester);
      expect(server.requests, hasLength(1));
      await tester.tap(find.text('Use my recovery key instead'));
      await _settle(tester);
      await tester.enterText(find.byType(TextField), recovery.formatted);
      await tester.tap(find.text('Unlock'));
      await _settle(tester);
      await _settle(tester);
      expect(find.byType(EnterRecoveryKeyScreen), findsNothing);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(server.requests, isEmpty);
      await _finish(tester);
    }, variant: both);

    testWidgets('right away on a phone that has the key', (tester) async {
      await tester.runAsync(() => VaultKeyStore.saveDeviceKey('u1', vaultKey));
      await relaunch(tester);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.text('Approve this phone'), findsNothing);
      expect(server.requests, isEmpty);
      await _finish(tester);
    });
  });

  testWidgets('someone who answered the questions first keeps their answers', (tester) async {
    final container = await open(tester, const AppSettings());
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await _settle(tester);
    }

    await tap('Get started');
    await tap('Sounds good');
    await tap('Remember sizes & specs');
    await tap('Continue');
    await tap('Evening, around 7');
    await tap('About a week before');
    await tap('Skip');
    await tap('Maybe later');
    await tap('Not now');
    await tap('Continue with Google');
    await _settle(tester);
    expectStillAsking(tester);
    expect(find.byType(OnboardingFlow), findsNothing);
    // They chose to sign up, so say why there's no new vault.
    expect(find.text('You already have an account. Welcome back.'), findsOneWidget);
    expect(find.textContaining('sam@example.com already has a vault.'), findsOneWidget);
    final s = container.read(settingsProvider);
    expect(s.onboarded, isTrue);
    expect(s.goals, hasLength(1));
    expect(s.reminderMinutes, 19 * 60);
    await _finish(tester);
  });

  group('the way out', () {
    testWidgets('is signing out, from the Account page', (tester) async {
      final container = await relaunch(tester);
      await tester.ensureVisible(find.text('Sign out or delete account'));
      await tester.tap(find.text('Sign out or delete account'));
      await _settle(tester);
      expect(find.byType(AccountScreen), findsOneWidget);
      // Back to the code, not into the vault.
      await tester.tap(find.text('Unlock your vault'));
      await _settle(tester);
      expect(find.byType(AccountScreen), findsNothing);
      expectStillAsking(tester);

      await tester.ensureVisible(find.text('Sign out or delete account'));
      await tester.tap(find.text('Sign out or delete account'));
      await _settle(tester);
      await tester.ensureVisible(find.text('Sign out'));
      await tester.tap(find.text('Sign out'));
      await _settle(tester);
      await tester.tap(find.text('Sign out').last);
      await _settle(tester);
      await _settle(tester);
      expect(container.read(accountProvider).value, isNull);
      expect(find.byType(OnboardingFlow), findsOneWidget);
      expect(server.requests, isEmpty, reason: 'taken back');
      await _finish(tester);
    });

    testWidgets('still ends at sign-in when the approval comes while signing out', (tester) async {
      final container = await relaunch(tester);
      await tester.ensureVisible(find.text('Sign out or delete account'));
      await tester.tap(find.text('Sign out or delete account'));
      await _settle(tester);
      await tester.ensureVisible(find.text('Sign out'));
      await tester.tap(find.text('Sign out'));
      await _settle(tester);
      final signingOut = auth.signingOut = Completer<void>();
      await tester.tap(find.text('Sign out').last);
      await _settle(tester);
      await tester.runAsync(() => server.approve('u1', vaultKey));
      await _settle(tester);
      expect(find.byType(AccountScreen), findsNothing, reason: 'the approval closes it');

      signingOut.complete();
      await _settle(tester);
      await _settle(tester);
      expect(container.read(accountProvider).value, isNull);
      expect(find.byType(OnboardingFlow), findsOneWidget);
      await _finish(tester);
    });
  });

  group('a phone with items of its own', () {
    final mine = Memory(
      id: 'mine',
      title: 'Locker code',
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
    );

    Future<void> addMine(WidgetTester tester) => tester.runAsync(() async {
      final before = ProviderContainer(overrides: [itemSyncProvider.overrideWith(_Sync.new)]);
      await before.read(vaultProvider.future);
      await before.read(vaultProvider.notifier).save(mine);
      await VaultOwner.claim('u1');
      before.dispose();
    });

    testWidgets('can still look at them, and change nothing', (tester) async {
      await addMine(tester);
      final container = await relaunch(tester);
      expectStillAsking(tester);
      await tester.ensureVisible(find.text('Open this phone’s items read-only'));
      await tester.tap(find.text('Open this phone’s items read-only'));
      await _settle(tester);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.text('Read-only until this phone is approved.'), findsOneWidget);
      await tester.runAsync(
        () => expectLater(
          container.read(vaultProvider.notifier).save(mine.copyWith(title: 'Changed')),
          throwsA(isA<ReadOnlyVault>()),
        ),
      );
      await tester.tap(find.bySemanticsLabel('Add a memory'));
      await tester.pump();
      expect(find.textContaining('until this phone is approved'), findsNWidgets(2));
      await tester.pump(const Duration(seconds: 4));

      // The banner leads back, and approval then opens everything.
      await tester.tap(find.text('Approve'));
      await _settle(tester);
      expectStillAsking(tester);
      await tester.runAsync(() => server.approve('u1', vaultKey));
      await _settle(tester);
      await _settle(tester);
      expect(container.read(readOnlyProvider), isFalse);
      expect(find.text('Read-only until this phone is approved.'), findsNothing);
      expect(find.byType(HomeShell), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('can change them once approved, even if they were opened as the approval came in', (tester) async {
      final inbox = ShareInbox.instance = _Inbox('Gym locker 42');
      addTearDown(() => ShareInbox.instance = const ShareInbox());
      await addMine(tester);
      final container = await relaunch(tester);
      // Approved, but this phone is still finishing up when they tap.
      final finishing = server.finishing = Completer<void>();
      await tester.runAsync(() => server.approve('u1', vaultKey));
      await _settle(tester);
      expectStillAsking(tester);
      await tester.ensureVisible(find.text('Open this phone’s items read-only'));
      await tester.tap(find.text('Open this phone’s items read-only'));
      await _settle(tester);
      expect(find.text('Read-only until this phone is approved.'), findsOneWidget);

      finishing.complete();
      await _settle(tester);
      await _settle(tester);
      expect(container.read(readOnlyProvider), isFalse);
      expect(find.text('Read-only until this phone is approved.'), findsNothing);
      expect(server.asked, 1, reason: 'not asked for again on the way');
      await tester.runAsync(() => container.read(vaultProvider.notifier).save(mine.copyWith(title: 'Changed')));
      // What was shared meanwhile opens now, once, and the next one is noticed.
      expect(find.byType(QuickCaptureScreen, skipOffstage: false), findsOneWidget);
      expect(inbox.arrived, isNotNull);
      await _finish(tester);
    });

    testWidgets('is told when the sign-in ends while looking at them', (tester) async {
      await addMine(tester);
      final container = await relaunch(tester);
      container.read(readOnlyProvider.notifier).set(true);
      await _settle(tester);
      expect(find.byType(HomeShell), findsOneWidget);
      auth.endElsewhere();
      await _settle(tester);
      expect(container.read(accountProvider).value, isNull);
      expect(find.byType(SignInGateScreen), findsOneWidget);
      expect(find.byType(HomeShell), findsNothing);
      await _finish(tester);
    });

    testWidgets('isn’t offered that when there’s nothing here to look at', (tester) async {
      await relaunch(tester);
      expect(find.text('Open this phone’s items read-only'), findsNothing);
      await _finish(tester);
    });
  });

  group('a tapped reminder', () {
    /// The tap comes right as the app starts, before it knows who's signed in.
    Future<void> tapReminder(WidgetTester tester, Future<ProviderContainer> Function() launch) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
      const channel = MethodChannel('dexterous.com/flutter/local_notifications');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'initialize' ? true : null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.runAsync(NotificationService.init);
      await launch();
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('didReceiveNotificationResponse', {
            'notificationId': 1,
            'notificationResponseType': NotificationResponseType.selectedNotification.index,
            'payload': 'some-item',
          }),
        ),
        (_) {},
      );
      await _settle(tester);
      debugDefaultTargetPlatformOverride = null;
    }

    testWidgets('opens nothing over the code', (tester) async {
      await tapReminder(tester, () => relaunch(tester, app: const VaultyApp(), settle: false));
      expect(find.byType(MemoryDetailScreen), findsNothing);
      expectStillAsking(tester);
      await _finish(tester);
    });

    testWidgets('opens its item once approved', (tester) async {
      await tester.runAsync(() => VaultKeyStore.saveDeviceKey('u1', vaultKey));
      await tapReminder(tester, () => relaunch(tester, app: const VaultyApp(), settle: false));
      expect(find.byType(MemoryDetailScreen), findsOneWidget);
      await _finish(tester);
    });

    // Reminders keep coming after a sign-in ends: the items are still here.
    for (final readOnly in [false, true]) {
      testWidgets(readOnly ? 'opens its item in the read-only vault' : 'opens nothing over the sign-in gate', (
        tester,
      ) async {
        await tapReminder(tester, () async {
          final container = await open(
            tester,
            const AppSettings(onboarded: true, owner: 'u1'),
            app: const VaultyApp(),
            settle: readOnly,
          );
          if (readOnly) container.read(readOnlyProvider.notifier).set(true);
          return container;
        });
        expect(find.byType(MemoryDetailScreen), readOnly ? findsOneWidget : findsNothing);
        expect(find.byType(SignInGateScreen), readOnly ? findsNothing : findsOneWidget);
        await _finish(tester);
      });
    }
  });

  group('something shared from another app waits', () {
    late _Inbox inbox;
    setUp(() => ShareInbox.instance = inbox = _Inbox('Gym locker 42'));
    tearDown(() => ShareInbox.instance = const ShareInbox());

    testWidgets('for the approval, however often they go back to the code', (tester) async {
      final container = await relaunch(tester);
      for (var i = 0; i < 3; i++) {
        container.read(readOnlyProvider.notifier).set(true);
        await _settle(tester);
        await tester.tap(find.text('Approve'));
        await _settle(tester);
        expect(find.byType(QuickCaptureScreen, skipOffstage: false), findsNothing);
        expectStillAsking(tester);
      }
      await tester.runAsync(() => server.approve('u1', vaultKey));
      await _settle(tester);
      await _settle(tester);
      expect(find.byType(QuickCaptureScreen, skipOffstage: false), findsOneWidget);
      expect(inbox.text, isNotNull, reason: 'there until it’s saved or turned down');
      await _finish(tester);
    });

    testWidgets('for the sign-in, on the way back to it', (tester) async {
      final container = await open(tester, const AppSettings(onboarded: true));
      container.read(readOnlyProvider.notifier).set(true);
      await _settle(tester);
      await tester.tap(find.text('Sign in'));
      await _settle(tester);
      expect(find.byType(SignInGateScreen), findsOneWidget);
      expect(find.byType(QuickCaptureScreen, skipOffstage: false), findsNothing);
      await _finish(tester);
    });
  });

  testWidgets('the page asks once, however it was reached', (tester) async {
    await signIn(tester);
    expect(find.byType(ApproveThisPhoneScreen, skipOffstage: false), findsOneWidget);
    expect(server.asked, 1);
    await _finish(tester);
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// Lets the request's ten minutes run out, and Vo's blink.
Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(ApprovalRequest.lifetime + const Duration(seconds: 5));
}

class _Auth implements AccountAuth {
  Account? signedIn;
  Account? next;

  @override
  Future<Account?> current() async => signedIn;

  @override
  Future<Account?> signIn(SignInMethod method) async => signedIn = next;

  final _nobody = StreamController<void>.broadcast();

  /// The password was changed on another phone, and Firebase just found out.
  void endElsewhere() {
    signedIn = null;
    _nobody.add(null);
  }

  @override
  Stream<void> ended() => _nobody.stream;

  /// Holds signing out up until it completes.
  Completer<void>? signingOut;

  @override
  Future<void> signOut() async {
    await signingOut?.future;
    signedIn = null;
  }

  @override
  Future<bool> deleteAccount({
    Future<void> Function(String uid)? beforeDelete,
    Future<String?> Function()? password,
  }) async => true;
}

class _Sync extends ItemSyncNotifier {
  var nowCalls = 0;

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
  Future<int> unsynced(String uid) async => 0;
}

class _Splash extends SplashDone {
  @override
  bool build() => true;
}

/// The account's vault, and one request for approval at a time.
class _Server implements VaultServer {
  final boxes = <String, Uint8List>{};
  final requests = <String, ApprovalRequest>{};
  final _changes = StreamController<void>.broadcast(sync: true);

  /// Holds up taking a request back, the last step after an approval.
  Completer<void>? finishing;

  /// How often a phone asked to be approved.
  var asked = 0;

  /// What the phone with the vault does once the codes match.
  Future<void> approve(String uid, Uint8List vaultKey) async {
    final r = requests.values.single;
    final sealed = await DeviceApproval.sealFor(
      vaultKey: vaultKey,
      devicePublicKey: r.publicKey,
      uid: uid,
      requestId: r.id,
    );
    requests[r.id] = ApprovalRequest(
      id: r.id,
      publicKey: r.publicKey,
      device: r.device,
      created: r.created,
      approverKey: sealed.approverKey,
      box: sealed.box,
    );
    _changes.add(null);
  }

  void decline() {
    requests.clear();
    _changes.add(null);
  }

  @override
  Future<Uint8List?> recoveryBox(String uid) async => boxes[uid];

  @override
  Future<String> requestApproval(String uid, {required Uint8List publicKey, required String device}) async {
    final id = 'r${asked++}';
    requests[id] = ApprovalRequest(id: id, publicKey: publicKey, device: device, created: DateTime.now());
    return id;
  }

  @override
  Stream<ApprovalRequest?> watchRequest(String uid, String requestId) {
    late final StreamController<ApprovalRequest?> out;
    StreamSubscription<void>? sub;
    out = StreamController(
      onListen: () {
        sub = _changes.stream.listen((_) => out.add(requests[requestId]));
        out.add(requests[requestId]);
      },
      onCancel: () => sub?.cancel(),
    );
    return out.stream;
  }

  @override
  Future<void> removeRequest(String uid, String requestId) async {
    await finishing?.future;
    requests.remove(requestId);
    _changes.add(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One text shared from another app.
class _Inbox extends ShareInbox {
  _Inbox(this.text);

  String? text;
  VoidCallback? arrived;

  @override
  void listen(VoidCallback? onArrived) => arrived = onArrived;

  @override
  Future<Share?> next() async => text == null ? null : Share(id: '1', text: text!);

  @override
  Future<void> remove(String id) async => text = null;
}
