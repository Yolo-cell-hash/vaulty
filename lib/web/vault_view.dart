import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/memory.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart' hide Wordmark;
import '../widgets/glass.dart' show kHeroAlert, kHeroSoon, kMask;
import '../widgets/glyphs.dart';
import '../widgets/mascot.dart';
import '../widgets/pdf_tile.dart';
import 'page_files.dart';
import 'viewer_controller.dart';
import 'web_add.dart';
import 'web_editor.dart';
import 'web_look.dart';
import 'web_pdf.dart';

/// "4 Feb 2027".
String webDate(DateTime d) => DateFormat('d MMM y').format(d);

/// "In 12 days", "Today", "3 days ago".
String dueText(int days) => switch (days) {
  0 => 'Today',
  1 => 'Tomorrow',
  -1 => '1 day ago',
  < 0 => '${-days} days ago',
  _ => 'In $days days',
};

const _words = ['No', 'One', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven', 'Eight', 'Nine', 'Ten'];
String _count(int n, {bool lower = false}) {
  final w = n < _words.length ? _words[n] : '$n';
  return lower && n < _words.length ? w.toLowerCase() : w;
}

/// The page's one sentence about what's due.
String dueSummary(List<Memory> items) {
  if (items.isEmpty) return 'Your vault is empty. Add the first thing you want to keep.';
  final overdue = items.where((m) => (m.daysLeft ?? 0) < 0).length;
  final soon = items.where((m) => m.dueIn != null && m.dueIn! >= 0 && m.dueIn! <= 14).length;
  final overduePart = '${_count(overdue)} ${overdue == 1 ? 'thing is' : 'things are'} overdue';
  if (overdue > 0 && soon > 0) {
    return '$overduePart, and ${_count(soon, lower: true)} ${soon == 1 ? 'is' : 'are'} due in the next two weeks.';
  }
  if (overdue > 0) return '$overduePart. Nothing else is due in the next two weeks.';
  if (soon > 0) return '${_count(soon)} ${soon == 1 ? 'thing is' : 'things are'} due in the next two weeks.';
  return 'Nothing is due in the next two weeks.';
}

/// "In 12 days" for an item, or "12d to renew" for a passport or visa.
String itemDueText(Memory m) =>
    m.isRenewalAhead || m.needsRenewalNow ? m.countdownShort.replaceAll('!', '') : dueText(m.dueIn!);

/// Dated items soonest first, then the rest by title.
List<Memory> vaultOrder(Iterable<Memory> items) {
  final dated = items.where((m) => m.daysLeft != null).toList()..sort((a, b) => a.dueIn!.compareTo(b.dueIn!));
  final rest = items.where((m) => m.daysLeft == null).toList()
    ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  return [...dated, ...rest];
}

/// Whether [m] matches a search. Secret values aren't searched.
bool matchesSearch(Memory m, String query) {
  // As in the app, "wifi" finds "Wi-Fi" (#86).
  String plain(String s) => withoutHyphens(s.toLowerCase());
  final q = plain(query.trim());
  if (q.isEmpty) return true;
  bool has(String s) => plain(s).contains(q);
  if (has(m.title) || m.tags.any((t) => has(t.name))) return true;
  if (m.isSensitive) return false;
  return has(m.rawContent) || m.metadata.any((e) => has(e.key) || has(e.value));
}

/// The value a row shows: the first detail, else the first line of notes.
String? rowValue(Memory m) {
  final first = m.headline;
  if (first != null) return first.value;
  final line = m.rawContent.trim().split('\n').first.trim();
  return line.isEmpty ? null : line;
}

/// Plural names for the kinds list.
String kindName(MemoryCategory? k) => switch (k) {
  null => 'All',
  MemoryCategory.staticFact => 'Facts',
  MemoryCategory.expiryDoc => 'Documents',
  MemoryCategory.subscription => 'Subscriptions',
  MemoryCategory.measurement => 'Measurements',
  MemoryCategory.other => 'Other',
};

const _kindOrder = [
  null,
  MemoryCategory.expiryDoc,
  MemoryCategory.subscription,
  MemoryCategory.staticFact,
  MemoryCategory.measurement,
  MemoryCategory.other,
];

enum _Page { vault, radar }

class _Editing {
  const _Editing(this.memory, {this.isNew = false, this.photos = const []});
  final Memory memory;
  final bool isNew;
  final List<NewPhoto> photos;
}

/// The vault, used like on another device: kinds on the left, the items in
/// the middle, the picked item's details on the right.
class VaultView extends StatefulWidget {
  const VaultView({super.key, required this.state, required this.controller, this.pick});

  final ViewerOpen state;
  final ViewerController controller;

  /// Picks photos. Swapped out in tests.
  final PhotoPicker? pick;

  /// Below this the page is one column, for phones and narrow windows.
  static const wide = 1180.0;

  @override
  State<VaultView> createState() => _VaultViewState();
}

class _VaultViewState extends State<VaultView> {
  _Page _page = _Page.vault;
  MemoryCategory? _kind;
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'search');
  String? _selected;
  bool _hideAll = false;
  final _revealed = <String>{};
  _Editing? _editing;

  /// Keeps what was typed when the window changes between wide and narrow, and
  /// lets the rest of the page ask before leaving it.
  GlobalKey<WebEditorState> _editor = GlobalKey();
  bool _refreshing = false;
  late final Timer _tick;

  ViewerController get _ctrl => widget.controller;
  List<Memory> get _all => widget.state.items;
  String get _query => _search.text;

  @override
  void initState() {
    super.initState();
    // The session countdown.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => setState(() {}));
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _tick.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.slash) return false;
    if (!mounted || _editing != null || _page != _Page.vault || typingInAField()) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    _searchFocus.requestFocus();
    return true;
  }

  List<Memory> get _shown =>
      vaultOrder(_all.where((m) => (_kind == null || m.category == _kind) && matchesSearch(m, _query)));

  Memory? get _picked {
    final id = _selected;
    if (id == null) return null;
    return _shown.where((m) => m.id == id).firstOrNull;
  }

  bool _hidden(Memory m) => (m.isSensitive || _hideAll) && !_revealed.contains(m.id);

  void _reveal(Memory m, bool show) => setState(() => show ? _revealed.add(m.id) : _revealed.remove(m.id));

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    try {
      await _ctrl.refresh();
    } on ViewerActionFailed catch (e) {
      if (mounted) toaster(context)(e.message, icon: G.close);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  /// Leaves the editor, if it's open, asking first when something in it isn't
  /// saved. Then does [go].
  Future<void> _leave(VoidCallback go) async {
    final editor = _editor.currentState;
    if (editor != null && !await editor.confirmLeave()) return;
    if (!mounted) return;
    setState(() {
      _editing = null;
      go();
    });
  }

  Future<void> _signOut() async {
    final editor = _editor.currentState;
    if (editor != null && !await editor.confirmLeave()) return;
    await _ctrl.signOut();
  }

  void _startEditing(_Editing e) => setState(() {
    _editing = e;
    _editor = GlobalKey();
  });

  void _openVault({String? select}) => setState(() {
    _page = _Page.vault;
    if (select != null) {
      _kind = null;
      _search.clear();
      _selected = select;
    }
  });

  /// Files let go over the vault, or pasted: a new item with them on it.
  Future<void> _takeFiles(List<PageFile> files) async {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final (:photos, :refused) = await readPageFiles(files);
    if (!mounted) return;
    if (photos.isNotEmpty && (ModalRoute.of(context)?.isCurrent ?? true)) return _add(photos, refused);
    if (refused != null) toaster(context)(refused, icon: G.close);
  }

  Future<void> _add([List<NewPhoto> photos = const [], String? refused]) async {
    final result = await showSayIt(
      context,
      controller: _ctrl,
      pick: widget.pick,
      known: _knownTags,
      photos: photos,
      refused: refused,
    );
    if (!mounted || result == null) return;
    if (result.saved != null) {
      setState(() {
        _page = _Page.vault;
        _selected = result.saved;
      });
      toaster(context)('Added to your vault');
    } else if (result.draft != null) {
      _startEditing(_Editing(result.draft!, isNew: true, photos: result.photos));
    }
  }

  List<Tag> get _knownTags {
    final out = <Tag>[];
    for (final m in _all) {
      for (final t in m.tags) {
        if (!out.any((o) => o.sameAs(t))) out.add(t);
      }
    }
    return out;
  }

  void _edit(Memory m) => _startEditing(_Editing(m));

  void _editorDone(bool saved, String id) {
    final wasNew = _editing?.isNew ?? false;
    setState(() {
      _editing = null;
      if (saved) _selected = id;
    });
    if (saved) toaster(context)(wasNew ? 'Added to your vault' : 'Saved');
  }

  Future<void> _delete(Memory memory) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete “${memory.title}”?',
      message: 'It goes from your vault on every device, and its photos and PDFs with it.',
      confirm: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await _ctrl.delete(memory.id);
      if (!mounted) return;
      setState(() {
        if (_selected == memory.id) _selected = null;
        if (_editing?.memory.id == memory.id) _editing = null;
      });
      toaster(context)('Deleted');
    } on ViewerActionFailed catch (e) {
      if (mounted) toaster(context)(e.message, icon: G.close);
    }
  }

  Future<void> _renew(Memory memory) async {
    final date = await showRenewDialog(context, memory);
    if (date == null || !mounted) return;
    try {
      await _ctrl.save(memory.copyWith(expiryDate: date), baseVersion: _ctrl.versionOf(memory.id));
      if (mounted) toaster(context)('Renewed until ${webDate(date)}');
    } on ViewerActionFailed catch (e) {
      if (mounted) toaster(context)(e.message, icon: G.close);
    }
  }

  Future<void> _archive(Memory memory) async {
    try {
      await _ctrl.save(memory.copyWith(isArchived: true), baseVersion: _ctrl.versionOf(memory.id));
    } on ViewerActionFailed catch (e) {
      if (mounted) toaster(context)(e.message, icon: G.close);
      return;
    }
    if (!mounted) return;
    toaster(context)(
      'Archived',
      icon: G.archive,
      action: ToastAction('Undo', () async {
        try {
          await _ctrl.save(memory.copyWith(isArchived: false), baseVersion: _ctrl.versionOf(memory.id));
        } on ViewerActionFailed catch (e) {
          if (mounted) toaster(context)(e.message, icon: G.close);
        }
      }),
    );
  }

  int get _minutesLeft => (widget.state.expires.difference(DateTime.now()).inSeconds / 60).ceil().clamp(0, 999);

  // -------------------------------------------------------------- layout --

  @override
  Widget build(BuildContext context) {
    return TakesFiles(
      onFiles: _takeFiles,
      label: 'Drop to add to your vault',
      child: LayoutBuilder(
        builder: (context, box) => box.maxWidth >= VaultView.wide ? _wide(context) : _narrow(context, box.maxWidth),
      ),
    );
  }

  Widget _wide(BuildContext context) {
    final editing = _editing;
    final showPanel = editing == null && _page == _Page.vault;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: 236, child: _sidebar(context)),
            const SizedBox(width: 16),
            Expanded(
              child: editing != null
                  ? _editorFor(editing)
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 32),
                      child: _page == _Page.vault ? _vault(context, narrow: false) : _radar(context, narrow: false),
                    ),
            ),
            if (showPanel) ...[
              const SizedBox(width: 16),
              SizedBox(
                width: 400,
                child: Container(
                  decoration: webGlass(context),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(28),
                    child: SingleChildScrollView(padding: const EdgeInsets.all(20), child: _panel(context, _picked)),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _editorFor(_Editing e) => WebEditor(
    key: _editor,
    controller: _ctrl,
    memory: e.memory,
    isNew: e.isNew,
    initialPhotos: e.photos,
    pick: widget.pick,
    onDone: (saved) => _editorDone(saved, e.memory.id),
    onDelete: e.isNew ? null : () => _delete(e.memory),
  );

  Widget _narrow(BuildContext context, double width) {
    final c = context.vc;
    final side = width < 640 ? 16.0 : 24.0;
    final editing = _editing;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(side, 14, side, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Wordmark(size: 26),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '$_minutesLeft min left',
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: webText(context, 13.5, weight: FontWeight.w600, color: c.inkSoft),
                  ),
                ),
                const SizedBox(width: 10),
                WebButton(label: 'Sign out', kind: WebButtonKind.glass, height: 40, flat: true, onPressed: _signOut),
              ],
            ),
            const SizedBox(height: 16),
            if (editing != null)
              _editorFor(editing)
            else ...[
              _segments(context),
              const SizedBox(height: 18),
              if (_page == _Page.vault) _vault(context, narrow: true) else _radar(context, narrow: true),
            ],
          ],
        ),
      ),
    );
  }

  Widget _segments(BuildContext context) {
    final overdue = _all.where((m) => (m.daysLeft ?? 0) < 0).length;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: webGlass(context, radius: 999, shadow: false),
      child: Row(
        children: [
          for (final (page, glyph, label) in [(_Page.vault, G.vault, 'Vault'), (_Page.radar, G.radar, 'Radar')])
            Expanded(
              child: _NavPill(
                glyph: glyph,
                label: label,
                selected: _page == page,
                badge: page == _Page.radar && overdue > 0 ? '$overdue' : null,
                center: true,
                onTap: () => setState(() => _page = page),
              ),
            ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------- sidebar --

  Widget _sidebar(BuildContext context) {
    final c = context.vc;
    final overdue = _all.where((m) => (m.daysLeft ?? 0) < 0).length;
    final left = _minutesLeft;
    return Container(
      decoration: webGlass(context),
      padding: const EdgeInsets.fromLTRB(14, 22, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(padding: EdgeInsets.only(left: 10), child: Wordmark(size: 27)),
          const SizedBox(height: 26),
          _NavPill(
            glyph: G.vault,
            label: 'Vault',
            selected: _page == _Page.vault && _editing == null,
            onTap: () => _leave(() => _page = _Page.vault),
          ),
          const SizedBox(height: 4),
          _NavPill(
            glyph: G.radar,
            label: 'Radar',
            selected: _page == _Page.radar && _editing == null,
            badge: overdue > 0 ? '$overdue' : null,
            onTap: () => _leave(() => _page = _Page.radar),
          ),
          const SizedBox(height: 26),
          Padding(
            padding: const EdgeInsets.only(left: 12, bottom: 8),
            child: Text('KINDS', style: webEyebrow(context)),
          ),
          Expanded(
            child: ListView(
              children: [
                for (final k in _kindOrder)
                  _KindRow(
                    kind: k,
                    count: k == null ? _all.length : _all.where((m) => m.category == k).length,
                    selected: _page == _Page.vault && _editing == null && _kind == k,
                    onTap: () => _leave(() {
                      _page = _Page.vault;
                      _kind = k;
                    }),
                  ),
              ],
            ),
          ),
          Container(
            decoration: webWell(context),
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    VIcon(G.lock, size: 16, color: c.inkSoft),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text('Open for $left min', style: webText(context, 14, weight: FontWeight.w600)),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: (left / 60).clamp(0, 1).toDouble(),
                    minHeight: 5,
                    backgroundColor: context.web.line,
                    color: c.brand,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Nothing is saved on this computer.',
                  style: webText(context, 12.5, color: c.inkSoft, height: 1.35),
                ),
                const SizedBox(height: 12),
                WebButton(
                  label: 'Sign out',
                  kind: WebButtonKind.glass,
                  height: 44,
                  flat: true,
                  expand: true,
                  onPressed: _signOut,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // --------------------------------------------------------------- vault --

  Widget _vault(BuildContext context, {required bool narrow}) {
    final c = context.vc;
    final shown = _shown;
    final filtered = _kind != null || _query.trim().isNotEmpty;
    final dated = vaultOrder(_all.where((m) => m.daysLeft != null)).take(3).toList();
    final unreadable = widget.state.unreadable;

    final search = TextField(
      controller: _search,
      focusNode: _searchFocus,
      onChanged: (_) => setState(() {}),
      style: webText(context, 15.5),
      decoration: webField(context, hint: 'Search titles, values and people', radius: 999).copyWith(
        fillColor: context.web.glassTop,
        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 16),
        prefixIcon: Padding(
          padding: const EdgeInsets.only(left: 18, right: 10),
          child: VIcon(G.search, size: 19, color: c.inkSoft),
        ),
        prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
        suffixIcon: narrow ? null : const Padding(padding: EdgeInsets.only(right: 16), child: Kbd('/')),
        suffixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
      ),
    );
    final hide = WebButton(
      label: _hideAll ? 'Show values' : 'Hide values',
      icon: _hideAll ? G.eye : G.eyeOff,
      kind: WebButtonKind.glass,
      height: 52,
      onPressed: () => setState(() {
        _hideAll = !_hideAll;
        _revealed.clear();
      }),
    );
    final add = WebButton(label: 'Add', icon: G.plus, kind: WebButtonKind.brand, height: 52, onPressed: _add);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (narrow) ...[
          search,
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(child: hide),
              const SizedBox(width: 10),
              Expanded(child: add),
            ],
          ),
          const SizedBox(height: 14),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final k in _kindOrder)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _Chip(
                      label: kindName(k),
                      glyph: k?.glyph,
                      color: k?.color(c),
                      selected: _kind == k,
                      onTap: () => setState(() => _kind = k),
                    ),
                  ),
              ],
            ),
          ),
        ] else
          Row(
            children: [
              Expanded(child: search),
              const SizedBox(width: 12),
              hide,
              const SizedBox(width: 12),
              add,
            ],
          ),
        SizedBox(height: narrow ? 22 : 30),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: filtered
                  ? Text(
                      _query.trim().isEmpty ? kindName(_kind) : 'Results',
                      style: webHeading(context, narrow ? 32 : 40),
                    )
                  : accentTitle(context, 'Your vault', webHeading(context, narrow ? 32 : 40)),
            ),
            WebButton(
              label: 'Refresh',
              icon: G.repeat,
              kind: WebButtonKind.ghost,
              height: 40,
              busy: _refreshing,
              onPressed: _refreshing ? null : _refresh,
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (filtered)
          Row(
            children: [
              Text(
                '${shown.length} ${shown.length == 1 ? 'item' : 'items'}',
                style: webText(context, 15.5, color: c.inkSoft),
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: () => setState(() {
                  _kind = null;
                  _search.clear();
                }),
                child: Text(
                  'Show everything',
                  style: webText(context, 15, weight: FontWeight.w600, color: c.brand),
                ),
              ),
            ],
          )
        else
          Text(dueSummary(_all), style: webText(context, 16.5, color: c.inkSoft, height: 1.45)),
        if (unreadable > 0) ...[
          const SizedBox(height: 8),
          Text(
            '$unreadable ${unreadable == 1 ? 'item couldn’t' : 'items couldn’t'} be opened here. '
            'Update Vaulty on your phone, then scan a new code.',
            style: webText(context, 14, color: c.inkSoft),
          ),
        ],
        if (!filtered && dated.isNotEmpty) ...[
          const SizedBox(height: 22),
          Text('COMING UP', style: webEyebrow(context)),
          const SizedBox(height: 10),
          _comingUp(context, dated, narrow: narrow),
        ],
        const SizedBox(height: 22),
        _table(context, shown, narrow: narrow),
      ],
    );
  }

  Widget _comingUp(BuildContext context, List<Memory> dated, {required bool narrow}) {
    final tiles = [for (final m in dated) _ComingTile(memory: m, onTap: () => setState(() => _selected = m.id))];
    if (narrow) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final t in tiles) Padding(padding: const EdgeInsets.only(bottom: 10), child: t)],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < 3; i++) ...[
          if (i > 0) const SizedBox(width: 14),
          Expanded(child: i < tiles.length ? tiles[i] : const SizedBox()),
        ],
      ],
    );
  }

  Widget _table(BuildContext context, List<Memory> shown, {required bool narrow}) {
    final c = context.vc;
    if (shown.isEmpty) {
      final q = _query.trim();
      return Container(
        decoration: webGlass(context, radius: 24),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
        child: Column(
          children: [
            const Mascot(size: 96, mood: MascotMood.wow, animate: false),
            const SizedBox(height: 14),
            Text(
              _all.isEmpty
                  ? 'Nothing here yet'
                  : q.isEmpty
                  ? 'No ${kindName(_kind).toLowerCase()} yet'
                  : 'Nothing matches “$q”',
              textAlign: TextAlign.center,
              style: webHeading(context, 24),
            ),
            if (q.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Secret values aren’t searched, so try the item’s name.',
                textAlign: TextAlign.center,
                style: webText(context, 15, color: c.inkSoft),
              ),
            ],
            const SizedBox(height: 18),
            WebButton(label: 'Add it to your vault', icon: G.plus, kind: WebButtonKind.ink, onPressed: _add),
          ],
        ),
      );
    }
    return Container(
      decoration: webGlass(context, radius: 24),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!narrow)
            Container(
              height: 34,
              color: context.web.sheet.withValues(alpha: .5),
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Expanded(flex: 5, child: Text('ITEM', style: webEyebrow(context))),
                  Expanded(flex: 4, child: Text('VALUE', style: webEyebrow(context))),
                  SizedBox(
                    width: 120,
                    child: Text('DUE', style: webEyebrow(context), textAlign: TextAlign.right),
                  ),
                ],
              ),
            ),
          for (var i = 0; i < shown.length; i++) ...[
            if (i > 0 || !narrow) Divider(height: 1, thickness: 1, color: context.web.line),
            _row(context, shown[i], narrow: narrow),
          ],
        ],
      ),
    );
  }

  Widget _row(BuildContext context, Memory m, {required bool narrow}) {
    final c = context.vc;
    final selected = _selected == m.id;
    final value = rowValue(m);
    final hidden = _hidden(m);
    final due = m.dueIn == null
        ? null
        : WebTag(itemDueText(m), fg: m.urgency!.color(c), bg: m.urgency!.soft(c).withValues(alpha: .8));

    Widget valueCell() {
      if (value == null) return Text('Not set', style: webText(context, 14.5, color: c.inkFaint));
      return Row(
        children: [
          Flexible(
            child: Text(
              hidden ? kMask : value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.mono(14, hidden ? c.inkFaint : c.ink),
            ),
          ),
          const SizedBox(width: 4),
          if (hidden)
            WebIconButton(G.eye, label: 'Show ${m.title}', size: 36, iconSize: 17, onTap: () => _reveal(m, true))
          else
            _CopyButton(value: value, label: 'Copy ${m.title}', size: 36),
        ],
      );
    }

    final title = Row(
      children: [
        VIcon(m.isOccasion ? G.cake : m.category.glyph, size: 19, color: m.category.color(c)),
        const SizedBox(width: 11),
        Flexible(
          child: Text(
            m.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: webText(context, 15.5, weight: FontWeight.w600),
          ),
        ),
        if (m.isSensitive) ...[const SizedBox(width: 6), VIcon(G.lock, size: 14, color: c.inkFaint)],
      ],
    );

    final row = Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () => setState(() => _selected = selected && narrow ? null : m.id),
        hoverColor: context.web.hover,
        child: Container(
          color: selected ? context.web.lens : null,
          padding: EdgeInsets.symmetric(horizontal: narrow ? 16 : 20, vertical: narrow ? 10 : 0),
          constraints: const BoxConstraints(minHeight: 52),
          child: narrow
              ? Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          title,
                          if (value != null) Padding(padding: const EdgeInsets.only(left: 30), child: valueCell()),
                        ],
                      ),
                    ),
                    if (due != null) ...[const SizedBox(width: 8), due],
                  ],
                )
              : Row(
                  children: [
                    Expanded(flex: 5, child: title),
                    Expanded(flex: 4, child: valueCell()),
                    SizedBox(
                      width: 120,
                      child: Align(alignment: Alignment.centerRight, child: due ?? const SizedBox()),
                    ),
                  ],
                ),
        ),
      ),
    );
    if (!narrow || !selected) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Container(
          color: context.web.lens.withValues(alpha: .5),
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 18),
          child: _panel(context, m),
        ),
      ],
    );
  }

  // --------------------------------------------------------------- panel --

  Widget _panel(BuildContext context, Memory? m) {
    final c = context.vc;
    if (m == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 60, horizontal: 12),
        child: Column(
          children: [
            const Mascot(size: 120, mood: MascotMood.happy, animate: false),
            const SizedBox(height: 18),
            Text(
              'Pick an item to see its details here.',
              textAlign: TextAlign.center,
              style: webText(context, 16, color: c.inkSoft, height: 1.4),
            ),
          ],
        ),
      );
    }
    return _Details(
      key: ValueKey('details-${m.id}'),
      memory: m,
      hidden: _hidden(m),
      canHide: m.isSensitive || _hideAll,
      conflict: _ctrl.isConflictCopy(m.id),
      photos: widget.state.photos[m.id] ?? const [],
      controller: _ctrl,
      onShow: () => _reveal(m, true),
      onHide: () => _reveal(m, false),
      onEdit: () => _edit(m),
      onDelete: () => _delete(m),
      onRenew: () => _renew(m),
    );
  }

  // --------------------------------------------------------------- radar --

  Widget _radar(BuildContext context, {required bool narrow}) {
    final c = context.vc;
    final dated = vaultOrder(_all.where((m) => m.daysLeft != null));
    final groups = <(String, List<Memory>)>[
      ('Overdue', dated.where((m) => m.dueIn! < 0).toList()),
      ('Next 2 weeks', dated.where((m) => m.dueIn! >= 0 && m.dueIn! <= 14).toList()),
      ('Renew now', dated.where((m) => m.needsRenewalNow).toList()),
      ('Next 2 months', dated.where((m) => m.dueIn! > 14 && m.dueIn! <= 60).toList()),
      ('Later', dated.where((m) => m.dueIn! > 60 && !m.needsRenewalNow).toList()),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        accentTitle(context, 'Radar', webHeading(context, narrow ? 32 : 40)),
        const SizedBox(height: 8),
        Text('Everything with a date, most urgent first.', style: webText(context, 16.5, color: c.inkSoft)),
        const SizedBox(height: 22),
        _YearStrip(items: dated),
        if (dated.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 30),
            child: Text(
              'Nothing in your vault has a date yet. Add one to an item and it shows up here.',
              style: webText(context, 16, color: c.inkSoft),
            ),
          ),
        for (final (label, list) in groups)
          if (list.isNotEmpty) ...[
            const SizedBox(height: 26),
            Row(
              children: [
                Text(label.toUpperCase(), style: webEyebrow(context)),
                const SizedBox(width: 8),
                Text('${list.length}', style: webEyebrow(context)),
              ],
            ),
            const SizedBox(height: 10),
            _RadarGrid(
              narrow: narrow,
              children: [
                for (final m in list)
                  _RadarCard(
                    memory: m,
                    onOpen: () => _openVault(select: m.id),
                    onRenew: m.canRenew ? () => _renew(m) : null,
                    onArchive: () => _archive(m),
                  ),
              ],
            ),
          ],
      ],
    );
  }
}

// ---------------------------------------------------------------- pieces --

class _NavPill extends StatelessWidget {
  const _NavPill({
    required this.glyph,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
    this.center = false,
  });

  final G glyph;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;
  final bool center;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return Semantics(
      button: true,
      selected: selected,
      child: Container(
        height: 44,
        decoration: selected ? webLens(context) : null,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            customBorder: const StadiumBorder(),
            hoverColor: context.web.hover,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisAlignment: center ? MainAxisAlignment.center : MainAxisAlignment.start,
                children: [
                  VIcon(glyph, size: 19, color: selected ? c.brand : c.inkSoft),
                  const SizedBox(width: 10),
                  Text(
                    label,
                    style: webText(
                      context,
                      15,
                      weight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: selected ? c.ink : c.inkSoft,
                    ),
                  ),
                  if (!center) const Spacer() else const SizedBox(width: 8),
                  if (badge != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: c.dangerSoft, borderRadius: BorderRadius.circular(99)),
                      child: Text(
                        badge!,
                        semanticsLabel: '$badge overdue',
                        style: webText(context, 12.5, weight: FontWeight.w700, color: c.danger),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _KindRow extends StatelessWidget {
  const _KindRow({required this.kind, required this.count, required this.selected, required this.onTap});

  final MemoryCategory? kind;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final k = kind;
    return Semantics(
      button: true,
      selected: selected,
      child: Container(
        height: 40,
        margin: const EdgeInsets.only(bottom: 2),
        decoration: selected ? webLens(context, radius: 14) : null,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            hoverColor: context.web.hover,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  if (k == null)
                    VIcon(G.vault, size: 17, color: c.inkSoft)
                  else
                    VIcon(k.glyph, size: 17, color: k.color(c)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      kindName(k),
                      style: webText(context, 14.5, weight: selected ? FontWeight.w700 : FontWeight.w500),
                    ),
                  ),
                  Text('$count', style: context.type.mono(13, c.inkFaint)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.selected, required this.onTap, this.glyph, this.color});

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final G? glyph;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return Semantics(
      button: true,
      selected: selected,
      child: Container(
        height: 40,
        decoration: selected
            ? BoxDecoration(color: c.ink, borderRadius: BorderRadius.circular(99))
            : webGlass(context, radius: 99, shadow: false),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (glyph != null) ...[
                    VIcon(glyph!, size: 16, color: selected ? c.onInk : color),
                    const SizedBox(width: 7),
                  ],
                  Text(
                    label,
                    style: webText(context, 14, weight: FontWeight.w600, color: selected ? c.onInk : c.ink),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ComingTile extends StatelessWidget {
  const _ComingTile({required this.memory, required this.onTap});

  final Memory memory;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final m = memory;
    final days = m.dueIn!;
    final color = days < 0 ? c.danger : m.urgency!.color(c);
    return Container(
      decoration: webGlass(context, radius: 22),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      // The days to the expiry would still look like plenty.
                      if (m.needsRenewalNow)
                        SizedBox(
                          height: 38 * .95,
                          child: Text(m.countdownText, style: webNumber(context, 30, color: color)),
                        )
                      else ...[
                        Text('${days.abs()}', style: webNumber(context, 38, color: color)),
                        const SizedBox(width: 6),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            days < 0 || m.isRenewalAhead ? m.countdownUnit : (days == 1 ? 'day' : 'days'),
                            style: webText(context, 13, weight: FontWeight.w600, color: color),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  m.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: webText(context, 15, weight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  m.dateCaption(webDate),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: webText(context, 13, color: c.inkSoft),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Copies [value]; shows a check for a moment after.
class _CopyButton extends StatefulWidget {
  const _CopyButton({required this.value, required this.label, this.size = 40, this.text});

  final String value;
  final String label;
  final double size;

  /// A text button instead of an icon.
  final String? text;

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _done = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.value));
    if (!mounted) return;
    setState(() => _done = true);
    _reset?.cancel();
    _reset = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _done = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    if (text != null) {
      return WebButton(
        label: _done ? 'Copied' : text,
        icon: _done ? G.check : G.copy,
        kind: WebButtonKind.glass,
        flat: true,
        height: 40,
        onPressed: _copy,
      );
    }
    return WebIconButton(
      _done ? G.check : G.copy,
      label: _done ? 'Copied' : widget.label,
      size: widget.size,
      iconSize: 17,
      color: _done ? context.vc.ok : null,
      onTap: _copy,
    );
  }
}

/// The picked item: its countdown, details, photos and what you can do.
class _Details extends StatelessWidget {
  const _Details({
    super.key,
    required this.memory,
    required this.hidden,
    required this.canHide,
    required this.conflict,
    required this.photos,
    required this.controller,
    required this.onShow,
    required this.onHide,
    required this.onEdit,
    required this.onDelete,
    required this.onRenew,
  });

  final Memory memory;
  final bool hidden;
  final bool canHide;
  final bool conflict;
  final List<WebPhoto> photos;
  final ViewerController controller;
  final VoidCallback onShow;
  final VoidCallback onHide;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onRenew;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final m = memory;
    final days = m.dueIn;
    final rows = <(String, String, bool)>[
      for (final e in m.details) (e.key.trim().isEmpty ? 'Detail' : e.key, e.value, true),
      if (m.rawContent.trim().isNotEmpty) ('Notes', m.rawContent.trim(), false),
    ];
    final offsets = m.reminderOffsets ?? (m.isRecurring ? m.recurrence.reminderOffsets : null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: webHero(context, radius: 24),
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  VIcon(m.isOccasion ? G.cake : m.category.glyph, size: 16, color: kOnHeroSoft),
                  const SizedBox(width: 7),
                  Text(
                    m.kindLabel,
                    style: webText(context, 13, weight: FontWeight.w600, color: kOnHeroSoft),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(m.title, style: webHeading(context, 30, color: kOnHero)),
              if (days != null) ...[
                const SizedBox(height: 18),
                // Years away is four digits: it all shrinks to fit the panel.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.bottomLeft,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('${days.abs()}', style: webNumber(context, 92, color: days < 0 ? kHeroAlert : kAcid)),
                      const SizedBox(width: 10),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          m.countdownUnit,
                          style: webText(context, 16, weight: FontWeight.w600, color: kOnHero),
                        ),
                      ),
                    ],
                  ),
                ),
                Text(m.dateCaptions(webDate).join('  ·  '), style: webText(context, 14.5, color: kOnHeroSoft)),
                if (m.renewalNote case final note?) ...[
                  const SizedBox(height: 4),
                  Text(note, style: webText(context, 13.5, color: kOnHeroSoft, height: 1.4)),
                ],
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            if (m.canRenew) ...[
              Expanded(
                flex: 3,
                child: WebButton(label: 'Renewed it', icon: G.repeat, height: 46, onPressed: onRenew),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              flex: 2,
              child: WebButton(
                label: 'Edit',
                icon: G.pen,
                kind: WebButtonKind.glass,
                flat: true,
                height: 46,
                onPressed: onEdit,
              ),
            ),
            const SizedBox(width: 8),
            WebIconButton(G.trash, label: 'Delete this item', glass: true, size: 46, onTap: onDelete),
          ],
        ),
        if (conflict) ...[
          const SizedBox(height: 12),
          WebTag('Changed on two devices at once. Check it’s right.', fg: c.warn, bg: c.warnSoft, icon: G.warning),
        ],
        if (rows.isNotEmpty) ...[
          const SizedBox(height: 18),
          Container(
            decoration: webWell(context),
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < rows.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: context.web.line),
                  _DetailRow(
                    label: rows[i].$1,
                    value: rows[i].$2,
                    mono: rows[i].$3,
                    hidden: hidden,
                    canHide: canHide,
                    onShow: onShow,
                    onHide: onHide,
                  ),
                ],
              ],
            ),
          ),
        ],
        if (photos.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(switch ((photos.any((p) => !p.isPdf), photos.where((p) => p.isPdf).length)) {
            (true, 0) => 'PHOTOS',
            (true, _) => 'PHOTOS & PDFS',
            (false, 1) => 'PDF',
            _ => 'PDFS',
          }, style: webEyebrow(context)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in photos)
                if (hidden)
                  _HiddenFile(isPdf: p.isPdf, onShow: onShow)
                else if (p.isPdf)
                  SizedBox(
                    height: 96,
                    child: PdfTile(
                      name: p.name,
                      width: 132,
                      onTap: () => showWebPdf(context, name: p.name, load: () => controller.photo(m.id, p.id)),
                    ),
                  )
                else
                  _PhotoThumb(controller: controller, itemId: m.id, photo: p),
            ],
          ),
        ],
        if (m.hasExpiry && m.remind) ...[
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VIcon(G.bell, size: 17, color: c.inkSoft),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  offsets == null && m.earlyOffsets.isNotEmpty
                      ? 'Your phone reminds you ${_offsetsText(m.earlyOffsets)}, and closer to the date.'
                      : offsets == null || offsets.isEmpty
                      ? 'Your phone reminds you ahead of the date, as set in its reminder settings.'
                      : 'Your phone reminds you ${_offsetsText(offsets)}.',
                  style: webText(context, 14, color: c.inkSoft, height: 1.4),
                ),
              ),
            ],
          ),
        ],
        if (m.tags.isNotEmpty) ...[
          const SizedBox(height: 16),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final t in m.tags)
                WebTag(
                  t.label,
                  icon: t.isPerson ? G.person : null,
                  fg: t.color(c),
                  bg: t.color(c).withValues(alpha: .12),
                ),
            ],
          ),
        ],
      ],
    );
  }

  static String _offsetsText(List<int> offsets) {
    final sorted = offsets.toSet().toList()..sort((a, b) => b.compareTo(a));
    final parts = [for (final d in sorted) offsetLabel(d).toLowerCase()];
    if (parts.length == 1) return parts.single;
    return '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    required this.mono,
    required this.hidden,
    required this.canHide,
    required this.onShow,
    required this.onHide,
  });

  final String label;
  final String value;
  final bool mono;
  final bool hidden;
  final bool canHide;
  final VoidCallback onShow;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: webText(context, 13, weight: FontWeight.w600, color: c.inkSoft),
          ),
          const SizedBox(height: 4),
          if (hidden)
            Row(
              children: [
                Expanded(child: Text(kMask, style: context.type.mono(16, c.inkFaint))),
                WebButton(
                  label: 'Show',
                  icon: G.eye,
                  kind: WebButtonKind.glass,
                  flat: true,
                  height: 36,
                  onPressed: onShow,
                ),
              ],
            )
          else ...[
            SelectableText(value, style: mono ? context.type.mono(16, c.ink) : webText(context, 15.5, height: 1.45)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _CopyButton(value: value, label: 'Copy ${label.toLowerCase()}', text: 'Copy ${label.toLowerCase()}'),
                if (canHide)
                  WebButton(
                    label: 'Hide again',
                    icon: G.eyeOff,
                    kind: WebButtonKind.ghost,
                    height: 40,
                    onPressed: onHide,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// A photo or PDF of an item whose details are hidden: nothing of the file,
/// not even a PDF's name, is drawn, read out or downloaded.
class _HiddenFile extends StatelessWidget {
  const _HiddenFile({required this.isPdf, required this.onShow});

  final bool isPdf;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final shape = BorderRadius.circular(isPdf ? Radii.m : 14);
    return Semantics(
      button: true,
      label: isPdf ? 'Hidden PDF. Show' : 'Hidden photo. Show',
      child: Material(
        color: c.sunken,
        borderRadius: shape,
        child: InkWell(
          onTap: onShow,
          borderRadius: shape,
          child: SizedBox(
            width: isPdf ? 132 : 104,
            height: isPdf ? 96 : 76,
            child: Center(child: VIcon(G.eyeOff, size: 22, color: c.inkFaint)),
          ),
        ),
      ),
    );
  }
}

class _PhotoThumb extends StatefulWidget {
  const _PhotoThumb({required this.controller, required this.itemId, required this.photo});

  final ViewerController controller;
  final String itemId;
  final WebPhoto photo;

  @override
  State<_PhotoThumb> createState() => _PhotoThumbState();
}

class _PhotoThumbState extends State<_PhotoThumb> {
  late final Future<Uint8List?> _bytes = widget.controller.photo(widget.itemId, widget.photo.id);

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    return FutureBuilder<Uint8List?>(
      future: _bytes,
      builder: (context, snap) {
        final bytes = snap.data;
        final Widget inner;
        if (snap.connectionState != ConnectionState.done) {
          inner = const Center(child: Spinner());
        } else if (bytes == null) {
          inner = Center(
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Text(
                'Couldn’t load this photo',
                textAlign: TextAlign.center,
                style: webText(context, 11.5, color: c.inkSoft),
              ),
            ),
          );
        } else {
          inner = Image.memory(bytes, fit: BoxFit.cover);
        }
        return Semantics(
          button: bytes != null,
          label: 'Photo',
          child: GestureDetector(
            onTap: bytes == null ? null : () => _open(context, bytes),
            child: Container(
              width: 104,
              height: 76,
              decoration: BoxDecoration(color: c.sunken, borderRadius: BorderRadius.circular(14)),
              clipBehavior: Clip.antiAlias,
              child: inner,
            ),
          ),
        );
      },
    );
  }

  void _open(BuildContext context, Uint8List bytes) => showDialog<void>(
    context: context,
    barrierColor: context.web.scrim,
    builder: (context) => Dialog(
      backgroundColor: Colors.transparent,
      child: Stack(
        children: [
          ClipRRect(borderRadius: BorderRadius.circular(20), child: Image.memory(bytes)),
          Positioned(
            top: 8,
            right: 8,
            child: WebIconButton(G.close, label: 'Close', glass: true, onTap: () => Navigator.of(context).pop()),
          ),
        ],
      ),
    ),
  );
}

/// Radar cards: two or three to a row when there's room.
class _RadarGrid extends StatelessWidget {
  const _RadarGrid({required this.children, required this.narrow});
  final List<Widget> children;
  final bool narrow;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final cols = narrow ? 1 : (box.maxWidth >= 900 ? 3 : 2);
      const gap = 14.0;
      final w = (box.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final ch in children) SizedBox(width: w, child: ch)],
      );
    },
  );
}

class _RadarCard extends StatelessWidget {
  const _RadarCard({required this.memory, required this.onOpen, required this.onArchive, this.onRenew});

  final Memory memory;
  final VoidCallback onOpen;
  final VoidCallback onArchive;
  final VoidCallback? onRenew;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final m = memory;
    final days = m.dueIn!;
    final color = m.urgency!.color(c);
    return Container(
      decoration: webGlass(context, radius: 22),
      padding: const EdgeInsets.fromLTRB(18, 16, 12, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VIcon(m.isOccasion ? G.cake : m.category.glyph, size: 18, color: m.category.color(c)),
              const SizedBox(width: 9),
              Expanded(
                child: InkWell(
                  onTap: onOpen,
                  borderRadius: BorderRadius.circular(6),
                  child: Text(
                    m.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: webText(context, 15.5, weight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 27),
            child: Text(m.dateCaptions(webDate).join('  ·  '), style: webText(context, 13, color: c.inkSoft)),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.bottomLeft,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('${days.abs()}', style: webNumber(context, 36, color: color)),
                      const SizedBox(width: 6),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text(
                          days < 0 || m.isRenewalAhead ? m.countdownUnit : (days == 1 ? 'day' : 'days'),
                          style: webText(context, 13, weight: FontWeight.w600, color: color),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (onRenew != null)
                WebButton(
                  label: 'Renewed',
                  icon: G.repeat,
                  kind: WebButtonKind.glass,
                  flat: true,
                  height: 38,
                  onPressed: onRenew,
                ),
              WebIconButton(G.archive, label: 'Archive ${m.title}', size: 40, iconSize: 18, onTap: onArchive),
            ],
          ),
        ],
      ),
    );
  }
}

/// The next 12 months as columns of dots, on the dark hero card.
class _YearStrip extends StatelessWidget {
  const _YearStrip({required this.items});
  final List<Memory> items;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final months = [for (var i = 0; i < 12; i++) DateTime(now.year, now.month + i)];
    List<(Memory, DateTime)> inMonth(DateTime month) => [
      for (final m in items)
        for (final d in m.isRecurring ? m.upcomingDates(m.recurrence == Recurrence.weekly ? 53 : 13) : [?m.dueDate])
          if (d.year == month.year && d.month == month.month) (m, d),
    ];
    return Container(
      decoration: webHero(context, radius: 26),
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 16,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'The next 12 months',
                style: webText(context, 16, weight: FontWeight.w700, color: kOnHero),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _Dot(color: kOnHero, hollow: true),
                  const SizedBox(width: 6),
                  Text('Repeats, like Netflix', style: webText(context, 12.5, color: kOnHeroSoft)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: LayoutBuilder(
              builder: (context, _) => Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < months.length; i++)
                    Container(
                      width: 62,
                      margin: const EdgeInsets.only(right: 4),
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: i == 0
                          ? BoxDecoration(
                              color: Colors.white.withValues(alpha: .13),
                              borderRadius: BorderRadius.circular(14),
                            )
                          : null,
                      child: Column(
                        children: [
                          Text(
                            DateFormat('MMM').format(months[i]),
                            style: webText(context, 12.5, weight: FontWeight.w700, color: i == 0 ? kAcid : kOnHeroSoft),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            height: 46,
                            child: Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 4,
                              runSpacing: 4,
                              children: [
                                for (final (m, d) in inMonth(months[i]).take(12))
                                  Tooltip(
                                    message: m.isRenewalAhead
                                        ? '${m.title}, renew by ${webDate(d)}'
                                        : '${m.title}, ${webDate(d)}',
                                    child: _Dot(
                                      hollow: m.isRecurring,
                                      color: switch (m.isRecurring
                                          ? urgencyFor(daysBetween(now, d), recurring: true)
                                          : m.urgency!) {
                                        Urgency.expired || Urgency.urgent => kHeroAlert,
                                        Urgency.soon => kHeroSoon,
                                        Urgency.chill => kOnHero.withValues(alpha: .92),
                                      },
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color, this.hollow = false});
  final Color color;
  final bool hollow;

  @override
  Widget build(BuildContext context) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: hollow ? null : color,
      border: hollow ? Border.all(color: color, width: 2) : null,
    ),
  );
}

// --------------------------------------------------------------- renewing --

/// A renewal period, as on the phone.
class WebRenewOption {
  const WebRenewOption(this.label, {this.months = 0, this.years = 0});
  final String label;
  final int months;
  final int years;

  DateTime from(DateTime base) {
    final y = base.year + years + (base.month - 1 + months) ~/ 12;
    final m = (base.month - 1 + months) % 12 + 1;
    final last = DateTime(y, m + 1, 0).day;
    return DateTime(y, m, math.min(base.day, last));
  }
}

const webRenewOptions = [
  WebRenewOption('1 month', months: 1),
  WebRenewOption('6 months', months: 6),
  WebRenewOption('1 year', years: 1),
  WebRenewOption('2 years', years: 2),
  WebRenewOption('5 years', years: 5),
  WebRenewOption('10 years', years: 10),
];

/// Counts on from the old date, unless that's over a year gone. A passport
/// runs from the day it's issued, so it counts from today.
DateTime webRenewBase(Memory m, DateTime today) {
  if (m.travelDoc == TravelDoc.passport) return today;
  final e = m.expiryDate!, old = DateTime(e.year, e.month, e.day);
  return old.isBefore(DateTime(today.year - 1, today.month, today.day)) ? today : old;
}

/// The usual period for this kind of thing.
WebRenewOption webSuggestedRenewal(Memory m) {
  final t = '${m.title} ${m.rawContent}'.toLowerCase();
  if (RegExp(r'passport').hasMatch(t)) return webRenewOptions[5];
  if (RegExp(r'licen[cs]e|\bdl\b|id card|aadhaar|visa').hasMatch(t)) return webRenewOptions[4];
  if (m.category == MemoryCategory.subscription || RegExp(r'monthly|/mo\b').hasMatch(t)) return webRenewOptions[0];
  return webRenewOptions[2];
}

/// The new date for [option], never one still in the past.
DateTime webRenewedDate(Memory m, WebRenewOption option, DateTime today) {
  final d = option.from(webRenewBase(m, today));
  return d.isBefore(today) ? option.from(today) : d;
}

/// "Renewed it": pick how long it's good for now. Returns the new date.
Future<DateTime?> showRenewDialog(BuildContext context, Memory memory) {
  final today = DateUtils.dateOnly(DateTime.now());
  final suggested = webSuggestedRenewal(memory);
  final options = [suggested, ...webRenewOptions.where((o) => o != suggested)];
  return showDialog<DateTime>(
    context: context,
    barrierColor: context.web.scrim,
    builder: (context) {
      final c = context.vc;
      return Dialog(
        backgroundColor: context.web.sheet,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Renewed “${memory.title}”', style: webHeading(context, 26)),
                const SizedBox(height: 6),
                Text('How long is it good for now?', style: webText(context, 15.5, color: c.inkSoft)),
                const SizedBox(height: 16),
                for (final o in options)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: o == suggested ? context.web.lens : context.web.field,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(color: context.web.fieldLine),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => Navigator.of(context).pop(webRenewedDate(memory, o, today)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                          child: Row(
                            children: [
                              Text(o.label, style: webText(context, 15.5, weight: FontWeight.w600)),
                              if (o == suggested) ...[
                                const SizedBox(width: 8),
                                WebTag('Usual', fg: c.brand, bg: c.brandSoft),
                              ],
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'Until ${webDate(webRenewedDate(memory, o, today))}',
                                  textAlign: TextAlign.right,
                                  style: webText(context, 14, color: c.inkSoft),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: WebButton(
                    label: 'Cancel',
                    kind: WebButtonKind.ghost,
                    height: 44,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
