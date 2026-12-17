import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/attachment_store.dart';

/// Photos must survive iOS moving the app's folder on every install or
/// update (GitHub #50): they're stored and found by file name, never by a
/// full path saved before the move.
void main() {
  late Directory root;
  late Directory install;

  /// Simulates an app update: the whole folder moves, as iOS does.
  Future<void> moveInstall() async {
    final moved = Directory(p.join(root.path, 'install-${DateTime.now().microsecondsSinceEpoch}'));
    install = await install.rename(moved.path);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('vaulty_media_test');
    install = await Directory(p.join(root.path, 'install-a')).create();
    AttachmentStore.supportDirectory = () async => install;
    AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
  });

  tearDown(() async {
    AttachmentStore.useKeyForTesting(null);
    try {
      await root.delete(recursive: true);
    } on Object {
      // Temp dirs are cleaned by the OS.
    }
  });

  final photo = Uint8List.fromList(List.generate(64, (i) => i));

  test('a photo is stored by file name, not by full path', () async {
    final a = await AttachmentStore.importBytes(photo, id: 'p1');
    expect(a.filePath, 'p1.vault');
    expect(File(p.join(install.path, 'vault_media', 'p1.vault')).existsSync(), isTrue);
  });

  test('a photo still opens after the app folder moves', () async {
    final a = await AttachmentStore.importBytes(photo, id: 'p1');
    await moveInstall();
    AttachmentStore.clearCache();

    expect(await AttachmentStore.read(a), photo);
  });

  test('a full path saved before an update still finds the photo', () async {
    final before = install.path;
    await AttachmentStore.importBytes(photo, id: 'p1');
    final old = Attachment(id: 'p1', filePath: p.join(before, 'vault_media', 'p1.vault'), mimeType: 'image/jpeg');
    await moveInstall();
    AttachmentStore.clearCache();

    expect(await AttachmentStore.read(old), photo);

    await AttachmentStore.remove(old);
    expect(File(p.join(install.path, 'vault_media', 'p1.vault')).existsSync(), isFalse);
  });

  group('database', () {
    sqfliteFfiInit();
    final factory = databaseFactoryFfi;

    test('v8 trims stored full paths down to file names', () async {
      final path = p.join(root.path, 'vault.db');
      final v7 = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 7,
          onConfigure: VaultDatabase.onConfigure,
          onCreate: (db, _) async {
            await VaultDatabase.createV1(db);
            await VaultDatabase.onUpgrade(db, 1, 7);
          },
        ),
      );
      await v7.insert('memories', {'id': 'm', 'title': 'Car insurance'});
      await v7.insert('memory_attachments', {
        'id': 'p1',
        'memory_id': 'm',
        'file_path': '/var/mobile/Containers/Data/Application/A078/Library/Application Support/vault_media/p1.vault',
        'mime_type': 'image/jpeg',
      });
      await v7.insert('memory_attachments', {
        'id': 'p2',
        'memory_id': 'm',
        'file_path': 'p2.vault',
        'mime_type': 'image/jpeg',
      });
      await v7.close();

      final db = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: VaultDatabase.schemaVersion,
          onConfigure: VaultDatabase.onConfigure,
          onCreate: VaultDatabase.onCreate,
          onUpgrade: VaultDatabase.onUpgrade,
        ),
      );
      final rows = await db.query('memory_attachments', orderBy: 'id');
      expect([for (final r in rows) r['file_path']], ['p1.vault', 'p2.vault']);
      await db.close();
    });

    test('purging an expired delete removes its photo from the moved folder', () async {
      final before = install.path;
      await AttachmentStore.importBytes(photo, id: 'p1');
      final path = p.join(root.path, 'purge.db');
      final db = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: VaultDatabase.schemaVersion,
          onConfigure: VaultDatabase.onConfigure,
          onCreate: VaultDatabase.onCreate,
          onUpgrade: VaultDatabase.onUpgrade,
        ),
      );
      await db.insert('memories', {'id': 'm', 'title': 'Old', 'deleted_at': '2020-01-01T00:00:00Z'});
      await db.insert('memory_attachments', {
        'id': 'p1',
        'memory_id': 'm',
        'file_path': p.join(before, 'vault_media', 'p1.vault'),
        'mime_type': 'image/jpeg',
      });
      await db.close();
      await moveInstall();

      final reopened = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(version: VaultDatabase.schemaVersion, onOpen: VaultDatabase.onOpen),
      );
      expect(File(p.join(install.path, 'vault_media', 'p1.vault')).existsSync(), isFalse);
      await reopened.close();
    });
  });
}
