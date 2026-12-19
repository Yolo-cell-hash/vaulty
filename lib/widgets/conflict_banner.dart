import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/memory.dart';
import '../services/item_sync.dart';
import '../state/conflict_state.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import 'common.dart';
import 'glyphs.dart';

/// On an item's page when two phones changed it at once: on the conflict copy,
/// the choices; on the item that kept the other version, a way to the copy.
class ConflictBanner extends ConsumerWidget {
  const ConflictBanner({super.key, required this.memory, required this.onOpen});

  final Memory memory;

  /// Opens another item's page (the copy, or the original).
  final void Function(String memoryId) onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final marks = ref.watch(conflictsProvider).value ?? const <String, ConflictMark>{};
    final mark = marks[memory.id];
    if (mark != null) return _CopyBanner(copy: memory, mark: mark, onOpen: onOpen);
    final copies = [
      for (final e in marks.entries)
        if (e.value.originalId == memory.id) e.key,
    ];
    if (copies.isEmpty) return const SizedBox.shrink();
    return _Card(
      title: 'Changed on two phones at once',
      body: copies.length == 1
          ? 'The other version is kept as a conflict copy, so nothing was lost.'
          : 'The other versions are kept as ${copies.length} conflict copies, so nothing was lost.',
      actions: [
        VButton(label: 'See the other version', kind: ButtonStyleKind.outline, onPressed: () => onOpen(copies.first)),
      ],
    );
  }
}

class _CopyBanner extends ConsumerStatefulWidget {
  const _CopyBanner({required this.copy, required this.mark, required this.onOpen});

  final Memory copy;
  final ConflictMark mark;
  final void Function(String memoryId) onOpen;

  @override
  ConsumerState<_CopyBanner> createState() => _CopyBannerState();
}

class _CopyBannerState extends ConsumerState<_CopyBanner> {
  bool _busy = false;

  Memory? get _original =>
      ref.watch(memoryByIdProvider(widget.mark.originalId)) ??
      ref.watch(archivedProvider).value?.where((m) => m.id == widget.mark.originalId).firstOrNull;

  Future<void> _do(Future<void> Function() job, String done, {bool leave = true}) async {
    final nav = Navigator.of(context);
    final page = ModalRoute.of(context);
    final toast = toaster(context);
    setState(() => _busy = true);
    try {
      await job();
      // Only this item's page, and only if it's still on top: Back may have
      // closed it while the job ran.
      if (leave && page != null && page.isCurrent) nav.pop();
      toast(done, icon: G.check);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final actions = ConflictActions(ref);
    final original = _original;
    final edited = DateFormat('d MMM, HH:mm').format(widget.copy.updatedAt.toLocal());
    if (original == null) {
      // The other version was deleted since: nothing to choose between.
      return _Card(
        title: 'Conflict copy',
        body:
            'Another phone changed this item at the same time, then deleted its version. This is the version '
            'from $edited.',
        actions: [
          VButton(
            label: 'Keep it',
            busy: _busy,
            onPressed: () => _do(() => actions.keepBoth(widget.copy), 'Kept', leave: false),
          ),
        ],
      );
    }
    return _Card(
      title: 'Conflict copy',
      body:
          'Two phones changed “${original.title}” at the same time. This is one version, edited $edited. '
          'The other kept the item. Pick one, or keep both.',
      actions: [
        VButton(
          label: 'Keep this version',
          busy: _busy,
          onPressed: () => _do(() => actions.keepCopy(widget.copy, original), 'Kept this version'),
        ),
        VButton(
          label: 'Keep the other version',
          kind: ButtonStyleKind.outline,
          onPressed: _busy ? null : () => _do(() => actions.keepOriginal(widget.copy), 'Kept the other version'),
        ),
        VButton(
          label: 'Keep both',
          kind: ButtonStyleKind.ghost,
          onPressed: _busy ? null : () => _do(() => actions.keepBoth(widget.copy), 'Kept both', leave: false),
        ),
        VButton(
          label: 'See the other version',
          kind: ButtonStyleKind.ghost,
          onPressed: _busy ? null : () => widget.onOpen(original.id),
        ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.body, required this.actions});

  final String title;
  final String body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final card = VCard(
      color: c.warnSoft,
      // The words read as one message and each button is its own target,
      // so a screen reader reaches the buttons (#43).
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      VIcon(G.warning, size: 17, color: c.warn),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(title, style: context.type.item.copyWith(fontWeight: FontWeight.w600)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(body, style: context.type.bodySoft),
                ],
              ),
            ),
            for (final a in actions) ...[const SizedBox(height: 10), a],
          ],
        ),
      ),
    );
    return Padding(padding: const EdgeInsets.only(top: 24), child: card);
  }
}
