// Builds the website's own pages: the landing page, About, and the privacy
// policy, terms of use and data deletion page, made from the Markdown files in
// the repo so the site and the repo never disagree. The website's vault (the
// Flutter app in lib/web/) is built separately into <out>/open/. See WEB.md.
//
//   dart run tool/build_site.dart [--out build/site]
//
// The pages run no scripts and load nothing from other sites.
import 'dart:io';

import 'package:markdown/markdown.dart' as md;

import 'site_glyphs.dart';

/// One page of the site.
class SitePage {
  const SitePage({
    required this.path,
    required this.source,
    required this.title,
    required this.description,
    this.draft = false,
  });

  /// Where it's served: '' for the home page, 'about' for /about/, or a file
  /// name such as '404.html'.
  final String path;

  /// An HTML fragment in site/pages/, or a Markdown file at the repo root.
  final String source;
  final String title;
  final String description;

  /// Legal pages that still need a lawyer's review show a banner saying so.
  final bool draft;

  bool get isMarkdown => source.endsWith('.md');

  String get outFile => path.endsWith('.html') ? path : (path.isEmpty ? 'index.html' : '$path/index.html');

  /// The address it's served at.
  String get url => path.endsWith('.html') ? '/$path' : (path.isEmpty ? '/' : '/$path/');
}

const pages = [
  SitePage(
    path: '',
    source: 'site/pages/home.html',
    title: 'Vaulty: the little things you keep forgetting, kept',
    description:
        'A private notebook for facts and dates, encrypted on your phone, with reminders before things expire.',
  ),
  SitePage(
    path: 'about',
    source: 'site/pages/about.html',
    title: 'About Vaulty',
    description: 'Who makes Vaulty, and how it keeps your vault private.',
  ),
  SitePage(
    path: 'privacy',
    source: 'PRIVACY.md',
    title: 'Privacy policy · Vaulty',
    description: 'What Vaulty keeps about you, why, where, for how long, and your rights.',
    draft: true,
  ),
  SitePage(
    path: 'terms',
    source: 'TERMS.md',
    title: 'Terms of use · Vaulty',
    description: 'The rules for using Vaulty.',
    draft: true,
  ),
  SitePage(
    path: 'delete-account',
    source: 'DATA_DELETION.md',
    title: 'Delete your data · Vaulty',
    description: 'How to delete your Vaulty account and data, in the app or by asking us.',
    draft: true,
  ),
  SitePage(
    path: '404.html',
    source: 'site/pages/404.html',
    title: 'Not found · Vaulty',
    description: 'This page does not exist.',
  ),
];

/// Links between the Markdown files, rewritten to the pages that show them.
const _mdRoutes = {'PRIVACY.md': '/privacy/', 'TERMS.md': '/terms/', 'DATA_DELETION.md': '/delete-account/'};

/// Copied as is: path in the repo → path under the site.
const _assets = {
  'site/assets/site.css': 'assets/site.css',
  'assets/fonts/InstrumentSans-400.ttf': 'assets/fonts/InstrumentSans-400.ttf',
  'assets/fonts/InstrumentSans-600.ttf': 'assets/fonts/InstrumentSans-600.ttf',
  'assets/fonts/InstrumentSans-700.ttf': 'assets/fonts/InstrumentSans-700.ttf',
  'assets/fonts/OFL-InstrumentSans.txt': 'assets/fonts/OFL-InstrumentSans.txt',
  'assets/fonts/DMMono-Medium.ttf': 'assets/fonts/DMMono-Medium.ttf',
  'assets/fonts/OFL-DMMono.txt': 'assets/fonts/OFL-DMMono.txt',
  'site/assets/vo.png': 'assets/vo.png',
  'web/icons/Icon-192.png': 'assets/icon-192.png',
  'web/favicon.png': 'assets/favicon.png',
};

/// Text still to be filled in or decided, as written in the sources.
final placeholder = RegExp(r'\[(?:TO FILL|TO DECIDE)(?::[^\]]*)?\]');

const _draftBanner =
    '<div class="draft">{{g:warning}}<span>Draft: this page needs a lawyer\'s review before Vaulty launches. '
    'Highlighted text is still to be filled in or decided.</span></div>';

/// Shortcuts at the top of the deletion page, to the section for each case.
const _deleteChoices = '''<nav class="choices" aria-label="Pick what fits">
  <a class="glass" href="#delete-your-account-in-the-app">{{g:phone}}<strong>I have the app</strong><span>Delete your account there. It takes effect straight away.</span></a>
  <a class="glass" href="#ask-us-to-delete-it">{{g:person}}<strong>I lost my phone</strong><span>Email us from the address you sign in with.</span></a>
  <a class="glass" href="#delete-only-some-data">{{g:trash}}<strong>I only want some of it gone</strong><span>One item, one phone, usage data or a website session.</span></a>
</nav>''';

/// Where pages place a glyph: {{g:lock}}.
final _glyph = RegExp(r'\{\{g:([a-z]+)\}\}');

/// What a build made: the pages, and the placeholders left in each.
class SiteBuild {
  SiteBuild(this.files, this.placeholders);

  /// Path under the output directory → contents, for the pages.
  final Map<String, String> files;

  /// Page address → placeholders on it.
  final Map<String, List<String>> placeholders;
}

/// Renders every page, reading sources from [root]. Writes nothing.
SiteBuild renderSite(Directory root) {
  final layout = File('${root.path}/site/layout.html').readAsStringSync();
  final files = <String, String>{};
  final todo = <String, List<String>>{};
  for (final page in pages) {
    final source = File('${root.path}/${page.source}').readAsStringSync();
    final body = page.isMarkdown ? _document(page, _markdown(source)) : source;
    var html = layout
        .replaceAll('{{title}}', _escape(page.title))
        .replaceAll('{{description}}', _escape(page.description))
        .replaceAll('{{bodyClass}}', page.isMarkdown ? 'doc' : 'page')
        .replaceAll('{{content}}', body)
        // The capsule's lens sits under the page you're on, as in the app's tab bar.
        .replaceAll(
          '<a class="lk hide-narrow" href="${page.url}">',
          '<a class="lk hide-narrow" href="${page.url}" aria-current="page">',
        )
        .replaceAllMapped(_glyph, (m) => glyphSvg(m[1]!));
    todo[page.url] = [for (final m in placeholder.allMatches(html)) m[0]!];
    html = html.replaceAllMapped(placeholder, (m) => '<mark class="todo">${m[0]}</mark>');
    files[page.outFile] = html;
  }
  return SiteBuild(files, todo);
}

String _markdown(String source) {
  // The draft note at the top of each file is for readers of the repo; the
  // site shows its own banner instead.
  final text = source.replaceFirst(RegExp(r'^> \*\*Draft\.\*\*.*\n\n?', multiLine: true), '');
  var html = md.markdownToHtml(text, extensionSet: md.ExtensionSet.gitHubWeb);
  for (final MapEntry(key: file, value: route) in _mdRoutes.entries) {
    html = html.replaceAll('href="$file#', 'href="$route#').replaceAll('href="$file"', 'href="$route"');
  }
  return html;
}

final _h1 = RegExp(r'<h1[^>]*>(.*?)</h1>\s*', dotAll: true);
final _updated = RegExp(r'<p><em>(Last updated:[^<]*)</em></p>\s*');
final _h2 = RegExp(r'<h2 id="([^"]+)">(.*?)</h2>', dotAll: true);
final _tags = RegExp(r'<[^>]+>');

/// A policy page: its title with the last word picked out, when it was last
/// updated, the draft banner, and the text beside a list of its sections.
String _document(SitePage page, String html) {
  final out = StringBuffer();
  var title = page.title;
  final h1 = _h1.firstMatch(html);
  if (h1 != null) {
    title = h1[1]!;
    html = html.replaceRange(h1.start, h1.end, '');
  }
  final cut = title.lastIndexOf(' ');
  final heading = cut < 0 ? title : '${title.substring(0, cut)} <span class="ac">${title.substring(cut + 1)}</span>';
  final updated = _updated.firstMatch(html);
  if (updated != null) html = html.replaceRange(updated.start, updated.end, '');
  out
    ..writeln('<section class="doc-head">')
    ..writeln('  <h1>$heading</h1>');
  if (updated != null) out.writeln('  <p class="updated">${updated[1]}</p>');
  out.writeln('</section>');
  if (page.path == 'delete-account') out.writeln(_deleteChoices);
  if (page.draft) out.writeln(_draftBanner);
  out
    ..writeln('<div class="doc-body">')
    ..writeln('<nav class="toc" aria-label="On this page">')
    ..writeln('  <span class="eb">On this page</span>');
  for (final m in _h2.allMatches(html)) {
    out.writeln('  <a href="#${m[1]}">${m[2]!.replaceAll(_tags, '')}</a>');
  }
  out.writeln('  <span class="eb also">Also read</span>');
  for (final other in pages.where((p) => p.isMarkdown && p.path != page.path)) {
    out.writeln('  <a class="quiet" href="${other.url}">${_shortTitle(other)}</a>');
  }
  out
    ..writeln('</nav>')
    ..writeln('<article>')
    ..write(html)
    ..writeln('</article>')
    ..writeln('</div>');
  return out.toString();
}

/// "Privacy policy · Vaulty" → "Privacy policy".
String _shortTitle(SitePage page) => page.title.split(' · ').first;

String _escape(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('"', '&quot;');

/// Writes the pages and assets under [out], leaving anything else there (such
/// as the Flutter build in open/) alone.
SiteBuild writeSite(Directory root, Directory out) {
  final site = renderSite(root);
  for (final MapEntry(key: path, value: html) in site.files.entries) {
    File('${out.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(html);
  }
  for (final MapEntry(key: from, value: to) in _assets.entries) {
    final target = File('${out.path}/$to')..parent.createSync(recursive: true);
    File('${root.path}/$from').copySync(target.path);
  }
  return site;
}

void main(List<String> args) {
  final i = args.indexOf('--out');
  final out = Directory(i >= 0 && i + 1 < args.length ? args[i + 1] : 'build/site');
  final site = writeSite(Directory.current, out);
  stdout.writeln('Wrote ${site.files.length} pages to ${out.path}');
  final open = site.placeholders.entries.where((e) => e.value.isNotEmpty);
  for (final MapEntry(key: url, value: items) in open) {
    stdout.writeln('  $url: ${items.length} still to fill in or decide');
  }
}
