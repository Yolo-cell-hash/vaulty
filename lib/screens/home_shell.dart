import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/analytics.dart';
import '../services/draft_store.dart';
import '../services/invites.dart';
import '../services/settings.dart';
import '../state/account_state.dart';
import '../state/invite_state.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/flow_sheet.dart';
import '../widgets/glass.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';
import '../widgets/splash_intro.dart';
import '../widgets/update_prompt.dart';
import '../widgets/usage_sheet.dart';
import 'capture/capture_sheet.dart';
import 'capture/quick_capture_screen.dart';
import 'capture/shared_items.dart';
import 'invite_screen.dart';
import 'me_screen.dart';
import 'radar_screen.dart';
import 'search_screen.dart';
import 'vault_home_screen.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _tab = 0;

  static const _screens = [AppScreen.vault, AppScreen.radar, AppScreen.search, AppScreen.you];

  /// One per tab, so the status-bar tap (iOS) and a second tap on the tab
  /// scroll only the page that's showing.
  final _scrolls = List.generate(4, (_) => ScrollController());

  bool _settledIn = false;
  final _shared = GlobalKey<SharedItemsState>();

  bool _toldAboutCode = false;

  /// True while the close question is up, so a second back doesn't stack another.
  bool _askingToClose = false;

  @override
  void initState() {
    super.initState();
    Analytics.show(_screens[_tab]);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(settingsProvider.notifier).change((s) => s.withStreakTick(DateTime.now()));
      _onceSettledIn();
    });
  }

  /// Once per launch, after the intro and any unlock, so nothing sits on top
  /// of the lock screen. First anything shared from another app, which is what
  /// the person just did, then any text that was being typed when the phone
  /// closed the app. Then the question about usage data, where it has to be
  /// asked, and the update check, which itself runs about once a day.
  void _onceSettledIn() {
    if (_settledIn || !mounted || !(Platform.isAndroid || Platform.isIOS)) return;
    final locked = ref.read(settingsProvider).lockEnabled && !ref.read(unlockedProvider);
    if (!ref.read(splashDoneProvider) || locked) return;
    _settledIn = true;
    unawaited(() async {
      final quiet = Future<void>.delayed(const Duration(seconds: 2));
      await _shared.currentState?.settled;
      await _pickUpDraft();
      await quiet;
      if (mounted) await askAboutUsage(context, ref);
      if (mounted) await checkForUpdate(context, ref);
    }());
  }

  /// Opens "Type it" again with what was typed. Not over a page that a tapped
  /// reminder opened, or a vault that can't be changed: it then waits for the
  /// next "Type it", or the next start.
  Future<void> _pickUpDraft() async {
    if (ref.read(readOnlyProvider)) return;
    final draft = await DraftStore.load();
    if (draft == null || !mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return;
    final (screen, page) = typeIt(draft);
    await presentFlow<void>(context, screen, page);
  }

  /// A friend's code typed before signing up is entered once there's an
  /// account, so this is the place to say it didn't work: when nothing covers
  /// the page any more, the recovery key included.
  void _tellAboutCode() {
    final reason = ref.watch(inviteProvider);
    final locked = ref.watch(settingsProvider.select((s) => s.lockEnabled)) && !ref.watch(unlockedProvider);
    final onTop = ref.watch(splashDoneProvider) && !locked && (ModalRoute.isCurrentOf(context) ?? true);
    if (reason == null || !onTop || _toldAboutCode) return;
    _toldAboutCode = true;
    final again = reason == InviteRefusal.unknown || reason == InviteRefusal.own;
    final nav = Navigator.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showToast(
        context,
        'Your invite code didn’t work. ${refusalLine(reason)}',
        icon: G.warning,
        action: again
            ? ToastAction(
                'Enter again',
                () => nav.push(screenRoute<void>(AppScreen.invite, (_) => const InviteScreen())),
                stays: true,
              )
            : null,
      );
    });
  }

  @override
  void dispose() {
    for (final s in _scrolls) {
      s.dispose();
    }
    super.dispose();
  }

  /// Back on the home tabs would otherwise close the app without a word, so
  /// ask first. While the lock screen or the launch intro covers everything,
  /// the dialog would open out of sight underneath, so back just closes then.
  Future<void> _confirmClose() async {
    if (_askingToClose) return;
    final locked = ref.read(settingsProvider).lockEnabled && !ref.read(unlockedProvider);
    if (ref.read(splashDoneProvider) && !locked) {
      _askingToClose = true;
      final close = await confirmDialog(
        context,
        title: 'Close Vaulty?',
        message: 'Everything stays saved on this phone.',
        confirm: 'Close',
      );
      _askingToClose = false;
      if (!close || !mounted) return;
    }
    // What Flutter does itself when back reaches the first page.
    await SystemNavigator.pop();
  }

  void _select(int i) {
    if (i == _tab) {
      // Tapping the open tab again goes back to its top.
      final s = _scrolls[i];
      if (s.hasClients && s.offset > 0) {
        s.animateTo(0, duration: const Duration(milliseconds: 450), curve: Curves.easeOutCubic);
      }
      return;
    }
    HapticFeedback.selectionClick();
    setState(() => _tab = i);
    Analytics.show(_screens[i]);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(splashDoneProvider, (_, _) => _onceSettledIn());
    ref.listen(unlockedProvider, (_, _) => _onceSettledIn());
    _tellAboutCode();
    final name = ref.watch(settingsProvider.select((s) => s.name.trim()));
    final tabs = [
      (
        const Wordmark(size: 20),
        VaultHomeScreen(onOpenRadar: () => _select(1), onOpenSearch: () => _select(2), onOpenMe: () => _select(3)),
      ),
      (const Text('Radar'), const RadarScreen()),
      (const Text('Search'), SearchScreen(active: _tab == 2)),
      (Text(name.isEmpty ? 'You' : name), const MeScreen()),
    ];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmClose();
      },
      child: SharedItems(
        key: _shared,
        child: PrimaryScrollController(
          controller: _scrolls[_tab],
          child: Scaffold(
            extendBody: true,
            body: IndexedStack(
              index: _tab,
              children: [
                for (var i = 0; i < tabs.length; i++)
                  PrimaryScrollController(
                    controller: _scrolls[i],
                    child: ScrollEdgeBar(title: tabs[i].$1, threshold: i == 0 ? 96 : 56, child: tabs[i].$2),
                  ),
              ],
            ),
            bottomNavigationBar: _FloatingNav(
              index: _tab,
              onSelect: _select,
              onCapture: () => showCaptureSheet(context),
            ),
          ),
        ),
      ),
    );
  }
}

class _FloatingNav extends StatelessWidget {
  const _FloatingNav({required this.index, required this.onSelect, required this.onCapture});

  final int index;
  final ValueChanged<int> onSelect;
  final VoidCallback onCapture;

  static const _tabs = [(G.vault, 'Vault'), (G.radar, 'Radar'), (G.search, 'Search'), (G.profile, 'You')];

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final bottom = MediaQuery.paddingOf(context).bottom;
    // Fixed 66pt capsule; the icons carry it, so labels barely scale.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Padding(
        padding: context.pageInsets + EdgeInsets.fromLTRB(Space.page, 0, Space.page, bottom + 10),
        child: Row(
          children: [
            Expanded(
              child: FrostedGlass(
                padding: const EdgeInsets.all(6),
                child: SizedBox(
                  height: 54,
                  child: Row(
                    children: [
                      for (var i = 0; i < _tabs.length; i++)
                        Expanded(
                          child: Pressable(
                            onTap: () => onSelect(i),
                            haptic: false,
                            scale: .92,
                            semanticLabel: _tabs[i].$2,
                            selected: i == index,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 260),
                              curve: Curves.easeOutCubic,
                              decoration: i == index
                                  ? lensDecoration(context)
                                  : const BoxDecoration(borderRadius: BorderRadius.all(Radius.circular(999))),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  VIcon(
                                    _tabs[i].$1,
                                    size: 22,
                                    color: i == index ? _active(context) : c.inkSoft,
                                    stroke: i == index ? 2 : 1.8,
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    _tabs[i].$2,
                                    maxLines: 1,
                                    style: context.type.caption.copyWith(
                                      fontSize: 11,
                                      height: 1,
                                      fontWeight: i == index ? FontWeight.w700 : FontWeight.w600,
                                      color: i == index ? _active(context) : c.inkSoft,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Pressable(
              onTap: onCapture,
              scale: .9,
              semanticLabel: 'Add a memory',
              child: Container(
                width: 66,
                height: 66,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color.lerp(c.brandDeep, Colors.white, .16)!, c.brandDeep],
                  ),
                  border: Border.all(color: Colors.white.withValues(alpha: .42)),
                  boxShadow: [
                    BoxShadow(color: c.brandDeep.withValues(alpha: .32), blurRadius: 24, offset: const Offset(0, 9)),
                  ],
                ),
                alignment: Alignment.center,
                child: const VIcon(G.plus, size: 28, color: Colors.white, stroke: 2.4),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Brand violet on the light lens; a pale lilac reads better in the dark.
  Color _active(BuildContext context) => context.isDark ? const Color(0xFFCAC2F9) : context.vc.brand;
}
