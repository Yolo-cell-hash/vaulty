import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/memory.dart';
import '../services/analytics.dart';
import '../services/attachment_store.dart';
import '../state/today_state.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/encrypted_image.dart';
import '../widgets/flow_sheet.dart';
import '../widgets/glass.dart';
import '../widgets/glyphs.dart';
import '../widgets/group_widgets.dart';
import '../widgets/mascot.dart';
import '../widgets/memory_cards.dart';
import '../widgets/nav_bar.dart';
import '../widgets/person_widgets.dart';
import '../widgets/read_only.dart';
import '../widgets/tag_widgets.dart';
import 'capture/draft.dart';
import 'capture/quick_capture_screen.dart';
import 'memory_editor_screen.dart';

/// Everything about one person ("Mom") or tag ("#car").
class TagScreen extends ConsumerStatefulWidget {
  const TagScreen({super.key, required this.tagId});

  final String tagId;

  @override
  ConsumerState<TagScreen> createState() => _TagScreenState();
}

class _TagScreenState extends ConsumerState<TagScreen> {
  late String _tagId = widget.tagId;

  Future<void> _rename(Tag tag) async {
    if (blockedWhileReadOnly(context)) return;
    final name = context.isCupertino
        ? await showTextAlert(
            context,
            title: tag.isPerson ? 'Rename person' : 'Rename tag',
            message: 'Use a name that already exists to merge the two.',
            initial: tag.name,
            placeholder: 'Name',
            capitalization: tag.isPerson ? TextCapitalization.words : TextCapitalization.none,
          ).then((raw) => raw == null ? null : _cleanName(raw, tag))
        : await showModalBottomSheet<String>(
            context: context,
            isScrollControlled: true,
            routeSettings: editingRoute,
            builder: (_) => _RenameSheet(tag: tag),
          );
    if (name == null || !mounted) return;
    final toast = toaster(context);
    final survivor = await ref.read(vaultProvider.notifier).updateTag(Tag(id: tag.id, name: name, kind: tag.kind));
    if (!mounted) return;
    if (survivor != tag.id) {
      setState(() => _tagId = survivor);
      // The name it already had, not how it was typed just now (#89).
      final kept = (await ref.read(tagsProvider.future)).where((t) => t.id == survivor).firstOrNull;
      toast('Merged into ${kept?.name ?? name}', icon: G.people);
    }
  }

  /// A person's name and photo, in one sheet. A rename onto someone else's
  /// name merges the two, and the page follows the one that stays.
  Future<void> _editPerson(Tag person) async {
    final saved = await showEditPersonSheet(context, person);
    if (saved != null && saved.id != _tagId && mounted) setState(() => _tagId = saved.id);
  }

  Future<void> _delete(Tag tag) async {
    if (blockedWhileReadOnly(context)) return;
    final ok = await confirmDialog(
      context,
      title: 'Remove ${tag.label}?',
      message: tag.isPerson
          ? 'Your memories stay. They just won’t be linked to ${tag.label} anymore, and their photo goes.'
          : 'Your memories stay. They just won’t be linked to ${tag.label} anymore.',
      confirm: 'Remove',
      destructive: true,
    );
    if (!ok || !mounted) return;
    final nav = Navigator.of(context);
    final page = ModalRoute.of(context);
    await ref.read(vaultProvider.notifier).deleteTag(tag.id);
    closePage(nav, page);
  }

  void _add(Tag tag) {
    if (blockedWhileReadOnly(context)) return;
    if (tag.isPerson) {
      showVSheet<void>(context, (_) => AddForPersonSheet(person: tag), isScrollControlled: true);
      return;
    }
    Analytics.track(UsageEvent.captureStarted(CaptureSource.personPage));
    presentFlow<void>(
      context,
      AppScreen.quickCapture,
      (_) => QuickCaptureScreen(initialText: ' #${tag.name}', cursorAtStart: true, source: CaptureSource.personPage),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    // For the countdowns.
    ref.watch(todayProvider);
    final tag = (ref.watch(tagsProvider).value ?? const <Tag>[]).where((t) => t.id == _tagId).firstOrNull;
    final items = (ref.watch(vaultProvider).value ?? const <Memory>[])
        .where((m) => m.tags.any((t) => t.id == _tagId))
        .toList();
    if (tag == null) {
      return const Scaffold(body: Center(child: Spinner()));
    }
    final hasPhoto = tag.isPerson && ref.watch(personPhotoProvider(tag.id)) != null;
    final dated = items.where((m) => m.hasExpiry).toList()..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));
    final bank = items.where((m) => !m.hasExpiry).toList();
    // Photos on their memories, newest first. Secret items keep theirs to
    // their own page, behind the unlock.
    final photos = [
      for (final m in [...items]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt)))
        if (!m.isSensitive)
          for (final a in m.attachments)
            if (!a.isPdf) (memory: m, photo: a),
    ];

    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        largeTitle: tag.label,
        actions: [
          VIconButton(
            G.pen,
            label: tag.isPerson ? 'Edit ${tag.name}' : 'Rename',
            onTap: () => tag.isPerson ? _editPerson(tag) : _rename(tag),
          ),
          VIconButton(G.trash, label: 'Remove', color: c.danger, onTap: () => _delete(tag)),
          const SizedBox(width: 8),
        ],
      ),
      body: Stack(
        children: [
          ListView(
            padding: context.pageInsets + const EdgeInsets.only(bottom: 140),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 0),
                child: Row(
                  children: [
                    if (tag.isPerson)
                      Pressable(
                        onTap: () => _editPerson(tag),
                        semanticLabel: hasPhoto ? 'Change ${tag.name}’s photo' : 'Add a photo of ${tag.name}',
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            PersonAvatar(person: tag, size: 72, ring: true),
                            if (!hasPhoto)
                              Positioned(
                                right: -2,
                                bottom: -2,
                                child: Container(
                                  width: 26,
                                  height: 26,
                                  decoration: BoxDecoration(color: c.brandDeep, shape: BoxShape.circle),
                                  alignment: Alignment.center,
                                  child: VIcon(G.plus, size: 14, color: Colors.white, stroke: 2),
                                ),
                              ),
                          ],
                        ),
                      )
                    else
                      Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: c.line),
                        ),
                        alignment: Alignment.center,
                        child: VIcon(G.hash, size: 30, color: c.ink),
                      ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Eyebrow(tag.isPerson ? 'Person' : 'Tag'),
                          const SizedBox(height: 4),
                          Text(tag.name, style: context.type.display.copyWith(fontSize: 36)),
                          const SizedBox(height: 2),
                          Text(
                            '${items.length} ${items.length == 1 ? 'memory' : 'memories'}'
                            '${dated.isEmpty ? '' : '  ·  ${dated.length} with dates'}',
                            style: context.type.caption,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (tag.isPerson) _PersonGroups(person: tag),
              if (tag.isPerson) _QuickAdd(person: tag),
              if (items.isEmpty)
                EmptyState(
                  title: 'Nothing here yet',
                  subtitle: tag.isPerson
                      ? 'Their birthday, sizes, the gift they loved. Add them right here.'
                      : 'Add ${tag.label} to anything to group it here.',
                  mood: MascotMood.wink,
                  size: 100,
                ),
              if (dated.isNotEmpty) ...[const SectionHeader(title: 'Coming up'), MemoryList(items: dated)],
              if (bank.isNotEmpty) ...[const SectionHeader(title: 'Good to know'), MemoryGrid(items: bank)],
              if (photos.isNotEmpty) ...[const SectionHeader(title: 'Photos'), _PhotoStrip(photos: photos)],
            ],
          ),
          Positioned(
            left: Space.page + context.pageInset,
            right: Space.page + context.pageInset,
            bottom: MediaQuery.paddingOf(context).bottom + 16,
            child: VButton(
              label: tag.isPerson ? 'Add something for ${tag.name}' : 'Add to ${tag.label}',
              icon: G.plus,
              onPressed: () => _add(tag),
            ),
          ),
        ],
      ),
    );
  }
}

/// The groups a person is in, under their name. A tap on any of them, or on
/// "Add to a group", picks their groups.
class _PersonGroups extends ConsumerWidget {
  const _PersonGroups({required this.person});

  final Tag person;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vc;
    final groups = ref.watch(personGroupsProvider(person.id));
    void edit() => showPersonGroupsSheet(context, person);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.page, 16, Space.page, 0),
      child: Semantics(
        container: true,
        label: groups.isEmpty ? null : 'Groups: ${groups.map((g) => g.name).join(', ')}',
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (groups.isNotEmpty) VIcon(G.people, size: 17, color: c.inkFaint),
            for (final g in groups) VChip(label: g.name, onTap: edit),
            VChip(
              label: groups.isEmpty ? 'Add to a group' : 'Groups',
              icon: groups.isEmpty ? G.plus : G.pen,
              onTap: edit,
            ),
          ],
        ),
      ),
    );
  }
}

/// One-tap shortcuts under a person's name: the kinds of things people keep
/// about someone, each opening the editor already filled in for them. All
/// of them show at once, so nothing hides off the edge.
class _QuickAdd extends StatelessWidget {
  const _QuickAdd({required this.person});

  final Tag person;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.page, 18, Space.page, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final kind in PersonAddKind.values)
            VChip(label: kind.chip, icon: kind.glyph, onTap: () => startPersonAdd(context, person, kind)),
        ],
      ),
    );
  }
}

/// Photos from a person's memories, three across; each opens its memory.
/// With the home screen's eye closed they're covered tiles, as on a memory's
/// own page, never the photo itself.
class _PhotoStrip extends ConsumerWidget {
  const _PhotoStrip({required this.photos});

  final List<({Memory memory, Attachment photo})> photos;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vc;
    final hidden = valuesHidden(ref);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.page),
      child: GridView.count(
        crossAxisCount: 3,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        children: [
          for (final p in photos)
            Pressable(
              onTap: () => openMemory(context, p.memory),
              semanticLabel: hidden ? 'Hidden photo on ${p.memory.title}' : 'Photo on ${p.memory.title}',
              child: hidden
                  ? Container(
                      decoration: glassDecoration(context, radius: 16, shadow: false),
                      alignment: Alignment.center,
                      child: VIcon(G.eyeOff, size: 22, color: c.inkFaint),
                    )
                  : ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: EncryptedImage(attachment: p.photo),
                    ),
            ),
        ],
      ),
    );
  }
}

/// What can be added from a person's page.
enum PersonAddKind {
  birthday('Birthday', 'Their birthday, with a reminder every year', 'Birthday', G.cake),
  date('A date', 'An anniversary, a renewal, an appointment', 'Date', G.calendar),
  fact('A fact', 'A favourite colour, a flower, a gift idea', 'Fact', G.sparkle),
  size('A size', 'Clothes, shoes, a ring', 'Size', G.ruler),
  photo('A photo', 'From your camera or library', 'Photo', G.image),
  typed('Just say it', 'Type it the way you’d say it', 'Type it', G.pen);

  const PersonAddKind(this.title, this.subtitle, this.chip, this.glyph);

  final String title;
  final String subtitle;
  final String chip;
  final G glyph;
}

/// The new memory a person's page starts for [kind], tagged with [person].
/// Photo and "just say it" start elsewhere, so they have none.
@visibleForTesting
Memory? personDraft(Tag person, PersonAddKind kind) {
  final base = switch (kind) {
    PersonAddKind.birthday => blankMemory(
      title: '${person.name}’s birthday',
      category: MemoryCategory.other,
      keys: const ['Gift ideas'],
      recurrence: Recurrence.yearly,
    ),
    PersonAddKind.date => blankMemory(category: MemoryCategory.other),
    PersonAddKind.fact => blankMemory(keys: const ['Detail']),
    PersonAddKind.size => blankMemory(category: MemoryCategory.measurement, keys: const ['Size', 'Brand']),
    PersonAddKind.photo || PersonAddKind.typed => null,
  };
  return base?.copyWith(tags: [person]);
}

/// Starts adding [kind] for [person], right from their page.
Future<void> startPersonAdd(BuildContext context, Tag person, PersonAddKind kind) async {
  if (blockedWhileReadOnly(context)) return;
  Analytics.track(UsageEvent.captureStarted(CaptureSource.personPage));
  if (kind == PersonAddKind.typed) {
    presentFlow<void>(
      context,
      AppScreen.quickCapture,
      (_) => QuickCaptureScreen(initialText: "${person.name}'s ", source: CaptureSource.personPage),
    );
    return;
  }
  if (kind == PersonAddKind.photo) {
    final photo = await pickPhoto(context, title: 'A photo for ${person.name}');
    if (photo == null || !context.mounted) {
      if (photo != null) await AttachmentStore.remove(photo);
      return;
    }
    final draft = blankMemory(
      title: photoTitle(person),
      category: MemoryCategory.other,
    ).copyWith(tags: [person], attachments: [photo]);
    presentFlow<void>(
      context,
      AppScreen.editor,
      (_) => MemoryEditorScreen(initial: draft, isNew: true, source: CaptureSource.personPage),
    );
    return;
  }
  presentFlow<void>(
    context,
    AppScreen.editor,
    (_) => MemoryEditorScreen(
      initial: personDraft(person, kind)!,
      isNew: true,
      source: CaptureSource.personPage,
      pickDateFirst: kind == PersonAddKind.birthday || kind == PersonAddKind.date,
    ),
  );
}

/// What a photo added from a person's page is called until it's renamed:
/// "Photo of Mom", not just "Mom", which read like the person in a list.
String photoTitle(Tag person) => 'Photo of ${person.name}';

/// "Add something for Mom": a birthday, a date, a fact, a size or a photo,
/// already for them, without leaving their page.
class AddForPersonSheet extends StatelessWidget {
  const AddForPersonSheet({super.key, required this.person});

  final Tag person;

  @override
  Widget build(BuildContext context) {
    final nav = Navigator.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Space.page, 0, Space.page, Space.l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Add for ${person.name}', style: context.type.headline),
            const SizedBox(height: 4),
            Text('Pick what it is. It’s saved with ${person.name} already.', style: context.type.bodySoft),
            const SizedBox(height: 20),
            ListGroup(
              children: [
                for (final kind in PersonAddKind.values)
                  ListRow(
                    title: kind.title,
                    subtitle: kind.subtitle,
                    glyph: kind.glyph,
                    onTap: () {
                      // Close this sheet, then start from the page underneath.
                      nav.pop();
                      startPersonAdd(nav.context, person, kind);
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// People keep their capitals; tags are lowercase without the #.
String _cleanName(String raw, Tag tag) {
  final name = raw.trim().replaceAll(RegExp(r'^#'), '');
  return tag.isPerson ? name : name.toLowerCase();
}

class _RenameSheet extends StatefulWidget {
  const _RenameSheet({required this.tag});

  final Tag tag;

  @override
  State<_RenameSheet> createState() => _RenameSheetState();
}

class _RenameSheetState extends State<_RenameSheet> {
  late final _name = TextEditingController(text: widget.tag.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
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
            Text(
              widget.tag.isPerson ? 'Rename person' : 'Rename tag',
              style: context.type.headline.copyWith(fontSize: 26),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _name,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              style: context.type.body,
              textCapitalization: widget.tag.isPerson ? TextCapitalization.words : TextCapitalization.none,
              autocorrect: !widget.tag.isPerson,
              enableSuggestions: !widget.tag.isPerson,
              decoration: const InputDecoration(hintText: 'Name'),
            ),
            const SizedBox(height: 8),
            Text('Use a name that already exists to merge the two.', style: context.type.caption),
            const SizedBox(height: 18),
            VButton(
              label: 'Save',
              onPressed: _name.text.trim().isEmpty
                  ? null
                  : () {
                      HapticFeedback.mediumImpact();
                      Navigator.pop(context, _cleanName(_name.text, widget.tag));
                    },
            ),
          ],
        ),
      ),
    );
  }
}

/// Every person and tag (from the You tab).
class ManageTagsScreen extends ConsumerWidget {
  const ManageTagsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vc;
    final all = ref.watch(tagsProvider).value ?? const <Tag>[];
    final people = all.where((t) => t.isPerson).toList();
    final tags = all.where((t) => !t.isPerson).toList();
    final groups = ref.watch(groupsProvider);

    ListRow row(Tag t) => ListRow(
      title: t.isPerson ? t.name : '#${t.name}',
      subtitle: '${t.uses} ${t.uses == 1 ? 'memory' : 'memories'}',
      leading: t.isPerson ? PersonAvatar(person: t, size: 28) : VIcon(G.hash, size: 20, color: c.inkSoft),
      onTap: () => openTag(context, t),
    );

    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        largeTitle: 'People & tags',
      ),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
        children: [
          Text('People & tags', style: context.type.display.copyWith(fontSize: 36)),
          const SizedBox(height: 6),
          Text('Mentioning someone like “Mom’s” or a #tag while saving adds them here.', style: context.type.bodySoft),
          const SizedBox(height: 24),
          if (all.isEmpty)
            const EmptyState(
              title: 'No one here yet',
              subtitle: 'Try “Mom’s shoe size 7” or “#car” next time you save something.',
              mood: MascotMood.wink,
              size: 100,
            ),
          ListGroup(
            header: 'People',
            children: [
              ListRow(title: 'Add a person', glyph: G.plus, onTap: () => showAddPersonSheet(context)),
              ...people.map(row),
            ],
          ),
          const SizedBox(height: 24),
          ListGroup(
            header: 'Groups',
            children: [
              ListRow(
                title: groups.isEmpty ? 'Make a group' : 'Edit groups',
                subtitle: groups.isEmpty ? 'Like Family, Work or Friends' : groups.map((g) => g.name).join(', '),
                glyph: G.people,
                onTap: () => showGroupsSheet(context),
              ),
            ],
          ),
          const SizedBox(height: 24),
          if (tags.isNotEmpty) ListGroup(header: 'Tags', children: tags.map(row).toList()),
        ],
      ),
    );
  }
}
