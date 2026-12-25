import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../models/memory.dart';
import '../services/smart_parser.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart' hide Wordmark;
import '../widgets/glass.dart' show kMask;
import '../widgets/glyphs.dart';
import 'page_files.dart';
import 'vault_view.dart' show dueText, webDate;
import 'viewer_controller.dart';
import 'web_editor.dart';
import 'web_look.dart';

const _uuid = Uuid();

/// What the "Just say it" dialog ended with: an item saved (its id), or a
/// draft to finish in the editor.
class SayItResult {
  const SayItResult.saved(String id) : saved = id, draft = null, photos = const [];
  const SayItResult.edit(Memory this.draft, this.photos) : saved = null;

  final String? saved;
  final Memory? draft;
  final List<NewPhoto> photos;
}

/// Month-first numeric dates are only the norm in a handful of regions.
bool webDayFirst() {
  const monthFirst = {'US', 'PH', 'FM', 'MH', 'PW'};
  final country = PlatformDispatcher.instance.locale.countryCode ?? '';
  return !monthFirst.contains(country.toUpperCase());
}

/// Turns what was typed into an item, the way the phone's quick add does.
Memory memoryFromText(ParsedCapture p, Memory blank, List<Tag> known) {
  Tag resolve(String name, TagKind kind) {
    final draft = Tag(id: _uuid.v4(), name: name, kind: kind);
    return known.where((t) => t.sameAs(draft)).firstOrNull ?? draft;
  }

  return blank.copyWith(
    title: p.title.isEmpty ? 'Untitled memory' : p.title,
    rawContent: p.rawText,
    category: p.category,
    isSensitive: p.isSensitive,
    expiryDate: p.expiry,
    recurrence: p.recurrence,
    metadata: [for (final (k, v) in p.fields) MetaEntry(id: _uuid.v4(), key: k, value: v)],
    tags: [for (final n in p.people) resolve(n, TagKind.person), for (final n in p.tags) resolve(n, TagKind.tag)],
  );
}

/// "Just say it.": type a line, see how it's understood, save.
Future<SayItResult?> showSayIt(
  BuildContext context, {
  required ViewerController controller,
  PhotoPicker? pick,
  List<Tag> known = const [],
  List<NewPhoto> photos = const [],
  String? refused,
}) => showDialog<SayItResult>(
  context: context,
  barrierColor: context.web.scrim,
  builder: (_) => _SayIt(controller: controller, pick: pick, known: known, photos: photos, refused: refused),
);

class _SayIt extends StatefulWidget {
  const _SayIt({required this.controller, required this.known, required this.photos, this.pick, this.refused});

  final ViewerController controller;
  final PhotoPicker? pick;
  final List<Tag> known;

  /// Dropped or pasted on the vault before this opened.
  final List<NewPhoto> photos;

  /// Why others dropped with them were left out.
  final String? refused;

  @override
  State<_SayIt> createState() => _SayItState();
}

class _SayItState extends State<_SayIt> {
  final _text = TextEditingController();
  late final _photos = <NewPhoto>[...widget.photos];
  late final SmartParser _parser = SmartParser(
    dayFirst: webDayFirst(),
    knownPeople: [
      for (final t in widget.known)
        if (t.isPerson) t.name,
    ],
  );
  bool _saving = false;

  /// What went wrong last. Said in here: a toast would sit behind this window.
  late String? _problem = widget.refused;

  static const _nothingTyped = 'Type what you want to keep first.';

  static const _examples = [
    'Home wifi password is sunshine22',
    'Dad’s waist 34 in, shirt size L',
    'Car insurance renews 4 Feb #car',
  ];

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  ParsedCapture get _parsed => _parser.parseText(_text.text);

  Memory _draft() => memoryFromText(_parsed, widget.controller.blank(), widget.known);

  Future<void> _pickPhotos() async {
    final List<NewPhoto> picked;
    try {
      picked = await (widget.pick ?? pickWebPhotos)();
    } on Object {
      if (mounted) setState(() => _problem = 'Couldn’t open that file.');
      return;
    }
    if (!mounted) return;
    final (:fits, :refused) = checkPicked(picked);
    setState(() {
      _photos.addAll(fits);
      _problem = refused;
    });
  }

  Future<void> _takeFiles(List<PageFile> files) async {
    if (_saving) return;
    final (:photos, :refused) = await readPageFiles(files);
    if (!mounted) return;
    setState(() {
      _photos.addAll(photos);
      _problem = refused;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_text.text.trim().isEmpty) {
      setState(() => _problem = _nothingTyped);
      return;
    }
    final memory = _draft();
    setState(() {
      _saving = true;
      _problem = null;
    });
    final dialog = ModalRoute.of(context);
    try {
      await widget.controller.save(memory, add: _photos);
      if (!mounted) return;
      // Saved while being asked whether to leave: the question is moot.
      if (dialog != null && !dialog.isCurrent) Navigator.of(context).popUntil((r) => r == dialog);
      Navigator.of(context).pop(SayItResult.saved(memory.id));
    } on ViewerActionFailed catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _problem = e.message;
      });
    }
  }

  bool get _dirty => _text.text.trim().isNotEmpty || _photos.isNotEmpty;

  /// A click outside, Escape and the ✕ all end here when something was typed.
  Future<void> _askToClose() async {
    if (await confirmDiscard(context, saving: _saving) && mounted) Navigator.of(context).pop();
  }

  void _editInstead() {
    final memory = _text.text.trim().isEmpty ? widget.controller.blank() : _draft();
    Navigator.of(context).pop(SayItResult.edit(memory, List.of(_photos)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc, w = context.web;
    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 860;
    final pad = narrow ? 20.0 : 32.0;

    final input = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Type it the way you’d text a friend.', style: webText(context, 16, color: c.inkSoft)),
        const SizedBox(height: 12),
        CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter, control: true): _save,
            const SingleActivator(LogicalKeyboardKey.enter, meta: true): _save,
          },
          child: TextField(
            key: const ValueKey('say'),
            controller: _text,
            autofocus: true,
            minLines: 3,
            maxLines: 6,
            onChanged: (_) => setState(() {
              if (_problem == _nothingTyped) _problem = null;
            }),
            style: webText(context, narrow ? 20 : 24, weight: FontWeight.w600, height: 1.3),
            decoration:
                webField(
                  context,
                  hint: 'Passport expires 12 March 2031',
                  radius: 24,
                  padding: const EdgeInsets.all(20),
                ).copyWith(
                  hintStyle: webText(context, narrow ? 20 : 24, weight: FontWeight.w600, color: c.inkFaint),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                    borderSide: BorderSide(color: c.brand, width: 2),
                  ),
                ),
          ),
        ),
        const SizedBox(height: 14),
        Text('FOR EXAMPLE', style: webEyebrow(context)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final e in _examples)
              ActionChip(
                label: Text(e, style: webText(context, 13.5, weight: FontWeight.w500)),
                backgroundColor: w.field,
                side: BorderSide(color: w.fieldLine),
                shape: const StadiumBorder(),
                onPressed: () => setState(() {
                  _text.text = e;
                  _text.selection = TextSelection.collapsed(offset: e.length);
                }),
              ),
          ],
        ),
        const SizedBox(height: 18),
        DashedBox(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                VIcon(G.image, size: 22, color: c.inkSoft),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _photos.isEmpty
                            ? 'Add photos or PDFs'
                            : '${_photos.length} ${_photos.length == 1 ? 'file' : 'files'} added',
                        style: webText(context, 15, weight: FontWeight.w600),
                      ),
                      Text('Drop or paste them here. $webFileTypes', style: webText(context, 13, color: c.inkSoft)),
                    ],
                  ),
                ),
                WebButton(
                  label: 'Choose files',
                  kind: WebButtonKind.glass,
                  flat: true,
                  height: 40,
                  onPressed: _saving ? null : _pickPhotos,
                ),
              ],
            ),
          ),
        ),
      ],
    );

    final footer = Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 10,
      children: [
        TextButton(
          onPressed: _saving ? null : _editInstead,
          child: Text(
            'Edit the details instead',
            style: webText(context, 15, weight: FontWeight.w600, color: c.brand),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!narrow) ...[
              const Kbd('Ctrl'),
              const SizedBox(width: 4),
              const Kbd('Enter'),
              const SizedBox(width: 12),
            ],
            WebButton(
              label: 'Save to vault',
              icon: G.check,
              height: 54,
              busy: _saving,
              onPressed: _text.text.trim().isEmpty ? null : _save,
            ),
          ],
        ),
      ],
    );

    final sheet = Dialog(
      backgroundColor: w.sheet,
      insetPadding: EdgeInsets.all(narrow ? 12 : 32),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(36)),
      clipBehavior: Clip.antiAlias,
      child: TakesFiles(
        onFiles: _takeFiles,
        label: 'Drop to add to this item',
        radius: 36,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: SingleChildScrollView(
            padding: EdgeInsets.all(pad),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: accentTitle(context, 'Just say it.', webHeading(context, narrow ? 30 : 40))),
                    WebIconButton(G.close, label: 'Close', onTap: () => Navigator.of(context).maybePop()),
                  ],
                ),
                const SizedBox(height: 18),
                if (narrow) ...[
                  input,
                  const SizedBox(height: 18),
                  _Understood(parsed: _parsed),
                ] else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 11, child: input),
                      const SizedBox(width: 24),
                      Expanded(flex: 8, child: _Understood(parsed: _parsed)),
                    ],
                  ),
                const SizedBox(height: 22),
                if (_problem case final problem?) ...[
                  Semantics(
                    liveRegion: true,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: VIcon(G.close, size: 18, color: c.danger),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            problem,
                            style: webText(context, 15, weight: FontWeight.w600, color: c.danger),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                footer,
              ],
            ),
          ),
        ),
      ),
    );
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _askToClose();
      },
      child: sheet,
    );
  }
}

/// The live "Understood as" card.
class _Understood extends StatelessWidget {
  const _Understood({required this.parsed});
  final ParsedCapture parsed;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final p = parsed;
    final empty = p.rawText.isEmpty;
    String? next, renewal;
    if (p.expiry case final d?) {
      final now = DateTime.now();
      final days = daysBetween(now, d);
      final m = Memory(
        id: '',
        title: p.title,
        rawContent: p.rawText,
        expiryDate: d,
        recurrence: p.recurrence,
        createdAt: now,
        updatedAt: now,
      );
      renewal = m.renewalText(webDate);
      final due = dueText(days);
      next = '${webDate(d)}, ${due[0].toLowerCase()}${due.substring(1)}';
    }
    final rows = <(String, String, bool)>[
      ('Kind', p.kindLabel, false),
      if (next != null) ('Next date', next, false),
      if (renewal != null) ('Renewal', renewal, false),
      if (p.recurrence != Recurrence.none) ('Repeats', p.recurrence.label, false),
      for (final (k, v) in p.fields) (k, p.isSensitive ? kMask : v, true),
      if (p.people.isNotEmpty) ('People', p.people.join(', '), false),
      if (p.tags.isNotEmpty) ('Tags', p.tags.map((t) => '#$t').join(' '), false),
      if (p.expiry != null) ('Reminders', 'Your phone reminds you ahead of the date.', false),
    ];
    return Container(
      decoration: webGlass(context, radius: 26, shadow: false),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              VIcon(G.sparkle, size: 16, color: c.brand),
              const SizedBox(width: 7),
              Text('UNDERSTOOD AS', style: webEyebrow(context)),
            ],
          ),
          const SizedBox(height: 12),
          if (empty)
            Text(
              'Start typing and you’ll see how it’s saved.',
              style: webText(context, 15, color: c.inkSoft, height: 1.4),
            )
          else ...[
            Text(p.title.isEmpty ? 'Untitled memory' : p.title, style: webHeading(context, 24)),
            if (p.isSensitive) ...[
              const SizedBox(height: 8),
              WebTag('Secret', icon: G.lock, fg: c.brand, bg: c.brandSoft),
            ],
            const SizedBox(height: 10),
            for (final (label, value, mono) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 96,
                      child: Text(
                        label,
                        style: webText(context, 13.5, weight: FontWeight.w600, color: c.inkSoft),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        value,
                        style: mono ? context.type.mono(14.5, c.ink) : webText(context, 14.5, height: 1.35),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
