import 'dart:io';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/web/main_web.dart';

/// The website's first visit: something on screen while the app downloads
/// (#44), and screen readers reach the page without a hidden button (#46).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('first visit', () {
    final html = File('web/index.html').readAsStringSync();

    test('shows a loader with words right away, made of plain HTML', () {
      expect(html, contains('id="loading"'));
      expect(html, contains('role="status"'));
      expect(html, contains('Loading your vault page'));
      expect(html, contains('Reload the page'), reason: 'a way out if the first load stalls');
    });

    test('hides the loader once Flutter is on the page', () {
      expect(html, contains('body:has(flutter-view) #loading'));
    });

    test('needs no inline script, so a strict script policy can keep it', () {
      final inline = RegExp(r'<script(?![^>]*\bsrc=)[^>]*>', caseSensitive: false);
      expect(inline.hasMatch(html), isFalse);
    });
  });

  test('screen readers are on from the start', () {
    expect(SemanticsBinding.instance.semanticsEnabled, isFalse);
    enableScreenReaders();
    enableScreenReaders(); // twice is harmless
    expect(SemanticsBinding.instance.semanticsEnabled, isTrue);
  });
}
