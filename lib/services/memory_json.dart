import 'package:uuid/uuid.dart';

import '../models/memory.dart';

/// A memory as plain JSON, the shape sealed into each synced item.
class MemoryJson {
  MemoryJson._();

  /// One memory as JSON, listing only the photos in [photoIds]. Encrypted
  /// sync uses this shape for an item's content (item_sync.dart).
  static Map<String, Object?> toJson(Memory m, Set<String> photoIds) => {
    'id': m.id,
    'title': m.title,
    'rawContent': m.rawContent,
    'category': m.category.dbValue,
    'isSensitive': m.isSensitive,
    'expiryDate': m.expiryDate == null ? null : _day(m.expiryDate!),
    'recurrence': m.recurrence.dbValue,
    'remind': m.remind,
    'reminderOffsets': m.reminderOffsets,
    'reminderMinutes': m.reminderMinutes,
    'isArchived': m.isArchived,
    // Only written for a person's profile, so other items read as before.
    if (m.isProfile) 'isProfile': true,
    'createdAt': m.createdAt.toUtc().toIso8601String(),
    'updatedAt': m.updatedAt.toUtc().toIso8601String(),
    'metadata': [
      for (final e in m.metadata) {'id': e.id, 'key': e.key, 'value': e.value},
    ],
    'attachments': [
      for (final a in m.attachments)
        if (photoIds.contains(a.id)) {'id': a.id, 'mimeType': a.mimeType, if (a.name != null) 'name': a.name},
    ],
    'tags': [
      for (final t in m.tags) {'name': t.name, 'kind': t.kind.dbValue, 'emoji': t.emoji},
    ],
  };

  /// The reverse of [toJson]. Tags get fresh ids; saving matches them
  /// by name.
  static Memory fromJson(Map<String, dynamic> j) {
    final expiry = j['expiryDate'] as String?;
    DateTime? day;
    if (expiry != null) {
      final parts = expiry.split('-').map(int.parse).toList();
      day = DateTime(parts[0], parts[1], parts[2]);
    }
    return Memory(
      id: j['id'] as String,
      title: j['title'] as String,
      rawContent: (j['rawContent'] as String?) ?? '',
      category: MemoryCategory.fromDb(j['category'] as String?),
      isSensitive: j['isSensitive'] as bool? ?? false,
      expiryDate: day,
      recurrence: Recurrence.fromDb(j['recurrence'] as String?),
      remind: j['remind'] as bool? ?? true,
      reminderOffsets: (j['reminderOffsets'] as List<dynamic>?)?.map((e) => e as int).toList(),
      reminderMinutes: j['reminderMinutes'] as int?,
      isArchived: j['isArchived'] as bool? ?? false,
      isProfile: j['isProfile'] as bool? ?? false,
      createdAt: DateTime.parse(j['createdAt'] as String).toLocal(),
      updatedAt: DateTime.parse(j['updatedAt'] as String).toLocal(),
      metadata: [
        for (final e in (j['metadata'] as List<dynamic>? ?? const []))
          MetaEntry(id: e['id'] as String, key: e['key'] as String, value: e['value'] as String),
      ],
      // Tags are matched by name on save, so fresh ids are fine here.
      tags: [
        for (final t in (j['tags'] as List<dynamic>? ?? const []))
          Tag(
            id: const Uuid().v4(),
            name: t['name'] as String,
            kind: TagKind.fromDb(t['kind'] as String?),
            emoji: t['emoji'] as String?,
          ),
      ],
      // Placeholder paths: the caller supplies the real files.
      attachments: [
        for (final a in (j['attachments'] as List<dynamic>? ?? const []))
          Attachment(
            id: a['id'] as String,
            filePath: '',
            mimeType: a['mimeType'] as String,
            name: a['name'] as String?,
          ),
      ],
    );
  }

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
