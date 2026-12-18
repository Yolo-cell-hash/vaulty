import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/build_site.dart';
import '../tool/site_glyphs.dart';

/// The website's own pages (tool/build_site.dart): they build, link only to
/// pages that exist, run no scripts, and the legal ones cover what India's DPDP
/// Act and the GDPR ask a notice to say.
void main() {
  final site = renderSite(Directory.current);
  String page(String url) => site.files[pages.firstWhere((p) => p.url == url).outFile]!;

  test('every page is built', () {
    expect(
      site.files.keys,
      containsAll([
        'index.html',
        'about/index.html',
        'privacy/index.html',
        'terms/index.html',
        'delete-account/index.html',
        '404.html',
      ]),
    );
  });

  test('internal links lead to a page that exists, or to the vault viewer', () {
    final urls = {for (final p in pages) p.url, '/open/'};
    final href = RegExp(r'href="(/[^"#]*)(#[^"]*)?"');
    for (final MapEntry(key: file, value: html) in site.files.entries) {
      for (final m in href.allMatches(html)) {
        final target = m[1]!;
        if (target.startsWith('/assets/')) continue;
        expect(urls, contains(target), reason: '$file links to $target');
      }
    }
  });

  test('anchors into the privacy policy exist', () {
    final privacy = page('/privacy/');
    final anchor = RegExp(r'href="(?:/privacy/)?#([^"]+)"');
    final linking = [privacy, page('/delete-account/'), page('/terms/')];
    for (final html in linking) {
      for (final m in anchor.allMatches(html)) {
        if (html != privacy && !m[0]!.contains('/privacy/')) continue;
        expect(privacy, contains('id="${m[1]}"'), reason: 'no heading for #${m[1]}');
      }
    }
  });

  test('no page runs a script or loads from another site', () {
    for (final MapEntry(key: file, value: html) in site.files.entries) {
      expect(html, isNot(contains('<script')), reason: file);
      expect(
        RegExp(r'(src|href)="(https?:)?//').hasMatch(html.replaceAll(RegExp(r'<a [^>]*>'), '')),
        isFalse,
        reason: file,
      );
      expect(html, contains("default-src 'none'"), reason: file);
    }
  });

  test('the home page leads to the QR sign-in', () {
    expect(page('/'), contains('href="/open/"'));
    expect(page('/'), contains('Open on a computer'));
  });

  test('legal pages carry the draft banner, and placeholders are marked', () {
    for (final url in ['/privacy/', '/terms/', '/delete-account/']) {
      expect(page(url), contains('class="draft"'), reason: url);
    }
    expect(page('/'), isNot(contains('class="draft"')));
    expect(site.placeholders['/privacy/'], isNotEmpty);
    expect(page('/privacy/'), contains('<mark class="todo">[TO FILL: contact email]</mark>'));
  });

  test('the privacy policy says what DPDP and GDPR notices need', () {
    final privacy = page('/privacy/');
    for (final heading in [
      'Who we are', // controller / data fiduciary and contact
      'Why we use your data', // purposes and legal bases
      'Where your data is stored', // transfers
      'How long we keep it', // retention
      'Your rights', // access, correction, erasure, withdrawal, nomination
      'Children',
      'Contact and complaints', // grievance officer
      'The website',
    ]) {
      expect(privacy, contains('>$heading</h2>'), reason: heading);
    }
    for (final phrase in [
      'Data Protection Board of India',
      'data protection authority',
      'Withdraw consent',
      'Nominate someone',
    ]) {
      expect(privacy, contains(phrase), reason: phrase);
    }
  });

  test('the data deletion page explains the app and the request routes', () {
    final delete = page('/delete-account/');
    expect(delete, contains('Delete your account in the app'));
    expect(delete, contains('Ask us to delete it'));
    expect(delete, contains('You → Account → Delete account'));
  });

  test('pages are drawn with the app\'s pieces: glyphs, the nav capsule and its lens', () {
    for (final MapEntry(key: file, value: html) in site.files.entries) {
      expect(html, isNot(contains('{{')), reason: '$file has a placeholder the build left in');
      expect(html, contains('class="capsule"'), reason: file);
    }
    expect(page('/'), contains('<svg class="g" viewBox="0 0 24 24"'));
    expect(page('/'), contains('class="phone"'));
    expect(page('/'), contains('<a class="tab hide-narrow" href="/" aria-current="page">'));
    expect(page('/about/'), contains('<a class="tab" href="/about/" aria-current="page">'));
    expect(page('/privacy/'), contains('href="/privacy/" aria-current="page"'));
    expect(page('/terms/'), isNot(contains('aria-current')));
    expect(page('/privacy/'), contains('<article>'));
  });

  test('every website glyph draws', () {
    for (final name in glyphNames) {
      final svg = glyphSvg(name);
      expect(svg, startsWith('<svg class="g"'), reason: name);
      expect(svg, isNot(contains('NaN')), reason: name);
    }
    expect(() => glyphSvg('nope'), throwsArgumentError);
  });

  test('writes pages and assets without touching the viewer build', () {
    final out = Directory.systemTemp.createTempSync('site');
    addTearDown(() => out.deleteSync(recursive: true));
    final viewer = File('${out.path}/open/index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync('viewer');
    writeSite(Directory.current, out);
    expect(viewer.readAsStringSync(), 'viewer');
    for (final path in [
      'index.html',
      'privacy/index.html',
      'assets/site.css',
      'assets/fonts/InstrumentSans-700.ttf',
      'assets/icon-192.png',
      'assets/favicon.png',
      'assets/vo.png',
      'assets/fonts/DMMono-Medium.ttf',
    ]) {
      expect(File('${out.path}/$path').existsSync(), isTrue, reason: path);
    }
  });
}
