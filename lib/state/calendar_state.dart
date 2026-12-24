import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/calendar_service.dart';
import '../services/settings.dart';
import 'today_state.dart';

/// Whether Vaulty may use the phone's calendars. Refreshed when the app
/// resumes, along with [upcomingEventsProvider].
final calendarAccessProvider = FutureProvider<bool>((ref) => CalendarService.hasAccess());

/// What's coming up in the phone's calendars, when the Radar shows them.
final upcomingEventsProvider = FutureProvider<List<CalendarOccurrence>>((ref) async {
  final (on, own) = ref.watch(settingsProvider.select((s) => (s.showCalendarEvents, s.calendarId)));
  ref.watch(todayProvider.select((t) => t.day));
  if (!on || !await ref.watch(calendarAccessProvider.future)) return const [];
  return CalendarService.upcoming(exclude: own);
});
