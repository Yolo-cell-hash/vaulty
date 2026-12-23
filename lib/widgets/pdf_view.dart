import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../theme/app_theme.dart';
import 'common.dart';
import 'glyphs.dart';

/// How opening a PDF went, once it's settled.
enum PdfOpened { shown, needsPassword, failed }

/// A PDF's pages, drawn from memory: nothing touches disk or the network.
///
/// A PDF with a password of its own asks for it here, every time. Vaulty
/// doesn't keep that password.
class PdfView extends StatefulWidget {
  const PdfView({super.key, required this.bytes, this.onOpened});

  final Uint8List bytes;

  /// Told once the pages show or can't be, and when a password is asked for.
  final void Function(PdfOpened result)? onOpened;

  @override
  State<PdfView> createState() => _PdfViewState();
}

class _PdfViewState extends State<PdfView> {
  PdfDocumentRefDirect? _doc;
  bool _failed = false;

  /// Set while the file waits for its password.
  Completer<String?>? _asking;
  int _tries = 0;
  int _page = 1;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      await pdfrxFlutterInitialize();
      final doc = await PdfDocument.openData(
        widget.bytes,
        passwordProvider: _askPassword,
        // The viewer tells documents apart by this name.
        sourceName: 'vault-${identityHashCode(this)}',
      );
      if (!mounted) return await doc.dispose();
      setState(() {
        // Let go of, with its decrypted pages, when the viewer closes.
        _doc = PdfDocumentRefDirect(doc);
        _asking = null;
      });
      widget.onOpened?.call(PdfOpened.shown);
    } on Object catch (e) {
      // Closing the page while it waits for a password lands here too.
      if (!mounted) return;
      debugPrint('pdf did not open: $e');
      setState(() {
        _failed = true;
        _asking = null;
      });
      widget.onOpened?.call(PdfOpened.failed);
    }
  }

  /// Called again after each wrong password.
  Future<String?> _askPassword() {
    if (!mounted) return Future.value();
    final asking = Completer<String?>();
    if (_tries++ == 0) widget.onOpened?.call(PdfOpened.needsPassword);
    setState(() => _asking = asking);
    return asking.future;
  }

  void _unlock(String password) {
    final asking = _asking;
    if (asking == null || asking.isCompleted) return;
    setState(() => _asking = null);
    asking.complete(password);
  }

  @override
  void dispose() {
    final asking = _asking;
    if (asking != null && !asking.isCompleted) asking.complete(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    if (_failed) {
      return const PdfNotice(
        glyph: G.warning,
        title: 'This PDF couldn’t be opened',
        message: 'The file may be damaged.',
      );
    }
    if (_asking != null) return _PasswordForm(key: ValueKey(_tries), wrong: _tries > 1, onSubmit: _unlock);
    final doc = _doc;
    if (doc == null) return Center(child: Spinner(size: 26, color: c.inkSoft));
    final pages = doc.document.pages.length;
    return Stack(
      children: [
        Positioned.fill(
          child: PdfViewer(
            doc,
            params: PdfViewerParams(
              backgroundColor: c.sunken,
              // As far as any other page moves. The default is a fifth of that.
              scrollByMouseWheel: 1,
              onPageChanged: (page) {
                if (mounted && page != null && page != _page) setState(() => _page = page);
              },
            ),
          ),
        ),
        if (pages > 1)
          Positioned(
            left: 0,
            right: 0,
            bottom: 16 + MediaQuery.paddingOf(context).bottom,
            child: IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(999)),
                  child: Text(
                    '$_page of $pages',
                    semanticsLabel: 'Page $_page of $pages',
                    style: context.type.caption.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Said in place of the pages: what's wrong, and maybe a way to try again.
class PdfNotice extends StatelessWidget {
  const PdfNotice({super.key, required this.glyph, required this.title, required this.message, this.onRetry});

  final G glyph;
  final String title;
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Space.page),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              VIcon(glyph, size: 34, color: c.inkFaint),
              const SizedBox(height: 16),
              Text(title, style: context.type.title, textAlign: TextAlign.center),
              const SizedBox(height: 6),
              Text(message, style: context.type.bodySoft, textAlign: TextAlign.center),
              if (onRetry != null) ...[const SizedBox(height: 22), VButton(label: 'Try again', onPressed: onRetry)],
            ],
          ),
        ),
      ),
    );
  }
}

class _PasswordForm extends StatefulWidget {
  const _PasswordForm({super.key, required this.wrong, required this.onSubmit});

  /// The last one didn't open it.
  final bool wrong;
  final ValueChanged<String> onSubmit;

  @override
  State<_PasswordForm> createState() => _PasswordFormState();
}

class _PasswordFormState extends State<_PasswordForm> {
  final _password = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    // Asked for, not autofocus: that gives way when something around this
    // already has the focus, as the website's dialog does.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_password.text.isNotEmpty) widget.onSubmit(_password.text);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Space.page),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              VIcon(G.lock, size: 34, color: c.inkFaint),
              const SizedBox(height: 16),
              Text('This PDF has its own password', style: context.type.title, textAlign: TextAlign.center),
              const SizedBox(height: 6),
              Text(
                'It was set by whoever made the file. Vaulty doesn’t keep it.',
                style: context.type.bodySoft,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 22),
              TextField(
                controller: _password,
                focusNode: _focus,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  hintText: 'PDF password',
                  errorText: widget.wrong ? 'That password didn’t open it' : null,
                ),
              ),
              const SizedBox(height: 14),
              VButton(label: 'Open', onPressed: _submit),
            ],
          ),
        ),
      ),
    );
  }
}
