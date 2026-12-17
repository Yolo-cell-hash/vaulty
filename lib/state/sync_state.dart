import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/conflict_store.dart';
import '../data/sync_ledger.dart';
import '../models/memory.dart';
import '../services/account_service.dart';
import '../services/item_server.dart';
import '../services/item_sync.dart';
import '../services/live_sync.dart';
import '../services/vault_keys.dart';
import 'account_state.dart';
import 'vault_state.dart';

export '../services/live_sync.dart' show SyncStatus;

final itemSyncProvider = NotifierProvider<ItemSyncNotifier, SyncStatus>(ItemSyncNotifier.new);

/// Runs [LiveSync] for the signed-in account: after sign-in, after the vault
/// key arrives, a moment after each change, when another phone changes an
/// item (the change feed), when the connection comes back, and when asked.
/// Off unless the build turns accounts on (the same switch, `ACCOUNTS`), and
/// off for anyone who isn't signed in or whose phone doesn't hold the vault
/// key yet. Only while the app is in the foreground.
class ItemSyncNotifier extends Notifier<SyncStatus> {
  /// Where sealed items go. Tests swap in a fake.
  static ItemServer server = const FirestoreItemServer();

  /// Longer than the undo window for deletes, so an undone delete never
  /// reaches the server.
  static const delay = Duration(seconds: 10);

  LiveSync? _live;
  bool _foreground = true;

  @override
  SyncStatus build() {
    ref.onDispose(() => _live?.stop());
    return const SyncStatus();
  }

  LiveSync? _forAccount() {
    if (!AccountService.enabled) return null;
    final uid = ref.read(accountProvider).value?.uid;
    if (uid == null) {
      cancel();
      return null;
    }
    final live = _live;
    if (live != null && live.uid == uid) return live;
    live?.stop();
    final next = LiveSync(
      uid: uid,
      server: server,
      pass: ({remote}) =>
          ItemSync(server: server, local: _VaultLocal(ref), ledger: const DbSyncLedger()).sync(uid, remote: remote),
      hasKey: () async => await VaultKeyStore.deviceKey(uid) != null,
      deletesPending: () => ref.read(vaultProvider.notifier).deletesPending,
      onStatus: (s) => state = s,
      localDelay: delay,
    );
    if (!_foreground) next.pause();
    return _live = next;
  }

  /// Syncs after [delay], once, however often it's called meanwhile.
  void soon() => _forAccount()?.changedHere();

  /// Syncs now. Null when there's nothing to sync with: accounts off, signed
  /// out, or no vault key on this phone yet.
  Future<SyncResult?> now() async => _forAccount()?.now();

  /// The app is back in the foreground: catch up, and listen again.
  void resumed() {
    _foreground = true;
    final live = _forAccount();
    if (live != null) unawaited(live.resume());
  }

  /// The app went to the background: stop listening.
  void paused() {
    _foreground = false;
    _live?.pause();
  }

  /// Stops sync for this account, at sign-out.
  void cancel() {
    if (_live == null) return;
    _live!.stop();
    _live = null;
    state = const SyncStatus();
  }
}

class _VaultLocal implements SyncLocal {
  const _VaultLocal(this.ref);
  final Ref ref;

  @override
  Future<List<Memory>> items() => ref.read(vaultProvider.notifier).syncSnapshot();

  @override
  Future<Map<String, ConflictMark>> conflicts() => const ConflictStore().all();

  @override
  Future<Set<String>> apply({
    required List<Memory> changed,
    required List<String> removed,
    required Map<String, ConflictMark?> marks,
    required Map<String, DateTime?> seen,
  }) => ref.read(vaultProvider.notifier).applySynced(changed: changed, removed: removed, marks: marks, seen: seen);
}
