import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/memory.dart';
import 'auth_service.dart';
import 'secure_keys.dart';

/// A dated item as it appears in Vaulty's calendar: its title and day, never
/// the details inside it. Notifications follow the same rule.
class CalendarEntry {
  const CalendarEntry({required this.memoryId, required this.title, required this.date, required this.recurrence});

  factory CalendarEntry.of(Memory m) {
    final d = m.expiryDate!;
    return CalendarEntry(
      memoryId: m.id,
      title: switch (m.dateKind) {
        DateKind.event => m.title,
        DateKind.due => '${m.title} due',
        DateKind.expiry => m.isRecurring ? '${m.title} renews' : '${m.title} expires',
      },
      date: DateTime(d.year, d.month, d.day),
      recurrence: m.recurrence,
    );
  }

  final String memoryId;
  final String title;

  /// The day the user entered. Repeating items start their series here.
  final DateTime date;
  final Recurrence recurrence;

  /// Repeats on a day some months lack, which Vaulty moves to the month's last
  /// day. Android needs a rule of its own for that (`rule` in CalendarBridge.kt).
  bool get fallsBackToMonthEnd => switch (recurrence) {
    Recurrence.monthly || Recurrence.quarterly || Recurrence.halfYearly => date.day > 28,
    Recurrence.yearly => date.month == DateTime.february && date.day == 29,
    Recurrence.none || Recurrence.weekly => false,
  };

  /// Changes whenever the event needs rewriting. The suffix rewrites events
  /// from versions whose repeats skipped short months on Android.
  String get fingerprint =>
      '$title|${date.year}-${date.month}-${date.day}|${recurrence.dbValue}${fallsBackToMonthEnd ? '|month-end' : ''}';

  Map<String, Object?> toArgs() => {
    'title': title,
    'year': date.year,
    'month': date.month,
    'day': date.day,
    'recurrence': recurrence.dbValue,
    'notes': CalendarService.note,
  };
}

/// Every event Vaulty's calendar should hold: one per dated, active item.
List<CalendarEntry> calendarEntriesFor(List<Memory> items) => [
  for (final m in items)
    if (m.hasExpiry && !m.isArchived) CalendarEntry.of(m),
];

/// An event read from one of the phone's calendars, for importing. A
/// repeating event comes once, as its next occurrence.
class CalendarEvent {
  const CalendarEvent({
    required this.id,
    required this.calendarName,
    required this.title,
    required this.date,
    this.recurrence = Recurrence.none,
    this.kind = CalendarKind.regular,
  });

  factory CalendarEvent.fromMap(Map<Object?, Object?> m) {
    final day = DateTime.parse(m['date']! as String);
    return CalendarEvent(
      id: m['id']! as String,
      calendarName: (m['calendar'] as String?) ?? '',
      title: (m['title'] as String?) ?? '',
      date: DateTime(day.year, day.month, day.day),
      recurrence: Recurrence.fromDb(m['recurrence'] as String?),
      kind: CalendarKind.values.asNameMap()[m['kind']] ?? CalendarKind.regular,
    );
  }

  final String id;
  final String calendarName;
  final String title;
  final DateTime date;
  final Recurrence recurrence;
  final CalendarKind kind;

  /// The phone's contact birthdays, which repeat yearly whatever their rule says.
  bool get fromBirthdayCalendar => kind == CalendarKind.birthdays || calendarName.toLowerCase().contains('birthday');

  /// Public holidays and other calendars someone else publishes.
  bool get fromSubscribedCalendar => kind == CalendarKind.subscribed || calendarName.toLowerCase().contains('holiday');
}

/// One occurrence of an event, with its times, for the Radar. A repeating
/// event gives one of these each time it's on.
class CalendarOccurrence extends CalendarEvent {
  const CalendarOccurrence({
    required super.id,
    required super.title,
    required super.date,
    required this.start,
    required this.end,
    super.calendarName = '',
    super.recurrence,
    super.kind,
    this.allDay = false,
    this.location = '',
    this.startMillis = 0,
    this.endMillis = 0,
  });

  factory CalendarOccurrence.fromMap(Map<Object?, Object?> m) {
    final event = CalendarEvent.fromMap(m);
    final allDay = m['allDay'] == true;
    final start = DateTime.parse(m['start']! as String);
    final end = DateTime.parse(m['end']! as String);
    final title = event.title.trim();
    return CalendarOccurrence(
      id: event.id,
      title: title.isEmpty ? 'Untitled event' : title,
      date: event.date,
      calendarName: event.calendarName,
      recurrence: event.recurrence,
      kind: event.kind,
      start: start,
      end: allDay && !end.isAfter(start) ? DateTime(start.year, start.month, start.day + 1) : end,
      allDay: allDay,
      location: (m['location'] as String? ?? '').trim(),
      startMillis: m['startMillis']! as int,
      endMillis: m['endMillis']! as int,
    );
  }

  /// Local wall-clock times, whole days for an [allDay] event.
  final DateTime start;
  final DateTime end;
  final bool allDay;
  final String location;

  /// The calendar's own times, which pick out this occurrence when opening it.
  final int startMillis;
  final int endMillis;
}

/// What sort of calendar an event came from, as the native side reports it.
enum CalendarKind { regular, birthdays, subscribed }

/// Where Vaulty's calendar lives: on the phone only, or in an account that
/// syncs (iCloud, Google, Exchange).
class CalendarHome {
  const CalendarHome({required this.local, required this.name});

  final bool local;
  final String name;
}

/// The phone's calendars, through the native bridge (`CalendarBridge` in
/// MainActivity.kt's package and in ios/Runner). Vaulty only reads calendars
/// when importing or showing events on the Radar, and only writes to its own
/// "Vaulty" calendar.
abstract final class CalendarService {
  static const _channel = MethodChannel('vaulty/calendar');

  /// Which event holds which memory, and what was last written to it.
  static const _mapKey = 'calendar_events';

  /// Every calendar Vaulty made on this phone and hasn't deleted yet.
  static const _madeKey = 'calendar_made';

  static const note = 'Added by Vaulty. The details stay in the app.';

  /// How many days of events the Radar shows, today included.
  static const lookAhead = 7;

  static bool get supported => supportedForTesting ?? (Platform.isAndroid || Platform.isIOS);

  @visibleForTesting
  static bool? supportedForTesting;

  static Future<bool> hasAccess() async => supported && (await _channel.invokeMethod<bool>('hasAccess') ?? false);

  /// Shows the system prompt the first time; after a refusal only Settings
  /// can grant it (see [openSettings]).
  static Future<bool> requestAccess() async {
    if (!supported) return false;
    return AuthService.guardExternal(() async => await _channel.invokeMethod<bool>('requestAccess') ?? false);
  }

  static Future<void> openSettings() => _channel.invokeMethod<void>('openSettings');

  static Future<CalendarHome> home() async {
    final m = await _channel.invokeMapMethod<String, Object?>('home') ?? const {};
    return CalendarHome(local: m['local'] != false, name: (m['name'] as String?) ?? 'this phone');
  }

  /// Events between [from] and [to] in every calendar but Vaulty's own.
  static Future<List<CalendarEvent>> events({required DateTime from, required DateTime to, String? exclude}) async {
    final list = await _channel.invokeListMethod<Map<Object?, Object?>>('events', {
      'from': from.millisecondsSinceEpoch,
      'to': to.millisecondsSinceEpoch,
      'exclude': exclude == null || exclude.isEmpty ? null : exclude,
    });
    return [for (final m in list ?? const <Map<Object?, Object?>>[]) CalendarEvent.fromMap(m)];
  }

  /// What's still to come in the next [lookAhead] days, soonest first, in every
  /// calendar but Vaulty's own. Leaves out cancelled and declined events.
  static Future<List<CalendarOccurrence>> upcoming({String? exclude, DateTime? now}) async {
    final from = now ?? DateTime.now();
    final until = DateTime(from.year, from.month, from.day + lookAhead);
    final list = await _channel.invokeListMethod<Map<Object?, Object?>>('events', {
      // Android keeps all-day events at UTC midnight, up to a day away from the
      // local one, so ask for a day more each side and trim by local time here.
      'from': DateTime(from.year, from.month, from.day - 1).millisecondsSinceEpoch,
      'to': DateTime(until.year, until.month, until.day + 1).millisecondsSinceEpoch,
      'exclude': exclude == null || exclude.isEmpty ? null : exclude,
      'occurrences': true,
    });
    return [
      for (final m in list ?? const <Map<Object?, Object?>>[])
        if (CalendarOccurrence.fromMap(m) case final e when e.end.isAfter(from) && e.start.isBefore(until)) e,
    ]..sort((a, b) => a.start.compareTo(b.start));
  }

  /// Shows [event] in the phone's own calendar screen. False if it's gone, or
  /// there's no calendar app. On iOS this completes once that screen closes.
  static Future<bool> open(CalendarOccurrence event) async =>
      await _channel.invokeMethod<bool>('openEvent', {
        'id': event.id,
        'start': event.startMillis,
        'end': event.endMillis,
      }) ??
      false;

  static Future<void> _queue = Future.value();

  /// Brings Vaulty's calendar in line with [items]: new dated items get an
  /// event, changed ones are rewritten and removed ones deleted. Unchanged
  /// items cost nothing. Makes the calendar first if it's missing, so turning
  /// sync on, or deleting the calendar in the Calendar app, both just work.
  /// Returns the calendar's id. Runs one at a time.
  static Future<String> sync(List<Memory> items, {required String calendarId}) {
    final run = _queue.then((_) => _sync(items, calendarId));
    _queue = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  static Future<String> _sync(List<Memory> items, String calendarId) async {
    final made = await _channel.invokeMapMethod<String, Object?>('ensureCalendar', {
      'id': calendarId.isEmpty ? null : calendarId,
    });
    final id = made?['id'] as String?;
    if (id == null) throw StateError('No calendar to write to');
    // Written down before anything else can fail, so it can always be removed;
    // any other one still around goes now.
    final ids = await _madeIds();
    if (!ids.contains(id)) await _saveMadeIds({...ids, id});
    final others = ids.where((other) => other != id).toList();
    if (others.isNotEmpty) {
      try {
        for (final other in others) {
          await _channel.invokeMethod<void>('removeCalendar', {'id': other});
        }
        await _saveMadeIds({id});
      } on PlatformException catch (e) {
        debugPrint('removing an old calendar failed, trying again next time: $e');
      }
    }

    // A new (or emptied) calendar has none of the events we remember.
    final map = made?['fresh'] == true || id != calendarId ? <String, (String, String)>{} : await _loadMap();

    final wanted = {for (final e in calendarEntriesFor(items)) e.memoryId: e};
    for (final memoryId in map.keys.where((k) => !wanted.containsKey(k)).toList()) {
      await _channel.invokeMethod<void>('deleteEvent', {'id': map.remove(memoryId)!.$1});
    }
    for (final e in wanted.values) {
      final known = map[e.memoryId];
      if (known != null && known.$2 == e.fingerprint) continue;
      final eventId = await _channel.invokeMethod<String>('upsertEvent', {
        'calendarId': id,
        'eventId': known?.$1,
        ...e.toArgs(),
      });
      if (eventId != null) map[e.memoryId] = (eventId, e.fingerprint);
    }
    await _saveMap(map);
    return id;
  }

  /// Deletes Vaulty's calendar and everything in it, with any other calendar
  /// Vaulty made on this phone. Those stay written down until they're really
  /// gone: without calendar access nothing can be deleted yet.
  static Future<void> removeCalendar(String calendarId) async {
    await _queue;
    if (supported) {
      final ids = {...await _madeIds(), if (calendarId.isNotEmpty) calendarId};
      if (ids.isNotEmpty) await _saveMadeIds(ids);
      if (ids.isEmpty) await _channel.invokeMethod<void>('removeCalendar', {'id': null});
      for (final id in ids) {
        await _channel.invokeMethod<void>('removeCalendar', {'id': id});
      }
      if (await hasAccess()) await _saveMadeIds(const {});
    }
    await SecureKeys.write(_mapKey, null);
  }

  /// Whether a calendar Vaulty made may still be on this phone.
  static Future<bool> leftBehind() async => supported && (await _madeIds()).isNotEmpty;

  /// The ids of the calendars Vaulty made on this phone and hasn't deleted.
  static Future<Set<String>> _madeIds() async =>
      (await SecureKeys.read(_madeKey))?.split('\n').where((id) => id.isNotEmpty).toSet() ?? {};

  static Future<void> _saveMadeIds(Set<String> ids) => SecureKeys.write(_madeKey, ids.isEmpty ? null : ids.join('\n'));

  static Future<Map<String, (String, String)>> _loadMap() async {
    final raw = await SecureKeys.read(_mapKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final json = jsonDecode(raw) as Map<String, Object?>;
      return {
        for (final MapEntry(:key, :value) in json.entries)
          if (value is List && value.length == 2) key: (value[0] as String, value[1] as String),
      };
    } on FormatException {
      return {};
    }
  }

  static Future<void> _saveMap(Map<String, (String, String)> map) => SecureKeys.write(
    _mapKey,
    jsonEncode({
      for (final MapEntry(:key, :value) in map.entries) key: [value.$1, value.$2],
    }),
  );
}
