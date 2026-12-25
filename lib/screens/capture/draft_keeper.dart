import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../services/draft_store.dart';

/// Keeps what one screen holds unsaved, for when the phone closes the app or
/// something else closes the screen, such as a tapped reminder (#118, #119).
class DraftKeeper {
  /// [id] is that of a draft this screen was opened with. [unsaved] gives what
  /// would be lost by closing now, or null when nothing would.
  DraftKeeper({String? id, required this.unsaved}) : _id = id ?? DraftStore.newId() {
    _lifecycle = AppLifecycleListener(onHide: keep);
  }

  final String _id;
  final TypedDraft? Function(String id) unsaved;
  late final AppLifecycleListener _lifecycle;

  /// The draft isn't this screen's any more.
  bool _done = false;

  Timer? _soon;

  /// Something was typed or changed. It's kept at the next pause, as iOS can
  /// freeze the app before a draft that's only begun on the way out is written.
  void changed() {
    if (_done) return;
    _soon?.cancel();
    _soon = Timer(const Duration(milliseconds: 500), keep);
  }

  /// Now, without waiting for a pause.
  Future<void> keep() async {
    _soon?.cancel();
    if (_done) return;
    final draft = unsaved(_id);
    await (draft == null ? DraftStore.clear(_id) : DraftStore.save(draft));
  }

  /// Saved or thrown away. At once, not when the screen is gone: "Type it" can
  /// be opened again before that.
  void finish() {
    _done = true;
    _soon?.cancel();
    unawaited(DraftStore.clear(_id));
  }

  /// For the next screen, which keeps the same draft from here on.
  String handOver() {
    _done = true;
    _soon?.cancel();
    return _id;
  }

  /// Call it while the text can still be read.
  void dispose() {
    _lifecycle.dispose();
    unawaited(keep());
  }
}
