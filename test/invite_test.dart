import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/account_screen.dart';
import 'package:vaulty/screens/home_shell.dart';
import 'package:vaulty/screens/invite_screen.dart';
import 'package:vaulty/screens/onboarding/onboarding_flow.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/invites.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/personalization.dart';
import 'package:vaulty/services/photo_server.dart';
import 'package:vaulty/services/photo_sync.dart';
import 'package:vaulty/services/server_call.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/state/invite_state.dart';
import 'package:vaulty/state/sync_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/splash_intro.dart';

/// Inviting a friend: the code, what the server says, and what each side sees.
/// Who gets room, and when, is the server's to decide: functions/test.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('calling the server', () {
    test('asks the way a callable function expects', () {
      expect(
        ServerCall.address('vaulty-e33af', 'invite').toString(),
        'https://asia-south1-vaulty-e33af.cloudfunctions.net/invite',
      );
      expect(File('functions/index.js').readAsStringSync(), contains("REGION = 'asia-south1'"));
    });

    test('reads the answer, and what isn’t one', () {
      expect(ServerCall.answer(200, '{"result":{"status":"active"}}'), {'status': 'active'});
      Matcher fails(String status, [String message = '']) => throwsA(
        isA<ServerError>().having((e) => e.status, 'status', status).having((e) => e.message, 'message', message),
      );
      expect(
        () => ServerCall.answer(400, '{"error":{"message":"used","status":"FAILED_PRECONDITION"}}'),
        fails('FAILED_PRECONDITION', 'used'),
      );
      // A page from something in between, or half an answer.
      for (final body in ['<html>', '[]', '{}', '{"result":5}', '{"error":"no"}', '']) {
        expect(() => ServerCall.answer(200, body), fails('UNREACHABLE'), reason: body);
      }
      expect(() => ServerCall.answer(500, '{"result":{"status":"active"}}'), fails('UNREACHABLE'));
    });

    test('knows every reason the server gives for refusing a code', () {
      final server = File('functions/invites.js').readAsStringSync();
      final reasons = RegExp(r"new InviteError\('(\w+)'\)").allMatches(server).map((m) => m[1]!).toSet();
      expect(reasons, {'unknown', 'own', 'used', 'late'});
      for (final reason in reasons) {
        expect(FirebaseInviteServer.refusalFor(ServerError('FAILED_PRECONDITION', reason)).name, reason);
      }
      expect(
        FirebaseInviteServer.refusalFor(const ServerError('FAILED_PRECONDITION', 'new')),
        InviteRefusal.unreachable,
      );
      expect(FirebaseInviteServer.refusalFor(const ServerError('INTERNAL', 'used')), InviteRefusal.unreachable);
    });
  });

  group('a code', () {
    test('is found however it’s typed or pasted', () {
      for (final typed in ['BCDF-2345', 'bcdf2345', ' bcdf 2345 ', Invite.message('BCDF2345')]) {
        expect(Invite.tidy(typed), 'BCDF2345', reason: typed);
      }
    });

    test('is nothing else', () {
      // Too short, too long, letters codes never have, and plain words.
      for (final typed in ['', 'BCDF-234', 'BCDF-23456', 'XBCDF2345', 'ABCD-2345', 'BCDF-2340', 'hello there friend']) {
        expect(Invite.tidy(typed), isNull, reason: typed);
      }
    });

    test('uses the letters the server makes them from', () {
      final letters = RegExp("LETTERS = '([^']+)'").firstMatch(File('functions/invites.js').readAsStringSync())![1]!;
      for (final letter in letters.split('')) {
        expect(Invite.tidy(letter * 8), letter * 8);
      }
      for (final letter in 'AEILOU01'.split('')) {
        expect(letters, isNot(contains(letter)), reason: letter);
        expect(Invite.tidy(letter * 8), isNull);
      }
    });
  });

  test('an invitation is read from the account’s record, whatever is missing', () {
    expect(StorageUse.read(null).invite, isNull);
    expect(StorageUse.read(null).room(100), 100);
    final use = StorageUse.read({
      'bytes': PhotoSync.defaultQuota,
      'bonus': PhotoSync.defaultQuota,
      'invite': {'code': 'BCDF2345', 'until': Timestamp.fromDate(DateTime(2027, 1, 20)), 'used': 'done'},
    });
    expect(use.doubled, isTrue);
    expect(storageUsed(use), .5);
    expect(
      (use.invite!.code, use.invite!.until, use.invite!.used),
      ('BCDF2345', DateTime(2027, 1, 20), InviteUse.done),
    );
    final odd = StorageUse.read(const {
      'bonus': 'x',
      'invite': {'code': 5, 'used': 'other'},
    });
    expect((odd.doubled, odd.invite!.code, odd.invite!.used), (false, null, null));
    // A paid plan's room is the whole of it.
    expect(const StorageUse(0, planQuota: 1000, bonus: 50).room(50), 1000);
  });

  test('a friend’s code typed on the way in goes to whoever signs in; one waiting for an account stays its own', () {
    const typed = AppSettings(inviteCode: 'BCDF2345');
    expect(typed.forAnotherAccount('u2').inviteCode, 'BCDF2345');
    final waiting = typed.copyWith(owner: 'u1', inviteFor: 'u1');
    expect((waiting.forAnotherAccount('u2').inviteCode, waiting.forAnotherAccount('u2').inviteFor), ('', ''));
  });

  test('whose code it is survives a restart', () async {
    FlutterSecureStorage.setMockInitialValues({});
    await const AppSettings(inviteCode: 'BCDF2345', inviteFor: 'u1').save();
    final loaded = await AppSettings.load();
    expect((loaded.inviteCode, loaded.inviteFor), ('BCDF2345', 'u1'));
  });

  group('in the app', () {
    late _Server server;
    late _Use use;
    late _Sync sync;
    late List<ShareParams> shared;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      initialSettings = const AppSettings(onboarded: true, name: 'Sam');
      Invite.server = server = _Server();
      shared = [];
      final share = Invite.share;
      Invite.share = (p) async => shared.add(p);
      ItemSyncNotifier.photoServer = use = _Use();
      AccountNotifier.auth = _Auth();
      sync = _Sync();
      addTearDown(() {
        Invite.server = const FirebaseInviteServer();
        Invite.share = share;
        ItemSyncNotifier.photoServer = const FirebasePhotoServer();
        AccountNotifier.auth = const FirebaseAccountAuth();
      });
    });

    Future<ProviderContainer> start() async {
      final c = ProviderContainer(overrides: [itemSyncProvider.overrideWith(() => sync)]);
      addTearDown(c.dispose);
      await c.read(accountProvider.future);
      c.listen(inviteProvider, (_, _) {});
      c.listen(roomProvider, (_, _) {});
      await pumpEventQueue();
      return c;
    }

    test('a code typed before signing up is entered once there’s an account', () async {
      initialSettings = const AppSettings(onboarded: true, inviteCode: 'BCDF2345');
      final c = await start();
      expect(server.entered, ['BCDF2345']);
      expect(c.read(settingsProvider).inviteCode, isEmpty);
      expect(c.read(inviteProvider), isNull);
    });

    test('signed out, it waits', () async {
      initialSettings = const AppSettings(onboarded: true, inviteCode: 'BCDF2345');
      AccountNotifier.auth = _Auth(signedIn: false);
      final c = await start();
      expect(server.entered, isEmpty);
      expect(c.read(settingsProvider).inviteCode, 'BCDF2345');
    });

    test('offline, it’s kept for another try; refused, it’s dropped and says why', () async {
      initialSettings = const AppSettings(onboarded: true, inviteCode: 'BCDF2345');
      server.fail = InviteRefusal.unreachable;
      final c = await start();
      expect(c.read(settingsProvider).inviteCode, 'BCDF2345');
      expect(c.read(inviteProvider), isNull);
      server.fail = InviteRefusal.unknown;
      await c.read(inviteProvider.notifier).enterSaved();
      expect(c.read(settingsProvider).inviteCode, isEmpty);
      expect(c.read(inviteProvider), InviteRefusal.unknown);
      expect(server.entered, ['BCDF2345', 'BCDF2345']);
    });

    Future<void> signInAs(ProviderContainer c, String uid) async {
      AccountNotifier.auth = _Auth(uid: uid);
      c.invalidate(accountProvider);
      await c.read(accountProvider.future);
      await pumpEventQueue();
    }

    test('a code waiting for one account is never entered for the next', () async {
      initialSettings = const AppSettings(onboarded: true, inviteCode: 'BCDF2345');
      server.fail = InviteRefusal.unreachable;
      final c = await start();
      expect(c.read(settingsProvider).inviteFor, 'u1');
      server.fail = null;
      await signInAs(c, 'u2');
      expect(server.entered, ['BCDF2345'], reason: 'only the first account’s own try');
      expect(c.read(settingsProvider).inviteCode, isEmpty);
    });

    test('and is entered once its own account is back', () async {
      initialSettings = const AppSettings(onboarded: true, owner: 'u1', inviteCode: 'BCDF2345', inviteFor: 'u1');
      AccountNotifier.auth = _Auth(signedIn: false);
      final c = await start();
      expect(server.entered, isEmpty);
      await signInAs(c, 'u1');
      expect(server.entered, ['BCDF2345']);
      expect((c.read(settingsProvider).inviteCode, c.read(settingsProvider).inviteFor), ('', ''));
    });

    test('a slow answer for the last account doesn’t hold up the next one’s code, or drop it', () async {
      initialSettings = const AppSettings(onboarded: true, inviteCode: 'BCDF2345');
      final slow = server.hold = Completer();
      final c = await start();
      expect(server.entered, ['BCDF2345']);
      await c.read(inviteProvider.notifier).save('GHJK6789');
      server
        ..hold = null
        ..fail = InviteRefusal.unreachable;
      await signInAs(c, 'u2');
      expect(server.entered, ['BCDF2345', 'GHJK6789'], reason: 'not blocked by the first');
      server.fail = InviteRefusal.unknown;
      slow.complete();
      await pumpEventQueue();
      expect(c.read(settingsProvider).inviteCode, 'GHJK6789', reason: 'that answer was about another code');
      expect(c.read(inviteProvider), isNull, reason: 'and another account');
    });

    test('more room sends the photos that were waiting, once', () async {
      final c = await start();
      expect(c.read(roomProvider), PhotoSync.defaultQuota);
      expect(sync.nows, 0);
      use.now.add(const StorageUse(PhotoSync.defaultQuota, bonus: PhotoSync.defaultQuota));
      await pumpEventQueue();
      expect(c.read(roomProvider), 2 * PhotoSync.defaultQuota);
      expect(sync.nows, 1);
      use.now.add(const StorageUse(PhotoSync.defaultQuota + 5, bonus: PhotoSync.defaultQuota));
      await pumpEventQueue();
      expect(sync.nows, 1);
    });

    Future<ProviderContainer> open(WidgetTester tester, Widget home, {double text = 1, int synced = 0}) async {
      tester.view.physicalSize = const Size(412, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = ProviderContainer(
        overrides: [
          itemSyncProvider.overrideWith(_Sync.new),
          vaultProvider.overrideWith(() => _Vault(synced)),
          biometricProvider.overrideWith((ref) async => Biometric.faceId),
          splashDoneProvider.overrideWith(_IntroDone.new),
        ],
      );
      addTearDown(c.dispose);
      await c.read(accountProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            builder: (context, child) =>
                MediaQuery.withClampedTextScaling(minScaleFactor: text, maxScaleFactor: text, child: child!),
            home: home,
          ),
        ),
      );
      await _settle(tester);
      return c;
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }

    Future<void> type(WidgetTester tester, String code) async {
      await tester.enterText(find.byType(TextField), code);
      await tester.tap(find.text('Use this code'));
      await _settle(tester);
    }

    testWidgets('makes a code the first time, then shares and copies it', (tester) async {
      await open(tester, const InviteScreen());
      expect(server.made, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      use.now.add(
        StorageUse(
          5,
          invite: InviteStatus(code: 'BCDF2345', until: DateTime(2100)),
        ),
      );
      await _settle(tester);
      expect(find.text('BCDF-2345'), findsOneWidget);

      await tester.tap(find.text('Share your code'));
      await _settle(tester);
      expect(shared.single.text, contains('BCDF-2345'));
      expect(shared.single.text, contains('https://vaulty-e33af.web.app/'));
      expect(shared.single.sharePositionOrigin, isNotNull, reason: 'iPads need it');

      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.tap(find.bySemanticsLabel('Copy your code'));
      await _settle(tester);
      expect(copied, 'BCDF-2345');
      await close(tester);
    });

    testWidgets('doesn’t ask for a code it already has', (tester) async {
      use.first = const StorageUse(5, invite: InviteStatus(code: 'BCDF2345'));
      await open(tester, const InviteScreen());
      expect(server.made, 0);
      expect(find.text('BCDF-2345'), findsOneWidget);
      await close(tester);
    });

    testWidgets('offline, says so and can try again', (tester) async {
      server.fail = InviteRefusal.unreachable;
      await open(tester, const InviteScreen());
      expect(find.textContaining('Couldn’t get your code'), findsOneWidget);
      server.fail = null;
      await tester.tap(find.text('Try again'));
      await _settle(tester);
      expect(find.textContaining('Couldn’t get your code'), findsNothing);
      expect(server.made, 1);
      await close(tester);
    });

    testWidgets('enters a friend’s code, then counts down the memories', (tester) async {
      use.first = InviteStatus(code: 'BCDF2345', until: DateTime(2100)).on(5);
      await open(tester, const InviteScreen());
      await tester.tap(find.text('Enter a friend’s code'));
      await _settle(tester);
      await type(tester, 'nope');
      expect(find.textContaining('A code is 8 letters and numbers'), findsOneWidget);
      expect(server.entered, isEmpty);
      await type(tester, 'ghjk 6789');
      expect(server.entered, ['GHJK6789']);
      expect(find.textContaining('Code added. Save 3 memories'), findsOneWidget);
      use.now.add(const InviteStatus(code: 'BCDF2345', used: InviteUse.waiting).on(5));
      await _settle(tester);
      expect(find.textContaining('Save 3 more memories and your room doubles'), findsOneWidget);
      expect(find.text('Enter a friend’s code'), findsNothing);
      await close(tester);
    });

    testWidgets('counts what the server counts, archived memories too', (tester) async {
      use.first = const InviteStatus(code: 'BCDF2345', used: InviteUse.waiting).on(5);
      await open(tester, const InviteScreen(), synced: 2);
      expect(find.textContaining('Save 1 more memory and your room doubles'), findsOneWidget);
      await close(tester);
      await open(tester, const InviteScreen(), synced: 3);
      expect(find.textContaining('Your room doubles once your memories have synced'), findsOneWidget);
      await close(tester);
    });

    testWidgets('says why a friend’s code didn’t work', (tester) async {
      use.first = const InviteStatus(code: 'BCDF2345').on(5);
      await open(tester, const InviteScreen());
      server.fail = InviteRefusal.own;
      await tester.tap(find.text('Enter a friend’s code'));
      await _settle(tester);
      await type(tester, 'BCDF2345');
      expect(find.textContaining('That’s your own code'), findsOneWidget);
      await close(tester);
    });

    testWidgets('too late for a code, or already doubled: the row is gone', (tester) async {
      use.first = InviteStatus(code: 'BCDF2345', until: DateTime(2020)).on(5);
      await open(tester, const InviteScreen());
      expect(find.text('Enter a friend’s code'), findsNothing);
      use.now.add(const StorageUse(5, bonus: 5, invite: InviteStatus(code: 'BCDF2345')));
      await _settle(tester);
      expect(find.textContaining('is doubled'), findsOneWidget);
      expect(find.text('Share your code'), findsOneWidget, reason: 'friends still get theirs');
      expect(find.text('Enter a friend’s code'), findsNothing);
      await close(tester);
    });

    testWidgets('never says how big the free room is', (tester) async {
      use.first = const InviteStatus(code: 'BCDF2345').on(PhotoSync.defaultQuota ~/ 2);
      for (final home in const [InviteScreen(), AccountScreen()]) {
        await open(tester, home);
        expect(find.textContaining(RegExp(r'\d ?MB|MiB')), findsNothing);
        await close(tester);
      }
    });

    testWidgets('fits at twice the text size', (tester) async {
      use.first = const InviteStatus(code: 'BCDF2345').on(5);
      await open(tester, const InviteScreen(), text: 2);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Enter a friend’s code'));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('is reached from Account, and suggested when storage is nearly full', (tester) async {
      use.first = const StorageUse(PhotoSync.defaultQuota * 95 ~/ 100);
      await open(tester, const AccountScreen());
      expect(find.textContaining('Invite a friend to double it'), findsOneWidget);
      await tester.tap(find.text('Invite a friend'));
      await _settle(tester);
      expect(find.byType(InviteScreen), findsOneWidget);
      await close(tester);
    });

    testWidgets('a code typed at sign-up that didn’t work is said once home is in view', (tester) async {
      server.fail = InviteRefusal.unknown;
      final c = await open(tester, const HomeShell());
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Recovery key')))));
      await _settle(tester);
      await c.read(inviteProvider.notifier).save('BCDF2345');
      await c.read(inviteProvider.notifier).enterSaved();
      await _settle(tester);
      expect(find.textContaining('Your invite code didn’t work'), findsNothing, reason: 'not over the recovery key');
      nav.pop();
      await _settle(tester);
      expect(find.textContaining('Your invite code didn’t work. No one has that code'), findsOneWidget);
      await tester.tap(find.text('Enter again'));
      await _settle(tester);
      expect(find.byType(InviteScreen), findsOneWidget);
      expect(find.textContaining('The code you typed didn’t work'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a new person types a code on the way in, and it’s kept', (tester) async {
      AccountNotifier.auth = _Auth(signedIn: false);
      // Someone else's, still waiting for them: not shown as this person's.
      initialSettings = const AppSettings(inviteCode: 'GHJK6789', inviteFor: 'u0');
      final c = await open(tester, const OnboardingFlow());
      final steps = ['Get started', 'Sounds good', Goals.expiries, 'Continue'];
      final choices = [reminderTimeChoices.first.$1, leadTimeChoices.first.$1];
      for (final label in [...steps, ...choices, 'Skip', 'Maybe later', 'Not now']) {
        await tester.tap(find.text(label));
        await _settle(tester);
      }
      await tester.ensureVisible(find.text('I have an invite code'));
      await tester.tap(find.text('I have an invite code'));
      await _settle(tester);
      await type(tester, 'bcdf-2345');
      expect(find.text('Invite code BCDF-2345'), findsOneWidget);
      expect((c.read(settingsProvider).inviteCode, c.read(settingsProvider).inviteFor), ('BCDF2345', ''));
      expect(server.entered, isEmpty);
      await close(tester);
    });
  });
}

extension on InviteStatus {
  StorageUse on(int bytes) => StorageUse(bytes, invite: this);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

class _Server implements InviteServer {
  int made = 0;
  final entered = <String>[];
  InviteRefusal? fail;

  /// Holds back the answer to a code until it completes.
  Completer<void>? hold;

  @override
  Future<void> makeCode() async {
    if (fail case final reason?) throw InviteRefused(reason);
    made++;
  }

  @override
  Future<InviteUse> use(String code) async {
    entered.add(code);
    await hold?.future;
    if (fail case final reason?) throw InviteRefused(reason);
    return InviteUse.waiting;
  }
}

/// Only what the server counts; nothing here sends photos.
class _Use implements PhotoServer {
  StorageUse first = const StorageUse(5);
  final now = StreamController<StorageUse>.broadcast();

  @override
  Stream<StorageUse> watchUsage(String uid) async* {
    yield first;
    yield* now.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Auth implements AccountAuth {
  _Auth({this.signedIn = true, this.uid = 'u1'});
  final bool signedIn;
  final String uid;

  @override
  Future<Account?> current() async =>
      signedIn ? Account(uid: uid, method: SignInMethod.google, email: 'sam@example.com') : null;

  @override
  Stream<void> ended() => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sync extends ItemSyncNotifier {
  int nows = 0;

  @override
  SyncStatus build() => const SyncStatus();

  @override
  void soon() {}

  @override
  Future<SyncResult?> now() async {
    nows++;
    return null;
  }
}

class _IntroDone extends SplashDone {
  @override
  bool build() => true;
}

class _Vault extends VaultNotifier {
  _Vault(this.synced);

  /// Items in the account, though none of them are on the home screen.
  final int synced;

  @override
  Future<List<Memory>> build() async => const [];

  @override
  Future<List<Memory>> snapshot() async => List.filled(
    synced,
    Memory(id: 'm', title: 'm', createdAt: DateTime(2026), updatedAt: DateTime(2026), isArchived: true),
  );
}
