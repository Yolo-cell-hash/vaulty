import 'dart:ui' show IsolateNameServer;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/app.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/home_shell.dart';
import 'package:vaulty/services/analytics.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/splash_intro.dart';

/// A reminder that opens Vaulty from closed can put its item on show before
/// the home page is built. Usage data then counts the item, and the vault only
/// once someone goes back to it (#135).
void main() {
  for (final item in [true, false]) {
    testWidgets(item ? 'an item over the home page' : 'the home page by itself', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final sink = _Screens();
      Analytics.reset(sink);
      Analytics.setEnabled(true);
      final nav = GlobalKey<NavigatorState>();
      final ready = ValueNotifier(false);
      addTearDown(ready.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(_Settings.new),
            vaultProvider.overrideWith(_Vault.new),
            tagsProvider.overrideWith((ref) async => const <Tag>[]),
            archivedProvider.overrideWith((ref) async => const <Memory>[]),
            splashDoneProvider.overrideWith(_Splash.new),
          ],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            navigatorKey: nav,
            navigatorObservers: [ScreenObserver()],
            // As in RootGate: nothing until the account is known.
            home: ValueListenableBuilder(
              valueListenable: ready,
              builder: (_, on, _) => on ? const HomeShell() : const SizedBox.shrink(),
            ),
          ),
        ),
      );
      if (item) nav.currentState!.push(screenRoute<void>(AppScreen.item, (_) => const Scaffold()));
      await tester.pump(const Duration(seconds: 1));
      ready.value = true;
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(sink.screens, [item ? 'item' : 'vault']);
      if (item) {
        nav.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(sink.screens, ['item', 'vault']);
      }
      // Vo's blink waits on a plain delay; let it lapse once he's gone.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });
  }

  // Coming back to the app looks for them too, but a banner over the app never
  // sends it away.
  testWidgets('a reminder put off on a banner is planned again right away (#133)', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = _Vault();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(_Settings.new),
          vaultProvider.overrideWith(() => vault),
          tagsProvider.overrideWith((ref) async => const <Tag>[]),
          archivedProvider.overrideWith((ref) async => const <Memory>[]),
          splashDoneProvider.overrideWith(_Splash.new),
        ],
        child: const VaultyApp(),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    Future<void> putOff() => tester.runAsync(() async {
      IsolateNameServer.lookupPortByName('vaulty/put_off')!.send(null);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    final before = vault.planned;
    await putOff();
    expect(vault.planned, before + 1);
    // Out of sight, coming back does it.
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await putOff();
    expect(vault.planned, before + 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}

class _Screens implements UsageSink {
  final screens = <String>[];

  @override
  Future<void> screen(String name) async => screens.add(name);
  @override
  Future<void> setEnabled(bool on, {required bool forget}) async {}
  @override
  Future<void> event(String name, Map<String, String> details) async {}
  @override
  Future<void> property(String name, String value) async {}
}

class _Settings extends SettingsNotifier {
  @override
  AppSettings build() => const AppSettings(onboarded: true);

  @override
  Future<void> change(AppSettings Function(AppSettings s) edit) async => state = edit(state);
}

class _Vault extends VaultNotifier {
  @override
  Future<List<Memory>> build() async => const [];

  /// How often the reminders were planned again.
  int planned = 0;
  @override
  void reschedule() => planned++;
}

class _Splash extends SplashDone {
  @override
  bool build() => true;
}
