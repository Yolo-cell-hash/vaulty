import 'package:sqflite_sqlcipher/sqflite.dart';

import 'vault_database.dart';

/// Whose vault this phone holds, kept in the vault's own encrypted database
/// (`vault_meta`, schema v9). Items on a phone only ever go up to the account
/// that owns them: signing in as someone else over them would hand one
/// person's vault to another account.
abstract final class VaultOwner {
  static const _key = 'owner_uid';

  static Future<Database> get _db => VaultDatabase.instance;

  /// The account this vault belongs to; null for a vault made before
  /// accounts, or an empty one.
  static Future<String?> read() async {
    final rows = await (await _db).query('vault_meta', where: 'meta_key = ?', whereArgs: [_key]);
    return rows.isEmpty ? null : rows.first['meta_value'] as String;
  }

  static Future<void> claim(String uid) async => (await _db).insert('vault_meta', {
    'meta_key': _key,
    'meta_value': uid,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  /// The items stay but belong to no account, as before accounts: once the
  /// account is deleted, the next one to sign in takes them up.
  static Future<void> release() async => (await _db).delete('vault_meta', where: 'meta_key = ?', whereArgs: [_key]);

  /// Whether there's anything here to lose: items, archived or not, including
  /// one in its undo window.
  static Future<bool> holdsItems() async {
    final rows = await (await _db).rawQuery('SELECT EXISTS (SELECT 1 FROM memories) AS any_item');
    return rows.first['any_item'] == 1;
  }

  /// Whether [uid] may sign in over what's here: the vault is theirs, belongs
  /// to nobody yet, or is empty.
  static Future<bool> mayOpen(String uid) async {
    final owner = await read();
    return owner == null || owner == uid || !await holdsItems();
  }
}
