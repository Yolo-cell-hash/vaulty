import 'dart:async';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/memory.dart';
import 'account_service.dart' show SignInMethod;
import 'firebase_app.dart';
import 'pdf_file.dart' show PdfRefusal;
import 'personalization.dart';
import 'plan.dart' show PlanPeriod;

/// Every screen, as it's named in reports.
enum AppScreen {
  // The tabs.
  vault,
  radar,
  search,
  you,
  // Adding and changing.
  capture,
  quickCapture,
  scan,
  pdfImport,
  editor,
  // Everything else.
  item,
  photo,
  pdf,
  renew,
  reminders,
  person,
  peopleAndTags,
  archived,
  calendarImport,
  update,
  account,
  signIn,
  signInGate,
  emailSignIn,
  recoveryKey,
  enterRecoveryKey,
  approveThisPhone,
  approveDevices,
  webSessions,
  scanWebCode,
  plan,
  invite,
  // Onboarding, a screen per step.
  onboardingWelcome,
  onboardingBeforeAfter,
  onboardingGoals,
  onboardingReminderTime,
  onboardingLeadTime,
  onboardingName,
  onboardingLock,
  onboardingNotifications,
  onboardingAccount,
  onboardingPersonalizing,
  onboardingSignIn,
}

/// Where a new item came from.
enum CaptureSource { typed, camera, photos, pdf, template, example, personPage, shared }

enum ScanResult { nothing, text, date, failed }

/// What came of reading a PDF as it was added. [locked]: it has a password of
/// its own, so it was kept unread.
enum PdfImportResult { nothing, text, date, locked, failed }

/// How opening a PDF from the vault went.
enum PdfResult { shown, notHereYet, offline, failed }

/// In place of a number of days, for a date that has gone by.
enum DaysLeft { passed }

/// A button on a reminder.
enum ReminderButton { renewed, remindTomorrow, remindNextWeek }

/// Which kind of notification was tapped.
enum NudgeKind { item }

/// What someone said they wanted from Vaulty. Matches [Goals.all], in order.
enum UsageGoal { expiries, sizes, documents, subscriptions, people, lookups, privacy }

/// What's known about a vault as a whole, so reports can compare, say, people
/// with and without calendar sync. Google caps names at 24 characters.
enum UsageProperty {
  itemCount,
  datedCount,
  repeatingCount,
  photoCount,
  pdfCount,
  peopleCount,
  calendarSync,
  calendarOnRadar,
  appLock,
  theme,
  mainGoal,
}

/// A count as a rough range. Exact numbers would tell people apart, and no
/// decision needs to know whether it's 41 or 43.
String countRange(int n) => switch (n) {
  <= 0 => '0',
  <= 3 => '1-3',
  <= 10 => '4-10',
  <= 30 => '11-30',
  <= 100 => '31-100',
  _ => 'over 100',
};

/// How a value is written in reports. There is no case for text on purpose:
/// a title or a search has no way through.
String usageValue(Object value) => switch (value) {
  final bool on => on ? 'yes' : 'no',
  final int count => countRange(count),
  final Enum choice => _snake(choice.name),
  _ => throw ArgumentError('Only switches, counts and fixed choices can be reported'),
};

String _snake(String name) => name.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}');

/// One thing someone did.
///
/// Each constructor takes switches, counts or fixed choices. The two that take
/// an item report its category and which features it uses, never its words,
/// dates or photos. Details show in Google Analytics once they're registered
/// there as custom dimensions (see ANALYTICS.md).
final class UsageEvent {
  UsageEvent._(this.name, [Map<String, Object> details = const {}])
    : details = {for (final MapEntry(:key, :value) in details.entries) key: usageValue(value)};

  final String name;
  final Map<String, String> details;

  UsageEvent.captureStarted(CaptureSource source, {TemplateKind? template})
    : this._('capture_started', {'added_by': source, 'template': ?template});

  UsageEvent.scanFinished(ScanResult result) : this._('scan_finished', {'result': result});

  /// A PDF was picked for a new item and read. [scanned]: its pages were
  /// pictures.
  UsageEvent.pdfImported(PdfImportResult result, {bool scanned = false})
    : this._('pdf_import_finished', {'result': result, 'is_scan': scanned});

  /// A PDF went onto an item. [isNew]: one still being added.
  UsageEvent.pdfAdded({required bool isNew}) : this._('pdf_added', {'is_new': isNew});

  /// A picked file couldn't be kept: over the size limit, or not a PDF.
  UsageEvent.pdfRefused(PdfRefusal why) : this._('pdf_refused', {'reason': why});

  UsageEvent.pdfOpened(PdfResult result, {required bool hadPassword, required bool downloaded})
    : this._('pdf_opened', {'result': result, 'has_password': hadPassword, 'downloaded': downloaded});

  UsageEvent.itemAdded(Memory item, CaptureSource source) : this._('item_added', {'added_by': source, ..._shape(item)});

  UsageEvent.itemEdited(Memory item) : this._('item_edited', _shape(item));

  UsageEvent.editDiscarded({required bool isNew}) : this._('edit_discarded', {'is_new': isNew});

  UsageEvent.itemDeleted() : this._('item_deleted');

  UsageEvent.deleteUndone() : this._('item_delete_undone');

  UsageEvent.itemArchived({required bool archived}) : this._(archived ? 'item_archived' : 'item_unarchived');

  /// [fromReminder]: started from a reminder's "Renewed it" button.
  UsageEvent.itemRenewed({bool fromReminder = false}) : this._('item_renewed', {'from_reminder': fromReminder});

  UsageEvent.secretRevealed() : this._('secret_revealed');

  UsageEvent.detailCopied() : this._('detail_copied');

  UsageEvent.searched({required int found}) : this._('vault_searched', {'found': found});

  UsageEvent.searchExampleUsed() : this._('search_example_used');

  UsageEvent.personRenamed() : this._('person_or_tag_renamed');

  UsageEvent.personRemoved() : this._('person_or_tag_removed');

  UsageEvent.personAdded({required bool withPhoto}) : this._('person_added', {'has_photo': withPhoto});

  UsageEvent.personPhotoChanged({required bool removed}) : this._('person_photo_changed', {'has_photo': !removed});

  UsageEvent.groupAdded({required bool suggested}) : this._('group_added', {'suggested': suggested});

  UsageEvent.groupRenamed() : this._('group_renamed');

  UsageEvent.groupRemoved() : this._('group_removed');

  /// [groups]: how many groups the person is in now.
  UsageEvent.personGroupsChanged({required int groups}) : this._('person_groups_changed', {'groups': groups});

  UsageEvent.groupPicked({required bool all}) : this._('group_filter_picked', {'is_all': all});

  UsageEvent.calendarAccess({required bool granted}) : this._('calendar_access_answered', {'granted': granted});

  UsageEvent.calendarImported({required int picked}) : this._('calendar_imported', {'picked': picked});

  UsageEvent.calendarSync({required bool on}) : this._('calendar_sync_changed', {'turned_on': on});

  UsageEvent.calendarOnRadar({required bool on}) : this._('calendar_radar_changed', {'turned_on': on});

  UsageEvent.calendarEventOpened() : this._('calendar_event_opened');

  /// [snoozed]: the reminder had been put off before.
  UsageEvent.notificationOpened(NudgeKind kind, {bool snoozed = false})
    : this._('reminder_opened', {'kind': kind, 'is_snoozed': snoozed});

  /// [daysLeft]: how long before the date the reminder came, as a range, or
  /// that the date had passed.
  UsageEvent.reminderButton(ReminderButton button, {required int daysLeft, required bool snoozed})
    : this._('reminder_button_tapped', {
        'button': button,
        'days_left': daysLeft < 0 ? DaysLeft.passed : daysLeft,
        'is_snoozed': snoozed,
      });

  UsageEvent.remindersChanged() : this._('reminders_changed');

  UsageEvent.appLock({required bool on}) : this._('app_lock_changed', {'turned_on': on});

  UsageEvent.themeChanged(ThemeMode theme) : this._('theme_changed', {'theme': theme});

  UsageEvent.vaultDeletedAll() : this._('vault_deleted_all');

  UsageEvent.signedIn(SignInMethod method) : this._('signed_in', {'method': method});

  UsageEvent.signedOut() : this._('signed_out');

  UsageEvent.accountDeleted() : this._('account_deleted');

  UsageEvent.planPicked(PlanPeriod period) : this._('plan_picked', {'period': period});

  UsageEvent.planStarted({required bool restored}) : this._('plan_started', {'restored': restored});

  UsageEvent.inviteShared() : this._('invite_shared');

  UsageEvent.inviteEntered() : this._('invite_entered');

  UsageEvent.rateTapped() : this._('rate_tapped');

  UsageEvent.updateCheckTapped() : this._('update_check_tapped');

  UsageEvent.updatePutOff() : this._('update_put_off');

  UsageEvent.goalPicked(UsageGoal goal) : this._('goal_picked', {'goal': goal});

  UsageEvent.onboardingFinished({required int goals, required bool appLock})
    : this._('onboarding_finished', {'goals': goals, 'app_lock': appLock});

  static Map<String, Object> _shape(Memory m) => {
    'category': m.category,
    'has_date': m.hasExpiry,
    'repeats': m.recurrence,
    'is_secret': m.isSensitive,
    'has_photo': m.attachments.any((a) => !a.isPdf),
    'has_pdf': m.attachments.any((a) => a.isPdf),
    'has_person_or_tag': m.tags.isNotEmpty,
  };

  /// The goal behind a stored label, or null for one this version dropped.
  static UsageGoal? goal(String label) {
    final i = Goals.all.indexOf(label);
    return i < 0 ? null : UsageGoal.values[i];
  }

  @override
  String toString() => '$name $details';
}

/// Where reports go.
abstract interface class UsageSink {
  /// Turning off also forgets what's waiting to be sent, and this install's id.
  Future<void> setEnabled(bool on, {required bool forget});
  Future<void> screen(String name);
  Future<void> event(String name, Map<String, String> details);
  Future<void> property(String name, String value);
}

/// Google Analytics, through Firebase.
///
/// Both platforms ship with collection off (see AndroidManifest.xml and
/// Info.plist), so nothing is sent until [setEnabled] says so here.
class FirebaseSink implements UsageSink {
  FirebaseAnalytics? _instance;

  static bool get _onIos => defaultTargetPlatform == TargetPlatform.iOS;

  Future<FirebaseAnalytics> _analytics() async {
    if (_instance == null) await startFirebase();
    return _instance ??= FirebaseAnalytics.instance;
  }

  @override
  Future<void> setEnabled(bool on, {required bool forget}) async {
    // On iOS, starting Firebase is enough to register the install with Google,
    // even with collection off. So it isn't started until it's wanted.
    if (_onIos && !on && _instance == null) return;
    final analytics = await _analytics();
    await analytics.setAnalyticsCollectionEnabled(on);
    if (forget) await analytics.resetAnalyticsData();
  }

  @override
  Future<void> screen(String name) async => (await _analytics()).logScreenView(screenName: name);

  @override
  Future<void> event(String name, Map<String, String> details) async =>
      (await _analytics()).logEvent(name: name, parameters: details);

  @override
  Future<void> property(String name, String value) async =>
      (await _analytics()).setUserProperty(name: name, value: value);
}

/// Debug builds print what a release would send, and send nothing.
class ConsoleSink implements UsageSink {
  const ConsoleSink();

  @override
  Future<void> setEnabled(bool on, {required bool forget}) async => debugPrint('usage: ${on ? 'on' : 'off'}');

  @override
  Future<void> screen(String name) async => debugPrint('usage: screen $name');

  @override
  Future<void> event(String name, Map<String, String> details) async => debugPrint('usage: $name $details');

  @override
  Future<void> property(String name, String value) async => debugPrint('usage: $name = $value');
}

/// How Vaulty is used, for deciding what to improve: which screens people
/// open, what they tap, and roughly how much they keep.
///
/// Off until [setEnabled], which follows the person's choice (see
/// `state/usage_state.dart`). Reporting never holds up the app, and a failure
/// is only logged.
abstract final class Analytics {
  /// Release builds report. So does any build made with
  /// `--dart-define=ANALYTICS=true`, for checking against Firebase's DebugView.
  static const _reports = kReleaseMode || bool.fromEnvironment('ANALYTICS');

  @visibleForTesting
  static UsageSink sink = _reports ? FirebaseSink() : const ConsoleSink();

  /// Null until the choice has been applied once since launch.
  static bool? _on;

  static AppScreen? _shown;
  static AppScreen? _sentScreen;
  static Map<UsageProperty, String> _profile = const {};
  static final _sentProfile = <UsageProperty, String>{};
  static Future<void> _queue = Future.value();

  /// Completes once everything so far has been handed over.
  @visibleForTesting
  static Future<void> get idle => _queue;

  @visibleForTesting
  static void reset(UsageSink testSink) {
    sink = testSink;
    _on = null;
    _shown = _sentScreen = null;
    _profile = const {};
    _sentProfile.clear();
    _queue = Future.value();
  }

  /// Applied at every launch, even when off, so a choice that was saved just
  /// before the app closed still reaches Firebase.
  static void setEnabled(bool on) {
    if (on == _on) return;
    final wasOn = _on ?? false;
    _on = on;
    _sentProfile.clear();
    _sentScreen = null;
    _send((s) => s.setEnabled(on, forget: wasOn && !on));
    if (!on) return;
    _sendProfile();
    _sendScreen();
  }

  static void track(UsageEvent event) {
    if (!(_on ?? false)) return;
    // So the event lands on the screen it happened on.
    _sendScreen();
    _send((s) => s.event(event.name, event.details));
  }

  /// The screen on show, remembered even while off so that turning reporting
  /// on starts from the right place.
  static AppScreen? get shown => _shown;

  /// [screen] is now on show. Reported once the current tap is dealt with:
  /// closing one sheet to open another is one move, not a visit to the page
  /// behind them.
  static void show(AppScreen screen) {
    _shown = screen;
    scheduleMicrotask(_sendScreen);
  }

  static void _sendScreen() {
    final screen = _shown;
    if (!(_on ?? false) || screen == null || screen == _sentScreen) return;
    _sentScreen = screen;
    _send((s) => s.screen(_snake(screen.name)));
  }

  static void describe(Map<UsageProperty, String> profile) {
    _profile = profile;
    if (_on ?? false) _sendProfile();
  }

  static void _sendProfile() {
    for (final MapEntry(key: property, :value) in _profile.entries) {
      if (_sentProfile[property] == value) continue;
      _sentProfile[property] = value;
      _send((s) => s.property(_snake(property.name), value));
    }
  }

  /// In order, one at a time.
  static void _send(Future<void> Function(UsageSink sink) report) {
    _queue = _queue.then((_) => report(sink)).catchError((Object e) => debugPrint('usage report failed: $e'));
  }
}

/// A page that reports itself as [screen] when it opens.
MaterialPageRoute<T> screenRoute<T>(AppScreen screen, WidgetBuilder builder, {bool fullscreenDialog = false}) =>
    MaterialPageRoute<T>(
      settings: RouteSettings(name: screen.name),
      builder: builder,
      fullscreenDialog: fullscreenDialog,
    );

/// Reports pages and sheets as they open and close. Each navigator needs its
/// own. Routes without an [AppScreen] name (dialogs, menus) are passed over.
class ScreenObserver extends NavigatorObserver {
  static final _screens = AppScreen.values.asNameMap();

  /// What was showing when each route opened, to go back to as it closes.
  static final _behind = Expando<AppScreen>();

  /// The route that opened right on top of each one.
  static final _above = Expando<Route<dynamic>>();

  /// The first page, on [route], is ready and is called [screen]. A reminder
  /// that opened Vaulty may have put its item on top by then: the item stays
  /// what's on show, and goes back to [screen] when it closes (#135).
  static void firstPage(Route<dynamic>? route, AppScreen screen) {
    final above = route == null ? null : _above[route];
    if (above != null && above.isActive) {
      _behind[above] = screen;
    } else {
      Analytics.show(screen);
    }
  }

  static void _show(AppScreen? screen) {
    if (screen != null) Analytics.show(screen);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _behind[route] = Analytics.shown;
    if (previousRoute != null) _above[previousRoute] = route;
    _show(_screens[route.settings.name]);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) _above[previousRoute] = null;
    _show(_behind[route]);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute == null) return;
    if (oldRoute != null) _behind[newRoute] = _behind[oldRoute];
    _show(_screens[newRoute.settings.name]);
  }
}
