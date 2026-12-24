import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../services/analytics.dart';
import '../services/auth_service.dart';
import '../services/invites.dart';
import '../services/photo_server.dart';
import '../services/settings.dart';
import '../state/invite_state.dart';
import '../state/sync_state.dart';
import '../state/vault_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/invite_code_prompt.dart';
import '../widgets/nav_bar.dart';

/// Where an account stands with invitations, in a line for the Account page.
String inviteLine(StorageUse? use) {
  if (use?.doubled ?? false) return 'Your room is doubled. Your friends can still get theirs';
  if (use?.invite?.used == InviteUse.waiting) return 'Save ${Invite.memories} memories to double your room';
  return 'You both get twice the room for photos';
}

/// Why a friend's code didn't work.
String refusalLine(InviteRefusal reason) => switch (reason) {
  InviteRefusal.unknown => 'No one has that code. Check it and try again',
  InviteRefusal.own => 'That’s your own code. It’s for a friend',
  InviteRefusal.used => 'Your account has already used a code or doubled its room',
  InviteRefusal.late => 'Codes only work in an account’s first 30 days',
  InviteRefusal.unreachable => 'Couldn’t reach Vaulty. Check your connection and try again',
};

/// You → Account → Invite a friend: this account's code to share, and a place
/// to enter someone else's.
class InviteScreen extends ConsumerStatefulWidget {
  const InviteScreen({super.key});

  @override
  ConsumerState<InviteScreen> createState() => _InviteScreenState();
}

class _InviteScreenState extends ConsumerState<InviteScreen> {
  bool _failed = false, _asking = false, _entering = false;

  @override
  void initState() {
    super.initState();
    unawaited(Future(() => mounted ? ref.read(inviteProvider.notifier).enterSaved() : null));
    unawaited(_makeCode());
  }

  /// The code itself arrives with the storage record.
  Future<void> _makeCode() async {
    if (_asking) return;
    _asking = true;
    if (_failed) setState(() => _failed = false);
    try {
      final use = await ref.read(storageProvider.future);
      if (use?.invite?.code == null) await Invite.server.makeCode();
    } on Exception catch (e) {
      debugPrint('no invite code: $e');
      if (mounted) setState(() => _failed = true);
    } finally {
      _asking = false;
    }
  }

  Future<void> _share(BuildContext button, String code) async {
    final toast = toaster(context);
    // iPads point the sheet at the button.
    final box = button.findRenderObject() as RenderBox?;
    final from = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
    try {
      await AuthService.guardExternal(
        () => Invite.share(ShareParams(text: Invite.message(code), sharePositionOrigin: from)),
      );
      Analytics.track(UsageEvent.inviteShared());
    } on Exception catch (e) {
      debugPrint('not shared: $e');
      toast('Couldn’t open sharing. Copy the code instead', icon: G.warning);
    }
  }

  Future<void> _copy(String code) async {
    final toast = toaster(context);
    await Clipboard.setData(ClipboardData(text: Invite.pretty(code)));
    toast('Code copied', icon: G.copy);
  }

  Future<void> _enter() async {
    final toast = toaster(context);
    final code = await askInviteCode(context);
    if (code == null || !mounted) return;
    setState(() => _entering = true);
    try {
      final use = await ref.read(inviteProvider.notifier).enter(code);
      Haptics.success();
      toast(
        use == InviteUse.done
            ? 'Your room is doubled'
            : 'Code added. Save ${Invite.memories} memories to double your room',
        icon: G.check,
      );
    } on InviteRefused catch (e) {
      toast(refusalLine(e.reason), icon: G.warning);
    } finally {
      if (mounted) setState(() => _entering = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final use = ref.watch(storageProvider).value;
    final invite = use?.invite;
    final code = invite?.code;
    final doubled = use?.doubled ?? false;
    final saved = ref.watch(settingsProvider.select((s) => s.inviteCode));
    final until = invite?.until;
    final canEnter =
        use != null &&
        !doubled &&
        invite?.used == null &&
        saved.isEmpty &&
        (until == null || DateTime.now().isBefore(until));
    final note = _note(invite, doubled: doubled, saved: saved, refused: ref.watch(inviteProvider));
    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        largeTitle: 'Invite a friend',
      ),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
        children: [
          Text.rich(
            TextSpan(
              children: [
                const TextSpan(text: 'Twice the room,\n'),
                TextSpan(text: 'for you both.', style: context.type.accent),
              ],
            ),
            style: context.type.headline.copyWith(fontSize: 34),
          ),
          const SizedBox(height: 10),
          Text(
            doubled
                ? 'Your free room for photos and documents is doubled. Friends who sign up with your code still get theirs.'
                : 'When a friend signs up with your code and saves ${Invite.memories} memories, you both get twice the '
                      'free room for photos and documents.',
            style: context.type.bodySoft,
          ),
          const SizedBox(height: 22),
          if (code != null) ...[
            _CodeCard(code: code, onCopy: () => _copy(code)),
            const SizedBox(height: 14),
            Builder(
              builder: (button) => VButton(label: 'Share your code', onPressed: () => _share(button, code)),
            ),
          ] else if (_failed) ...[
            const NoteCard(glyph: G.cloudOff, text: 'Couldn’t get your code. Check your connection.'),
            const SizedBox(height: 14),
            VButton(label: 'Try again', kind: ButtonStyleKind.outline, onPressed: _makeCode),
          ] else
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 36),
              child: Center(child: CircularProgressIndicator.adaptive()),
            ),
          if (note != null) ...[const SizedBox(height: 16), note],
          if (canEnter) ...[
            const SizedBox(height: 16),
            ListGroup(
              children: [
                ListRow(
                  title: 'Enter a friend’s code',
                  subtitle: 'If someone invited you',
                  glyph: G.people,
                  onTap: _entering ? null : _enter,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// How the friend's code entered here is doing.
  Widget? _note(InviteStatus? invite, {required bool doubled, required String saved, InviteRefusal? refused}) {
    if (doubled) return null;
    if (invite?.used == InviteUse.waiting) {
      final saved = ref.watch(syncedCountProvider).value;
      if (saved == null) return null;
      final left = Invite.memories - saved;
      return NoteCard(
        glyph: G.clock,
        text: left > 0
            ? 'Your friend’s code is in. Save ${countOf(left, 'more memory', 'more memories')} and your room doubles.'
            : 'Your friend’s code is in. Your room doubles once your memories have synced.',
      );
    }
    if (saved.isNotEmpty) {
      return NoteCard(glyph: G.clock, text: 'Vaulty adds your friend’s code ${Invite.pretty(saved)} once it’s online.');
    }
    if (refused != null) {
      return NoteCard(glyph: G.warning, text: 'The code you typed didn’t work. ${refusalLine(refused)}.');
    }
    return null;
  }
}

class _CodeCard extends StatelessWidget {
  const _CodeCard({required this.code, required this.onCopy});

  final String code;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) => VCard(
    padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
    child: Row(
      children: [
        Expanded(
          child: MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Your code', style: context.type.caption),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    Invite.pretty(code),
                    // Read out letter by letter, not as a word.
                    semanticsLabel: code.split('').join(' '),
                    style: context.type.headline.copyWith(fontSize: 28, letterSpacing: 2),
                  ),
                ),
              ],
            ),
          ),
        ),
        // A control of its own for screen readers, apart from the code.
        Semantics(
          container: true,
          child: VIconButton(G.copy, label: 'Copy your code', onTap: onCopy),
        ),
      ],
    ),
  );
}
