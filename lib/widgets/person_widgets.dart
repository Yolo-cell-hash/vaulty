import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../data/memory_repository.dart' show MergeTargetChanged, nocaseKey;
import '../models/memory.dart';
import '../services/attachment_store.dart';
import '../services/ocr_service.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import 'adaptive.dart';
import 'common.dart';
import 'encrypted_image.dart';
import 'glass.dart';
import 'glyphs.dart';
import 'group_widgets.dart';
import 'read_only.dart';

/// A person's photo in a circle, or their monogram when they have none. The
/// photo is decrypted in memory, like every photo in the vault.
class PersonAvatar extends ConsumerWidget {
  const PersonAvatar({super.key, required this.person, this.size = 40, this.ring = false});

  final Tag person;
  final double size;

  /// Thin accent ring (the People row and a person's page).
  final bool ring;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final photo = person.isPerson ? ref.watch(personPhotoProvider(person.id)) : null;
    if (photo == null || photo.isPending) return Monogram(tag: person, size: size, ring: ring);
    final col = person.color(context.vc);
    final disc = SizedBox.square(
      dimension: size,
      child: ClipOval(child: EncryptedImage(attachment: photo)),
    );
    return Semantics(
      label: person.name,
      image: true,
      excludeSemantics: true,
      child: !ring
          ? disc
          : Container(
              padding: const EdgeInsets.all(2.5),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: col.withValues(alpha: .5), width: 1.2),
              ),
              child: disc,
            ),
    );
  }
}

/// The "New" bubble that starts the People row, like a highlights row.
class NewPersonBubble extends StatelessWidget {
  const NewPersonBubble({super.key, this.size = 54});

  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return Pressable(
      onTap: () => showAddPersonSheet(context),
      semanticLabel: 'Add a person',
      child: SizedBox(
        width: 62,
        child: Column(
          children: [
            Container(
              // The same footprint as a ringed avatar next to it.
              width: size + 5,
              height: size + 5,
              decoration: glassCircle(context),
              alignment: Alignment.center,
              child: VIcon(G.plus, size: size * .42, color: c.ink, stroke: 2),
            ),
            const SizedBox(height: 7),
            Text(
              'New',
              maxLines: 1,
              style: context.type.caption.copyWith(color: c.ink, fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
    );
  }
}

/// Camera or library, the way each platform asks. Null when cancelled.
Future<ImageSource?> pickPhotoSource(BuildContext context, {String? title}) {
  if (context.isCupertino) {
    return showActionSheet<ImageSource>(context, [
      ('Take a photo', ImageSource.camera),
      ('Choose from library', ImageSource.gallery),
    ], title: title);
  }
  return showModalBottomSheet<ImageSource>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.l, 0, Space.l, Space.l),
        child: ListGroup(
          header: title,
          children: [
            ListRow(title: 'Take a photo', glyph: G.scan, onTap: () => Navigator.pop(ctx, ImageSource.camera)),
            ListRow(title: 'Choose from library', glyph: G.image, onTap: () => Navigator.pop(ctx, ImageSource.gallery)),
          ],
        ),
      ),
    ),
  );
}

/// Asks where from, then encrypts the picked photo into the vault. Null when
/// nothing was picked. The caller owns the file: remove it if it isn't kept.
Future<Attachment?> pickPhoto(BuildContext context, {String? title}) async {
  final source = await pickPhotoSource(context, title: title);
  if (source == null) return null;
  final file = await OcrService.pickImage(source);
  if (file == null) return null;
  return AttachmentStore.importFile(file);
}

/// Adds someone from the People row: a name and, if they like, a photo.
/// Returns the person, or null when closed.
Future<Tag?> showAddPersonSheet(BuildContext context) {
  if (blockedWhileReadOnly(context)) return Future.value();
  return showVSheet<Tag>(context, (_) => const PersonSheet(), isScrollControlled: true, editing: true);
}

/// Changes a person's name and photo from their page. Returns the person as
/// saved (another id when the new name merged them into someone), or null.
Future<Tag?> showEditPersonSheet(BuildContext context, Tag person) {
  if (blockedWhileReadOnly(context)) return Future.value();
  return showVSheet<Tag>(context, (_) => PersonSheet(person: person), isScrollControlled: true, editing: true);
}

/// Name and photo for a new person, or for [person] when editing.
class PersonSheet extends ConsumerStatefulWidget {
  const PersonSheet({super.key, this.person, this.pickPhotoForTest});

  final Tag? person;

  /// Stands in for the photo picker in widget tests.
  @visibleForTesting
  final Future<Attachment?> Function()? pickPhotoForTest;

  @override
  ConsumerState<PersonSheet> createState() => _PersonSheetState();
}

class _PersonSheetState extends ConsumerState<PersonSheet> {
  late final _name = TextEditingController(text: widget.person?.name ?? '');

  /// The photo as it is on the sheet: the person's current one, a new one
  /// picked here, or none.
  Attachment? _photo;
  bool _photoChanged = false;

  /// Photos picked on this sheet and encrypted, not yet saved to anyone.
  final _picked = <Attachment>[];
  bool _saving = false;
  bool _saved = false;

  /// The groups ticked on the sheet ([GroupPicker]'s picks).
  late Set<String> _groups;

  static const _ideas = ['Mom', 'Dad', 'Partner', 'Sister', 'Brother', 'Grandma', 'Bestie'];

  bool get _editing => widget.person != null;

  @override
  void initState() {
    super.initState();
    final p = widget.person;
    if (p != null) _photo = ref.read(personPhotoProvider(p.id));
    // Someone added while a group is picked on the home screen starts in it.
    final home = ref.read(groupFilterProvider).group;
    _groups = p != null ? currentPicks(ref, p.id) : {?home?.id};
  }

  @override
  void dispose() {
    _name.dispose();
    // Closed without saving: the photos picked here belong to no one. A save
    // still running when the sheet goes tidies up after itself instead.
    if (!_saved && !_saving) _dropUnused();
    super.dispose();
  }

  Future<void> _choosePhoto() async {
    if (_saving) return;
    final picked = widget.pickPhotoForTest != null
        ? await widget.pickPhotoForTest!()
        : await pickPhoto(context, title: _photo == null ? 'Add a photo' : 'Change photo');
    if (picked == null) return;
    if (!mounted) {
      // The sheet closed while the photo was being stored.
      await AttachmentStore.remove(picked);
      return;
    }
    HapticFeedback.selectionClick();
    _picked.add(picked);
    setState(() {
      _photo = picked;
      _photoChanged = true;
    });
  }

  void _removePhoto() {
    if (_saving) return;
    HapticFeedback.selectionClick();
    setState(() {
      _photo = null;
      _photoChanged = true;
    });
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty || _saving) return;
    final original = widget.person;
    // A rename onto someone already here merges the two: ask first, and merge
    // into exactly the person asked about. Names compare as the database does.
    Tag? other;
    if (original != null && nocaseKey(name) != nocaseKey(original.name)) {
      other = ref
          .read(peopleProvider)
          .where((t) => t.id != original.id && nocaseKey(t.name) == nocaseKey(name))
          .firstOrNull;
      if (other != null) {
        final ok = await confirmDialog(
          context,
          title: 'Merge ${original.name} into ${other.name}?',
          message: '${other.name} is already here, so their memories and groups come together under ${other.name}.',
          confirm: 'Merge',
        );
        if (!ok || !mounted) return;
      }
    }
    // What this save stores, fixed before the first await: the photo can't
    // change underneath it, and cleanup keeps exactly this one.
    final photo = _photo;
    final photoChanged = _photoChanged;
    final picks = _groups;
    setState(() => _saving = true);
    final vault = ref.read(vaultProvider.notifier);
    // Still readable if the sheet closes while this saves.
    final container = ProviderScope.containerOf(context, listen: false);
    final nav = Navigator.of(context);
    final sheet = ModalRoute.of(context);
    final toast = toaster(context);
    try {
      if (original == null) {
        final groups = await resolveGroupPicks(vault, picks);
        final person = await vault.addPerson(name, photo: photo, groups: groups);
        _saved = true;
        _dropUnused(keep: photo);
        HapticFeedback.mediumImpact();
        // Closed while saving: the page underneath stays where it is.
        closePage(nav, sheet, person);
        toast('Added $name', icon: G.people);
        return;
      }
      var id = original.id;
      if (name != original.name) {
        id = await vault.updateTag(
          Tag(id: original.id, name: name, kind: TagKind.person),
          confirmed: true,
          mergeInto: other?.id,
        );
      }
      if (photoChanged) {
        await vault.setPersonPhoto(Tag(id: id, name: name, kind: TagKind.person), photo);
      }
      final groups = await resolveGroupPicks(vault, picks);
      // Merged into someone: they keep their own groups and gain these.
      await vault.setPersonGroups(
        Tag(id: id, name: name, kind: TagKind.person),
        id == original.id ? groups : {...groups, for (final g in container.read(personGroupsProvider(id))) g.id},
      );
      _saved = true;
      _dropUnused(keep: photoChanged ? photo : null);
      HapticFeedback.mediumImpact();
      closePage(nav, sheet, Tag(id: id, name: name, kind: TagKind.person));
      if (id != original.id) toast('Merged into ${other?.name ?? name}', icon: G.people);
    } on ReadOnlyVault catch (e) {
      _saving = false;
      if (mounted) {
        setState(() {});
      } else {
        _dropUnused();
      }
      toast(e.message, icon: G.lock);
    } on MergeTargetChanged {
      // Sync renamed someone while the question was up: nothing was saved.
      _saving = false;
      if (mounted) setState(() {});
      toast('Someone was renamed on another phone just now. Check the name and save again.', icon: G.warning);
    }
  }

  /// Photos picked here and then swapped for another: nobody uses them.
  void _dropUnused({Attachment? keep}) {
    for (final a in _picked.where((a) => a.id != keep?.id)) {
      AttachmentStore.remove(a);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final typed = _name.text.trim();
    final known = ref.watch(peopleProvider);
    final ideas = _editing
        ? const <String>[]
        : _ideas.where((i) => !known.any((t) => t.name.toLowerCase() == i.toLowerCase())).take(5).toList();
    final preview = Tag(id: widget.person?.id ?? 'new', name: typed.isEmpty ? '?' : typed, kind: TagKind.person);
    // Named as they already are, not as typed just now (#89).
    final other = known.where((t) => t.name.toLowerCase() == typed.toLowerCase()).firstOrNull;
    final taken = other != null;
    final exists = !_editing && taken;
    final merges = _editing && typed.toLowerCase() != widget.person!.name.toLowerCase() && taken;

    return Padding(
      padding: EdgeInsets.fromLTRB(Space.page, 0, Space.page, MediaQuery.viewInsetsOf(context).bottom + 16),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _editing ? 'Edit ${widget.person!.name}' : 'Add a person',
                style: context.type.headline.copyWith(fontSize: 26),
              ),
              const SizedBox(height: 4),
              Text(
                _editing
                    ? 'Their name, photo and groups, here and on your other phones.'
                    : 'Add a photo so you can spot them at a glance.',
                style: context.type.bodySoft,
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Pressable(
                    onTap: _saving ? null : _choosePhoto,
                    semanticLabel: _photo == null ? 'Add a photo' : 'Change photo',
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        SizedBox.square(
                          dimension: 84,
                          child: _photo != null && !_photo!.isPending
                              ? ClipOval(
                                  key: const ValueKey('person-photo'),
                                  child: EncryptedImage(attachment: _photo!),
                                )
                              : typed.isEmpty
                              ? DecoratedBox(
                                  decoration: glassCircle(context),
                                  child: Center(child: VIcon(G.image, size: 28, color: c.inkSoft)),
                                )
                              : Monogram(tag: preview, size: 84),
                        ),
                        Positioned(
                          right: -2,
                          bottom: -2,
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(color: c.brandDeep, shape: BoxShape.circle),
                            alignment: Alignment.center,
                            child: VIcon(_photo == null ? G.plus : G.pen, size: 15, color: Colors.white, stroke: 2),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        VButton(
                          label: _photo == null ? 'Add a photo' : 'Change photo',
                          icon: G.image,
                          kind: ButtonStyleKind.outline,
                          height: 44,
                          onPressed: _saving ? null : _choosePhoto,
                        ),
                        if (_photo != null)
                          VButton(
                            label: 'Remove photo',
                            kind: ButtonStyleKind.ghost,
                            height: 40,
                            onPressed: _saving ? null : _removePhoto,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _name,
                autofocus: !_editing,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _save(),
                textCapitalization: TextCapitalization.words,
                autocorrect: false,
                enableSuggestions: false,
                style: context.type.body,
                decoration: InputDecoration(
                  hintText: 'Name, like Mom or Joe',
                  prefixIcon: Padding(
                    padding: const EdgeInsets.all(13),
                    child: VIcon(G.person, size: 18, color: c.inkSoft),
                  ),
                ),
              ),
              if (exists || merges) ...[
                const SizedBox(height: 8),
                Text(
                  exists
                      ? '${other.name} is already here. Saving adds the photo to them.'
                      : 'Someone called ${other.name} is already here, so the two will be merged.',
                  style: context.type.caption,
                ),
              ],
              if (ideas.isNotEmpty && typed.isEmpty) ...[
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final i in ideas)
                      VChip(
                        label: i,
                        onTap: () {
                          _name.text = i;
                          _name.selection = TextSelection.collapsed(offset: i.length);
                          setState(() {});
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 22),
              const Eyebrow('Groups'),
              const SizedBox(height: 10),
              GroupPicker(picked: _groups, enabled: !_saving, onChanged: (g) => setState(() => _groups = g)),
              const SizedBox(height: 20),
              VButton(label: _editing ? 'Save' : 'Add person', busy: _saving, onPressed: typed.isEmpty ? null : _save),
            ],
          ),
        ),
      ),
    );
  }
}
