import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/memory.dart';
import '../models/people_groups.dart';
import '../services/analytics.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import 'adaptive.dart';
import 'common.dart';
import 'glass.dart';
import 'glyphs.dart';
import 'read_only.dart';

/// The chips above Coming up and People (and on the Radar): All, then each
/// group, then Edit. Picking a group narrows those to its people. Nothing
/// shows until there's a group.
class GroupChips extends ConsumerWidget {
  const GroupChips({super.key, this.padding = const EdgeInsets.only(top: 18)});

  final EdgeInsets padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(groupsProvider);
    if (groups.isEmpty) return const SizedBox.shrink();
    final filter = ref.watch(groupFilterProvider);
    final picked = filter.isAll ? 0 : groups.indexWhere((g) => g.id == filter.group!.id) + 1;
    return Padding(
      padding: padding,
      child: UnderlineTabs(
        labels: ['All', for (final g in groups) g.name],
        index: picked < 0 ? 0 : picked,
        onChanged: (i) {
          final id = i == 0 ? null : groups[i - 1].id;
          if (id == ref.read(selectedGroupProvider)) return;
          ref.read(selectedGroupProvider.notifier).select(id);
          Analytics.track(UsageEvent.groupPicked(all: id == null));
        },
        trailing: Pressable(
          onTap: () => showGroupsSheet(context),
          scale: .94,
          semanticLabel: 'Edit groups',
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 15),
            decoration: glassDecoration(context, radius: 999, shadow: false),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                VIcon(G.pen, size: 15, color: context.vc.inkSoft),
                const SizedBox(width: 6),
                Text('Edit', style: context.type.item.copyWith(fontSize: 14.5)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A line under the People row when the picked group has no one in it yet.
class EmptyGroupNote extends StatelessWidget {
  const EmptyGroupNote({super.key, required this.group});

  final PeopleGroup group;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.page, 10, Space.page, 0),
      child: Text(
        'No one in ${group.name} yet. Add someone with New, or open a person and add them to ${group.name}.',
        style: context.type.caption,
      ),
    );
  }
}

/// Asks for a group's name, the way each platform asks for a name. Null when
/// cancelled or left empty.
Future<String?> askGroupName(
  BuildContext context, {
  required String title,
  String initial = '',
  String? message,
  String confirm = 'Save',
}) async {
  final raw = context.isCupertino
      ? await showTextAlert(
          context,
          title: title,
          message: message,
          initial: initial,
          placeholder: 'Like Family or Book club',
          confirm: confirm,
          capitalization: TextCapitalization.words,
          maxLength: groupNameMax,
        )
      : await showModalBottomSheet<String>(
          context: context,
          isScrollControlled: true,
          routeSettings: editingRoute,
          builder: (_) => _GroupNameSheet(title: title, initial: initial, message: message, confirm: confirm),
        );
  if (raw == null) return null;
  final name = cleanGroupName(raw);
  return name.isEmpty ? null : name;
}

class _GroupNameSheet extends StatefulWidget {
  const _GroupNameSheet({required this.title, required this.initial, required this.message, required this.confirm});

  final String title;
  final String initial;
  final String? message;
  final String confirm;

  @override
  State<_GroupNameSheet> createState() => _GroupNameSheetState();
}

class _GroupNameSheetState extends State<_GroupNameSheet> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    if (cleanGroupName(_name.text).isEmpty) return;
    HapticFeedback.mediumImpact();
    Navigator.pop(context, _name.text);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.page, 0, Space.page, MediaQuery.viewInsetsOf(context).bottom + 16),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, style: context.type.headline.copyWith(fontSize: 26)),
            const SizedBox(height: 16),
            TextField(
              controller: _name,
              autofocus: true,
              maxLength: groupNameMax,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _done(),
              style: context.type.body,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(hintText: 'Like Family or Book club'),
            ),
            if (widget.message != null) ...[
              const SizedBox(height: 4),
              Text(widget.message!, style: context.type.caption),
            ],
            const SizedBox(height: 18),
            VButton(label: widget.confirm, onPressed: cleanGroupName(_name.text).isEmpty ? null : _done),
          ],
        ),
      ),
    );
  }
}

/// Picks marking a group that doesn't exist yet start with this, then its
/// name. They're made when the sheet saves, so a closed sheet leaves nothing.
const newGroupPick = 'new:';

/// The groups a person is in, as chips to tick, with a chip to make a new
/// group. Before there's any group, Family, Work and Friends are offered.
/// [picked] holds group ids, and [newGroupPick] names for groups to make.
class GroupPicker extends ConsumerWidget {
  const GroupPicker({super.key, required this.picked, required this.onChanged, this.enabled = true});

  final Set<String> picked;
  final ValueChanged<Set<String>> onChanged;
  final bool enabled;

  void _toggle(String key) {
    HapticFeedback.selectionClick();
    final next = {...picked};
    if (!next.remove(key)) next.add(key);
    onChanged(next);
  }

  Future<void> _new(BuildContext context, List<PeopleGroup> groups) async {
    final name = await askGroupName(context, title: 'New group', confirm: 'Add');
    if (name == null) return;
    final existing = groups.where((g) => g.name.toLowerCase() == name.toLowerCase()).firstOrNull;
    final key = existing?.id ?? '$newGroupPick$name';
    if (picked.any((p) => p.toLowerCase() == key.toLowerCase())) return;
    onChanged({...picked, key});
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(groupsProvider);
    final pending = [
      for (final p in picked)
        if (p.startsWith(newGroupPick)) p.substring(newGroupPick.length),
    ];
    final ideas = groups.isNotEmpty
        ? const <String>[]
        : suggestedGroups.where((s) => !pending.any((p) => p.toLowerCase() == s.toLowerCase())).toList();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final g in groups)
          VChip(
            label: g.name,
            icon: picked.contains(g.id) ? G.check : null,
            selected: picked.contains(g.id),
            onTap: enabled ? () => _toggle(g.id) : null,
          ),
        for (final name in pending)
          VChip(
            label: name,
            icon: G.check,
            selected: true,
            onTap: enabled ? () => _toggle('$newGroupPick$name') : null,
          ),
        for (final name in ideas)
          VChip(label: name, icon: G.plus, onTap: enabled ? () => _toggle('$newGroupPick$name') : null),
        VChip(label: 'New group', icon: G.plus, onTap: enabled ? () => _new(context, groups) : null),
      ],
    );
  }
}

/// Makes the groups [picks] names ([newGroupPick]) and returns every pick as
/// a group id.
Future<Set<String>> resolveGroupPicks(VaultNotifier vault, Set<String> picks) async {
  final ids = <String>{};
  for (final p in picks) {
    if (!p.startsWith(newGroupPick)) {
      ids.add(p);
      continue;
    }
    final name = p.substring(newGroupPick.length);
    final made = await vault.addGroup(name, suggested: suggestedGroups.contains(name));
    ids.add(made.id);
  }
  return ids;
}

/// The groups [personId] is in now, as picks for a [GroupPicker].
Set<String> currentPicks(WidgetRef ref, String personId) => {
  for (final g in ref.read(personGroupsProvider(personId))) g.id,
};

/// Sets which groups [person] is in, from their page.
Future<void> showPersonGroupsSheet(BuildContext context, Tag person) {
  if (blockedWhileReadOnly(context)) return Future.value();
  return showVSheet<void>(context, (_) => PersonGroupsSheet(person: person), isScrollControlled: true, editing: true);
}

class PersonGroupsSheet extends ConsumerStatefulWidget {
  const PersonGroupsSheet({super.key, required this.person});

  final Tag person;

  @override
  ConsumerState<PersonGroupsSheet> createState() => _PersonGroupsSheetState();
}

class _PersonGroupsSheetState extends ConsumerState<PersonGroupsSheet> {
  late Set<String> _picked = currentPicks(ref, widget.person.id);
  bool _saving = false;

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final vault = ref.read(vaultProvider.notifier);
    final nav = Navigator.of(context);
    final sheet = ModalRoute.of(context);
    final toast = toaster(context);
    try {
      final ids = await resolveGroupPicks(vault, _picked);
      await vault.setPersonGroups(widget.person, ids);
      HapticFeedback.mediumImpact();
      closePage(nav, sheet);
    } on ReadOnlyVault catch (e) {
      if (mounted) setState(() => _saving = false);
      toast(e.message, icon: G.lock);
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.person.name;
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.page, 0, Space.page, MediaQuery.viewInsetsOf(context).bottom + 16),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$name’s groups', style: context.type.headline.copyWith(fontSize: 26)),
              const SizedBox(height: 4),
              Text(
                'Pick a group on the home screen to see just its people and their dates. $name can be in more than one.',
                style: context.type.bodySoft,
              ),
              const SizedBox(height: 18),
              GroupPicker(picked: _picked, enabled: !_saving, onChanged: (p) => setState(() => _picked = p)),
              const SizedBox(height: 22),
              VButton(label: 'Save', busy: _saving, onPressed: _save),
            ],
          ),
        ),
      ),
    );
  }
}

/// Every group: add, rename and delete them.
Future<void> showGroupsSheet(BuildContext context) =>
    showVSheet<void>(context, (_) => const GroupsSheet(), isScrollControlled: true);

class GroupsSheet extends ConsumerWidget {
  const GroupsSheet({super.key});

  Future<void> _guard(BuildContext context, Future<void> Function() write) async {
    if (blockedWhileReadOnly(context)) return;
    final toast = toaster(context);
    try {
      await write();
    } on ReadOnlyVault catch (e) {
      toast(e.message, icon: G.lock);
    }
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    if (blockedWhileReadOnly(context)) return;
    final name = await askGroupName(context, title: 'New group', confirm: 'Add');
    if (name == null || !context.mounted) return;
    await _guard(
      context,
      () => ref.read(vaultProvider.notifier).addGroup(name, suggested: suggestedGroups.contains(name)),
    );
  }

  Future<void> _rename(BuildContext context, WidgetRef ref, PeopleGroup group) async {
    if (blockedWhileReadOnly(context)) return;
    final name = await askGroupName(
      context,
      title: 'Rename group',
      initial: group.name,
      message: 'Use the name of another group to merge the two.',
    );
    if (name == null || name == group.name || !context.mounted) return;
    await _guard(context, () => ref.read(vaultProvider.notifier).renameGroup(group, name));
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, PeopleGroup group) async {
    if (blockedWhileReadOnly(context)) return;
    final ok = await confirmDialog(
      context,
      title: 'Delete ${group.name}?',
      message: 'The people in it stay, with all their memories. They just won’t be in ${group.name} anymore.',
      confirm: 'Delete',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    await _guard(context, () => ref.read(vaultProvider.notifier).deleteGroup(group));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vc;
    final groups = ref.watch(groupsProvider);
    final members = ref.watch(membershipsProvider);
    int count(PeopleGroup g) => members.values.where(g.contains).length;
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.page, 0, Space.page, MediaQuery.viewInsetsOf(context).bottom + 16),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Groups', style: context.type.headline.copyWith(fontSize: 26)),
              const SizedBox(height: 4),
              Text(
                'Sort people into parts of your life, like Family or Work. Someone can be in more than one.',
                style: context.type.bodySoft,
              ),
              const SizedBox(height: 18),
              ListGroup(
                children: [
                  for (final g in groups)
                    ListRow(
                      title: g.name,
                      subtitle: '${count(g)} ${count(g) == 1 ? 'person' : 'people'}',
                      glyph: G.people,
                      onTap: () => _rename(context, ref, g),
                      trailing: VIconButton(
                        G.trash,
                        label: 'Delete ${g.name}',
                        color: c.danger,
                        onTap: () => _delete(context, ref, g),
                      ),
                    ),
                  ListRow(title: 'New group', glyph: G.plus, onTap: () => _add(context, ref)),
                ],
              ),
              if (groups.isEmpty) ...[
                const SizedBox(height: 16),
                const Eyebrow('To start with'),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final name in suggestedGroups)
                      VChip(
                        label: name,
                        icon: G.plus,
                        onTap: () =>
                            _guard(context, () => ref.read(vaultProvider.notifier).addGroup(name, suggested: true)),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
