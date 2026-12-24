import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// The readable copies that the photo and file pickers leave in the app's
/// temporary folder. Vaulty keeps an encrypted copy of its own, so every other
/// one goes: right after a pick, when the app starts, and when the vault is
/// erased from this phone.
///
/// Asked for a smaller photo, Android's picker first copies the original to
/// `<uuid>/<name>`, then hands over a second file, `scaled_<name>`. Deleting
/// the one handed over leaves the original behind (#106).
abstract final class PickedFiles {
  /// Where the pickers put their copies. iOS's is the system's own temporary
  /// folder, which isn't the one path_provider calls that. Swapped in tests:
  /// on a computer that folder is shared with everything else on it.
  @visibleForTesting
  static Future<Directory?> Function() folder = _phonesFolder;

  static Future<Directory?> _phonesFolder() async => Platform.isAndroid
      ? await getTemporaryDirectory()
      : Platform.isIOS
      ? Directory.systemTemp
      : null;

  static const _uuid = '[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}';

  /// The names image_picker and file_picker use on Android and iOS, and
  /// nothing else that may be in the folder.
  static final _theirs = RegExp(
    '^(?:'
    '$_uuid' // Android: the folder with a picked photo as it was.
    '|scaled_.*' // Android: that photo, or one from the camera, made smaller.
    '|$_uuid\\d*\\.(?:jpg|mp4)' // Android: straight from the camera.
    '|image_picker_.*' // iOS: a photo.
    '|file_picker|flutter_file_picker' // Android, iOS: a PDF.
    r')$',
  );

  /// Photos picked but not in the vault yet. They stay.
  static final _inUse = <String>{};

  /// Keeps [file] until [discard], and clears whatever else came with it.
  static Future<File> take(File file) async {
    _inUse.add(file.path);
    await clear();
    return file;
  }

  /// Deletes a picked file: it's in the vault, or nothing will take it there.
  static Future<void> discard(File file) async {
    _inUse.remove(file.path);
    try {
      if (await file.exists()) await file.delete();
    } on Object catch (e) {
      debugPrint('picked file not deleted: $e'); // The next [clear] tries again.
    }
  }

  /// Deletes the pickers' leftovers. With [all], those still in use too.
  static Future<void> clear({bool all = false}) async {
    if (all) _inUse.clear();
    try {
      final dir = await folder();
      if (dir == null || !await dir.exists()) return;
      // By name: iOS spells the same folder with and without `/private`.
      final keep = {
        for (final f in _inUse) ...[p.basename(f), p.basename(p.dirname(f))],
      };
      await for (final f in dir.list(followLinks: false)) {
        final name = p.basename(f.path);
        if (!_theirs.hasMatch(name) || keep.contains(name)) continue;
        try {
          await f.delete(recursive: true);
        } on Object catch (e) {
          debugPrint('picked file not deleted: $e');
        }
      }
    } on Object catch (e) {
      debugPrint('picked files not cleared: $e');
    }
  }
}
