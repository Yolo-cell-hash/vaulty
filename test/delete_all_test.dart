import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/sync_ledger.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/data/vault_owner.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/models/people_groups.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/services/vault_setup.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/state/sync_state.dart';
import 'package:vaulty/state/vault_state.dart';

import 'support/sync_fakes.dart';

/// You → Delete all memories deletes every memory, photo, person and group
/// here, and through sync on the other phones and in the account, while the
/// account, keys and settings stay. Delete account erases the phone too.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  const uid = 'u1';
  late _Auth auth;
  late _Sync sync;
  late ProviderContainer container;
  late Directory files;
  late Uint8List vaultKey;

  Future<Database> open() => databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: VaultDatabase.schemaVersion,
      onConfigure: VaultDatabase.onConfigure,
      onCreate: VaultDatabase.onCreate,
      onUpgrade: VaultDatabase.onUpgrade,
      onOpen: VaultDatabase.onOpen,
    ),
  );

  Future<int> count(String table) async =>
      (await (await VaultDatabase.instance).rawQuery('SELECT COUNT(*) AS n FROM $table')).first['n'] as int;

  List<FileSystemEntity> photoFiles() {
    final media = Directory('${files.path}/vault_media');
    return media.existsSync() ? media.listSync() : const [];
  }

  Memory item(String id, {List<Tag> tags = const [], List<Attachment> attachments = const []}) => Memory(
    id: id,
    title: 'Item $id',
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
    tags: tags,
    attachments: attachments,
  );

  VaultNotifier vault() => container.read(vaultProvider.notifier);

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    VaultDatabase.useForTesting(await open(), reopen: open);
    files = Directory.systemTemp.createTempSync('vaulty_delete_all');
    AttachmentStore.supportDirectory = () async => files;
    AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
    initialSettings = const AppSettings(onboarded: true, name: 'Sam', owner: uid);
    auth = _Auth()..signedIn = const Account(uid: uid, method: SignInMethod.google, email: 'sam@example.com');
    AccountNotifier.auth = auth;
    vaultKey = VaultCrypto.newKey();
    await VaultKeyStore.saveDeviceKey(uid, vaultKey);
    sync = _Sync();
    container = ProviderContainer(overrides: [itemSyncProvider.overrideWith(() => sync)]);
    addTearDown(() async {
      container.dispose();
      (await VaultDatabase.instance).close();
      AccountNotifier.auth = const FirebaseAccountAuth();
      AttachmentStore.useKeyForTesting(null);
      files.deleteSync(recursive: true);
    });
    expect((await container.read(accountProvider.future))?.uid, uid);
    await VaultOwner.claim(uid);
    await container.read(vaultProvider.future);
  });

  /// A vault with a bit of everything: a memory with a person, a tag and a
  /// photo, an archived one, a person added with a photo, and a group.
  Future<void> fill() async {
    const raj = Tag(id: 't-raj', name: 'Raj', kind: TagKind.person);
    const docs = Tag(id: 't-docs', name: 'Docs', kind: TagKind.tag);
    final photo = await AttachmentStore.importBytes(Uint8List.fromList([1, 2, 3]));
    await vault().save(item('a', tags: [raj, docs], attachments: [photo]));
    await vault().save(item('b'));
    await vault().setArchived('b', true);
    await vault().save(item('c'));
    final group = await vault().addGroup('Family');
    final mom = await vault().addPerson(
      'Mom',
      photo: await AttachmentStore.importBytes(Uint8List.fromList([4, 5, 6])),
      groups: {group.id},
    );
    expect(mom.isPerson, isTrue);
    expect(container.read(groupsProvider), hasLength(1));
    expect(photoFiles(), hasLength(2));
  }

  /// One real sync pass against [server], through the vault notifier.
  Future<SyncResult> pass(FakeItemServer server) => ItemSync(
    server: server,
    local: _VaultLocal(vault()),
    ledger: const DbSyncLedger(),
    vaultKey: (_) async => vaultKey,
  ).sync(uid);

  group('Delete all memories', () {
    test('leaves no memories, people, tags, groups or photo files, and keeps the ledger and owner', () async {
      await fill();
      final server = FakeItemServer();
      await pass(server);
      final synced = (await const DbSyncLedger().entries(uid)).keys.toSet();
      expect(synced, hasLength(5), reason: "3 memories, a person's profile and a group item");

      expect(await vault().deleteAll(), isTrue);

      expect(await count('memories'), 0);
      expect(await count('tags'), 0);
      expect(await count('memory_tags'), 0);
      expect(await count('memory_attachments'), 0);
      expect(await vault().snapshot(), isEmpty);
      expect(container.read(vaultProvider).value, isEmpty);
      expect(container.read(groupsProvider), isEmpty);
      expect(container.read(profilesProvider), isEmpty);
      expect(photoFiles(), isEmpty);
      // What lets sync tell the other phones, and keeps this phone approved.
      expect((await const DbSyncLedger().entries(uid)).keys.toSet(), synced);
      expect(await VaultOwner.read(), uid);
      expect(await VaultKeyStore.deviceKey(uid), isNotNull);
      expect(container.read(settingsProvider).name, 'Sam');
      expect(container.read(accountProvider).value?.uid, uid);
      expect(sync.nowCalls, 1, reason: 'sends the deletes straight away');
    });

    test('the deletes count as unsynced, and the next pass sends a deletion marker for each', () async {
      await fill();
      final server = FakeItemServer();
      await pass(server);
      expect(server.stored[uid]!.values.where((r) => !r.deleted), hasLength(5));

      await vault().deleteAll();
      expect(
        ItemSync.pending(mine: await vault().syncSnapshot(), known: await const DbSyncLedger().entries(uid)),
        5,
      );

      final result = await pass(server);
      expect(result.deletedThere, 5);
      expect(server.stored[uid]!.values.every((r) => r.deleted), isTrue);
      expect(await const DbSyncLedger().entries(uid), isEmpty);
      expect(
        ItemSync.pending(mine: await vault().syncSnapshot(), known: await const DbSyncLedger().entries(uid)),
        0,
      );
    });

    test('another phone on the account empties too, and keeps nothing to restore', () async {
      await fill();
      final server = FakeItemServer();
      await pass(server);
      final other = FakePhone(server, vaultKey, name: 'iPhone');
      await other.syncer().sync(uid);
      expect(other.mine, hasLength(5));

      await vault().deleteAll();
      await pass(server);
      await other.syncer().sync(uid);

      expect(other.mine, isEmpty);
      await pass(server);
      expect(await vault().snapshot(), isEmpty, reason: 'nothing comes back from the account');
    });

    test('an item in its undo window goes too, and a late undo brings nothing back', () async {
      await fill();
      final server = FakeItemServer();
      await pass(server);
      await vault().delete((await vault().snapshot()).firstWhere((m) => m.id == 'c'));
      expect(vault().deletesPending, isTrue);

      await vault().deleteAll();
      expect(vault().deletesPending, isFalse);
      await vault().undoDelete('c');

      expect(await count('memories'), 0);
      expect(container.read(vaultProvider).value, isEmpty);
      await pass(server);
      expect(server.stored[uid]!['c']!.deleted, isTrue);
    });

    test('offline it deletes here and says the rest follows', () async {
      await fill();
      sync.failNext = true;

      expect(await vault().deleteAll(), isFalse);
      expect(await count('memories'), 0);
    });

    test('says the rest follows when changes are still waiting to go up', () async {
      await fill();
      sync.unsyncedCount = 3;

      expect(await vault().deleteAll(), isFalse);
    });

    test('is refused while the vault is read-only', () async {
      await fill();
      container.read(readOnlyProvider.notifier).set(true);

      await expectLater(vault().deleteAll(), throwsA(isA<ReadOnlyVault>()));
      expect(await count('memories'), 5);
      expect(photoFiles(), hasLength(2));
    });

    test('is refused on a phone that hasn’t unlocked the vault', () async {
      await fill();
      await VaultKeyStore.forgetDeviceKey(uid);
      container.invalidate(vaultUnlockedProvider);
      expect(await container.read(vaultUnlockedProvider.future), isFalse);

      await expectLater(
        vault().deleteAll(),
        throwsA(isA<AccountError>().having((e) => e.message, 'message', VaultSetup.lockedMessage)),
      );
      expect(await count('memories'), 5);
      expect(sync.nowCalls, 0);
    });
  });

  group('Delete account', () {
    test('erases the phone afterwards and returns to sign-in', () async {
      await fill();

      expect(await container.read(accountProvider.notifier).delete(), isTrue);

      expect(container.read(accountProvider).value, isNull);
      expect(await count('memories'), 0);
      expect(await vault().snapshot(), isEmpty);
      expect(photoFiles(), isEmpty);
      expect(await VaultOwner.read(), isNull);
      expect(await VaultKeyStore.deviceKey(uid), isNull);
      final settings = container.read(settingsProvider);
      expect(settings.onboarded, isFalse);
      expect(settings.signedOut, isTrue);
      expect(settings.name, 'Sam', reason: 'the phone’s own settings stay, as at sign-out');
    });

    test('a different account signing in afterwards starts empty', () async {
      await fill();
      await container.read(accountProvider.notifier).delete();

      expect(await VaultOwner.mayOpen('u2'), isTrue);
      expect(await vault().snapshot(), isEmpty);
    });

    test('a cancelled delete erases nothing', () async {
      await fill();
      auth.deleteResult = false;

      expect(await container.read(accountProvider.notifier).delete(), isFalse);

      expect(await count('memories'), 5);
      expect(photoFiles(), hasLength(2));
      expect(await VaultKeyStore.deviceKey(uid), isNotNull);
      expect(container.read(settingsProvider).onboarded, isTrue);
    });

    test('a failed delete erases nothing', () async {
      await fill();
      auth.deleteError = const AccountError('Couldn’t reach Vaulty. Check your connection and try again.');

      await expectLater(container.read(accountProvider.notifier).delete(), throwsA(isA<AccountError>()));

      expect(await count('memories'), 5);
      expect(photoFiles(), hasLength(2));
      expect(await VaultOwner.read(), uid);
      expect(container.read(settingsProvider).onboarded, isTrue);
    });
  });
}

class _Auth implements AccountAuth {
  Account? signedIn;
  bool deleteResult = true;
  AccountError? deleteError;

  @override
  Future<Account?> current() async => signedIn;

  @override
  Future<Account?> signIn(SignInMethod method) async => signedIn;

  @override
  Future<void> signOut() async => signedIn = null;

  @override
  Future<bool> deleteAccount({
    Future<void> Function(String uid)? beforeDelete,
    Future<String?> Function()? password,
  }) async {
    final error = deleteError;
    if (error != null) throw error;
    if (deleteResult) signedIn = null;
    return deleteResult;
  }
}

/// Sync, counted rather than run. The tests run passes themselves.
class _Sync extends ItemSyncNotifier {
  var nowCalls = 0;
  var unsyncedCount = 0;
  var failNext = false;

  @override
  Future<SyncResult?> now() async {
    nowCalls++;
    if (failNext) {
      failNext = false;
      state = const SyncStatus(error: 'Some changes will sync next time you’re online.');
    } else {
      state = const SyncStatus();
    }
    return null;
  }

  @override
  void soon() {}

  @override
  void resumed() {}

  @override
  Future<int> unsynced(String uid) async => unsyncedCount;
}

/// This phone's side of a real sync pass: the vault notifier.
class _VaultLocal implements SyncLocal {
  const _VaultLocal(this.vault);
  final VaultNotifier vault;

  @override
  Future<List<Memory>> items() => vault.syncSnapshot();

  @override
  Future<Map<String, ConflictMark>> conflicts() async => const {};

  @override
  Future<Set<String>> apply({
    required List<Memory> changed,
    required List<String> removed,
    required Map<String, ConflictMark?> marks,
    required Map<String, DateTime?> seen,
  }) => vault.applySynced(changed: changed, removed: removed, marks: marks, seen: seen);
}
