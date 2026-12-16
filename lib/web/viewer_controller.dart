import 'dart:async';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import '../models/memory.dart';
import '../services/item_sync.dart';
import '../services/vault_keys.dart';
import '../services/web_access.dart';
import 'viewer_server.dart';

/// Where the website stands.
sealed class ViewerState {
  const ViewerState();
}

class ViewerStarting extends ViewerState {
  const ViewerStarting();
}

/// This build can't reach a vault: accounts are off, or Firebase isn't set up.
class ViewerUnavailable extends ViewerState {
  const ViewerUnavailable(this.message);
  final String message;
}

/// The QR code for a phone to scan.
class ViewerShowingCode extends ViewerState {
  const ViewerShowingCode(this.code);
  final WebLinkCode code;
}

/// A phone answered; opening the vault.
class ViewerOpening extends ViewerState {
  const ViewerOpening();
}

/// The vault, read-only, until [expires].
class ViewerOpen extends ViewerState {
  const ViewerOpen({required this.items, required this.expires, required this.hidden});

  final List<Memory> items;
  final DateTime expires;

  /// Items saved after the phone approved this browser, or that didn't open.
  final int hidden;
}

enum EndReason { expired, removed, signedOut, failed }

class ViewerEnded extends ViewerState {
  const ViewerEnded(this.reason);
  final EndReason reason;
}

/// The website's whole life: a code, the phone's answer, the vault for a
/// short while, and nothing left behind. Keys live only in this object and
/// are dropped the moment the session ends.
class ViewerController extends ChangeNotifier {
  ViewerController({required this.server, required this.enabled, this.label = 'A browser', DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final ViewerServer server;

  /// The ACCOUNTS switch.
  final bool enabled;

  /// What the phone shows for this browser.
  final String label;
  final DateTime Function() _clock;

  ViewerState _state = const ViewerStarting();
  ViewerState get state => _state;

  String? _linkId;
  SimpleKeyPair? _keyPair;
  WebBundle? _bundle;
  StreamSubscription<WebLinkAnswer?>? _answers;
  StreamSubscription<bool>? _alive;
  Timer? _codeTimer;
  Timer? _endTimer;
  bool _disposed = false;

  /// Shows a fresh code a little before the old one stops being accepted.
  static const codeRefresh = Duration(minutes: 4, seconds: 30);

  void _set(ViewerState s) {
    if (_disposed) return;
    _state = s;
    notifyListeners();
  }

  Future<void> start() async {
    if (!enabled) {
      return _set(const ViewerUnavailable('Vaulty on the web isn’t available yet.'));
    }
    if (!server.configured) {
      return _set(const ViewerUnavailable('This site isn’t set up yet.'));
    }
    _set(const ViewerStarting());
    try {
      _linkId = await server.signIn();
      await _newCode();
    } on Object catch (e) {
      debugPrint('web start failed: $e');
      await _end(EndReason.failed);
    }
  }

  Future<void> _newCode() async {
    _codeTimer?.cancel();
    await _answers?.cancel();
    final linkId = _linkId!;
    final pair = await WebAccess.newKeyPair();
    final publicKey = Uint8List.fromList((await pair.extractPublicKey()).bytes);
    await server.openLink(linkId, publicKey);
    _keyPair = pair;
    _answers = server.watchLink(linkId).listen((answer) {
      if (answer != null) unawaited(_opened(answer));
    }, onError: (Object e) => debugPrint('waiting failed: $e'));
    _codeTimer = Timer(codeRefresh, () {
      if (_state is ViewerShowingCode) unawaited(_newCode().catchError((Object _) => _end(EndReason.failed)));
    });
    _set(ViewerShowingCode(WebLinkCode(linkId: linkId, publicKey: publicKey, label: label)));
  }

  Future<void> _opened(WebLinkAnswer answer) async {
    if (_state is! ViewerShowingCode) return;
    _codeTimer?.cancel();
    await _answers?.cancel();
    _answers = null;
    _set(const ViewerOpening());
    try {
      final bundle = await WebAccess.open(
        mine: _keyPair!,
        approverKey: answer.approverKey,
        box: answer.box,
        uid: answer.uid,
        linkId: _linkId!,
      );
      // The key pair has done its job.
      _keyPair = null;
      if (!_clock().isBefore(bundle.expires)) {
        await _end(EndReason.expired);
        return;
      }
      _bundle = bundle;
      _alive = server.sessionAlive(bundle.uid, _linkId!).listen((alive) {
        if (!alive) unawaited(_end(EndReason.removed));
      });
      _endTimer = Timer(bundle.expires.difference(_clock()), () => unawaited(_end(EndReason.expired)));
      await refresh();
    } on Object catch (e) {
      debugPrint('opening failed: $e');
      await _end(EndReason.failed);
    }
  }

  /// Reads the items again. Edits made on a phone since show up; new items
  /// need a new approval, since this browser only has the keys it was given.
  Future<void> refresh() async {
    final bundle = _bundle;
    if (bundle == null) return;
    final List<Memory> items = [];
    var hidden = 0;
    try {
      for (final r in await server.items(bundle.uid)) {
        if (r.deleted) continue;
        final key = bundle.itemKeys[r.id];
        final memory = key == null ? null : await _openItem(bundle.uid, key, r.id, r.version, r.box!);
        if (memory == null || memory.isArchived) {
          if (memory == null) hidden++;
          continue;
        }
        items.add(memory);
      }
    } on Object catch (e) {
      // Most likely the phone removed this session or it ran out.
      debugPrint('reading the vault failed: $e');
      if (_bundle == null) return;
      return _end(_clock().isBefore(bundle.expires) ? EndReason.removed : EndReason.expired);
    }
    if (_bundle == null) return;
    items.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    _set(ViewerOpen(items: items, expires: bundle.expires, hidden: hidden));
  }

  static Future<Memory?> _openItem(String uid, Uint8List key, String id, int version, Uint8List box) async {
    try {
      final content = await VaultCrypto.openItem(box, key, uid: uid, itemId: id, itemVersion: version);
      final memory = ItemSync.decode(content);
      return memory?.id == id ? memory : null;
    } on SealError {
      return null;
    }
  }

  Future<void> signOut() => _end(EndReason.signedOut);

  /// Drops every key and decrypted item, then tidies up the server.
  Future<void> _end(EndReason reason) async {
    if (_state is ViewerEnded) return;
    final linkId = _linkId, uid = _bundle?.uid;
    _codeTimer?.cancel();
    _endTimer?.cancel();
    await _answers?.cancel();
    await _alive?.cancel();
    _answers = null;
    _alive = null;
    _keyPair = null;
    _bundle = null;
    _linkId = null;
    _set(ViewerEnded(reason));
    if (linkId != null) await server.signOut(linkId, uid: uid);
  }

  @override
  void dispose() {
    _disposed = true;
    _codeTimer?.cancel();
    _endTimer?.cancel();
    _answers?.cancel();
    _alive?.cancel();
    _keyPair = null;
    _bundle = null;
    super.dispose();
  }
}
