import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Em dashes read badly in notifications and app text, so none may appear in
/// the app's code or the website's files. Use a full stop, comma or colon.
void main() {
  test('no em dashes in the app or the website', () {
    const emDash = '\u2014';
    final hits = <String>[];
    for (final dir in ['lib', 'web']) {
      final root = Directory(dir);
      if (!root.existsSync()) continue;
      for (final file in root.listSync(recursive: true).whereType<File>()) {
        if (!RegExp(r'\.(dart|html|js|css|json|md|txt|arb)$').hasMatch(file.path)) continue;
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          if (lines[i].contains(emDash)) hits.add('${file.path}:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(hits, isEmpty, reason: 'Replace each em dash with plain wording:\n${hits.join('\n')}');
  });
}
