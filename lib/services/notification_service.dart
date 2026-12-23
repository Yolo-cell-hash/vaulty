import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' show Color, DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:intl/intl.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';

import '../data/memory_repository.dart';
import '../models/memory.dart';
import 'analytics.dart' show ReminderButton;
import 'reminder_store.dart';
import 'reminder_wake.dart';

/// One reminder the OS should fire.
class PlannedReminder {
  const PlannedReminder(this.memory, this.occurrence, this.offsetDays, this.at, {this.snoozed = false});

  final Memory memory;

  /// The due date this reminder is about.
  final DateTime occurrence;

  /// Days before the due date; negative once it has passed.
  final int offsetDays;

  /// Local wall-clock time to fire.
  final DateTime at;

  /// It was put off from an earlier reminder.
  final bool snoozed;
}

/// Works out every reminder to schedule, soonest first. Pure, so it's tested
/// without a device. Repeating dates get their next two occurrences so a year
/// without opening the app still produces a birthday nudge.
///
/// Reminders put off with "Remind me later" ([snoozes]) come back at their own
/// time, unless the item already has a reminder that day.
List<PlannedReminder> planReminders(
  List<Memory> memories,
  ReminderDefaults defaults,
  DateTime now, {
  int limit = 60,
  List<Snooze> snoozes = const [],
}) {
  final planned = <PlannedReminder>[];
  for (final m in memories) {
    if (!m.hasExpiry || m.isArchived) continue;
    final offsets = m.effectiveOffsets(defaults);
    if (offsets.isEmpty) continue;
    final minutes = m.effectiveMinutes(defaults);
    // Weekly ones a month ahead: opening the app plans the rest.
    final count = m.recurrence == Recurrence.weekly ? 4 : (m.isRecurring ? 2 : 1);
    for (final occurrence in m.upcomingDates(count)) {
      for (final days in offsets) {
        final at = DateTime(occurrence.year, occurrence.month, occurrence.day - days, minutes ~/ 60, minutes % 60);
        if (at.isAfter(now)) planned.add(PlannedReminder(m, occurrence, days, at));
      }
    }
  }
  final byId = {for (final m in memories) m.id: m};
  for (final s in snoozes) {
    final m = byId[s.memoryId];
    if (m == null || !snoozeStands(s, m, now)) continue;
    if (planned.any((r) => r.memory.id == m.id && daysBetween(r.at, s.at) == 0)) continue;
    planned.add(PlannedReminder(m, s.due, daysBetween(s.at, s.due), s.at, snoozed: true));
  }
  planned.sort((a, b) => a.at.compareTo(b.at));
  return planned.take(limit).toList();
}

/// What a reminder says about a passport or visa: when to renew it by, and why
/// that's before it expires. Null in the last weeks, when the expiry itself is
/// the news, and for everything else. The date goes in the body: phones cut a
/// long title short.
(String, String)? renewalWords(String title, TravelDoc? doc, DateTime due, int days) {
  if (doc == null || days < 30) return null;
  final fmt = DateFormat('d MMM yyyy');
  final by = doc.renewBy(due);
  final late = daysBetween(by, due) > days;
  return switch ((doc, late)) {
    (TravelDoc.passport, false) => (
      '$title: time to renew',
      'Renew by ${fmt.format(by)}. It expires ${fmt.format(due)}, and many countries want 6 months left on a passport.',
    ),
    (TravelDoc.visa, false) => (
      '$title: time to renew',
      'Renew by ${fmt.format(by)}. It expires ${fmt.format(due)}, and visas can take weeks to renew.',
    ),
    (TravelDoc.passport, true) => (
      '$title expires in $days days',
      'Many countries want 6 months left on a passport. Renew it before your next trip.',
    ),
    (TravelDoc.visa, true) => (
      '$title expires in $days days',
      'Visas can take weeks to renew. Not started yet? Now’s the time.',
    ),
  };
}

/// Whether a put-off reminder should still come: its time is ahead, and its
/// item is still there, still reminds, and still has the date it was about. A
/// renewed item has moved on.
bool snoozeStands(Snooze s, Memory? m, DateTime now) =>
    m != null &&
    s.at.isAfter(now) &&
    m.hasExpiry &&
    m.remind &&
    !m.isArchived &&
    (m.isRecurring ? m.upcomingDates(2) : [m.expiryDate!]).any((d) => daysBetween(d, s.due) == 0);

/// What a reminder is about, which decides its words and its buttons.
enum ReminderKind {
  /// A document or anything else that expires once.
  expiry,

  /// A repeating bill or subscription.
  renewal,

  /// A birthday or an anniversary.
  occasion,

  /// Something that happens: an appointment, a flight.
  event,

  /// Something to pay or hand in.
  due;

  static ReminderKind of(Memory m) => m.isOccasion
      ? occasion
      : switch (m.dateKind) {
          DateKind.event => event,
          DateKind.due => due,
          DateKind.expiry => m.isRecurring ? renewal : expiry,
        };
}

/// Everything a reminder needs to be shown again, carried in its payload: a
/// button is handled without opening the vault, so it can't look anything up.
/// The phone already holds the title, in the reminder's own text.
@immutable
class ReminderNote {
  const ReminderNote({
    required this.memoryId,
    required this.title,
    required this.kind,
    required this.due,
    required this.daysLeft,
    required this.minutes,
    this.years = 0,
    this.doc,
    this.repeats = false,
    this.renewable = false,
    this.snoozed = false,
  });

  ReminderNote.of(PlannedReminder p)
    : this(
        memoryId: p.memory.id,
        title: p.memory.title,
        kind: ReminderKind.of(p.memory),
        due: DateTime(p.occurrence.year, p.occurrence.month, p.occurrence.day),
        daysLeft: p.offsetDays,
        minutes: p.at.hour * 60 + p.at.minute,
        years: p.memory.isOccasion ? p.occurrence.year - p.memory.expiryDate!.year : 0,
        doc: p.memory.renewBy == null ? null : p.memory.travelDoc,
        repeats: p.memory.isRecurring,
        renewable: p.memory.canRenew,
        snoozed: p.snoozed,
      );

  final String memoryId;
  final String title;
  final ReminderKind kind;
  final DateTime due;

  /// Days before [due] this reminder comes; negative once it has passed.
  final int daysLeft;

  /// When in the day it comes, in minutes after midnight.
  final int minutes;

  /// For an occasion, how many years it makes; 0 when that isn't known.
  final int years;

  /// Set for a passport or visa, which should be renewed before [due].
  final TravelDoc? doc;

  /// Whether another date comes after this one.
  final bool repeats;

  /// Whether it's a due date for something that gets renewed, such as a
  /// passport, not for a bill. Anything that expires always is.
  final bool renewable;
  final bool snoozed;

  /// The day this reminder comes.
  DateTime get day => DateTime(due.year, due.month, due.day - daysLeft);

  String encode() => jsonEncode({
    'id': memoryId,
    'title': title,
    'kind': kind.name,
    'due': due.toIso8601String(),
    'days': daysLeft,
    'min': minutes,
    if (years > 0) 'years': years,
    'doc': ?doc?.name,
    if (repeats) 'repeats': true,
    if (renewable) 'renewable': true,
    if (snoozed) 'snoozed': true,
  });

  /// Null for anything else, such as the plain id older builds scheduled.
  static ReminderNote? decode(String? payload) {
    if (payload == null || !payload.startsWith('{')) return null;
    try {
      final j = jsonDecode(payload) as Map<String, dynamic>;
      return ReminderNote(
        memoryId: j['id'] as String,
        title: j['title'] as String,
        kind: ReminderKind.values.byName(j['kind'] as String),
        due: DateTime.parse(j['due'] as String),
        daysLeft: j['days'] as int,
        minutes: j['min'] as int,
        years: j['years'] as int? ?? 0,
        doc: TravelDoc.values.asNameMap()[j['doc']],
        repeats: j['repeats'] == true,
        renewable: j['renewable'] == true,
        snoozed: j['snoozed'] == true,
      );
    } on Object {
      return null;
    }
  }

  /// "Renewed it", for something that expires once.
  bool get offersRenewed => kind == ReminderKind.expiry || renewable;

  /// "Remind me later": next week with more than a week to go, else tomorrow.
  /// Null on the day of an appointment, a birthday or a renewal, when later is
  /// too late. What had to be paid or renewed by then still has to be.
  ReminderButton? get later {
    if (daysLeft > 7) return ReminderButton.remindNextWeek;
    final stillToDo = kind == ReminderKind.expiry || kind == ReminderKind.due;
    if (daysLeft < 1 && (!stillToDo || repeats)) return null;
    return ReminderButton.remindTomorrow;
  }

  /// The same reminder put off by [button] at [now]: the same time of day,
  /// one day or one week on.
  ReminderNote putOff(ReminderButton button, DateTime now) {
    final days = button == ReminderButton.remindNextWeek ? 7 : 1;
    final day = DateTime(now.year, now.month, now.day + days);
    return ReminderNote(
      memoryId: memoryId,
      title: title,
      kind: kind,
      due: due,
      daysLeft: daysBetween(day, due),
      minutes: minutes,
      years: years,
      doc: doc,
      repeats: repeats,
      renewable: renewable,
      snoozed: true,
    );
  }

  DateTime get at => DateTime(day.year, day.month, day.day, minutes ~/ 60, minutes % 60);

  /// The reminder's title and text.
  (String, String) get words {
    final t = title, days = daysLeft;
    final renewal = renewalWords(t, doc, due, days);
    if (renewal != null) return renewal;
    String inDays(String verb) => switch (days) {
      0 => '$verb today',
      1 => '$verb tomorrow',
      7 => '$verb in 1 week',
      _ => '$verb in $days days',
    };

    switch (kind) {
      case ReminderKind.occasion:
        final milestone = years > 0 && years < 130 ? ' ($years!)' : '';
        return switch (days) {
          0 => ('$t is today', 'Go celebrate$milestone.'),
          1 => ('$t is tomorrow', 'Gift sorted? Card written? You\'ve got this.'),
          7 => ('$t is in a week', 'Perfect time to plan something.'),
          _ => ('$t is in $days days', 'Early birds get the best gifts.'),
        };
      case ReminderKind.event:
        return (
          inDays('$t is'),
          days == 0 ? 'It’s today. Details are in your vault.' : 'A heads-up, so it doesn’t sneak up on you.',
        );
      case ReminderKind.due:
        if (days < 0) {
          return (
            days == -1 ? '$t was due yesterday' : '$t was due ${-days} days ago',
            renewable
                ? 'Sorted it already? Tap “Renewed it” to set the new date.'
                : 'Sorted it already? Then you can delete it from your vault.',
          );
        }
        return (
          inDays('$t is due'),
          days == 0 ? 'Last call. Sort it out today, then relax.' : 'Sort it out early and forget about it.',
        );
      case ReminderKind.renewal:
        return (
          inDays('$t renews'),
          days == 0
              ? 'Renewing today. Still worth it? You\'re in control.'
              : 'Still using it? Now\'s the time to keep or cancel, zero regrets.',
        );
      case ReminderKind.expiry:
        return switch (days) {
          -1 => ('$t expired yesterday', 'Sorted it already? Tap “Renewed it” to set the new date.'),
          < 0 => ('$t expired ${-days} days ago', 'Sorted it already? Tap “Renewed it” to set the new date.'),
          0 => ('$t expires today', 'Last call. Sort it out today, then relax.'),
          1 => ('$t expires tomorrow', 'A small nudge: tomorrow is the day.'),
          7 => ('$t expires in a week', 'One week to go. Your future self says thanks.'),
          30 => ('$t expires in 30 days', 'Plenty of time, zero late fees. Details are in your vault.'),
          _ => ('$t expires in $days days', 'Plenty of time, zero late fees. Details are in your vault.'),
        };
    }
  }
}

/// A reminder someone tapped to come into the app.
@immutable
class ReminderTap {
  const ReminderTap(this.memoryId, {this.renewed = false, this.note});

  final String memoryId;

  /// With its "Renewed it" button, rather than on the reminder itself.
  final bool renewed;

  /// What the reminder said; null for one an older build scheduled.
  final ReminderNote? note;
}

/// "Remind me later" on a reminder, handled without opening the app. The
/// system starts this in an isolate of its own.
@pragma('vm:entry-point')
Future<void> onReminderButton(NotificationResponse response) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  try {
    await NotificationService.putOff(response.actionId, response.payload, shownId: response.id);
  } finally {
    await ReminderWake.done();
  }
}

/// Schedules reminders with the OS alarm/notification queue only.
class NotificationService {
  NotificationService._();

  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  /// Reminders tapped while the app was running.
  static final _taps = StreamController<ReminderTap>.broadcast();
  static Stream<ReminderTap> get taps => _taps.stream;

  /// The reminder that launched the app, consumed once.
  static ReminderTap? _launchTap;
  static ReminderTap? takeLaunchTap() {
    final t = _launchTap;
    _launchTap = null;
    return t;
  }

  /// The buttons' ids, as the system hands them back.
  static const renewId = 'renew';
  static const _laterIds = {
    ReminderButton.remindTomorrow: 'later_tomorrow',
    ReminderButton.remindNextWeek: 'later_week',
  };
  static const _labels = {
    ReminderButton.renewed: 'Renewed it',
    ReminderButton.remindTomorrow: 'Remind me tomorrow',
    ReminderButton.remindNextWeek: 'Remind me next week',
  };

  /// The app a tapped notification asks for, or null for none.
  @visibleForTesting
  static ReminderTap? tapFrom(NotificationResponse? r) {
    final id = memoryIdFrom(r?.payload);
    if (id == null) return null;
    return ReminderTap(id, renewed: r?.actionId == renewId, note: ReminderNote.decode(r?.payload));
  }

  /// iOS keeps at most 64 pending local notifications per app. Item
  /// reminders get 60.
  static const _maxPending = 60;

  /// The payload of the old backup reminder, which older builds scheduled.
  /// [rescheduleAll] cancels any still pending, and [memoryIdFrom] drops a
  /// tap on one that was already shown.
  static const oldBackupPayload = 'vaulty:backup';

  /// The memory a tapped notification is about, or null when it's about none:
  /// no payload, or an old backup reminder.
  ///
  /// Reminders scheduled by older builds carry the plain id.
  static String? memoryIdFrom(String? payload) => payload == null || payload.isEmpty || payload == oldBackupPayload
      ? null
      : payload.startsWith('{')
      ? ReminderNote.decode(payload)?.memoryId
      : payload;

  /// The Android channel the old backup reminder used, removed on start so
  /// it no longer shows in the phone's notification settings.
  static const _oldBackupChannel = 'backup_nudge';

  /// iOS shows the buttons of a category registered up front ([init]), so
  /// there's one for each set a reminder can have.
  static String? _category(ReminderNote n) => switch ((n.offersRenewed, n.later)) {
    (false, null) => null,
    (final renewed, final later) => [if (renewed) renewId, if (later != null) _laterIds[later]!].join('+'),
  };

  static final _categories = [
    for (final renewed in const [true, false])
      for (final later in _laterIds.keys)
        DarwinNotificationCategory(
          [if (renewed) renewId, _laterIds[later]!].join('+'),
          actions: [
            if (renewed)
              DarwinNotificationAction.plain(
                renewId,
                _labels[ReminderButton.renewed]!,
                // Opens the app, so a locked phone asks to be unlocked first.
                options: {DarwinNotificationActionOption.foreground},
              ),
            DarwinNotificationAction.plain(_laterIds[later]!, _labels[later]!),
          ],
        ),
  ];

  static NotificationDetails _detailsFor(ReminderNote n) => NotificationDetails(
    android: AndroidNotificationDetails(
      'expiry_radar',
      'Expiry radar',
      channelDescription: 'Heads-ups before your stuff expires',
      importance: Importance.high,
      priority: Priority.high,
      // White Vo silhouette; full-colour launcher icons render as a blank
      // square in the Android status bar.
      icon: 'ic_stat_vaulty',
      color: const Color(0xFF7B5CFA),
      actions: [
        if (n.offersRenewed)
          AndroidNotificationAction(renewId, _labels[ReminderButton.renewed]!, showsUserInterface: true),
        if (n.later case final later?)
          // Stays up until [putOff] has the next one waiting: Android may end
          // the app before that, and the reminder would be gone for good.
          AndroidNotificationAction(_laterIds[later]!, _labels[later]!, cancelNotification: false),
      ],
    ),
    iOS: DarwinNotificationDetails(categoryIdentifier: _category(n)),
  );

  static Future<void> _setTimeZone() async {
    tzdata.initializeTimeZones();
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
    } catch (e) {
      debugPrint('timezone lookup failed, using UTC: $e');
    }
  }

  static Future<void> init() async {
    if (_ready) return;
    await _setTimeZone();
    await _plugin.initialize(
      settings: InitializationSettings(
        android: const AndroidInitializationSettings('ic_stat_vaulty'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
          notificationCategories: _categories,
        ),
      ),
      onDidReceiveNotificationResponse: (r) {
        final tap = tapFrom(r);
        if (tap != null) _taps.add(tap);
      },
      onDidReceiveBackgroundNotificationResponse: onReminderButton,
    );
    try {
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) _launchTap = tapFrom(launch?.notificationResponse);
    } catch (e) {
      debugPrint('launch details unavailable: $e');
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        await _plugin
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
            ?.deleteNotificationChannel(channelId: _oldBackupChannel);
      } catch (e) {
        debugPrint('old backup channel not removed: $e');
      }
    }
    _ready = true;
  }

  static Future<bool> requestPermission() async {
    await init();
    if (Platform.isAndroid) {
      final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      return await android?.requestNotificationsPermission() ?? false;
    }
    final ios = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
    return await ios?.requestPermissions(alert: true, badge: true, sound: true) ?? false;
  }

  /// Rebuilds the whole OS reminder queue from the vault: the soonest
  /// reminders win so iOS's 64-pending limit never drops an urgent one.
  static Future<void> rescheduleAll(List<Memory> memories, MemoryRepository repo, ReminderDefaults defaults) async {
    await init();
    final now = DateTime.now();
    final snoozes = await _snoozes(memories, now);
    final planned = planReminders(memories, defaults, now, limit: _maxPending, snoozes: snoozes);
    try {
      await _plugin.cancelAll();
    } catch (e) {
      debugPrint('cancelAll failed: $e');
    }
    final rows = <Reminder>[];
    for (final p in planned) {
      try {
        final (id, at) = await _schedule(ReminderNote.of(p));
        rows.add(
          Reminder(
            id: const Uuid().v4(),
            memoryId: p.memory.id,
            notificationId: '$id',
            scheduledFor: at,
            offsetDays: p.offsetDays,
          ),
        );
      } catch (e) {
        debugPrint('schedule failed for ${p.memory.id}: $e');
      }
    }
    await repo.replaceAllReminders(rows);
  }

  static final _random = Random();

  static Future<(int id, DateTime at)> _schedule(ReminderNote note) async {
    final id = _random.nextInt(1 << 30);
    final at = tz.TZDateTime.from(note.at, tz.local);
    final (title, body) = note.words;
    await _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: at,
      notificationDetails: _detailsFor(note),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: note.encode(),
    );
    return (id, at);
  }

  /// The put-off reminders that still stand. The rest are forgotten: their
  /// item was renewed, muted, archived or deleted, or they've been shown.
  static Future<List<Snooze>> _snoozes(List<Memory> memories, DateTime now) async {
    try {
      final byId = {for (final m in memories) m.id: m};
      final standing = <Snooze>[];
      for (final s in await ReminderStore.snoozes()) {
        if (snoozeStands(s, byId[s.memoryId], now)) {
          standing.add(s);
        } else {
          await ReminderStore.drop(s);
        }
      }
      return standing;
    } on Object catch (e) {
      debugPrint('put-off reminders unreadable: $e');
      return const [];
    }
  }

  /// Brings a reminder back later, from its button, and takes the one on
  /// screen ([shownId]) away. Runs outside the app ([onReminderButton]), so it
  /// goes by the reminder's own payload and leaves a note for the app, which
  /// merges it in the next time it plans reminders.
  static Future<void> putOff(String? actionId, String? payload, {int? shownId, DateTime? now}) async {
    final button = _laterIds.entries.where((e) => e.value == actionId).firstOrNull?.key;
    final note = ReminderNote.decode(payload);
    if (button == null || note == null) return;
    final next = note.putOff(button, now ?? DateTime.now());
    // Written down first: if the scheduling below is cut short, the app still
    // brings the reminder back when it's next opened.
    await ReminderStore.put(Snooze(memoryId: next.memoryId, due: next.due, at: next.at));
    await _setTimeZone();
    if (!await _comingAnyway(next)) await _schedule(next);
    if (shownId != null) await _plugin.cancel(id: shownId);
    await ReminderStore.noteTap((button: button, daysLeft: note.daysLeft, snoozed: note.snoozed));
  }

  /// Whether a reminder about the same item already comes on [next]'s day. One
  /// that was put off earlier is dropped instead: the new time wins.
  static Future<bool> _comingAnyway(ReminderNote next) async {
    var coming = false;
    for (final waiting in await _plugin.pendingNotificationRequests()) {
      final other = ReminderNote.decode(waiting.payload);
      if (other == null || other.memoryId != next.memoryId) continue;
      if (other.snoozed) {
        await _plugin.cancel(id: waiting.id);
      } else if (daysBetween(other.day, next.day) == 0) {
        coming = true; // Keep looking: an older put-off one may be waiting too.
      }
    }
    return coming;
  }

  /// Whether a put-off reminder was written down but nothing is waiting to
  /// bring it back, because [putOff] was cut short. The app then has to plan
  /// reminders again.
  static Future<bool> lostSnooze({DateTime? now}) async {
    try {
      final from = now ?? DateTime.now();
      final saved = [
        for (final s in await ReminderStore.snoozes())
          if (s.at.isAfter(from)) s,
      ];
      if (saved.isEmpty) return false;
      final waiting = [for (final r in await _plugin.pendingNotificationRequests()) ?ReminderNote.decode(r.payload)];
      return saved.any((s) => !waiting.any((n) => n.memoryId == s.memoryId && daysBetween(n.day, s.at) == 0));
    } on Object catch (e) {
      debugPrint('put-off reminders not checked: $e');
      return false;
    }
  }

  static Future<void> cancelAll() async {
    await init();
    await _plugin.cancelAll();
    await ReminderStore.clear();
  }
}
