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

  VaultNotifier get _vault => ref.read(vaultProvider.notifier);

  /// Keeps both as separate items: the copy loses its mark.
  Future<void> keepBoth(Memory copy) async {
    await const ConflictStore().setAll({copy.id: null});
    await _vault.save(copy);
  }

  /// Keeps the original's version and deletes the copy.
  Future<void> keepOriginal(Memory copy) => _vault.delete(copy);

  /// Keeps the copy's version under the original's id (so its reminders and
  /// photos stay put) and deletes the copy.
  Future<void> keepCopy(Memory copy, Memory original) async {
    await _vault.save(withContentOf(original, copy));
    await _vault.delete(copy);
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
