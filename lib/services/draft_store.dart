import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'analytics.dart' show CaptureSource;
import 'attachment_store.dart';

typedef TypedDraft = ({String text, CaptureSource source});

/// What was being typed into "Type it" when the app went to the background,
/// as the phone may close it there (#109). Encrypted like the photos: what
/// people type is what the vault is for. It's gone once the text is saved or
/// thrown away.
abstract final class DraftStore {
  /// Where the app keeps its private files. Swapped in tests.
  @visibleForTesting
  static Future<Directory> Function() supportDirectory = getApplicationSupportDirectory;

  static Future<File> _file() async => File(p.join((await supportDirectory()).path, 'typed.draft'));

  /// One at a time and in order, so a draft that's still being written can't
  /// come back after it was cleared.
  static Future<void> _last = Future.value();

  /// A widget test's clock stops with the test, and what waits on it with it.
  @visibleForTesting
  static void forgetTurns() => _last = Future.value();

  static Future<T?> _inTurn<T>(Future<T?> Function() job) {
    final turn = _last.then((_) async {
      try {
        return await job();
      } on Object catch (e) {
        debugPrint('draft skipped: $e');
        return null;
      }
    });
    _last = turn.then((_) {});
    return turn;
  }

  static Future<void> save(TypedDraft draft) => _inTurn<void>(() async {
    final clear = utf8.encode(jsonEncode({'text': draft.text, 'source': draft.source.name}));
    final file = await _file();
    final part = File('${file.path}.part');
    await part.writeAsBytes(await AttachmentStore.seal(clear), flush: true);
    await part.rename(file.path);
  });

  static Future<TypedDraft?> load() => _inTurn(() async {
    final file = await _file();
    if (!await file.exists()) return null;
    try {
      final json = jsonDecode(utf8.decode(await AttachmentStore.unseal(await file.readAsBytes())));
      final text = (json as Map)['text'] as String;
      final source = CaptureSource.values.asNameMap()[json['source']] ?? CaptureSource.typed;
      return text.trim().isEmpty ? null : (text: text, source: source);
    } on Object {
      // Never to be read again: its key is gone, or it's damaged.
      await file.delete();
      rethrow;
    }
  });

  static Future<void> clear() => _inTurn<void>(() async {
    final file = await _file();
    for (final f in [file, File('${file.path}.part')]) {
      if (await f.exists()) await f.delete();
    }
  });
}
