import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/memory_detail_screen.dart';
import 'package:vaulty/screens/radar_screen.dart';
import 'package:vaulty/screens/tag_screen.dart';
import 'package:vaulty/screens/vault_home_screen.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/today_state.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';

/// Countdowns and the greeting follow the clock while the app stays open or in
/// memory (#105), rather than showing the day it was last drawn.
void main() {
  tearDown(() => Memory.clock = DateTime.now);

  group('the part of the day', () {
    test('changes at 5, 12 and 18', () {
      String at(int h, int m) => DayPart.at(DateTime(2026, 12, 24, h, m)).greeting;
      expect(at(0, 0), 'Up late');
      expect(at(4, 59), 'Up late');
      expect(at(5, 0), 'Good morning');
      expect(at(11, 59), 'Good morning');
      expect(at(12, 0), 'Good afternoon');
      expect(at(17, 59), 'Good afternoon');
      expect(at(18, 0), 'Good evening');
      expect(at(23, 59), 'Good evening');
    });

    test('is looked at again just after the next change', () {
      DateTime next(DateTime t) => t.add(TodayNotifier.untilNext(t));
      expect(next(DateTime(2026, 12, 24, 3, 20)), DateTime(2026, 12, 24, 5, 0, 1));
      expect(next(DateTime(2026, 12, 24, 5)), DateTime(2026, 12, 24, 12, 0, 1));
      expect(next(DateTime(2026, 12, 24, 17, 59, 59)), DateTime(2026, 12, 24, 18, 0, 1));
      expect(next(DateTime(2026, 12, 31, 22)), DateTime(2027, 1, 1, 0, 0, 1));
    });
  });

  test('check says when it is another day, not just another part of one', () {
    Memory.clock = () => DateTime(2026, 12, 24, 9);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final seen = <Today>[];
    container.listen(todayProvider, (_, t) => seen.add(t), fireImmediately: true);
    final notifier = container.read(todayProvider.notifier);

    expect(notifier.check(), isFalse);
    expect(seen, hasLength(1), reason: 'nothing to redraw');
    Memory.clock = () => DateTime(2026, 12, 24, 19);
    expect(notifier.check(), isFalse);
    Memory.clock = () => DateTime(2026, 12, 26, 19);
    expect(notifier.check(), isTrue);
    expect(seen.skip(1), [
      (day: DateTime(2026, 12, 24), part: DayPart.evening),
      (day: DateTime(2026, 12, 26), part: DayPart.evening),
    ]);
  });

  group('two days later', () {
    final due = DateTime(2026, 12, 24);
    const home = Tag(id: 'home', name: 'home', kind: TagKind.tag);
    final passport = Memory(
      id: 'passport',
      title: 'Passport',
      category: MemoryCategory.expiryDoc,
      expiryDate: due,
      tags: const [home],
      createdAt: due,
      updatedAt: due,
    );

    Future<void> twoDaysLater(WidgetTester tester, Widget screen, void Function(bool later) look) async {
      Memory.clock = () => DateTime(2026, 12, 24, 9);
      tester.view.physicalSize = const Size(412, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(() => _Settings(const AppSettings(onboarded: true))),
            vaultProvider.overrideWith(() => _Vault([passport])),
            tagsProvider.overrideWith((ref) async => const [home]),
            archivedProvider.overrideWith((ref) async => const []),
          ],
          child: MaterialApp(theme: AppTheme.build(Brightness.light), home: screen),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      look(false);

      Memory.clock = () => DateTime(2026, 12, 26, 19);
      final container = ProviderScope.containerOf(tester.element(find.byWidget(screen)));
      expect(container.read(todayProvider.notifier).check(), isTrue);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      look(true);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }

    testWidgets('the home screen', (tester) async {
      await twoDaysLater(
        tester,
        Scaffold(
          body: VaultHomeScreen(onOpenRadar: () {}, onOpenSearch: () {}, onOpenMe: () {}),
        ),
        (later) {
          expect(find.textContaining('Good morning', findRichText: true), later ? findsNothing : findsOneWidget);
          expect(find.textContaining('Good evening', findRichText: true), later ? findsOneWidget : findsNothing);
          expect(find.text('Expires 24 Dec 2026'), later ? findsNothing : findsOneWidget);
          expect(find.text('Expired 24 Dec 2026'), later ? findsOneWidget : findsNothing);
          expect(find.text('days ago'), later ? findsOneWidget : findsNothing);
        },
      );
    });

    testWidgets('the Radar', (tester) async {
      await twoDaysLater(tester, const Scaffold(body: RadarScreen()), (later) {
        expect(find.textContaining('OVERDUE'), later ? findsOneWidget : findsNothing);
        expect(find.textContaining('NEXT 2 WEEKS'), later ? findsNothing : findsOneWidget);
        expect(find.text('Expired 2d ago'), later ? findsOneWidget : findsNothing);
      });
    });

    testWidgets('a tag', (tester) async {
      await twoDaysLater(tester, const TagScreen(tagId: 'home'), (later) {
        expect(find.text(later ? 'Expired 2d ago' : 'Expires today!'), findsOneWidget);
      });
    });

    testWidgets('an item', (tester) async {
      await twoDaysLater(tester, const MemoryDetailScreen(memoryId: 'passport'), (later) {
        expect(find.text(later ? 'days overdue' : 'days left'), findsOneWidget);
      });
    });
  });
}

class _Settings extends SettingsNotifier {
  _Settings(this._initial);

  final AppSettings _initial;

  @override
  AppSettings build() => _initial;
}

class _Vault extends VaultNotifier {
  _Vault(this._items);

  final List<Memory> _items;

  @override
  Future<List<Memory>> build() async => _items;
}
