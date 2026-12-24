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

/// One tap on Subscribe or Restore purchases, until it has an answer.
class _Ask {
  _Ask({required this.restoring});

  /// Looking for past purchases. Only then does an empty list answer it, and
  /// may the server take a purchase made on an account that's gone.
  bool restoring;

  /// The store has been asked. What it says before that is about something else.
  bool open = false;

  /// The store has answered, so only the server is left to wait for.
  bool heard = false;

  final _answer = Completer<PlanOutcome>();
  Timer? _deadline;

  Future<PlanOutcome> get outcome => _answer.future;
  bool get finished => _answer.isCompleted;

  /// Gives the store this long to answer, and counts [late] when it hasn't.
  void waitForStore(Duration patience, {required PlanOutcome late}) {
    _deadline?.cancel();
    if (!finished) _deadline = Timer(patience, () => finish(late));
  }

  void storeAnswered() {
    heard = true;
    _deadline?.cancel();
  }

  void finish(PlanOutcome outcome) {
    _deadline?.cancel();
    if (!finished) _answer.complete(outcome);
  }
}

class PlanNotifier extends Notifier<PlanStep> {
  /// Longest a store sheet may stay open before the app stops waiting for it.
  /// An answer after that still counts.
  static const _patience = Duration(minutes: 10);

  /// Longest to wait for the list after asking the store to restore. Checking
  /// what's on it with the server takes as long as it takes.
  @visibleForTesting
  static Duration restorePatience = const Duration(seconds: 15);

  /// Longest a tap waits for the quiet look at launch to finish.
  @visibleForTesting
  static Duration launchPatience = const Duration(seconds: 5);

  /// A paid purchase the server couldn't be asked about is tried again after
  /// each of these, then when the app comes back or next opens.
  @visibleForTesting
  static List<Duration> retries = const [Duration(seconds: 5), Duration(seconds: 30), Duration(minutes: 2)];

  /// Who the purchases are for. An answer for an account that has since signed
  /// out changes nothing for the next one, so everything that waits checks it.
  String? _uid;
  _Ask? _asked;
  Future<void> _launch = Future.value();

  /// Quiet looks for past purchases that haven't come back yet. The store's
  /// lists don't say what they answer, so until these are in, an empty one may
  /// be theirs and doesn't end a restore. Its deadline does, if nothing else.
  int _looks = 0;
  Future<void> _queue = Future.value();

  /// Purchases the server couldn't be asked about, and whether they came from
  /// Restore purchases: the server needs to hear that again.
  final _unconfirmed = <String, (StorePurchase, {bool restoring})>{};
  Timer? _retry;
  int _tries = 0;

  @override
  PlanStep build() {
    _uid = Billing.enabled && AccountService.enabled ? ref.watch(accountProvider.select((a) => a.value?.uid)) : null;
    final uid = _uid;
    if (uid == null) return PlanStep.idle;
    final events = Billing.store.purchases.listen((all) {
      final asked = _asked;
      final ask = asked != null && asked.open && (all.isNotEmpty || _looks == 0) ? asked : null;
      if (ask != null && (all.isNotEmpty || ask.restoring)) ask.storeAnswered();
      _add(uid, all, ask);
    }, onError: (Object e) => debugPrint('store: $e'));
    final lifecycle = AppLifecycleListener(onResume: () => unawaited(_tryAgain()));
    ref.onDispose(() {
      events.cancel();
      lifecycle.dispose();
      _retry?.cancel();
      _unconfirmed.clear();
      _tries = 0;
      _asked?.finish(PlanOutcome.canceled);
      _asked = null;
      _uid = null;
    });
    // What this phone already paid for: a renewal since last time, or a
    // purchase that was cut off before the server heard of it.
    _launch = Future(() => _uid == uid ? _look() : null);
    return PlanStep.idle;
  }

  /// Has the store report what it already has, with nobody waiting for it.
  Future<void> _look() async {
    _looks++;
    try {
      await Billing.store.restore();
      // What it found comes in a moment after it says it's done.
      await Future<void>.delayed(Duration.zero);
    } on Exception catch (e) {
      debugPrint('store not asked: $e');
    } finally {
      _looks--;
    }
  }

  /// Opens the store's sheet for [offer].
  Future<PlanOutcome> buy(PlanOffer offer) async {
    final uid = _uid;
    if (uid == null || _asked != null) return PlanOutcome.canceled;
    Analytics.track(UsageEvent.planPicked(offer.period));
    return _ask(
      _Ask(restoring: false),
      () => Billing.store.buy(offer, tag: accountTag(uid)),
      _patience,
      late: PlanOutcome.canceled,
    );
  }

  /// Looks for a plan this phone's store account already has.
  Future<PlanOutcome> restore() async {
    if (_uid == null || _asked != null) return PlanOutcome.canceled;
    return _ask(
      _Ask(restoring: true),
      () => Billing.store.restore(ask: true),
      restorePatience,
      late: PlanOutcome.nothing,
    );
  }

  Future<PlanOutcome> _ask(
    _Ask ask,
    Future<void> Function() open,
    Duration patience, {
    required PlanOutcome late,
  }) async {
    _asked = ask;
    state = PlanStep.asking;
    try {
      // The store's sheet covers the app; coming back from it isn't a reason
      // to lock.
      return await AuthService.guardExternal(() async {
        // What the quiet look at launch finds isn't the answer to this.
        await _launch.timeout(launchPatience, onTimeout: () {});
        if (ask.finished) return ask.outcome;
        ask.open = true;
        await open();
        if (!ask.heard) ask.waitForStore(patience, late: late);
        return ask.outcome;
      });
    } on StoreException catch (e) {
      debugPrint('store: ${e.detail}');
      // Apple keeps an unfinished purchase of the same plan: finish that one.
      if (e.detail != 'storekit_duplicate_product_object') return PlanOutcome.failed;
      await _claimOwned(ask);
      return await ask.outcome;
    } finally {
      ask.finish(PlanOutcome.canceled);
      if (_asked == ask) {
        _asked = null;
        if (ref.mounted && state == PlanStep.asking) state = PlanStep.idle;
      }
    }
  }

  /// The store says this phone's store account has the plan already: have the
  /// server look at that one, as Restore purchases would. What the store finds
  /// comes in like any other purchase.
  Future<void> _claimOwned(_Ask? ask) async {
    if (ask == null) return _look();
    ask.restoring = true;
    ask.waitForStore(restorePatience, late: PlanOutcome.failed);
    try {
      await Billing.store.restore();
    } on StoreException {
      ask.finish(PlanOutcome.failed);
    }
  }

  /// Handles what the store says one list at a time. [ask] is the tap it
  /// answers; null when nobody is waiting for it.
  void _add(String uid, List<StorePurchase> all, [_Ask? ask]) {
    _queue = _queue.then((_) => _uid == uid ? _handle(uid, all, ask) : null).catchError((Object e) {
      debugPrint('purchases not handled: $e');
      ask?.finish(PlanOutcome.failed);
    });
  }

  Future<void> _handle(String uid, List<StorePurchase> all, _Ask? ask) async {
    final restoring = ask?.restoring ?? false;
    if (!restoring && all.any((p) => p.status == StoreStatus.owned)) return _claimOwned(ask);
    if (all.isEmpty) {
      // Nothing to restore. It says nothing about a purchase being made.
      if (restoring) ask?.finish(PlanOutcome.nothing);
      return;
    }
    var best = PlanOutcome.failed;
    for (final p in all) {
      final outcome = switch (p.status) {
        StoreStatus.paid => await _check(uid, p, ask),
        StoreStatus.waiting => PlanOutcome.waiting,
        StoreStatus.canceled => PlanOutcome.canceled,
        StoreStatus.owned || StoreStatus.failed => PlanOutcome.failed,
      };
      if (outcome.index < best.index) best = outcome;
    }
    if (_uid != uid) return;
    // Someone else's news doesn't end what a tap is waiting for.
    if (_asked == null || _asked == ask) state = best == PlanOutcome.waiting ? PlanStep.waiting : PlanStep.idle;
    ask?.finish(best);
  }

  Future<PlanOutcome> _check(String uid, StorePurchase p, _Ask? ask) async {
    if (_uid != uid) return PlanOutcome.canceled;
    if (ask != null && _asked == ask) state = PlanStep.confirming;
    final restoring = (ask?.restoring ?? false) || (_unconfirmed[p.proof]?.restoring ?? false);
    final PlanCheck answer;
    try {
      answer = await Billing.server.check(p, restore: restoring);
    } on PlanRefused catch (e) {
      debugPrint('purchase not accepted: ${e.reason.name}');
      if (_uid != uid) return PlanOutcome.canceled;
      if (e.reason == PlanRefusal.unreachable) {
        _unconfirmed[p.proof] = (p, restoring: restoring);
        _retryLater();
        return PlanOutcome.unconfirmed;
      }
      _unconfirmed.remove(p.proof);
      // Never finished, so the store refunds it or offers it again.
      return e.reason == PlanRefusal.otherAccount ? PlanOutcome.otherAccount : PlanOutcome.failed;
    }
    if (_uid == uid) _unconfirmed.remove(p.proof);
    if (answer == PlanCheck.waiting) return PlanOutcome.waiting;
    try {
      await Billing.store.finish(p);
    } on Object catch (e) {
      // The server has it, and the next launch finishes it.
      debugPrint('purchase not finished: $e');
    }
    if (answer == PlanCheck.ended) return PlanOutcome.nothing;
    if (ask != null) Analytics.track(UsageEvent.planStarted(restored: restoring));
    return PlanOutcome.active;
  }

  void _retryLater() {
    if (_tries >= retries.length || (_retry?.isActive ?? false)) return;
    _retry = Timer(retries[_tries++], () => unawaited(_tryAgain()));
  }

  Future<void> _tryAgain() async {
    final uid = _uid;
    if (uid == null || _unconfirmed.isEmpty) return;
    _add(uid, [for (final (p, restoring: _) in _unconfirmed.values) p]);
    await _queue;
    if (_unconfirmed.isEmpty) _tries = 0;
  }
}
