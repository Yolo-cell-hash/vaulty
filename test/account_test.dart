import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/sign_in_sheet.dart';

/// Accounts: hidden until they ship, and an honest sign-in sheet.
void main() {
  Future<bool?> openSheet(WidgetTester tester) async {
    bool? result;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(onPressed: () async => result = await showSignIn(context), child: const Text('go')),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    addTearDown(() => result);
    return result;
  }

  test('accounts stay off unless the build turns them on', () async {
    expect(AccountService.enabled, isFalse);
    final c = ProviderContainer();
    addTearDown(c.dispose);
    // Never reaches Firebase, which isn't set up in tests.
    expect(await c.read(accountProvider.future), isNull);
  });

  testWidgets('iPhone offers Apple, and Google once its iOS client is set', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await openSheet(tester);
    expect(find.text('Continue with Apple'), findsOneWidget);
    expect(find.text('Continue with Google'), AccountService.googleAvailable ? findsOneWidget : findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Android offers Google only, until Apple is set up for it', (tester) async {
    await openSheet(tester);
    expect(find.text('Continue with Apple'), findsNothing);
    expect(find.text('Continue with Google'), findsOneWidget);
  });

  testWidgets('says plainly that sign-in never unlocks the vault', (tester) async {
    await openSheet(tester);
    expect(find.textContaining('never unlocks your vault'), findsOneWidget);
    expect(find.textContaining('everything stays on this phone'), findsOneWidget);
  });

  testWidgets('"Not now" closes without signing in', (tester) async {
    await openSheet(tester);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(find.byType(SignInSheet), findsNothing);
  });

  testWidgets('every button stays in view on a short phone with large text', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openSheet(tester);
    expect(find.text('Continue with Apple').hitTestable(), findsOneWidget);
    expect(
      find.text('Continue with Google').hitTestable(),
      AccountService.googleAvailable ? findsOneWidget : findsNothing,
    );
    expect(find.text('Not now').hitTestable(), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}
