import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../models/memory.dart';
import '../../services/analytics.dart';
import '../../services/draft_store.dart';
import '../../services/ocr_service.dart';
import '../../services/pdf_file.dart';
import '../../services/pdf_service.dart';
import '../../services/personalization.dart';
import '../../services/picked_files.dart';
import '../../services/settings.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive.dart';
import '../../widgets/common.dart';
import '../../widgets/flow_sheet.dart';
import '../../widgets/glyphs.dart';
import '../../widgets/read_only.dart';
import '../memory_editor_screen.dart';
import 'draft.dart';
import 'quick_capture_screen.dart';
import 'scan_screen.dart';

Future<void> showCaptureSheet(BuildContext context) async {
  if (blockedWhileReadOnly(context)) return;
  return showVSheet<void>(context, (_) => const _CaptureSheet(), isScrollControlled: true, screen: AppScreen.capture);
}

class _CaptureSheet extends ConsumerWidget {
  const _CaptureSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Templates for what they said they care about come first.
    final templates = templatesFor(ref.watch(settingsProvider.select((s) => s.goals)));
    final nav = Navigator.of(context);

    // Close this sheet, then open the task from the page underneath it.
    void open(AppScreen screen, WidgetBuilder page) {
      nav.pop();
      presentFlow<void>(nav.context, screen, page);
    }

    // A picker can outlast this sheet: opening a reminder closes it. What's on
    // top then isn't ours to close or cover.
    bool stillHere() => context.mounted && (ModalRoute.of(context)?.isCurrent ?? false);

    Future<void> scan(ImageSource source) async {
      final from = source == ImageSource.camera ? CaptureSource.camera : CaptureSource.photos;
      Analytics.track(UsageEvent.captureStarted(from));
      final file = await OcrService.pickImage(source);
      if (!stillHere()) {
        // Nothing will take it into the vault, so its copy goes.
        if (file != null) await PickedFiles.discard(file);
        return;
      }
      if (file == null) return nav.pop();
      open(AppScreen.scan, (_) => ScanScreen(image: file, source: from));
    }

    Future<void> importPdf() async {
      Analytics.track(UsageEvent.captureStarted(CaptureSource.pdf));
      final toast = toaster(context);
      try {
        final pdf = await PdfService.pick();
        if (!stillHere()) return;
        if (pdf == null) return nav.pop();
        open(AppScreen.pdfImport, (_) => ScanScreen.pdf(pdf));
      } on PdfRefused catch (e) {
        Analytics.track(UsageEvent.pdfRefused(e.why));
        if (stillHere()) nav.pop();
        toast(e.message, icon: G.warning);
      } on Object catch (e) {
        debugPrint('pdf not picked: $e');
        if (stillHere()) nav.pop();
        toast('Couldn’t open that file. Try again.', icon: G.warning);
      }
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Space.page, 0, Space.page, Space.l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('New memory', style: context.type.headline),
            const SizedBox(height: 4),
            Text('Type it, snap it, or start from a template.', style: context.type.bodySoft),
            const SizedBox(height: 20),
            ListGroup(
              children: [
                ListRow(
                  title: 'Type it',
                  subtitle: 'Say it naturally. Dates and details get picked up.',
                  glyph: G.pen,
                  onTap: () async {
                    Analytics.track(UsageEvent.captureStarted(CaptureSource.typed));
                    // Anything left unsaved last time comes back first (#118).
                    final draft = await DraftStore.load();
                    if (!stillHere()) return;
                    final (screen, page) = typeIt(draft);
                    open(screen, page);
                  },
                ),
                ListRow(
                  title: 'Scan a document',
                  subtitle: 'Passports, cards, labels. Read on-device.',
                  glyph: G.scan,
                  onTap: () => scan(ImageSource.camera),
                ),
                ListRow(
                  title: 'From your photos',
                  subtitle: 'Screenshots and receipts work too.',
                  glyph: G.image,
                  onTap: () => scan(ImageSource.gallery),
                ),
                ListRow(
                  title: 'Add a PDF',
                  subtitle: 'Policies, tickets, contracts. Read on-device.',
                  glyph: G.file,
                  onTap: importPdf,
                ),
              ],
            ),
            const SizedBox(height: 24),
            const Eyebrow('Templates'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final t in templates)
                  VChip(
                    label: t.label,
                    icon: t.recurrence == Recurrence.yearly ? G.cake : t.category.glyph,
                    onTap: () {
                      Analytics.track(UsageEvent.captureStarted(CaptureSource.template, template: t.kind));
                      open(
                        AppScreen.editor,
                        (_) => MemoryEditorScreen(
                          initial: blankMemory(
                            title: t.label,
                            category: t.category,
                            keys: t.keys,
                            sensitive: t.sensitive,
                            recurrence: t.recurrence,
                          ),
                          isNew: true,
                          source: CaptureSource.template,
                        ),
                      );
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
