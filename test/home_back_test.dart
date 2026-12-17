import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/home_shell.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/splash_intro.dart';

/// Android's back gesture on the home tabs asks before it closes the app,
/// except while the lock screen or launch intro covers everything.
void main() {
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  late int closes;
  setUp(() => closes = 0);

  Future<void> pump(WidgetTester tester, {bool lockEnabled = false, bool introDone = true}) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') closes++;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(() => _Settings(lockEnabled: lockEnabled)),
          vaultProvider.overrideWith(_Vault.new),
          tagsProvider.overrideWith((ref) async => const <Tag>[]),
          archivedProvider.overrideWith((ref) async => const <Memory>[]),
          biometricProvider.overrideWith((ref) async => Biometric.faceId),
          splashDoneProvider.overrideWith(() => _Splash(introDone)),
        ],
        child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const HomeShell()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> finish(WidgetTester tester) async {
    // Vo's blink waits on a plain delay; let it lapse once he's gone.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  testWidgets('back on home asks first, and Cancel keeps the app open', (tester) async {
    await pump(tester);
    await back(tester);
    expect(find.text('Close Vaulty?'), findsOneWidget);
    expect(closes, 0);

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Close Vaulty?'), findsNothing);
    expect(find.byType(HomeShell), findsOneWidget);
    expect(closes, 0);
    await finish(tester);
  }, variant: android);

  testWidgets('Close closes the app', (tester) async {
    await pump(tester);
    await back(tester);
    await tester.tap(find.text('Close'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(closes, 1);
    await finish(tester);
  }, variant: android);

  testWidgets('a second back dismisses the question and keeps the app open', (tester) async {
    await pump(tester);
    await back(tester);
    await back(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Close Vaulty?'), findsNothing);
    expect(closes, 0);

    // And it asks again next time.
    await back(tester);
    expect(find.text('Close Vaulty?'), findsOneWidget);
    expect(closes, 0);
    await finish(tester);
  }, variant: android);

  testWidgets('behind the lock screen, back closes without asking', (tester) async {
    await pump(tester, lockEnabled: true);
    await back(tester);
    expect(find.text('Close Vaulty?'), findsNothing);
    expect(closes, 1);
    await finish(tester);
  }, variant: android);

  testWidgets('during the launch intro, back closes without asking', (tester) async {
    await pump(tester, introDone: false);
    await back(tester);
    expect(find.text('Close Vaulty?'), findsNothing);
    expect(closes, 1);
    await finish(tester);
  }, variant: android);
}

class _Settings extends SettingsNotifier {
  _Settings({required this.lockEnabled});

  final bool lockEnabled;

  @override
  AppSettings build() => AppSettings(onboarded: true, name: 'Sam', lockEnabled: lockEnabled);

  @override
  Future<void> change(AppSettings Function(AppSettings s) edit) async {
    state = edit(state);
  }
}

class _Splash extends SplashDone {
  _Splash(this._done);

  final bool _done;

  @override
  bool build() => _done;
}

class _Vault extends VaultNotifier {
  @override
  Future<List<Memory>> build() async => const [];
}
