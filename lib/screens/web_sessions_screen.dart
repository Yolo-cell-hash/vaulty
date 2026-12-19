import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/auth_service.dart';
import '../services/web_access.dart';
import '../state/account_state.dart';
import '../state/sync_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';
import 'scan_web_code_screen.dart';

/// Opens the camera and returns what it read; null when the person backs out.
typedef CodeScanner = Future<String?> Function(BuildContext context);

Future<String?> _scanWithCamera(BuildContext context) => AuthService.guardExternal(
  () => Navigator.of(
    context,
  ).push<String>(screenRoute(AppScreen.scanWebCode, (_) => const ScanWebCodeScreen(), fullscreenDialog: true)),
);

/// You → Account → Open on a computer: scan the website's QR code to let one
/// browser use the vault like another device for a while, and sign browsers
/// out.
class WebSessionsScreen extends ConsumerStatefulWidget {
  const WebSessionsScreen({super.key, this.scan = _scanWithCamera});

  final CodeScanner scan;

  @override
  ConsumerState<WebSessionsScreen> createState() => _WebSessionsScreenState();
}

class _WebSessionsScreenState extends ConsumerState<WebSessionsScreen> {
  Stream<List<WebSession>>? _sessions;
  String? _sessionsFor;
  bool _busy = false;
  final _removing = <String>{};

  Stream<List<WebSession>>? _stream(String? uid) {
    if (uid == null) return null;
    if (uid != _sessionsFor) {
      _sessionsFor = uid;
      _sessions = WebApproval.sessions(uid);
    }
    return _sessions;
  }

  Future<void> _scan(String uid) async {
    final toast = toaster(context);
    final text = await widget.scan(context);
    if (text == null || !mounted) return;
    final code = WebLinkCode.parse(text);
    if (code == null) {
      toast('That isn’t a Vaulty code', icon: G.warning);
      return;
    }
    final ok = await confirmDialog(
      context,
      title: 'Let ${lowerFirst(code.label)} open your vault?',
      message:
          'For ${WebAccess.lifetime.inMinutes} minutes it can view, add, change and delete items, like another '
          'phone. Only approve a code on a site you opened yourself just now.',
      confirm: 'Approve',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      // So the website starts from what was saved on this phone a moment ago.
      await ref.read(itemSyncProvider.notifier).now();
      final until = await WebApproval.approve(uid, code);
      Haptics.success();
      if (mounted) toast('Open on your computer until ${_time(until)}', icon: G.check);
    } on AccountError catch (e) {
      toast(e.message, icon: G.warning);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut(String uid, WebSession session) async {
    final toast = toaster(context);
    setState(() => _removing.add(session.linkId));
    try {
      await WebApproval.revoke(uid, session.linkId);
      toast('Signed out', icon: G.check);
    } on AccountError catch (e) {
      toast(e.message, icon: G.warning);
    } finally {
      if (mounted) setState(() => _removing.remove(session.linkId));
    }
  }

  /// Ended sessions can't read anything; their records go quietly.
  void _tidy(String uid, List<WebSession> sessions) {
    final now = DateTime.now();
    for (final s in sessions) {
      if (!s.isOpen(now) && _removing.add(s.linkId)) {
        unawaited(WebApproval.revoke(uid, s.linkId).catchError((Object _) {}));
      }
    }
  }

  String _time(DateTime t) => DateFormat.jm().format(t.toLocal());

  @override
  Widget build(BuildContext context) {
    final uid = ref.watch(accountProvider).value?.uid;
    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        largeTitle: 'Open on a computer',
      ),
      body: StreamBuilder<List<WebSession>>(
        stream: _stream(uid),
        builder: (context, snap) {
          final all = snap.data ?? const <WebSession>[];
          if (uid != null) _tidy(uid, all);
          final now = DateTime.now();
          final open = [
            for (final s in all)
              if (s.isOpen(now)) s,
          ];
          return ListView(
            padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
            children: [
              Text('Open on a computer', style: context.type.display),
              const SizedBox(height: 8),
              Text(
                'On your computer, open Vaulty’s website and scan the code it shows. That browser can use your '
                'vault like another phone for ${WebAccess.lifetime.inMinutes} minutes: view, add, change and '
                'delete.',
                style: context.type.bodySoft,
              ),
              const SizedBox(height: 20),
              VButton(
                label: 'Scan the code',
                icon: G.scan,
                busy: _busy,
                onPressed: uid == null || _busy ? null : () => _scan(uid),
              ),
              const SizedBox(height: 28),
              if (open.isNotEmpty) ...[
                const Eyebrow('Open now'),
                const SizedBox(height: 8),
                for (final s in open)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: VCard(
                      padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
                      // The browser and its time read as one line, and Sign out
                      // is its own button (#43).
                      child: Semantics(
                        container: true,
                        explicitChildNodes: true,
                        child: Row(
                          children: [
                            Expanded(
                              child: MergeSemantics(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(s.label, style: context.type.item),
                                    const SizedBox(height: 2),
                                    Text('Until ${_time(s.expires)}', style: context.type.caption),
                                  ],
                                ),
                              ),
                            ),
                            VButton(
                              label: 'Sign out',
                              kind: ButtonStyleKind.outline,
                              expand: false,
                              height: 40,
                              busy: _removing.contains(s.linkId),
                              onPressed: _removing.contains(s.linkId) ? null : () => _signOut(uid!, s),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ] else if (snap.hasError)
                Text('Couldn’t check which computers are open. Check your connection.', style: context.type.caption)
              else
                Text('No computer has your vault open.', style: context.type.caption),
              const SizedBox(height: 20),
              Text(
                'The browser keeps your vault key in that tab only, and nothing is saved on the computer. '
                'Signing it out here cuts it off at once.',
                style: context.type.caption,
              ),
            ],
          );
        },
      ),
    );
  }
}
