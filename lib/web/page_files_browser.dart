import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import 'page_files.dart';

PageFiles pageFiles() => _BrowserFiles();

class _BrowserFiles implements PageFiles {
  final _listeners = <String, JSFunction>{};

  @override
  void start({required ValueChanged<bool> onHover, required ValueChanged<List<PageFile>> onFiles}) {
    void on(String event, void Function(web.Event e) handle) {
      final listener = handle.toJS;
      _listeners[event] = listener;
      // On the way down, before Flutter's own hidden text field sees a paste.
      web.document.addEventListener(event, listener, true.toJS);
    }

    bool hasFiles(web.DragEvent e) => e.dataTransfer?.types.toDart.any((t) => t.toDart == 'Files') ?? false;

    // Left to itself the browser opens a dropped file in place of the page,
    // which would end the session.
    void over(web.Event e) {
      e as web.DragEvent;
      if (!hasFiles(e)) return;
      e.preventDefault();
      e.dataTransfer!.dropEffect = 'copy';
      onHover(true);
    }

    on('dragenter', over);
    on('dragover', over);
    on('dragleave', (e) {
      // Nowhere to go next means it left the window, not just one part of it.
      if ((e as web.DragEvent).relatedTarget == null) onHover(false);
    });
    on('drop', (e) {
      e as web.DragEvent;
      if (!hasFiles(e)) return;
      e.preventDefault();
      onFiles(_files(e.dataTransfer!.files));
    });
    on('paste', (e) {
      final files = _files((e as web.ClipboardEvent).clipboardData?.files);
      // Pasted text is left for the field it was meant for.
      if (files.isEmpty) return;
      e.preventDefault();
      onFiles(files);
    });
  }

  static List<PageFile> _files(web.FileList? list) => [
    for (var i = 0; i < (list?.length ?? 0); i++)
      if (list!.item(i) case final file?)
        PageFile(
          name: file.name,
          size: file.size,
          read: () async => (await file.arrayBuffer().toDart).toDart.asUint8List(),
        ),
  ];

  @override
  void stop() {
    _listeners.forEach((event, listener) => web.document.removeEventListener(event, listener, true.toJS));
    _listeners.clear();
  }
}
