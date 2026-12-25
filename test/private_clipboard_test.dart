import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/memory_detail_screen.dart';
import 'package:vaulty/screens/recovery_key_screen.dart';
import 'package:vaulty/services/private_clipboard.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';

/// What's copied from the vault isn't put on show, and a secret doesn't stay
/// on the clipboard (#108).
void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('vaulty/clipboard');
  late List<Object?> private, plain;
  late bool works;
  bool? answer;

  setUp(() {
    private = [];
    plain = [];
    works = true;
    answer = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (!works) throw PlatformException(code: 'CLIPBOARD');
      expect(call.method, 'copy');
      private.add(call.arguments);
      return answer;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') plain.add((call.arguments as Map)['text']);
      return null;
    });
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('Android: everything is private, and a secret is cleared', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await PrivateClipboard.copy('A1B2', secret: true);
    await PrivateClipboard.copy('42', secret: false);
    expect(private, [
      {'text': 'A1B2', 'seconds': 120},
      {'text': '42'},
    ]);
    expect(plain, isEmpty);
  });

  test('iOS: only a secret needs it', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await PrivateClipboard.copy('A1B2', secret: true);
    await PrivateClipboard.copy('42', secret: false);
    expect(private, [
      {'text': 'A1B2', 'seconds': 120},
    ]);
    expect(plain, ['42']);
  });

  test('when the phone refuses, it still copies', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    works = false;
    await PrivateClipboard.copy('A1B2', secret: true);
    expect(plain, ['A1B2']);
  });

  test('says when the keyboard may show it: Android before 13 (#134)', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    answer = true;
    expect(await PrivateClipboard.copy('A1B2', secret: true), isTrue);
    answer = false;
    expect(await PrivateClipboard.copy('A1B2', secret: true), isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    answer = null;
    expect(await PrivateClipboard.copy('A1B2', secret: true), isFalse);
  });

  for (final old in [true, false]) {
    testWidgets('the recovery key’s message on ${old ? 'Android 12' : 'Android 13'}', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      answer = old;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: RecoveryKeyScreen(recovery: RecoveryKey.generate()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(find.text(PrivateClipboard.mayShow), old ? findsOneWidget : findsNothing);
      expect(find.textContaining('within 2 minutes'), old ? findsNothing : findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      debugDefaultTargetPlatformOverride = null;
    });
  }

  for (final secret in [true, false]) {
    testWidgets('the notes of ${secret ? 'a secret' : 'an item'} are copied privately too', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final now = DateTime.now();
      final item = Memory(
        id: 'wifi',
        title: 'Wi-Fi',
        rawContent: 'sunshine22',
        isSensitive: secret,
        createdAt: now,
        updatedAt: now,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(() => _Settings(const AppSettings(onboarded: true))),
            vaultProvider.overrideWith(() => _Vault([item])),
            tagsProvider.overrideWith((ref) async => const []),
            archivedProvider.overrideWith((ref) async => const []),
          ],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: const MemoryDetailScreen(memoryId: 'wifi'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (secret) {
        // Behind the phone's own unlock, which a test can't pass.
        expect(find.text('sunshine22'), findsNothing);
      } else {
        await tester.longPressAt(tester.getTopLeft(find.text('sunshine22')) + const Offset(20, 10));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy'));
        await tester.pump();
        expect(private, [
          {'text': 'sunshine22'},
        ]);
        expect(plain, isEmpty);
        expect(find.text('Copied'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      debugDefaultTargetPlatformOverride = null;
    });
  }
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
