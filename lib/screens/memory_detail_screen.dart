import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/memory.dart';
import '../services/analytics.dart';
import '../services/auth_service.dart';
import '../services/private_clipboard.dart';
import '../services/review_service.dart';
import '../services/settings.dart';
import '../state/today_state.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/conflict_banner.dart';
import '../widgets/encrypted_image.dart';
import '../widgets/flow_sheet.dart';
import '../widgets/glass.dart';
import '../widgets/glyphs.dart';
import '../widgets/read_only.dart';
import '../widgets/mascot.dart';
import '../widgets/nav_bar.dart';
import '../widgets/reminder_sheet.dart';
import '../widgets/renew_sheet.dart';
import '../widgets/tag_widgets.dart';
import '../widgets/pdf_tile.dart';
import '../widgets/splash_intro.dart';
import 'memory_editor_screen.dart';
import 'pdf_screen.dart';

class MemoryDetailScreen extends ConsumerStatefulWidget {
  const MemoryDetailScreen({super.key, required this.memoryId, this.renewDue});

  final String memoryId;

  /// Opened with a reminder's "Renewed it" button, about this due date: asks
  /// for the new date as soon as the vault is unlocked.
  final DateTime? renewDue;

  @override
  ConsumerState<MemoryDetailScreen> createState() => _MemoryDetailScreenState();
}

class _MemoryDetailScreenState extends ConsumerState<MemoryDetailScreen> {
  /// A secret's details, shown after Face ID / fingerprint.
  bool _revealed = false;

  /// Everyday details shown while the home screen's eye is closed. No unlock
  /// needed: the eye hides values from onlookers, it doesn't lock them.
  bool _peek = false;

  /// The reminder's "Renewed it" still has to ask for the new date.
  late bool _askToRenew = widget.renewDue != null;

  /// Asks once the item is loaded and no lock screen covers it. Not when it
  /// has moved on since the reminder: renewed already, or archived.
  void _renewFromReminder(Memory m) {
    if (!_askToRenew) return;
    if (ref.watch(settingsProvider.select((s) => s.lockEnabled)) && !ref.watch(unlockedProvider)) return;
    if (!ref.watch(splashDoneProvider)) return;
    _askToRenew = false;
    if (!m.canRenew || m.isArchived) return;
    if (daysBetween(m.expiryDate!, widget.renewDue!) != 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _renew(m, fromReminder: true);
    });
  }

  Memory? _find() {
    final live = ref.watch(memoryByIdProvider(widget.memoryId));
    if (live != null) return live;
    return ref.watch(archivedProvider).value?.where((m) => m.id == widget.memoryId).firstOrNull;
  }

  /// Opened by a reminder, this can be on screen before the vault is.
  bool get _loading =>
      [ref.watch(vaultProvider), ref.watch(archivedProvider)].any((items) => items.isLoading && !items.hasValue);

  Future<void> _reveal() async {
    final ok = await AuthService.authenticate('Reveal this secret');
    if (!mounted) return;
    if (ok) {
      Haptics.success();
      setState(() => _revealed = true);
      Analytics.track(UsageEvent.secretRevealed());
    }
  }

  Future<void> _show(Memory m) async {
    if (m.isSensitive) return _reveal();
    setState(() => _peek = true);
  }

  void _hide() => setState(() {
    _revealed = false;
    _peek = false;
  });

  Future<void> _copy(Memory m, String value) async {
    final toast = toaster(context);
    await PrivateClipboard.copy(value, secret: m.isSensitive);
    Analytics.track(UsageEvent.detailCopied());
    toast(m.isSensitive ? 'Copied. Paste it within 2 minutes.' : 'Copied', icon: G.copy);
  }

  /// The notes' own "Copy", for the part that's selected. The usual one would
  /// put it on show.
  Widget _notesMenu(Memory m, BuildContext context, EditableTextState notes) =>
      AdaptiveTextSelectionToolbar.buttonItems(
        anchors: notes.contextMenuAnchors,
        buttonItems: [
          for (final b in notes.contextMenuButtonItems)
            b.type != ContextMenuButtonType.copy
                ? b
                : b.copyWith(
                    onPressed: () {
                      final TextEditingValue(:text, :selection) = notes.textEditingValue;
                      notes.hideToolbar();
                      if (selection.isValid && !selection.isCollapsed) _copy(m, selection.textInside(text));
                    },
                  ),
        ],
      );

  Future<void> _archive(Memory m) async {
    if (!mounted || blockedWhileReadOnly(context)) return;
    final notifier = ref.read(vaultProvider.notifier);
    final nav = Navigator.of(context);
    final toast = toaster(context);
    await notifier.setArchived(m.id, !m.isArchived);
    nav.pop();
    toast(m.isArchived ? 'Restored “${m.title}”' : 'Archived “${m.title}”', icon: G.archive);
  }

  Future<void> _delete(Memory m) async {
    if (!mounted || blockedWhileReadOnly(context)) return;
    final notifier = ref.read(vaultProvider.notifier);
    final nav = Navigator.of(context);
    final toast = toaster(context);
    // No "are you sure?": deleting is undoable for a few seconds instead.
    nav.pop();
    await notifier.delete(m);
    toast('Deleted “${m.title}”', icon: G.trash, action: ToastAction('Undo', () => notifier.undoDelete(m.id)));
  }

  Future<void> _renew(Memory m, {bool fromReminder = false}) async {
    if (blockedWhileReadOnly(context)) return;
    final date = await showRenewSheet(context, m);
    if (date == null || !mounted) return;
    final toast = toaster(context);
    await ref.read(vaultProvider.notifier).renew(m, date, fromReminder: fromReminder);
    toast('Renewed until ${DateFormat('d MMM yyyy').format(date)}', icon: G.check);
    if (mounted) ReviewService.maybeAsk(ref);
  }

  Future<void> _editReminders(Memory m) async {
    if (blockedWhileReadOnly(context)) return;
    final defaults = ref.read(settingsProvider).reminders;
    final choice = await showReminderSheet(
      context,
      defaults: defaults,
      offsets: m.reminderOffsets,
      minutes: m.reminderMinutes,
      remind: m.remind,
      recurrence: m.recurrence,
      early: m.earlyOffsets,
    );
    if (choice == null || !mounted) return;
    await ref
        .read(vaultProvider.notifier)
        .save(
          m.copyWith(
            remind: choice.remind,
            reminderOffsets: choice.offsets,
            clearReminderOffsets: choice.offsets == null,
            reminderMinutes: choice.minutes,
            clearReminderMinutes: choice.minutes == null,
          ),
        );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    // For the countdown.
    ref.watch(todayProvider);
    final m = _find();
    if (m == null) {
      return Scaffold(
        appBar: vAppBar(
          context,
          leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        ),
        body: _loading
            ? null
            : const Center(
                child: EmptyState(title: 'Gone', subtitle: 'This memory no longer exists.', mood: MascotMood.wow),
              ),
      );
    }
    _renewFromReminder(m);
    final hideAll = ref.watch(settingsProvider.select((s) => s.hideValues));
    final hidden = m.isSensitive ? !_revealed : hideAll && !_peek;
    // Secrets, and everything while the home eye is closed, can be hidden.
    final hideable = m.isSensitive || hideAll;
    // One eye is enough: put it on the first section that can hide.
    final firstSecret = m.metadata.isNotEmpty ? 0 : (m.attachments.isNotEmpty ? 1 : 2);
    Widget header(String title, int section) => Row(
      children: [
        Expanded(child: Eyebrow(title)),
        if (hideable && section == firstSecret)
          EyeToggle(hidden: hidden, size: 40, label: hidden ? 'Show' : 'Hide', onTap: hidden ? () => _show(m) : _hide),
      ],
    );

    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        largeTitle: m.title,
        actions: [
          VIconButton(
            G.pen,
            label: 'Edit',
            onTap: () async {
              if (blockedWhileReadOnly(context)) return;
              if (m.isSensitive && !_revealed) {
                await _reveal();
                if (!_revealed || !context.mounted) return;
              }
              presentFlow<void>(context, AppScreen.editor, (_) => MemoryEditorScreen(initial: m));
            },
          ),
          MenuButton(
            actions: [
              MenuAction(
                m.isArchived ? 'Restore' : 'Archive',
                m.isArchived ? G.unarchive : G.archive,
                () => _archive(m),
              ),
              MenuAction('Delete', G.trash, () => _delete(m), destructive: true),
            ],
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 8, Space.page, 48),
        children: [
          Row(
            children: [
              CategoryLabel.of(m),
              if (m.isSensitive) ...[
                const SizedBox(width: 12),
                VIcon(G.lock, size: 13, color: c.inkFaint, stroke: 1.9),
                const SizedBox(width: 4),
                Text('SECRET', style: context.type.eyebrow),
              ],
              if (m.isArchived) ...[const SizedBox(width: 12), Text('ARCHIVED', style: context.type.eyebrow)],
            ],
          ),
          const SizedBox(height: 12),
          Text(m.title, style: context.type.display.copyWith(fontSize: 38)),
          if (m.tags.isNotEmpty) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [for (final t in m.tags) TagChip(tag: t, onTap: () => openTag(context, t))],
            ),
          ],
          ConflictBanner(
            memory: m,
            onOpen: (id) =>
                Navigator.of(context).push(screenRoute<void>(AppScreen.item, (_) => MemoryDetailScreen(memoryId: id))),
          ),
          if (m.hasExpiry) ...[
            const SizedBox(height: 24),
            _Countdown(memory: m, onRenew: m.canRenew && !m.isArchived ? () => _renew(m) : null),
          ],
          if (m.metadata.isNotEmpty) ...[
            const SizedBox(height: 28),
            header('Details', 0),
            const SizedBox(height: 10),
            VCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (var i = 0; i < m.metadata.length; i++) ...[
                    if (i > 0) const Hairline(indent: 18),
                    _DetailRow(
                      entry: m.metadata[i],
                      hidden: hidden,
                      onReveal: () => _show(m),
                      onCopy: hidden ? null : () => _copy(m, m.metadata[i].value),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (m.attachments.isNotEmpty) ...[
            const SizedBox(height: 28),
            header(filesTitle(m.attachments), 1),
            const SizedBox(height: 10),
            SizedBox(
              height: 140,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                itemCount: m.attachments.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (_, i) {
                  final a = m.attachments[i];
                  // A covered tile, never a blurred photo or a PDF's name:
                  // nothing of the file is drawn.
                  if (hidden) {
                    return Pressable(
                      onTap: () => _show(m),
                      semanticLabel: a.isPdf ? 'Hidden PDF. Show' : 'Hidden photo. Show',
                      child: Container(
                        width: 140,
                        decoration: glassDecoration(context, radius: Radii.m, shadow: false),
                        alignment: Alignment.center,
                        child: VIcon(G.eyeOff, size: 26, color: c.inkFaint),
                      ),
                    );
                  }
                  if (a.isPdf) return PdfTile(name: a.name, onTap: () => openPdf(context, a));
                  return GestureDetector(
                    onTap: () => openImageViewer(context, a),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(Radii.m),
                      child: SizedBox(width: 140, child: EncryptedImage(attachment: a)),
                    ),
                  );
                },
              ),
            ),
          ],
          if (m.rawContent.isNotEmpty) ...[
            const SizedBox(height: 28),
            header('Notes', 2),
            const SizedBox(height: 10),
            VCard(
              onTap: hidden ? () => _show(m) : null,
              semanticLabel: hidden ? 'Hidden notes. Show' : null,
              child: hidden
                  ? MaskedValue(value: m.rawContent, hidden: true, style: context.type.body)
                  : SelectableText(
                      m.rawContent,
                      style: context.type.body,
                      contextMenuBuilder: (context, notes) => _notesMenu(m, context, notes),
                    ),
            ),
          ],
          if (m.hasExpiry && !m.isArchived) ...[
            const SizedBox(height: 28),
            Row(
              children: [
                const Expanded(child: Eyebrow('Reminders')),
                Pressable(
                  onTap: () => _editReminders(m),
                  semanticLabel: 'Edit reminders',
                  child: Text(
                    'Edit',
                    style: context.type.caption.copyWith(color: c.brand, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(m.reminderSummary(ref.watch(settingsProvider).reminders), style: context.type.caption),
            const SizedBox(height: 10),
            if (m.remind) _Reminders(memoryId: m.id),
          ],
          const SizedBox(height: 32),
          Row(
            children: [
              VIcon(G.shield, size: 14, color: c.inkFaint),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'End-to-end encrypted  ·  added ${DateFormat('d MMM yyyy').format(m.createdAt)}',
                  style: context.type.caption.copyWith(color: c.inkFaint),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Countdown extends StatelessWidget {
  const _Countdown({required this.memory, this.onRenew});

  final Memory memory;

  /// Shown for one-off dates: a one-tap renewal instead of editing.
  final VoidCallback? onRenew;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final days = memory.dueIn!;
    final u = memory.urgency!;
    final renewing = memory.isRenewalAhead;
    // Close enough that renewing is the thing to do here.
    final actNow = days <= 60 || memory.needsRenewalNow;
    final color = u == Urgency.chill ? c.acid : u.color(c);
    final progress = days < 0 ? 1.0 : (1 - days / memory.recurrence.days).clamp(0.02, 1.0);
    const fg = Colors.white;
    const fgSoft = Color(0xD1FFFFFF);
    // On the hero glass the status colours need their lighter, dark-mode cut.
    final onHero = switch (u) {
      Urgency.expired || Urgency.urgent => kHeroAlert,
      Urgency.soon => kHeroSoon,
      Urgency.chill => color,
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
      decoration: heroDecoration(context, radius: 32),
      child: DefaultTextStyle.merge(
        style: const TextStyle(color: fg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  // Read as one phrase ("238 days to go"), not the number on its own.
                  child: Semantics(
                    label: memory.spokenCountdown,
                    excludeSemantics: true,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        // Three or four digits at 96pt don't fit a narrow phone: the
                        // numeral shrinks to fit and the unit wraps, never overflows.
                        Flexible(
                          flex: 3,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.bottomLeft,
                            child: Text('${days.abs()}', style: context.type.numeral(96, onHero)),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          flex: 2,
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Text(
                              days < 0 && memory.dateKind != DateKind.event ? 'days overdue' : memory.countdownUnit,
                              style: context.type.item.copyWith(color: fgSoft, fontWeight: FontWeight.w500),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: VIcon(memory.dateGlyph, size: 22, color: onHero),
                ),
              ],
            ),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                backgroundColor: Colors.white.withValues(alpha: .16),
                color: onHero,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              memory.dateCaption(DateFormat('EEEE, d MMMM yyyy').format),
              style: context.type.body.copyWith(color: fg),
            ),
            if (memory.renewalNote case final note?) ...[
              const SizedBox(height: 4),
              Text(
                [if (renewing) '${memory.renewalExpiry(DateFormat('d MMMM yyyy').format)}.', note].join(' '),
                style: context.type.caption.copyWith(color: fgSoft),
              ),
            ],
            if (memory.isRecurring) ...[
              const SizedBox(height: 2),
              Text(
                ['Repeats ${memory.recurrence.label.toLowerCase()}', ?memory.milestone].join('  ·  '),
                style: context.type.caption.copyWith(color: fgSoft),
              ),
            ],
            if (onRenew != null) ...[
              const SizedBox(height: 18),
              // Light pill on the dark hero glass, in both themes.
              Pressable(
                onTap: onRenew,
                semanticLabel: 'Renewed it',
                child: Container(
                  height: 50,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: actNow ? Colors.white : Colors.white.withValues(alpha: .16),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: Colors.white.withValues(alpha: .4)),
                  ),
                  alignment: Alignment.center,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      VIcon(G.repeat, size: 19, color: actNow ? const Color(0xFF1F8A5B) : fg),
                      const SizedBox(width: 9),
                      Text(
                        'Renewed it',
                        style: context.type.button.copyWith(color: actNow ? const Color(0xFF151419) : fg),
                      ),
                    ],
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

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.entry, required this.hidden, required this.onReveal, required this.onCopy});

  final MetaEntry entry;
  final bool hidden;
  final VoidCallback onReveal;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final value = entry.value.isEmpty ? 'Not set' : entry.value;
    return Pressable(
      onTap: hidden ? onReveal : onCopy,
      scale: .99,
      highlight: true,
      semanticLabel: hidden ? '${entry.key}, hidden. Tap to show' : '${entry.key}, ${entry.value}. Tap to copy',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.key, style: context.type.caption),
                  const SizedBox(height: 4),
                  MaskedValue(value: value, hidden: hidden, style: context.type.mono(19)),
                ],
              ),
            ),
            if (!hidden && onCopy != null) VIcon(G.copy, size: 18, color: c.inkFaint),
          ],
        ),
      ),
    );
  }
}

class _Reminders extends ConsumerWidget {
  const _Reminders({required this.memoryId});

  final String memoryId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vc;
    final reminders = ref.watch(remindersProvider(memoryId));
    final items = reminders.value ?? const <Reminder>[];
    if (!reminders.hasValue) {
      return Text('Checking…', style: context.type.caption);
    }
    if (items.isEmpty) {
      return VCard(
        child: Text('No upcoming reminders. The date may be too close or already past.', style: context.type.bodySoft),
      );
    }
    return VCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const Hairline(indent: 52),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 13, 18, 13),
              child: Row(
                children: [
                  VIcon(G.bell, size: 18, color: c.inkSoft),
                  const SizedBox(width: 16),
                  // One line where it fits; the lead time drops below when
                  // large text needs the width.
                  Expanded(
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 12,
                      children: [
                        Text(DateFormat('EEE d MMM yyyy').format(items[i].scheduledFor), style: context.type.body),
                        Text(switch (items[i].offsetDays) {
                          -1 => '1 day after',
                          final d when d < 0 => '${-d} days after',
                          final d => offsetLabel(d).toLowerCase(),
                        }, style: context.type.mono(12.5, c.inkSoft)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
