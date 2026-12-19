import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/state/conflict_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/conflict_banner.dart';

/// The banner on an item's page after two phones changed it at once: the
/// conflict copy offers the choices, the item that kept the other version
/// points to the copy.
void main() {
  final then = DateTime.utc(2026, 12, 16, 9);
  final original = Memory(
    id: 'wifi',
    title: 'Wi-Fi password',
    rawContent: 'paper-ink-42',
    createdAt: then,
    updatedAt: then.add(const Duration(hours: 1)),
  );
  final copy = Memory(
    id: 'wifi-copy',
    title: 'Wi-Fi password',
    rawContent: 'paper-ink-43',
    createdAt: then,
    updatedAt: then.add(const Duration(minutes: 50)),
  );
  final mark = ConflictMark(originalId: 'wifi', madeAt: then.add(const Duration(hours: 2)));

  Future<(_Vault, List<String>)> pump(
    WidgetTester tester,
    Memory shown, {
    required List<Memory> items,
    Map<String, ConflictMark> marks = const {},
  }) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = _Vault(items);
    final opened = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultProvider.overrideWith(() => vault),
          archivedProvider.overrideWith((ref) async => const []),
          conflictsProvider.overrideWith((ref) async => marks),
        ],
        child: MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ConflictBanner(memory: shown, onOpen: opened.add),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return (vault, opened);
  }

  testWidgets('an item nobody else changed shows nothing', (tester) async {
    await pump(tester, original, items: [original]);
    expect(find.text('Conflict copy'), findsNothing);
    expect(find.text('Changed on two phones at once'), findsNothing);
  });

  testWidgets('the conflict copy names the item and offers the four choices', (tester) async {
    final (_, opened) = await pump(tester, copy, items: [original, copy], marks: {copy.id: mark});
    expect(find.text('Conflict copy'), findsOneWidget);
    expect(find.textContaining('Two phones changed “Wi-Fi password” at the same time'), findsOneWidget);
    for (final label in ['Keep this version', 'Keep the other version', 'Keep both', 'See the other version']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('See the other version'));
    expect(opened, ['wifi']);
  });

  testWidgets('"Keep the other version" deletes the copy only', (tester) async {
    final (vault, _) = await pump(tester, copy, items: [original, copy], marks: {copy.id: mark});
    await tester.tap(find.text('Keep the other version'));
    await tester.pump();
    expect(vault.deleted, ['wifi-copy']);
    expect(vault.saved, isEmpty);
    expect(find.text('Kept the other version'), findsOneWidget);
  });

  testWidgets('"Keep this version" moves the copy\'s content onto the item and deletes the copy', (tester) async {
    final (vault, _) = await pump(tester, copy, items: [original, copy], marks: {copy.id: mark});
    await tester.tap(find.text('Keep this version'));
    await tester.pump();
    expect(vault.saved.single.id, 'wifi');
    expect(vault.saved.single.rawContent, 'paper-ink-43');
    expect(vault.deleted, ['wifi-copy']);
  });

  testWidgets('a copy whose other version was deleted only offers to keep it', (tester) async {
    await pump(tester, copy, items: [copy], marks: {copy.id: mark});
    expect(find.text('Conflict copy'), findsOneWidget);
    expect(find.textContaining('then deleted its version'), findsOneWidget);
    expect(find.text('Keep it'), findsOneWidget);
    expect(find.text('Keep this version'), findsNothing);
  });

  testWidgets('the item that kept the other version points to its copy', (tester) async {
    final (_, opened) = await pump(tester, original, items: [original, copy], marks: {copy.id: mark});
    expect(find.text('Changed on two phones at once'), findsOneWidget);
    expect(find.textContaining('kept as a conflict copy'), findsOneWidget);
    await tester.tap(find.text('See the other version'));
    expect(opened, ['wifi-copy']);
  });

  testWidgets('a screen reader hears the message once and reaches every button (#43)', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, copy, items: [original, copy], marks: {copy.id: mark});
    final message = tester.getSemantics(find.text('Conflict copy'));
    expect(message.label, contains('Two phones changed'));
    for (final label in ['Keep this version', 'Keep the other version', 'Keep both', 'See the other version']) {
      final button = tester.getSemantics(find.text(label));
      expect(button.label, label);
      expect(button.getSemanticsData().hasAction(SemanticsAction.tap), isTrue, reason: label);
    }
    semantics.dispose();
  });

  test('withContentOf keeps the target\'s id, photos and creation time', () {
    final photo = const Attachment(id: 'p1', filePath: 'p1.bin', mimeType: 'image/jpeg');
    final target = Memory(id: 'wifi', title: 'Old', createdAt: then, updatedAt: then, attachments: [photo]);
    final source = Memory(
      id: 'wifi-copy',
      title: 'New',
      rawContent: 'note',
      createdAt: then.add(const Duration(days: 1)),
      updatedAt: then.add(const Duration(days: 2)),
      metadata: const [MetaEntry(id: 'r1', key: 'Code', value: '42')],
    );
    var n = 0;
    final merged = withContentOf(target, source, newId: () => 'row-${n++}');
    expect(merged.id, 'wifi');
    expect(merged.title, 'New');
    expect(merged.rawContent, 'note');
    expect(merged.createdAt, then);
    expect(merged.updatedAt, source.updatedAt);
    expect(merged.attachments, [photo]);
    expect(merged.metadata.single.id, 'row-0');
    expect(merged.metadata.single.value, '42');
  });
}

class _Vault extends VaultNotifier {
  _Vault(this._seed);

  final List<Memory> _seed;
  final saved = <Memory>[];
  final deleted = <String>[];
  final cleared = <String>[];

  @override
  Future<List<Memory>> build() async => _seed;

  @override
  Future<void> save(Memory memory, {bool clearConflict = false}) async {
    saved.add(memory);
    if (clearConflict) cleared.add(memory.id);
  }

  @override
  Future<void> delete(Memory memory) async => deleted.add(memory.id);
}
