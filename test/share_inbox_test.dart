import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/capture/quick_capture_screen.dart';
import 'package:vaulty/screens/capture/scan_screen.dart';
import 'package:vaulty/screens/capture/shared_items.dart';
import 'package:vaulty/screens/memory_editor_screen.dart';
import 'package:vaulty/services/ocr_service.dart';
import 'package:vaulty/services/pdf_file.dart';
import 'package:vaulty/services/photo_sync.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/share_inbox.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/common.dart';
import 'package:vaulty/widgets/splash_intro.dart';

/// Things shared from other apps: how they're laid out between the share sheet
/// and the app, and when the app opens them.
void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  // Layouts are checked with the app's own font: the test font is far wider.
  setUpAll(() async {
    final font = FontLoader('InstrumentSans');
    for (final weight in [400, 500, 600, 700]) {
      final bytes = File('assets/fonts/InstrumentSans-$weight.ttf').readAsBytesSync();
      font.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await font.load();
  });

  group('What the share sheet leaves', () {
    test('is read back as it was shared', () {
      final share = Share.decode(
        'a',
        layOut(
          text: ' Policy attached ',
          files: [
            ('image/jpeg', 'front.jpg', [1, 2, 3]),
            ('application/pdf', null, [4, 5]),
          ],
          refused: ['pdfTooBig', 'something new'],
        ),
      );
      expect(share.text, 'Policy attached');
      expect(
        share.files.map((f) => (f.type, f.name, f.bytes.toList(), f.isPdf)).toList().toString(),
        [
          ('image/jpeg', 'front.jpg', [1, 2, 3], false),
          ('application/pdf', null, [4, 5], true),
        ].toString(),
      );
      expect(share.refused, {ShareRefusal.pdfTooBig}, reason: 'a reason from a newer build is skipped');
      expect(share.notice, contains('25 MB'));
      expect(share.isEmpty, isFalse);
    });

    test('is refused when it’s damaged, never read past its end', () {
      final whole = layOut(
        text: 'x',
        files: [
          ('image/jpeg', null, [1, 2, 3]),
        ],
      );
      for (var length = 0; length < whole.length; length++) {
        expect(
          () => Share.decode('a', whole.sublist(0, length)),
          throwsA(anyOf(isA<FormatException>(), isA<TypeError>())),
          reason: 'cut to $length bytes',
        );
      }
      expect(() => Share.decode('a', layOut(version: 2)), throwsFormatException);
      expect(() => Share.decode('a', layOut(sizes: [-1])), throwsFormatException);
      expect(() => Share.decode('a', layOut(sizes: [1 << 40])), throwsFormatException);
    });

    test('says why something was left out', () {
      String? notice(Set<ShareRefusal> why) => Share(id: 'a', refused: why).notice;
      expect(notice({}), isNull);
      expect(notice({ShareRefusal.tooMany}), contains('too much'));
      expect(notice({ShareRefusal.unreadable}), contains('couldn’t be opened'));
      expect(notice({ShareRefusal.unsupported}), contains('couldn’t be opened'));
    });
  });

  group('The phone’s side', () {
    final kotlin = File('android/app/src/main/kotlin/com/apex/vaulty/vaulty/ShareActivity.kt').readAsStringSync();
    final swift = File('ios/Shared/ShareBox.swift').readAsStringSync();

    /// The value of a constant, working out "10 * 1024 * 1024".
    num constant(String source, String name) {
      final value = RegExp('\\b$name = ([0-9 *.]+)').firstMatch(source)![1]!;
      return value.split('*').map((n) => num.parse(n.trim())).reduce((a, b) => a * b);
    }

    test('keeps files the size the app does, the same on both', () {
      expect(constant(kotlin, 'MAX_PDF_BYTES'), PhotoSync.maxPhotoBytes);
      expect(constant(swift, 'maxPdfBytes'), PhotoSync.maxPhotoBytes);
      expect(constant(kotlin, 'PHOTO_SIDE'), OcrService.maxSide);
      expect(constant(swift, 'photoSide'), OcrService.maxSide);
      expect(constant(kotlin, 'PHOTO_QUALITY'), OcrService.quality);
      expect(constant(swift, 'photoQuality') * 100, OcrService.quality);
      for (final (k, s) in [('MAX_FILES', 'maxFiles'), ('MAX_TOTAL_BYTES', 'maxTotalBytes'), ('MAX_TEXT', 'maxText')]) {
        expect(constant(kotlin, k), constant(swift, s), reason: k);
      }
    });

    test('says and allows the same size as the app and the storage rules', () {
      const said = 'over ${PhotoSync.maxPhotoMb} MB, the most Vaulty can keep in one file.';
      expect(File('android/app/src/main/res/values/strings.xml').readAsStringSync(), contains(said));
      expect(File('ios/ShareExtension/ShareViewController.swift').readAsStringSync(), contains(said));
      expect(const PdfRefused(PdfRefusal.tooBig).message, contains(said));
      // One PDF of the largest size has to fit in a share.
      expect(constant(kotlin, 'MAX_TOTAL_BYTES'), greaterThan(PhotoSync.maxPhotoBytes));

      final rules = RegExp(r'request\.resource\.size <= ([0-9 *]+) \+ 41')
          .firstMatch(File('storage.rules').readAsStringSync())![1]!
          .split('*')
          .map((n) => int.parse(n.trim()))
          .reduce((a, b) => a * b);
      expect(rules + 41, PhotoSync.maxSealedBytes);
    });

    test('uses reasons the app knows', () {
      final said = {
        for (final m in RegExp(r'(?:Refused\(|refused \+= )"(\w+)"').allMatches(kotlin)) m[1]!,
        ...RegExp(
          r'enum Refusal: String \{ case ([\w, ]+) \}',
        ).firstMatch(File('ios/ShareExtension/SharedThings.swift').readAsStringSync())![1]!.split(', '),
      };
      expect(said, isNotEmpty);
      expect(ShareRefusal.values.map((r) => r.name), containsAll(said));
    });

    test('says when one will never open, the way the app checks', () {
      final kotlin = File('android/app/src/main/kotlin/com/apex/vaulty/vaulty/ShareInbox.kt').readAsStringSync();
      final swift = File('ios/Runner/ShareBridge.swift').readAsStringSync();
      expect(kotlin, contains('is ShareInbox.Broken) "BROKEN" else "SHARE"'));
      expect(swift, contains('broken ? "BROKEN" : "SHARE"'));
    });

    test('never lets another app start a second Vaulty over the same vault', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      final activities = RegExp(r'<activity\b.*?</activity>', dotAll: true).allMatches(manifest).map((m) => m[0]!);
      final main = activities.singleWhere((a) => a.contains('".MainActivity"'));
      final share = activities.singleWhere((a) => a.contains('".ShareActivity"'));
      expect(main, isNot(contains('action.SEND')));
      for (final wanted in ['action.SEND"', 'action.SEND_MULTIPLE"', 'image/*', 'application/pdf', 'text/plain']) {
        expect(share, contains(wanted));
      }
      expect(share, contains('excludeFromRecents="true"'));
    });

    test('gives the iPhone extension the shared folder and nothing else', () {
      const group = 'group.com.apex.vaulty.vaulty';
      expect(swift, contains('static let group = "$group"'));
      expect(File('ios/Runner/Runner.entitlements').readAsStringSync(), contains(group));
      final extension = File('ios/ShareExtension/ShareExtension.entitlements').readAsStringSync();
      expect(extension, contains(group));
      expect(RegExp('<key>').allMatches(extension), hasLength(1), reason: 'no keychain, no sign-in');
    });

    test('embeds the extension before Flutter’s last build step, which would otherwise be a cycle', () {
      final project = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
      final phases = RegExp(
        r'97C146ED1CF9000F007C117D /\* Runner \*/ = \{.*?buildPhases = \((.*?)\);',
        dotAll: true,
      ).firstMatch(project)![1]!;
      expect(phases.indexOf('Embed Foundation Extensions'), greaterThan(0));
      expect(phases.indexOf('Embed Foundation Extensions'), lessThan(phases.indexOf('Thin Binary')));
    });
  });

  group('The inbox', () {
    test('hands over the oldest share, and throws away one it can’t open', () async {
      final inbox = _Inbox()
        ..put('1', Uint8List.fromList([9, 9, 9]))
        ..put('2', layOut(text: ''))
        ..put('3', layOut(text: 'Locker 12'));
      expect((await inbox.next())!.text, 'Locker 12');
      expect(inbox.shares.keys, ['3'], reason: 'it stays until it’s added or turned down');
    });

    test('is empty where there’s no share sheet', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      expect(await const ShareInbox().next(), isNull);
      await const ShareInbox().remove('a');
      await const ShareInbox().clear();
    });

    test('throws away what will never open, and keeps what the phone can’t read right now', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('vaulty/share');
      final removed = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'remove') removed.add(call.arguments);
        return switch ((call.method, call.arguments)) {
          ('waiting', _) => ['1', '2', '3'],
          ('read', '1') => throw PlatformException(code: 'SHARE', message: 'CocoaError'),
          ('read', '2') => throw PlatformException(code: 'BROKEN', message: 'CryptoKitError'),
          ('read', _) => layOut(text: 'Locker 12'),
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      expect((await const ShareInbox().next())!.id, '3', reason: 'neither is in the way');
      expect(removed, ['2']);
    });

    test('talks to the phone', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('vaulty/share');
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add('${call.method} ${call.arguments}');
        return switch (call.method) {
          'waiting' => ['7'],
          'read' => layOut(text: 'Hi'),
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final share = await const ShareInbox().next();
      expect((share!.id, share.text), ('7', 'Hi'));
      await const ShareInbox().remove('7');
      await const ShareInbox().clear();
      expect(calls, ['waiting null', 'read 7', 'remove 7', 'clear null']);
    });
  });

  group('Opening a share', () {
    late _Inbox inbox;
    late _Vault vault;
    late ProviderContainer container;

    setUp(() {
      inbox = _Inbox();
      ShareInbox.instance = inbox;
      vault = _Vault();
    });
    tearDown(() => ShareInbox.instance = const ShareInbox());

    Future<void> pump(WidgetTester tester, {bool lock = false, bool intro = true, bool readOnly = false}) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      container = ProviderContainer(
        overrides: [
          settingsProvider.overrideWith(() => _Settings(lock)),
          vaultProvider.overrideWith(() => vault),
          tagsProvider.overrideWith((ref) async => const <Tag>[]),
          splashDoneProvider.overrideWith(() => _Splash(intro)),
        ],
      );
      addTearDown(container.dispose);
      if (readOnly) container.read(readOnlyProvider.notifier).set(true);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: const SharedItems(child: Scaffold(body: Text('home'))),
          ),
        ),
      );
      await settle(tester);
    }

    testWidgets('short text opens where it can be typed on, and leaves once saved', (tester) async {
      inbox.put('1', layOut(text: 'Gym locker 42'));
      await pump(tester);
      expect(find.byType(QuickCaptureScreen), findsOneWidget);
      expect(find.text('Gym locker 42'), findsWidgets);
      expect(inbox.shares, isNotEmpty, reason: 'still there if the app closes now');
      expect(vault.saved, isEmpty, reason: 'nothing is saved without a look');

      await tester.tap(find.textContaining('Save').last);
      await settle(tester);
      expect(vault.saved.single.rawContent, contains('Gym locker 42'));
      expect(find.byType(QuickCaptureScreen), findsNothing);
      expect(inbox.shares, isEmpty);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('longer text is read like a document, into the editor', (tester) async {
      inbox.put(
        '1',
        layOut(
          text: 'HOME INSURANCE POLICY\nPolicy no: HX-20931\nInsured: Asha\nValid until 14 March 2031\nThank you.',
        ),
      );
      await pump(tester);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.byType(ScanScreen), findsNothing);
      final editor = tester.widget<MemoryEditorScreen>(find.byType(MemoryEditorScreen));
      expect(editor.isNew, isTrue);
      expect(editor.initial.expiryDate, DateTime(2031, 3, 14));
      expect(editor.initial.rawContent, contains('HX-20931'));

      // It's kept, and the next one waits, until the editor closes too.
      expect(inbox.shares.keys, ['1']);
      inbox.put('2', layOut(text: 'Second thing'));
      inbox.arrived!();
      await settle(tester);
      expect(find.text('Second thing'), findsNothing);

      // Closing throws the share away, so it asks first.
      await tester.tap(find.byWidgetPredicate((w) => w is VIconButton && w.label == 'Close'));
      await settle(tester);
      expect(find.text('What you shared won’t be saved.'), findsOneWidget);
      expect(inbox.shares.keys, ['1', '2']);
      await tester.tap(find.text('Discard'));
      await settle(tester);
      expect(find.byType(MemoryEditorScreen), findsNothing);
      expect(inbox.shares.keys, ['2']);
      expect(find.text('Second thing'), findsWidgets);
      expect(vault.saved, isEmpty);
    }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

    testWidgets('closing while it’s still being read asks first, and the editor waits for the answer', (tester) async {
      const text = 'HOME INSURANCE POLICY\nPolicy no: HX-20931\nInsured: Asha\nValid until 14 March 2031\nThank you.';
      // On Android the page being read goes back instead.
      final close = find.byWidgetPredicate((w) => w is VIconButton && (w.label == 'Close' || w.label == 'Back'));
      final asks = find.text('What you shared won’t be saved.');
      Future<void> closeWhileReading() async {
        for (var i = 0; i < 20 && find.byType(ScanScreen).evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(ScanScreen), findsOneWidget);
        await tester.tap(close);
        await tester.pump(const Duration(milliseconds: 20));
        // Reading ends meanwhile.
        await tester.pump(const Duration(seconds: 3));
        await settle(tester);
        expect(asks, findsOneWidget);
        expect(find.byType(MemoryEditorScreen), findsNothing);
      }

      await pump(tester);
      inbox.put('1', layOut(text: text));
      inbox.arrived!();
      await closeWhileReading();
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(asks, findsNothing);
      expect(find.byType(MemoryEditorScreen), findsOneWidget);
      expect(inbox.shares.keys, ['1']);

      await tester.tap(close);
      await settle(tester);
      await tester.tap(find.text('Discard'));
      await settle(tester);
      expect(inbox.shares, isEmpty);

      inbox.put('2', layOut(text: text));
      inbox.arrived!();
      await closeWhileReading();
      await tester.tap(find.text('Discard'));
      await settle(tester);
      expect(find.text('home'), findsOneWidget);
      expect(find.byType(ScanScreen), findsNothing);
      expect(find.byType(MemoryEditorScreen), findsNothing);
      expect(inbox.shares, isEmpty);
      expect(vault.saved, isEmpty);
    }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

    /// Opening a PDF works in the background, in real time.
    Future<void> readPdf(WidgetTester tester, Finder until) async {
      for (var i = 0; i < 50 && until.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 300));
      }
      await settle(tester);
    }

    testWidgets('a PDF that can’t be opened is left out, and what came with it is kept', (tester) async {
      final damaged = ('application/pdf', 'policy.pdf', '%PDF-1.7 and then nothing'.codeUnits);
      inbox.put(
        '1',
        layOut(text: 'HOME INSURANCE POLICY\nPolicy no: HX-20931\nValid until 14 March 2031', files: [damaged]),
      );
      await pump(tester);
      await readPdf(tester, find.byType(MemoryEditorScreen));
      final editor = tester.widget<MemoryEditorScreen>(find.byType(MemoryEditorScreen));
      expect(editor.initial.expiryDate, DateTime(2031, 3, 14));
      expect(editor.initial.attachments, isEmpty);
      expect(editor.notice, contains('left out'));
    });

    testWidgets('a PDF that can’t be opened says so on its own', (tester) async {
      inbox.put('1', layOut(files: [('application/pdf', 'policy.pdf', '%PDF-1.7 and then nothing'.codeUnits)]));
      await pump(tester);
      await readPdf(tester, find.textContaining('share it again'));
      expect(find.text('policy.pdf'), findsOneWidget);
      expect(find.textContaining('share it again'), findsOneWidget);
      expect(find.byType(MemoryEditorScreen), findsNothing);
    });

    testWidgets('waits for the lock, then opens', (tester) async {
      inbox.put('1', layOut(text: 'Gym locker 42'));
      await pump(tester, lock: true);
      expect(find.byType(QuickCaptureScreen), findsNothing);
      expect(inbox.reads, isEmpty, reason: 'it isn’t even decrypted while locked');

      container.read(unlockedProvider.notifier).set(true);
      await settle(tester);
      expect(find.byType(QuickCaptureScreen), findsOneWidget);
    });

    testWidgets('waits for the launch intro', (tester) async {
      inbox.put('1', layOut(text: 'Gym locker 42'));
      await pump(tester, intro: false);
      expect(find.byType(QuickCaptureScreen), findsNothing);
      container.read(splashDoneProvider.notifier).finish();
      await settle(tester);
      expect(find.byType(QuickCaptureScreen), findsOneWidget);
    });

    testWidgets('stays put while the vault is read-only, and opens after signing in', (tester) async {
      inbox.put('1', layOut(text: 'Gym locker 42'));
      await pump(tester, readOnly: true);
      expect(find.byType(QuickCaptureScreen), findsNothing);
      expect(find.textContaining('Sign in to add what you shared'), findsOneWidget);
      expect(inbox.shares, isNotEmpty);

      container.read(readOnlyProvider.notifier).set(false);
      await settle(tester);
      expect(find.byType(QuickCaptureScreen), findsOneWidget);
    });

    testWidgets('one after another, including one that arrives meanwhile', (tester) async {
      inbox.put('1', layOut(text: 'First thing'));
      await pump(tester);
      expect(find.text('First thing'), findsWidgets);

      inbox.put('2', layOut(text: 'Second thing'));
      inbox.arrived!();
      await settle(tester);
      expect(find.text('Second thing'), findsNothing, reason: 'the first is still being looked at');

      Navigator.of(tester.element(find.byType(QuickCaptureScreen))).pop();
      await settle(tester);
      expect(inbox.shares.keys, ['2']);
      expect(find.text('Second thing'), findsWidgets);

      Navigator.of(tester.element(find.byType(QuickCaptureScreen))).pop();
      await settle(tester);
      expect(inbox.shares, isEmpty);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('keeps offering one that was only left open when the app closed', (tester) async {
      inbox.put('1', layOut(text: 'Gym locker 42'));
      for (var launch = 1; launch <= 4; launch++) {
        await pump(tester);
        expect(find.byType(QuickCaptureScreen), findsOneWidget, reason: 'launch $launch');
        await tester.pump(const Duration(seconds: 11));
        await tester.pumpWidget(const SizedBox());
      }
      expect(inbox.shares, isNotEmpty);
    });

    testWidgets('gives up on one that keeps closing the app', (tester) async {
      inbox.put('1', layOut(text: 'Crashes the app'));
      for (var launch = 1; launch <= 2; launch++) {
        await pump(tester);
        expect(find.byType(QuickCaptureScreen), findsOneWidget, reason: 'launch $launch');
        // The app dies: nothing is popped or tidied up.
        await tester.pumpWidget(const SizedBox());
        expect(inbox.shares, isNotEmpty);
      }
      inbox.put('2', layOut(text: 'Fine'));
      await pump(tester);
      expect(inbox.shares.keys, ['2']);
      expect(find.text('Fine'), findsWidgets);
    });
  });
}

/// What ShareActivity.kt and SharedThings.swift write.
Uint8List layOut({
  String text = '',
  List<(String, String?, List<int>)> files = const [],
  List<String> refused = const [],
  int version = 1,
  List<int> sizes = const [],
}) {
  final header = utf8.encode(
    jsonEncode({
      'version': version,
      'text': text,
      'files': [
        for (final (type, name, bytes) in files) {'type': type, 'name': ?name, 'size': bytes.length},
        for (final size in sizes) {'type': 'image/jpeg', 'size': size},
      ],
      'refused': refused,
    }),
  );
  final out = BytesBuilder()
    ..add((ByteData(4)..setUint32(0, header.length)).buffer.asUint8List())
    ..add(header);
  for (final (_, _, bytes) in files) {
    out.add(bytes);
  }
  return out.toBytes();
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _Inbox extends ShareInbox {
  final Map<String, Uint8List> shares = {};
  final List<String> reads = [];
  VoidCallback? arrived;

  void put(String id, Uint8List contents) => shares[id] = contents;

  @override
  void listen(VoidCallback? onArrived) => arrived = onArrived;

  @override
  Future<List<String>> waiting() async => shares.keys.toList()..sort();

  @override
  Future<Uint8List> read(String id) async {
    reads.add(id);
    return shares[id]!;
  }

  @override
  Future<void> remove(String id) async => shares.remove(id);

  @override
  Future<void> clear() async => shares.clear();
}

class _Settings extends SettingsNotifier {
  _Settings(this.lock);

  final bool lock;

  @override
  AppSettings build() => AppSettings(onboarded: true, lockEnabled: lock);

  @override
  Future<void> change(AppSettings Function(AppSettings s) edit) async => state = edit(state);
}

class _Vault extends VaultNotifier {
  final saved = <Memory>[];

  @override
  Future<List<Memory>> build() async => const [];

  @override
  Future<void> save(Memory memory, {bool clearConflict = false}) async => saved.add(memory);
}

class _Splash extends SplashDone {
  _Splash(this.done);

  final bool done;

  @override
  bool build() => done;
}
