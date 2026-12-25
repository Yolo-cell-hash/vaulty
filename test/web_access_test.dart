import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart' show SimpleKeyPair;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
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
import 'package:vaulty/services/photo_sync.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/web_access.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/web/main_web.dart';
import 'package:vaulty/web/page_files.dart';
import 'package:vaulty/web/viewer_app.dart';
import 'package:vaulty/web/vault_view.dart' show webDate;
import 'package:vaulty/web/viewer_controller.dart';
import 'package:vaulty/web/viewer_server.dart';
import 'package:vaulty/web/web_editor.dart';
import 'package:vaulty/widgets/pdf_tile.dart';

/// The website: the QR code, the sealed hand-over of the vault key, the vault
/// used in the browser like on another phone, and the phone's side of it.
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

  group('Sealing the vault key to a browser', () {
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
        vaultKey: VaultCrypto.newKey(),
      );
      final sealed = await WebAccess.seal(sent, browserKey: b.publicKey);
      final got = await WebAccess.open(
        mine: b.pair,
        approverKey: sealed.approverKey,
        box: sealed.box,
        uid: 'u1',
        linkId: 'link1',
      );
      expect(got.vaultKey, sent.vaultKey);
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

    test('a bundle from the view-only build (format 1) is refused', () {
      final old = utf8.encode(
        jsonEncode({'format': 1, 'uid': 'u1', 'link': 'link1', 'expires': 1, 'itemKeys': <String, String>{}}),
      );
      expect(WebBundle.decode(old), isNull);
      final short = utf8.encode(
        jsonEncode({
          'format': 2,
          'uid': 'u1',
          'link': 'link1',
          'expires': 1,
          'vaultKey': base64Encode([1, 2, 3]),
        }),
      );
      expect(WebBundle.decode(short), isNull, reason: 'a key that isn’t 32 bytes');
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

    test('hands over the vault key, sealed to that browser, for an hour', () async {
      final browser = await world.newBrowserCode();
      final until = await WebApproval.approve('u1', browser.code);

      expect(until.difference(world.now).inMinutes, inInclusiveRange(59, 60));
      expect(WebAccess.lifetime, lessThanOrEqualTo(WebAccess.maxLifetime));
      final link = world.links[browser.code.linkId]!;
      final bundle = await WebAccess.open(
        mine: browser.pair,
        approverKey: link.approverKey!,
        box: link.box!,
        uid: 'u1',
        linkId: browser.code.linkId,
      );
      expect(bundle.vaultKey, world.vaultKey);
      expect(link.box!.length, lessThanOrEqualTo(WebAccess.maxBox), reason: 'firestore.rules holds it to this');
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
      expect(open.unreadable, 0);
    });

    test('sees items a phone saves after the approval, and counts what it can’t open', () async {
      await world.addItem('a', 'Passport');
      final controller = await started();
      await WebApproval.approve('u1', (controller.state as ViewerShowingCode).code);
      await settle();
      await world.addItem('n', 'New thing');
      world.deleteItem('a');
      world.stored['x'] = RemoteItem(id: 'x', version: 1, keyBox: Uint8List(73), box: Uint8List(60));
      await controller.refresh();
      final open = controller.state as ViewerOpen;
      expect(open.items.map((m) => m.title), ['New thing']);
      expect(open.unreadable, 1);
    });

    Future<ViewerController> opened() async {
      final controller = await started();
      await WebApproval.approve('u1', (controller.state as ViewerShowingCode).code);
      await settle();
      expect(controller.state, isA<ViewerOpen>());
      return controller;
    }

    test('adds an item that a phone opens with its vault key', () async {
      final controller = await opened();
      final memory = controller.blank().copyWith(title: 'Library card', rawContent: 'No. 42', isSensitive: true);
      await controller.save(memory);

      expect((controller.state as ViewerOpen).items.single.title, 'Library card');
      final r = world.stored[memory.id]!;
      expect(r.version, 1);
      final read = await world.open(r);
      expect(read.memory.title, 'Library card');
      expect(read.memory.rawContent, 'No. 42');
      expect(read.memory.isSensitive, isTrue);
      expect(read.conflict, isNull);
    });

    test('changes an item as the next version, under the same item key', () async {
      await world.addItem('a', 'Passport', details: 'Old');
      final controller = await opened();
      final before = await world.open(world.stored['a']!);
      final m = (controller.state as ViewerOpen).items.single;
      await controller.save(m.copyWith(rawContent: 'New'));

      final r = world.stored['a']!;
      expect(r.version, 2);
      final after = await world.open(r);
      expect(after.memory.rawContent, 'New');
      expect(after.itemKey, before.itemKey);
      expect(world.lastPrevious, 1);
    });

    test('doesn’t overwrite a change a phone made meanwhile', () async {
      await world.addItem('a', 'Passport', details: 'Old');
      final controller = await opened();
      final m = (controller.state as ViewerOpen).items.single;
      await world.addItem('a', 'Passport', details: 'From the phone', version: 2);
      await expectLater(
        controller.save(m.copyWith(rawContent: 'From the browser')),
        throwsA(isA<ViewerActionFailed>().having((e) => e.message, 'message', contains('another device'))),
      );
      expect((await world.open(world.stored['a']!)).memory.rawContent, 'From the phone');
      expect((controller.state as ViewerOpen).items.single.rawContent, 'From the phone', reason: 'it reads again');
    });

    test('an edit started before the page read a newer version can’t undo it', () async {
      await world.addItem('a', 'Passport', details: 'Old');
      final controller = await opened();
      final m = (controller.state as ViewerOpen).items.single;
      final base = controller.versionOf('a');
      expect(base, 1);
      await world.addItem('a', 'Passport', details: 'From the phone', version: 2);
      await controller.refresh();
      // The page now holds version 2, but the edit was made from version 1.
      await expectLater(
        controller.save(m.copyWith(rawContent: 'From the browser'), baseVersion: base),
        throwsA(isA<ViewerActionFailed>().having((e) => e.changedElsewhere, 'changedElsewhere', isTrue)),
      );
      expect(world.stored['a']!.version, 2);
      expect((await world.open(world.stored['a']!)).memory.rawContent, 'From the phone');
    });

    test('deletes an item with a tombstone, so every phone removes it', () async {
      await world.addItem('a', 'Passport');
      final controller = await opened();
      await controller.delete('a');
      expect(world.stored['a']!.deleted, isTrue);
      expect(world.stored['a']!.version, 2);
      expect((controller.state as ViewerOpen).items, isEmpty);
    });

    test('uploads photos sealed, and only the item names their keys', () async {
      final controller = await opened();
      final jpeg = Uint8List.fromList(List.generate(3000, (i) => i % 251));
      final memory = controller.blank().copyWith(title: 'Receipt');
      await controller.save(
        memory,
        add: [NewPhoto(bytes: jpeg, mimeType: 'image/jpeg')],
      );

      final photo = (controller.state as ViewerOpen).photos[memory.id]!.single;
      final sealed = world.photos[photo.id]!;
      expect(sealed.length, jpeg.length + VaultCrypto.overhead);
      expect(listEquals(sealed.sublist(25, 25 + jpeg.length), jpeg), isFalse, reason: 'not stored in the clear');
      final read = await world.open(world.stored[memory.id]!);
      expect(read.photos.single.id, photo.id);
      final clear = await VaultCrypto.openPhoto(sealed, read.photos.single.key, uid: 'u1', photoId: photo.id);
      expect(clear, jpeg);
      expect(await controller.photo(memory.id, photo.id), jpeg);

      await controller.save((controller.state as ViewerOpen).items.single, remove: {photo.id});
      expect((await world.open(world.stored[memory.id]!)).photos, isEmpty);
      expect((controller.state as ViewerOpen).photos[memory.id], isNull);
    });

    test('uploads a PDF with its name, and tells it from a photo', () async {
      final controller = await opened();
      final pdf = Uint8List.fromList([...'%PDF-1.7'.codeUnits, ...List.filled(900, 3)]);
      final memory = controller.blank().copyWith(title: 'Lease');
      await controller.save(
        memory,
        add: [NewPhoto(bytes: pdf, mimeType: Attachment.pdfType, name: 'Lease 2026.pdf')],
      );
      final file = (controller.state as ViewerOpen).photos[memory.id]!.single;
      expect((file.isPdf, file.name), (true, 'Lease 2026.pdf'));
      expect(await controller.photo(memory.id, file.id), pdf);
      final read = await world.open(world.stored[memory.id]!);
      expect(read.photos.single.name, 'Lease 2026.pdf', reason: 'phones get the name too');
    });

    test('keeps the picked files that fit, and says why the rest don’t', () {
      final pdf = Uint8List.fromList('%PDF-1.4 x'.codeUnits);
      final picked = checkPicked([
        NewPhoto(bytes: pdf, mimeType: Attachment.pdfType, name: 'a.pdf'),
        NewPhoto(bytes: Uint8List(20), mimeType: Attachment.pdfType, name: 'fake.pdf'),
        NewPhoto(bytes: Uint8List(PhotoSync.maxPhotoBytes + 1), mimeType: 'image/png'),
      ]);
      expect(picked.fits.map((f) => f.name), ['a.pdf']);
      expect(
        picked.refused,
        'One file is over 25 MB, so it wasn’t added. One file isn’t really a PDF, so it wasn’t added.',
      );
      expect(checkPicked(picked.fits).refused, isNull);
    });

    test('opens photos a phone uploaded', () async {
      final controller = await opened();
      final jpeg = Uint8List.fromList(List.filled(500, 9));
      await world.addItem('a', 'Passport', photo: jpeg);
      await controller.refresh();
      final photo = (controller.state as ViewerOpen).photos['a']!.single;
      expect(await controller.photo('a', photo.id), jpeg);
    });

    test('turns away a photo over 25 MB before uploading anything', () async {
      final controller = await opened();
      final big = Uint8List(PhotoSync.maxPhotoBytes + 1);
      await expectLater(
        controller.save(
          controller.blank().copyWith(title: 'x'),
          add: [NewPhoto(bytes: big, mimeType: 'image/png')],
        ),
        throwsA(isA<ViewerActionFailed>()),
      );
      expect(world.photos, isEmpty);
      expect(world.stored, isEmpty);
    });

    test('a reload that can’t reach the server keeps the vault open (#100)', () async {
      await world.addItem('a', 'Passport');
      final controller = await opened();
      world.browser.offline = true;
      await expectLater(
        controller.refresh(),
        throwsA(isA<ViewerActionFailed>().having((e) => e.message, 'message', contains('Couldn’t reach Vaulty'))),
      );
      expect((controller.state as ViewerOpen).items.single.title, 'Passport');
      expect(world.records['u1'], hasLength(1), reason: 'the session is still there');

      world.browser.offline = false;
      await world.addItem('n', 'New thing');
      await controller.refresh();
      expect((controller.state as ViewerOpen).items, hasLength(2));
    });

    test('a reload after the phone signed it out ends the session', () async {
      final controller = await opened();
      world.records['u1']!.clear();
      await controller.refresh();
      expect((controller.state as ViewerEnded).reason, EndReason.removed);
    });

    test('says it didn’t work when the connection drops while opening', () async {
      final controller = await started();
      world.browser.offline = true;
      await WebApproval.approve('u1', (controller.state as ViewerShowingCode).code);
      await settle();
      expect((controller.state as ViewerEnded).reason, EndReason.failed);
    });

    test('a change that went through shows, even if the reload after it fails (#100)', () async {
      await world.addItem('a', 'Passport', details: 'Old');
      final controller = await opened();
      List<Memory> items() => (controller.state as ViewerOpen).items;

      world.browser.offlineAfterPut = true;
      await controller.save(items().single.copyWith(rawContent: 'New'));
      expect(items().single.rawContent, 'New');
      expect(controller.versionOf('a'), 2);

      // The next change starts from the one just saved, not from the old one.
      world.browser.offline = false;
      await controller.save(items().single.copyWith(rawContent: 'Newer'), baseVersion: 2);
      expect((await world.open(world.stored['a']!)).memory.rawContent, 'Newer');

      world.browser.offline = false;
      final added = controller.blank().copyWith(title: 'Library card');
      await controller.save(
        added,
        add: [NewPhoto(bytes: Uint8List(900), mimeType: 'image/jpeg')],
      );
      expect(items().map((m) => m.title), ['Library card', 'Passport']);
      expect((controller.state as ViewerOpen).photos[added.id], hasLength(1));

      world.browser.offline = false;
      await controller.save(items().last.copyWith(isArchived: true));
      expect(items().map((m) => m.title), ['Library card']);

      world.browser.offline = false;
      await controller.delete(added.id);
      expect(items(), isEmpty);
      expect((controller.state as ViewerOpen).photos, isEmpty);
    });

    test('a conflict it can’t read keeps what was typed, and doesn’t end the session', () async {
      await world.addItem('a', 'Passport', details: 'Old');
      final controller = await opened();
      final m = (controller.state as ViewerOpen).items.single;
      await world.addItem('a', 'Passport', details: 'From the phone', version: 2);
      world.browser.offlineAfterPut = true;
      await expectLater(
        controller.save(m.copyWith(rawContent: 'From the browser')),
        throwsA(isA<ViewerActionFailed>().having((e) => e.changedElsewhere, 'changedElsewhere', isFalse)),
      );
      expect(controller.state, isA<ViewerOpen>());
      expect((await world.open(world.stored['a']!)).memory.rawContent, 'From the phone');
    });

    test('once the phone signs it out, a save fails and the session ends', () async {
      final controller = await opened();
      final linkId = world.browser.me!;
      world.records['u1']!.removeWhere((s) => s.linkId == linkId);
      await expectLater(
        controller.save(controller.blank().copyWith(title: 'Too late')),
        throwsA(isA<ViewerActionFailed>().having((e) => e.message, 'message', 'This session has ended.')),
      );
      expect(controller.state, isA<ViewerEnded>());
      expect(world.stored, isEmpty);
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
      await expectLater(
        world.browser.items('u1'),
        throwsA(isA<ViewerSessionGone>()),
        reason: 'the rules refuse it now',
      );
    });

    test('ends on its own when the session runs out', () async {
      await world.addItem('a', 'Passport');
      final controller = await started();
      // As if approved almost an hour ago.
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

    Future<ViewerController> pump(WidgetTester tester, {Size size = const Size(1280, 1600)}) async {
      final controller = ViewerController(server: world.browser, enabled: true, label: 'Browser on a Mac');
      addTearDown(controller.dispose);
      tester.view.physicalSize = size;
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
      expect(find.text('Go to You, then Account, then Open on a computer.'), findsOneWidget);
      expect(find.text('Your phone should say “Browser on a Mac”.'), findsOneWidget);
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

    testWidgets('shows the vault, hides sensitive details until asked, and searches', (tester) async {
      await tester.runAsync(() async {
        await world.addItem('a', 'Passport', details: 'Number P123');
        await world.addItem('b', 'Bike lock code', details: '4711', sensitive: true);
      });
      final controller = await pump(tester);
      await approve(tester, controller);

      expect(find.text('Your vault'), findsOneWidget);
      expect(find.text('Passport'), findsOneWidget);

      await tester.tap(find.text('Bike lock code'));
      await tester.pump();
      expect(find.text('4711'), findsNothing);
      await tester.tap(find.text('Show'));
      await tester.pump();
      // In the row and in the details panel.
      expect(find.text('4711'), findsWidgets);

      await tester.enterText(find.byType(TextField), 'pass');
      await tester.pump();
      expect(find.text('Passport'), findsOneWidget);
      expect(find.text('Bike lock code'), findsNothing);
    });

    testWidgets('files of a hidden item stay covered, and aren’t fetched, until asked', (tester) async {
      await tester.runAsync(
        () => world.addItem('a', 'Flat', sensitive: true, photo: _pixel, pdf: (Uint8List(900), 'Lease 2026.pdf')),
      );
      final controller = await pump(tester);
      await approve(tester, controller);
      final semantics = tester.ensureSemantics();
      await tester.tap(find.text('Flat'));
      await settle(tester);

      expect(find.textContaining('Lease'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('Lease')), findsNothing);
      expect(find.bySemanticsLabel('Hidden photo. Show'), findsOneWidget);
      expect(world.photoReads, isEmpty, reason: 'nothing of either is downloaded');

      await tester.tap(find.bySemanticsLabel('Hidden PDF. Show'));
      await settle(tester);
      expect(find.byType(PdfTile), findsOneWidget);
      expect(find.bySemanticsLabel('PDF, Lease 2026.pdf'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('^Hidden')), findsNothing);
      semantics.dispose();
    });

    testWidgets('an open PDF or photo closes with the session, even while it loads', (tester) async {
      for (final (what, loading) in [('a PDF', false), ('a PDF still loading', true), ('a photo', false)]) {
        world = _World();
        await tester.runAsync(
          () => what == 'a photo'
              ? world.addItem('a', 'Flat', photo: _pixel)
              : world.addItem('a', 'Flat', pdf: (Uint8List(900), 'Lease.pdf')),
        );
        final controller = await pump(tester);
        await approve(tester, controller);
        // Drawing pages needs PDFium, so the page here is the one that says
        // the PDF didn't load. It holds the same place.
        if (what != 'a photo') world.photos.clear();
        if (loading) world.photoGate = Completer<void>();
        await tester.tap(find.text('Flat'));
        await settle(tester);
        await tester.tap(what == 'a photo' ? find.byType(Image) : find.byType(PdfTile));
        await settle(tester);
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(Dialog), findsOneWidget, reason: what);

        await tester.runAsync(() => WebApproval.revoke('u1', world.browser.me!));
        await settle(tester);
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(Dialog), findsNothing, reason: what);
        expect(find.text('Your phone signed this computer out'), findsOneWidget, reason: what);
        world.photoGate?.complete();
        await settle(tester);
        expect(tester.takeException(), isNull, reason: what);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('an item typed too late closes with the session, and leaves the page that says so', (tester) async {
      final controller = await pump(tester);
      await approve(tester, controller);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('say')), 'Home wifi password is sunshine22');
      await tester.pump();
      // Signed out, and the save is what finds out.
      world.records['u1']!.clear();
      await tester.tap(find.text('Save to vault'));
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Just say it.'), findsNothing);
      expect(find.text('Your phone signed this computer out'), findsOneWidget);
      expect(world.stored, isEmpty);
      await tester.pump(const Duration(seconds: 10)); // The message goes again.
      await tester.pumpAndSettle();
    });

    testWidgets('adds, edits and deletes an item from the page', (tester) async {
      final controller = await pump(tester);
      await approve(tester, controller);

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit the details instead'));
      await tester.pumpAndSettle();
      expect(find.text('New item'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('title')), 'Gym locker');
      await tester.enterText(find.byKey(const ValueKey('notes')), 'Locker 17');
      await tester.enterText(find.byKey(const ValueKey('people')), 'Mom');
      await tester.tap(find.text('Save to vault'));
      await settle(tester);
      await tester.pumpAndSettle();
      // Saved, and picked: in the list and in the details panel.
      expect(find.text('Gym locker'), findsWidgets);
      final added = world.stored.values.single;
      final read = await tester.runAsync(() => world.open(added));
      expect(read!.memory.rawContent, 'Locker 17');
      expect(read.memory.tags.single.name, 'Mom');

      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(find.text('Edit Gym locker'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('notes')), 'Locker 18');
      await tester.tap(find.text('Save changes'));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(world.stored[added.id]!.version, 2);
      expect(find.text('Locker 18'), findsWidgets, reason: 'the details stay open with the new notes');

      await tester.tap(find.byTooltip('Delete this item'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await settle(tester);
      await tester.pumpAndSettle();
      expect(world.stored[added.id]!.deleted, isTrue);
      expect(find.text('Gym locker'), findsNothing);
    });

    testWidgets('says so when a reload can’t reach the server, and keeps the vault (#100)', (tester) async {
      await tester.runAsync(() => world.addItem('a', 'Gym locker'));
      final controller = await pump(tester);
      await approve(tester, controller);
      world.browser.offline = true;
      await tester.tap(find.text('Refresh'));
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('Couldn’t reach Vaulty'), findsOneWidget);
      expect(find.text('Gym locker'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10)); // The message goes again.
      await tester.pumpAndSettle();
    });

    testWidgets('asks before leaving the editor with something unsaved (#101)', (tester) async {
      await tester.runAsync(() => world.addItem('a', 'Gym locker', details: 'Locker 17'));
      final controller = await pump(tester);
      await approve(tester, controller);
      Future<void> edit() async {
        await tester.tap(find.text('Gym locker').first);
        await tester.pump();
        await tester.tap(find.text('Edit'));
        await tester.pumpAndSettle();
        expect(find.text('Edit Gym locker'), findsOneWidget);
      }

      const question = 'Discard your changes?';
      await edit();
      await tester.tap(find.text('Radar'));
      await tester.pumpAndSettle();
      expect(find.text(question), findsNothing, reason: 'nothing was changed');
      expect(find.text('Edit Gym locker'), findsNothing);
      await tester.tap(find.text('Vault'));
      await tester.pumpAndSettle();

      for (final way in ['Vault', 'Radar', 'Documents', 'Sign out']) {
        await edit();
        await tester.enterText(find.byKey(const ValueKey('notes')), 'Locker 18');
        await tester.pump();
        await tester.tap(find.text(way));
        await tester.pumpAndSettle();
        expect(find.text(question), findsOneWidget, reason: way);
        await tester.tap(find.text('Cancel').last);
        await tester.pumpAndSettle();
        expect(find.text('Locker 18'), findsOneWidget, reason: '$way: what was typed is still there');

        await tester.tap(find.text(way));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Discard'));
        await settle(tester);
        await tester.pumpAndSettle();
        expect(find.text('Edit Gym locker'), findsNothing, reason: way);
        if (way == 'Sign out') break;
        await tester.tap(find.text('All').first);
        await tester.pumpAndSettle();
      }
      expect(find.text('You’re signed out'), findsOneWidget);
      expect(world.stored['a']!.version, 1);
    });

    testWidgets('keeps what was typed when the window gets narrower or wider (#101)', (tester) async {
      await tester.runAsync(() => world.addItem('a', 'Gym locker', details: 'Locker 17'));
      final controller = await pump(tester);
      await approve(tester, controller);
      await tester.tap(find.text('Gym locker'));
      await tester.pump();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('notes')), 'Locker 18');
      for (final width in [800.0, 1280.0]) {
        tester.view.physicalSize = Size(width, 1600);
        await tester.pumpAndSettle();
        expect(find.text('Locker 18'), findsOneWidget, reason: '$width wide');
        expect(find.text('Changes not saved yet'), findsOneWidget, reason: '$width wide');
      }
    });

    testWidgets('asks before closing “Just say it” with something typed (#101)', (tester) async {
      final controller = await pump(tester);
      await approve(tester, controller);
      Future<void> add([String text = '']) async {
        await tester.tap(find.text('Add'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const ValueKey('say')), text);
        await tester.pump();
      }

      final ways = <String, Future<void> Function()>{
        'a click outside': () => tester.tapAt(const Offset(4, 4)),
        'Escape': () => tester.sendKeyEvent(LogicalKeyboardKey.escape),
        'the ✕': () => tester.tap(find.byTooltip('Close')),
      };
      for (final MapEntry(key: way, value: close) in ways.entries) {
        await add();
        await close();
        await tester.pumpAndSettle();
        expect(find.text('Just say it.'), findsNothing, reason: '$way: nothing typed, so it just closes');

        await add('Gym locker is 17');
        await close();
        await tester.pumpAndSettle();
        expect(find.text('Discard your changes?'), findsOneWidget, reason: way);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.text('Gym locker is 17'), findsOneWidget, reason: '$way: still there');
        await close();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Discard'));
        await tester.pumpAndSettle();
        expect(find.text('Just say it.'), findsNothing, reason: way);
      }
      expect(world.stored, isEmpty);
    });

    testWidgets('a save that lands while it asks whether to leave closes both', (tester) async {
      final controller = await pump(tester);
      await approve(tester, controller);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('say')), 'Gym locker is 17');
      await tester.pump();
      world.browser.putGate = Completer<void>();
      await tester.tap(find.text('Save to vault'));
      await settle(tester);
      await tester.tapAt(const Offset(4, 4));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Leave before it’s saved?'), findsOneWidget);
      world.browser.putGate!.complete();
      await settle(tester);
      await tester.pumpAndSettle();
      expect(find.text('Leave before it’s saved?'), findsNothing);
      expect(find.text('Just say it.'), findsNothing);
      expect(world.stored, hasLength(1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('closes the editor when a phone changed the item first, so it can’t be saved over', (tester) async {
      await tester.runAsync(() => world.addItem('a', 'Gym locker', details: 'Locker 17'));
      final controller = await pump(tester);
      await approve(tester, controller);

      await tester.tap(find.text('Gym locker'));
      await tester.pump();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => world.addItem('a', 'Gym locker', details: 'Locker 20', version: 2));
      await tester.enterText(find.byKey(const ValueKey('notes')), 'Locker 18');
      await tester.tap(find.text('Save changes'));
      await settle(tester);
      await tester.pumpAndSettle();

      expect(find.text('Edit Gym locker'), findsNothing, reason: 'the out-of-date editor closed');
      expect(world.stored['a']!.version, 2);
      final read = await tester.runAsync(() => world.open(world.stored['a']!));
      expect(read!.memory.rawContent, 'Locker 20');
      expect(find.text('Locker 20'), findsWidgets, reason: 'the page shows the phone’s version');
    });

    testWidgets('adds an item from one typed line', (tester) async {
      final controller = await pump(tester);
      await approve(tester, controller);

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(find.text('Start typing and you’ll see how it’s saved.'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('say')), 'Home wifi password is sunshine22');
      await tester.pump();
      expect(find.text('Start typing and you’ll see how it’s saved.'), findsNothing, reason: 'the preview filled in');
      await tester.tap(find.text('Save to vault'));
      await settle(tester);
      await tester.pumpAndSettle();

      final read = await tester.runAsync(() => world.open(world.stored.values.single));
      expect(read!.memory.rawContent, 'Home wifi password is sunshine22');
      expect(read.memory.title, isNotEmpty);
      expect(find.text('Just say it.'), findsNothing, reason: 'the dialog closed');
      expect(find.text(read.memory.title), findsWidgets, reason: 'the new item is picked');
    });

    testWidgets('files dropped on the vault start a new item, and more can join it', (tester) async {
      final page = _DroppedFiles();
      PageFiles.instance = page;
      final controller = await pump(tester);
      expect(page.onFiles, isNull, reason: 'nothing is taken before the vault is open');
      await approve(tester, controller);

      page.onHover!(true);
      await tester.pump();
      expect(find.text('Drop to add to your vault'), findsOneWidget);
      page.onHover!(false);
      await tester.pump();
      expect(find.text('Drop to add to your vault'), findsNothing);

      page.onHover!(true);
      page.onFiles!([page.file('front.png')]);
      await tester.pumpAndSettle();
      expect(find.text('Drop to add to your vault'), findsNothing);
      expect(find.text('Just say it.'), findsOneWidget);
      expect(find.text('1 file added'), findsOneWidget);

      // Now the dialog is on top, so it gets the next ones.
      page.onHover!(true);
      await tester.pump();
      expect(find.text('Drop to add to this item'), findsOneWidget);
      expect(find.text('Drop to add to your vault'), findsNothing);
      page.onFiles!([page.file('back.JPG')]);
      await tester.pumpAndSettle();
      expect(find.text('2 files added'), findsOneWidget);
      expect(find.text('Just say it.'), findsOneWidget, reason: 'no second dialog');

      // And then the editor, with the photos carried over.
      await tester.tap(find.text('Edit the details instead'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Remove this photo'), findsNWidgets(2));
      page.onFiles!([page.file('receipt.webp')]);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Remove this photo'), findsNWidgets(3));
      expect(find.text('Just say it.'), findsNothing);

      await tester.enterText(find.byKey(const ValueKey('title')), 'Library card');
      await tester.tap(find.text('Save to vault'));
      await settle(tester);
      await tester.pumpAndSettle();
      final read = await tester.runAsync(() => world.open(world.stored.values.single));
      expect(read!.memory.title, 'Library card');
      expect(read.photos.map((p) => p.mimeType), ['image/png', 'image/jpeg', 'image/webp']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('files that can’t be kept are turned away without being read', (tester) async {
      final page = _DroppedFiles();
      PageFiles.instance = page;
      final controller = await pump(tester);
      await approve(tester, controller);

      page.onFiles!([page.file('setup.exe'), page.file('huge.pdf', size: PhotoSync.maxPhotoBytes + 1)]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('One file is over 25 MB'), findsOneWidget);
      expect(find.textContaining('Only PDFs and JPG, PNG, WebP or GIF'), findsOneWidget);
      expect(find.text('Just say it.'), findsNothing, reason: 'there’s nothing to add');
      expect(page.read, isEmpty);

      await tester.pump(const Duration(seconds: 10));

      // Its name says PDF, but it's a picture.
      page.onFiles!([page.file('policy.pdf')]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('isn’t really a PDF'), findsOneWidget);
      expect(find.text('Just say it.'), findsNothing);

      // One that can't be opened, like a folder, doesn't stop the others.
      page.onFiles!([page.file('broken.png', broken: true), page.file('ok.png')]);
      await tester.pumpAndSettle();
      expect(find.text('1 file added'), findsOneWidget);
      // Said in the window: a toast would be behind it.
      Finder inWindow(String text) => find.descendant(of: find.byType(Dialog), matching: find.textContaining(text));
      expect(inWindow('One file couldn’t be opened.'), findsOneWidget);
      page.onFiles!([page.file('huge.pdf', size: PhotoSync.maxPhotoBytes + 1)]);
      await tester.pumpAndSettle();
      expect(inWindow('One file is over 25 MB'), findsOneWidget);

      // A real one joins it, under its own name.
      page.onFiles!([page.file('policy.pdf', bytes: Uint8List.fromList('%PDF-1.7 x'.codeUnits))]);
      await tester.pumpAndSettle();
      expect(find.text('2 files added'), findsOneWidget);
      expect(inWindow('over 25 MB'), findsNothing);

      // So is why it couldn't be saved.
      await tester.enterText(find.byKey(const ValueKey('say')), 'Library card');
      await tester.pump();
      world.browser.offline = true;
      await tester.tap(find.text('Save to vault'));
      await settle(tester);
      expect(inWindow('Couldn’t reach Vaulty'), findsOneWidget);
      world.browser.offline = false;

      await tester.tap(find.text('Edit the details instead'));
      await tester.pumpAndSettle();
      expect(find.text('policy.pdf'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('dropped files are left alone while a question is open, and after signing out', (tester) async {
      final page = _DroppedFiles();
      PageFiles.instance = page;
      await tester.runAsync(() => world.addItem('w', 'Home wifi'));
      final controller = await pump(tester);
      await approve(tester, controller);
      await tester.tap(find.text('Home wifi').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete this item'));
      await tester.pumpAndSettle();
      expect(find.text('Delete “Home wifi”?'), findsOneWidget);
      page.onFiles!([page.file('front.png')]);
      await tester.pumpAndSettle();
      expect(find.text('Just say it.'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.runAsync(controller.signOut);
      await tester.pumpAndSettle();
      expect(page.onFiles, isNull, reason: 'the page stopped listening');
    });

    testWidgets('radar groups dated items, and renews and archives them', (tester) async {
      final today = DateUtils.dateOnly(DateTime.now());
      await tester.runAsync(() async {
        await world.addItem('g', 'Gym pass', expiry: today.subtract(const Duration(days: 3)));
        await world.addItem(
          'c',
          'Car insurance',
          expiry: today.add(const Duration(days: 10)),
          category: MemoryCategory.expiryDoc,
        );
        await world.addItem('n', 'Shoe size', details: 'EU 43');
      });
      final controller = await pump(tester);
      await approve(tester, controller);
      expect(find.text('One thing is overdue, and one is due in the next two weeks.'), findsOneWidget);

      await tester.tap(find.text('Radar'));
      await tester.pumpAndSettle();
      expect(find.text('OVERDUE'), findsOneWidget);
      expect(find.text('NEXT 2 WEEKS'), findsOneWidget);
      expect(find.text('Shoe size'), findsNothing, reason: 'only dated items are on the radar');

      // Renew the overdue pass for a year from its old date.
      await tester.tap(find.text('Renewed').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('1 year'));
      await settle(tester);
      await tester.pumpAndSettle();
      final renewed = await tester.runAsync(() => world.open(world.stored['g']!));
      final old = today.subtract(const Duration(days: 3));
      expect(renewed!.memory.expiryDate, DateTime(old.year + 1, old.month, old.day));
      expect(world.stored['g']!.version, 2);

      await tester.tap(find.byTooltip('Archive Car insurance'));
      await settle(tester);
      await tester.pumpAndSettle();
      final archived = await tester.runAsync(() => world.open(world.stored['c']!));
      expect(archived!.memory.isArchived, isTrue);
      expect(find.text('Car insurance'), findsNothing);

      await tester.tap(find.text('Undo'));
      await settle(tester);
      await tester.pumpAndSettle();
      final back = await tester.runAsync(() => world.open(world.stored['c']!));
      expect(back!.memory.isArchived, isFalse);
      expect(find.text('Car insurance'), findsOneWidget);
    });

    testWidgets('a passport counts down to when it should be renewed', (tester) async {
      final today = DateUtils.dateOnly(DateTime.now());
      // Late: a passport with under six months left, whatever the day is.
      final late = DateTime(today.year, today.month, today.day + 120);
      // Six months on from the first of the month after next.
      final by = DateTime(today.year, today.month + 2);
      final ahead = DateTime(by.year, by.month + 6);
      await tester.runAsync(() async {
        await world.addItem('p', 'Passport', expiry: ahead, category: MemoryCategory.expiryDoc);
        await world.addItem('m', 'Mom’s passport', expiry: late, category: MemoryCategory.expiryDoc);
        await world.addItem('l', 'Driving licence', expiry: late, category: MemoryCategory.expiryDoc);
      });
      final controller = await pump(tester);
      await approve(tester, controller);
      expect(find.text('${daysBetween(today, by)}d to renew'), findsWidgets);
      expect(find.text('Renew now'), findsNWidgets(2), reason: 'in Coming up, and in the list');
      expect(find.text('120'), findsOneWidget, reason: 'the licence counts days');

      await tester.tap(find.text('Passport').last);
      await tester.pumpAndSettle();
      expect(find.text('Renew by ${webDate(by)}  ·  Expires ${webDate(ahead)}'), findsWidgets);
      expect(find.text('Many countries want 6 months left on a passport.'), findsOneWidget);
      expect(
        find.text('Your phone reminds you 9 months before and 6 months before, and closer to the date.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Radar'));
      await tester.pumpAndSettle();
      expect(find.text('RENEW NOW'), findsOneWidget);
      expect(find.text('LATER'), findsOneWidget, reason: 'the licence isn’t hurried');
      expect(tester.takeException(), isNull);
    });

    testWidgets('typing a passport shows when to renew it before it’s saved', (tester) async {
      final controller = await pump(tester);
      await approve(tester, controller);
      final year = DateTime.now().year + 3;

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('say')), 'Passport expires 5 Oct $year');
      await tester.pump();
      expect(find.text('Renewal'), findsOneWidget);
      expect(find.text('Renew by 5 Apr $year. Many countries want 6 months left on a passport.'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('say')), 'Car insurance expires 5 Oct $year');
      await tester.pump();
      expect(find.text('Renewal'), findsNothing);
    });

    testWidgets('an example answers "type something first"', (tester) async {
      final controller = await pump(tester);
      await approve(tester, controller);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.text('Type what you want to keep first.'), findsOneWidget);
      await tester.tap(find.text('Car insurance renews 4 Feb #car'));
      await tester.pump();
      expect(find.text('Type what you want to keep first.'), findsNothing);
    });

    testWidgets('fits a phone-sized window', (tester) async {
      await tester.runAsync(() async {
        await world.addItem('a', 'Passport', details: 'Number P123');
        await world.addItem('b', 'Bike lock code', details: '4711', sensitive: true);
      });
      final controller = await pump(tester, size: const Size(390, 844));
      expect(find.byType(QrImageView), findsOneWidget);
      await approve(tester, controller);

      expect(find.text('Your vault'), findsOneWidget);
      expect(find.text('Sign out'), findsOneWidget);
      await tester.tap(find.text('Passport'));
      await tester.pump();
      expect(find.text('Edit'), findsOneWidget, reason: 'the details open under the row');
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(find.text('Edit Passport'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Radar'));
      await tester.pumpAndSettle();
      expect(find.text('Everything with a date, most urgent first.'), findsOneWidget);
    });

    testWidgets('signing out leaves a way to start again', (tester) async {
      final controller = await pump(tester);
      await approve(tester, controller);
      await tester.tap(find.text('Sign out'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      expect(find.text('You’re signed out'), findsOneWidget);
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
      // Only the first letter is lowered: "a Mac", not "a mac" (#28).
      expect(find.text('Let browser on a Mac open your vault?'), findsOneWidget);
      await tester.tap(find.text('Approve'));
      await settle(tester);
      expect(world.records['u1'], hasLength(1));
      expect(find.text('Browser on a Mac'), findsOneWidget);
      // A screen reader hears the browser and its time together, and reaches
      // Sign out as its own button (#43).
      final semantics = tester.ensureSemantics();
      final row = tester.getSemantics(find.text('Browser on a Mac'));
      expect(row.label, startsWith('Browser on a Mac'));
      expect(row.label, contains('Until'));
      expect(row.label, isNot(contains('Sign out')));
      final button = tester.getSemantics(find.text('Sign out'));
      expect(button.label, 'Sign out');
      expect(button.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      semantics.dispose();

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

/// A photo of one pixel.
final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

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

/// Files dropped on the page, without a browser.
class _DroppedFiles implements PageFiles {
  ValueChanged<bool>? onHover;
  ValueChanged<List<PageFile>>? onFiles;
  final read = <String>[];

  PageFile file(String name, {int? size, bool broken = false, Uint8List? bytes}) => PageFile(
    name: name,
    size: size ?? (bytes ?? _pixel).length,
    read: () async {
      read.add(name);
      if (broken) throw StateError('not a file');
      return bytes ?? _pixel;
    },
  );

  @override
  void start({required ValueChanged<bool> onHover, required ValueChanged<List<PageFile>> onFiles}) {
    this.onHover = onHover;
    this.onFiles = onFiles;
  }

  @override
  void stop() => onHover = onFiles = null;

  /// A real one, so it can be drawn.
  static final _pixel = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
  );
}

/// The server and one phone, in memory, following firestore.rules: a code is
/// answered once, within its window, and a browser reads items only while its
/// session record exists and hasn't expired.
class _World implements WebSessionServer, ItemServer {
  _World() {
    WebApproval.server = this;
    WebApproval.vaultKey = (uid) async => uid == 'u1' ? vaultKey : null;
    WebApproval.clock = DateTime.now;
  }

  final vaultKey = VaultCrypto.newKey();
  final DateTime now = DateTime.now();
  final stored = <String, RemoteItem>{};
  final photos = <String, Uint8List>{};

  /// The photos and PDFs the website asked for.
  final photoReads = <String>[];

  /// Holds those requests back until it completes.
  Completer<void>? photoGate;

  /// The version the last write said it replaced.
  int? lastPrevious;
  final links = <String, _Link>{};
  final records = <String, List<WebSession>>{};
  final _sessionEvents = StreamController<void>.broadcast();
  final _linkEvents = StreamController<void>.broadcast();
  var _ids = 0;

  /// The website's side of the server.
  late final browser = _Browser(this);

  String nextId(String kind) => '${kind}Id${++_ids}';

  /// An item as a phone saves it, with [photo] uploaded the way a phone does.
  Future<void> addItem(
    String id,
    String title, {
    String details = '',
    bool sensitive = false,
    int version = 1,
    Uint8List? photo,
    (Uint8List, String)? pdf,
    DateTime? expiry,
    MemoryCategory category = MemoryCategory.staticFact,
  }) async {
    final key = VaultCrypto.newKey();
    final refs = <PhotoRef>[];
    Future<void> upload(Uint8List bytes, String mimeType, [String? name]) async {
      final photoId = nextId('photo');
      final photoKey = VaultCrypto.newKey();
      photos[photoId] = await VaultCrypto.sealPhoto(bytes, photoKey, uid: 'u1', photoId: photoId);
      refs.add(PhotoRef(id: photoId, mimeType: mimeType, key: photoKey, size: photos[photoId]!.length, name: name));
    }

    if (photo != null) await upload(photo, 'image/jpeg');
    if (pdf case (final bytes, final name)) await upload(bytes, Attachment.pdfType, name);
    final memory = Memory(
      id: id,
      title: title,
      rawContent: details,
      isSensitive: sensitive,
      expiryDate: expiry,
      category: category,
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
    );
    stored[id] = RemoteItem(
      id: id,
      version: version,
      keyBox: await VaultCrypto.sealItemKey(key, vaultKey, uid: 'u1', itemId: id),
      box: await VaultCrypto.sealItem(
        ItemSync.encode(memory, photos: refs),
        key,
        uid: 'u1',
        itemId: id,
        itemVersion: version,
      ),
    );
  }

  /// An item read as a phone reads it, with its vault key.
  Future<({Memory memory, Uint8List itemKey, List<PhotoRef> photos, ConflictMark? conflict})> open(RemoteItem r) async {
    final itemKey = await VaultCrypto.openItemKey(r.keyBox!, vaultKey, uid: 'u1', itemId: r.id);
    final item = ItemSync.decodeItem(
      await VaultCrypto.openItem(r.box!, itemKey, uid: 'u1', itemId: r.id, itemVersion: r.version),
    )!;
    return (memory: item.memory, itemKey: itemKey, photos: item.photos, conflict: item.conflict);
  }

  /// A write that follows firestore.rules: the version goes up by one.
  void write(RemoteItem item, int? previousVersion) {
    if (stored[item.id]?.version != previousVersion || item.version != (previousVersion ?? 0) + 1) {
      throw ItemConflict(item.id);
    }
    lastPrevious = previousVersion;
    stored[item.id] = item;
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

  /// The connection is down: nothing reaches the server.
  bool offline = false;

  /// The connection drops as soon as the next write is through.
  bool offlineAfterPut = false;

  /// Holds a write back until it completes.
  Completer<void>? putGate;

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
    if (offline) throw const ViewerServerError('Couldn’t reach Vaulty. Check your connection and try again.');
    if (me == null || !world.sessionOpen(uid, me!)) throw const ViewerSessionGone();
    return world.stored.values.toList();
  }

  @override
  Future<void> put(String uid, RemoteItem item, {required int? previousVersion}) async {
    if (offline) throw const ViewerServerError('Couldn’t reach Vaulty. Check your connection and try again.');
    if (me == null || !world.sessionOpen(uid, me!)) throw const ViewerSessionGone();
    await putGate?.future;
    try {
      world.write(item, previousVersion);
    } finally {
      if (offlineAfterPut) offline = true;
    }
  }

  @override
  Future<void> putPhoto(String uid, String photoId, Uint8List sealed) async {
    if (me == null || !world.sessionOpen(uid, me!)) throw const ViewerSessionGone();
    if (world.photos.containsKey(photoId)) throw const ViewerSessionGone();
    world.photos[photoId] = sealed;
  }

  @override
  Future<Uint8List?> photo(String uid, String photoId, {required int maxBytes}) async {
    if (me == null || !world.sessionOpen(uid, me!)) throw const ViewerSessionGone();
    world.photoReads.add(photoId);
    await world.photoGate?.future;
    return world.photos[photoId];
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
