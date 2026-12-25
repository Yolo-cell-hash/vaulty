import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/capture/capture_sheet.dart';
import 'package:vaulty/screens/capture/quick_capture_screen.dart';
import 'package:vaulty/screens/memory_editor_screen.dart';
import 'package:vaulty/services/analytics.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/draft_store.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/common.dart';
import 'package:vaulty/widgets/flow_sheet.dart';

/// "Type it" never loses what was typed without asking (#109, #118 to #120).
void main() {
  late Directory folder;
  List<File> files() => folder.listSync().whereType<File>().toList();

  setUp(() {
    // A test that failed may have left one waiting on its clock.
    DraftStore.forgetTurns();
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
    const draft = TypedDraft(id: 'typed-1', text: 'Locker PIN 4821', source: CaptureSource.personPage);

    test('comes back as it was, and is never readable on the phone', () async {
      await DraftStore.save(draft);
      expect(String.fromCharCodes(files().single.readAsBytesSync()), isNot(contains('4821')));
      final back = (await DraftStore.load())!;
      expect((back.id, back.text, back.source, back.item), (draft.id, draft.text, draft.source, null));
      await DraftStore.clear(draft.id);
      expect(folder.listSync(), isEmpty);
      expect(await DraftStore.load(), isNull);
    });

    test('one still being written does not come back after it is cleared', () async {
      final saving = DraftStore.save(draft);
      await DraftStore.clear(draft.id);
      await saving;
      expect(folder.listSync(), isEmpty);
    });

    test('one whose item was saved is dropped, and the next one opens', () async {
      final now = DateTime(2026, 12, 25);
      await DraftStore.save(draft);
      await DraftStore.save(const TypedDraft(id: 'typed-2', itemId: 'm2', text: 'Saved as text'));
      await DraftStore.save(
        TypedDraft(
          id: 'typed-3',
          item: Memory(id: 'm3', title: 'Saved', createdAt: now, updatedAt: now),
        ),
      );
      final asked = <String>[];
      Future<bool> saved(String id) async {
        asked.add(id);
        return true;
      }

      expect((await DraftStore.load(saved: saved))?.text, draft.text);
      expect(asked, unorderedEquals(['m2', 'm3']));
      expect(files(), hasLength(1));
      // The vault can't be asked: it waits for the next time.
      await DraftStore.save(const TypedDraft(id: 'typed-4', itemId: 'm4', text: 'Locked'));
      expect(await DraftStore.load(saved: (_) async => throw StateError('locked')), isNull);
      expect(files(), hasLength(2));
    });

    test('one that cannot be read is dropped, and the next one opens', () async {
      await DraftStore.save(draft);
      File(p.join(folder.path, 'typed-2.draft')).writeAsBytesSync([1, 2, 3]);
      expect((await DraftStore.load())?.text, draft.text);
      expect(files(), hasLength(1));
      AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 8)));
      expect(await DraftStore.load(), isNull);
      expect(files(), isEmpty);
    });

    test('one is kept when the key store does not answer', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await DraftStore.save(draft);
      AttachmentStore.useKeyForTesting(null);
      const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(storage, (_) async => throw PlatformException(code: 'locked'));
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      expect(await DraftStore.load(), isNull);
      AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
      expect((await DraftStore.load())?.text, draft.text);
    });

    test('each has its own: the last one kept comes first, and clearing it leaves the other (#118)', () async {
      await DraftStore.save(draft);
      await DraftStore.save(const TypedDraft(id: 'typed-0', text: 'Kept later'));
      File(p.join(folder.path, 'typed-1.draft')).setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
      expect((await DraftStore.load())?.text, 'Kept later');
      await DraftStore.clear('typed-0');
      expect((await DraftStore.load())?.text, draft.text);
    });

    test('one kept by the version before is still found, and erasing the vault takes them all', () async {
      await DraftStore.save(draft);
      files().single.renameSync(p.join(folder.path, 'typed.draft'));
      final old = (await DraftStore.load())!;
      expect(old.text, draft.text);
      await DraftStore.save(const TypedDraft(id: 'typed-5', text: 'Another'));
      File(p.join(folder.path, 'typed-6.draft.part')).writeAsStringSync('half');
      final other = File(p.join(folder.path, 'vaulty.db'))..writeAsStringSync('x');
      await DraftStore.wipe();
      expect(files().map((f) => f.path), [other.path]);
    });

    test('erasing goes on after one that cannot be deleted', () async {
      for (var i = 1; i < 4; i++) {
        await DraftStore.save(TypedDraft(id: 'typed-$i', text: 'x'));
      }
      DraftStore.supportDirectory = () async => _WithGhost(folder);
      await DraftStore.wipe();
      expect(files(), isEmpty);
    });

    test('an item from the editor comes back whole (#119)', () async {
      final now = DateTime(2026, 12, 25, 10);
      final item = Memory(
        id: 'm1',
        title: 'Car insurance',
        rawContent: 'Car insurance expires 4 May 2031',
        category: MemoryCategory.expiryDoc,
        isSensitive: true,
        expiryDate: DateTime(2031, 5, 4),
        reminderOffsets: const [30, 0],
        createdAt: now,
        updatedAt: now,
        metadata: const [MetaEntry(id: 'd1', key: 'Policy #', value: '9812')],
        attachments: const [Attachment(id: 'a1', filePath: 'a1.enc', mimeType: Attachment.pdfType, name: 'policy.pdf')],
        tags: const [Tag(id: 't1', name: 'Mom', kind: TagKind.person)],
      );
      await DraftStore.save(TypedDraft(id: 'typed-1', item: item));
      final back = (await DraftStore.load())!.item!;
      expect(
        (back.id, back.title, back.rawContent, back.category, back.isSensitive, back.expiryDate),
        (item.id, item.title, item.rawContent, item.category, item.isSensitive, item.expiryDate),
      );
      expect(back.reminderOffsets, item.reminderOffsets);
      expect((back.metadata.single.key, back.metadata.single.value), ('Policy #', '9812'));
      expect((back.tags.single.name, back.tags.single.kind), ('Mom', TagKind.person));
      final file = back.attachments.single;
      expect((file.id, file.filePath, file.mimeType, file.name), ('a1', 'a1.enc', Attachment.pdfType, 'policy.pdf'));
    });
  });

  late _Vault vault;

  Future<void> open(WidgetTester tester, {Widget screen = const QuickCaptureScreen()}) async {
    vault = _Vault();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(() => _Settings(const AppSettings(onboarded: true))),
          vaultProvider.overrideWith(() => vault),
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
    expect(find.byWidget(screen), findsOneWidget);
  }

  /// Files are written outside the test's own clock, one step at a time. How
  /// long that takes is up to the computer.
  Future<void> filesWritten(WidgetTester tester) async {
    final waited = Stopwatch()..start();
    for (var i = 0; i < 3 || DraftStore.busy; i++) {
      if (waited.elapsed > const Duration(seconds: 30)) fail('the draft is still being written');
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
  }

  Future<void> leave(WidgetTester tester) async {
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await filesWritten(tester);
  }

  Future<void> comeBack(WidgetTester tester) async {
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await filesWritten(tester);
  }

  /// A draft from before. The page of a test that failed is only closed now, and
  /// its last write would never end.
  Future<void> left(WidgetTester tester, TypedDraft draft) async {
    DraftStore.forgetTurns();
    await tester.runAsync(() => DraftStore.save(draft));
    DraftStore.forgetTurns();
  }

  /// What the phone still has.
  Future<TypedDraft?> waiting(WidgetTester tester) async {
    DraftStore.forgetTurns();
    final draft = await tester.runAsync(DraftStore.load);
    DraftStore.forgetTurns();
    return draft;
  }

  /// So that everything in the editor is on screen.
  void tallPhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1200, 6000);
    addTearDown(tester.view.reset);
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
    await open(tester);
    await leave(tester);
    expect(files(), isEmpty, reason: 'nothing typed');
    await comeBack(tester);

    await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
    await leave(tester);
    final draft = (await waiting(tester))!;
    expect((draft.text, draft.source), ('Visa expires 4 May 2031', CaptureSource.typed));
    await comeBack(tester);

    // The phone closed the app: what it opens with next time.
    await end(tester);
    DraftStore.forgetTurns();
    await open(tester, screen: typeIt(draft).$2(tester.element(find.byType(SizedBox).first)));
    expect(find.text('Visa expires 4 May 2031'), findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(question, findsOneWidget, reason: 'it is still not saved');
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    await filesWritten(tester);
    expect(files(), isEmpty);
    await end(tester);
  });

  testWidgets('it is kept while typing, not only on the way out', variant: phones, (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'Visa expires 4 May');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
    await tester.pump(const Duration(milliseconds: 300));
    await filesWritten(tester);
    expect(files(), isEmpty, reason: 'still typing');
    await tester.pump(const Duration(milliseconds: 300));
    await filesWritten(tester);
    expect((await waiting(tester))?.text, 'Visa expires 4 May 2031');

    await tester.tap(find.text('Edit details'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    await filesWritten(tester);
    expect((await waiting(tester))?.item?.expiryDate, DateTime(2031, 5, 4), reason: 'in the editor');
    await tester.enterText(find.byType(TextField).first, 'US visa');
    await tester.pump(const Duration(milliseconds: 600));
    await filesWritten(tester);
    expect((await waiting(tester))?.item?.title, 'US visa');
    expect(files(), hasLength(1));

    await tester.tap(find.text('Save to vault'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await filesWritten(tester);
    expect(files(), isEmpty, reason: 'saved');
    await end(tester);
  });

  group('text that is still waiting (#118)', () {
    const kept = TypedDraft(id: 'typed-1', text: 'Visa expires 4 May 2031');

    testWidgets('is left alone by another “Type it”', (tester) async {
      await left(tester, kept);
      await open(tester, screen: const QuickCaptureScreen(initialText: "Mom's "));
      await leave(tester);
      expect((await waiting(tester))?.text, kept.text, reason: 'away with nothing typed');
      await comeBack(tester);

      await tester.enterText(find.byType(TextField), "Mom's shoe size 38");
      await leave(tester);
      expect(files(), hasLength(2), reason: 'both are kept');
      expect((await waiting(tester))?.text, "Mom's shoe size 38");
      await comeBack(tester);

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      await filesWritten(tester);
      expect(vault.saved, hasLength(1));
      expect((await waiting(tester))?.text, kept.text, reason: 'saved the other one');
      await end(tester);
    });

    testWidgets('opens with “Type it” on the + sheet', variant: phones, (tester) async {
      await left(tester, kept);
      await open(
        tester,
        screen: Builder(
          builder: (context) => TextButton(onPressed: () => showCaptureSheet(context), child: const Text('+')),
        ),
      );
      await tester.tap(find.text('+'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Type it'));
      await filesWritten(tester);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, kept.text), findsOneWidget);
      await end(tester);
    });

    testWidgets('is what a tapped reminder leaves behind, too', variant: phones, (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), kept.text);
      await tester.pump();
      tester.state<NavigatorState>(find.byType(Navigator).first).popUntil((r) => r.isFirst);
      await tester.pumpAndSettle();
      expect(find.byType(QuickCaptureScreen), findsNothing);
      await filesWritten(tester);
      expect((await waiting(tester))?.text, kept.text);
      await end(tester);
    });

    testWidgets('does not come back once it was deleted by hand', (tester) async {
      await left(tester, kept);
      await open(tester, screen: QuickCaptureScreen.restored(kept));
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      await filesWritten(tester);
      expect(files(), isEmpty);
      await end(tester);
    });
  });

  group('after “Edit details” (#119)', () {
    Future<void> toEditor(WidgetTester tester) async {
      await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit details'));
      await tester.pumpAndSettle();
      expect(find.byType(MemoryEditorScreen), findsOneWidget);
    }

    testWidgets('the item is kept as it stands, and opens in the editor again', variant: phones, (tester) async {
      await open(tester);
      await toEditor(tester);
      await filesWritten(tester);
      await leave(tester);
      expect((await waiting(tester))?.item?.expiryDate, DateTime(2031, 5, 4), reason: 'nothing changed yet');
      await comeBack(tester);

      await tester.enterText(find.byType(TextField).first, 'US visa');
      await tester.pump();
      await leave(tester);
      final draft = (await waiting(tester))!;
      expect((draft.item!.title, draft.item!.expiryDate), ('US visa', DateTime(2031, 5, 4)));
      expect(files(), hasLength(1));
      await comeBack(tester);

      await end(tester);
      DraftStore.forgetTurns();
      final (screen, page) = typeIt(draft);
      expect(screen, AppScreen.editor);
      await open(tester, screen: page(tester.element(find.byType(SizedBox).first)));
      expect(find.text('US visa'), findsOneWidget);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(question, findsOneWidget, reason: 'it is still not saved');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save to vault'));
      await tester.pumpAndSettle();
      await filesWritten(tester);
      expect(vault.saved.single.title, 'US visa');
      expect(files(), isEmpty);
      await end(tester);
    });

    testWidgets('what was typed last is kept at once', (tester) async {
      await open(tester);
      await toEditor(tester);
      await filesWritten(tester);
      expect((await waiting(tester))?.item?.expiryDate, DateTime(2031, 5, 4));
      await end(tester);
    });

    testWidgets('a label without its value yet is kept, but not saved', (tester) async {
      tallPhone(tester);
      await open(tester);
      await toEditor(tester);
      await tester.tap(find.widgetWithText(VChip, 'Detail'));
      await tester.pumpAndSettle();
      final label = find.widgetWithText(TextField, 'Label');
      await tester.enterText(label.last, 'Membership no');
      await tester.pump(const Duration(milliseconds: 600));
      await filesWritten(tester);
      final draft = (await waiting(tester))!;
      expect(draft.item!.metadata.map((m) => (m.key, m.value)), contains(('Membership no', '')));

      await end(tester);
      DraftStore.forgetTurns();
      await open(tester, screen: typeIt(draft).$2(tester.element(find.byType(SizedBox).first)));
      expect(find.text('Membership no'), findsOneWidget);
      await tester.tap(find.text('Save to vault'));
      await tester.pumpAndSettle();
      expect(vault.saved.single.metadata.map((m) => m.key), isNot(contains('Membership no')));
      await end(tester);
    });

    testWidgets('text that had come back is kept during the handover', (tester) async {
      const kept = TypedDraft(id: 'typed-1', text: 'Visa expires 4 May 2031');
      await left(tester, kept);
      await open(tester, screen: QuickCaptureScreen.restored(kept));
      await tester.tap(find.text('Edit details'));
      await tester.pumpAndSettle();
      await filesWritten(tester);
      expect((await waiting(tester))?.item?.rawContent, kept.text);
      await tester.tap(close);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      await filesWritten(tester);
      expect(files(), isEmpty, reason: 'thrown away');
      await end(tester);
    });
  });

  group('when saving fails (#120)', () {
    final failed = find.text('Couldn’t save that. Try again.');

    testWidgets('“Type it” says so, keeps the text, and can be saved or closed', variant: phones, (tester) async {
      await open(tester);
      vault.failure = Exception('disk full');
      await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(failed, findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      await leave(tester);
      expect((await waiting(tester))?.text, 'Visa expires 4 May 2031');
      await comeBack(tester);

      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      vault.failure = null;
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      await filesWritten(tester);
      expect(vault.saved, hasLength(1));
      expect(find.byType(QuickCaptureScreen), findsNothing);
      expect(files(), isEmpty);
      await end(tester);
    });

    testWidgets('it stays one item, even if it was written before the failure', (tester) async {
      await open(tester);
      vault.failure = Exception('disk full');
      await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pump(const Duration(milliseconds: 400));
      await leave(tester);
      final draft = (await waiting(tester))!;
      await comeBack(tester);
      await tester.enterText(find.byType(TextField), 'US visa expires 4 May 2031');
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit details'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save to vault'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(vault.tried, hasLength(2));
      expect({...vault.tried, draft.itemId}, hasLength(1));
      await tester.pump(const Duration(seconds: 6));
      await end(tester);

      DraftStore.forgetTurns();
      await open(tester, screen: QuickCaptureScreen.restored(draft));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(vault.tried, [draft.itemId], reason: 'after a restart');
      await end(tester);
    });

    testWidgets('so does the editor', (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit details'));
      await tester.pumpAndSettle();
      vault.failure = Exception('disk full');
      await tester.tap(find.text('Save to vault'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(failed, findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      vault.failure = null;
      await tester.tap(find.text('Save to vault'));
      await tester.pumpAndSettle();
      expect(vault.saved, hasLength(1));
      expect(find.byType(MemoryEditorScreen), findsNothing);
      await end(tester);
    });

    testWidgets('a read-only vault gets its own message', (tester) async {
      await open(tester);
      vault.failure = const ReadOnlyVault();
      await tester.enterText(find.byType(TextField), 'Visa expires 4 May 2031');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('read-only until you sign in'), findsOneWidget);
      await end(tester);
    });
  });

  group('a photo or PDF in the editor', () {
    const file = Attachment(id: 'a1', filePath: 'a1.enc', mimeType: Attachment.pdfType, name: 'policy.pdf');
    final now = DateTime(2026, 12, 25);
    final draft = TypedDraft(
      id: 'typed-1',
      item: Memory(id: 'm1', title: 'Car insurance', createdAt: now, updatedAt: now, attachments: const [file]),
    );
    final remove = find.byWidgetPredicate((w) => w is Pressable && w.semanticLabel == 'Remove PDF');

    Future<void> openIt(WidgetTester tester) async {
      tallPhone(tester);
      await open(tester, screen: typeIt(draft).$2(tester.element(find.byType(View))));
      expect(remove, findsOneWidget);
    }

    testWidgets('that is removed is deleted, after the draft stopped naming it', (tester) async {
      await openIt(tester);
      vault.onDrop = () => expect(files(), hasLength(1), reason: 'the draft is written first');
      await tester.tap(remove);
      await filesWritten(tester);
      expect(vault.dropped, ['a1']);
      expect((await waiting(tester))?.item?.attachments, isEmpty);
      await tester.tap(find.text('Save to vault'));
      await tester.pumpAndSettle();
      expect(vault.saved.single.attachments, isEmpty);
      await end(tester);
    });

    testWidgets('is the vault’s to delete when everything is discarded', (tester) async {
      await openIt(tester);
      vault.dropFailure = Exception('disk full');
      await tester.tap(close);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(vault.dropped, ['a1']);
      expect(find.byType(MemoryEditorScreen), findsNothing, reason: 'closed all the same');
      await end(tester);
    });

    testWidgets('can’t be removed or discarded while it is being saved', (tester) async {
      await openIt(tester);
      await tester.tap(find.text('Save to vault'));
      await tester.pump(const Duration(milliseconds: 20));
      await tester.tap(remove);
      await tester.tap(close);
      await tester.pump(const Duration(milliseconds: 20));
      expect(question, findsNothing);
      await tester.pumpAndSettle();
      await filesWritten(tester);
      expect(vault.saved.single.attachments.single.id, 'a1');
      expect(vault.dropped, isEmpty);
      expect(find.byType(MemoryEditorScreen), findsNothing);
      await end(tester);
    });
  });

  // It waits in the share inbox until this closes, and is gone after that.
  testWidgets('something shared from another app asks too, and leaves the draft alone', variant: phones, (
    tester,
  ) async {
    await left(tester, const TypedDraft(id: 'typed-1', text: 'Visa expires 4 May 2031'));
    final kept = files().single.readAsBytesSync();
    const shared = QuickCaptureScreen(initialText: 'Gym locker 42', source: CaptureSource.shared);
    for (final inEditor in [false, true]) {
      await open(tester, screen: shared);
      await tester.enterText(find.byType(TextField), 'Gym locker 43');
      await tester.pump(const Duration(milliseconds: 600));
      if (inEditor) {
        await tester.tap(find.text('Edit details'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).first, 'Locker');
        await tester.pump(const Duration(milliseconds: 600));
      }
      await leave(tester);
      expect(files().single.readAsBytesSync(), kept, reason: 'away');
      await comeBack(tester);

      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);
      expect(find.text('What you shared won’t be saved.'), findsOneWidget);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.byType(QuickCaptureScreen), findsNothing);
      expect(find.byType(MemoryEditorScreen), findsNothing);
      await filesWritten(tester);
      expect(files().single.readAsBytesSync(), kept, reason: 'closed');
    }
    await end(tester);
  });
}

class _Settings extends SettingsNotifier {
  _Settings(this._initial);

  final AppSettings _initial;

  @override
  AppSettings build() => _initial;
}

/// Lists a file first that can't be deleted, as it isn't there.
class _WithGhost extends Fake implements Directory {
  _WithGhost(this._real);

  final Directory _real;

  @override
  Future<bool> exists() async => true;

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) =>
      Stream.fromIterable([File(p.join(_real.path, 'typed-9.draft')), ..._real.listSync()]);
}

class _Vault extends VaultNotifier {
  final saved = <Memory>[];

  /// The id of every save, also those that failed.
  final tried = <String>[];

  /// What every save ends in, if anything.
  Object? failure;

  final dropped = <String>[];
  void Function()? onDrop;
  Object? dropFailure;

  @override
  Future<bool> has(String id) async => saved.any((m) => m.id == id);

  @override
  Future<void> dropFiles(List<Attachment> files) async {
    onDrop?.call();
    dropped.addAll(files.map((a) => a.id));
    if (dropFailure case final f?) throw f;
  }

  @override
  Future<List<Memory>> build() async => const [];

  @override
  Future<void> save(Memory memory, {bool clearConflict = false}) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    tried.add(memory.id);
    if (failure case final f?) throw f;
    saved.add(memory);
  }
}
