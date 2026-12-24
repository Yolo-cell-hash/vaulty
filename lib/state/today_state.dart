import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/memory.dart';

/// The part of the day the home screen greets with.
enum DayPart {
  night('Up late', 0),
  morning('Good morning', 5),
  afternoon('Good afternoon', 12),
  evening('Good evening', 18);

  const DayPart(this.greeting, this.from);

  final String greeting;

  /// The hour it starts.
  final int from;

  static DayPart at(DateTime t) => values.lastWhere((p) => t.hour >= p.from);
}

typedef Today = ({DateTime day, DayPart part});

/// The day it is on this phone, and the part of it.
///
/// Countdowns are worked out from the clock when a screen is drawn, so a
/// screen that's left alone goes on showing yesterday's. Anything that shows
/// one watches this. VaultyApp checks it when the app comes back and when the
/// day or the part of it changes.
final todayProvider = NotifierProvider<TodayNotifier, Today>(TodayNotifier.new);

class TodayNotifier extends Notifier<Today> {
  @override
  Today build() => _now();

  static Today _now() {
    final t = Memory.clock();
    return (day: DateTime(t.year, t.month, t.day), part: DayPart.at(t));
  }

  /// Looks at the clock again. True when it's another day.
  bool check() {
    final now = _now(), before = state;
    if (now != before) state = now;
    return now.day != before.day;
  }

  /// How long until [check] has something new to say.
  static Duration untilNext(DateTime t) {
    final hour = DayPart.values.map((p) => p.from).where((h) => h > t.hour).firstOrNull;
    final next = hour == null ? DateTime(t.year, t.month, t.day + 1) : DateTime(t.year, t.month, t.day, hour);
    // A little after, as a timer may ring a moment early.
    return next.difference(t) + const Duration(seconds: 1);
  }
}
