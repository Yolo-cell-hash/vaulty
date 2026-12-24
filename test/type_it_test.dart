import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/capture/quick_capture_screen.dart';
import 'package:vaulty/services/analytics.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/draft_store.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/common.dart';
import 'package:vaulty/widgets/flow_sheet.dart';

/// "Type it" never loses what was typed without asking (#109).
void main() {
  late Directory folder;
  File file() => File(p.join(folder.path, 'typed.draft'));

  setUp(() {
    folder = Directory.systemTemp.createTempSync('vaulty_draft');
    DraftStore.supportDirectory = () async => folder;
    AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
  });
  tearDown(() {
    DraftStore.forgetTurns();
    AttachmentStore.useKeyForTesting(null);
    folder.deleteSync(recursive: true);
  });

  group('the draft', () {
    const draft = (text: 'Locker PIN 4821', source: CaptureSource.personPage);

    test('comes back as it was, and is never readable on the phone', () async {
      await DraftStore.save(draft);
      expect(String.fromCharCodes(file().readAsBytesSync()), isNot(contains('4821')));
      expect(await DraftStore.load(), draft);
      await DraftStore.clear();
      expect(folder.listSync(), isEmpty);
      expect(await DraftStore.load(), isNull);
    });

    test('one still being written does not come back after it is cleared', () async {
      final saving = DraftStore.save(draft);
      await DraftStore.clear();
      await saving;
      expect(folder.listSync(), isEmpty);
    });

    test('one that cannot be read is dropped', () async {
      await DraftStore.save(draft);
      AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 8)));
      expect(await DraftStore.load(), isNull);
      expect(file().existsSync(), isFalse);
    });
  });

  Future<void> open(WidgetTester tester, {QuickCaptureScreen screen = const QuickCaptureScreen()}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(() => _Settings(const AppSettings(onboarded: true))),
          vaultProvider.overrideWith(() => _Vault()),
          tagsProvider.overrideWith((ref) async => const []),
          archivedProvider.overrideWith((ref) async => const []),
        ],
        child: MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => presentFlow<void>(context, AppScreen.quickCapture, (_) => screen),
              child: const Text('home'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('home'));
    await tester.pumpAndSettle();
    expect(find.byType(QuickCaptureScreen), findsOneWidget);
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  // Android goes back a page; iOS closes the sheet it's in.
  final phones = TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS});
  final close = find.byWidgetPredicate((w) => w is VIconButton && w.label == 'Close');
  final question = find.text('Discard changes?');

  testWidgets('✕ asks first', variant: phones, (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
    await tester.pumpAndSettle();

    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(question, findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Visa expires 4 May 2031'), findsOneWidget);

    await tester.tap(close);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.byType(QuickCaptureScreen), findsNothing);
    await end(tester);
  });

  testWidgets('so does Back', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(question, findsOneWidget);
    await end(tester);
  });

  testWidgets('nothing typed: it just closes', variant: phones, (tester) async {
    for (final (screen, tap) in [
      (const QuickCaptureScreen(), null),
      (const QuickCaptureScreen(initialText: ' #car', cursorAtStart: true), null),
      (const QuickCaptureScreen(), 'Home wifi password is sunshine22'),
    ]) {
      await open(tester, screen: screen);
      if (tap != null) {
        await tester.tap(find.text(tap));
        await tester.pumpAndSettle();
      }
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(find.byType(QuickCaptureScreen), findsNothing);
    }
    await end(tester);
  });

  testWidgets('the editor it hands over to asks too', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit details'));
    await tester.pumpAndSettle();
    expect(find.text('New memory'), findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(question, findsOneWidget);
    await end(tester);
  });

  testWidgets('the text is kept while the app is in the background', (tester) async {
    Future<void> go(List<AppLifecycleState> states) async {
      for (final s in states) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      // Files are written outside the test's own clock, one step at a time.
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump();
      }
    }

    const away = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
    const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];
    await open(tester);
    await go(away);
    expect(file().existsSync(), isFalse, reason: 'nothing typed');
    await go(back);

    await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
    await go(away);
    expect(file().existsSync(), isTrue);
    DraftStore.forgetTurns();
    final draft = await tester.runAsync(DraftStore.load);
    DraftStore.forgetTurns();
    expect(draft, (text: 'Visa expires 4 May 2031', source: CaptureSource.typed));
    await go(back);

    // The phone closed the app: what it opens with next time.
    await end(tester);
    DraftStore.forgetTurns();
    await open(tester, screen: QuickCaptureScreen.restored(draft!));
    expect(find.text('Visa expires 4 May 2031'), findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(question, findsOneWidget, reason: 'it is still not saved');
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    await go(const []);
    expect(file().existsSync(), isFalse);
    await end(tester);
  });

  // It waits in the share inbox until this closes, and is gone after that.
  testWidgets('something shared from another app asks too, and leaves the draft alone', variant: phones, (
    tester,
  ) async {
    Future<void> filesWritten() async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump();
      }
    }

    await tester.runAsync(() => DraftStore.save((text: 'Visa expires 4 May 2031', source: CaptureSource.typed)));
    DraftStore.forgetTurns();
    final kept = file().readAsBytesSync();
    await open(
      tester,
      screen: const QuickCaptureScreen(initialText: 'Gym locker 42', source: CaptureSource.shared),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await filesWritten();
    expect(file().readAsBytesSync(), kept, reason: 'away');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(question, findsOneWidget);
    expect(find.text('What you shared won’t be saved.'), findsOneWidget);
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.byType(QuickCaptureScreen), findsNothing);
    await filesWritten();
    expect(file().readAsBytesSync(), kept, reason: 'closed');
    await end(tester);
  });
}

class _Settings extends SettingsNotifier {
  _Settings(this._initial);

  final AppSettings _initial;

  @override
  AppSettings build() => _initial;
}

class _Vault extends VaultNotifier {
  @override
  Future<List<Memory>> build() async => const [];
}
