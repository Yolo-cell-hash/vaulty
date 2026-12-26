import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/onboarding/onboarding_widgets.dart';
import 'package:vaulty/screens/vault_home_screen.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/web/vault_view.dart' show webDate;
import 'package:vaulty/widgets/adaptive.dart';
import 'package:vaulty/widgets/glass.dart';
import 'package:vaulty/widgets/mascot.dart';

/// The small fixes from the known-issues list, one or two checks each.
void main() {
  test('device names keep their capitals mid-sentence (#28)', () {
    expect(lowerFirst('An Android phone'), 'an Android phone');
    expect(lowerFirst('An iPhone'), 'an iPhone');
    expect(lowerFirst('Browser on a Mac'), 'browser on a Mac');
    expect(lowerFirst(''), '');
  });

  testWidgets('name fields on iPhone don\'t autocorrect (#29)', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showTextAlert(context, title: 'Name', capitalization: TextCapitalization.words),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final field = tester.widget<CupertinoTextField>(find.byType(CupertinoTextField));
    expect(field.autocorrect, isFalse);
    expect(field.enableSuggestions, isFalse);
  });

  test('name fields on Android and in onboarding don\'t autocorrect (#29)', () {
    for (final path in [
      'lib/screens/onboarding/onboarding_flow.dart',
      'lib/screens/me_screen.dart',
      'lib/widgets/person_widgets.dart',
    ]) {
      final src = File(path).readAsStringSync();
      final fields = RegExp(r'textCapitalization: TextCapitalization\.words,').allMatches(src).length;
      expect(RegExp(r'autocorrect: false,').allMatches(src).length, greaterThanOrEqualTo(fields), reason: path);
    }
  });

  test('CI runs once per pull request push (#30)', () {
    final ci = File('.github/workflows/ci.yml').readAsStringSync();
    expect(ci, contains('  push:\n    branches: [main]\n  pull_request:'));
  });

  test('the memory bank\'s first tab says it holds undated items (#39)', () {
    final src = File('lib/screens/vault_home_screen.dart').readAsStringSync();
    expect(src, contains("_Filter('No date', (m) => !m.hasExpiry)"));
    expect(src, isNot(contains("_Filter('All',")));
  });

  test('one mask for hidden values everywhere (#40)', () {
    expect(kMask, '• • • •');
    for (final path in ['lib/widgets/glass.dart', 'lib/widgets/memory_cards.dart', 'lib/web/vault_view.dart']) {
      expect(File(path).readAsStringSync(), isNot(contains("'....'")), reason: path);
    }
  });

  testWidgets('the sample notification shows the app icon\'s Vo (#41)', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: const Scaffold(
          body: Center(child: NotificationPreview(minutes: 19 * 60)),
        ),
      ),
    );
    expect(find.byType(AppIconTile), findsOneWidget);
    expect(find.descendant(of: find.byType(AppIconTile), matching: find.byType(Mascot)), findsOneWidget);
    expect(find.text('v'), findsNothing);
  });

  test('counts read right (#43)', () {
    expect(countOf(1, 'memory', 'memories'), '1 memory');
    expect(countOf(2, 'memory', 'memories'), '2 memories');
    expect(countOf(0, 'photo', 'photos'), '0 photos');
  });

  test('the website writes dates like the app (#47)', () {
    expect(webDate(DateTime(2027, 11, 12)), '12 Nov 2027');
  });

  test('the theme follows the phone until someone picks one (#48)', () {
    expect(const AppSettings().themeMode, ThemeMode.system);
  });

  test('an item\'s footer is true wherever it was added (#61)', () {
    final src = File('lib/screens/memory_detail_screen.dart').readAsStringSync();
    expect(src, contains('End-to-end encrypted  ·  added'));
    expect(src, isNot(contains('Encrypted on this phone  ·')));
  });

  group('the greeting counts what a picked group shows (#67)', () {
    test('without a group', () {
      expect(homeSummary(empty: false, week: 0, month: 2), 'Quiet week. 2 coming up in the next 30 days.');
      expect(homeSummary(empty: false, week: 1, month: 1), '1 thing needs you this week.');
      expect(homeSummary(empty: false, week: 0, month: 0), 'All clear. Nothing due in the next 30 days.');
    });

    test('with one, it says which', () {
      expect(
        homeSummary(empty: false, week: 0, month: 1, group: 'Work'),
        'Quiet week. 1 coming up for Work in the next 30 days.',
      );
      expect(homeSummary(empty: false, week: 2, month: 2, group: 'Work'), '2 things need you this week for Work.');
      expect(homeSummary(empty: false, week: 0, month: 0, group: 'Work'), 'Nothing due for Work in the next 30 days.');
    });
  });

  test('a birthday reads "Occasion" on every card (#38)', () {
    final m = Memory(
      id: 'b',
      title: 'Dad birthday',
      category: MemoryCategory.other,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    expect(m.kindLabel, 'Occasion');
  });
}
