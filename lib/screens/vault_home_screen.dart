import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/memory.dart';
import '../services/analytics.dart';
import '../services/backup_reminder.dart';
import '../services/personalization.dart';
import '../services/settings.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/flow_sheet.dart';
import '../widgets/glass.dart';
import '../widgets/glyphs.dart';
import '../widgets/group_widgets.dart';
import '../widgets/read_only.dart';
import '../widgets/mascot.dart';
import '../widgets/memory_cards.dart';
import '../widgets/tag_widgets.dart';
import 'backup_screen.dart';
import 'capture/capture_sheet.dart';
import 'capture/quick_capture_screen.dart';

class VaultHomeScreen extends ConsumerStatefulWidget {
  const VaultHomeScreen({super.key, required this.onOpenRadar, required this.onOpenSearch, required this.onOpenMe});

  final VoidCallback onOpenRadar;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenMe;

  @override
  ConsumerState<VaultHomeScreen> createState() => _VaultHomeScreenState();
}

/// Memory Bank filters: categories first, then the user's own tags.
class _Filter {
  const _Filter(this.label, this.test);
  final String label;
  final bool Function(Memory) test;
}

class _VaultHomeScreenState extends ConsumerState<VaultHomeScreen> {
  int _filter = 0;

  List<_Filter> _filters(List<Tag> tags) => [
    // Dated items are under Coming up and on the Radar, so the first tab
    // holds the rest, and says so: "All" read as a count of everything (#39).
    _Filter('No date', (m) => !m.hasExpiry),
    _Filter('Docs', (m) => m.category == MemoryCategory.expiryDoc),
    _Filter('Subs', (m) => m.category == MemoryCategory.subscription),
    _Filter('Facts', (m) => m.category == MemoryCategory.staticFact),
    _Filter('Sizes', (m) => m.category == MemoryCategory.measurement),
    _Filter('Other', (m) => m.category == MemoryCategory.other),
    for (final t in tags)
      if (!t.isPerson && t.uses > 0) _Filter('#${t.name}', (m) => m.tags.any((x) => x.id == t.id)),
  ];

  @override
  Widget build(BuildContext context) {
    final vault = ref.watch(vaultProvider);
    final items = vault.value ?? const <Memory>[];
    final radar = ref.watch(radarProvider);
    // A group picked on the chips narrows Coming up and People to its people.
    final filter = ref.watch(groupFilterProvider);
    final comingUp = filter.memories(ref.watch(comingUpProvider));
    final groupRadar = filter.memories(radar);
    final people = filter.people(ref.watch(peopleRowProvider));
    final group = filter.group;
    final tags = ref.watch(tagsProvider).value ?? const <Tag>[];
    final (lastBackup, backupEvery, backupSnoozed) = ref.watch(
      settingsProvider.select((s) => (s.lastBackup, s.backupEveryDays, s.backupSnoozedUntil)),
    );
    final backupDue = backupIsDue(
      items: items,
      lastBackup: lastBackup,
      everyDays: backupEvery,
      now: DateTime.now(),
      snoozedUntil: backupSnoozed,
    );

    final filters = _filters(tags);
    final active = _filter < filters.length ? _filter : 0;
    final counts = [for (final f in filters) items.where(f.test).length];
    // Hide empty category tabs (except "All") so the row stays tight.
    final visible = [
      for (var i = 0; i < filters.length; i++)
        if (i == 0 || counts[i] > 0) i,
    ];
    final bank = items.where(filters[active].test).toList();

    return PageScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: _Header(
            items: items,
            // The greeting counts what the picked group's chips show.
            radar: groupRadar,
            groupName: group?.name,
            onSearch: widget.onOpenSearch,
            onMe: widget.onOpenMe,
          ),
        ),
        if (vault.isLoading && !vault.hasValue)
          const SliverFillRemaining(child: Center(child: Spinner()))
        else if (vault.hasError && !vault.hasValue)
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(title: 'The vault won’t open', subtitle: '${vault.error}', mood: MascotMood.wow),
          )
        else if (items.isEmpty) ...[
          // Even before the first memory, someone can be added from here, and
          // people already added stay in view.
          const SliverToBoxAdapter(child: GroupChips()),
          const SliverToBoxAdapter(child: SectionHeader(title: 'People')),
          SliverToBoxAdapter(child: PeopleStrip(people: people)),
          if (group != null && people.isEmpty) SliverToBoxAdapter(child: EmptyGroupNote(group: group)),
          const SliverFillRemaining(hasScrollBody: false, child: _EmptyVault()),
        ]
        else ...[
          if (backupDue)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(Space.l, 20, Space.l, 0),
                child: _BackupCard(count: items.length, lastBackup: lastBackup, everyDays: backupEvery),
              ),
            ),
          const SliverToBoxAdapter(child: GroupChips()),
          if (group != null && comingUp.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(Space.page, 14, Space.page, 0),
                child: Text(
                  'Nothing coming up for ${group.name} in the next two months.',
                  style: context.type.bodySoft,
                ),
              ),
            ),
          if (comingUp.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(Space.l, 20, Space.l, 0),
                child: HeroCard(memory: comingUp.first),
              ),
            ),
            if (comingUp.length > 1) ...[
              SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'Coming up',
                  // The Radar also holds what's too far off for the home screen.
                  action: groupRadar.length > comingUp.take(5).length ? 'All ${groupRadar.length}' : 'Radar',
                  onAction: widget.onOpenRadar,
                ),
              ),
              SliverToBoxAdapter(child: MemoryList(items: comingUp.skip(1).take(4).toList())),
            ],
          ],
          // Always there, so someone can be added from the "New" bubble.
          const SliverToBoxAdapter(child: SectionHeader(title: 'People')),
          SliverToBoxAdapter(child: PeopleStrip(people: people)),
          if (group != null && people.isEmpty) SliverToBoxAdapter(child: EmptyGroupNote(group: group)),
          const SliverToBoxAdapter(
            child: SectionHeader(title: 'Memory bank', padding: EdgeInsets.fromLTRB(Space.page, 28, Space.page, 6)),
          ),
          SliverToBoxAdapter(
            child: UnderlineTabs(
              labels: [for (final i in visible) filters[i].label],
              counts: [for (final i in visible) counts[i]],
              index: visible.indexOf(active).clamp(0, visible.length - 1),
              onChanged: (i) => setState(() => _filter = visible[i]),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 14)),
          if (bank.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.l),
                child: VCard(
                  child: Row(
                    children: [
                      const Mascot(size: 54, mood: MascotMood.wink, animate: false),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          active == 0
                              ? 'Stash the little things too: shoe sizes, paint codes, the Wi-Fi password.'
                              : 'Nothing here yet.',
                          style: context.type.bodySoft,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            SliverToBoxAdapter(child: MemoryGrid(items: bank)),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 130)),
      ],
    );
  }
}

/// The line under the greeting. With a group picked, it counts that group's
/// dates only and says so.
@visibleForTesting
String homeSummary({required bool empty, required int week, required int month, String? group}) {
  if (empty) return 'Your vault is ready when you are.';
  final forGroup = group == null ? '' : ' for $group';
  if (week > 0) return '$week ${week == 1 ? 'thing needs' : 'things need'} you this week$forGroup.';
  if (month > 0) return 'Quiet week. $month coming up$forGroup this month.';
  return group == null ? 'All clear. Nothing due this month.' : 'Nothing due for $group this month.';
}

class _Header extends ConsumerWidget {
  const _Header({required this.items, required this.radar, this.groupName, required this.onSearch, required this.onMe});

  final List<Memory> items;
  final List<Memory> radar;

  /// The group picked on the chips, if any; [radar] is already narrowed to it.
  final String? groupName;
  final VoidCallback onSearch;
  final VoidCallback onMe;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vc;
    final settings = ref.watch(settingsProvider);
    final name = settings.name.trim();
    final week = radar.where((m) => m.daysLeft! <= 7).length;
    final month = radar.where((m) => m.daysLeft! <= 30).length;
    final hour = DateTime.now().hour;
    final greeting = hour < 5
        ? 'Up late'
        : hour < 12
        ? 'Good morning'
        : hour < 18
        ? 'Good afternoon'
        : 'Good evening';
    final summary = homeSummary(empty: items.isEmpty, week: week, month: month, group: groupName);

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.page, 8, Space.page, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // One Expanded, not Flexible + Spacer: two flex children split
                // the free space in half, and the half the streak pill didn't
                // use was left as an empty gap after the profile button.
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: settings.streak > 1 ? _Streak(days: settings.streak) : const Wordmark(size: 26),
                  ),
                ),
                const SizedBox(width: 8),
                // Like Hide amounts in budgetify: one tap masks every value
                // on the cards for when someone's looking over your shoulder.
                EyeToggle(
                  hidden: settings.hideValues,
                  onTap: () => ref.read(settingsProvider.notifier).change((s) => s.copyWith(hideValues: !s.hideValues)),
                ),
                const SizedBox(width: 8),
                VIconButton(G.search, onTap: onSearch, label: 'Search', filled: true),
                const SizedBox(width: 8),
                Pressable(
                  onTap: onMe,
                  semanticLabel: 'Your settings',
                  scale: .9,
                  child: Container(
                    width: 44,
                    height: 44,
                    padding: const EdgeInsets.all(4),
                    decoration: glassCircle(context),
                    child: Monogram(
                      tag: Tag(id: 'me', name: name.isEmpty ? 'You' : name, kind: TagKind.person),
                      size: 34,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: '$greeting${name.isEmpty ? '.' : ','}'),
                  if (name.isNotEmpty) ...[
                    const TextSpan(text: '\n'),
                    TextSpan(text: '$name.', style: context.type.accent),
                  ],
                ],
              ),
              style: context.type.display,
            ),
            const SizedBox(height: 10),
            Text(summary, style: context.type.bodySoft.copyWith(color: c.inkSoft)),
          ],
        ),
      ),
    );
  }
}

/// Shown while a backup is due and the vault has changes that aren't in one.
class _BackupCard extends ConsumerWidget {
  const _BackupCard({required this.count, required this.lastBackup, required this.everyDays});

  final int count;
  final DateTime? lastBackup;
  final int everyDays;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vc;
    final last = lastBackup;
    final days = last == null ? 0 : DateUtils.dateOnly(DateTime.now()).difference(DateUtils.dateOnly(last)).inDays;
    return VCard(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              VIcon(G.shield, size: 20, color: c.warn),
              const SizedBox(width: 10),
              Expanded(
                child: Text(last == null ? 'Back up your vault' : 'Time for a backup', style: context.type.item),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            last == null
                ? '$count ${count == 1 ? 'memory lives' : 'memories live'} only on this phone. '
                      'If it’s lost, so are they.'
                : 'Your last backup was $days ${days == 1 ? 'day' : 'days'} ago, and things have changed since.',
            style: context.type.bodySoft,
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              VButton(
                label: 'Back up now',
                icon: G.upload,
                height: 44,
                expand: false,
                onPressed: () =>
                    Navigator.of(context).push(screenRoute<void>(AppScreen.backup, (_) => const BackupScreen())),
              ),
              VButton(
                label: 'Later',
                kind: ButtonStyleKind.ghost,
                height: 44,
                expand: false,
                onPressed: () => ref
                    .read(settingsProvider.notifier)
                    .change(
                      (s) => s.copyWith(backupSnoozedUntil: DateTime.now().add(Duration(days: min(7, everyDays)))),
                    ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Streak extends StatelessWidget {
  const _Streak({required this.days});
  final int days;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return Semantics(
      label: '$days day streak',
      excludeSemantics: true,
      child: LayoutBuilder(
        // On a narrow phone (or with large text) the header can't fit the
        // full label beside its three buttons: the flame and the number carry it.
        builder: (context, box) => Container(
          height: 44,
          padding: const EdgeInsets.fromLTRB(7, 0, 15, 0),
          decoration: glassDecoration(context, radius: 999),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(color: context.isDark ? c.acid : c.ink, shape: BoxShape.circle),
                alignment: Alignment.center,
                child: VIcon(G.flame, size: 16, color: context.isDark ? const Color(0xFF151419) : c.acid, stroke: 2),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  box.maxWidth >= MediaQuery.textScalerOf(context).scale(170) ? '$days-day streak' : '$days',
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.fade,
                  style: context.type.item.copyWith(fontSize: 14),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyVault extends ConsumerWidget {
  const _EmptyVault();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final examples = examplesFor(ref.watch(settingsProvider.select((s) => s.goals)));
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.page, 28, Space.page, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          VCard(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Mascot(size: 64, prop: MascotProp.sparkles, animate: false),
                    Spacer(),
                  ],
                ),
                const SizedBox(height: 14),
                Text('Start with one thing\nyou always forget.', style: context.type.headline.copyWith(fontSize: 26)),
                const SizedBox(height: 8),
                Text('Type it the way you’d text a friend. Vaulty figures out the rest.', style: context.type.bodySoft),
                const SizedBox(height: 18),
                VButton(label: 'Add your first memory', icon: G.plus, onPressed: () => showCaptureSheet(context)),
              ],
            ),
          ),
          const SizedBox(height: 26),
          const Eyebrow('Try saying'),
          const SizedBox(height: 10),
          for (final e in examples)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Pressable(
                onTap: () {
                  if (blockedWhileReadOnly(context)) return;
                  Analytics.track(UsageEvent.captureStarted(CaptureSource.example));
                  presentFlow<void>(
                    context,
                    AppScreen.quickCapture,
                    (_) => QuickCaptureScreen(initialText: e, source: CaptureSource.example),
                  );
                },
                child: Row(
                  children: [
                    VIcon(G.arrowUpRight, size: 15, color: context.vc.inkFaint),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(e, style: context.type.body.copyWith(color: context.vc.inkSoft)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
