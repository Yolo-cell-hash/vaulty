import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../models/memory.dart';
import '../services/photo_sync.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import 'viewer_controller.dart';

/// Photo types the website takes, by file extension.
const webPhotoTypes = {
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'webp': 'image/webp',
  'gif': 'image/gif',
};

/// Picks photos in the browser. Swapped out in tests.
typedef PhotoPicker = Future<List<NewPhoto>> Function();

Future<List<NewPhoto>> pickWebPhotos() async {
  final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: webPhotoTypes.keys.toList());
  return [
    for (final f in files)
      if (webPhotoTypes[f.extension?.toLowerCase()] case final mime?)
        NewPhoto(bytes: await f.readAsBytes(), mimeType: mime),
  ];
}

/// Adds or changes one item from the website, the way the phone's editor
/// does. Pops true once saved.
class WebEditor extends StatefulWidget {
  const WebEditor({super.key, required this.controller, required this.memory, this.isNew = false, this.pick});

  final ViewerController controller;
  final Memory memory;
  final bool isNew;
  final PhotoPicker? pick;

  @override
  State<WebEditor> createState() => _WebEditorState();
}

class _Detail {
  _Detail(this.id, String key, String value)
    : key = TextEditingController(text: key),
      value = TextEditingController(text: value);
  final String id;
  final TextEditingController key;
  final TextEditingController value;
}

class _WebEditorState extends State<WebEditor> {
  static const _uuid = Uuid();

  late final _title = TextEditingController(text: widget.memory.title);
  late final _notes = TextEditingController(text: widget.memory.rawContent);
  late final _people = TextEditingController(
    text: widget.memory.tags.where((t) => t.isPerson).map((t) => t.name).join(', '),
  );
  late final _tags = TextEditingController(
    text: widget.memory.tags.where((t) => !t.isPerson).map((t) => t.name).join(', '),
  );
  late MemoryCategory _category = widget.memory.category;
  late DateTime? _date = widget.memory.expiryDate;
  late Recurrence _recurrence = widget.memory.recurrence;
  late bool _sensitive = widget.memory.isSensitive;
  late final List<_Detail> _details = [for (final m in widget.memory.metadata) _Detail(m.id, m.key, m.value)];
  final _remove = <String>{};
  final _add = <NewPhoto>[];
  bool _saving = false;

  /// The version this edit started from, so a save can't undo a newer one.
  /// Read when the editor opens, not at save time.
  int? _baseVersion;

  @override
  void initState() {
    super.initState();
    _baseVersion = widget.isNew ? null : widget.controller.versionOf(widget.memory.id);
  }

  List<WebPhoto> get _existing {
    final state = widget.controller.state;
    final all = state is ViewerOpen ? state.photos[widget.memory.id] ?? const <WebPhoto>[] : const <WebPhoto>[];
    return [
      for (final p in all)
        if (!_remove.contains(p.id)) p,
    ];
  }

  @override
  void dispose() {
    for (final c in [_title, _notes, _people, _tags]) {
      c.dispose();
    }
    for (final d in _details) {
      d.key.dispose();
      d.value.dispose();
    }
    super.dispose();
  }

  List<Tag> _tagsFrom(String text, TagKind kind) {
    final old = widget.memory.tags.where((t) => t.kind == kind);
    final out = <Tag>[];
    for (final raw in text.split(',')) {
      final name = raw.trim();
      if (name.isEmpty || out.any((t) => t.name.toLowerCase() == name.toLowerCase())) continue;
      final same = old.where((t) => t.name.toLowerCase() == name.toLowerCase()).firstOrNull;
      // Phones match tags by name, so a new one only needs a fresh id.
      out.add(same ?? Tag(id: _uuid.v4(), name: name, kind: kind));
    }
    return out;
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? now,
      firstDate: DateTime(1900),
      lastDate: DateTime(now.year + 100),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _pickPhotos() async {
    final List<NewPhoto> picked;
    try {
      picked = await (widget.pick ?? pickWebPhotos)();
    } on Object {
      if (mounted) toaster(context)('Couldn’t open that file.', icon: G.close);
      return;
    }
    if (!mounted) return;
    final tooBig = picked.where((p) => p.bytes.length > PhotoSync.maxPhotoBytes).length;
    setState(() => _add.addAll(picked.where((p) => p.bytes.length <= PhotoSync.maxPhotoBytes)));
    if (tooBig > 0) {
      toaster(context)(
        tooBig == 1
            ? 'One photo is over 10 MB, so it wasn’t added.'
            : '$tooBig photos are over 10 MB, so they weren’t added.',
        icon: G.close,
      );
    }
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      toaster(context)('Give it a title first.', icon: G.close);
      return;
    }
    final memory = widget.memory.copyWith(
      title: title,
      rawContent: _notes.text.trim(),
      category: _category,
      isSensitive: _sensitive,
      expiryDate: _date,
      clearExpiry: _date == null,
      recurrence: _date == null ? Recurrence.none : _recurrence,
      metadata: [
        for (final d in _details)
          if (d.key.text.trim().isNotEmpty || d.value.text.trim().isNotEmpty)
            MetaEntry(id: d.id, key: d.key.text.trim(), value: d.value.text.trim()),
      ],
      tags: [..._tagsFrom(_people.text, TagKind.person), ..._tagsFrom(_tags.text, TagKind.tag)],
    );
    setState(() => _saving = true);
    try {
      await widget.controller.save(memory, add: _add, remove: _remove, baseVersion: _baseVersion);
      if (mounted) Navigator.of(context).pop(true);
    } on ViewerActionFailed catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      toaster(context)(e.message, icon: G.close);
      // Out of date or ended: close, so the page shows what's there now.
      if (e.changedElsewhere || widget.controller.state is! ViewerOpen) Navigator.of(context).pop(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final existing = _existing;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(Space.page, 24, Space.page, 40),
              children: [
                Row(
                  children: [
                    VIconButton(
                      G.close,
                      label: 'Close',
                      onTap: _saving ? null : () => Navigator.of(context).pop(false),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text(widget.isNew ? 'New item' : 'Edit item', style: context.type.headline)),
                    VButton(label: 'Save', expand: false, height: 44, busy: _saving, onPressed: _saving ? null : _save),
                  ],
                ),
                const SizedBox(height: 24),
                TextField(
                  controller: _title,
                  autofocus: widget.isNew,
                  decoration: const InputDecoration(labelText: 'Title'),
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<MemoryCategory>(
                  initialValue: _category,
                  decoration: const InputDecoration(labelText: 'Kind'),
                  items: [for (final c in MemoryCategory.values) DropdownMenuItem(value: c, child: Text(c.label))],
                  onChanged: (c) => setState(() => _category = c ?? _category),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: VButton(
                        label: _date == null ? 'Add a date' : DateFormat.yMMMd().format(_date!),
                        icon: G.calendar,
                        kind: ButtonStyleKind.outline,
                        height: 48,
                        onPressed: _pickDate,
                      ),
                    ),
                    if (_date != null) ...[
                      const SizedBox(width: 8),
                      VIconButton(G.close, label: 'Remove the date', onTap: () => setState(() => _date = null)),
                    ],
                  ],
                ),
                if (_date != null) ...[
                  const SizedBox(height: 14),
                  DropdownButtonFormField<Recurrence>(
                    initialValue: _recurrence,
                    decoration: const InputDecoration(labelText: 'Repeats'),
                    items: [for (final r in Recurrence.values) DropdownMenuItem(value: r, child: Text(r.label))],
                    onChanged: (r) => setState(() => _recurrence = r ?? _recurrence),
                  ),
                ],
                const SizedBox(height: 14),
                TextField(
                  controller: _notes,
                  minLines: 3,
                  maxLines: 10,
                  decoration: const InputDecoration(labelText: 'Notes'),
                ),
                const SizedBox(height: 20),
                Text('Details', style: context.type.eyebrow),
                const SizedBox(height: 8),
                for (final d in _details)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: d.key,
                            decoration: const InputDecoration(hintText: 'Label'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: d.value,
                            decoration: const InputDecoration(hintText: 'Value'),
                          ),
                        ),
                        VIconButton(
                          G.trash,
                          label: 'Remove this detail',
                          onTap: () => setState(() => _details.remove(d)),
                        ),
                      ],
                    ),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: VButton(
                    label: 'Add a detail',
                    icon: G.plus,
                    kind: ButtonStyleKind.outline,
                    expand: false,
                    height: 40,
                    onPressed: () => setState(() => _details.add(_Detail(_uuid.v4(), '', ''))),
                  ),
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: _people,
                  decoration: const InputDecoration(labelText: 'People', hintText: 'Mom, Joe'),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _tags,
                  decoration: const InputDecoration(labelText: 'Tags', hintText: 'car, home'),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Sensitive', style: context.type.body),
                  subtitle: Text('Hidden until you choose Show', style: context.type.caption),
                  value: _sensitive,
                  onChanged: (v) => setState(() => _sensitive = v),
                ),
                const SizedBox(height: 12),
                Text('Photos', style: context.type.eyebrow),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final p in existing)
                      _Thumb(
                        image: FutureBuilder(
                          future: widget.controller.photo(widget.memory.id, p.id),
                          builder: (context, snap) => snap.data == null
                              ? const Center(child: Spinner())
                              : Image.memory(snap.data!, fit: BoxFit.cover),
                        ),
                        onRemove: () => setState(() => _remove.add(p.id)),
                      ),
                    for (final p in _add)
                      _Thumb(
                        image: Image.memory(p.bytes, fit: BoxFit.cover),
                        onRemove: () => setState(() => _add.remove(p)),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: VButton(
                    label: 'Add photos',
                    icon: G.image,
                    kind: ButtonStyleKind.outline,
                    expand: false,
                    height: 40,
                    onPressed: _saving ? null : _pickPhotos,
                  ),
                ),
                const SizedBox(height: 6),
                Text('JPG, PNG, WebP or GIF, up to 10 MB each.', style: context.type.caption),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.image, required this.onRemove});

  final Widget image;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 96,
    height: 96,
    child: Stack(
      fit: StackFit.expand,
      children: [
        ClipRRect(borderRadius: BorderRadius.circular(Radii.m), child: image),
        Positioned(
          top: 2,
          right: 2,
          child: VIconButton(G.close, label: 'Remove this photo', onTap: onRemove),
        ),
      ],
    ),
  );
}
