import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import '../widgets/common.dart' hide Wordmark;
import '../widgets/glyphs.dart';
// Fetched the first time a PDF is opened, so the page itself stays as quick to
// load as before.
import '../widgets/pdf_view.dart' deferred as viewer;
import 'web_look.dart';

/// A PDF over the page. [load] fetches and opens it, in this browser.
Future<void> showWebPdf(BuildContext context, {required String? name, required Future<Uint8List?> Function() load}) =>
    showDialog<void>(
      context: context,
      barrierColor: context.web.scrim,
      builder: (_) => _WebPdf(name: name, load: load),
    );

class _WebPdf extends StatefulWidget {
  const _WebPdf({required this.name, required this.load});

  final String? name;
  final Future<Uint8List?> Function() load;

  @override
  State<_WebPdf> createState() => _WebPdfState();
}

class _WebPdfState extends State<_WebPdf> {
  late Future<Uint8List?> _bytes = _open();

  Future<Uint8List?> _open() async {
    final (bytes, _) = await (widget.load(), viewer.loadLibrary()).wait;
    return bytes;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 700;
    // Escape has to work with nothing in here to focus, such as when the file
    // turns out to be damaged.
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).pop()},
      child: Focus(autofocus: true, child: _dialog(context, c, size, narrow)),
    );
  }

  Widget _dialog(BuildContext context, VaultyColors c, Size size, bool narrow) {
    return Dialog(
      backgroundColor: c.bg,
      insetPadding: EdgeInsets.symmetric(horizontal: narrow ? 10 : 32, vertical: narrow ? 14 : 28),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: SizedBox(
        width: 940,
        height: size.height,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 10, 10, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.name ?? 'PDF',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: webText(context, 16, weight: FontWeight.w600),
                    ),
                  ),
                  WebIconButton(G.close, label: 'Close', onTap: () => Navigator.of(context).pop()),
                ],
              ),
            ),
            Expanded(
              child: FutureBuilder<Uint8List?>(
                future: _bytes,
                builder: (context, snap) {
                  if (snap.connectionState != ConnectionState.done) return const Center(child: Spinner(size: 26));
                  final bytes = snap.data;
                  if (bytes != null) return viewer.PdfView(bytes: bytes);
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('Couldn’t load this PDF', style: webText(context, 16, weight: FontWeight.w600)),
                        const SizedBox(height: 14),
                        WebButton(
                          label: 'Try again',
                          kind: WebButtonKind.glass,
                          height: 42,
                          onPressed: () => setState(() {
                            _bytes = _open();
                          }),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
