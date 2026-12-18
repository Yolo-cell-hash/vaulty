import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/memory.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import 'viewer_controller.dart';

/// The view-only website: a QR code, then the vault, read-only.
class ViewerApp extends StatelessWidget {
  const ViewerApp({super.key, required this.controller});

  final ViewerController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Vaulty',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.build(Brightness.light),
      darkTheme: AppTheme.build(Brightness.dark),
      home: ViewerHome(controller: controller),
    );
  }
}

class ViewerHome extends StatelessWidget {
  const ViewerHome({super.key, required this.controller});

  final ViewerController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Scaffold(
        body: SafeArea(
          child: switch (controller.state) {
            ViewerStarting() || ViewerOpening() => const Center(child: Spinner()),
            ViewerUnavailable(:final message) => _Message(title: message, body: null),
            ViewerShowingCode(:final code) => _CodeView(data: code.encode()),
            ViewerOpen() && final open => VaultView(
              state: open,
              onRefresh: controller.refresh,
              onSignOut: controller.signOut,
            ),
            ViewerEnded(:final reason) => _Message(
              title: switch (reason) {
                EndReason.expired => 'Your session ended',
                EndReason.removed => 'Your phone signed this computer out',
                EndReason.signedOut => 'Signed out',
                EndReason.failed => 'That didn’t work',
              },
              body: switch (reason) {
                EndReason.failed => 'Couldn’t open your vault here. Check your connection and scan a new code.',
                _ => 'Nothing from your vault is kept on this computer.',
              },
              action: 'Show a new code',
              onAction: controller.start,
            ),
          },
        ),
      ),
    );
  }
}

/// Keeps the site to a readable column on wide screens.
class _Column extends StatelessWidget {
  const _Column({required this.child, this.maxWidth = 720});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}

class _CodeView extends StatelessWidget {
  const _CodeView({required this.data});

  final String data;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return _Column(
      maxWidth: 520,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(Space.page, 48, Space.page, 40),
        children: [
          Text('Vaulty', style: context.type.eyebrow),
          const SizedBox(height: 10),
          Text('See your vault on this computer', style: context.type.display),
          const SizedBox(height: 12),
          Text(
            'View only, for 15 minutes. Your vault is opened in this browser, and nothing is saved here.',
            style: context.type.bodySoft,
          ),
          const SizedBox(height: 28),
          Center(
            child: Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                // A QR code reads best dark on light, in either theme.
                color: Colors.white,
                borderRadius: BorderRadius.circular(Radii.l),
                border: Border.all(color: c.line),
              ),
              child: Semantics(
                label: 'QR code to scan with Vaulty on your phone',
                child: QrImageView(
                  data: data,
                  size: 240,
                  padding: EdgeInsets.zero,
                  backgroundColor: Colors.white,
                  eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Color(0xFF111111)),
                  dataModuleStyle: const QrDataModuleStyle(
                    dataModuleShape: QrDataModuleShape.square,
                    color: Color(0xFF111111),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 28),
          const _Step(n: 1, text: 'Open Vaulty on your phone.'),
          const _Step(n: 2, text: 'Go to You → Account → Open on a computer.'),
          const _Step(n: 3, text: 'Scan this code, and approve.'),
          const SizedBox(height: 16),
          Text(
            'The code changes every few minutes. Only scan a code on a site you opened yourself.',
            style: context.type.caption,
          ),
          const SizedBox(height: 20),
          const SiteLinks(),
        ],
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.n, required this.text});

  final int n;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 26, child: Text('$n.', style: context.type.mono(15))),
        Expanded(child: Text(text, style: context.type.body)),
      ],
    ),
  );
}

class _Message extends StatelessWidget {
  const _Message({required this.title, required this.body, this.action, this.onAction});

  final String title;
  final String? body;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => _Column(
    maxWidth: 520,
    child: Padding(
      padding: const EdgeInsets.all(Space.page),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: context.type.headline),
          if (body != null) ...[const SizedBox(height: 10), Text(body!, style: context.type.bodySoft)],
          if (action != null) ...[
            const SizedBox(height: 24),
            VButton(label: action!, expand: false, onPressed: onAction),
          ],
        ],
      ),
    ),
  );
}

/// The vault, read-only: search, a list, and an item's details on tap.
class VaultView extends StatefulWidget {
  const VaultView({super.key, required this.state, required this.onRefresh, required this.onSignOut});

  final ViewerOpen state;
  final Future<void> Function() onRefresh;
  final Future<void> Function() onSignOut;

  @override
  State<VaultView> createState() => _VaultViewState();
}

class _VaultViewState extends State<VaultView> {
  String _query = '';
  bool _refreshing = false;
  late Timer _tick;

  @override
  void initState() {
    super.initState();
    // The countdown in the header.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  List<Memory> get _shown {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.state.items;
    return [
      for (final m in widget.state.items)
        if (m.title.toLowerCase().contains(q) ||
            (!m.isSensitive && m.rawContent.toLowerCase().contains(q)) ||
            m.tags.any((t) => t.name.toLowerCase().contains(q)))
          m,
    ];
  }

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    try {
      await widget.onRefresh();
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final minutes = (widget.state.expires.difference(DateTime.now()).inSeconds / 60).ceil().clamp(0, 999);
    final items = _shown;
    return _Column(
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(Space.page, 32, Space.page, 0),
            sliver: SliverList.list(
              children: [
                Row(
                  children: [
                    Expanded(child: Text('Your vault', style: context.type.display)),
                    VIconButton(G.repeat, label: 'Refresh', onTap: _refreshing ? null : _refresh),
                    const SizedBox(width: 8),
                    VButton(
                      label: 'Sign out',
                      kind: ButtonStyleKind.outline,
                      expand: false,
                      height: 44,
                      onPressed: widget.onSignOut,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'View only. Ends in $minutes min, or when you sign out here or on your phone.',
                  style: context.type.bodySoft,
                ),
                if (widget.state.hidden > 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${widget.state.hidden} newer ${widget.state.hidden == 1 ? 'item isn’t' : 'items aren’t'} shown. '
                    'Scan a new code to see ${widget.state.hidden == 1 ? 'it' : 'them'}.',
                    style: context.type.caption,
                  ),
                ],
                const SizedBox(height: 20),
                TextField(
                  decoration: const InputDecoration(hintText: 'Search your vault', prefixIcon: Icon(Icons.search)),
                  onChanged: (v) => setState(() => _query = v),
                ),
                const SizedBox(height: 16),
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 24),
                    child: Text(
                      widget.state.items.isEmpty ? 'Nothing is backed up yet.' : 'Nothing matches.',
                      style: context.type.bodySoft,
                    ),
                  ),
              ],
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(Space.page, 0, Space.page, 40),
            sliver: SliverList.separated(
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, i) => _ItemCard(memory: items[i]),
            ),
          ),
        ],
      ),
    );
  }
}

class _ItemCard extends StatefulWidget {
  const _ItemCard({required this.memory});

  final Memory memory;

  @override
  State<_ItemCard> createState() => _ItemCardState();
}

class _ItemCardState extends State<_ItemCard> {
  bool _open = false;
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final m = widget.memory;
    final hide = m.isSensitive && !_revealed;
    final when = m.nextDate;
    return VCard(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      child: InkWell(
        onTap: () => setState(() => _open = !_open),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(m.title, style: context.type.item)),
                if (m.hasExpiry) Text(m.countdownText, style: context.type.caption),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              [
                m.category.label,
                if (when != null) DateFormat.yMMMd().format(when),
                for (final t in m.tags) t.label,
              ].join(' · '),
              style: context.type.caption,
            ),
            if (_open) ...[
              const SizedBox(height: 12),
              if (hide)
                VButton(
                  label: 'Show',
                  icon: G.eye,
                  kind: ButtonStyleKind.outline,
                  expand: false,
                  height: 40,
                  onPressed: () => setState(() => _revealed = true),
                )
              else ...[
                if (m.rawContent.isNotEmpty) SelectableText(m.rawContent, style: context.type.body),
                for (final meta in m.metadata)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 140, child: Text(meta.key, style: context.type.caption)),
                        Expanded(child: SelectableText(meta.value, style: context.type.mono(14))),
                      ],
                    ),
                  ),
                if (m.attachments.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('Photos stay on your phone.', style: context.type.caption),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// Links back to the website's own pages (tool/build_site.dart), in this tab.
class SiteLinks extends StatelessWidget {
  const SiteLinks({super.key});

  static const links = {
    'Home': '/',
    'Privacy': '/privacy/',
    'Terms': '/terms/',
    'Delete your data': '/delete-account/',
  };

  /// Opens a page of the site in this tab. Swapped out in tests.
  @visibleForTesting
  static void Function(String path) open = (path) => launchUrl(Uri.parse(path), webOnlyWindowName: '_self');

  @override
  Widget build(BuildContext context) {
    final style = context.type.caption.copyWith(color: context.vc.brand, decoration: TextDecoration.underline);
    return Wrap(
      spacing: 6,
      runSpacing: 2,
      children: [
        // TextButtons, so each link takes keyboard focus and opens with Enter.
        for (final MapEntry(key: label, value: path) in links.entries)
          Semantics(
            link: true,
            child: TextButton(
              onPressed: () => open(path),
              style: TextButton.styleFrom(
                foregroundColor: context.vc.brand,
                textStyle: style,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(label),
            ),
          ),
      ],
    );
  }
}
