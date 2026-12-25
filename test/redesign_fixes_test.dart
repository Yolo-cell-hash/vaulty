import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/home_shell.dart';
import 'package:vaulty/screens/memory_detail_screen.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/common.dart';
import 'package:vaulty/widgets/glass.dart';
import 'package:vaulty/widgets/memory_cards.dart';

/// Screen readers can press the redesign's controls, hidden values stay
/// hidden in spoken labels, and nothing overflows on narrow phones.
void main() {
  final android = TargetPlatformVariant.only(TargetPlatform.android);
  final now = DateTime.now();
  final today = '${now.year}-${now.month}-${now.day}';

  void setWindow(WidgetTester tester, Size size, {double textScale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Memory passport({int days = 12, String value = 'K8812447'}) => Memory(
    id: 'p',
    title: 'Passport',
    category: MemoryCategory.expiryDoc,
    expiryDate: now.add(Duration(days: days)),
    createdAt: now,
    updatedAt: now,
    metadata: [MetaEntry(id: 'm', key: 'Number', value: value)],
  );

  Future<void> pumpApp(WidgetTester tester, Widget home, {bool hideValues = false, List<Memory>? items}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(() => _Settings(hideValues: hideValues, today: today)),
          vaultProvider.overrideWith(() => _Vault(items ?? [passport()])),
          tagsProvider.overrideWith((ref) async => const <Tag>[]),
          archivedProvider.overrideWith((ref) async => const <Memory>[]),
          biometricProvider.overrideWith((ref) async => Biometric.faceId),
        ],
        child: MaterialApp(theme: AppTheme.build(Brightness.light), home: home),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> finish(WidgetTester tester) async {
    // Vo's blink waits on a plain delay; let it lapse once he's gone.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  group('a screen reader can press', () {
    void pressBySemantics(WidgetTester tester, Finder finder) {
      final node = tester.getSemantics(finder);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      node.owner!.performAction(node.id, SemanticsAction.tap);
    }

    testWidgets('the eye toggle and a masked value', (tester) async {
      final handle = tester.ensureSemantics();
      var eye = 0, reveal = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Scaffold(
            body: Column(
              children: [
                EyeToggle(hidden: true, onTap: () => eye++),
                MaskedValue(value: 'x', hidden: true, style: const TextStyle(fontSize: 15), onReveal: () => reveal++),
              ],
            ),
          ),
        ),
      );
      final eyeFlags = tester.getSemantics(find.byType(EyeToggle)).getSemanticsData().flagsCollection;
      expect(eyeFlags.isButton, isTrue);
      expect(eyeFlags.isToggled, Tristate.none, reason: 'a switch is read out as “dimmed” or “on” (#136)');
      pressBySemantics(tester, find.byType(EyeToggle));
      pressBySemantics(tester, find.byType(MaskedValue));
      expect((eye, reveal), (1, 1));
      handle.dispose();
    });

    testWidgets('labelled buttons, like Close in the back dialog', (tester) async {
      final handle = tester.ensureSemantics();
      var closed = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  closed = await confirmDialog(context, title: 'Close Vaulty?', message: 'm', confirm: 'Close');
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      pressBySemantics(tester, find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      handle.dispose();
    }, variant: android);
  });

  group('with the eye closed', () {
    testWidgets("the Up next card doesn't speak the value", (tester) async {
      setWindow(tester, const Size(412, 915));
      final handle = tester.ensureSemantics();
      await pumpApp(tester, const HomeShell(), hideValues: true);
      final label = tester.getSemantics(find.byType(HeroCard)).label;
      expect(label, startsWith('Up next'));
      expect(label, isNot(contains('K8812447')));
      expect(label, contains('Hidden details'));
      handle.dispose();
      await finish(tester);
    }, variant: android);

    testWidgets('and with it open, it still does', (tester) async {
      setWindow(tester, const Size(412, 915));
      final handle = tester.ensureSemantics();
      await pumpApp(tester, const HomeShell());
      expect(tester.getSemantics(find.byType(HeroCard)).label, contains('Number K8812447'));
      handle.dispose();
      await finish(tester);
    }, variant: android);
  });

  group('on a narrow phone', () {
    // Overflows fail these tests on their own.
    for (final (size, scale) in [(const Size(320, 640), 1.0), (const Size(360, 760), 1.3)]) {
      testWidgets('the home header fits at ${size.width.toInt()}pt, text x$scale', (tester) async {
        setWindow(tester, size, textScale: scale);
        await pumpApp(tester, const HomeShell());
        expect(find.byType(EyeToggle), findsOneWidget);
        await finish(tester);
      }, variant: android);
    }

    for (final days in [-999, 1500]) {
      testWidgets('a $days-day countdown fits, and a long value wraps in full', (tester) async {
        setWindow(tester, const Size(320, 640));
        const long = 'GB33 BUKB 2020 1555 5555 55, reference ACME-HOLDINGS-2026';
        await pumpApp(
          tester,
          const MemoryDetailScreen(memoryId: 'p'),
          items: [passport(days: days, value: long)],
        );
        final value = tester.widget<Text>(find.text(long));
        expect(value.maxLines, isNull);
        expect(tester.getSize(find.text(long)).height, greaterThan(40), reason: 'wraps onto more than one line');
        await finish(tester);
      }, variant: android);
    }
  });
}

class _Settings extends SettingsNotifier {
  _Settings({required this.hideValues, required this.today});

  final bool hideValues;
  final String today;

  @override
  AppSettings build() =>
      AppSettings(onboarded: true, name: 'Sam', streak: 120, lastOpenDay: today, hideValues: hideValues);

  @override
  Future<void> change(AppSettings Function(AppSettings s) edit) async {
    state = edit(state);
  }
}

class _Vault extends VaultNotifier {
  _Vault(this._seed);

  final List<Memory> _seed;

  @override
  Future<List<Memory>> build() async => _seed;
}
