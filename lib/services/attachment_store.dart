import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../models/memory.dart';
import 'secure_keys.dart';

/// Photos are stored AES-256-GCM encrypted inside the app sandbox and only
/// ever decrypted into memory for display.
///
/// Each photo is `vault_media/<id>.vault` and the database keeps only that
/// file name. iOS gives the app a new folder on every install or update, so
/// a full path saved before an update no longer leads anywhere; the file
/// itself moves with the app and is always found by name.
class AttachmentStore {
  AttachmentStore._();

  static final _algo = AesGcm.with256bits();
  static SecretKey? _key;
  static final Map<String, Uint8List> _cache = {};

  static Future<SecretKey> _secret() async => _key ??= SecretKey(await SecureKeys.mediaKey());

  /// Where the app keeps its private files. Swapped in tests.
  @visibleForTesting
  static Future<Directory> Function() supportDirectory = getApplicationSupportDirectory;

  /// Uses [key] instead of the one in the keychain. For tests.
  @visibleForTesting
  static void useKeyForTesting(SecretKey? key) {
    _key = key;
    _cache.clear();
  }

  static Future<Directory> _dir() async {
    final base = await supportDirectory();
    final dir = Directory(p.join(base.path, 'vault_media'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// The name stored for a photo: just its file, never a full path.
  static String storedName(String id) => '$id.vault';

  /// The photo's file in this install's media folder. [stored] may be an
  /// old full path from before an app update; only its file name counts.
  static Future<File> fileOf(String stored) async => File(p.join((await _dir()).path, p.basename(stored)));

  /// Encrypts [source] into the vault and deletes the plaintext original.
  static Future<Attachment> importFile(File source, {String mimeType = 'image/jpeg'}) async {
    final bytes = await source.readAsBytes();
    final box = await _algo.encrypt(bytes, secretKey: await _secret());
    final id = const Uuid().v4();
    final out = await fileOf(storedName(id));
    await out.writeAsBytes(box.concatenation(), flush: true);
    _cache[storedName(id)] = bytes;
    try {
      await source.delete();
    } catch (_) {
      // Picker temp files may already be gone; nothing sensitive is left behind.
    }
    return Attachment(id: id, filePath: storedName(id), mimeType: mimeType);
  }

  /// Encrypts in-memory bytes (e.g. a photo from a restored backup). A photo
  /// synced from another phone keeps its [id], which names it on every phone.
  static Future<Attachment> importBytes(Uint8List bytes, {String mimeType = 'image/jpeg', String? id}) async {
    final box = await _algo.encrypt(bytes, secretKey: await _secret());
    id ??= const Uuid().v4();
    final out = await fileOf(storedName(id));
    await out.writeAsBytes(box.concatenation(), flush: true);
    return Attachment(id: id, filePath: storedName(id), mimeType: mimeType);
  }

  static Future<Uint8List> read(Attachment a) async {
    if (a.isPending) throw StateError('Photo ${a.id} hasn’t arrived on this phone yet');
    final name = p.basename(a.filePath);
    final cached = _cache[name];
    if (cached != null) return cached;
    final data = await (await fileOf(name)).readAsBytes();
    final box = SecretBox.fromConcatenation(
      data,
      nonceLength: _algo.nonceLength,
      macLength: _algo.macAlgorithm.macLength,
    );
    final clear = Uint8List.fromList(await _algo.decrypt(box, secretKey: await _secret()));
    if (_cache.length > 24) _cache.remove(_cache.keys.first);
    _cache[name] = clear;
    return clear;
  }

  static Future<void> remove(Attachment a) async {
    if (a.isPending) return;
    final name = p.basename(a.filePath);
    _cache.remove(name);
    final f = await fileOf(name);
    if (await f.exists()) await f.delete();
  }

  static void clearCache() => _cache.clear();

  static Future<void> wipe() async {
    _cache.clear();
    _key = null;
    final dir = await _dir();
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
