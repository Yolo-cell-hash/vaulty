import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/screens/lock_screen.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';

/// The lock screen sits over the vault, which is still built underneath. It
/// must keep taps and screen readers away from it.
void main() {
  Future<void> pumpLocked(WidgetTester tester, VoidCallback onVaultTap) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        // The launch intro hasn't finished, so no biometric prompt starts.
        overrides: [
          settingsProvider.overrideWith(_Settings.new),
          biometricProvider.overrideWith((ref) async => Biometric.faceId),
        ],
        child: MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onVaultTap,
                  child: const Text('Passport number K8812447', textDirection: TextDirection.ltr),
                ),
              ),
              const Positioned.fill(child: LockScreen()),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  testWidgets('taps on empty parts of the lock screen don\'t reach the vault', (tester) async {
    var taps = 0;
    await pumpLocked(tester, () => taps++);
    // Top right, middle-left and just above the button: all empty space.
    for (final at in const [Offset(380, 40), Offset(20, 430), Offset(200, 700)]) {
      await tester.tapAt(at);
      await tester.pump();
    }
    expect(taps, 0);
    await finish(tester);
  });

  testWidgets('a screen reader only finds the lock screen', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpLocked(tester, () {});
    expect(find.bySemanticsLabel(RegExp('K8812447')), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Unlock')), findsOneWidget);
    handle.dispose();
    await finish(tester);
  });
}

class _Settings extends SettingsNotifier {
  @override
  AppSettings build() => const AppSettings(onboarded: true, lockEnabled: true, name: 'Sam');
}
