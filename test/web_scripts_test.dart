import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The website handles a decrypted vault, so it loads only the scripts it
/// needs and says so in its Content-Security-Policy (#45).
void main() {
  String csp() {
    final hosting = (jsonDecode(File('firebase.json').readAsStringSync()) as Map)['hosting'] as Map;
    for (final rule in (hosting['headers'] as List).cast<Map>()) {
      for (final h in (rule['headers'] as List).cast<Map>()) {
        if (h['key'] == 'Content-Security-Policy') return h['value'] as String;
      }
    }
    fail('no Content-Security-Policy header');
  }

  test('the policy limits where scripts come from', () {
    final scripts = csp().split(';').map((d) => d.trim()).firstWhere((d) => d.startsWith('script-src '));
    expect(scripts, contains("'self'"));
    expect(scripts, isNot(contains("'unsafe-inline'")));
    expect(scripts, isNot(contains("'unsafe-eval' ")));
    expect(scripts, isNot(contains('*')));
    expect(scripts, isNot(contains('accounts.google.com')), reason: 'the site has no Google sign-in');
    expect(scripts, isNot(contains('googletagmanager')), reason: 'nor Analytics');
  });

  test('Firebase is told not to load Analytics on the site', () {
    final html = File('web/index.html').readAsStringSync();
    final config = File('web/flutterfire.js').readAsStringSync();
    expect(config, contains("flutterfire_ignore_scripts = ['analytics']"));
    expect(
      html.indexOf('src="flutterfire.js"'),
      allOf(isNonNegative, lessThan(html.indexOf('src="flutter_bootstrap.js"'))),
      reason: 'read before Flutter starts Firebase',
    );
  });

  test('the site has no inline script for the policy to refuse', () {
    final inline = RegExp(r'<script(?![^>]*\bsrc=)[^>]*>', caseSensitive: false);
    expect(inline.hasMatch(File('web/index.html').readAsStringSync()), isFalse);
    for (final f in Directory('site').listSync(recursive: true).whereType<File>()) {
      if (f.path.endsWith('.html')) expect(inline.hasMatch(f.readAsStringSync()), isFalse, reason: f.path);
    }
  });
}
