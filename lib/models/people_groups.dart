import 'package:flutter/widgets.dart' show StringCharacters;

import 'memory.dart';

// Groups of people, like Family, Work or Friends: a label on a person, so the
// home screen and the Radar can show one part of someone's life at a time.
// Everything stays in one vault, and a person can be in any number of groups.
//
// Nothing here needs its own table or its own kind of synced record:
//
// * A **group** is a hidden item ([Memory.isProfile], untagged) whose title is
//   the group's name and which carries [groupMarkKey]. Creating, renaming and
//   deleting a group is saving or deleting that item, so it is encrypted,
//   synced, backed up and restored like everything else.
// * A person's **membership** is a [memberOfKey] detail on their profile (the
//   hidden item that already holds their photo), one per group, naming the
//   group's item id.
//
// Two phones that each made a "Family" before they synced end up with two
// group items of that name. They read as one group ([groupsFrom] merges them
// by name), so a membership naming either counts. Renaming a group onto the
// name of another merges the two the same way.

/// The detail that marks a hidden item as a group. Its value is unused.
const groupMarkKey = 'vaulty.group';

/// One detail on a person's profile per group they're in; its value is the
/// id of the group's item.
const memberOfKey = 'vaulty.member-of';

/// The groups offered before anyone has made one. They're only suggestions:
/// nothing exists until someone picks one, and each can be renamed or deleted.
const suggestedGroups = ['Family', 'Work', 'Friends'];

/// Longest group name, so a chip stays a chip.
const groupNameMax = 24;

/// One group as people see it.
class PeopleGroup {
  const PeopleGroup({required this.id, required this.name, required this.itemIds});

  /// The id memberships are written with: its oldest item's.
  final String id;
  final String name;

  /// Every group item that shares [name] (normally just [id]).
  final Set<String> itemIds;

  bool contains(Iterable<String> memberships) => memberships.any(itemIds.contains);

  @override
  bool operator ==(Object other) =>
      other is PeopleGroup &&
      other.id == id &&
      other.name == name &&
      other.itemIds.length == itemIds.length &&
      other.itemIds.containsAll(itemIds);

  @override
  int get hashCode => Object.hash(id, name, Object.hashAllUnordered(itemIds));
}

/// Whether [m] is a group's own hidden item.
bool isGroupItem(Memory m) => m.isProfile && m.metadata.any((e) => e.key == groupMarkKey);

/// A group name as stored: trimmed, single-spaced and at most [groupNameMax]
/// characters, counted as the name field counts them (an emoji is one). Empty
/// when there's nothing to keep.
String cleanGroupName(String raw) {
  final spaced = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  return spaced.characters.take(groupNameMax).toString().trimRight();
}

/// The groups among [hidden] (people's profiles and group items), oldest
/// first. Items with the same name (any case) are one group, named and
/// identified by the oldest of them, so every phone shows the same thing.
List<PeopleGroup> groupsFrom(Iterable<Memory> hidden) {
  final byName = <String, List<Memory>>{};
  for (final m in hidden) {
    if (!isGroupItem(m)) continue;
    final name = cleanGroupName(m.title);
    if (name.isEmpty) continue;
    (byName[name.toLowerCase()] ??= []).add(m);
  }
  int oldestFirst(Memory a, Memory b) {
    final made = a.createdAt.compareTo(b.createdAt);
    return made != 0 ? made : a.id.compareTo(b.id);
  }

  final groups = <(Memory, PeopleGroup)>[];
  for (final items in byName.values) {
    final sorted = [...items]..sort(oldestFirst);
    groups.add((
      sorted.first,
      PeopleGroup(
        id: sorted.first.id,
        name: cleanGroupName(sorted.first.title),
        itemIds: {for (final m in sorted) m.id},
      ),
    ));
  }
  groups.sort((a, b) => oldestFirst(a.$1, b.$1));
  return [for (final g in groups) g.$2];
}

/// The group item ids a profile names, in the order it lists them.
List<String> membershipsOf(Memory? profile) => [
  for (final e in profile?.metadata ?? const <MetaEntry>[])
    if (e.key == memberOfKey && e.value.isNotEmpty) e.value,
];

/// [profile] with its memberships replaced by [groupIds] (each once, in
/// order); its other details stay as they are. [newId] makes detail ids.
Memory withMemberships(Memory profile, Iterable<String> groupIds, String Function() newId) {
  final seen = <String>{};
  return profile.copyWith(
    metadata: [
      for (final e in profile.metadata)
        if (e.key != memberOfKey) e,
      for (final id in groupIds)
        if (id.isNotEmpty && seen.add(id)) MetaEntry(id: newId(), key: memberOfKey, value: id),
    ],
  );
}

/// The groups a person with [memberships] is in, in the groups' own order.
List<PeopleGroup> groupsOfPerson(List<PeopleGroup> groups, Iterable<String> memberships) {
  final mine = memberships.toSet();
  return [
    for (final g in groups)
      if (g.contains(mine)) g,
  ];
}
