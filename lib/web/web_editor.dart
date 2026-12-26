import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../models/memory.dart';
import '../services/pdf_file.dart';
import '../services/photo_sync.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart' hide Wordmark;
import '../widgets/glyphs.dart';
import '../widgets/pdf_tile.dart';
import 'vault_view.dart' show webDate;
import 'page_files.dart';
import 'viewer_controller.dart';
import 'web_look.dart';

/// File types the website takes, by file extension.
const webPhotoTypes = {
  'pdf': Attachment.pdfType,
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'webp': 'image/webp',
  'gif': 'image/gif',
};

/// Said beside the button that picks them.
const webFileTypes = 'PDF, JPG, PNG, WebP or GIF, up to ${PhotoSync.maxPhotoMb} MB each.';

/// Picks photos and PDFs in the browser. Swapped out in tests.
typedef PhotoPicker = Future<List<NewPhoto>> Function();

Future<List<NewPhoto>> pickWebPhotos() async {
  final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: webPhotoTypes.keys.toList());
  return [
    for (final f in files)
      if (webPhotoTypes.containsKey(_extension(f.name))) _newPhoto(f.name, await f.readAsBytes()),
  ];
}

/// The picked files that can be kept, and what to say about the rest.
({List<NewPhoto> fits, String? refused}) checkPicked(List<NewPhoto> picked) {
  final fits = <NewPhoto>[];
  var tooBig = 0, notPdf = 0;
  for (final p in picked) {
    if (p.bytes.length > PhotoSync.maxPhotoBytes) {
      tooBig++;
    } else if (p.isPdf && !PdfFile.looksRight(p.bytes)) {
      notPdf++;
    } else {
      fits.add(p);
    }
  }
  final said = [
    if (tooBig == 1) 'One file is over ${PhotoSync.maxPhotoMb} MB, so it wasn’t added.',
    if (tooBig > 1) '$tooBig files are over ${PhotoSync.maxPhotoMb} MB, so they weren’t added.',
    if (notPdf == 1) 'One file isn’t really a PDF, so it wasn’t added.',
    if (notPdf > 1) '$notPdf files aren’t really PDFs, so they weren’t added.',
  ];
  return (fits: fits, refused: said.isEmpty ? null : said.join(' '));
}

/// Reads files dropped or pasted into the page. Ones that can't be kept aren't
/// read at all; [refused] says why.
Future<({List<NewPhoto> photos, String? refused})> readPageFiles(List<PageFile> files) async {
  final read = <NewPhoto>[];
  var tooBig = 0, other = 0, failed = 0;
  for (final f in files) {
    if (!webPhotoTypes.containsKey(_extension(f.name))) {
      other++;
    } else if (f.size > PhotoSync.maxPhotoBytes) {
      tooBig++;
    } else {
      try {
        read.add(_newPhoto(f.name, await f.read()));
      } on Object {
        failed++;
      }
    }
  }
  final (:fits, :refused) = checkPicked(read);
  final said = [
    if (tooBig == 1) 'One file is over ${PhotoSync.maxPhotoMb} MB, so it wasn’t added.',
    if (tooBig > 1) '$tooBig files are over ${PhotoSync.maxPhotoMb} MB, so they weren’t added.',
    if (other > 0) 'Only PDFs and JPG, PNG, WebP or GIF photos can be added.',
    if (failed == 1) 'One file couldn’t be opened.',
    if (failed > 1) '$failed files couldn’t be opened.',
    ?refused,
  ];
  return (photos: fits, refused: said.isEmpty ? null : said.join(' '));
}

String _extension(String name) => name.split('.').last.toLowerCase();

NewPhoto _newPhoto(String name, Uint8List bytes) {
  final mime = webPhotoTypes[_extension(name)]!;
  // Only a PDF shows its name.
  return NewPhoto(bytes: bytes, mimeType: mime, name: mime == Attachment.pdfType ? Attachment.cleanName(name) : null);
}

/// Asks before throwing away something typed. True when it may go.
Future<bool> confirmDiscard(BuildContext context, {bool saving = false}) => saving
    ? confirmDialog(
        context,
        title: 'Leave before it’s saved?',
        message: 'Vaulty is still saving this. If you leave now, it may not be saved.',
        confirm: 'Leave',
        destructive: true,
      )
    : confirmDialog(
        context,
        title: 'Discard your changes?',
        message: 'What you changed here won’t be saved.',
        confirm: 'Discard',
        destructive: true,
      );

/// Adds or changes one item, in the page, the way the phone's editor does.
/// Calls [onDone] with true once saved, false when closed without saving.
class WebEditor extends StatefulWidget {
  const WebEditor({
    super.key,
    required this.controller,
    required this.memory,
    required this.onDone,
    this.isNew = false,
    this.pick,
    this.initialPhotos = const [],
    this.onDelete,
  });

  final ViewerController controller;
  final Memory memory;
  final bool isNew;
  final PhotoPicker? pick;

  /// Files picked before the editor opened (from "Just say it").
  final List<NewPhoto> initialPhotos;
  final ValueChanged<bool> onDone;
  final VoidCallback? onDelete;

  @override
  State<WebEditor> createState() => WebEditorState();
}

class _Detail {
  _Detail(this.id, String key, String value)
    : key = TextEditingController(text: key),
      value = TextEditingController(text: value);
  final String id;
  final TextEditingController key;
  final TextEditingController value;
}

class WebEditorState extends State<WebEditor> {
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
  late final _add = <NewPhoto>[...widget.initialPhotos];
  bool _saving = false;
  late bool _dirty = widget.isNew && (widget.memory.title.isNotEmpty || widget.initialPhotos.isNotEmpty);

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

  /// When a passport or visa needs renewing, as typed so far.
  String? get _renewal => widget.memory
      .copyWith(
        title: _title.text,
        rawContent: _notes.text,
        expiryDate: _date,
        clearExpiry: _date == null,
        recurrence: _recurrence,
        metadata: _metadata,
      )
      .renewalText(webDate);

  /// The details as typed so far.
  List<MetaEntry> get _metadata => [
    for (final d in _details)
      if (d.value.text.trim().isNotEmpty) MetaEntry(id: d.id, key: d.key.text.trim(), value: d.value.text.trim()),
  ];

  void _change(VoidCallback fn) => setState(() {
    fn();
    _dirty = true;
  });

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
    if (picked != null) _change(() => _date = picked);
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
    final (:fits, :refused) = checkPicked(picked);
    if (fits.isNotEmpty) _change(() => _add.addAll(fits));
    if (refused != null) toaster(context)(refused, icon: G.close);
  }

  Future<void> _takeFiles(List<PageFile> files) async {
    if (_saving) return;
    final (:photos, :refused) = await readPageFiles(files);
    if (!mounted) return;
    if (photos.isNotEmpty) _change(() => _add.addAll(photos));
    if (refused != null) toaster(context)(refused, icon: G.close);
  }

  /// Whether the editor may close: asks first when something here isn't saved.
  /// Everything that leads away from the editor goes through this.
  Future<bool> confirmLeave() async {
    if (!_dirty && !_saving) return true;
    return confirmDiscard(context, saving: _saving);
  }

  Future<void> _cancel() async {
    if (await confirmLeave() && mounted) widget.onDone(false);
  }

  Future<void> _save() async {
    if (_saving) return;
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
      metadata: _metadata,
      tags: [..._tagsFrom(_people.text, TagKind.person), ..._tagsFrom(_tags.text, TagKind.tag)],
    );
    setState(() => _saving = true);
    final page = ModalRoute.of(context);
    try {
      await widget.controller.save(memory, add: _add, remove: _remove, baseVersion: _baseVersion);
      if (!mounted) return;
      // Saved while being asked whether to leave: the question is moot.
      if (page != null && !page.isCurrent) Navigator.of(context).popUntil((r) => r == page);
      widget.onDone(true);
    } on ViewerActionFailed catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      toaster(context)(e.message, icon: G.close);
      // Out of date or ended: close, so the page shows what's there now.
      if (e.changedElsewhere || widget.controller.state is! ViewerOpen) widget.onDone(false);
    }
  }

  // ---------------------------------------------------------------- view --

  Widget _field(String key, TextEditingController c, {String? hint, int lines = 1, TextStyle? style}) => TextField(
    key: ValueKey(key),
    controller: c,
    minLines: lines,
    maxLines: lines == 1 ? 1 : 12,
    onChanged: (_) => setState(() => _dirty = true),
    style: style ?? webText(context, 15.5),
    decoration: webField(context, hint: hint),
  );

  Widget _header(BuildContext context, bool narrow) {
    final c = context.vc;
    final title = widget.isNew
        ? 'New item'
        : 'Edit ${_title.text.trim().isEmpty ? widget.memory.title : _title.text.trim()}';
    final buttons = Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        WebButton(
          label: 'Cancel',
          kind: WebButtonKind.glass,
          flat: true,
          height: 48,
          onPressed: _saving ? null : _cancel,
        ),
        WebButton(
          label: widget.isNew ? 'Save to vault' : 'Save changes',
          icon: G.check,
          height: 48,
          busy: _saving,
          onPressed: _saving ? null : _save,
        ),
      ],
    );
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: webHeading(context, narrow ? 28 : 36)),
        const SizedBox(height: 4),
        Text(
          _dirty ? 'Changes not saved yet' : (widget.isNew ? 'Fill in what you know.' : 'Nothing changed yet'),
          style: webText(context, 14.5, weight: FontWeight.w500, color: _dirty ? c.warn : c.inkSoft),
        ),
      ],
    );
    if (narrow) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          heading,
          const SizedBox(height: 14),
          Align(alignment: Alignment.centerLeft, child: buttons),
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: heading),
        const SizedBox(width: 16),
        buttons,
      ],
    );
  }

  Widget _left(BuildContext context) {
    final c = context.vc, w = context.web;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const FieldLabel('Title'),
        _field(
          'title',
          _title,
          hint: 'Passport',
          style: webText(context, 19, weight: FontWeight.w600),
        ),
        const SizedBox(height: 18),
        const FieldLabel('Kind'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final k in MemoryCategory.values)
              Semantics(
                button: true,
                selected: _category == k,
                child: Material(
                  color: _category == k ? c.ink : w.field,
                  shape: StadiumBorder(side: BorderSide(color: _category == k ? c.ink : w.fieldLine)),
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: () => _change(() => _category = k),
                    child: Container(
                      height: 46,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          VIcon(k.glyph, size: 17, color: _category == k ? c.onInk : k.color(c)),
                          const SizedBox(width: 8),
                          Text(
                            k.label,
                            style: webText(
                              context,
                              14.5,
                              weight: FontWeight.w600,
                              color: _category == k ? c.onInk : c.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 18),
        LayoutBuilder(
          builder: (context, box) {
            final date = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const FieldLabel('Date'),
                Row(
                  children: [
                    Expanded(
                      child: Material(
                        color: w.field,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: BorderSide(color: w.fieldLine),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: _pickDate,
                          child: Container(
                            height: 50,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Row(
                              children: [
                                VIcon(G.calendar, size: 18, color: c.inkSoft),
                                const SizedBox(width: 10),
                                Text(
                                  _date == null ? 'Add a date' : webDate(_date!),
                                  style: webText(context, 15.5, color: _date == null ? c.inkFaint : c.ink),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_date != null) ...[
                      const SizedBox(width: 6),
                      WebIconButton(G.close, label: 'Remove the date', onTap: () => _change(() => _date = null)),
                    ],
                  ],
                ),
              ],
            );
            final repeats = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const FieldLabel('Repeats'),
                DropdownButtonFormField<Recurrence>(
                  initialValue: _recurrence,
                  isExpanded: true,
                  decoration: webField(context, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13)),
                  style: webText(context, 15.5),
                  borderRadius: BorderRadius.circular(16),
                  items: [
                    for (final r in Recurrence.values)
                      DropdownMenuItem(
                        value: r,
                        child: Text(r.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: _date == null ? null : (r) => _change(() => _recurrence = r ?? _recurrence),
                ),
              ],
            );
            if (box.maxWidth < 460) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [date, const SizedBox(height: 18), repeats],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: date),
                const SizedBox(width: 12),
                Expanded(flex: 2, child: repeats),
              ],
            );
          },
        ),
        if (_renewal case final text?) ...[
          const SizedBox(height: 10),
          Text(text, style: webText(context, 13.5, color: c.inkSoft, height: 1.4)),
        ],
        const SizedBox(height: 22),
        const FieldLabel('Details'),
        for (final d in _details)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: d.key,
                    onChanged: (_) => setState(() => _dirty = true),
                    style: webText(context, 15, weight: FontWeight.w600),
                    decoration: webField(context, hint: 'Label'),
                    // Same line height for both fonts, so the two boxes line up.
                    strutStyle: const StrutStyle(fontSize: 15, height: 1.3, forceStrutHeight: true),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: d.value,
                    onChanged: (_) => setState(() => _dirty = true),
                    style: context.type.mono(15, c.ink),
                    decoration: webField(context, hint: 'Value'),
                    // Same line height for both fonts, so the two boxes line up.
                    strutStyle: const StrutStyle(fontSize: 15, height: 1.3, forceStrutHeight: true),
                  ),
                ),
                WebIconButton(
                  G.trash,
                  label: 'Remove ${d.key.text.trim().isEmpty ? 'this detail' : d.key.text.trim()}',
                  onTap: () => _change(() => _details.remove(d)),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: WebButton(
            label: 'Add a detail',
            icon: G.plus,
            kind: WebButtonKind.glass,
            flat: true,
            height: 42,
            onPressed: () => _change(() => _details.add(_Detail(_uuid.v4(), '', ''))),
          ),
        ),
        const SizedBox(height: 22),
        const FieldLabel('Notes'),
        _field('notes', _notes, hint: 'Anything else worth keeping', lines: 4),
      ],
    );
  }

  Widget _right(BuildContext context) {
    final c = context.vc, w = context.web;
    final existing = _existing;
    final thumbs = [
      for (final p in existing)
        _Thumb(
          pdf: p.isPdf,
          image: p.isPdf
              ? PdfTile(name: p.name, onTap: null)
              : FutureBuilder(
                  future: widget.controller.photo(widget.memory.id, p.id),
                  builder: (context, snap) =>
                      snap.data == null ? const Center(child: Spinner()) : Image.memory(snap.data!, fit: BoxFit.cover),
                ),
          onRemove: () => _change(() => _remove.add(p.id)),
        ),
      for (final p in _add)
        _Thumb(
          pdf: p.isPdf,
          image: p.isPdf ? PdfTile(name: p.name, onTap: null) : Image.memory(p.bytes, fit: BoxFit.cover),
          onRemove: () => _change(() => _add.remove(p)),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const FieldLabel('Photos & PDFs'),
        if (thumbs.isNotEmpty) ...[
          LayoutBuilder(
            builder: (context, box) {
              final cell = (box.maxWidth - 10) / 2;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [for (final t in thumbs) SizedBox(width: cell, height: 110, child: t)],
              );
            },
          ),
          const SizedBox(height: 10),
        ],
        DashedBox(
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: _saving ? null : _pickPhotos,
              child: SizedBox(
                height: 64,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    VIcon(G.upload, size: 19, color: c.brand),
                    const SizedBox(width: 9),
                    Text(
                      'Choose files',
                      style: webText(context, 15, weight: FontWeight.w600, color: c.brand),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(webFileTypes, style: webText(context, 13, color: c.inkSoft)),
        const SizedBox(height: 22),
        const FieldLabel('People'),
        _field('people', _people, hint: 'Mom, Joe'),
        const SizedBox(height: 18),
        const FieldLabel('Tags'),
        _field('tags', _tags, hint: 'car, home'),
        const SizedBox(height: 18),
        Container(
          decoration: BoxDecoration(
            color: w.field,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: w.fieldLine),
          ),
          padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
          child: Row(
            children: [
              VIcon(G.lock, size: 19, color: c.brand),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Secret', style: webText(context, 15.5, weight: FontWeight.w600)),
                    Text('Hidden until you choose Show', style: webText(context, 13, color: c.inkSoft)),
                  ],
                ),
              ),
              Switch(
                value: _sensitive,
                activeThumbColor: Colors.white,
                activeTrackColor: c.brand,
                onChanged: (v) => _change(() => _sensitive = v),
              ),
            ],
          ),
        ),
        if (widget.onDelete != null) ...[
          const SizedBox(height: 22),
          WebButton(
            label: 'Delete this item',
            icon: G.trash,
            kind: WebButtonKind.danger,
            height: 46,
            onPressed: _saving ? null : widget.onDelete,
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): _save,
        const SingleActivator(LogicalKeyboardKey.escape): _cancel,
      },
      child: TakesFiles(
        onFiles: _takeFiles,
        label: 'Drop to add to this item',
        radius: 28,
        child: LayoutBuilder(
          builder: (context, box) {
            final narrow = box.maxWidth < 760;
            final body = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(context, narrow),
                const SizedBox(height: 22),
                Container(
                  decoration: webGlass(context, radius: 28),
                  padding: EdgeInsets.all(narrow ? 18 : 26),
                  child: narrow
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [_left(context), const SizedBox(height: 26), _right(context)],
                        )
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 3, child: _left(context)),
                            const SizedBox(width: 28),
                            Expanded(flex: 2, child: _right(context)),
                          ],
                        ),
                ),
              ],
            );
            if (!box.hasBoundedHeight) return body;
            return SingleChildScrollView(padding: const EdgeInsets.fromLTRB(8, 6, 8, 32), child: body);
          },
        ),
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.image, required this.onRemove, this.pdf = false});

  final Widget image;
  final bool pdf;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      ClipRRect(borderRadius: BorderRadius.circular(16), child: image),
      Positioned(
        top: 6,
        right: 6,
        child: WebIconButton(
          G.close,
          label: pdf ? 'Remove this PDF' : 'Remove this photo',
          glass: true,
          size: 34,
          iconSize: 15,
          onTap: onRemove,
        ),
      ),
    ],
  );
}
