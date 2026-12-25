import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../data/memory_repository.dart';
import '../data/vault_database.dart';
import '../models/memory.dart';
import '../models/people_groups.dart';
import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/attachment_store.dart';
import '../services/auth_service.dart';
import '../services/calendar_service.dart';
import '../services/draft_store.dart';
import '../services/item_sync.dart' show ConflictMark;
import '../services/notification_service.dart';
import '../services/settings.dart';
import '../services/share_inbox.dart';
import '../services/vault_keys.dart';
import '../services/vault_setup.dart';
import 'account_state.dart';
import 'sync_state.dart';
import 'today_state.dart';

const repository = MemoryRepository();

String _newTagId() => const Uuid().v4();

final vaultProvider = AsyncNotifierProvider<VaultNotifier, List<Memory>>(VaultNotifier.new);

class VaultNotifier extends AsyncNotifier<List<Memory>> {
  @override
  Future<List<Memory>> build() async {
    final all = await repository.loadAll();
    _profiles = all.where((m) => m.isProfile).toList();
    final items = _listed(all);
    // Repeating dates roll forward, so refresh the OS queue on every launch,
    // and again whenever the reminder defaults change.
    ref.listen(settingsProvider.select((s) => s.reminders), (_, _) => reschedule());
    ref.onDispose(() {
      for (final t in _pendingDeletes.values) {
        t.cancel();
      }
    });
    _schedule(items);
    unawaited(_clearLeftCalendar().catchError((Object e) => debugPrint('clearing an old calendar failed: $e')));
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

  /// Whether the item was saved, even if it was deleted a moment ago.
  Future<bool> has(String id) async => await _stored(id) != null;

  /// Deletes files that were added to an item but not saved with it. What's in
  /// the database decides, as a save can fail after the item was written.
  Future<void> dropFiles(List<Attachment> files) => _serial(() async {
    final items = [...await snapshot(), ..._pendingMemories.values];
    final used = {for (final m in items) ...m.attachments.map((a) => a.id)};
    for (final a in files.where((a) => !used.contains(a.id))) {
      try {
        await AttachmentStore.remove(a);
      } on Object catch (e) {
        debugPrint('file not deleted: $e');
      }
    }
  });

  /// Completes once the OS reminder queue matches the latest vault state.
  Future<void> pendingReschedule = Future.value();

  void _schedule(List<Memory> items) {
    final settings = ref.read(settingsProvider);
    // Reminders are derived data; a failure here must never block saving.
    pendingReschedule = NotificationService.rescheduleAll(
      items,
      repository,
      settings.reminders,
    ).catchError((Object e) => debugPrint('reschedule failed: $e'));
    if (settings.calendarSync) {
      unawaited(syncCalendar(items).then<void>((_) {}, onError: (Object e) => debugPrint('calendar sync failed: $e')));
    }
  }

  Future<void> _calendarTail = Future.value();

  /// Runs calendar work one at a time, so each run sees the calendar the one
  /// before it made, and none makes a second (#79).
  Future<T> _calendarSerial<T>(Future<T> Function() body) {
    final run = _calendarTail.then((_) => body());
    _calendarTail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  /// Mirrors dated items into Vaulty's calendar. Returns how many it holds,
  /// or null when sync was turned off before its turn came.
  /// Takes [items] when called before they're in [state] (on load, on reload).
  Future<int?> syncCalendar([List<Memory>? items]) => _calendarSerial(() async {
    final settings = ref.read(settingsProvider);
    if (!settings.calendarSync) return null;
    final list = items ?? _items;
    final id = await CalendarService.sync(list, calendarId: settings.calendarId);
    if (id != settings.calendarId) {
      await ref.read(settingsProvider.notifier).change((s) => s.copyWith(calendarId: id));
    }
    return calendarEntriesFor(list).length;
  });

  /// Turns calendar sync off and deletes Vaulty's calendar with it, once a
  /// sync that's already writing to it is done. Returns whether it's gone:
  /// without calendar access it stays until [_clearLeftCalendar].
  Future<bool> stopCalendarSync() async {
    await ref.read(settingsProvider.notifier).change((s) => s.copyWith(calendarSync: false));
    return _calendarSerial(_removeCalendar);
  }

  /// Deletes a calendar that couldn't be when sync was turned off, once
  /// Vaulty may use the phone's calendars again.
  Future<void> _clearLeftCalendar() => _calendarSerial(() async {
    if (ref.read(settingsProvider).calendarSync) return;
    if (await CalendarService.leftBehind() && await CalendarService.hasAccess()) await _removeCalendar();
  });

  Future<bool> _removeCalendar() async {
    await CalendarService.removeCalendar(ref.read(settingsProvider).calendarId);
    await ref.read(settingsProvider.notifier).change((s) => s.copyWith(calendarId: ''));
    return !await CalendarService.leftBehind();
  }

  /// Re-plans every reminder (e.g. after the default time changes, or one was
  /// put off from its button). The vault itself stays as it is, so an item's
  /// page has to be told to read its reminders again (#133).
  void reschedule() {
    _schedule(_items);
    ref.invalidate(remindersProvider);
  }

  /// What the vault lists: everything but people's profiles and groups, which
  /// only [profilesProvider] and [groupsProvider] show. Sync sees them
  /// ([snapshot]).
  static List<Memory> _listed(List<Memory> all) => all.where((m) => !m.isProfile).toList();

  /// The hidden items as of the last load: people's profiles, and the groups'
  /// own items (people_groups.dart). [profilesProvider] and [groupsProvider]
  /// read them.
  List<Memory> get profiles => _profiles;
  List<Memory> _profiles = const [];

  Future<void> _reload() async {
    final all = await repository.loadAll();
    _profiles = all.where((m) => m.isProfile).toList();
    final items = _listed(all);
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

  /// The photo cache took [file] off this phone: its item points at no file
  /// until it's opened again. False when the item lost the photo meanwhile.
  Future<bool> photoLeft(Attachment file) => _serial(() async {
    final left = await repository.detachAttachment(file.id, file.filePath);
    if (left) await _reload();
    return left;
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
    // Whether a photo's file is on this phone is the database's to say, not
    // the copy an editor opened: the cache may have taken it off, or brought
    // it back, while the editor was open.
    final stored = {for (final a in previous?.attachments ?? const <Attachment>[]) a.id: a};
    await repository.save(
      memory.copyWith(
        updatedAt: _editTime(previous?.updatedAt ?? memory.updatedAt),
        attachments: [for (final a in memory.attachments) stored[a.id] ?? a],
      ),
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
  /// [fromReminder]: started from a reminder's button.
  Future<void> renew(Memory memory, DateTime newDate, {bool fromReminder = false}) async {
    await save(memory.copyWith(expiryDate: DateTime(newDate.year, newDate.month, newDate.day)));
    Analytics.track(UsageEvent.itemRenewed(fromReminder: fromReminder));
  }

  /// Refuses a change while the vault is open read-only (signed out and
  /// offline, or on a phone not approved yet). The screens say so before it
  /// gets here.
  void _writable() {
    if (ref.read(readOnlyProvider)) throw ReadOnlyVault(signedIn: ref.read(accountProvider).value != null);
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
    // Sync held the delete back during its undo window. A manual sync in
    // that window cancels the pass the delete scheduled, so ask for one now
    // or the delete waits for the next unrelated change.
    if (ref.mounted) ref.read(itemSyncProvider.notifier).soon();
  });

  /// Renames or re-emojis a person/tag; renaming onto an existing name merges.
  /// When both people in a merge had a profile, the one with a photo (the
  /// newer if both have one) stays and the other goes.
  /// [confirmed] and [mergeInto]: see [MemoryRepository.updateTag].
  Future<String> updateTag(Tag tag, {bool confirmed = false, String? mergeInto}) => _serial(() async {
    _writable();
    final survivor = await repository.updateTag(tag, confirmed: confirmed, mergeInto: mergeInto);
    if (survivor != tag.id) await _dropExtraProfiles(survivor);
    Analytics.track(UsageEvent.personRenamed());
    await _reload();
    return survivor;
  });

  /// Removes a person or tag from every memory. A person's profile and its
  /// photo go with them, here and, through sync, on the other phones.
  Future<void> deleteTag(String tagId) => _serial(() async {
    _writable();
    for (final p in profilesOf(await repository.loadAll(), tagId)) {
      await _deleteProfile(p);
    }
    await repository.deleteTag(tagId);
    Analytics.track(UsageEvent.personRemoved());
    await _reload();
  });

  /// Adds someone from the People row, with a photo if one was picked. A
  /// profile item holds them (and the photo) so they're in the vault, and on
  /// the other phones, before any memory mentions them. Someone already there
  /// by that name just gets the photo. [groups] (group ids) are the groups
  /// they're put in, on top of any they're in already. Returns the person.
  Future<Tag> addPerson(String name, {Attachment? photo, Set<String> groups = const {}}) => _serial(() async {
    _writable();
    final clean = name.trim();
    final known = await repository.loadTags();
    final draft = Tag(id: _newTagId(), name: clean, kind: TagKind.person);
    final person = known.where((t) => t.sameAs(draft)).firstOrNull ?? draft;
    await _writeProfile(person, photo: photo, keepPhoto: photo == null, addGroups: groups);
    Analytics.track(UsageEvent.personAdded(withPhoto: photo != null));
    if (groups.isNotEmpty) Analytics.track(UsageEvent.personGroupsChanged(groups: groups.length));
    await _reload();
    return person;
  });

  /// Sets or (with null) removes a person's photo.
  Future<void> setPersonPhoto(Tag person, Attachment? photo) => _serial(() async {
    _writable();
    await _writeProfile(person, photo: photo, keepPhoto: false);
    Analytics.track(UsageEvent.personPhotoChanged(removed: photo == null));
    await _reload();
  });

  /// Saves [person]'s one profile: the one [profileFor] picks, or a new one.
  /// Any other profile of theirs (two phones may each have made one) goes,
  /// and the groups it named move to the one that stays.
  /// [keepPhoto] leaves the photo as it is when [photo] is null. [groups]
  /// replaces the groups they're in; otherwise [addGroups] adds to them.
  Future<void> _writeProfile(
    Tag person, {
    Attachment? photo,
    required bool keepPhoto,
    Set<String>? groups,
    Set<String> addGroups = const {},
  }) async {
    final all = profilesOf(await repository.loadAll(), person.id);
    final current = profileFor(all);
    final now = DateTime.now();
    final attachments = photo != null
        ? [photo]
        : (keepPhoto ? current?.attachments ?? const <Attachment>[] : const <Attachment>[]);
    final memberships = groups ?? {for (final p in all) ...membershipsOf(p), ...addGroups};
    final base = current == null
        ? Memory(
            id: _newTagId(),
            title: person.name,
            isProfile: true,
            createdAt: now,
            updatedAt: now,
            tags: [person],
            attachments: attachments,
          )
        : current.copyWith(attachments: attachments, updatedAt: _editTime(current.updatedAt));
    final profile = withMemberships(base, memberships, _newTagId);
    await repository.save(profile);
    if (current != null) {
      final kept = attachments.map((a) => a.id).toSet();
      for (final a in current.attachments.where((a) => !kept.contains(a.id))) {
        await AttachmentStore.remove(a);
      }
    }
    for (final extra in all.where((p) => p.id != profile.id)) {
      await _deleteProfile(extra);
    }
  }

  /// Keeps one profile for [personId] (after a merge), with every group the
  /// others named, so merging two people never drops a group.
  Future<void> _dropExtraProfiles(String personId) async {
    final all = profilesOf(await repository.loadAll(), personId);
    final keep = profileFor(all);
    if (keep == null) return;
    final extras = all.where((p) => p.id != keep.id).toList();
    if (extras.isEmpty) return;
    final mine = membershipsOf(keep);
    final merged = {...mine, for (final p in extras) ...membershipsOf(p)};
    if (merged.length != mine.toSet().length) {
      await repository.save(withMemberships(keep, merged, _newTagId).copyWith(updatedAt: _editTime(keep.updatedAt)));
    }
    for (final extra in extras) {
      await _deleteProfile(extra);
    }
  }

  // --------------------------------------------------------------- groups --

  /// Makes a group called [name], or returns the one already called that (any
  /// case). [suggested]: picked from [suggestedGroups], for usage data.
  Future<PeopleGroup> addGroup(String name, {bool suggested = false}) => _serial(() async {
    _writable();
    final clean = cleanGroupName(name);
    if (clean.isEmpty) throw ArgumentError.value(name, 'name', 'A group needs a name');
    final hidden = await _hidden();
    final existing = groupsFrom(hidden).where((g) => g.name.toLowerCase() == clean.toLowerCase());
    if (existing.isNotEmpty) return existing.first;
    // Groups read in the order they were made, and the database keeps whole
    // seconds, so a new one is always at least a second after the last.
    final groupTimes = [
      for (final m in hidden)
        if (isGroupItem(m)) m.createdAt,
    ];
    final made = _editTime(groupTimes.isEmpty ? null : groupTimes.reduce((a, b) => a.isAfter(b) ? a : b));
    final item = Memory(
      id: _newTagId(),
      title: clean,
      category: MemoryCategory.other,
      isProfile: true,
      createdAt: made,
      updatedAt: made,
      metadata: [MetaEntry(id: _newTagId(), key: groupMarkKey, value: '1')],
    );
    await repository.save(item);
    Analytics.track(UsageEvent.groupAdded(suggested: suggested));
    await _reload();
    return PeopleGroup(id: item.id, name: clean, itemIds: {item.id});
  });

  /// Renames [group]. A name another group already has merges the two:
  /// everyone in either is then in the one group. Returns the group as it
  /// now reads.
  Future<PeopleGroup> renameGroup(PeopleGroup group, String name) => _serial(() async {
    _writable();
    var clean = cleanGroupName(name);
    if (clean.isEmpty) throw ArgumentError.value(name, 'name', 'A group needs a name');
    final hidden = await _hidden();
    // Onto another group's name: take its spelling, so the two read as one.
    final other = groupsFrom(hidden).where((g) => g.id != group.id && g.name.toLowerCase() == clean.toLowerCase());
    if (other.isNotEmpty) clean = other.first.name;
    for (final m in hidden) {
      if (!group.itemIds.contains(m.id) || m.title == clean) continue;
      await repository.save(m.copyWith(title: clean, updatedAt: _editTime(m.updatedAt)));
    }
    Analytics.track(UsageEvent.groupRenamed());
    await _reload();
    final now = groupsFrom(_profiles);
    return now.firstWhere((g) => g.itemIds.containsAll(group.itemIds), orElse: () => group);
  });

  /// Deletes [group]. Its people stay, and so do their memories; they're just
  /// not in it anymore, here and, through sync, on the other phones.
  Future<void> deleteGroup(PeopleGroup group) => _serial(() async {
    _writable();
    for (final m in await _hidden()) {
      if (group.itemIds.contains(m.id)) {
        await repository.delete(m.id);
        continue;
      }
      final mine = membershipsOf(m);
      if (!mine.any(group.itemIds.contains)) continue;
      final left = mine.where((id) => !group.itemIds.contains(id));
      await repository.save(withMemberships(m, left, _newTagId).copyWith(updatedAt: _editTime(m.updatedAt)));
    }
    Analytics.track(UsageEvent.groupRemoved());
    if (ref.read(selectedGroupProvider) == group.id) ref.read(selectedGroupProvider.notifier).select(null);
    await _reload();
  });

  /// Puts [person] in exactly [groups] (group ids; empty takes them out of
  /// every group). Someone with no profile yet gets one, as when added from
  /// the People row.
  Future<void> setPersonGroups(Tag person, Set<String> groups) => _serial(() async {
    _writable();
    final hidden = await _hidden();
    final before = {for (final p in profilesOf(hidden, person.id)) ...membershipsOf(p)};
    if (before.length == groups.length && before.containsAll(groups)) return;
    await _writeProfile(person, keepPhoto: true, groups: groups);
    Analytics.track(UsageEvent.personGroupsChanged(groups: groups.length));
    await _reload();
  });

  /// The hidden items as stored now.
  Future<List<Memory>> _hidden() async => [
    for (final m in await repository.loadAll())
      if (m.isProfile) m,
  ];

  /// A profile goes at once, with no undo window: removing a person asked
  /// first, and a replaced profile is never shown. Sync passes the delete on.
  Future<void> _deleteProfile(Memory profile) async {
    await repository.delete(profile.id);
    for (final a in profile.attachments) {
      await AttachmentStore.remove(a);
    }
  }

  /// Everything in the vault, archived items included, for sync.
  Future<List<Memory>> snapshot() async => [...await repository.loadAll(), ...await repository.loadAll(archived: true)];

  /// Deletes every memory, photo, person and group: archived ones, people's
  /// profiles, groups and those still in their undo window included. Through
  /// sync they go from the other phones and the account too, since sync
  /// turns each id it knew into a deletion. The database, the sync records,
  /// the keys and the settings stay, so this phone stays signed in and
  /// approved.
  ///
  /// Returns whether the deletion has reached the account (always true in a
  /// build without accounts, where there's nothing else to reach). False
  /// means it's done here and the rest follows once sync gets through.
  ///
  /// An item another phone changed after this phone last synced comes back,
  /// as for any delete (item_sync.dart): that edit is newer than the delete.
  Future<bool> deleteAll() async {
    await _serial(() async {
      _writable();
      await _unlocked();
      // Items in their undo window go now, with the rest, and a late undo
      // finds nothing to bring back.
      for (final t in _pendingDeletes.values) {
        t.cancel();
      }
      _pendingDeletes.clear();
      _pendingMemories.clear();
      final photos = await repository.deleteEverything();
      for (final a in photos) {
        await AttachmentStore.remove(a);
      }
      await NotificationService.cancelAll().catchError((Object e) => debugPrint('cancelling reminders failed: $e'));
      // The reload clears Vaulty's calendar too, when calendar sync is on:
      // it mirrors the items, and there are none.
      await _reload();
    });
    Analytics.track(UsageEvent.vaultDeletedAll());
    return _reachedAccount();
  }

  /// Refuses to change the vault on a phone that hasn't unlocked it yet
  /// (signed in, but not approved and no recovery key): nothing here could
  /// reach the account, so it would only look done.
  Future<void> _unlocked() async {
    if (!AccountService.enabled) return;
    final uid = ref.read(accountProvider).value?.uid;
    if (uid == null) return;
    if (await VaultKeyStore.deviceKey(uid) == null) throw const AccountError(VaultSetup.lockedMessage);
  }

  /// Syncs now, and says whether nothing on this phone is left to send.
  Future<bool> _reachedAccount() async {
    if (!AccountService.enabled) return true;
    final uid = ref.read(accountProvider).value?.uid;
    if (uid == null) return true;
    final sync = ref.read(itemSyncProvider.notifier);
    try {
      await sync.now();
      if (ref.read(itemSyncProvider).error != null) return false;
      return await sync.unsynced(uid) == 0;
    } catch (e) {
      debugPrint('sync after deleting everything failed: $e');
      return false;
    }
  }

  /// Erases the vault from this phone: the database with its sync records,
  /// and every photo file. The account keeps its copy. Used when signing out
  /// and after deleting the account. Settings stay.
  Future<void> eraseThisPhone() async {
    for (final t in _pendingDeletes.values) {
      t.cancel();
    }
    _pendingDeletes.clear();
    _pendingMemories.clear();
    await NotificationService.cancelAll().catchError((Object e) => debugPrint('cancelling reminders failed: $e'));
    // Vaulty's calendar holds item titles, so it goes too, even one left from
    // before sync was turned off.
    try {
      if (ref.read(settingsProvider).calendarSync || await CalendarService.leftBehind()) await stopCalendarSync();
    } catch (e) {
      debugPrint('calendar removal failed: $e');
    }
    await AttachmentStore.wipe();
    await DraftStore.wipe();
    // Things shared to this phone but not added yet belong to whoever's leaving.
    await ShareInbox.instance.clear();
    await VaultDatabase.destroy();
    _profiles = const [];
    state = const AsyncData([]);
  }
}

/// A change asked for while the vault is open read-only.
class ReadOnlyVault implements Exception {
  const ReadOnlyVault({this.signedIn = false});

  /// Signed in, on a phone that hasn't been approved yet.
  final bool signedIn;

  /// What it takes to change things again.
  String get message => signedIn
      ? 'Your vault is read-only until this phone is approved.'
      : 'Your vault is read-only until you sign in. Connect to the internet to sign in.';

  @override
  String toString() => message;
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

/// Each person's profile (their photo) by person id. Only people with one.
final profilesProvider = Provider<Map<String, Memory>>((ref) {
  ref.watch(vaultProvider);
  final byPerson = <String, List<Memory>>{};
  for (final m in ref.read(vaultProvider.notifier).profiles) {
    for (final t in m.people) {
      (byPerson[t.id] ??= []).add(m);
    }
  }
  return {for (final e in byPerson.entries) e.key: profileFor(e.value)!};
});

/// A person's photo, once it's on this phone (a photo still on its way from
/// another phone shows too, as a placeholder).
final personPhotoProvider = Provider.family<Attachment?, String>(
  (ref, personId) => ref.watch(profilesProvider.select((p) => avatarOf(p[personId]))),
);

/// People for the People row: anyone a memory mentions, and anyone added
/// there who has a profile but nothing else yet.
final peopleRowProvider = Provider<List<Tag>>((ref) {
  final profiles = ref.watch(profilesProvider);
  return ref.watch(peopleProvider).where((p) => p.uses > 0 || profiles.containsKey(p.id)).toList();
});

/// Every group of people (Family, Work…), oldest first.
final groupsProvider = Provider<List<PeopleGroup>>((ref) {
  ref.watch(vaultProvider);
  return groupsFrom(ref.read(vaultProvider.notifier).profiles);
});

/// The group item ids each person's profiles name, by person id. Only people
/// in at least one group.
final membershipsProvider = Provider<Map<String, Set<String>>>((ref) {
  ref.watch(vaultProvider);
  final byPerson = <String, Set<String>>{};
  for (final m in ref.read(vaultProvider.notifier).profiles) {
    final mine = membershipsOf(m);
    if (mine.isEmpty) continue;
    for (final t in m.people) {
      (byPerson[t.id] ??= {}).addAll(mine);
    }
  }
  return byPerson;
});

/// The groups [personId] is in, in the groups' order.
final personGroupsProvider = Provider.family<List<PeopleGroup>, String>(
  (ref, personId) => groupsOfPerson(
    ref.watch(groupsProvider),
    ref.watch(membershipsProvider.select((m) => m[personId] ?? const <String>{})),
  ),
);

/// The group picked on the home screen's chips (its id), or null for All.
/// The Radar shows the same. It lasts until the app is closed.
final selectedGroupProvider = NotifierProvider<SelectedGroupNotifier, String?>(SelectedGroupNotifier.new);

class SelectedGroupNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void select(String? groupId) => state = groupId;
}

/// What the picked group narrows the People row, Coming up and the Radar to.
/// [group] is null for All, which shows everything.
class GroupFilter {
  const GroupFilter._(this.group, this._members);

  static const all = GroupFilter._(null, <String>{});

  final PeopleGroup? group;
  final Set<String> _members;

  bool get isAll => group == null;

  /// Whether [person] is in the group.
  bool hasPerson(Tag person) => isAll || _members.contains(person.id);

  /// Whether [m] is about someone in the group.
  bool hasMemory(Memory m) => isAll || m.people.any((p) => _members.contains(p.id));

  List<Tag> people(List<Tag> people) => isAll ? people : people.where(hasPerson).toList();

  List<Memory> memories(List<Memory> items) => isAll ? items : items.where(hasMemory).toList();
}

/// The picked group's filter. A group deleted while picked (here or on
/// another phone) reads as All.
final groupFilterProvider = Provider<GroupFilter>((ref) {
  final id = ref.watch(selectedGroupProvider);
  if (id == null) return GroupFilter.all;
  final group = ref.watch(groupsProvider).where((g) => g.id == id || g.itemIds.contains(id)).firstOrNull;
  if (group == null) return GroupFilter.all;
  final members = {
    for (final e in ref.watch(membershipsProvider).entries)
      if (group.contains(e.value)) e.key,
  };
  return GroupFilter._(group, members);
});

/// The live profiles that are tagged with person [personId].
List<Memory> profilesOf(List<Memory> all, String personId) => [
  for (final m in all)
    if (m.isProfile && m.tags.any((t) => t.id == personId)) m,
];

/// The profile that counts when a person has more than one (two phones each
/// made one before they synced): one with a photo first, then the newest.
Memory? profileFor(List<Memory> profiles) {
  if (profiles.isEmpty) return null;
  final sorted = [...profiles]
    ..sort((a, b) {
      final photo = (b.attachments.isNotEmpty ? 1 : 0) - (a.attachments.isNotEmpty ? 1 : 0);
      if (photo != 0) return photo;
      final newer = b.updatedAt.compareTo(a.updatedAt);
      // Same second on two phones: the id settles it, the same everywhere.
      return newer != 0 ? newer : a.id.compareTo(b.id);
    });
  return sorted.first;
}

/// The photo a profile shows. Normally its only one; if two phones each set
/// one at once, the merge keeps both, in an order that can differ by phone,
/// so the choice goes by id to show the same photo everywhere.
Attachment? avatarOf(Memory? profile) {
  final photos = profile?.attachments ?? const <Attachment>[];
  if (photos.length < 2) return photos.firstOrNull;
  return ([...photos]..sort((a, b) => a.id.compareTo(b.id))).first;
}

final archivedProvider = FutureProvider<List<Memory>>((ref) async {
  ref.watch(vaultProvider);
  return repository.loadAll(archived: true);
});

/// How many items the account holds once this phone has synced, which is what
/// the server counts for an invitation: archived ones and people's profiles are
/// items like any other there.
final syncedCountProvider = FutureProvider<int>((ref) async {
  ref.watch(vaultProvider);
  return (await ref.read(vaultProvider.notifier).snapshot()).length;
});

/// Items with an expiry date, most urgent first. A passport or visa takes its
/// place by when to renew it. Once that day has gone by it's the expiry again,
/// or it would sit above what's due today for months.
final radarProvider = Provider<List<Memory>>((ref) {
  // Repeating dates move on, and every countdown changes, with the day.
  ref.watch(todayProvider.select((t) => t.day));
  final items = ref.watch(vaultProvider).value ?? const <Memory>[];
  return items.where((m) => m.hasExpiry).toList()..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));
});

/// How many days ahead the home screen shows a document (passport, licence,
/// insurance): early enough to sort out a renewal.
const homeDocumentDays = 150;

/// How many days ahead the home screen shows everything else (subscriptions,
/// birthdays, other dates). Further out, they stay on the Radar only.
const homeOtherDays = 60;

/// Whether [m] is close enough to show on the home screen. Overdue items
/// always are, and so is a passport or visa that should be renewed by now.
bool showsOnHome(Memory m) {
  final days = m.dueIn;
  if (days == null) return false;
  if (m.isRenewalLate) return true;
  final document = m.category == MemoryCategory.expiryDoc || m.renewBy != null;
  return days <= (document ? homeDocumentDays : homeOtherDays);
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
