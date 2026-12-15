import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/vault_keys.dart';
import '../services/vault_server.dart';
import '../state/account_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';

/// On a phone with the vault: new phones waiting to be let in, each with the
/// code its own screen shows.
class ApproveDevicesScreen extends ConsumerStatefulWidget {
  const ApproveDevicesScreen({super.key});

  @override
  ConsumerState<ApproveDevicesScreen> createState() => _ApproveDevicesScreenState();
}

class _ApproveDevicesScreenState extends ConsumerState<ApproveDevicesScreen> {
  Stream<List<ApprovalRequest>>? _waiting;
  String? _waitingFor;

  /// Started once the account is known, and again only if it changes.
  Stream<List<ApprovalRequest>>? _stream(String? uid) {
    if (uid == null) return null;
    if (uid != _waitingFor) {
      _waitingFor = uid;
      _waiting = ref.read(accountProvider.notifier).waitingForApproval();
    }
    return _waiting;
  }

  String? _busy;

  Future<void> _answer(ApprovalRequest request, {required bool approve}) async {
    final toast = toaster(context);
    if (approve) {
      final ok = await confirmDialog(
        context,
        title: 'Approve ${request.device.toLowerCase()}?',
        message:
            'It will be able to open your vault. Only approve if you’re setting it up now and it shows the '
            'same code.',
        confirm: 'Approve',
      );
      if (!ok || !mounted) return;
    }
    setState(() => _busy = request.id);
    try {
      final notifier = ref.read(accountProvider.notifier);
      if (approve) {
        await notifier.approve(request);
        Haptics.success();
        toast('Approved', icon: G.check);
      } else {
        await notifier.decline(request);
        toast('Declined', icon: G.close);
      }
    } on AccountError catch (e) {
      toast(e.message, icon: G.warning);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        largeTitle: 'Approve a new phone',
      ),
      body: StreamBuilder<List<ApprovalRequest>>(
        stream: _stream(ref.watch(accountProvider).value?.uid),
        builder: (context, snap) {
          final waiting = snap.data ?? const <ApprovalRequest>[];
          return ListView(
            padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
            children: [
              Text('Approve a new phone', style: context.type.display),
              const SizedBox(height: 8),
              Text(
                waiting.isEmpty
                    ? 'No phones are waiting. Sign in on the new phone, and its request shows up here.'
                    : 'Only approve a phone you’re setting up right now, and only if it shows the same code.',
                style: context.type.bodySoft,
              ),
              const SizedBox(height: 24),
              if (snap.hasError)
                Text('Couldn’t check for waiting phones. Check your connection.', style: context.type.caption)
              else if (!snap.hasData)
                const Center(child: Spinner()),
              for (final request in waiting)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: _RequestCard(
                    request: request,
                    busy: _busy == request.id,
                    onApprove: () => _answer(request, approve: true),
                    onDecline: () => _answer(request, approve: false),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _RequestCard extends StatelessWidget {
  const _RequestCard({required this.request, required this.busy, required this.onApprove, required this.onDecline});

  final ApprovalRequest request;
  final bool busy;
  final VoidCallback onApprove;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    final minutes = DateTime.now().difference(request.created).inMinutes;
    return VCard(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(request.device, style: context.type.item),
          const SizedBox(height: 2),
          Text(minutes < 1 ? 'Asked just now' : 'Asked $minutes min ago', style: context.type.caption),
          const SizedBox(height: 16),
          const Eyebrow('Code'),
          const SizedBox(height: 6),
          FutureBuilder<String>(
            future: DeviceApproval.code(request.publicKey),
            builder: (context, code) => code.hasData
                ? Semantics(
                    label: 'Code ${code.data!.replaceAll(' ', '').split('').join(' ')}',
                    excludeSemantics: true,
                    child: Text(code.data!, style: context.type.mono(32)),
                  )
                : const SizedBox(height: 38),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: VButton(label: 'Decline', kind: ButtonStyleKind.outline, onPressed: busy ? null : onDecline),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: VButton(label: 'Approve', busy: busy, onPressed: busy ? null : onApprove),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
