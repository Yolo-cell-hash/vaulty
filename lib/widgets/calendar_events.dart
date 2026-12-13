import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/memory.dart' show timeLabel;
import '../services/analytics.dart';
import '../services/calendar_service.dart';
import '../state/calendar_state.dart';
import '../theme/app_theme.dart';
import 'common.dart';
import 'glyphs.dart';
import 'memory_cards.dart';

/// The day to file an event under: today for one that's already under way.
DateTime eventDay(CalendarOccurrence e, DateTime now) {
  final day = DateUtils.dateOnly(e.start), today = DateUtils.dateOnly(now);
  return day.isBefore(today) ? today : day;
}

/// "All day", "09:30 – 10:00", or "Until 10:00" for one that began before today.
String eventTime(CalendarOccurrence e, DateTime now) {
  if (e.allDay) return 'All day';
  String at(DateTime d) => timeLabel(d.hour * 60 + d.minute);
  final today = DateUtils.dateOnly(now);
  if (e.start.isBefore(today)) return DateUtils.isSameDay(e.end, now) ? 'Until ${at(e.end)}' : 'All day';
  return e.end.isAfter(e.start) ? '${at(e.start)} – ${at(e.end)}' : at(e.start);
}

/// The phone's own events on the Radar. Busy weeks start folded, so meetings
/// don't push the vault's dates off the screen.
class CalendarEventList extends StatefulWidget {
  const CalendarEventList({super.key, required this.events});

  final List<CalendarOccurrence> events;

  static const folded = 4;

  @override
  State<CalendarEventList> createState() => _CalendarEventListState();
}

class _CalendarEventListState extends State<CalendarEventList> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final all = widget.events;
    // Folding away a single row would save no space.
    final fold = !_open && all.length > CalendarEventList.folded + 1;
    final shown = fold ? all.take(CalendarEventList.folded).toList() : all;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.l),
      child: VCard(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            for (final (i, e) in shown.indexed) ...[if (i > 0) const Hairline(indent: 74), _EventRow(event: e)],
            if (fold) ...[
              const Hairline(),
              Pressable(
                onTap: () => setState(() => _open = true),
                scale: .99,
                highlight: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Center(
                    child: Text(
                      'Show all ${all.length}',
                      style: context.type.caption.copyWith(color: context.vc.brand, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EventRow extends ConsumerWidget {
  const _EventRow({required this.event});

  final CalendarOccurrence event;

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    Analytics.track(UsageEvent.calendarEventOpened());
    final toast = toaster(context);
    final opened = await CalendarService.open(event).catchError((Object _) => false);
    if (!opened) toast('Couldn’t open that event', icon: G.calendar);
    // It may have been edited there, or be gone already.
    if (context.mounted) ref.invalidate(upcomingEventsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = DateTime.now();
    final day = eventDay(event, now);
    final away = DateTime.utc(
      day.year,
      day.month,
      day.day,
    ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
    final when = switch (away) {
      0 => 'Today',
      1 => 'Tomorrow',
      _ => DateFormat('EEE').format(day),
    };
    final time = eventTime(event, now);
    return Pressable(
      onTap: () => _open(context, ref),
      scale: .99,
      highlight: true,
      semanticLabel: [
        event.title,
        '${DateFormat('EEEE d MMMM').format(day)}, $time',
        if (event.location.isNotEmpty) event.location,
        'From your calendar',
      ].join('. '),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            DateBlock(date: day),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(event.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.item),
                  const SizedBox(height: 3),
                  Text(
                    [time, if (event.location.isNotEmpty) event.location].join('  ·  '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.caption,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(when, style: context.type.caption),
          ],
        ),
      ),
    );
  }
}
