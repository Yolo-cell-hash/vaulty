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
  const ScanScreen({super.key, required File this.image, required this.source}) : pdf = null;

  const ScanScreen.pdf(PickedPdf this.pdf, {super.key}) : image = null, source = CaptureSource.pdf;

  /// One of the two, never both.
  final File? image;
  final PickedPdf? pdf;
  final CaptureSource source;

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen> {
  Uint8List? _preview;
  int _stage = 0;
  String? _error;

  late final _what = widget.pdf == null ? 'photo' : 'PDF';
  late final _stages = ['Reading text on this phone', 'Finding dates', 'Picking out details', 'Encrypting the $_what'];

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

  Future<void> _run() => widget.pdf == null ? _runPhoto(widget.image!) : _runPdf(widget.pdf!);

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

  /// Hands over to the editor, or takes the file back if this was closed.
  Future<void> _edit(Memory draft, {String? notice}) async {
    if (!mounted) {
      for (final a in draft.attachments) {
        await AttachmentStore.remove(a);
      }
      return;
    }
    Navigator.of(context).pushReplacement(
      screenRoute<void>(
        AppScreen.editor,
        (_) => MemoryEditorScreen(initial: draft, isNew: true, source: widget.source, notice: notice),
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
    return Scaffold(
      appBar: AppBar(
        // On iOS this is the first page of a sheet, which closes rather than goes back.
        leading: context.isCupertino
            ? VIconButton(G.close, label: 'Close', onTap: () => closeFlow(context))
            : VIconButton(G.chevronLeft, label: 'Back', onTap: () => closeFlow(context)),
        title: Text(widget.pdf == null ? 'Scan' : 'Add a PDF'),
      ),
      body: SafeArea(
        child: Padding(
          padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 8, Space.page, Space.l),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.pdf case final pdf?)
                VCard(
                  child: Row(
                    children: [
                      VIcon(G.file, size: 26, color: c.inkSoft),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          pdf.name ?? 'PDF',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.item,
                        ),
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
                  widget.pdf == null
                      ? 'Try again in better light, or type it in instead.'
                      : 'The file may be damaged. Check it opens in another app, then try again.',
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
                VButton(label: 'Go back', onPressed: () => closeFlow(context)),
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
                        Text(
                          _stages[i],
                          style: context.type.body.copyWith(
                            color: i <= _stage ? c.ink : c.inkFaint,
                            fontWeight: i == _stage ? FontWeight.w600 : FontWeight.w400,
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
