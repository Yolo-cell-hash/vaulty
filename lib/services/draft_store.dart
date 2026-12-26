import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/memory.dart';
import 'analytics.dart' show CaptureSource;
import 'attachment_store.dart';
import 'memory_json.dart';

/// Something typed into "Type it" that isn't saved yet.
@immutable
class TypedDraft {
  const TypedDraft({required this.id, this.itemId, this.text = '', this.source = CaptureSource.typed, this.item});

  /// Names its file, so each screen only ever touches its own.
  final String id;

  /// The id [text] is to be saved under, to tell whether it already was.
  final String? itemId;

  final String text;
  final CaptureSource source;

  /// The item as it stood in the editor, once "Edit details" was tapped.
  final Memory? item;
}

/// What was being typed into "Type it" when the app went to the background,
/// as the phone may close it there (#109). Encrypted like the photos: what
/// people type is what the vault is for. It's gone once the text is saved or
/// thrown away.
abstract final class DraftStore {
  /// Where the app keeps its private files. Swapped in tests.
  @visibleForTesting
  static Future<Directory> Function() supportDirectory = getApplicationSupportDirectory;

  static const _end = '.draft';

  static String newId() => 'typed-${DateTime.now().microsecondsSinceEpoch}';

  static Future<File> _file(String id) async => File(p.join((await supportDirectory()).path, '$id$_end'));

  /// One at a time and in order, so a draft that's still being written can't
  /// come back after it was cleared.
  static Future<void> _last = Future.value();

  static var _unfinished = <Object>{};

  /// Whether a draft is still being written, read or cleared.
  @visibleForTesting
  static bool get busy => _unfinished.isNotEmpty;

  /// A widget test's clock stops with the test, and what waits on it with it.
  @visibleForTesting
  static void forgetTurns() {
    _last = Future.value();
    _unfinished = {};
  }

  static Future<T?> _inTurn<T>(Future<T?> Function() job) {
    final unfinished = _unfinished, me = Object();
    unfinished.add(me);
    final turn = _last.then((_) async {
      try {
        return await job();
      } on Object catch (e) {
        debugPrint('draft skipped: $e');
        return null;
      } finally {
        unfinished.remove(me);
      }
    });
    _last = turn.then((_) {});
    return turn;
  }

  static Future<void> save(TypedDraft draft) => _inTurn<void>(() async {
    final item = draft.item;
    final clear = utf8.encode(
      jsonEncode({
        'text': draft.text,
        'source': draft.source.name,
        'itemId': ?draft.itemId,
        if (item != null) ...{
          'item': MemoryJson.toJson(item, {for (final a in item.attachments) a.id}),
          // Where the photos and PDFs added in the editor are on this phone.
          'files': {for (final a in item.attachments) a.id: a.filePath},
        },
      }),
    );
    final file = await _file(draft.id);
    final part = File('${file.path}.part');
    await part.writeAsBytes(await AttachmentStore.seal(clear), flush: true);
    await part.rename(file.path);
  });

  /// The one kept last, if any is waiting. One whose item is in the vault, as
  /// [saved] tells, is dropped: the app was closed between saving and clearing.
  static Future<TypedDraft?> load({Future<bool> Function(String itemId)? saved}) => _inTurn(() async {
    final waiting = [
      for (final f in await _all())
        if (f.path.endsWith(_end)) (f, f.lastModifiedSync()),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    for (final (file, _) in waiting) {
      TypedDraft? draft;
      try {
        draft = _read(p.basenameWithoutExtension(file.path), await AttachmentStore.unseal(await file.readAsBytes()));
      } on PlatformException {
        // The key store didn't answer. It may next time.
        rethrow;
      } on Object catch (e) {
        debugPrint('draft unreadable: ${e.runtimeType}');
      }
      final itemId = draft?.item?.id ?? draft?.itemId;
      if (draft != null && !(itemId != null && saved != null && await saved(itemId))) return draft;
      // Saved, or never to be read again: its key is gone, or it's damaged.
      await file.delete();
    }
    return null;
  });

  static TypedDraft? _read(String id, Uint8List clear) {
    final json = jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
    final text = json['text'] as String, item = json['item'] as Map<String, dynamic>?;
    if (text.trim().isEmpty && item == null) return null;
    return TypedDraft(
      id: id,
      itemId: json['itemId'] as String?,
      text: text,
      source: CaptureSource.values.asNameMap()[json['source']] ?? CaptureSource.typed,
      item: item == null ? null : _itemFrom(item, json['files'] as Map<String, dynamic>),
    );
  }

  static Memory _itemFrom(Map<String, dynamic> json, Map<String, dynamic> files) {
    final item = MemoryJson.fromJson(json);
    return item.copyWith(
      attachments: [
        for (final a in item.attachments)
          Attachment(id: a.id, filePath: files[a.id] as String, mimeType: a.mimeType, name: a.name),
      ],
    );
  }

  static Future<List<File>> _all() async {
    final dir = await supportDirectory();
    if (!await dir.exists()) return const [];
    return [
      await for (final f in dir.list())
        if (f is File && _name.hasMatch(p.basename(f.path))) f,
    ];
  }

  /// `typed.draft` is from before each screen had its own.
  static final _name = RegExp(r'^typed(-\d+)?\.draft(\.part)?$');

  static Future<void> clear(String id) => _inTurn<void>(() async {
    final file = await _file(id);
    for (final f in [file, File('${file.path}.part')]) {
      if (await f.exists()) await f.delete();
    }
  });

  /// Everything, when the vault is erased from this phone.
  static Future<void> wipe() => _inTurn<void>(() async {
    for (final f in await _all()) {
      try {
        await f.delete();
      } on Object catch (e) {
        debugPrint('draft not erased: $e'); // The others still have to go.
      }
    }
  });
}
