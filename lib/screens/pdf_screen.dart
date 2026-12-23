import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/memory.dart';
import '../services/analytics.dart';
import '../services/attachment_store.dart';
import '../services/photo_sync.dart';
import '../state/sync_state.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/pdf_view.dart';

/// Opens one of an item's PDFs over everything, an editor sheet included.
void openPdf(BuildContext context, Attachment pdf) =>
    Navigator.of(context, rootNavigator: true).push(screenRoute<void>(AppScreen.pdf, (_) => PdfScreen(pdf: pdf)));

/// A PDF from the vault, decrypted into memory to be read. One that's only in
/// the account downloads first.
class PdfScreen extends ConsumerStatefulWidget {
  const PdfScreen({super.key, required this.pdf});

  final Attachment pdf;

  @override
  ConsumerState<PdfScreen> createState() => _PdfScreenState();
}

enum _State { loading, downloading, onItsWay, offline, failed }

class _PdfScreenState extends ConsumerState<PdfScreen> {
  _State _state = _State.loading;
  Uint8List? _bytes;
  bool _downloaded = false;
  bool _hadPassword = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _show(_State state, PdfResult result) {
    if (!mounted) return;
    setState(() => _state = state);
    _report(result);
  }

  void _report(PdfResult result) =>
      Analytics.track(UsageEvent.pdfOpened(result, hadPassword: _hadPassword, downloaded: _downloaded));

  Future<void> _load() async {
    setState(() => _state = _State.loading);
    var file = widget.pdf;
    try {
      if (file.isPending) file = await AttachmentStore.arrived(file) ?? file;
      if (!mounted) return;
      if (file.isPending) {
        final fetcher = ref.read(photoFetchProvider);
        if (!await fetcher.isInAccount(file.id)) return _show(_State.onItsWay, PdfResult.notHereYet);
        if (!mounted) return;
        setState(() => _state = _State.downloading);
        switch (await fetcher.fetch(file)) {
          case PhotoFetch.done:
            _downloaded = true;
            file = Attachment(id: file.id, filePath: AttachmentStore.storedName(file.id), mimeType: file.mimeType);
          case PhotoFetch.offline || PhotoFetch.denied:
            return _show(_State.offline, PdfResult.offline);
          case PhotoFetch.missing || PhotoFetch.unreadable:
            return _show(_State.failed, PdfResult.failed);
        }
      }
      final bytes = await AttachmentStore.read(file, opened: true);
      if (mounted) setState(() => _bytes = bytes);
    } on Object catch (e) {
      debugPrint('pdf ${file.id} not opened: $e');
      _show(_State.failed, PdfResult.failed);
    }
  }

  void _opened(PdfOpened result) {
    switch (result) {
      case PdfOpened.needsPassword:
        _hadPassword = true;
      case PdfOpened.shown:
        _report(PdfResult.shown);
      case PdfOpened.failed:
        _report(PdfResult.failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final bytes = _bytes;
    return Scaffold(
      appBar: AppBar(
        leading: VIconButton(G.close, label: 'Close', onTap: () => Navigator.pop(context)),
        title: Text(widget.pdf.name ?? 'PDF', maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: bytes != null
          ? PdfView(bytes: bytes, onOpened: _opened)
          : switch (_state) {
              _State.loading || _State.downloading => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Spinner(size: 26, color: c.inkSoft),
                    if (_state == _State.downloading) ...[
                      const SizedBox(height: 14),
                      Text('Downloading from your account', style: context.type.caption),
                    ],
                  ],
                ),
              ),
              _State.onItsWay => PdfNotice(
                glyph: G.download,
                title: 'Still on its way',
                message: 'This PDF was added on another device and hasn’t reached this phone yet.',
                onRetry: _load,
              ),
              _State.offline => PdfNotice(
                glyph: G.cloudOff,
                title: 'This PDF is in your account',
                message: 'Connect to the internet to open it.',
                onRetry: _load,
              ),
              _State.failed => PdfNotice(
                glyph: G.warning,
                title: 'This PDF couldn’t be loaded',
                message: 'Try again in a moment.',
                onRetry: _load,
              ),
            },
    );
  }
}
