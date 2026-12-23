import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../models/memory.dart';
import 'item_server.dart';
import 'memory_json.dart';
import 'photo_sync.dart';
import 'vault_keys.dart';

/// Encrypted sync of items to the account (phase 1 of the online plan).
///
/// Every item is sealed on the phone before it leaves (KEYS.md): its content
/// under its own random item key, with the item id and version in the
/// associated data, and the item key under the vault key. The server keeps
/// both boxes and a version number, nothing it can read.
///
/// One pass compares three things for each item: this phone's copy, the
/// server's, and the ledger, which remembers the version this phone last
/// agreed with the server. The ledger is what tells a delete on this phone
/// apart from an item another phone added, and an edit here from an edit
/// there. Where both phones changed an item since they last agreed, nothing is
/// thrown away: the server's copy keeps the item, and this phone's copy
/// becomes a new item marked as a conflict copy, which goes up like any other
/// so every phone shows both until the person picks (phase 2).
///
/// Photos: each item's box also names its photos, with each photo's own key
/// (photo_sync.dart). Only photos already uploaded are named. When the two
/// sides name different photos, [PhotoMerge] keeps both sides' additions and
/// removals, whichever side's text wins. A conflict copy starts without
/// photos; they stay with the original.
class ItemSync {
  ItemSync({
    required this.server,
    required this.local,
    required this.ledger,
    this.photos,
    Future<Uint8List?> Function(String)? vaultKey,
    String Function()? newId,
    DateTime Function()? clock,
  }) : _vaultKey = vaultKey ?? VaultKeyStore.deviceKey,
       _newId = newId ?? const Uuid().v4,
       _clock = clock ?? DateTime.now;

  final ItemServer server;
  final SyncLocal local;
  final SyncLedger ledger;

  /// The photo ledger. Without it, items keep whatever photos each side
  /// already has and the server's photo lists pass through untouched.
  final PhotoLedger? photos;
  final Future<Uint8List?> Function(String uid) _vaultKey;
  final String Function() _newId;
  final DateTime Function() _clock;

  /// Content format inside an item box. A later format can be told apart.
  static const contentFormat = 1;

  /// Largest content box sent; firestore.rules has the same limit.
  static const maxBox = 256 * 1024;

  /// Brings the server and this phone into step for account [uid]. Throws
  /// [StateError] when this phone doesn't hold the vault key.
  ///
  /// [remote] is the change feed's latest reading from the server, which saves
  /// reading every item again; without it the pass reads them itself.
  Future<SyncResult> sync(String uid, {List<RemoteItem>? remote}) async {
    final vaultKey = await _vaultKey(uid);
    if (vaultKey == null) throw StateError('No vault key on this phone');
    var result = await _pass(uid, vaultKey, remote);
    // Another phone wrote an item between our read and our write: read again
    // from the server (the feed may be behind) and go once more, which picks
    // its copy up, as a conflict copy if this phone changed it too.
    if (result.conflicts > 0) result = result.then(await _pass(uid, vaultKey, null));
    return result;
  }

  Future<SyncResult> _pass(String uid, Uint8List vaultKey, List<RemoteItem>? given) async {
    final known = await ledger.entries(uid);
    var remote = {for (final r in given ?? await server.items(uid)) r.id: r};
    // A feed reading older than what this phone last agreed (from before our
    // own write reached the listener): read the server instead.
    if (given != null && remote.values.any((r) => r.version < (known[r.id]?.version ?? 0))) {
      remote = {for (final r in await server.items(uid)) r.id: r};
    }
    final mine = {for (final m in await local.items()) m.id: m};
    final marks = await local.conflicts();
    final records = await photos?.entries(uid);
    // Photo ids the agreed server copy of each item names, as the photo
    // ledger remembers them.
    final listedFor = <String, Set<String>>{};
    for (final p in records?.values ?? const <PhotoRecord>[]) {
      if (p.listed) (listedFor[p.itemId] ??= {}).add(p.id);
    }

    var uploaded = 0, deletedThere = 0, unreadable = 0, tooLarge = 0, conflicts = 0, copies = 0;
    final changed = <Memory>[];
    final removed = <String>[];
    final marksOut = <String, ConflictMark?>{};
    final seen = <String, DateTime?>{};
    final agreed = <String, LedgerEntry?>{};
    // Photo ids each item's server copy names once this pass is done.
    final onServer = <String, Set<String>>{};
    // Each item's photo list as agreed with the server, for the photo ledger.
    final photosAgreed = <String, ({List<PhotoRef> listing, List<Attachment> local})>{};
    // Photos whose item came back from a tombstone: their files may be gone.
    final reupload = <String>{};

    ({List<PhotoRef> listing, List<Attachment> local}) mergePhotos(List<PhotoRef> remote, List<Attachment> mine) =>
        records == null
        ? (listing: remote, local: mine)
        : PhotoMerge.merge(remote: remote, local: mine, records: records);

    List<PhotoRef> listable(List<Attachment> mine) => records == null ? const [] : PhotoMerge.listable(mine, records);

    Future<bool> upload(
      Memory m,
      RemoteItem? previous,
      Uint8List? itemKey,
      ConflictMark? mark,
      List<PhotoRef> listing,
    ) async {
      final version = (previous?.version ?? 0) + 1;
      final key = itemKey ?? VaultCrypto.newKey();
      final box = await VaultCrypto.sealItem(
        encode(m, conflict: mark, photos: listing),
        key,
        uid: uid,
        itemId: m.id,
        itemVersion: version,
      );
      if (box.length > maxBox) {
        tooLarge++;
        return false;
      }
      final item = RemoteItem(
        id: m.id,
        version: version,
        keyBox: await VaultCrypto.sealItemKey(key, vaultKey, uid: uid, itemId: m.id),
        box: box,
      );
      try {
        await server.put(uid, item, previousVersion: previous?.version);
      } on ItemConflict {
        conflicts++;
        return false;
      }
      uploaded++;
      agreed[m.id] = LedgerEntry(version: version, updated: m.updatedAt);
      onServer[m.id] = {for (final p in listing) p.id};
      photosAgreed[m.id] = (listing: listing, local: m.attachments);
      return true;
    }

    Future<void> tombstone(RemoteItem previous) async {
      try {
        await server.put(
          uid,
          RemoteItem.deleted(id: previous.id, version: previous.version + 1),
          previousVersion: previous.version,
        );
      } on ItemConflict {
        conflicts++;
        return;
      }
      deletedThere++;
      agreed[previous.id] = null;
      onServer[previous.id] = const {};
    }

    /// Saves [copy] here, unless this phone's copy changes while the pass runs.
    void keep(Memory copy, ConflictMark? mark, DateTime? readAt) {
      changed.add(copy);
      marksOut[copy.id] = mark;
      seen[copy.id] = readAt;
    }

    /// Takes the server's text over this phone's copy [m], with the photos
    /// both sides settled on. When this phone added or removed photos the
    /// server's copy doesn't show yet, that text goes back up with the merged
    /// list first. False when the server moved meanwhile.
    Future<bool> takeTheirs(Memory m, RemoteItem r, _Opened theirs, _MergedPhotos merged) async {
      final copy = theirs.memory.copyWith(attachments: merged.local);
      if (merged.listingChanged) {
        if (!await upload(copy, r, theirs.itemKey, theirs.conflict, merged.listing)) return false;
      } else {
        agreed[m.id] = LedgerEntry(version: r.version, updated: copy.updatedAt);
        photosAgreed[m.id] = (listing: merged.listing, local: merged.local);
      }
      keep(copy, theirs.conflict, m.updatedAt);
      return true;
    }

    /// Sends this phone's copy [m], with the photos both sides settled on.
    Future<void> sendMine(Memory m, RemoteItem r, Uint8List itemKey, _MergedPhotos merged) async {
      final copy = m.copyWith(attachments: merged.local);
      if (await upload(copy, r, itemKey, marks[m.id], merged.listing) && merged.localChanged) {
        keep(copy, marks[m.id], m.updatedAt);
      }
    }

    for (final id in {...remote.keys, ...mine.keys, ...known.keys}) {
      final r = remote[id], m = mine[id], e = known[id];

      if (r == null) {
        // The server has never had it, or no longer does: send this copy.
        if (m != null) {
          await upload(m, null, null, marks[id], listable(m.attachments));
        } else if (e != null) {
          agreed[id] = null;
        }
        continue;
      }

      if (r.deleted) {
        onServer[id] = const {};
        if (m == null) {
          if (e != null) agreed[id] = null;
        } else if (e != null && e.version < r.version && !_newer(m.updatedAt, e.updated)) {
          // Deleted on another phone, and not changed here since: delete here.
          removed.add(id);
          marksOut[id] = null;
          seen[id] = m.updatedAt;
          agreed[id] = null;
        } else {
          // Changed here after the delete, or never synced: this copy stays.
          // The deleting phone may have removed its photos from the server, so
          // they go up again on the next sync and are named after that.
          reupload.addAll(m.attachments.map((a) => a.id));
          await upload(m, r, null, marks[id], const []);
        }
        continue;
      }

      // Neither side changed since they last agreed: nothing to open, as long
      // as this phone has no photo to list or unlist either. The server's copy
      // then names what the photo ledger says it does.
      if (m != null && e != null && e.version == r.version && !_newer(m.updatedAt, e.updated)) {
        if (records == null) continue;
        final named = listedFor[id] ?? const <String>{};
        if (_same(listable(m.attachments).map((p) => p.id), named)) {
          onServer[id] = named;
          continue;
        }
      }

      final _Opened theirs;
      try {
        theirs = await _open(uid, vaultKey, r);
      } on SealError {
        // Not ours to judge: leave it as it is on both sides.
        unreadable++;
        continue;
      }
      onServer[id] = {for (final p in theirs.photos) p.id};

      if (m == null) {
        if (e != null && e.version == r.version) {
          // Deleted on this phone, and nobody changed it since.
          await tombstone(r);
        } else {
          // New from another phone, or edited there after this phone deleted
          // it. Its photos arrive after the item does.
          final placeholders = records == null ? const <Attachment>[] : [for (final p in theirs.photos) p.placeholder];
          keep(theirs.memory.copyWith(attachments: placeholders), theirs.conflict, null);
          agreed[id] = LedgerEntry(version: r.version, updated: theirs.memory.updatedAt);
          photosAgreed[id] = (listing: theirs.photos, local: placeholders);
        }
        continue;
      }

      final photoMerge = mergePhotos(theirs.photos, m.attachments);
      final merged = (
        listing: photoMerge.listing,
        local: photoMerge.local,
        // Names count too: a phone from before PDFs drops them, and one that
        // still has them puts them back.
        listingChanged: !_same(photoMerge.listing.map((p) => (p.id, p.name)), theirs.photos.map((p) => (p.id, p.name))),
        localChanged: !_same(photoMerge.local.map((a) => (a.id, a.name)), m.attachments.map((a) => (a.id, a.name))),
      );

      if (listEquals(_body(m, marks[id]), _body(theirs.memory, theirs.conflict))) {
        // The same item both sides, at most a different edit time or photos.
        if (_newer(theirs.memory.updatedAt, m.updatedAt)) {
          await takeTheirs(m, r, theirs, merged);
        } else if (merged.listingChanged) {
          await sendMine(m, r, theirs.itemKey, merged);
        } else {
          if (merged.localChanged) keep(m.copyWith(attachments: merged.local), marks[id], m.updatedAt);
          photosAgreed[id] = (listing: merged.listing, local: merged.local);
          if (e?.version != r.version || _newer(m.updatedAt, e!.updated)) {
            agreed[id] = LedgerEntry(version: r.version, updated: m.updatedAt);
          }
        }
        continue;
      }

      final changedHere = e == null || _newer(m.updatedAt, e.updated);
      final changedThere = e == null || e.version != r.version;
      if (!changedThere) {
        await sendMine(m, r, theirs.itemKey, merged);
      } else if (!changedHere) {
        await takeTheirs(m, r, theirs, merged);
      } else {
        // Both phones changed it. The server's copy keeps the item (and the
        // photos both sides settled on); this phone's becomes a conflict copy,
        // so neither edit is lost.
        if (!await takeTheirs(m, r, theirs, merged)) continue;
        // A person's profile is only a name and a photo, and it's never
        // listed, so a copy would have nowhere to show. The server's copy
        // stands, with the photos both sides settled on.
        if (m.isProfile || theirs.memory.isProfile) continue;
        // The copy's id comes from this edit and the server version it met,
        // so a pass that stopped after uploading the copy makes the same one
        // again. Once the server has it, it comes back like any new item.
        final copyId = conflictCopyId(id, m.updatedAt, r.version);
        if (remote.containsKey(copyId)) continue;
        final copy = _copyOf(m, copyId);
        final mark = ConflictMark(originalId: id, madeAt: _clock());
        keep(copy, mark, null);
        copies++;
        await upload(copy, null, null, mark, const []);
      }
    }

    final skipped = changed.isEmpty && removed.isEmpty
        ? const <String>{}
        : await local.apply(changed: changed, removed: removed, marks: marksOut, seen: seen);
    for (final a in agreed.entries) {
      // Edited here while the pass ran: the next pass compares again.
      if (skipped.contains(a.key)) continue;
      await ledger.record(uid, a.key, a.value);
    }
    if (records != null) {
      photosAgreed.removeWhere((id, _) => skipped.contains(id));
      await _recordPhotos(uid, records, photosAgreed, reupload);
    }
    return SyncResult(
      uploaded: uploaded,
      deletedThere: deletedThere,
      restored: changed.length,
      deletedHere: removed.length,
      unreadable: unreadable,
      tooLarge: tooLarge,
      conflicts: conflicts,
      conflictCopies: copies,
      serverPhotos: {for (final ids in onServer.values) ...ids},
      photosComplete: unreadable == 0 && remote.values.every((r) => r.deleted || onServer.containsKey(r.id)),
    );
  }

  /// Writes down which photos each agreed item names, with their keys, so the
  /// next merge can tell additions from removals and downloads find the key.
  Future<void> _recordPhotos(
    String uid,
    Map<String, PhotoRecord> records,
    Map<String, ({List<PhotoRef> listing, List<Attachment> local})> agreedPhotos,
    Set<String> reupload,
  ) async {
    final ledger = photos!;
    for (final MapEntry(key: itemId, value: (:listing, :local)) in agreedPhotos.entries) {
      final named = <String>{};
      for (final p in listing) {
        named.add(p.id);
        final record = records[p.id];
        if (record == null) {
          await ledger.put(
            uid,
            PhotoRecord(
              id: p.id,
              itemId: itemId,
              key: p.key,
              mimeType: p.mimeType,
              size: p.size,
              uploaded: true,
              listed: true,
            ),
          );
        } else if (!record.listed || !record.uploaded || record.itemId != itemId) {
          await ledger.put(uid, record.copyWith(itemId: itemId, uploaded: true, listed: true));
        }
      }
      for (final a in local) {
        final record = records[a.id];
        if (!named.contains(a.id) && record != null && record.listed) {
          await ledger.put(uid, record.copyWith(listed: false));
        }
      }
    }
    for (final id in reupload) {
      final record = records[id];
      if (record != null && !record.localOnly) await ledger.put(uid, record.copyWith(uploaded: false, listed: false));
    }
  }

  Future<_Opened> _open(String uid, Uint8List vaultKey, RemoteItem r) async {
    final itemKey = await VaultCrypto.openItemKey(r.keyBox!, vaultKey, uid: uid, itemId: r.id);
    final content = await VaultCrypto.openItem(r.box!, itemKey, uid: uid, itemId: r.id, itemVersion: r.version);
    final opened = decodeItem(content);
    // The associated data already binds the id; a mismatch means a bad writer.
    if (opened == null || opened.memory.id != r.id) throw const SealError();
    return (memory: opened.memory, conflict: opened.conflict, itemKey: itemKey, photos: opened.photos);
  }

  /// The id of the conflict copy made from this phone's version of [itemId],
  /// edited at [edited], when the server had moved on to [serverVersion].
  @visibleForTesting
  static String conflictCopyId(String itemId, DateTime edited, int serverVersion) => const Uuid().v5(
    Namespace.url.value,
    'https://vaulty.invalid/conflict-copy/$itemId/${edited.toUtc().millisecondsSinceEpoch ~/ 1000}/$serverVersion',
  );

  /// This phone's copy under [id], for a conflict copy. Its photos stay with
  /// the original, and its detail rows get ids of their own.
  Memory _copyOf(Memory m, String id) => Memory(
    id: id,
    title: m.title,
    rawContent: m.rawContent,
    category: m.category,
    isSensitive: m.isSensitive,
    expiryDate: m.expiryDate,
    recurrence: m.recurrence,
    reminderOffsets: m.reminderOffsets,
    reminderMinutes: m.reminderMinutes,
    remind: m.remind,
    isArchived: m.isArchived,
    isProfile: m.isProfile,
    createdAt: m.createdAt,
    updatedAt: m.updatedAt,
    metadata: [for (final e in m.metadata) MetaEntry(id: _newId(), key: e.key, value: e.value)],
    tags: m.tags,
  );

  /// An item's content before sealing: the JSON for one memory
  /// (its photos left out), the uploaded photos it names, each with its own
  /// key, and its conflict mark when it's a conflict copy. Phones from before
  /// conflict copies read the memory and ignore the mark. The website seals
  /// items with it too.
  static Uint8List encode(Memory m, {ConflictMark? conflict, List<PhotoRef> photos = const []}) => utf8.encode(
    jsonEncode({
      'format': contentFormat,
      'memory': MemoryJson.toJson(m, const {}),
      if (photos.isNotEmpty) 'photos': [for (final p in photos) p.toJson()],
      if (conflict != null) 'conflict': conflict.toJson(),
    }),
  );

  /// The reverse of [encode]; null for a format this build doesn't know.
  static Memory? decode(List<int> content) => decodeItem(content)?.memory;

  /// The memory, its conflict mark and the photos an item's content names.
  /// Malformed photo entries are skipped.
  static ({Memory memory, ConflictMark? conflict, List<PhotoRef> photos})? decodeItem(List<int> content) {
    try {
      final root = jsonDecode(utf8.decode(content)) as Map<String, dynamic>;
      if (root['format'] != contentFormat) return null;
      final memory = MemoryJson.fromJson(root['memory'] as Map<String, dynamic>);
      final photos = <PhotoRef>[];
      final seen = <String>{};
      for (final raw in root['photos'] as List<dynamic>? ?? const []) {
        final p = PhotoRef.fromJson(raw);
        if (p != null && seen.add(p.id)) photos.add(p);
      }
      return (
        memory: memory.copyWith(attachments: const []),
        conflict: ConflictMark.fromJson(root['conflict']),
        photos: photos,
      );
    } on Object {
      return null;
    }
  }

  /// What two copies are compared on: everything but the edit time and the
  /// photos, which merge on their own.
  static Uint8List _body(Memory m, ConflictMark? mark) => encode(
    m.copyWith(updatedAt: DateTime.utc(2000), attachments: const []),
    conflict: mark,
  );

  /// The same things, in any order.
  static bool _same<T>(Iterable<T> a, Iterable<T> b) {
    final left = a.toList(), right = b.toSet();
    return left.length == right.length && left.every(right.contains);
  }

  /// Compared to the second: that's what the phone's database keeps.
  /// How many of this phone's changes the server doesn't have: items added
  /// or edited since they were last agreed, deletes not passed on, and photos
  /// not uploaded (those too big to back up included, since they live only
  /// here). [photos] is the photo ledger's records.
  static int pending({
    required List<Memory> mine,
    required Map<String, LedgerEntry> known,
    Map<String, PhotoRecord> photos = const {},
  }) {
    final here = {for (final m in mine) m.id};
    var n = known.keys.where((id) => !here.contains(id)).length;
    for (final m in mine) {
      final e = known[m.id];
      if (e == null || _newer(m.updatedAt, e.updated)) n++;
      for (final a in m.attachments) {
        if (!a.isPending && !(photos[a.id]?.uploaded ?? false)) n++;
      }
    }
    return n;
  }

  static bool _newer(DateTime a, DateTime b) => _seconds(a) > _seconds(b);
  static int _seconds(DateTime d) => d.toUtc().millisecondsSinceEpoch ~/ 1000;
}

/// A server copy, opened.
typedef _Opened = ({Memory memory, ConflictMark? conflict, Uint8List itemKey, List<PhotoRef> photos});

/// One item's photos after [PhotoMerge]: the list the server should hold, the
/// photos this phone should keep, and whether either differs from now.
typedef _MergedPhotos = ({List<PhotoRef> listing, List<Attachment> local, bool listingChanged, bool localChanged});

/// Marks an item as a conflict copy: two phones changed [originalId] before
/// either saw the other's edit, and this is the version that lost the race.
/// It travels inside the sealed box, so the server never sees it.
@immutable
class ConflictMark {
  const ConflictMark({required this.originalId, required this.madeAt});

  /// The item both phones changed, which kept the other version.
  final String originalId;

  /// When the conflict was found.
  final DateTime madeAt;

  Map<String, Object> toJson() => {'of': originalId, 'at': madeAt.toUtc().toIso8601String()};

  static ConflictMark? fromJson(Object? json) {
    if (json is! Map) return null;
    final of = json['of'], at = json['at'];
    if (of is! String || at is! String) return null;
    final when = DateTime.tryParse(at);
    return when == null ? null : ConflictMark(originalId: of, madeAt: when.toUtc());
  }

  @override
  bool operator ==(Object other) =>
      other is ConflictMark && other.originalId == originalId && other.madeAt.isAtSameMomentAs(madeAt);

  @override
  int get hashCode => Object.hash(originalId, madeAt.millisecondsSinceEpoch);
}

/// This phone's side of sync.
abstract interface class SyncLocal {
  /// Every item, archived ones included.
  Future<List<Memory>> items();

  /// Which items are conflict copies.
  Future<Map<String, ConflictMark>> conflicts();

  /// Saves copies from the server as they are, keeping their edit times, with
  /// the photos each should now have: this phone's files for photos it has,
  /// and pending placeholders for photos still to download. Sets or clears
  /// their conflict marks from [marks], and removes items deleted on another
  /// phone.
  ///
  /// [seen] holds each item's edit time when the pass read it (null: it
  /// wasn't here). An item edited here since is left alone, so an edit made
  /// while sync runs is never overwritten; its id is returned and the next
  /// pass compares it again.
  Future<Set<String>> apply({
    required List<Memory> changed,
    required List<String> removed,
    required Map<String, ConflictMark?> marks,
    required Map<String, DateTime?> seen,
  });
}

/// The version of each item this phone last agreed with the server, per account.
abstract interface class SyncLedger {
  Future<Map<String, LedgerEntry>> entries(String uid);

  /// Null forgets the item.
  Future<void> record(String uid, String itemId, LedgerEntry? entry);
}

class LedgerEntry {
  const LedgerEntry({required this.version, required this.updated});

  final int version;

  /// When the agreed copy was last edited.
  final DateTime updated;
}

class SyncResult {
  const SyncResult({
    this.uploaded = 0,
    this.deletedThere = 0,
    this.restored = 0,
    this.deletedHere = 0,
    this.unreadable = 0,
    this.tooLarge = 0,
    this.conflicts = 0,
    this.conflictCopies = 0,
    this.serverPhotos = const {},
    this.photosComplete = true,
  });

  /// New copies sent to the server.
  final int uploaded;

  /// Deletes on this phone passed on to the server.
  final int deletedThere;

  /// Copies from the server saved on this phone.
  final int restored;

  /// Items deleted on another phone and removed here.
  final int deletedHere;

  /// Server items that didn't open with this vault key; left alone.
  final int unreadable;

  /// Items too big to send.
  final int tooLarge;

  /// Items another phone wrote first, still to pick up.
  final int conflicts;

  /// Items both phones changed, kept as a conflict copy here.
  final int conflictCopies;

  /// Every photo id the server's items name after this pass.
  final Set<String> serverPhotos;

  /// False when some server item couldn't be read, so [serverPhotos] may be
  /// missing photos; nothing should be deleted from the server then.
  final bool photosComplete;

  /// This pass followed by [next], the retry after a conflict.
  SyncResult then(SyncResult next) => SyncResult(
    uploaded: uploaded + next.uploaded,
    deletedThere: deletedThere + next.deletedThere,
    restored: restored + next.restored,
    deletedHere: deletedHere + next.deletedHere,
    unreadable: next.unreadable,
    tooLarge: next.tooLarge,
    conflicts: next.conflicts,
    conflictCopies: conflictCopies + next.conflictCopies,
    serverPhotos: next.serverPhotos,
    photosComplete: next.photosComplete && next.conflicts == 0,
  );
}
