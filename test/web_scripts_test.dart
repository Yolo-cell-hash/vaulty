import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The website handles a decrypted vault, so it loads only the scripts it
/// needs (#45).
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

  test('the policy has no script-src yet (#45 stays open)', () {
    // FlutterFire writes its loader into the page as inline scripts, one per
    // Firebase product, with contents that change each release. A script-src
    // without 'unsafe-inline' stops Firebase from starting, which broke the
    // vault page in testing. A policy needs nonces or a loader without them.
    expect(csp(), isNot(contains('script-src')));
    expect(csp(), contains("object-src 'none'"));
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

  test('Google\'s sign-in script stays out of the vault page (#102)', () {
    final lock = File('pubspec.lock').readAsStringSync().replaceAll('\r\n', '\n');
    expect(
      lock,
      contains('  google_sign_in_web:\n    dependency: "direct overridden"\n    description:\n      path: "packages/'),
      reason: 'the real plugin loads accounts.google.com/gsi/client as soon as the page starts',
    );
    expect(lock, isNot(contains('google_identity_services_web')), reason: 'the package that loads the script');
  });

  test('the site\'s own pages have no inline script', () {
    final inline = RegExp(r'<script(?![^>]*\bsrc=)[^>]*>', caseSensitive: false);
    expect(inline.hasMatch(File('web/index.html').readAsStringSync()), isFalse);
    for (final f in Directory('site').listSync(recursive: true).whereType<File>()) {
      if (f.path.endsWith('.html')) expect(inline.hasMatch(f.readAsStringSync()), isFalse, reason: f.path);
    }
  });
}
