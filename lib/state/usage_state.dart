import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

import '../models/memory.dart';
import '../services/analytics.dart';
import '../services/consent_region.dart';
import '../services/reminder_store.dart';
import '../services/settings.dart';
import 'vault_state.dart';

/// Whether this phone is somewhere people are asked before anything is sent.
///
/// Worked out once per launch. On the day India starts asking (see
/// [indiaAsksFrom]), a phone that's been running since before midnight IST
/// asks on its next launch, which is soon enough.
final mustAskProvider = FutureProvider<bool>((ref) async {
  String? zone;
  try {
    zone = (await FlutterTimezone.getLocalTimezone()).identifier;
  } catch (e) {
    debugPrint('timezone lookup failed: $e');
  }
  var country = WidgetsBinding.instance.platformDispatcher.locale.countryCode;
  DateTime? now;
  // Debug builds only: pretend to be somewhere else, or on another day, without
  // changing the emulator's settings. For example
  // --dart-define=USAGE_COUNTRY=IN --dart-define=USAGE_ZONE=Asia/Kolkata
  // --dart-define=USAGE_NOW=2027-05-13T00:00:00+05:30
  if (kDebugMode) {
    const fakeCountry = String.fromEnvironment('USAGE_COUNTRY');
    const fakeZone = String.fromEnvironment('USAGE_ZONE');
    const fakeNow = String.fromEnvironment('USAGE_NOW');
    if (fakeCountry.isNotEmpty) country = fakeCountry;
    if (fakeZone.isNotEmpty) zone = fakeZone;
    if (fakeNow.isNotEmpty) now = DateTime.tryParse(fakeNow);
  }
  return mustAskFirst(country: country, timeZone: zone, now: now);
});

/// Whether usage data may be sent: the person's own choice, or on by default
/// where asking first isn't needed. Null for the moment it takes to find out.
final usageAllowedProvider = Provider<bool?>((ref) {
  final choice = ref.watch(settingsProvider.select((s) => s.analytics));
  if (choice != null) return choice;
  final mustAsk = ref.watch(mustAskProvider).value;
  return mustAsk == null ? null : !mustAsk;
});

/// Keeps [Analytics] in step with the app. Watched once, from the root.
final usageProvider = Provider<void>((ref) {
  ref.listen(usageAllowedProvider, fireImmediately: true, (_, allowed) {
    if (allowed == null) return;
    Analytics.setEnabled(allowed);
    unawaited(reportLaterTaps());
  });
  ref.listen(_profileProvider, fireImmediately: true, (_, profile) => Analytics.describe(profile));
  ref.listen(settingsProvider, (was, now) {
    if (was != null) settingsEvents(was, now).forEach(Analytics.track);
  });
});

/// Reports the "remind me later" taps made while the app was closed, or just
/// forgets them where usage data is off. Returns how many there were.
Future<int> reportLaterTaps() async {
  try {
    final taps = await ReminderStore.takeTaps();
    for (final t in taps) {
      Analytics.track(UsageEvent.reminderButton(t.button, daysLeft: t.daysLeft, snoozed: t.snoozed));
    }
    return taps.length;
  } on Object catch (e) {
    debugPrint('reminder taps unreadable: $e');
    return 0;
  }
}

final _profileProvider = Provider<Map<UsageProperty, String>>((ref) {
  final settings = ref.watch(settingsProvider);
  // Reading the vault opens it, which waits until there is one.
  if (!settings.onboarded) return const {};
  final items = ref.watch(vaultProvider).value;
  final people = ref.watch(peopleProvider).length;
  return items == null ? const {} : usageProfile(settings, items, people: people);
});

/// The vault as a whole, in rough numbers and switches.
Map<UsageProperty, String> usageProfile(AppSettings settings, List<Memory> items, {required int people}) => {
  for (final MapEntry(:key, :value) in <UsageProperty, Object?>{
    UsageProperty.itemCount: items.length,
    UsageProperty.datedCount: items.where((m) => m.hasExpiry).length,
    UsageProperty.repeatingCount: items.where((m) => m.isRecurring).length,
    UsageProperty.photoCount: items.fold<int>(0, (n, m) => n + m.attachments.where((a) => !a.isPdf).length),
    UsageProperty.pdfCount: items.fold<int>(0, (n, m) => n + m.attachments.where((a) => a.isPdf).length),
    UsageProperty.peopleCount: people,
    UsageProperty.calendarSync: settings.calendarSync,
    UsageProperty.calendarOnRadar: settings.showCalendarEvents,
    UsageProperty.appLock: settings.lockEnabled,
    UsageProperty.theme: settings.themeMode,
    UsageProperty.mainGoal: settings.goals.map(UsageEvent.goal).nonNulls.firstOrNull,
  }.entries)
    if (value != null) key: usageValue(value),
};

/// What someone just changed, read off the settings so that every switch
/// reports itself wherever it's flipped.
List<UsageEvent> settingsEvents(AppSettings was, AppSettings now) {
  // Onboarding sets everything at once, and counts as one thing.
  if (!was.onboarded && now.onboarded) {
    return [
      for (final goal in now.goals.map(UsageEvent.goal).nonNulls) UsageEvent.goalPicked(goal),
      UsageEvent.onboardingFinished(goals: now.goals.length, appLock: now.lockEnabled),
    ];
  }
  return [
    if (was.lockEnabled != now.lockEnabled) UsageEvent.appLock(on: now.lockEnabled),
    if (was.themeMode != now.themeMode) UsageEvent.themeChanged(now.themeMode),
    if (was.reminders != now.reminders) UsageEvent.remindersChanged(),
    if (was.calendarSync != now.calendarSync) UsageEvent.calendarSync(on: now.calendarSync),
    if (was.showCalendarEvents != now.showCalendarEvents) UsageEvent.calendarOnRadar(on: now.showCalendarEvents),
    if (was.updateSkippedAt != now.updateSkippedAt) UsageEvent.updatePutOff(),
  ];
}
