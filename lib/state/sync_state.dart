import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/sync_ledger.dart';
import '../models/memory.dart';
import '../services/account_service.dart';
import '../services/devices.dart';
import '../services/item_server.dart';
import '../services/item_sync.dart';
import '../services/vault_keys.dart';
import 'account_state.dart';
import 'vault_state.dart';

/// Where the encrypted backup of items stands on this phone.
class SyncStatus {
  const SyncStatus({this.running = false, this.lastSynced, this.error});

  final bool running;
  final DateTime? lastSynced;

  /// What went wrong last time, in words for the person; null when it worked.
  final String? error;
}

final itemSyncProvider = NotifierProvider<ItemSyncNotifier, SyncStatus>(ItemSyncNotifier.new);

/// Runs [ItemSync] for the signed-in account: after sign-in, after the vault
/// key arrives, a moment after each change, and when asked. Off unless the
/// build turns accounts on (the same switch, `ACCOUNTS`), and off for anyone
/// who isn't signed in or whose phone doesn't hold the vault key yet.
class ItemSyncNotifier extends Notifier<SyncStatus> {
  /// Where sealed items go. Tests swap in a fake.
  static ItemServer server = const FirestoreItemServer();

  /// Longer than the undo window for deletes, so an undone delete never
  /// reaches the server.
  static const delay = Duration(seconds: 10);

  Timer? _timer;
  Future<SyncResult?>? _running;

  @override
  SyncStatus build() {
    ref.onDispose(() => _timer?.cancel());
    return const SyncStatus();
  }

  /// Syncs after [delay], once, however often it's called meanwhile.
  void soon() {
    if (!AccountService.enabled || _running != null) return;
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(now()));
  }

  /// Syncs now. Null when there's nothing to sync with: accounts off, signed
  /// out, or no vault key on this phone yet.
  Future<SyncResult?> now() => _running ??= _sync().whenComplete(() => _running = null);

  Future<SyncResult?> _sync() async {
    _timer?.cancel();
    if (!AccountService.enabled) return null;
    final uid = ref.read(accountProvider).value?.uid;
    if (uid == null || await VaultKeyStore.deviceKey(uid) == null) return null;
    state = SyncStatus(running: true, lastSynced: state.lastSynced);
    try {
      // Never write under a vault key that a removal has replaced.
      if (await ref.read(accountProvider.notifier).checkIn() is! DeviceCurrent) {
        state = SyncStatus(lastSynced: state.lastSynced);
        return null;
      }
      final result = await ItemSync(server: server, local: _VaultLocal(ref), ledger: const DbSyncLedger()).sync(uid);
      state = SyncStatus(lastSynced: DateTime.now());
      return result;
    } on AccountError catch (e) {
      state = SyncStatus(lastSynced: state.lastSynced, error: e.message);
    } catch (e) {
      debugPrint('item sync failed: $e');
      state = SyncStatus(lastSynced: state.lastSynced, error: 'Couldn’t back up just now. Try again in a moment.');
    }
    return null;
  }

  /// Stops any waiting sync, at sign-out.
  void cancel() => _timer?.cancel();
}

class _VaultLocal implements SyncLocal {
  const _VaultLocal(this.ref);
  final Ref ref;

  @override
  Future<List<Memory>> items() => ref.read(vaultProvider.notifier).snapshot();

  @override
  Future<void> apply({required List<Memory> changed, required List<String> removed}) =>
      ref.read(vaultProvider.notifier).applySynced(changed: changed, removed: removed);
}
