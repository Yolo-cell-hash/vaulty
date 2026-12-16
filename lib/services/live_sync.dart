import 'dart:async';

import 'package:flutter/foundation.dart';

import 'account_service.dart';
import 'item_server.dart';
import 'item_sync.dart';

/// Where sync of items stands on this phone.
@immutable
class SyncStatus {
  const SyncStatus({
    this.running = false,
    this.lastSynced,
    this.error,
    this.live = false,
    this.offline = false,
    this.photoNote,
  });

  final bool running;
  final DateTime? lastSynced;

  /// What went wrong last time, in words for the person; null when it worked.
  final String? error;

  /// The change feed is connected and in step with the server: edits on
  /// other phones arrive on their own.
  final bool live;

  /// The server couldn't be reached. Sync tries again by itself, and as soon
  /// as the feed hears from the server again.
  final bool offline;

  /// Photos left out of the last sync, in words for the person; null when
  /// every photo is in step.
  final String? photoNote;

  SyncStatus copyWith({
    bool? running,
    DateTime? lastSynced,
    String? error,
    bool clearError = false,
    bool? live,
    bool? offline,
  }) => SyncStatus(
    running: running ?? this.running,
    lastSynced: lastSynced ?? this.lastSynced,
    error: clearError ? null : (error ?? this.error),
    live: live ?? this.live,
    offline: offline ?? this.offline,
    photoNote: photoNote,
  );

  /// The same, with [note] as the photo line (null clears it).
  SyncStatus withPhotoNote(String? note) => SyncStatus(
    running: running,
    lastSynced: lastSynced,
    error: error,
    live: live,
    offline: offline,
    photoNote: note,
  );
}

/// Keeps one account's items in step while the app is open (phase 2 of the
/// online plan): a sync pass a moment after each change here, a quick pass
/// when the change feed reports a change from another phone, and passes again
/// when the connection comes back.
///
/// The feed only says something changed; the pass in [ItemSync] decides what,
/// with the same rules as a manual backup. A reading from the feed saves the
/// pass reading every item again, but only a reading from the server is used:
/// the offline cache can be stale, and stale looks like a delete.
///
/// Runs only in the foreground ([resume] and [pause]), like the rest of sync.
class LiveSync {
  LiveSync({
    required this.uid,
    required this.server,
    required this.pass,
    required this.hasKey,
    required this.deletesPending,
    required this.onStatus,
    this.localDelay = const Duration(seconds: 10),
    this.feedDelay = const Duration(seconds: 2),
    this.firstRetry = const Duration(seconds: 15),
    this.maxRetry = const Duration(minutes: 10),
  });

  final String uid;
  final ItemServer server;

  /// One sync pass. [remote] is the feed's latest reading from the server.
  final Future<SyncResult> Function({List<RemoteItem>? remote}) pass;

  /// Whether this phone holds the account's vault key yet.
  final Future<bool> Function() hasKey;

  /// A delete here is still in its undo window: wait, so an undone delete
  /// never reaches the server.
  final bool Function() deletesPending;

  final void Function(SyncStatus) onStatus;

  /// After a change here. Longer than the undo window for deletes.
  final Duration localDelay;

  /// After the feed reports a change, so several arrive in one pass.
  final Duration feedDelay;

  /// Between tries while offline, doubling each time up to [maxRetry].
  final Duration firstRetry, maxRetry;

  SyncStatus _status = const SyncStatus();
  SyncStatus get status => _status;

  Timer? _timer, _retry;
  Future<SyncResult?>? _running;
  bool _again = false, _wanted = true, _stopped = false;
  StreamSubscription<RemoteSnapshot>? _feed;
  List<RemoteItem>? _latest;
  late Duration _backoff = firstRetry;

  bool get feedOpen => _feed != null;

  void _set(SyncStatus s) {
    _status = s;
    if (!_stopped) onStatus(s);
  }

  /// A change here: syncs after [localDelay], once, however often it's
  /// called meanwhile.
  void changedHere() {
    if (_stopped) return;
    // In the background: resume's catch-up pass picks the change up.
    if (!_wanted) return;
    if (_running != null) {
      _again = true;
      return;
    }
    _schedule(localDelay);
  }

  void _schedule(Duration after) {
    _timer?.cancel();
    _timer = Timer(after, () => unawaited(_run(manual: false)));
  }

  /// Syncs now. Null when there's nothing to sync with yet (no vault key on
  /// this phone) or it didn't work ([status] says why).
  Future<SyncResult?> now() => _run(manual: true);

  /// The app came to the foreground: catch up and listen again.
  Future<SyncResult?> resume() {
    _wanted = true;
    return _run(manual: false);
  }

  /// The app went to the background: stop listening and waiting.
  void pause() {
    _wanted = false;
    _closeFeed();
    _timer?.cancel();
    _retry?.cancel();
  }

  /// Signed out, or another account signed in.
  void stop() {
    pause();
    _stopped = true;
  }

  Future<SyncResult?> _run({required bool manual}) {
    if (_stopped) return Future.value();
    final running = _running;
    if (running != null) {
      _again = true;
      return running;
    }
    // A pass now would have nothing to do for the deleted item: sync counts it
    // as here until its undo window ends. A manual backup still runs, and
    // sends the delete on the pass after the window, like any other.
    if (!manual && deletesPending()) {
      if (_wanted) _schedule(localDelay);
      return Future.value();
    }
    return _running = _sync().whenComplete(() {
      _running = null;
      if (_again && !_stopped && _wanted) {
        _again = false;
        // Delayed like any change here: the change may be a pending delete.
        _schedule(localDelay);
      }
    });
  }

  Future<SyncResult?> _sync() async {
    _timer?.cancel();
    _retry?.cancel();
    if (!await hasKey()) return null;
    _set(_status.copyWith(running: true));
    try {
      final result = await pass(remote: _status.live ? _latest : null);
      // The feed's reading is from before our writes; until it catches up,
      // the next pass reads from the server instead.
      if (result.uploaded > 0 || result.deletedThere > 0) _latest = null;
      _backoff = firstRetry;
      _set(_status.copyWith(running: false, lastSynced: DateTime.now(), clearError: true, offline: false));
      if (_wanted) _openFeed();
      return result;
    } on SyncOffline catch (e) {
      _set(_status.copyWith(running: false, error: e.message, offline: true, live: false));
      _retryLater();
    } on AccountError catch (e) {
      _set(_status.copyWith(running: false, error: e.message, offline: false));
    } catch (e) {
      debugPrint('item sync failed: $e');
      _set(_status.copyWith(running: false, error: 'Couldn’t sync just now. Try again in a moment.', offline: false));
    }
    return null;
  }

  /// Offline: try again later, and keep the feed open so its first reading
  /// from the server brings sync back sooner.
  void _retryLater() {
    if (!_wanted || _stopped) return;
    _retry?.cancel();
    _retry = Timer(_backoff, () => unawaited(_run(manual: false)));
    _backoff = _backoff * 2 > maxRetry ? maxRetry : _backoff * 2;
    _openFeed();
  }

  void _openFeed() {
    if (_feed != null || _stopped || !_wanted) return;
    _feed = server.watch(uid).listen(_onReading, onError: _onFeedError, onDone: _onFeedDone);
  }

  void _closeFeed() {
    _feed?.cancel();
    _feed = null;
    _latest = null;
    if (_status.live) _set(_status.copyWith(live: false));
  }

  void _onReading(RemoteSnapshot reading) {
    if (!reading.fromServer) {
      // Only the cache: offline, or not connected yet.
      if (_status.live) _set(_status.copyWith(live: false));
      return;
    }
    final cameBack = !_status.live;
    _latest = reading.items;
    if (cameBack || _status.offline) _set(_status.copyWith(live: true, offline: false));
    // Changes from another phone, or back after a gap: catch up shortly.
    // Our own writes come back here too; that pass finds nothing to do.
    if (reading.changed > 0 || cameBack) _schedule(feedDelay);
  }

  void _onFeedError(Object e) {
    _feed?.cancel();
    _feed = null;
    _latest = null;
    if (e is SyncOffline) {
      _set(_status.copyWith(live: false, offline: true));
      _retryLater();
    } else {
      // Signed out elsewhere, or the rules said no: wait for the next pass.
      _set(_status.copyWith(live: false, error: e is AccountError ? e.message : _status.error));
    }
  }

  void _onFeedDone() {
    _feed = null;
    _latest = null;
    if (_status.live) _set(_status.copyWith(live: false));
  }
}
