import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/memory.dart';
import '../../services/analytics.dart';
import '../../services/attachment_store.dart';
import '../../services/ocr_service.dart';
import '../../services/pdf_service.dart';
import '../../services/picked_files.dart';
import '../../services/share_inbox.dart';
import '../../services/smart_parser.dart';
import '../../state/vault_state.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';
import '../../widgets/flow_sheet.dart';
import '../../widgets/glyphs.dart';
import '../memory_editor_screen.dart';
import 'draft.dart';

/// Reads a captured photo or a PDF on this phone, then opens the editor
/// pre-filled.
class ScanScreen extends ConsumerStatefulWidget {
  const ScanScreen({super.key, required File this.image, required this.source}) : pdf = null, share = null;

  const ScanScreen.pdf(PickedPdf this.pdf, {super.key}) : image = null, share = null, source = CaptureSource.pdf;

  /// Everything in [share] goes onto one item.
  const ScanScreen.shared(Share this.share, {super.key}) : image = null, pdf = null, source = CaptureSource.shared;

  /// One of the three, never more.
  final File? image;
  final PickedPdf? pdf;
  final Share? share;
  final CaptureSource source;

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen> {
  Uint8List? _preview;
  int _stage = 0;
  String? _error;

  /// True once the person throws the share away. Set while they're asked.
  Future<bool>? _discard;

  late final _what = switch (widget.share?.files) {
    null => widget.pdf == null ? 'photo' : 'PDF',
    [] => 'text',
    [final file] => file.isPdf ? 'PDF' : 'photo',
    final files => '${files.length} files',
  };
  late final _stages = [
    'Reading text on this phone',
    'Finding dates',
    'Picking out details',
    _what == 'text' ? 'Getting it ready' : 'Encrypting ${widget.share == null ? 'the' : 'your'} $_what',
  ];

  /// The PDF being read, or the first of those shared.
  late final String? _pdfName = switch (widget.share) {
    final share? => switch (share.files.where((f) => f.isPdf).firstOrNull) {
      final f? => Attachment.cleanName(f.name) ?? 'PDF',
      null => null,
    },
    null => widget.pdf == null ? null : widget.pdf!.name ?? 'PDF',
  };

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _advance(int s) async {
    if (!mounted) return;
    setState(() => _stage = s);
    HapticFeedback.selectionClick();
    await Future<void>.delayed(const Duration(milliseconds: 240));
  }

  Future<void> _run() {
    if (widget.share case final share?) return _runShared(share);
    if (widget.pdf case final pdf?) return _runPdf(pdf);
    return _runPhoto(widget.image!);
  }

  Future<void> _runPdf(PickedPdf pdf) async {
    try {
      final known = ref.read(tagsProvider).value ?? const <Tag>[];
      final reading = await PdfService.read(pdf.bytes);
      await _advance(1);
      final blank = reading.text.isEmpty;
      final parsed = blank
          ? ParsedCapture(title: titleFromFile(pdf.name), category: MemoryCategory.other, fields: const [], rawText: '')
          : deviceParser(known: known).parseOcr(reading.text);
      await _advance(2);
      await _advance(3);
      final attachment = await AttachmentStore.importBytes(pdf.bytes, mimeType: Attachment.pdfType, name: pdf.name);
      await _advance(4);
      Analytics.track(
        UsageEvent.pdfImported(
          reading.locked
              ? PdfImportResult.locked
              : blank
              ? PdfImportResult.nothing
              : (parsed.expiry == null ? PdfImportResult.text : PdfImportResult.date),
          scanned: reading.scanned,
        ),
      );
      Analytics.track(UsageEvent.pdfAdded(isNew: true));
      await _edit(
        memoryFromParsed(parsed, attachments: [attachment], known: known).copyWith(rawContent: reading.notes),
        notice: reading.locked
            ? 'This PDF has its own password, so Vaulty couldn’t read it. Add the details yourself.'
            : blank
            ? 'No text found in that PDF. Add the details yourself.'
            : null,
      );
    } catch (e) {
      Analytics.track(UsageEvent.pdfImported(PdfImportResult.failed));
      if (mounted) setState(() => _error = '$e');
    }
  }

  /// Reads everything in a share as one document: its text, then each file.
  Future<void> _runShared(Share share) async {
    final kept = <Attachment>[];
    try {
      final photo = share.files.where((f) => !f.isPdf).firstOrNull;
      if (photo != null) setState(() => _preview = photo.bytes);
      final known = ref.read(tagsProvider).value ?? const <Tag>[];
      final files = <SharedFile>[];
      final words = [share.text], notes = [share.text];
      var locked = false, scanned = false, damaged = false;
      for (final f in share.files) {
        try {
          if (f.isPdf) {
            final reading = await PdfService.read(f.bytes);
            words.add(reading.text);
            notes.add(reading.notes);
            locked |= reading.locked;
            scanned |= reading.scanned;
          } else {
            final text = await _photoText(f.bytes);
            words.add(text);
            notes.add(text);
          }
          files.add(f);
        } on Object catch (e) {
          // One damaged file doesn't lose the others.
          debugPrint('shared file not read: ${e.runtimeType}');
          damaged = true;
        }
      }
      if (files.isEmpty && share.text.isEmpty) throw const FormatException('Nothing in the share could be read');
      String join(List<String> parts) => parts.map((p) => p.trim()).where((p) => p.isNotEmpty).join('\n\n');
      final text = join(words);
      final blank = text.isEmpty;
      await _advance(1);
      final pdf = files.where((f) => f.isPdf).firstOrNull;
      final parsed = blank
          ? ParsedCapture(
              title: pdf == null ? 'Shared item' : titleFromFile(pdf.name),
              category: MemoryCategory.other,
              fields: const [],
              rawText: '',
            )
          : deviceParser(known: known).parseOcr(text);
      await _advance(2);
      await _advance(3);
      for (final f in files) {
        kept.add(
          await AttachmentStore.importBytes(
            f.bytes,
            mimeType: f.type,
            // As when one is picked: only a PDF keeps its name.
            name: f.isPdf ? Attachment.cleanName(f.name) : null,
          ),
        );
      }
      await _advance(4);
      if (pdf != null) {
        Analytics.track(
          UsageEvent.pdfImported(
            !blank
                ? (parsed.expiry == null ? PdfImportResult.text : PdfImportResult.date)
                : locked
                ? PdfImportResult.locked
                : PdfImportResult.nothing,
            scanned: scanned,
          ),
        );
        for (final _ in files.where((f) => f.isPdf)) {
          Analytics.track(UsageEvent.pdfAdded(isNew: true));
        }
      } else if (files.isNotEmpty) {
        Analytics.track(
          UsageEvent.scanFinished(
            blank ? ScanResult.nothing : (parsed.expiry == null ? ScanResult.text : ScanResult.date),
          ),
        );
      }
      await _edit(
        memoryFromParsed(parsed, attachments: kept, known: known).copyWith(rawContent: join(notes)),
        notice:
            share.notice ??
            (damaged
                ? 'Something you shared couldn’t be opened, so it was left out.'
                : locked
                ? 'A PDF has its own password, so Vaulty couldn’t read it. Add the details yourself.'
                : blank
                ? 'No text found in what you shared. Add the details yourself.'
                : null),
      );
    } catch (e) {
      for (final a in kept) {
        await AttachmentStore.remove(a);
      }
      if (share.files.any((f) => f.isPdf)) {
        Analytics.track(UsageEvent.pdfImported(PdfImportResult.failed));
      } else if (share.files.isNotEmpty) {
        Analytics.track(UsageEvent.scanFinished(ScanResult.failed));
      }
      if (mounted) setState(() => _error = '$e');
    }
  }

  /// The words in a shared photo. When reading them fails there are none: the
  /// photo is still worth keeping, and the share is gone after this.
  Future<String> _photoText(Uint8List photo) async {
    try {
      return await OcrService.recognizePhoto(photo);
    } on Object catch (e) {
      debugPrint('shared photo not read: ${e.runtimeType}');
      return '';
    }
  }

  /// A share is gone once this closes, as it is from the editor.
  bool get _unsaved => widget.share != null && _error == null;

  Future<void> _close() async {
    if (_discard != null) return;
    if (_unsaved) {
      final discard = await (_discard = confirmDialog(
        context,
        title: 'Discard changes?',
        message: 'What you shared won’t be saved.',
        confirm: 'Discard',
        destructive: true,
      ));
      if (!discard) {
        _discard = null;
        return;
      }
    }
    if (mounted) closeFlow(context);
  }

  /// Hands over to the editor, or takes the files back if this was closed.
  /// Waits for the answer when that's being asked.
  Future<void> _edit(Memory draft, {String? notice}) async {
    if (await (_discard ?? Future.value(false)) || !mounted) {
      for (final a in draft.attachments) {
        await AttachmentStore.remove(a);
      }
      return;
    }
    nextStep(
      context,
      AppScreen.editor,
      (_) => MemoryEditorScreen(
        initial: draft,
        isNew: true,
        source: widget.source,
        notice: notice,
        // A share is gone once this closes, even one that's only text.
        unsaved: widget.share != null,
      ),
    );
  }

  Future<void> _runPhoto(File image) async {
    try {
      final bytes = await image.readAsBytes();
      if (mounted) setState(() => _preview = bytes);
      final known = ref.read(tagsProvider).value ?? const <Tag>[];
      final text = await OcrService.recognize(image);
      await _advance(1);
      final parsed = text.trim().isEmpty
          ? const ParsedCapture(title: 'Scanned item', category: MemoryCategory.other, fields: [], rawText: '')
          : deviceParser(known: known).parseOcr(text);
      await _advance(2);
      await _advance(3);
      final attachment = await AttachmentStore.importFile(image);
      await _advance(4);
      Analytics.track(
        UsageEvent.scanFinished(
          text.trim().isEmpty ? ScanResult.nothing : (parsed.expiry == null ? ScanResult.text : ScanResult.date),
        ),
      );
      await _edit(
        memoryFromParsed(parsed, attachments: [attachment], known: known),
        notice: text.trim().isEmpty ? 'No text found in that photo. Add the details yourself.' : null,
      );
    } catch (e) {
      Analytics.track(UsageEvent.scanFinished(ScanResult.failed));
      await PickedFiles.discard(image);
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final page = Scaffold(
      appBar: AppBar(
        // On iOS this is the first page of a sheet, which closes rather than goes back.
        leading: context.isCupertino
            ? VIconButton(G.close, label: 'Close', onTap: _close)
            : VIconButton(G.chevronLeft, label: 'Back', onTap: _close),
        title: Text(
          widget.share != null
              ? 'Add to Vaulty'
              : widget.pdf != null
              ? 'Add a PDF'
              : 'Scan',
        ),
      ),
      body: SafeArea(
        child: Padding(
          padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 8, Space.page, Space.l),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_preview == null && _pdfName != null)
                VCard(
                  child: Row(
                    children: [
                      VIcon(G.file, size: 26, color: c.inkSoft),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(_pdfName, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.type.item),
                      ),
                    ],
                  ),
                ),
              if (_preview != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.l),
                  child: SizedBox(
                    height: 220,
                    width: double.infinity,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.memory(_preview!, fit: BoxFit.cover),
                        ColoredBox(color: Colors.black.withValues(alpha: .25)),
                        if (_error == null && _stage < _stages.length) const _ScanLine(),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 28),
              if (_error != null) ...[
                Text('Couldn’t read that one', style: context.type.headline),
                const SizedBox(height: 8),
                Text(
                  widget.share != null
                      ? 'The file may be damaged. Check it opens in the app it came from, then share it again.'
                      : widget.pdf != null
                      ? 'The file may be damaged. Check it opens in another app, then try again.'
                      : 'Try again in better light, or type it in instead.',
                  style: context.type.bodySoft,
                ),
                const SizedBox(height: 8),
                Theme(
                  data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text('Technical details', style: context.type.caption),
                    children: [SelectableText(_error!, maxLines: 6, style: context.type.mono(11, c.danger))],
                  ),
                ),
                const Spacer(),
                VButton(label: 'Go back', onPressed: _close),
              ] else ...[
                Text('Reading your $_what', style: context.type.headline),
                const SizedBox(height: 20),
                for (var i = 0; i < _stages.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Row(
                      children: [
                        SizedBox.square(
                          dimension: 22,
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 200),
                            child: i < _stage
                                ? VIcon(G.check, key: const ValueKey('done'), size: 20, color: c.ok, stroke: 2.2)
                                : i == _stage
                                ? Spinner(key: const ValueKey('run'), size: 22, color: c.ink)
                                : Container(
                                    key: const ValueKey('wait'),
                                    margin: const EdgeInsets.all(7),
                                    decoration: BoxDecoration(color: c.line, shape: BoxShape.circle),
                                  ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            _stages[i],
                            style: context.type.body.copyWith(
                              color: i <= _stage ? c.ink : c.inkFaint,
                              fontWeight: i == _stage ? FontWeight.w600 : FontWeight.w400,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
    return PopScope(
      canPop: !_unsaved,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: DismissGuard(locked: _unsaved, child: page),
    );
  }
}

class _ScanLine extends StatefulWidget {
  const _ScanLine();

  @override
  State<_ScanLine> createState() => _ScanLineState();
}

class _ScanLineState extends State<_ScanLine> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final acid = context.vc.acid;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => Align(
        alignment: Alignment(0, _c.value * 2 - 1),
        child: Container(
          height: 2,
          margin: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: acid,
            boxShadow: [BoxShadow(color: acid.withValues(alpha: .6), blurRadius: 14, spreadRadius: 1)],
          ),
        ),
      ),
    );
  }
}
