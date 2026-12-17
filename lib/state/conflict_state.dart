import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../data/conflict_store.dart';
import '../models/memory.dart';
import '../services/account_service.dart';
import '../services/item_sync.dart';
import 'vault_state.dart';

/// Conflict copies on this phone, by item id. Empty while accounts are off:
/// only sync makes them.
final conflictsProvider = FutureProvider<Map<String, ConflictMark>>((ref) async {
  ref.watch(vaultProvider);
  if (!AccountService.enabled) return const {};
  return const ConflictStore().all();
});

/// Ways out of a conflict. Each one is an ordinary edit or delete, so it
/// reaches the other phones the usual way and they settle on the same result.
class ConflictActions {
  const ConflictActions(this.ref);
  final WidgetRef ref;

  // Each action reads the notifier once, before any await: the page (and its
  // ref) may be gone by the time the first write finishes.

  /// Keeps both as separate items: the copy is saved again without its mark.
  /// The mark is cleared only after the save, so a failed save leaves the
  /// conflict in place to try again.
  Future<void> keepBoth(Memory copy) => ref.read(vaultProvider.notifier).save(copy, clearConflict: true);

  /// Keeps the original's version and deletes the copy.
  Future<void> keepOriginal(Memory copy) => ref.read(vaultProvider.notifier).delete(copy);

  /// Keeps the copy's version under the original's id (so its reminders and
  /// photos stay put) and deletes the copy.
  Future<void> keepCopy(Memory copy, Memory original) async {
    final vault = ref.read(vaultProvider.notifier);
    await vault.save(withContentOf(original, copy));
    await vault.delete(copy);
  }
}

/// [target]'s id, photos and creation time with [source]'s content. Detail
/// rows get new ids: the source's rows still belong to it until it's purged.
Memory withContentOf(Memory target, Memory source, {String Function()? newId}) {
  final id = newId ?? const Uuid().v4;
  return Memory(
    id: target.id,
    title: source.title,
    rawContent: source.rawContent,
    category: source.category,
    isSensitive: source.isSensitive,
    expiryDate: source.expiryDate,
    recurrence: source.recurrence,
    reminderOffsets: source.reminderOffsets,
    reminderMinutes: source.reminderMinutes,
    remind: source.remind,
    isArchived: source.isArchived,
    createdAt: target.createdAt,
    updatedAt: source.updatedAt,
    metadata: [for (final e in source.metadata) MetaEntry(id: id(), key: e.key, value: e.value)],
    attachments: target.attachments,
    tags: source.tags,
  );
}
