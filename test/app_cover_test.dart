import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/services/app_cover.dart';
import 'package:vaulty/services/settings.dart';

/// The cover iOS puts over the page for its app switcher (#129). What it looks
/// like there is checked on a phone: this is what the app tells it.
final _page = ValueNotifier('');

/// What the last frame showed.
var _drawn = '';

void main() {
  const channel = MethodChannel('vaulty/cover');
  final told = <(String, Object?)>[];
  var drawnWhenLifted = '';

  Future<void> open(WidgetTester tester, {required bool lock}) async {
    told.clear();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      told.add((call.method, call.arguments));
      if (call.method == 'lift') drawnWhenLifted = _drawn;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    _page.value = 'the item';
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsProvider.overrideWith(() => _Settings(AppSettings(onboarded: true, lockEnabled: lock)))],
        child: const MaterialApp(home: _Page()),
      ),
    );
  }

  void go(WidgetTester tester, List<AppLifecycleState> states) {
    for (final s in states) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
  }

  const away = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
  const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];
  final iPhone = TargetPlatformVariant.only(TargetPlatform.iOS);

  testWidgets('is used only while App lock is on', variant: iPhone, (tester) async {
    await open(tester, lock: false);
    expect(told, [('use', false)]);
    final settings = ProviderScope.containerOf(tester.element(find.byType(_Page))).read(settingsProvider.notifier);
    await settings.change((s) => s.copyWith(lockEnabled: true));
    await tester.pump();
    expect(told.last, ('use', true));
    await settings.change((s) => s.copyWith(lockEnabled: false));
    await tester.pump();
    expect(told.last, ('use', false));
    expect(told, hasLength(3));
  });

  testWidgets('goes only once the app has drawn again', variant: iPhone, (tester) async {
    await open(tester, lock: true);
    go(tester, away);
    await tester.pump();
    expect(told, [('use', true)], reason: 'away');

    go(tester, back);
    _page.value = 'the lock screen';
    expect(told, [('use', true)], reason: 'nothing drawn yet');
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(told.last, ('lift', null));
    expect(drawnWhenLifted, 'the lock screen');
  });

  testWidgets('Android has none', variant: TargetPlatformVariant.only(TargetPlatform.android), (tester) async {
    await open(tester, lock: true);
    go(tester, [...away, ...back]);
    await tester.pump();
    await tester.pump();
    expect(told, isEmpty);
  });
}

class _Page extends ConsumerStatefulWidget {
  const _Page();

  @override
  ConsumerState<_Page> createState() => _PageState();
}

class _PageState extends ConsumerState<_Page> {
  @override
  Widget build(BuildContext context) {
    ref.listen(appCoverProvider, (_, _) {});
    return ValueListenableBuilder(valueListenable: _page, builder: (_, text, _) => Text(_drawn = text));
  }
}

class _Settings extends SettingsNotifier {
  _Settings(this._initial);

  final AppSettings _initial;

  @override
  AppSettings build() => _initial;

  @override
  Future<void> change(AppSettings Function(AppSettings) edit) async => state = edit(state);
}
