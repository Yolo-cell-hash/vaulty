import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart' show SimpleKeyPair;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/web_sessions_screen.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/item_server.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/web_access.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/web/main_web.dart';
import 'package:vaulty/web/viewer_app.dart';
import 'package:vaulty/web/viewer_controller.dart';
import 'package:vaulty/web/viewer_server.dart';

/// The view-only website: the QR code, the sealed hand-over, the read-only
/// vault in the browser, and the phone's side of it.
void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('Website code', () {
    final key = Uint8List.fromList(List.generate(32, (i) => i));

    test('survives the round trip through the QR code', () {
      final code = WebLinkCode(linkId: 'AbC123xyz789', publicKey: key, label: 'Browser on a Mac');
      final back = WebLinkCode.parse(code.encode())!;
      expect(back.linkId, 'AbC123xyz789');
      expect(back.publicKey, key);
      expect(back.label, 'Browser on a Mac');
    });

    test('refuses anything that isn’t a Vaulty website code', () {
      final good = WebLinkCode(linkId: 'AbC123xyz789', publicKey: key, label: 'x').encode();
      expect(WebLinkCode.parse('https://example.com'), isNull);
      expect(WebLinkCode.parse(good.replaceFirst('vaultyweb1', 'vaultyweb2')), isNull);
      expect(WebLinkCode.parse('vaultyweb1:AbC123xyz789:AAAA:x'), isNull, reason: 'a short key');
      expect(WebLinkCode.parse('vaultyweb1:../../x:${base64Url.encode(key)}:x'), isNull, reason: 'a path for an id');
      expect(WebLinkCode.parse('vaultyweb1:AbC123xyz789:!!!:x'), isNull);
    });

    test('keeps the label short and printable', () {
      final long = WebLinkCode(linkId: 'AbC123xyz789', publicKey: key, label: 'A\nvery ${'long ' * 20}');
      final back = WebLinkCode.parse(long.encode())!;
      expect(back.label.length, WebLinkCode.maxLabel);
      expect(back.label.contains('\n'), isFalse);
    });

    test('names the browser by its system only', () {
      expect(browserLabel(TargetPlatform.macOS), 'Browser on a Mac');
      expect(browserLabel(TargetPlatform.windows), 'Browser on Windows');
    });
  });

  group('Sealing item keys to a browser', () {
    Future<({SimpleKeyPair pair, Uint8List publicKey})> browser() async {
      final pair = await WebAccess.newKeyPair();
      return (pair: pair, publicKey: Uint8List.fromList((await pair.extractPublicKey()).bytes));
    }

    test('only that browser opens it, for that account and link', () async {
      final b = await browser();
      final sent = WebBundle(
        uid: 'u1',
        linkId: 'link1',
        expires: DateTime.utc(2030, 1, 1),
        itemKeys: {'a': VaultCrypto.newKey(), 'b': VaultCrypto.newKey()},
      );
      final sealed = await WebAccess.seal(sent, browserKey: b.publicKey);
      final got = await WebAccess.open(
        mine: b.pair,
        approverKey: sealed.approverKey,
        box: sealed.box,
        uid: 'u1',
        linkId: 'link1',
      );
      expect(got.itemKeys.keys, ['a', 'b']);
      expect(got.itemKeys['a'], sent.itemKeys['a']);
      expect(got.expires, DateTime.utc(2030, 1, 1));

      final other = await browser();
      Future<WebBundle> openAs(SimpleKeyPair who, {String uid = 'u1', String link = 'link1', Uint8List? box}) =>
          WebAccess.open(mine: who, approverKey: sealed.approverKey, box: box ?? sealed.box, uid: uid, linkId: link);
      await expectLater(openAs(other.pair), throwsA(isA<SealError>()), reason: 'another browser');
      await expectLater(openAs(b.pair, uid: 'u2'), throwsA(isA<SealError>()), reason: 'another account');
      await expectLater(openAs(b.pair, link: 'link2'), throwsA(isA<SealError>()), reason: 'another link');
      final tampered = Uint8List.fromList(sealed.box)..[30] ^= 1;
      await expectLater(openAs(b.pair, box: tampered), throwsA(isA<SealError>()), reason: 'a changed box');
    });

    test('a device approval box can’t pass for a website box', () async {
      final b = await browser();
      final approval = await DeviceApproval.sealFor(
        vaultKey: VaultCrypto.newKey(),
        devicePublicKey: b.publicKey,
        uid: 'u1',
        requestId: 'link1',
      );
      await expectLater(
        WebAccess.open(mine: b.pair, approverKey: approval.approverKey, box: approval.box, uid: 'u1', linkId: 'link1'),
        throwsA(isA<SealError>()),
      );
    });
  });

  group('Approving a browser on the phone', () {
    late _World world;
    setUp(() => world = _World());

    test('hands over the key of each live item, never the vault key', () async {
      await world.addItem('a', 'Passport');
      await world.addItem('b', 'Wi-Fi');
      world.deleteItem('c');
      world.stored['x'] = RemoteItem(id: 'x', version: 1, keyBox: Uint8List(73), box: Uint8List(60));
      final browser = await world.newBrowserCode();
      final until = await WebApproval.approve('u1', browser.code);

      expect(until.difference(world.now).inMinutes, inInclusiveRange(14, 15));
      final link = world.links[browser.code.linkId]!;
      final bundle = await WebAccess.open(
        mine: browser.pair,
        approverKey: link.approverKey!,
        box: link.box!,
        uid: 'u1',
        linkId: browser.code.linkId,
      );
      expect(bundle.itemKeys.keys.toSet(), {'a', 'b'});
      expect(bundle.itemKeys.values.any((k) => listEquals(k, world.vaultKey)), isFalse);
      expect(world.records['u1']!.single.label, 'Browser on a Mac');
    });

    test('needs the vault key on this phone', () async {
      WebApproval.vaultKey = (_) async => null;
      final browser = await world.newBrowserCode();
      await expectLater(WebApproval.approve('u1', browser.code), throwsA(isA<AccountError>()));
    });

    test('a code answered once can’t be answered again', () async {
      final browser = await world.newBrowserCode();
      await WebApproval.approve('u1', browser.code);
      await expectLater(WebApproval.approve('u1', browser.code), throwsA(isA<AccountError>()));
    });
  });

  group('The website', () {
    late _World world;
    setUp(() => world = _World());

    Future<ViewerController> started() async {
      final controller = ViewerController(server: world.browser, enabled: true, label: 'Browser on a Mac');
      addTearDown(controller.dispose);
      await controller.start();
      return controller;
    }

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

    test('stays shut while accounts are off, or without Firebase', () async {
      final off = ViewerController(server: world.browser, enabled: false);
      await off.start();
      expect(off.state, isA<ViewerUnavailable>());
      world.browser.configured = false;
      final unset = ViewerController(server: world.browser, enabled: true);
      await unset.start();
      expect((unset.state as ViewerUnavailable).message, contains('isn’t set up'));
    });

    test('shows a code, then the vault once the phone approves it', () async {
      await world.addItem('a', 'Passport');
      await world.addItem('b', 'Bike lock code', sensitive: true);
      final controller = await started();
      final code = (controller.state as ViewerShowingCode).code;
      expect(world.links[code.linkId]!.publicKey, code.publicKey);

      await WebApproval.approve('u1', WebLinkCode.parse(code.encode())!);
      await settle();
      final open = controller.state as ViewerOpen;
      expect(open.items.map((m) => m.title), ['Bike lock code', 'Passport']);
      expect(open.hidden, 0);
    });

    test('an item saved after the approval stays hidden until the next one', () async {
      await world.addItem('a', 'Passport');
      final controller = await started();
      await WebApproval.approve('u1', (controller.state as ViewerShowingCode).code);
      await settle();
      await world.addItem('n', 'New thing');
      await controller.refresh();
      final open = controller.state as ViewerOpen;
      expect(open.items.map((m) => m.title), ['Passport']);
      expect(open.hidden, 1);
    });

    test('signing out on the phone ends it at once, and nothing is left', () async {
      await world.addItem('a', 'Passport');
      final controller = await started();
      final linkId = (controller.state as ViewerShowingCode).code.linkId;
      await WebApproval.approve('u1', (controller.state as ViewerShowingCode).code);
      await settle();
      expect(controller.state, isA<ViewerOpen>());

      await WebApproval.revoke('u1', linkId);
      await settle();
      expect((controller.state as ViewerEnded).reason, EndReason.removed);
      expect(world.links, isEmpty);
      expect(world.browser.me, isNull);
      await expectLater(world.browser.items('u1'), throwsA(isA<StateError>()), reason: 'the rules refuse it now');
    });

    test('ends on its own when the session runs out', () async {
      await world.addItem('a', 'Passport');
      final controller = await started();
      // As if approved almost 15 minutes ago.
      WebApproval.clock = () => DateTime.now().subtract(WebAccess.lifetime - const Duration(seconds: 2));
      await WebApproval.approve('u1', (controller.state as ViewerShowingCode).code);
      await settle();
      expect(controller.state, isA<ViewerOpen>());
      await Future<void>.delayed(const Duration(seconds: 3));
      expect((controller.state as ViewerEnded).reason, EndReason.expired);
      expect(world.records['u1'], isEmpty);
    });

    test('signing out here removes the session and its link', () async {
      final controller = await started();
      await WebApproval.approve('u1', (controller.state as ViewerShowingCode).code);
      await settle();
      await controller.signOut();
      expect((controller.state as ViewerEnded).reason, EndReason.signedOut);
      expect(world.records['u1'], isEmpty);
      expect(world.links, isEmpty);

      await controller.start();
      expect(controller.state, isA<ViewerShowingCode>(), reason: 'a new code, from a new sign-in');
    });

    test('a box sealed to another browser doesn’t open', () async {
      final controller = await started();
      final real = (controller.state as ViewerShowingCode).code;
      final other = await world.newBrowserCode();
      // A server swapping in its own key: the phone read the real key from the
      // camera, so here the answer is sealed to someone else.
      await WebApproval.approve('u1', WebLinkCode(linkId: real.linkId, publicKey: other.code.publicKey, label: 'x'));
      await settle();
      expect((controller.state as ViewerEnded).reason, EndReason.failed);
    });
  });

  group('Website screens', () {
    late _World world;
    setUp(() => world = _World());

    Future<ViewerController> pump(WidgetTester tester) async {
      final controller = ViewerController(server: world.browser, enabled: true, label: 'Browser on a Mac');
      addTearDown(controller.dispose);
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ViewerApp(controller: controller));
      await tester.runAsync(controller.start);
      await tester.pump();
      return controller;
    }

    Future<void> approve(WidgetTester tester, ViewerController controller) async {
      await tester.runAsync(() async {
        await WebApproval.approve('u1', (controller.state as ViewerShowingCode).code);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }

    testWidgets('shows the QR code and how to scan it', (tester) async {
      await pump(tester);
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.text('Go to You → Account → Open on a computer.'), findsOneWidget);
      // Links back to the site's own pages, so the policies are a click away.
      for (final label in SiteLinks.links.keys) {
        expect(find.text(label), findsOneWidget);
      }
      expect(SiteLinks.links['Privacy'], '/privacy/');
    });

    testWidgets('the site links take keyboard focus and open with Enter', (tester) async {
      final opened = <String>[];
      final original = SiteLinks.open;
      SiteLinks.open = opened.add;
      addTearDown(() => SiteLinks.open = original);
      await pump(tester);
      for (final label in SiteLinks.links.keys) {
        expect(
          find.ancestor(of: find.text(label), matching: find.byType(TextButton)),
          findsOneWidget,
          reason: label,
        );
      }
      for (final entry in SiteLinks.links.entries) {
        final link = find.ancestor(of: find.text(entry.key), matching: find.byType(TextButton));
        bool focused() {
          final node = FocusManager.instance.primaryFocus;
          return node?.context != null &&
              find.descendant(of: link, matching: find.byWidget(node!.context!.widget)).evaluate().isNotEmpty;
        }

        for (var i = 0; i < 20 && !focused(); i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(focused(), isTrue, reason: 'Tab never reached the ${entry.key} link');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(opened.last, entry.value, reason: entry.key);
      }
      expect(opened, SiteLinks.links.values.toList());
    });

    testWidgets('shows the vault read-only, hides sensitive details until asked, and searches', (tester) async {
      await tester.runAsync(() async {
        await world.addItem('a', 'Passport', details: 'Number P123');
        await world.addItem('b', 'Bike lock code', details: '4711', sensitive: true);
      });
      final controller = await pump(tester);
      await approve(tester, controller);

      expect(find.text('Your vault'), findsOneWidget);
      expect(find.text('Passport'), findsOneWidget);
      expect(find.byType(TextFormField), findsNothing, reason: 'nothing to edit');

      await tester.tap(find.text('Bike lock code'));
      await tester.pump();
      expect(find.text('4711'), findsNothing);
      await tester.tap(find.text('Show'));
      await tester.pump();
      expect(find.text('4711'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'pass');
      await tester.pump();
      expect(find.text('Passport'), findsOneWidget);
      expect(find.text('Bike lock code'), findsNothing);
    });

    testWidgets('signing out leaves a way to start again', (tester) async {
      final controller = await pump(tester);
      await approve(tester, controller);
      await tester.tap(find.text('Sign out'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      expect(find.text('Signed out'), findsOneWidget);
      expect(find.text('Show a new code'), findsOneWidget);
      expect(find.text('Passport'), findsNothing);
    });
  });

  group('Open on a computer screen', () {
    late _World world;
    setUp(() => world = _World());

    Future<void> pump(WidgetTester tester, Future<String?> Function() scan) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [accountProvider.overrideWith(_SignedInAs.new)],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: WebSessionsScreen(scan: (_) => scan()),
          ),
        ),
      );
      await settle(tester);
    }

    testWidgets('scanning and approving opens the vault on that computer, and Sign out ends it', (tester) async {
      late WebLinkCode code;
      await tester.runAsync(() async => code = (await world.newBrowserCode()).code);
      await pump(tester, () async => code.encode());
      expect(find.text('No computer has your vault open.'), findsOneWidget);

      await tester.tap(find.text('Scan the code'));
      await tester.pumpAndSettle();
      expect(find.text('Let browser on a mac view your vault?'), findsOneWidget);
      await tester.tap(find.text('Approve'));
      await settle(tester);
      expect(world.records['u1'], hasLength(1));
      expect(find.text('Browser on a Mac'), findsOneWidget);

      await tester.tap(find.text('Sign out'));
      await settle(tester);
      expect(world.records['u1'], isEmpty);
      expect(find.text('No computer has your vault open.'), findsOneWidget);
    });

    testWidgets('another QR code is turned away', (tester) async {
      await pump(tester, () async => 'https://example.com/promo');
      await tester.tap(find.text('Scan the code'));
      await settle(tester);
      expect(find.text('That isn’t a Vaulty code'), findsOneWidget);
      expect(world.records['u1'] ?? const [], isEmpty);
    });
  });
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
}

class _SignedInAs extends AccountNotifier {
  @override
  Future<Account?> build() async => const Account(uid: 'u1', method: SignInMethod.google, email: 'test@example.com');
}

class _Link {
  _Link(this.publicKey, this.created);
  final Uint8List publicKey;
  final DateTime created;
  String? uid;
  Uint8List? approverKey;
  Uint8List? box;
}

/// The server and one phone, in memory, following firestore.rules: a code is
/// answered once, within its window, and a browser reads items only while its
/// session record exists and hasn't expired.
class _World implements WebSessionServer, ItemServer {
  _World() {
    WebApproval.server = this;
    WebApproval.items = this;
    WebApproval.vaultKey = (uid) async => uid == 'u1' ? vaultKey : null;
    WebApproval.clock = DateTime.now;
  }

  final vaultKey = VaultCrypto.newKey();
  final DateTime now = DateTime.now();
  final stored = <String, RemoteItem>{};
  final links = <String, _Link>{};
  final records = <String, List<WebSession>>{};
  final _sessionEvents = StreamController<void>.broadcast();
  final _linkEvents = StreamController<void>.broadcast();
  var _ids = 0;

  /// The website's side of the server.
  late final browser = _Browser(this);

  String nextId(String kind) => '${kind}Id${++_ids}';

  Future<void> addItem(String id, String title, {String details = '', bool sensitive = false}) async {
    final key = VaultCrypto.newKey();
    final memory = Memory(
      id: id,
      title: title,
      rawContent: details,
      isSensitive: sensitive,
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
    );
    stored[id] = RemoteItem(
      id: id,
      version: 1,
      keyBox: await VaultCrypto.sealItemKey(key, vaultKey, uid: 'u1', itemId: id),
      box: await VaultCrypto.sealItem(ItemSync.encode(memory), key, uid: 'u1', itemId: id, itemVersion: 1),
    );
  }

  void deleteItem(String id) => stored[id] = RemoteItem.deleted(id: id, version: 2);

  /// A browser's code, made outside the website controller.
  Future<({SimpleKeyPair pair, WebLinkCode code})> newBrowserCode() async {
    final linkId = nextId('browser');
    final pair = await WebAccess.newKeyPair();
    final key = Uint8List.fromList((await pair.extractPublicKey()).bytes);
    links[linkId] = _Link(key, DateTime.now());
    return (pair: pair, code: WebLinkCode(linkId: linkId, publicKey: key, label: 'Browser on a Mac'));
  }

  bool sessionOpen(String uid, String linkId) =>
      records[uid]?.any((s) => s.linkId == linkId && s.isOpen(DateTime.now())) ?? false;

  void changed() {
    _sessionEvents.add(null);
    _linkEvents.add(null);
  }

  // ----- The phone's side -----

  @override
  Future<void> grant(
    String uid,
    String linkId, {
    required Uint8List approverKey,
    required Uint8List box,
    required DateTime expires,
    required String label,
  }) async {
    final link = links[linkId];
    if (link == null || link.uid != null || DateTime.now().difference(link.created) > WebAccess.linkWindow) {
      throw const AccountError('That code has expired. Refresh the page on your computer and scan again.');
    }
    link
      ..uid = uid
      ..approverKey = approverKey
      ..box = box;
    (records[uid] ??= []).add(WebSession(linkId: linkId, label: label, created: DateTime.now(), expires: expires));
    changed();
  }

  @override
  Stream<List<WebSession>> sessions(String uid) async* {
    yield [...?records[uid]];
    yield* _sessionEvents.stream.map((_) => [...?records[uid]]);
  }

  @override
  Future<void> revoke(String uid, String linkId) async {
    records[uid]?.removeWhere((s) => s.linkId == linkId);
    links.remove(linkId);
    changed();
  }

  @override
  Future<List<RemoteItem>> items(String uid) async => stored.values.toList();

  @override
  Future<void> put(String uid, RemoteItem item, {required int? previousVersion}) async => stored[item.id] = item;

  @override
  Future<void> deleteAll(String uid) async => stored.clear();

  @override
  Stream<RemoteSnapshot> watch(String uid) => const Stream.empty();
}

/// The website's view of the server, signed in as its own anonymous user.
class _Browser implements ViewerServer {
  _Browser(this.world);
  final _World world;

  @override
  bool configured = true;
  String? me;

  @override
  Future<String> signIn() async => me = world.nextId('web');

  @override
  Future<void> openLink(String linkId, Uint8List publicKey) async {
    if (linkId != me) throw StateError('permission-denied');
    world.links[linkId] = _Link(publicKey, DateTime.now());
  }

  @override
  Stream<WebLinkAnswer?> watchLink(String linkId) async* {
    WebLinkAnswer? answer() {
      final l = world.links[linkId];
      return l?.uid == null ? null : WebLinkAnswer(uid: l!.uid!, approverKey: l.approverKey!, box: l.box!);
    }

    yield answer();
    yield* world._linkEvents.stream.map((_) => answer());
  }

  @override
  Future<List<RemoteItem>> items(String uid) async {
    if (me == null || !world.sessionOpen(uid, me!)) throw StateError('permission-denied');
    return world.stored.values.toList();
  }

  @override
  Stream<bool> sessionAlive(String uid, String linkId) async* {
    bool alive() => world.records[uid]?.any((s) => s.linkId == linkId) ?? false;
    yield alive();
    yield* world._sessionEvents.stream.map((_) => alive());
  }

  @override
  Future<void> signOut(String linkId, {String? uid}) async {
    if (uid != null) world.records[uid]?.removeWhere((s) => s.linkId == linkId);
    world.links.remove(linkId);
    me = null;
    world.changed();
  }
}
