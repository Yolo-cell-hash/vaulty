import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../models/memory.dart';
import '../services/analytics.dart';
import '../services/attachment_store.dart';
import '../services/draft_store.dart';
import '../services/ocr_service.dart';
import '../services/pdf_file.dart';
import '../services/pdf_service.dart';
import '../services/review_service.dart';
import '../services/settings.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/encrypted_image.dart';
import '../widgets/flow_sheet.dart';
import '../widgets/glyphs.dart';
import '../widgets/memory_cards.dart';
import '../widgets/pdf_tile.dart';
import '../widgets/read_only.dart';
import '../widgets/reminder_sheet.dart';
import '../widgets/tag_widgets.dart';
import 'capture/draft.dart';
import 'capture/draft_keeper.dart';
import 'pdf_screen.dart';

/// Where a file added in the editor comes from.
enum _AddFrom {
  camera('Take a photo', G.scan),
  library('Choose from library', G.image),
  pdf('Choose a PDF', G.file);

  const _AddFrom(this.label, this.glyph);

  final String label;
  final G glyph;
}

class _MetaRow {
  _MetaRow(this.id, String key, String value)
    : key = TextEditingController(text: key),
      value = TextEditingController(text: value);

  final String id;
  final TextEditingController key;
  final TextEditingController value;

  void dispose() {
    key.dispose();
    value.dispose();
  }
}

class MemoryEditorScreen extends ConsumerStatefulWidget {
  const MemoryEditorScreen({
    super.key,
    required this.initial,
    this.isNew = false,
    this.unsaved = false,
    this.notice,
    this.source = CaptureSource.typed,
    this.pickDateFirst = false,
    this.draftId,
  });

  final Memory initial;
  final bool isNew;

  /// [initial] holds something typed or shared, so closing asks first even if
  /// nothing is changed here.
  final bool unsaved;
  final String? notice;

  /// Opens the date picker as the editor opens, for something added as a
  /// date (a person's birthday, say).
  final bool pickDateFirst;

  /// Where a new item came from.
  final CaptureSource source;

  /// The draft kept for this item, when it comes from "Type it" (#119).
  final String? draftId;

  @override
  ConsumerState<MemoryEditorScreen> createState() => _MemoryEditorScreenState();
}

class _MemoryEditorScreenState extends ConsumerState<MemoryEditorScreen> {
  late final _title = TextEditingController(text: widget.initial.title);
  late final _notes = TextEditingController(text: widget.initial.rawContent);
  late MemoryCategory _category = widget.initial.category;
  late DateTime? _expiry = widget.initial.expiryDate;
  late Recurrence _recurrence = widget.initial.recurrence;
  late bool _remind = widget.initial.remind;
  late List<int>? _reminderOffsets = widget.initial.reminderOffsets;
  late int? _reminderMinutes = widget.initial.reminderMinutes;
  late bool _sensitive = widget.initial.isSensitive;
  late final List<_MetaRow> _rows = [for (final e in widget.initial.metadata) _MetaRow(e.id, e.key, e.value)];
  late final List<Attachment> _attachments = [...widget.initial.attachments];
  late final List<Tag> _tags = [...widget.initial.tags];

  /// Photos and PDFs encrypted during this edit session (not yet in the
  /// database).
  late final List<Attachment> _created = [if (widget.isNew) ...widget.initial.attachments];
  late bool _dirty = widget.unsaved;
  bool _saving = false;

  /// A PDF is being encrypted, which can take a moment for a large one.
  bool _adding = false;

  late final _draft = widget.draftId == null
      ? null
      : DraftKeeper(
          id: widget.draftId,
          unsaved: (id) => _unsaved
              ? TypedDraft(
                  id: id,
                  source: widget.source,
                  item: _edited.copyWith(metadata: _typedRows),
                )
              : null,
        );

  static const _suggestedKeys = <MemoryCategory, List<String>>{
    MemoryCategory.staticFact: ['Brand', 'Color', 'Code', 'Model', 'Password'],
    MemoryCategory.expiryDoc: ['Policy #', 'Passport #', 'License #', 'Issued by', 'Phone'],
    MemoryCategory.subscription: ['Price', 'Plan', 'Account', 'Billing'],
    MemoryCategory.measurement: ['Size', 'Brand', 'Waist', 'Length', 'Width'],
    MemoryCategory.other: ['Note', 'Where', 'Who'],
  };

  @override
  void initState() {
    super.initState();
    unawaited(_draft?.keep()); // From text to an item.
    if (widget.pickDateFirst) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _pickDate();
      });
    }
  }

  @override
  void dispose() {
    _draft?.dispose();
    _title.dispose();
    _notes.dispose();
    for (final r in _rows) {
      r.dispose();
    }
    super.dispose();
  }

  /// Rebuilds every time: what's typed decides whether this is a passport or a
  /// visa, and so its dates and reminders.
  void _touch() {
    _draft?.changed();
    setState(() => _dirty = true);
  }

  /// Something here would be lost by closing: an edit, or a new item's files.
  bool get _unsaved => _dirty || (widget.isNew && _attachments.isNotEmpty);

  Future<bool> _confirmDiscard() async {
    if (_saving) return false;
    if (!_unsaved) {
      _draft?.finish();
      return true;
    }
    final ok = await confirmDialog(
      context,
      title: 'Discard changes?',
      message: widget.source == CaptureSource.shared
          ? 'What you shared won’t be saved.'
          : 'What you’ve typed here won’t be saved.',
      confirm: 'Discard',
      destructive: true,
    );
    if (ok) {
      _draft?.finish();
      Analytics.track(UsageEvent.editDiscarded(isNew: widget.isNew));
      unawaited(_dropFiles(_created));
    }
    return ok;
  }

  /// Deletes files that aren't wanted after all, once [first] is done. The page
  /// may be closed by then, and never waits for it.
  Future<void> _dropFiles(List<Attachment> files, {Future<void>? first}) async {
    if (files.isEmpty) return;
    final vault = ref.read(vaultProvider.notifier);
    try {
      await first;
      await vault.dropFiles(files);
    } on Object catch (e) {
      debugPrint('files not deleted: $e');
    }
  }

  void _removeFile(Attachment a) {
    setState(() => _attachments.remove(a));
    _touch();
    // The draft goes first, so it never names a file that's gone.
    if (_created.remove(a)) unawaited(_dropFiles([a], first: _draft?.keep()));
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await pickDate(
      context,
      initial: _expiry ?? now.add(const Duration(days: 30)),
      first: DateTime(now.year - 100),
      last: DateTime(now.year + 50),
      title: 'Pick a date',
    );
    if (picked != null) {
      HapticFeedback.selectionClick();
      setState(() => _expiry = picked);
      _touch();
    }
  }

  Future<void> _addFile() async {
    final from = context.isCupertino
        ? await showActionSheet<_AddFrom>(context, [for (final f in _AddFrom.values) (f.label, f)])
        : await showModalBottomSheet<_AddFrom>(
            context: context,
            builder: (ctx) => SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(Space.l, 0, Space.l, Space.l),
                child: ListGroup(
                  children: [
                    for (final f in _AddFrom.values)
                      ListRow(title: f.label, glyph: f.glyph, onTap: () => Navigator.pop(ctx, f)),
                  ],
                ),
              ),
            ),
          );
    if (from == null || !mounted) return;
    final a = await _fileFrom(from);
    if (a == null) return;
    if (!mounted) return AttachmentStore.remove(a);
    _created.add(a);
    setState(() => _attachments.add(a));
    _touch();
    if (a.isPdf) Analytics.track(UsageEvent.pdfAdded(isNew: widget.isNew));
  }

  Future<Attachment?> _fileFrom(_AddFrom from) async {
    try {
      return await switch (from) {
        _AddFrom.camera => _photoFrom(ImageSource.camera),
        _AddFrom.library => _photoFrom(ImageSource.gallery),
        _AddFrom.pdf => _pdf(),
      };
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<Attachment?> _photoFrom(ImageSource source) async {
    final file = await OcrService.pickImage(source);
    if (file == null) return null;
    if (mounted) setState(() => _adding = true);
    return AttachmentStore.importFile(file);
  }

  Future<Attachment?> _pdf() async {
    final toast = toaster(context);
    try {
      final pdf = await PdfService.pick();
      if (pdf == null) return null;
      if (mounted) setState(() => _adding = true);
      return await AttachmentStore.importBytes(pdf.bytes, mimeType: Attachment.pdfType, name: pdf.name);
    } on PdfRefused catch (e) {
      Analytics.track(UsageEvent.pdfRefused(e.why));
      toast(e.message, icon: G.warning);
    } on Object catch (e) {
      debugPrint('pdf not added: $e');
      toast('Couldn’t add that PDF. Try again.', icon: G.warning);
    }
    return null;
  }

  /// The details as typed so far.
  List<MetaEntry> get _metadata => [
    for (final r in _rows)
      // A label alone, such as one left blank in a template, isn't kept (#87).
      if (r.value.text.trim().isNotEmpty)
        MetaEntry(id: r.id, key: r.key.text.trim().isEmpty ? 'Detail' : r.key.text.trim(), value: r.value.text.trim()),
  ];

  /// Those too, for the draft: every label and value as it was typed.
  List<MetaEntry> get _typedRows => [for (final r in _rows) MetaEntry(id: r.id, key: r.key.text, value: r.value.text)];

  /// The item as it stands on this page.
  Memory get _edited => widget.initial.copyWith(
    title: _title.text.trim(),
    rawContent: _notes.text.trim(),
    category: _category,
    isSensitive: _sensitive,
    expiryDate: _expiry,
    clearExpiry: _expiry == null,
    recurrence: _expiry == null ? Recurrence.none : _recurrence,
    remind: _remind,
    reminderOffsets: _reminderOffsets,
    clearReminderOffsets: _reminderOffsets == null,
    reminderMinutes: _reminderMinutes,
    clearReminderMinutes: _reminderMinutes == null,
    metadata: _metadata,
    attachments: [..._attachments],
    tags: [..._tags],
  );

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      showToast(context, 'Give it a name first', icon: G.pen);
      return;
    }
    setState(() => _saving = true);
    final toast = toaster(context);
    final memory = _edited;
    try {
      await ref.read(vaultProvider.notifier).save(memory);
    } on Object catch (e) {
      if (mounted) setState(() => _saving = false);
      return tellNotSaved(toast, e);
    }
    _draft?.finish();
    Analytics.track(widget.isNew ? UsageEvent.itemAdded(memory, widget.source) : UsageEvent.itemEdited(memory));
    if (!mounted) return;
    Haptics.success();
    if (widget.isNew) ReviewService.maybeAsk(ref);
    closeFlow(context);
    toast(widget.isNew ? 'Saved “$title”' : 'Updated “$title”');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmDiscard() && context.mounted) closeFlow(context);
      },
      child: DismissGuard(
        locked: _unsaved,
        child: Scaffold(
          appBar: AppBar(
            leading: VIconButton(G.close, label: 'Close', onTap: () => Navigator.of(context).maybePop()),
            title: Text(widget.isNew ? 'New memory' : 'Edit'),
          ),
          body: SafeArea(
            child: Column(
              children: [
                Expanded(
                  child: ListView(
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 24),
                    children: [
                      if (widget.notice != null) ...[
                        VCard(
                          color: c.warnSoft,
                          child: Row(
                            children: [
                              VIcon(G.info, size: 18, color: c.warn),
                              const SizedBox(width: 12),
                              Expanded(child: Text(widget.notice!, style: context.type.body)),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      TextField(
                        controller: _title,
                        onChanged: (_) => _touch(),
                        textCapitalization: TextCapitalization.sentences,
                        style: context.type.headline.copyWith(fontSize: 32),
                        maxLines: null,
                        decoration: InputDecoration(
                          hintText: 'What is it?',
                          hintStyle: context.type.headline.copyWith(fontSize: 32, color: c.inkFaint),
                          filled: false,
                          contentPadding: EdgeInsets.zero,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                        ),
                      ),
                      const SizedBox(height: 22),
                      const _Label('Type'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final cat in MemoryCategory.values)
                            VChip(
                              label: cat.label,
                              icon: cat.glyph,
                              selected: cat == _category,
                              onTap: () {
                                setState(() => _category = cat);
                                _touch();
                              },
                            ),
                        ],
                      ),
                      const _Label('Who & tags'),
                      _tagsSection(),
                      const _Label('Date'),
                      _dateSection(),
                      const _Label('Details'),
                      _detailsSection(),
                      const _Label('Photos & PDFs'),
                      _files(),
                      const _Label('Notes'),
                      TextField(
                        controller: _notes,
                        onChanged: (_) => _touch(),
                        minLines: 3,
                        maxLines: 8,
                        style: context.type.body,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: const InputDecoration(hintText: 'Anything else worth remembering'),
                      ),
                      const SizedBox(height: 20),
                      VCard(
                        padding: EdgeInsets.zero,
                        child: SwitchRow(
                          title: 'Keep it secret',
                          subtitle: 'Shows as •••• until you unlock with your face or fingerprint',
                          glyph: G.lock,
                          value: _sensitive,
                          onChanged: (v) {
                            HapticFeedback.selectionClick();
                            setState(() => _sensitive = v);
                            _touch();
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 8, Space.page, 12),
                  child: VButton(
                    label: widget.isNew ? 'Save to vault' : 'Save changes',
                    busy: _saving,
                    // A file still being encrypted would be left out.
                    onPressed: _adding ? null : _save,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tagsSection() {
    Future<void> add(TagKind kind) async {
      final t = await pickTag(context, kind: kind, exclude: _tags);
      if (t == null || _tags.any((e) => e.sameAs(t))) return;
      setState(() => _tags.add(t));
      _touch();
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final t in _tags)
          TagChip(
            tag: t,
            onRemove: () {
              setState(() => _tags.remove(t));
              _touch();
            },
          ),
        VChip(label: 'Person', icon: G.plus, onTap: () => add(TagKind.person)),
        VChip(label: 'Tag', icon: G.plus, onTap: () => add(TagKind.tag)),
      ],
    );
  }

  Widget _dateSection() {
    final c = context.vc;
    final e = _expiry;
    final preview = e == null
        ? null
        : widget.initial.copyWith(
            expiryDate: e,
            recurrence: _recurrence,
            title: _title.text,
            rawContent: _notes.text,
            metadata: _metadata,
            remind: _remind,
            reminderOffsets: _reminderOffsets,
            clearReminderOffsets: _reminderOffsets == null,
            reminderMinutes: _reminderMinutes,
            clearReminderMinutes: _reminderMinutes == null,
          );
    final defaults = ref.watch(settingsProvider).reminders;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        VCard(
          onTap: _pickDate,
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
          child: Row(
            children: [
              VIcon(preview?.dateGlyph ?? G.calendar, size: 21, color: c.inkSoft),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(e == null ? 'Add a date' : dateFmt.format(e), style: context.type.item),
                    const SizedBox(height: 2),
                    Text(
                      e == null ? 'Expiry, appointment, birthday…' : 'Tap to change the date',
                      style: context.type.caption,
                    ),
                  ],
                ),
              ),
              if (preview != null) CountdownTag(memory: preview, compact: true),
              if (e != null)
                VIconButton(
                  G.close,
                  label: 'Remove date',
                  size: 36,
                  color: c.inkFaint,
                  onTap: () {
                    setState(() {
                      _expiry = null;
                      _recurrence = Recurrence.none;
                    });
                    _touch();
                  },
                ),
            ],
          ),
        ),
        if (e != null) ...[
          const SizedBox(height: 12),
          Text('Repeats', style: context.type.caption),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final r in Recurrence.values)
                VChip(
                  label: r.label,
                  selected: _recurrence == r,
                  onTap: () {
                    setState(() => _recurrence = r);
                    _touch();
                  },
                ),
            ],
          ),
          if (preview?.milestone != null) ...[
            const SizedBox(height: 8),
            Text(
              'Next one: ${dateFmt.format(preview!.nextDate!)}  ·  ${preview.milestone}',
              style: context.type.caption,
            ),
          ],
          if (preview!.renewalText(dateFmt.format) case final text?) ...[
            const SizedBox(height: 8),
            Text(text, style: context.type.caption),
          ],
          const SizedBox(height: 12),
          VCard(
            padding: EdgeInsets.zero,
            child: ListRow(
              title: 'Reminders',
              subtitle: preview.reminderSummary(defaults),
              glyph: _remind ? G.bell : G.eyeOff,
              onTap: () async {
                final choice = await showReminderSheet(
                  context,
                  defaults: defaults,
                  offsets: _reminderOffsets,
                  minutes: _reminderMinutes,
                  remind: _remind,
                  recurrence: _recurrence,
                  early: preview.earlyOffsets,
                );
                if (choice == null) return;
                setState(() {
                  _remind = choice.remind;
                  _reminderOffsets = choice.offsets;
                  _reminderMinutes = choice.minutes;
                });
                _touch();
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _detailsSection() {
    final c = context.vc;
    final used = _rows.map((r) => r.key.text.trim().toLowerCase()).toSet();
    final suggestions = (_suggestedKeys[_category] ?? const []).where((k) => !used.contains(k.toLowerCase()));
    InputDecoration deco(String hint) => InputDecoration(
      hintText: hint,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final r in _rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 112,
                  child: TextField(
                    controller: r.key,
                    onChanged: (_) => _touch(),
                    style: context.type.caption.copyWith(color: c.ink, fontSize: 14),
                    decoration: deco('Label'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: r.value,
                    onChanged: (_) => _touch(),
                    style: context.type.mono(15),
                    decoration: deco('Value'),
                  ),
                ),
                VIconButton(
                  G.close,
                  label: 'Remove detail',
                  size: 36,
                  color: c.inkFaint,
                  onTap: () {
                    setState(() => _rows.remove(r));
                    _touch();
                  },
                ),
              ],
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            VChip(
              label: 'Detail',
              icon: G.plus,
              selected: true,
              onTap: () {
                setState(() => _rows.add(_MetaRow(newId(), '', '')));
                _touch();
              },
            ),
            for (final k in suggestions)
              VChip(
                label: k,
                onTap: () {
                  setState(() => _rows.add(_MetaRow(newId(), k, '')));
                  _touch();
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _files() {
    final c = context.vc;
    return SizedBox(
      height: 104,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final (i, a) in _attachments.indexed)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Stack(
                children: [
                  if (a.isPdf)
                    PdfTile(name: a.name, width: 104, onTap: () => openPdf(context, a))
                  else
                    PhotoTile(attachment: a, width: 104, place: (i + 1, _attachments.length)),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Pressable(
                      onTap: _saving ? null : () => _removeFile(a),
                      semanticLabel: a.isPdf ? 'Remove PDF' : 'Remove photo',
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                        child: const VIcon(G.close, size: 12, color: Colors.white, stroke: 2.2),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Pressable(
            onTap: _adding ? null : _addFile,
            semanticLabel: _adding ? 'Adding the file' : 'Add a photo or PDF',
            child: Container(
              width: 104,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.m),
                border: Border.all(color: c.line, width: 1.2),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (_adding) Spinner(size: 22, color: c.inkSoft) else VIcon(G.plus, size: 22, color: c.inkSoft),
                  const SizedBox(height: 6),
                  Text(_adding ? 'Encrypting' : 'Photo or PDF', style: context.type.caption),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.only(top: 26, bottom: 10), child: Eyebrow(text));
}
