import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/memory.dart';
import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/auth_service.dart';
import '../services/calendar_service.dart';
import '../services/notification_service.dart';
import '../services/review_service.dart';
import '../services/settings.dart';
import '../services/update_service.dart';
import '../state/account_state.dart';
import '../state/calendar_state.dart';
import '../state/usage_state.dart';
import '../state/today_state.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/read_only.dart';
import '../widgets/mascot.dart';
import '../widgets/memory_cards.dart';
import '../widgets/nav_bar.dart';
import '../widgets/reminder_sheet.dart';
import '../widgets/update_prompt.dart';
import 'account_screen.dart';
import 'calendar_import_screen.dart';
import 'tag_screen.dart';

class MeScreen extends ConsumerWidget {
  const MeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vc;
    final settings = ref.watch(settingsProvider);
    final items = ref.watch(vaultProvider).value ?? const [];
    final soon = ref.watch(radarProvider).where((m) => m.dueIn! >= 0 && m.dueIn! <= 30).length;
    final people = ref.watch(peopleProvider).length;
    final notifier = ref.read(settingsProvider.notifier);
    final name = settings.name.trim();
    // iOS names the unlock it actually has; Android copy stays generic.
    final ios = context.isCupertino;
    final biometric = ref.watch(biometricProvider).value ?? Biometric.faceId;
    final version = ref.watch(packageInfoProvider).value?.version;
    final calendarAccess = ref.watch(calendarAccessProvider).value ?? true;
    final account = ref.watch(accountProvider).value;
    void push(AppScreen screen, Widget page) => Navigator.of(context).push(screenRoute<void>(screen, (_) => page));

    return ListView(
      padding:
          context.pageInsets + EdgeInsets.fromLTRB(Space.page, MediaQuery.paddingOf(context).top + 20, Space.page, 140),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                name.isEmpty ? 'You' : name,
                style: context.type.display,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            VIconButton(G.pen, label: 'Edit name', filled: true, onTap: () => _editName(context, ref, settings.name)),
          ],
        ),
        const SizedBox(height: 22),
        Row(
          // The numbers stay level when a label takes two lines.
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Stat(value: items.length, label: 'Memories'),
            _Stat(value: soon, label: 'Due in 30 days'),
            _Stat(value: people, label: 'People'),
            _Stat(value: settings.streak, label: 'Day streak'),
          ],
        ),
        const SizedBox(height: 28),
        // Signed out, the app shows sign-in instead; read-only, the banner
        // above leads there.
        if (account != null) ...[
          ListGroup(
            header: 'Account',
            children: [
              ListRow(
                title: account.display,
                subtitle: 'Signed in with ${account.method.label}',
                glyph: G.profile,
                onTap: () => push(AppScreen.account, const AccountScreen()),
              ),
            ],
          ),
          const SizedBox(height: 24),
        ],
        ListGroup(
          header: 'Security',
          children: [
            SwitchRow(
              title: 'App lock',
              subtitle: !ios
                  ? 'Fingerprint or PIN to open'
                  : (biometric == Biometric.passcode ? 'Passcode to open' : '${biometric.label} or passcode to open'),
              glyph: ios ? biometric.glyph : G.fingerprint,
              value: settings.lockEnabled,
              onChanged: (v) async {
                final toast = toaster(context);
                if (!await AuthService.isAvailable()) {
                  toast('Set up a screen lock on your phone first', icon: G.lock);
                  return;
                }
                final ok = await AuthService.authenticate(v ? 'Turn on app lock' : 'Turn off app lock');
                if (!ok) return;
                Haptics.success();
                // First, or the lock screen comes up and asks again.
                if (v) ref.read(unlockedProvider.notifier).set(true);
                await notifier.change((s) => s.copyWith(lockEnabled: v));
              },
            ),
          ],
        ),
        const SizedBox(height: 24),
        ListGroup(
          header: 'Vault',
          children: [
            ListRow(
              title: 'People & tags',
              glyph: G.people,
              onTap: () => push(AppScreen.peopleAndTags, const ManageTagsScreen()),
            ),
            ListRow(
              title: 'Archived',
              glyph: G.archive,
              onTap: () => push(AppScreen.archived, const _ArchivedScreen()),
            ),
            ListRow(
              title: 'Reminders',
              subtitle:
                  '${settings.reminderOffsets.map(offsetShort).join(', ')} · ${timeLabel(settings.reminderMinutes)}',
              glyph: G.bell,
              onTap: () async {
                final toast = toaster(context);
                final choice = await showReminderSheet(context, defaults: settings.reminders, forDefaults: true);
                if (choice == null) return;
                await notifier.change(
                  (s) => s.copyWith(
                    reminderOffsets: choice.offsets ?? s.reminderOffsets,
                    reminderMinutes: choice.minutes ?? s.reminderMinutes,
                  ),
                );
                final ok = await AuthService.guardExternal(NotificationService.requestPermission);
                toast(
                  ok ? 'Default reminders saved' : 'Saved. Turn on notifications for Vaulty in Settings',
                  icon: G.bell,
                );
              },
            ),
          ],
        ),
        const SizedBox(height: 24),
        ListGroup(
          header: 'Calendar',
          children: [
            SwitchRow(
              title: 'Show dates in my calendar',
              subtitle: settings.calendarSync
                  ? 'In a calendar called Vaulty, kept up to date'
                  : 'Titles and dates only, never the details',
              glyph: G.calendar,
              value: settings.calendarSync,
              onChanged: (on) => _setCalendarSync(context, ref, on),
            ),
            SwitchRow(
              title: 'Show events on the Radar',
              subtitle: settings.showCalendarEvents && !calendarAccess
                  ? 'Needs calendar access. Turn it on in Settings'
                  : 'The next ${CalendarService.lookAhead} days, read on this phone',
              glyph: G.radar,
              value: settings.showCalendarEvents,
              onChanged: (on) => _setCalendarEvents(context, ref, on),
            ),
            ListRow(
              title: 'Import from calendar',
              subtitle: 'Birthdays, renewals and deadlines you already have',
              glyph: G.download,
              onTap: () => push(AppScreen.calendarImport, const CalendarImportScreen()),
            ),
          ],
        ),
        const SizedBox(height: 24),
        ListGroup(
          header: 'Appearance',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
              child: Row(
                children: [
                  VIcon(G.sun, size: 21, color: c.inkSoft),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text('Theme', style: context.type.item.copyWith(fontWeight: FontWeight.w500)),
                  ),
                  _ThemePicker(
                    value: settings.themeMode,
                    onChanged: (m) => notifier.change((s) => s.copyWith(themeMode: m)),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
        ListGroup(
          header: 'About',
          children: [
            ListRow(
              title: 'Rate Vaulty',
              subtitle: 'A review helps other people find it',
              glyph: G.star,
              onTap: () async {
                Analytics.track(UsageEvent.rateTapped());
                final toast = toaster(context);
                final opened = await ReviewService.openStorePage(learnedAppStoreId: settings.appStoreId);
                if (!opened) toast('Ratings open once Vaulty is in the App Store', icon: G.star);
              },
            ),
            ListRow(
              title: 'Check for updates',
              subtitle: version == null ? null : 'You have version $version',
              glyph: G.download,
              onTap: () {
                Analytics.track(UsageEvent.updateCheckTapped());
                checkForUpdate(context, ref, manual: true);
              },
            ),
            SwitchRow(
              title: 'Share usage data',
              subtitle: 'Screens, taps and rough counts. Never what you save',
              glyph: G.sparkle,
              value: ref.watch(usageAllowedProvider) ?? false,
              onChanged: (on) => notifier.change((s) => s.copyWith(analytics: on)),
            ),
          ],
        ),
        // Hidden until this phone has unlocked the vault: before that, a
        // delete here couldn't reach the account or the other phones.
        if (ref.watch(vaultUnlockedProvider).value ?? false) ...[
          const SizedBox(height: 24),
          ListGroup(
            children: [
              ListRow(
                title: 'Delete all memories',
                subtitle: account == null
                    ? 'Every memory, photo, PDF, person and group on this phone'
                    : 'From this phone, your other phones and your account',
                glyph: G.trash,
                danger: true,
                onTap: () => _deleteAll(context, ref),
              ),
            ],
          ),
          if (account != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
              child: Text(
                'To remove your vault from this phone only, sign out in Account.',
                style: context.type.caption,
              ),
            ),
        ],
        const SizedBox(height: 36),
        const Center(child: Wordmark(size: 22)),
        const SizedBox(height: 6),
        Center(
          child: Text(
            '${version == null ? '' : 'Version $version  ·  '}encrypted on this phone before it syncs',
            style: context.type.caption.copyWith(color: c.inkFaint),
          ),
        ),
      ],
    );
  }

  static bool _askingForCalendar = false;

  /// Turning on asks for calendar access, says where the calendar will sync
  /// if it isn't kept on the phone, then fills it. Turning off deletes it.
  Future<void> _setCalendarSync(BuildContext context, WidgetRef ref, bool on) async {
    final toast = toaster(context);
    final vault = ref.read(vaultProvider.notifier);
    final settings = ref.read(settingsProvider.notifier);
    if (!on) {
      try {
        if (await vault.stopCalendarSync()) {
          toast('Removed the Vaulty calendar', icon: G.calendar);
        } else {
          toast(
            'Turned off. Allow calendar access so Vaulty can remove its calendar',
            icon: G.calendar,
            action: const ToastAction('Settings', CalendarService.openSettings),
          );
        }
      } catch (e) {
        toast('Couldn’t remove the calendar: $e', icon: G.warning);
      }
      return;
    }
    // The switch moves once this is settled. Until then another tap would ask
    // all of it again.
    if (_askingForCalendar) return;
    _askingForCalendar = true;
    try {
      if (!await _calendarAccess(toast)) return;
      final home = await CalendarService.home();
      if (!home.local) {
        if (!context.mounted) return;
        final ok = await confirmDialog(
          context,
          title: 'Sync with ${home.name}?',
          message:
              'Your phone keeps its calendars in ${home.name}, so the Vaulty calendar will sync there too. '
              'It holds titles and dates only. Details, numbers, photos and PDFs stay in Vaulty.',
          confirm: 'Turn on',
        );
        if (!ok) return;
      }
      await settings.change((s) => s.copyWith(calendarSync: true));
    } finally {
      _askingForCalendar = false;
    }
    try {
      final count = await vault.syncCalendar();
      // Turned off again before it started.
      if (count == null) return;
      Haptics.success();
      toast(
        count == 0
            ? 'Calendar on. Dated items will show up there'
            : 'Added $count ${count == 1 ? 'date' : 'dates'} to your calendar',
        icon: G.calendar,
      );
    } catch (e) {
      // Nothing half-made stays behind.
      try {
        await vault.stopCalendarSync();
      } catch (e) {
        debugPrint('calendar removal failed: $e');
      }
      toast('Couldn’t set up the calendar: $e', icon: G.warning);
    }
  }

  Future<void> _setCalendarEvents(BuildContext context, WidgetRef ref, bool on) async {
    final toast = toaster(context);
    final settings = ref.read(settingsProvider.notifier);
    if (on && !await _calendarAccess(toast)) return;
    if (!context.mounted) return;
    ref.invalidate(calendarAccessProvider);
    await settings.change((s) => s.copyWith(showCalendarEvents: on));
  }

  /// Asks for calendar access, or points to Settings once it's been refused.
  static Future<bool> _calendarAccess(Toast toast) async {
    final granted = await CalendarService.requestAccess().catchError((Object _) => false);
    Analytics.track(UsageEvent.calendarAccess(granted: granted));
    if (!granted) {
      toast(
        'Allow calendar access for Vaulty in Settings',
        icon: G.calendar,
        action: const ToastAction('Settings', CalendarService.openSettings),
      );
    }
    return granted;
  }

  Future<void> _editName(BuildContext context, WidgetRef ref, String current) async {
    // Read now: the sign-in gate can take this page's place meanwhile.
    final settings = ref.read(settingsProvider.notifier);
    if (context.isCupertino) {
      final name = await showTextAlert(
        context,
        title: 'What should we call you?',
        initial: current,
        placeholder: 'Name or nickname',
        capitalization: TextCapitalization.words,
        maxLength: 24,
        allowEmpty: true,
      );
      if (name != null) await settings.change((s) => s.copyWith(name: name.trim()));
      return;
    }
    final ctrl = TextEditingController(text: current);
    final name = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      routeSettings: editingRoute,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(Space.page, 0, Space.page, MediaQuery.viewInsetsOf(ctx).bottom + 16),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('What should we call you?', style: ctx.type.headline.copyWith(fontSize: 26)),
              const SizedBox(height: 16),
              TextField(
                controller: ctrl,
                autofocus: true,
                maxLength: 24,
                style: ctx.type.body,
                textCapitalization: TextCapitalization.words,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(hintText: 'Name or nickname', counterText: ''),
                onSubmitted: (v) => Navigator.pop(ctx, v),
              ),
              const SizedBox(height: 16),
              VButton(label: 'Save', onPressed: () => Navigator.pop(ctx, ctrl.text)),
            ],
          ),
        ),
      ),
    );
    if (name != null) {
      await settings.change((s) => s.copyWith(name: name.trim()));
    }
  }

  /// Deletes every memory here, on the other phones and in the account, after
  /// the confirm sheet and the phone's own unlock. The account, keys and
  /// settings stay.
  Future<void> _deleteAll(BuildContext context, WidgetRef ref) async {
    if (blockedWhileReadOnly(context)) return;
    final signedIn = ref.read(accountProvider).value != null;
    final confirmed = await confirmCannotUndo(
      context,
      title: 'Delete all memories?',
      message: signedIn
          ? 'Every memory, photo, PDF, person and group will be deleted here, on your other phones and from your '
                'account. Your account, recovery key and settings stay. This can’t be undone.'
          : 'Every memory, photo, PDF, person and group will be deleted from this phone. Your settings stay. '
                'This can’t be undone.',
      confirm: 'Delete all',
    );
    if (!confirmed || !context.mounted) return;
    final toast = toaster(context);
    if (!await AuthService.authenticate('Confirm deleting all memories')) return;
    final bool reached;
    try {
      reached = await ref.read(vaultProvider.notifier).deleteAll();
    } on AccountError catch (e) {
      toast(e.message, icon: G.warning);
      return;
    } on ReadOnlyVault catch (e) {
      toast(e.message, icon: G.lock);
      return;
    }
    toast(
      reached ? 'All memories deleted' : 'Deleted here. Your other phones catch up when you’re online.',
      icon: G.trash,
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label});
  final int value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final text = Text(label, style: context.type.caption.copyWith(fontSize: 11.5));
    return Expanded(
      child: Padding(
        padding: const EdgeInsetsDirectional.only(end: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$value', style: context.type.numeral(34)),
            const SizedBox(height: 4),
            // Several words go onto a second line; one would be cut in two.
            label.contains(' ') ? text : FitLabel(child: text),
          ],
        ),
      ),
    );
  }
}

class _ThemePicker extends StatelessWidget {
  const _ThemePicker({required this.value, required this.onChanged});

  final ThemeMode value;
  final ValueChanged<ThemeMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    const options = [
      (ThemeMode.light, G.sun, 'Light'),
      (ThemeMode.dark, G.moon, 'Dark'),
      (ThemeMode.system, G.phone, 'System'),
    ];
    if (context.isCupertino) {
      return CupertinoSlidingSegmentedControl<ThemeMode>(
        groupValue: value,
        onValueChanged: (m) {
          if (m != null) onChanged(m);
        },
        children: {
          for (final (mode, glyph, label) in options)
            mode: Semantics(
              label: '$label theme',
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                child: VIcon(glyph, size: 16, color: value == mode ? c.ink : c.inkFaint),
              ),
            ),
        },
      );
    }
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: c.sunken, borderRadius: BorderRadius.circular(999)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (mode, glyph, label) in options)
            Pressable(
              onTap: () => onChanged(mode),
              semanticLabel: '$label theme',
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: value == mode ? c.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                  border: value == mode ? Border.all(color: c.line) : null,
                ),
                child: VIcon(glyph, size: 16, color: value == mode ? c.ink : c.inkFaint),
              ),
            ),
        ],
      ),
    );
  }
}

class _ArchivedScreen extends ConsumerWidget {
  const _ArchivedScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // For the countdowns.
    ref.watch(todayProvider);
    final archived = ref.watch(archivedProvider);
    final items = archived.value ?? const [];
    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        largeTitle: 'Archived',
      ),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.only(bottom: 40),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 20),
            child: Text('Archived', style: context.type.display.copyWith(fontSize: 36)),
          ),
          if (archived.isLoading && !archived.hasValue)
            const Center(child: Spinner())
          else if (items.isEmpty)
            const EmptyState(
              title: 'Nothing archived',
              subtitle: 'Swipe items away on the Radar to tuck them here.',
              mood: MascotMood.sleepy,
              prop: MascotProp.zzz,
              size: 100,
            )
          else
            MemoryList(items: items),
        ],
      ),
    );
  }
}
