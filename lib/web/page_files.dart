import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../widgets/glyphs.dart';
import 'page_files_none.dart' if (dart.library.js_interop) 'page_files_browser.dart' as browser;
import 'web_look.dart';

/// Files dragged onto the page or pasted into it. The browser's side is in
/// page_files_browser.dart; tests swap in their own.
abstract class PageFiles {
  static PageFiles instance = browser.pageFiles();

  /// [onHover]: files are over the page (true) or gone again. [onFiles]: some
  /// were let go or pasted.
  void start({required ValueChanged<bool> onHover, required ValueChanged<List<PageFile>> onFiles});

  void stop();
}

/// One file, not read yet.
class PageFile {
  const PageFile({required this.name, required this.size, required this.read});

  final String name;

  /// In bytes, so one that's too big is never read.
  final int size;
  final Future<Uint8List> Function() read;
}

/// Takes files dropped or pasted anywhere on the page. When several are open,
/// like a dialog over the vault, the newest gets them.
class TakesFiles extends StatefulWidget {
  const TakesFiles({super.key, required this.onFiles, required this.label, required this.child, this.radius = 0});

  final ValueChanged<List<PageFile>> onFiles;

  /// What letting go will do, shown while files are over the page.
  final String label;
  final double radius;
  final Widget child;

  @override
  State<TakesFiles> createState() => _TakesFilesState();
}

class _TakesFilesState extends State<TakesFiles> {
  static final _open = <_TakesFilesState>[];
  bool _hover = false;

  @override
  void initState() {
    super.initState();
    _open.add(this);
    if (_open.length == 1) {
      PageFiles.instance.start(
        onHover: (over) {
          for (final t in _open) {
            t._show(over && t == _open.last);
          }
        },
        onFiles: (files) {
          for (final t in _open) {
            t._show(false);
          }
          if (files.isNotEmpty) _open.lastOrNull?.widget.onFiles(files);
        },
      );
    }
  }

  @override
  void dispose() {
    _open.remove(this);
    if (_open.isEmpty) PageFiles.instance.stop();
    super.dispose();
  }

  void _show(bool hover) {
    if (mounted && hover != _hover) setState(() => _hover = hover);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vc, w = context.web;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        if (_hover)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                key: const ValueKey('drop'),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: w.sheet.withValues(alpha: .92),
                  borderRadius: BorderRadius.circular(widget.radius),
                  border: Border.all(color: c.brand, width: 2),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    VIcon(G.image, size: 32, color: c.brand),
                    const SizedBox(height: 12),
                    Text(widget.label, style: webText(context, 20, weight: FontWeight.w600)),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
