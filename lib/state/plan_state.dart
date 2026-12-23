import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/auth_service.dart';
import '../services/billing.dart';
import 'account_state.dart';
import 'sync_state.dart';

/// Both ways to pay, from the store on this phone. Asked again each time the
/// plan screen opens. No retries of its own: the screen says what's wrong and
/// has a Try again button.
final planOffersProvider = FutureProvider.autoDispose<List<PlanOffer>>(
  (ref) => Billing.store.offers(),
  retry: (_, _) => null,
);

/// Watches the store for purchases while someone is signed in, and gets each
/// one to the server. The app keeps it alive when [Billing.enabled].
final planProvider = NotifierProvider<PlanNotifier, PlanStep>(PlanNotifier.new);

/// Where a purchase stands. The plan itself is on [storageProvider].
enum PlanStep {
  idle,

  /// The store's sheet is open, or it's looking for past purchases.
  asking,

  /// Paid; the server is checking with the store.
  confirming,

  /// Waiting for a parent, a bank or a cash payment.
  waiting,
}

/// How a tap on Subscribe or Restore purchases ended.
///
/// Best first: when the store reports several purchases, the best one counts.
enum PlanOutcome {
  active,
  waiting,

  /// The store has the payment but the server couldn't check it yet. It tries
  /// again by itself.
  unconfirmed,
  otherAccount,
  canceled,

  /// Restore found nothing, or only a plan that ended.
  nothing,
  failed,
}

class PlanNotifier extends Notifier<PlanStep> {
  /// Longest a store sheet may stay open before the app stops waiting for it.
  /// An answer after that still counts.
  static const _patience = Duration(minutes: 10);

  /// Longest to wait for the list after asking the store to restore.
  static const _restorePatience = Duration(seconds: 15);

  /// A paid purchase the server couldn't be asked about is tried again after
  /// each of these, then when the app comes back or next opens.
  @visibleForTesting
  static List<Duration> retries = const [Duration(seconds: 5), Duration(seconds: 30), Duration(minutes: 2)];

  String? _uid;
  Completer<PlanOutcome>? _asked;
  bool _restoring = false;
  Future<void> _queue = Future.value();
  final _unconfirmed = <String, StorePurchase>{};
  Timer? _retry;
  int _tries = 0;

  @override
  PlanStep build() {
    _uid = Billing.enabled && AccountService.enabled ? ref.watch(accountProvider.select((a) => a.value?.uid)) : null;
    final uid = _uid;
    if (uid == null) return PlanStep.idle;
    final events = Billing.store.purchases.listen(
      (all) => _queue = _queue.then((_) => _uid == uid ? _handle(all) : null),
      onError: (Object e) => debugPrint('store: $e'),
    );
    final lifecycle = AppLifecycleListener(onResume: () => unawaited(_tryAgain()));
    ref.onDispose(() {
      events.cancel();
      lifecycle.dispose();
      _retry?.cancel();
      _unconfirmed.clear();
      _tries = 0;
      _finish(PlanOutcome.canceled);
      _uid = null;
    });
    // What this phone already paid for: a renewal since last time, or a
    // purchase that was cut off before the server heard of it.
    Future(() async {
      if (_uid != uid) return;
      try {
        await Billing.store.restore();
      } on StoreException catch (e) {
        debugPrint('store not asked: ${e.detail}');
      }
    });
    return PlanStep.idle;
  }

  /// Opens the store's sheet for [offer].
  Future<PlanOutcome> buy(PlanOffer offer) async {
    final uid = _uid;
    if (uid == null || _asked != null) return PlanOutcome.canceled;
    Analytics.track(UsageEvent.planPicked(offer.period));
    return _ask(() => Billing.store.buy(offer, tag: accountTag(uid)), _patience, late: PlanOutcome.canceled);
  }

  /// Looks for a plan this phone's store account already has.
  Future<PlanOutcome> restore() async {
    if (_uid == null || _asked != null) return PlanOutcome.canceled;
    _restoring = true;
    return _ask(() => Billing.store.restore(ask: true), _restorePatience, late: PlanOutcome.nothing);
  }

  Future<PlanOutcome> _ask(Future<void> Function() open, Duration patience, {required PlanOutcome late}) async {
    final asked = _asked = Completer<PlanOutcome>();
    state = PlanStep.asking;
    try {
      // The store's sheet covers the app; coming back from it isn't a reason
      // to lock.
      return await AuthService.guardExternal(() async {
        await open();
        return asked.future.timeout(patience, onTimeout: () => late);
      });
    } on StoreException catch (e) {
      debugPrint('store: ${e.detail}');
      // Apple keeps an unfinished purchase of the same plan: finish that one.
      if (e.detail == 'storekit_duplicate_product_object') return await _claimOwned(asked);
      return PlanOutcome.failed;
    } finally {
      if (_asked == asked) _asked = null;
      _restoring = false;
      if (ref.mounted && state == PlanStep.asking) state = PlanStep.idle;
    }
  }

  /// The store says this phone's store account has the plan already: have the
  /// server look at that one, as Restore purchases would.
  Future<PlanOutcome> _claimOwned(Completer<PlanOutcome> asked) async {
    _restoring = true;
    try {
      await Billing.store.restore();
    } on StoreException {
      return PlanOutcome.failed;
    }
    return asked.future.timeout(_restorePatience, onTimeout: () => PlanOutcome.failed);
  }

  void _finish(PlanOutcome outcome) {
    final asked = _asked;
    if (asked != null && !asked.isCompleted) asked.complete(outcome);
  }

  Future<void> _handle(List<StorePurchase> all) async {
    if (all.any((p) => p.status == StoreStatus.owned) && !_restoring) {
      _restoring = true;
      // Its answer comes through here again.
      try {
        await Billing.store.restore();
      } on StoreException {
        _finish(PlanOutcome.failed);
      }
      return;
    }
    if (all.isEmpty) return _finish(PlanOutcome.nothing);
    var best = PlanOutcome.failed;
    for (final p in all) {
      final outcome = switch (p.status) {
        StoreStatus.paid => await _check(p),
        StoreStatus.waiting => PlanOutcome.waiting,
        StoreStatus.canceled => PlanOutcome.canceled,
        StoreStatus.owned || StoreStatus.failed => PlanOutcome.failed,
      };
      if (outcome.index < best.index) best = outcome;
    }
    if (!ref.mounted) return;
    state = best == PlanOutcome.waiting ? PlanStep.waiting : PlanStep.idle;
    _finish(best);
  }

  Future<PlanOutcome> _check(StorePurchase p) async {
    if (_asked != null) state = PlanStep.confirming;
    final PlanCheck answer;
    try {
      answer = await Billing.server.check(p, restore: _restoring);
    } on PlanRefused catch (e) {
      debugPrint('purchase not accepted: ${e.reason.name}');
      if (e.reason == PlanRefusal.unreachable) {
        _unconfirmed[p.proof] = p;
        _retryLater();
        return PlanOutcome.unconfirmed;
      }
      _unconfirmed.remove(p.proof);
      // Never finished, so the store refunds it or offers it again.
      return e.reason == PlanRefusal.otherAccount ? PlanOutcome.otherAccount : PlanOutcome.failed;
    }
    _unconfirmed.remove(p.proof);
    if (answer == PlanCheck.waiting) return PlanOutcome.waiting;
    try {
      await Billing.store.finish(p);
    } on Object catch (e) {
      // The server has it, and the next launch finishes it.
      debugPrint('purchase not finished: $e');
    }
    if (answer == PlanCheck.ended) return PlanOutcome.nothing;
    if (_asked != null) Analytics.track(UsageEvent.planStarted(restored: _restoring));
    return PlanOutcome.active;
  }

  void _retryLater() {
    if (_tries >= retries.length || (_retry?.isActive ?? false)) return;
    _retry = Timer(retries[_tries++], () => unawaited(_tryAgain()));
  }

  Future<void> _tryAgain() async {
    if (_unconfirmed.isEmpty) return;
    final waiting = [..._unconfirmed.values];
    _queue = _queue.then((_) => _uid == null ? null : _handle(waiting));
    await _queue;
    if (_unconfirmed.isEmpty) _tries = 0;
  }
}
