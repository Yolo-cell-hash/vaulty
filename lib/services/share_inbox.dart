import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Something shared to Vaulty from another app: photos, PDFs, text, or a mix.
/// Everything in one share belongs to one item.
class Share {
  const Share({required this.id, this.text = '', this.files = const [], this.refused = const {}});

  final String id;
  final String text;
  final List<SharedFile> files;

  /// Why anything was left out, so the person can be told.
  final Set<ShareRefusal> refused;

  bool get isEmpty => text.isEmpty && files.isEmpty;

  /// The layout ShareActivity.kt and ShareBox.swift write: how long the header
  /// is (four bytes, largest first), the header as JSON, then every file in
  /// the header's order. Throws [FormatException] for anything else.
  factory Share.decode(String id, Uint8List contents) {
    if (contents.length < 4) throw const FormatException('Not a share');
    final headerEnd = 4 + ByteData.sublistView(contents).getUint32(0);
    if (headerEnd > contents.length) throw const FormatException('Share cut short');
    final header = jsonDecode(utf8.decode(contents.sublist(4, headerEnd)));
    if (header is! Map || header['version'] != 1) throw const FormatException('Unknown kind of share');
    final files = <SharedFile>[];
    var at = headerEnd;
    for (final f in (header['files'] as List? ?? const []).cast<Map>()) {
      final size = f['size'];
      if (size is! int || size <= 0 || size > contents.length - at) throw const FormatException('Share cut short');
      final type = f['type'];
      if (type is! String) throw const FormatException('Share without a type');
      files.add(SharedFile(type: type, name: f['name'] as String?, bytes: contents.sublist(at, at + size)));
      at += size;
    }
    return Share(
      id: id,
      text: (header['text'] as String? ?? '').trim(),
      files: files,
      refused: {for (final r in (header['refused'] as List? ?? const [])) ?ShareRefusal.values.asNameMap()[r]},
    );
  }

  /// What to tell the person about anything left out, or null.
  String? get notice => switch (refused) {
    _ when refused.isEmpty => null,
    _ when refused.contains(ShareRefusal.pdfTooBig) =>
      'A PDF over 10 MB was left out. That’s the most Vaulty can keep in one file.',
    _ when refused.contains(ShareRefusal.tooMany) => 'That was too much for one item, so some of it was left out.',
    _ => 'Something you shared couldn’t be opened, so it was left out.',
  };
}

class SharedFile {
  const SharedFile({required this.type, required this.bytes, this.name});

  /// `image/jpeg` or `application/pdf`. Photos arrive already made smaller.
  final String type;
  final String? name;
  final Uint8List bytes;

  bool get isPdf => type == 'application/pdf';
}

enum ShareRefusal { pdfTooBig, tooMany, unsupported, unreadable }

/// Things shared to Vaulty wait here, encrypted, until the vault is open.
///
/// The share sheet runs outside the app and its lock (ShareActivity on
/// Android, an extension of its own on iPhone), so all it can do is leave
/// things here. Adding them is the app's job, once it's unlocked.
class ShareInbox {
  const ShareInbox();

  /// Swapped in tests.
  static ShareInbox instance = const ShareInbox();

  static const _channel = MethodChannel('vaulty/share');

  /// Called when something arrives while the app is open. Android only: an
  /// iPhone leaves the app for the share sheet, so coming back is enough.
  void listen(VoidCallback? onArrived) => _channel.setMethodCallHandler(
    onArrived == null
        ? null
        : (call) async {
            if (call.method == 'arrived') onArrived();
          },
  );

  /// The oldest share waiting, or null. One that will never open is thrown
  /// away. One the phone can't read right now, because it's locked say, is
  /// passed over and kept.
  Future<Share?> next() async {
    for (final id in await waiting()) {
      try {
        final share = Share.decode(id, await read(id));
        if (!share.isEmpty) return share;
      } on PlatformException catch (e) {
        debugPrint('share not read: ${e.code} ${e.message}');
        if (e.code != 'BROKEN') continue;
      } on Object catch (e) {
        debugPrint('share not opened: ${e.runtimeType}');
      }
      await remove(id);
    }
    return null;
  }

  @protected
  Future<List<String>> waiting() async {
    try {
      return await _channel.invokeListMethod<String>('waiting') ?? const [];
    } on MissingPluginException {
      return const [];
    } on PlatformException catch (e) {
      debugPrint('share inbox unavailable: ${e.message}');
      return const [];
    }
  }

  @protected
  Future<Uint8List> read(String id) async =>
      await _channel.invokeMethod<Uint8List>('read', id) ?? (throw const FormatException('Empty share'));

  /// Added, or turned down: it's not offered again.
  Future<void> remove(String id) async {
    try {
      await _channel.invokeMethod<void>('remove', id);
    } on Object catch (e) {
      debugPrint('share not removed: ${e.runtimeType}');
    }
  }

  /// Everything waiting, when this phone's vault is erased.
  Future<void> clear() async {
    try {
      await _channel.invokeMethod<void>('clear');
    } on Object catch (e) {
      debugPrint('share inbox not cleared: ${e.runtimeType}');
    }
  }
}
