import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/photo_ledger.dart';
import '../data/sync_ledger.dart';
import '../data/vault_owner.dart';
import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/photo_server.dart';
import '../services/settings.dart';
import '../services/vault_keys.dart';
import '../services/vault_server.dart';
import '../services/vault_setup.dart';
import 'sync_state.dart';
import 'vault_state.dart';

/// The signed-in account, or null. Always null in a build without accounts.
final accountProvider = AsyncNotifierProvider<AccountNotifier, Account?>(AccountNotifier.new);

/// Whether this phone has unlocked the signed-in account's vault: it holds
/// the vault key (approved by another phone, or opened with the recovery
/// key). True with nobody signed in, or in a build without accounts, where
/// the vault on this phone is its own. Refreshed after unlocking.
final vaultUnlockedProvider = FutureProvider<bool>((ref) async {
  final uid = ref.watch(accountProvider.select((a) => a.value?.uid));
  if (uid == null) return true;
  return await VaultKeyStore.deviceKey(uid) != null;
});

/// True while someone looks at what this phone holds without changing it: they
/// must sign in and can't (offline), or this phone hasn't been approved yet.
/// Never stored: the next launch asks again.
final readOnlyProvider = NotifierProvider<ReadOnlyNotifier, bool>(ReadOnlyNotifier.new);

class ReadOnlyNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

/// Signing in as one account over another account's items on this phone.
class OtherAccountsVault implements Exception {
  const OtherAccountsVault();

  String get message => 'This phone holds another account’s vault. Sign in with that account, or erase it first.';

  @override
  String toString() => message;
}

class AccountNotifier extends AsyncNotifier<Account?> {
  /// Sign-in itself. Tests swap in a fake.
  @visibleForTesting
  static AccountAuth auth = const FirebaseAccountAuth();

  /// Listens for the sign-in ending by itself. Null with nobody signed in,
  /// and during [_theirDoing].
  StreamSubscription<void>? _watching;
  bool _paused = false;

  void _watch() {
    _unwatch();
    if (_paused || !ref.mounted || state.value == null) return;
    late final StreamSubscription<void> watching;
    watching = auth.ended().listen(
      (_) => unawaited(_ended(watching)),
      onError: (Object e) => debugPrint('watching the sign-in failed: $e'),
    );
    _watching = watching;
  }

  void _unwatch() {
    unawaited(_watching?.cancel());
    _watching = null;
  }

  /// Runs a sign-in, sign-out or delete the person asked for. Firebase having
  /// nobody signed in on the way is part of it, not news. Afterwards, whoever
  /// is signed in is watched again, which also catches a sign-in that ended
  /// meanwhile (a sign-out they thought better of, say).
  Future<T> _theirDoing<T>(Future<T> Function() job) async {
    _paused = true;
    _unwatch();
    try {
      return await job();
    } finally {
      _paused = false;
      _watch();
    }
  }

  /// The sign-in ended without the person asking: their password was changed
  /// on another phone, say. Only the sign-in is over. The items, whose they
  /// are, the vault key and changes that haven't synced all stay on this
  /// phone, so signing back in to the same account opens the vault as it was.
  /// The sign-in gate shows until then.
  Future<void> _ended(StreamSubscription<void> watching) async {
    try {
      // Asked again, as at launch, which also forgets how they signed in.
      if (await auth.current() != null) return;
    } catch (e) {
      debugPrint('checking an ended sign-in failed: $e');
    }
    // The person started signing out meanwhile, or this was already handled.
    if (!identical(watching, _watching)) return;
    _unwatch();
    ref.read(itemSyncProvider.notifier).cancel();
    // Someone looking at this phone's items read-only, before its approval,
    // meets the gate too. They can go back to that from there when offline.
    ref.read(readOnlyProvider.notifier).set(false);
    state = const AsyncData(null);
  }

  @override
  Future<Account?> build() async {
    ref.onDispose(_unwatch);
    final account = AccountService.enabled ? await auth.current() : null;
    // A sign-in that stopped before the preferences were handed over (the
    // app closed, storage failed) finishes the hand-over now.
    if (account != null) await _settingsFor(account.uid);
    // Already signed in at launch: catch up with the encrypted backup.
    if (account != null) {
      Future(() {
        if (!ref.mounted) return;
        _watch();
        ref.read(itemSyncProvider.notifier).soon();
      });
    }
    return account;
  }

  /// Backs up and restores items now that this phone may hold the vault key.
  void _syncNow() => unawaited(ref.read(itemSyncProvider.notifier).now());

  /// This phone has just got the vault key.
  void _unlocked() {
    // Through the container: [vaultUnlockedProvider] watches the account, so
    // in debug builds Riverpod takes this for a circle and throws.
    ref.container.invalidate(vaultUnlockedProvider);
    unawaited(_writable());
    _syncNow();
  }

  /// Ends read-only for someone who opened this phone's items while its
  /// approval was coming in. Only once the vault counts as unlocked: sooner,
  /// the approval page would show for a moment and ask all over again.
  Future<void> _writable() async {
    try {
      final unlocked = await ref.container.read(vaultUnlockedProvider.future);
      if (unlocked && ref.mounted) ref.read(readOnlyProvider.notifier).set(false);
    } catch (e) {
      debugPrint('still read-only after unlocking: ${e.runtimeType}');
    }
  }

  /// Null when the person backed out. Otherwise signed in, with where this
  /// phone stands with the account's vault. For [SignInMethod.email], call
  /// this once the email screens have signed in with a verified email.
  ///
  /// Items already on this phone go up to the account: a vault from before
  /// accounts becomes this account's. Another account's items never do. Then
  /// [eraseOther] asks whether to erase them from this phone first; without a
  /// yes, the sign-in is undone and [OtherAccountsVault] thrown.
  Future<SignedIn?> signIn(SignInMethod method, {Future<bool> Function()? eraseOther}) =>
      _theirDoing(() => _signIn(method, eraseOther));

  Future<SignedIn?> _signIn(SignInMethod method, Future<bool> Function()? eraseOther) async {
    final account = await auth.signIn(method);
    if (account == null) return null;
    final VaultStatus vault;
    try {
      if (!await VaultOwner.mayOpen(account.uid)) {
        if (!(await eraseOther?.call() ?? false)) throw const OtherAccountsVault();
        await _eraseLocal();
      }
      vault = await VaultSetup.ensure(account.uid);
      // Only once signed in for good, so a failed sign-in claims nothing.
      await VaultOwner.claim(account.uid);
    } catch (_) {
      // Signed in without a vault would be a half state: undo the sign-in.
      await auth.signOut();
      rethrow;
    }
    await _settingsFor(account.uid);
    ref.read(readOnlyProvider.notifier).set(false);
    state = AsyncData(account);
    Analytics.track(UsageEvent.signedIn(method));
    if (vault is! VaultNeedsRecoveryKey) _syncNow();
    return SignedIn(account, vault);
  }

  /// Opens the account's vault on this phone. Throws SealError for a wrong key.
  Future<void> restore(RecoveryKey recovery) async {
    await VaultSetup.restore(_uid, recovery);
    _unlocked();
  }

  /// Takes the account the key is for: the sign-in can end while the key is
  /// still on screen, and the person must be able to finish saving it.
  Future<void> recoveryKeySaved(String uid) => VaultSetup.recoveryKeySaved(uid);

  String get _uid => state.value?.uid ?? (throw StateError('Not signed in'));

  /// Signs out and erases the vault from this phone; the account keeps it.
  /// Syncs once more first. When changes still haven't reached the account
  /// (offline, say), [eraseUnsynced] is asked with how many there are (0: it
  /// couldn't be checked); false keeps everyone signed in and returns false.
  Future<bool> signOut({Future<bool> Function(int unsynced)? eraseUnsynced}) =>
      _theirDoing(() => _signOut(eraseUnsynced));

  Future<bool> _signOut(Future<bool> Function(int unsynced)? eraseUnsynced) async {
    final uid = state.value?.uid;
    if (uid != null) {
      final sync = ref.read(itemSyncProvider.notifier);
      int? unsynced;
      try {
        await sync.now();
        if (ref.read(itemSyncProvider).error == null) unsynced = await sync.unsynced(uid);
      } catch (e) {
        debugPrint('last sync before sign-out failed: $e');
      }
      if (unsynced != 0 && !(await eraseUnsynced?.call(unsynced ?? 0) ?? false)) return false;
    }
    ref.read(itemSyncProvider.notifier).cancel();
    await auth.signOut();
    if (uid != null) await VaultSetup.signedOut(uid);
    await _eraseLocal();
    // Back to onboarding, at sign-in. The name and preferences stay for this
    // account signing back in; another account starts fresh (#55).
    await ref
        .read(settingsProvider.notifier)
        .change((s) => s.copyWith(onboarded: false, signedOut: true, owner: s.owner.isEmpty ? uid : null));
    state = const AsyncData(null);
    Analytics.track(UsageEvent.signedOut());
    return true;
  }

  /// The name and preferences on this phone are the last account's. Another
  /// account doesn't see them: it starts from fresh ones. The same account
  /// signing back in keeps them.
  ///
  /// The owner is written last, so a hand-over cut short is redone at the
  /// next launch ([build]). A failure here never undoes the sign-in itself.
  Future<void> _settingsFor(String uid) async {
    final settings = ref.read(settingsProvider);
    if (settings.owner == uid) return;
    try {
      await ref
          .read(settingsProvider.notifier)
          .change((s) => s.owner.isEmpty ? s.copyWith(owner: uid) : s.forAnotherAccount(uid));
    } catch (e) {
      debugPrint('handing preferences to the new account failed (retried at next launch): $e');
    }
  }

  /// Every item, photo and reminder on this phone, and the sync records with
  /// them. Settings stay.
  Future<void> _eraseLocal() async {
    await ref.read(vaultProvider.notifier).eraseThisPhone();
    ref.invalidate(vaultProvider);
  }

  /// True once deleted; false when the person backed out. An email account
  /// confirms with its password, asked for by [password].
  ///
  /// The account and everything in it go, and so does the vault on this
  /// phone, as at sign-out: nothing is left to go up to the next account
  /// signed in here. A delete that fails or is cancelled erases nothing.
  Future<bool> delete({Future<String?> Function()? password}) => _theirDoing(() => _delete(password));

  Future<bool> _delete(Future<String?> Function()? password) async {
    final uid = state.value?.uid;
    ref.read(itemSyncProvider.notifier).cancel();
    if (!await auth.deleteAccount(beforeDelete: _deleteServerCopies, password: password)) return false;
    if (uid != null) {
      await VaultSetup.deleted(uid);
      await const DbSyncLedger().forget(uid);
      await const DbPhotoLedger().forgetAccount(uid);
    }
    await _eraseLocal();
    // Back to onboarding, at sign-in, as after signing out. The phone's own
    // settings stay; the next account to sign in starts from fresh ones.
    await ref
        .read(settingsProvider.notifier)
        .change((s) => s.copyWith(onboarded: false, signedOut: true, owner: s.owner.isEmpty ? uid : null));
    state = const AsyncData(null);
    Analytics.track(UsageEvent.accountDeleted());
    return true;
  }

  /// The vault record first, then the items and photos, while the account
  /// still exists to authorise them. With the record gone the rules refuse
  /// new items, so another signed-in phone syncing during the sweep can't put
  /// one back.
  static Future<void> _deleteServerCopies(String uid) async {
    await VaultSetup.deleteServerCopy(uid);
    await ItemSyncNotifier.server.deleteAll(uid);
    try {
      await ItemSyncNotifier.photoServer.deleteAll(uid);
    } on PhotoServerException catch (e) {
      throw AccountError(
        e.failure == PhotoFailure.offline
            ? 'Couldn’t reach Vaulty. Check your connection and try again.'
            : 'Couldn’t delete your backed-up photos. Try again in a moment.',
      );
    }
  }

  /// On a new phone: asks a phone with the vault to approve this one.
  Future<PendingApproval> requestApproval({required String device}) async {
    final pending = await VaultSetup.requestApproval(_uid, device: device);
    pending.approved.then((_) {
      if (ref.mounted) _unlocked();
    }, onError: (Object _) {});
    return pending;
  }

  /// On a phone with the vault: new phones waiting for approval.
  Stream<List<ApprovalRequest>> waitingForApproval() => VaultSetup.waitingForApproval(_uid);

  Future<void> approve(ApprovalRequest request) => VaultSetup.approve(_uid, request);

  Future<void> decline(ApprovalRequest request) => VaultSetup.decline(_uid, request);

  /// A replacement recovery key, to show once.
  Future<RecoveryKey> newRecoveryKey() => VaultSetup.newRecoveryKey(_uid);
}

class SignedIn {
  const SignedIn(this.account, this.vault);
  final Account account;
  final VaultStatus vault;
}
