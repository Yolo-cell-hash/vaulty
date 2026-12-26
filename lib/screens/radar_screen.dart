import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/memory.dart';
import '../services/calendar_service.dart';
import '../services/review_service.dart';
import '../state/calendar_state.dart';
import '../state/account_state.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import '../widgets/calendar_events.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/group_widgets.dart';
import '../widgets/mascot.dart';
import '../widgets/memory_cards.dart';
import '../widgets/renew_sheet.dart';
import '../widgets/swipe_actions.dart';
import 'capture/draft.dart';

class RadarScreen extends ConsumerWidget {
  const RadarScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vc;
    final all = ref.watch(radarProvider);
    // The group picked on the home screen's chips narrows this too. Calendar
    // events aren't about anyone in the vault, so they show under All only.
    final filter = ref.watch(groupFilterProvider);
    final radar = filter.memories(all);
    // Dates brought in with Import are already here, counting down.
    final events = [
      if (filter.isAll)
        for (final e in ref.watch(upcomingEventsProvider).value ?? const <CalendarOccurrence>[])
          if (!alreadyInVault(memoryFromEvent(e), all)) e,
    ];
    final groups = <(String, List<Memory>)>[
      ('Overdue', radar.where((m) => m.dueIn! < 0).toList()),
      ('Next 2 weeks', radar.where((m) => m.dueIn! >= 0 && m.dueIn! <= 14).toList()),
      ('Renew now', radar.where((m) => m.needsRenewalNow).toList()),
      ('Next 2 months', radar.where((m) => m.dueIn! > 14 && m.dueIn! <= 60).toList()),
      ('Later', radar.where((m) => m.dueIn! > 60 && !m.needsRenewalNow).toList()),
    ];
    final urgent = groups[0].$2.length + groups[1].$2.length;
    final soon = groups[2].$2.length + groups[3].$2.length;

    return PageScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Space.page, 20, Space.page, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Radar', style: context.type.display),
                  const SizedBox(height: 6),
                  Text('Everything with a date, most urgent first.', style: context.type.bodySoft),
                ],
              ),
            ),
          ),
        ),
        const SliverToBoxAdapter(child: GroupChips(padding: EdgeInsets.only(top: 16))),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.page, 0, Space.page, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: _Stat(value: urgent, label: 'Urgent', color: urgent > 0 ? c.danger : null),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _Stat(value: soon, label: 'Soon'),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _Stat(value: groups[4].$2.length, label: 'Later'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (radar.isEmpty && events.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              title: filter.isAll ? 'Nothing on the radar' : 'Nothing on the radar for ${filter.group!.name}',
              subtitle: filter.isAll
                  ? 'Give anything a date and it shows up here, counting down.'
                  : 'Dates tagged with someone in ${filter.group!.name} show up here.',
              mood: MascotMood.sleepy,
              prop: MascotProp.zzz,
            ),
          )
        else
          for (final (i, (title, items)) in groups.indexed) ...[
            // After what's overdue or close, before what can wait.
            if (i == 3 && events.isNotEmpty) ...[
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(Space.page, 30, Space.page, 10),
                  child: Eyebrow('In your calendar  ·  next ${CalendarService.lookAhead} days'),
                ),
              ),
              SliverToBoxAdapter(child: CalendarEventList(events: events)),
            ],
            if (items.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(Space.page, 30, Space.page, 10),
                  child: Eyebrow('$title  ·  ${items.length}', color: title == 'Overdue' ? c.danger : null),
                ),
              ),
              SliverToBoxAdapter(
                child: MemoryList(
                  items: items,
                  rowBuilder: (m, row) => _SwipeToArchive(memory: m, child: row),
                ),
              ),
            ],
          ],
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.page, 18, Space.page, 0),
            child: Text(
              radar.isEmpty
                  ? ''
                  : 'Swipe right when you’ve renewed something, left to archive. Birthdays and anything that repeats roll over on their own.',
              style: context.type.caption.copyWith(color: c.inkFaint),
            ),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 130)),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label, this.color});

  final int value;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return VCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$value', style: context.type.numeral(38, color)),
          const SizedBox(height: 6),
          FitLabel(child: Eyebrow(label)),
        ],
      ),
    );
  }
}

class _SwipeToArchive extends ConsumerWidget {
  const _SwipeToArchive({required this.memory, required this.child});

  final Memory memory;
  final Widget child;

  Future<void> _renew(BuildContext context, WidgetRef ref) async {
    final toast = toaster(context);
    // Read now: the sign-in gate can take this page's place meanwhile.
    final vault = ref.read(vaultProvider.notifier);
    final date = await showRenewSheet(context, memory);
    if (date != null) {
      await vault.renew(memory, date);
      toast('Renewed until ${dateFmt.format(date)}');
      if (context.mounted) ReviewService.maybeAsk(ref);
    }
  }

  Future<void> _archive(BuildContext context, WidgetRef ref) async {
    final toast = toaster(context);
    final notifier = ref.read(vaultProvider.notifier);
    await notifier.setArchived(memory.id, true);
    toast(
      'Archived “${memory.title}”',
      icon: G.archive,
      action: ToastAction('Undo', () => notifier.setArchived(memory.id, false)),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Nothing to swipe while the vault is read-only.
    if (ref.watch(readOnlyProvider)) return child;
    final c = context.vc;
    final renewable = memory.canRenew;
    if (context.isCupertino) {
      // iOS rows reveal buttons: tap one, or swipe all the way through.
      return SwipeActions(
        key: ValueKey('radar-${memory.id}'),
        leading: !renewable
            ? null
            : SwipeAction(label: 'Renewed', glyph: G.repeat, color: c.ok, onTrigger: () => _renew(context, ref)),
        trailing: SwipeAction(
          label: 'Archive',
          glyph: G.archive,
          color: c.brand,
          removes: true,
          onTrigger: () => _archive(context, ref),
        ),
        child: child,
      );
    }
    return Dismissible(
      key: ValueKey('radar-${memory.id}'),
      direction: renewable ? DismissDirection.horizontal : DismissDirection.endToStart,
      // Swipe right: renewed it. Swipe left: archive.
      background: Container(
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 22),
        color: c.okSoft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            VIcon(G.repeat, size: 18, color: c.ok),
            const SizedBox(width: 8),
            Text(
              'Renewed',
              style: context.type.caption.copyWith(color: c.ok, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
      secondaryBackground: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 22),
        color: c.sunken,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Archive',
              style: context.type.caption.copyWith(color: c.ink, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 8),
            VIcon(G.archive, size: 18, color: c.ink),
          ],
        ),
      ),
      // Archive inside confirmDismiss so the row leaves the list before the
      // dismiss animation finishes (onDismissed would race the async reload).
      confirmDismiss: (direction) async {
        HapticFeedback.mediumImpact();
        if (direction == DismissDirection.startToEnd) {
          await _renew(context, ref);
          return false; // The row stays; it just moves to its new slot.
        }
        await _archive(context, ref);
        return true;
      },
      child: child,
    );
  }
}
