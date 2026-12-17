import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/vault_home_screen.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';

/// The home screen only shows dates that are close: documents from
/// [homeDocumentDays] out, everything else from [homeOtherDays]. The Radar
/// keeps the rest.
void main() {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);

  Memory dated(String title, MemoryCategory category, int days) => Memory(
    id: title,
    title: title,
    category: category,
    expiryDate: today.add(Duration(days: days)),
    createdAt: now,
    updatedAt: now,
  );

  group('showsOnHome', () {
    test('documents show up to $homeDocumentDays days out', () {
      expect(showsOnHome(dated('a', MemoryCategory.expiryDoc, homeDocumentDays)), isTrue);
      expect(showsOnHome(dated('b', MemoryCategory.expiryDoc, homeDocumentDays + 1)), isFalse);
    });

    test('everything else shows up to $homeOtherDays days out', () {
      for (final c in [MemoryCategory.subscription, MemoryCategory.other, MemoryCategory.staticFact]) {
        expect(showsOnHome(dated('a', c, homeOtherDays)), isTrue, reason: '$c');
        expect(showsOnHome(dated('b', c, homeOtherDays + 1)), isFalse, reason: '$c');
      }
    });

    test('overdue items always show; undated ones never do', () {
      expect(showsOnHome(dated('a', MemoryCategory.subscription, -3)), isTrue);
      expect(showsOnHome(Memory(id: 'n', title: 'n', createdAt: now, updatedAt: now)), isFalse);
    });
  });

  Future<void> pump(WidgetTester tester, List<Memory> items) async {
    tester.view.physicalSize = const Size(412, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(() => _Settings(AppSettings(onboarded: true, lastBackup: now))),
          vaultProvider.overrideWith(() => _Vault(items)),
          tagsProvider.overrideWith((ref) async => const []),
          archivedProvider.overrideWith((ref) async => const []),
        ],
        child: MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Scaffold(
            body: VaultHomeScreen(onOpenRadar: () {}, onOpenSearch: () {}, onOpenMe: () {}),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  testWidgets('far-off dates stay off the home screen; the Radar link counts them', (tester) async {
    await pump(tester, [
      dated('Gym', MemoryCategory.subscription, 20),
      dated('Passport', MemoryCategory.expiryDoc, 120),
      dated('Netflix', MemoryCategory.subscription, 120),
      dated('Mom Birthday', MemoryCategory.other, 226),
      dated('Licence', MemoryCategory.expiryDoc, 200),
    ]);

    expect(find.text('Gym'), findsOneWidget); // Up next
    expect(find.text('Passport'), findsOneWidget); // Coming up
    expect(find.text('Netflix'), findsNothing);
    expect(find.text('Mom Birthday'), findsNothing);
    expect(find.text('Licence'), findsNothing);
    expect(find.text('All 5'), findsOneWidget);
    await settle(tester);
  });

  testWidgets('nothing close: no Up next card at all', (tester) async {
    await pump(tester, [
      dated('Mom Birthday', MemoryCategory.other, 226),
      Memory(id: 'f', title: 'Wifi', createdAt: now, updatedAt: now),
    ]);

    expect(find.text('UP NEXT'), findsNothing);
    expect(find.text('Coming up'), findsNothing);
    expect(find.text('Mom Birthday'), findsNothing);
    expect(find.text('Wifi'), findsOneWidget); // memory bank
    await settle(tester);
  });
}

class _Settings extends SettingsNotifier {
  _Settings(this._initial);

  final AppSettings _initial;

  @override
  AppSettings build() => _initial;
}

class _Vault extends VaultNotifier {
  _Vault(this._seed);

  final List<Memory> _seed;

  @override
  Future<List<Memory>> build() async => _seed;
}
