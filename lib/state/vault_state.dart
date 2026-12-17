import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/memory_repository.dart';
import '../data/vault_database.dart';
import '../models/memory.dart';
import '../services/analytics.dart';
import '../services/attachment_store.dart';
import '../services/auth_service.dart';
import '../services/backup_reminder.dart';
import '../services/backup_service.dart';
import '../services/calendar_service.dart';
import '../services/item_sync.dart' show ConflictMark;
import '../services/notification_service.dart';
import '../services/settings.dart';
import 'account_state.dart';
import 'sync_state.dart';

const repository = MemoryRepository();

final vaultProvider = AsyncNotifierProvider<VaultNotifier, List<Memory>>(VaultNotifier.new);

class VaultNotifier extends AsyncNotifier<List<Memory>> {
  @override
  Future<List<Memory>> build() async {
    final items = await repository.loadAll();
    // Repeating dates roll forward, so refresh the OS queue on every launch,
    // and again whenever the reminder defaults change.
    ref.listen(settingsProvider.select((s) => s.reminders), (_, _) => reschedule());
    // A backup, or a new nudge interval, moves the next backup nudge.
    ref.listen(settingsProvider.select((s) => (s.lastBackup, s.backupEveryDays)), (_, _) => reschedule());
    ref.onDispose(() {
      for (final t in _pendingDeletes.values) {
        t.cancel();
      }
    });
    _schedule(items);
    return items;
  }

  List<Memory> get _items => state.value ?? const [];

  Future<void> _tail = Future.value();

  /// Runs writes one at a time, so sync's check that an item is unchanged
  /// and its write of the synced copy can't have an edit here land between
  /// them.
  Future<T> _serial<T>(Future<T> Function() body) {
    final run = _tail.then((_) => body());
    _tail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  /// An edit time for a save: now, but always at least a second after the
  /// item's last one, since the database keeps whole seconds. Sync tells an
  /// edit made while it ran by its edit time, so two saves must never share one.
  static DateTime _editTime(DateTime? previous) {
    final now = DateTime.now();
    if (previous == null) return now;
    final last = previous.millisecondsSinceEpoch ~/ 1000;
    return now.millisecondsSinceEpoch ~/ 1000 > last ? now : DateTime.fromMillisecondsSinceEpoch((last + 1) * 1000);
  }

  /// The item as stored now, archived or in its undo window included.
  Future<Memory?> _stored(String id) async =>
      _items.where((m) => m.id == id).firstOrNull ??
      _pendingMemories[id] ??
      (await snapshot()).where((m) => m.id == id).firstOrNull;

  /// Completes once the OS reminder queue matches the latest vault state.
  Future<void> pendingReschedule = Future.value();

  void _schedule(List<Memory> items) {
    final settings = ref.read(settingsProvider);
    final nudge = nextBackupNudge(
      items: items,
      lastBackup: settings.lastBackup,
      everyDays: settings.backupEveryDays,
      minutes: settings.reminderMinutes,
      now: DateTime.now(),
    );
    // Reminders are derived data; a failure here must never block saving.
    pendingReschedule = NotificationService.rescheduleAll(
      items,
      repository,
      settings.reminders,
      backup: nudge == null ? null : BackupNudge(nudge, firstTime: settings.lastBackup == null, memories: items.length),
    ).catchError((Object e) => debugPrint('reschedule failed: $e'));
    if (settings.calendarSync) {
      unawaited(syncCalendar(items).then<void>((_) {}, onError: (Object e) => debugPrint('calendar sync failed: $e')));
    }
  }

  /// Mirrors dated items into Vaulty's calendar. Returns how many it holds.
  /// Takes [items] when called before they're in [state] (on load, on reload).
  Future<int> syncCalendar([List<Memory>? items]) async {
    final list = items ?? _items;
    final settings = ref.read(settingsProvider);
    final id = await CalendarService.sync(list, calendarId: settings.calendarId);
    if (id != settings.calendarId) {
      await ref.read(settingsProvider.notifier).change((s) => s.copyWith(calendarId: id));
    }
    return calendarEntriesFor(list).length;
  }

  /// Turns calendar sync off and deletes Vaulty's calendar with it.
  Future<void> stopCalendarSync() async {
    final id = ref.read(settingsProvider).calendarId;
    await ref.read(settingsProvider.notifier).change((s) => s.copyWith(calendarSync: false, calendarId: ''));
    await CalendarService.removeCalendar(id);
  }

  /// Re-plans every reminder (e.g. after the default time changes).
  void reschedule() => _schedule(_items);

  Future<void> _reload() async {
    final items = await repository.loadAll();
    _schedule(items);
    // archivedProvider watches this provider, so it reloads on its own;
    // invalidating it from here would be a dependency loop (debug builds
    // throw, which would skip the sync below).
    state = AsyncData(items);
    // Sends the change to the encrypted backup a moment later; does nothing
    // while accounts are off or nobody is signed in.
    ref.read(itemSyncProvider.notifier).soon();
  }

  /// Copies from the encrypted backup, saved as they are: their own edit
  /// times, and the photos sync settled on for each (this phone's files, plus
  /// placeholders for photos still to download). Photo files no longer named
  /// are removed. [removed] were deleted on another phone. [marks] sets or
  /// clears conflict marks.
  ///
  /// [seen] is each item's edit time when sync read it (null: not here). An
  /// item edited or deleted here since, or waiting out its undo window, is
  /// skipped, so an edit made while sync ran is never overwritten; the
  /// skipped ids are returned. Edits here wait while this runs.
  Future<Set<String>> applySynced({
    required List<Memory> changed,
    required List<String> removed,
    Map<String, ConflictMark?> marks = const {},
    Map<String, DateTime?> seen = const {},
  }) => _serial(() async {
    final existing = {for (final m in await snapshot()) m.id: m};
    final skipped = <String>{
      for (final id in seen.keys)
        if (_pendingDeletes.containsKey(id) ||
            existing[id]?.updatedAt.millisecondsSinceEpoch != seen[id]?.millisecondsSinceEpoch)
          id,
    };
    // With the photos sync settled on for each, not this phone's old list.
    final saves = [
      for (final incoming in changed)
        if (!skipped.contains(incoming.id)) incoming,
    ];
    final deletes = [
      for (final id in removed)
        if (!skipped.contains(id)) id,
    ];
    // One transaction: a conflict copy is saved with the server version that
    // replaces its original, never after it.
    await repository.applySynced(
      saves: saves,
      deletes: deletes,
      marks: {
        for (final e in marks.entries)
          if (!skipped.contains(e.key)) e.key: e.value,
      },
    );
    // Photo files the synced copies no longer name.
    for (final incoming in saves) {
      final kept = incoming.attachments.map((a) => a.id).toSet();
      for (final a in existing[incoming.id]?.attachments ?? const <Attachment>[]) {
        if (!kept.contains(a.id)) await AttachmentStore.remove(a);
      }
    }
    for (final id in deletes) {
      _pendingDeletes.remove(id)?.cancel();
      _pendingMemories.remove(id);
      for (final a in existing[id]?.attachments ?? const <Attachment>[]) {
        await AttachmentStore.remove(a);
      }
    }
    // conflictsProvider watches this provider, so the reload below picks up
    // the marks just written.
    await _reload();
    return skipped;
  });

  /// A delete is still in its undo window: sync waits for it.
  bool get deletesPending => _pendingDeletes.isNotEmpty;

  /// A photo another phone added has been downloaded into [file]. A vault
  /// write like any other, so it waits its turn.
  Future<void> photoArrived(String memoryId, Attachment file) => _serial(() async {
    if (!await repository.setAttachmentPath(memoryId, file.id, file.filePath)) {
      // The item lost that photo meanwhile.
      await AttachmentStore.remove(file);
      return;
    }
    await _reload();
  });

  /// What sync sees of this phone: the vault, with items still in their undo
  /// window counted as here and unchanged, so a delete never reaches the
  /// other phones before it can no longer be undone.
  Future<List<Memory>> syncSnapshot() => _serial(() async {
    final items = await snapshot();
    final here = {for (final m in items) m.id};
    return [...items, ..._pendingMemories.values.where((m) => !here.contains(m.id))];
  });

  /// [clearConflict] also drops the item's conflict mark, once it's saved.
  Future<void> save(Memory memory, {bool clearConflict = false}) => _serial(() async {
    _writable();
    final previous = await _stored(memory.id);
    await repository.save(
      memory.copyWith(updatedAt: _editTime(previous?.updatedAt ?? memory.updatedAt)),
      clearConflict: clearConflict,
    );
    if (previous != null) {
      final kept = memory.attachments.map((a) => a.id).toSet();
      for (final a in previous.attachments.where((a) => !kept.contains(a.id))) {
        await AttachmentStore.remove(a);
      }
    }
    await _reload();
  });

  /// Saves several new memories at once (a calendar import), re-planning
  /// reminders once rather than after each.
  Future<void> saveAll(List<Memory> memories) => _serial(() async {
    _writable();
    final now = DateTime.now();
    for (final m in memories) {
      await repository.save(m.copyWith(updatedAt: now));
    }
    await _reload();
  });

  Future<void> setArchived(String id, bool archived) => _serial(() async {
    _writable();
    await repository.setArchived(id, archived, at: _editTime((await _stored(id))?.updatedAt));
    Analytics.track(UsageEvent.itemArchived(archived: archived));
    await _reload();
  });

  /// Sets a new date on a one-off item ("Renewed it!").
  Future<void> renew(Memory memory, DateTime newDate) async {
    await save(memory.copyWith(expiryDate: DateTime(newDate.year, newDate.month, newDate.day)));
    Analytics.track(UsageEvent.itemRenewed());
  }

  /// Refuses a change while the vault is open read-only (signed out and
  /// offline). The screens say so before it gets here.
  void _writable() {
    if (ref.read(readOnlyProvider)) throw const ReadOnlyVault();
  }

  final _pendingDeletes = <String, Timer>{};

  /// The items behind [_pendingDeletes], as they were when deleted.
  final _pendingMemories = <String, Memory>{};

  /// Deletes with an undo window: the memory disappears now, but is only
  /// removed for good (with its photos) once [VaultDatabase.undoWindow] passes.
  /// If the app is closed first, the purge on next open finishes the job.
  Future<void> delete(Memory memory) => _serial(() async {
    _writable();
    await repository.softDelete(memory.id);
    _pendingDeletes.remove(memory.id)?.cancel();
    _pendingDeletes[memory.id] = Timer(VaultDatabase.undoWindow, () => _finishDelete(memory));
    _pendingMemories[memory.id] = memory;
    Analytics.track(UsageEvent.itemDeleted());
    await _reload();
  });

  Future<void> undoDelete(String id) => _serial(() async {
    _pendingDeletes.remove(id)?.cancel();
    _pendingMemories.remove(id);
    await repository.undoDelete(id);
    Analytics.track(UsageEvent.deleteUndone());
    await _reload();
  });

  Future<void> _finishDelete(Memory memory) => _serial(() async {
    _pendingDeletes.remove(memory.id);
    _pendingMemories.remove(memory.id);
    try {
      await repository.finishDelete(memory.id);
      for (final a in memory.attachments) {
        await AttachmentStore.remove(a);
      }
    } catch (e) {
      debugPrint('finishing delete failed (will retry on next open): $e');
    }
    // Sync held the delete back during its undo window. A manual backup in
    // that window cancels the pass the delete scheduled, so ask for one now
    // or the delete waits for the next unrelated change.
    if (ref.mounted) ref.read(itemSyncProvider.notifier).soon();
  });

  /// Renames or re-emojis a person/tag; renaming onto an existing name merges.
  Future<String> updateTag(Tag tag) async {
    _writable();
    final survivor = await repository.updateTag(tag);
    Analytics.track(UsageEvent.personRenamed());
    await _reload();
    return survivor;
  }

  Future<void> deleteTag(String tagId) async {
    _writable();
    await repository.deleteTag(tagId);
    Analytics.track(UsageEvent.personRemoved());
    await _reload();
  }

  /// Everything in the vault, archived items included, for backups.
  Future<List<Memory>> snapshot() async => [...await repository.loadAll(), ...await repository.loadAll(archived: true)];

  /// Merges a decrypted backup. For ids that already exist, the copy that
  /// was edited most recently wins, so an old backup never clobbers new edits.
  Future<RestoreSummary> restore(BackupContents backup) => _serial(() async {
    _writable();
    final existing = {for (final m in await snapshot()) m.id: m};
    var added = 0, updated = 0, skipped = 0;
    for (final incoming in backup.memories) {
      final current = existing[incoming.id];
      if (current != null && !incoming.updatedAt.isAfter(current.updatedAt)) {
        skipped++;
        continue;
      }
      final attachments = <Attachment>[];
      for (final a in incoming.attachments) {
        final bytes = backup.photos[a.id];
        if (bytes != null) attachments.add(await AttachmentStore.importBytes(bytes, mimeType: a.mimeType));
      }
      await repository.save(incoming.copyWith(attachments: attachments));
      if (current != null) {
        for (final a in current.attachments) {
          await AttachmentStore.remove(a);
        }
        updated++;
      } else {
        added++;
      }
    }
    await _reload();
    Analytics.track(UsageEvent.backupRestored(restored: added + updated));
    return RestoreSummary(added: added, updated: updated, skipped: skipped);
  });

  /// Erases the vault from this phone. [signedOut]: the account keeps it, so
  /// this isn't counted as erasing it.
  Future<void> nuke({bool signedOut = false}) async {
    for (final t in _pendingDeletes.values) {
      t.cancel();
    }
    _pendingDeletes.clear();
    _pendingMemories.clear();
    await NotificationService.cancelAll().catchError((Object e) => debugPrint('cancelling reminders failed: $e'));
    // Vaulty's calendar holds item titles, so it goes too.
    if (ref.read(settingsProvider).calendarSync) {
      await stopCalendarSync().catchError((Object e) => debugPrint('calendar removal failed: $e'));
    }
    await AttachmentStore.wipe();
    await VaultDatabase.destroy();
    if (!signedOut) Analytics.track(UsageEvent.vaultErased());
    state = const AsyncData([]);
  }
}

/// A change asked for while the vault is open read-only.
class ReadOnlyVault implements Exception {
  const ReadOnlyVault();

  @override
  String toString() => 'The vault is open read-only until you sign in';
}

class RestoreSummary {
  const RestoreSummary({required this.added, required this.updated, required this.skipped});

  final int added;
  final int updated;
  final int skipped;
}

final remindersProvider = FutureProvider.family<List<Reminder>, String>((ref, memoryId) async {
  ref.watch(vaultProvider);
  await ref.read(vaultProvider.notifier).pendingReschedule;
  return repository.remindersFor(memoryId);
});

/// Every person and tag, most used first.
final tagsProvider = FutureProvider<List<Tag>>((ref) async {
  ref.watch(vaultProvider);
  return repository.loadTags();
});

final peopleProvider = Provider<List<Tag>>(
  (ref) => (ref.watch(tagsProvider).value ?? const <Tag>[]).where((t) => t.isPerson).toList(),
);

final archivedProvider = FutureProvider<List<Memory>>((ref) async {
  ref.watch(vaultProvider);
  return repository.loadAll(archived: true);
});

/// Items with an expiry date, most urgent first.
final radarProvider = Provider<List<Memory>>((ref) {
  final items = ref.watch(vaultProvider).value ?? const <Memory>[];
  return items.where((m) => m.hasExpiry).toList()..sort((a, b) => a.nextDate!.compareTo(b.nextDate!));
});

/// How many days ahead the home screen shows a document (passport, licence,
/// insurance): early enough to sort out a renewal.
const homeDocumentDays = 150;

/// How many days ahead the home screen shows everything else (subscriptions,
/// birthdays, other dates). Further out, they stay on the Radar only.
const homeOtherDays = 60;

/// Whether [m] is close enough to show on the home screen. Overdue items
/// always are.
bool showsOnHome(Memory m) {
  final days = m.daysLeft;
  if (days == null) return false;
  return days <= (m.category == MemoryCategory.expiryDoc ? homeDocumentDays : homeOtherDays);
}

/// The Radar's items that are close enough for the home screen, most urgent
/// first. The Radar itself keeps everything.
final comingUpProvider = Provider<List<Memory>>((ref) => ref.watch(radarProvider).where(showsOnHome).toList());

final memoryByIdProvider = Provider.family<Memory?, String>((ref, id) {
  final items = ref.watch(vaultProvider).value ?? const <Memory>[];
  return items.where((m) => m.id == id).firstOrNull;
});

/// Whether the vault UI is currently unlocked.
final unlockedProvider = NotifierProvider<UnlockNotifier, bool>(UnlockNotifier.new);

/// Face ID or Touch ID, for iOS labels. Refreshed whenever the app resumes,
/// in case it was set up in Settings meanwhile.
final biometricProvider = FutureProvider<Biometric>((ref) => AuthService.biometric());

class UnlockNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}
