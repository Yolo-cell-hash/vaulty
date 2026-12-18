import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/memory.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import 'viewer_controller.dart';
import 'web_editor.dart';

/// The website: a QR code, then the vault, used like on another phone.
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
            ViewerOpen() && final open => VaultView(state: open, controller: controller),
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
          Text('Use your vault on this computer', style: context.type.display),
          const SizedBox(height: 12),
          Text(
            'For up to an hour, like another phone: view, add, change and delete. Your vault is opened in this '
            'browser, and nothing is saved on this computer.',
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

/// The vault: search, a list, an item's details on tap, and adding, changing
/// and deleting items as on a phone.
class VaultView extends StatefulWidget {
  const VaultView({super.key, required this.state, required this.controller, this.pick});

  final ViewerOpen state;
  final ViewerController controller;

  /// Picks photos for the editor. Swapped out in tests.
  final PhotoPicker? pick;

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
      await widget.controller.refresh();
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _edit(Memory memory, {bool isNew = false}) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => WebEditor(controller: widget.controller, memory: memory, isNew: isNew, pick: widget.pick),
      ),
    );
    if (saved == true && mounted) toaster(context)(isNew ? 'Added to your vault' : 'Saved');
  }

  Future<void> _delete(Memory memory) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete “${memory.title}”?',
      message: 'It goes from your vault on every device, and its photos with it.',
      confirm: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await widget.controller.delete(memory.id);
      if (mounted) toaster(context)('Deleted');
    } on ViewerActionFailed catch (e) {
      if (mounted) toaster(context)(e.message, icon: G.close);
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
                      onPressed: widget.controller.signOut,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text('Ends in $minutes min, or when you sign out here or on your phone.', style: context.type.bodySoft),
                if (widget.state.unreadable > 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${widget.state.unreadable} ${widget.state.unreadable == 1 ? 'item couldn’t' : 'items couldn’t'} '
                    'be opened here. Update Vaulty on your phone, then scan a new code.',
                    style: context.type.caption,
                  ),
                ],
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerLeft,
                  child: VButton(
                    label: 'Add an item',
                    icon: G.plus,
                    expand: false,
                    height: 44,
                    onPressed: () => _edit(widget.controller.blank(), isNew: true),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  decoration: const InputDecoration(hintText: 'Search your vault', prefixIcon: Icon(Icons.search)),
                  onChanged: (v) => setState(() => _query = v),
                ),
                const SizedBox(height: 16),
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 24),
                    child: Text(
                      widget.state.items.isEmpty ? 'Your vault is empty.' : 'Nothing matches.',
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
              itemBuilder: (context, i) => _ItemCard(
                key: ValueKey(items[i].id),
                memory: items[i],
                photos: widget.state.photos[items[i].id] ?? const [],
                conflictCopy: widget.controller.isConflictCopy(items[i].id),
                loadPhoto: (p) => widget.controller.photo(items[i].id, p),
                onEdit: () => _edit(items[i]),
                onDelete: () => _delete(items[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ItemCard extends StatefulWidget {
  const _ItemCard({
    super.key,
    required this.memory,
    required this.photos,
    required this.conflictCopy,
    required this.loadPhoto,
    required this.onEdit,
    required this.onDelete,
  });

  final Memory memory;
  final List<WebPhoto> photos;
  final bool conflictCopy;
  final Future<Uint8List?> Function(String photoId) loadPhoto;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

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
                if (widget.conflictCopy) ...[Text('Copy', style: context.type.caption), const SizedBox(width: 8)],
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
                if (widget.photos.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [for (final p in widget.photos) _Photo(load: () => widget.loadPhoto(p.id))],
                    ),
                  ),
              ],
              const SizedBox(height: 14),
              Row(
                children: [
                  VButton(
                    label: 'Edit',
                    icon: G.pen,
                    kind: ButtonStyleKind.outline,
                    expand: false,
                    height: 40,
                    onPressed: widget.onEdit,
                  ),
                  const SizedBox(width: 8),
                  VButton(
                    label: 'Delete',
                    icon: G.trash,
                    kind: ButtonStyleKind.outline,
                    expand: false,
                    height: 40,
                    onPressed: widget.onDelete,
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One of an item's photos, fetched and opened in the browser.
class _Photo extends StatefulWidget {
  const _Photo({required this.load});

  final Future<Uint8List?> Function() load;

  @override
  State<_Photo> createState() => _PhotoState();
}

class _PhotoState extends State<_Photo> {
  late final Future<Uint8List?> _bytes = widget.load();

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 160,
    height: 160,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(Radii.m),
      child: FutureBuilder(
        future: _bytes,
        builder: (context, snap) => switch (snap) {
          AsyncSnapshot(connectionState: ConnectionState.done, data: final bytes?) => Image.memory(
            bytes,
            fit: BoxFit.cover,
            semanticLabel: 'Photo',
          ),
          AsyncSnapshot(connectionState: ConnectionState.done) => Center(
            child: Text('Couldn’t load this photo', style: context.type.caption, textAlign: TextAlign.center),
          ),
          _ => const Center(child: Spinner()),
        },
      ),
    ),
  );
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
