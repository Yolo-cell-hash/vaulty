import 'package:flutter/foundation.dart';

import 'page_files.dart';

/// Where there's no browser: tests, and the phone app.
PageFiles pageFiles() => _NoFiles();

class _NoFiles implements PageFiles {
  @override
  void start({required ValueChanged<bool> onHover, required ValueChanged<List<PageFile>> onFiles}) {}

  @override
  void stop() {}
}
