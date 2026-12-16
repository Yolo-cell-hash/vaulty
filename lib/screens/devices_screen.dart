import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/account_service.dart';
import '../services/analytics.dart';
import '../services/auth_service.dart';
import '../services/device_server.dart';
import '../services/devices.dart';
import '../services/vault_keys.dart';
import '../state/account_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';

/// You → Account → Your phones: every phone signed in to the account, and
/// taking a lost one off (KEYS.md, "Removing a phone").
class DevicesScreen extends ConsumerWidget {
  const DevicesScreen({super.key});

  /// "Seen 3 hours ago", in steps no finer than the 6 hours a phone reports in.
  static String seenLabel(DateTime? seen, DateTime now) {
    if (seen == null) return 'Not seen yet';
    final ago = now.difference(seen);
    if (ago < const Duration(hours: 1)) return 'Seen in the last hour';
    if (ago < const Duration(hours: 24)) {
      final h = ago.inHours;
      return 'Seen $h hour${h == 1 ? '' : 's'} ago';
    }
    final d = ago.inDays;
    if (d < 30) return 'Seen $d day${d == 1 ? '' : 's'} ago';
    return 'Not seen for over a month';
  }

  static String _subtitle(DeviceView d, DateTime now) {
    if (d.thisPhone) return 'This phone';
    final seen = seenLabel(d.record.lastSeen, now);
    return d.vouched ? seen : '$seen. Needs approving again to open your vault';
  }

  Future<void> _remove(BuildContext context, DeviceView device) async {
    final removed = await Navigator.of(context).push<bool>(
      screenRoute(AppScreen.removeDevice, (_) => RemoveDeviceScreen(device: device.record), fullscreenDialog: true),
    );
    if (removed == true && context.mounted) {
      toaster(context)('Removed. Your items are being re-encrypted', icon: G.check);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devices = ref.watch(devicesProvider);
    final now = DateTime.now();
    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        largeTitle: 'Your phones',
      ),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
        children: [
          Text('Your phones', style: context.type.display),
          const SizedBox(height: 8),
          Text(
            'Phones signed in to your account. Remove one you’ve lost, and it can’t open anything you add or '
            'change from then on.',
            style: context.type.bodySoft,
          ),
          const SizedBox(height: 24),
          switch (devices) {
            AsyncData(:final value) => ListGroup(
              children: [
                for (final d in value)
                  ListRow(
                    title: d.record.name,
                    subtitle: _subtitle(d, now),
                    glyph: G.phone,
                    chevron: !d.thisPhone,
                    onTap: d.thisPhone ? null : () => _remove(context, d),
                  ),
              ],
            ),
            AsyncError() => Text('Couldn’t load your phones. Check your connection.', style: context.type.caption),
            _ => const Center(child: Spinner()),
          },
          const SizedBox(height: 16),
          Text('To take this phone off, sign out from Account.', style: context.type.caption),
        ],
      ),
    );
  }
}

/// Confirms removing one phone with the recovery key, then removes it.
class RemoveDeviceScreen extends ConsumerStatefulWidget {
  const RemoveDeviceScreen({super.key, required this.device});

  final DeviceRecord device;

  /// The phone's own lock before a removal. Tests swap it out.
  static Future<bool> Function(String reason) confirmOwner = AuthService.authenticate;

  @override
  ConsumerState<RemoveDeviceScreen> createState() => _RemoveDeviceScreenState();
}

class _RemoveDeviceScreenState extends ConsumerState<RemoveDeviceScreen> {
  final _typed = TextEditingController();
  String? _problem;
  bool _busy = false;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _remove() async {
    final key = RecoveryKey.parse(_typed.text);
    if (key == null) {
      setState(() => _problem = 'A recovery key is 32 letters and numbers, in eight groups of four.');
      return;
    }
    final nav = Navigator.of(context);
    if (!await RemoveDeviceScreen.confirmOwner('Confirm removing a phone')) return;
    setState(() => _busy = true);
    try {
      await ref.read(accountProvider.notifier).removeDevices({widget.device.id}, key);
      Haptics.success();
      nav.pop(true);
    } on WrongRecoveryKey {
      setState(() => _problem = 'That key doesn’t open this vault. Check each group.');
    } on KeyRotationConflict {
      setState(() => _problem = 'Another phone changed your vault key just now. Go back and try again.');
    } on AccountError catch (e) {
      setState(() => _problem = e.message);
    } on StateError {
      setState(() => _problem = 'This phone can’t open your vault right now, so it can’t remove others.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.device.name;
    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.close, label: 'Cancel', onTap: () => Navigator.pop(context, false)),
        largeTitle: 'Remove phone',
      ),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
        children: [
          Text('Remove this $name?', style: context.type.display),
          const SizedBox(height: 8),
          Text(
            'Your vault gets a new key that this $name never sees, and every item is re-encrypted with it. The next '
            'time it goes online, Vaulty on it clears its vault and signs out.',
            style: context.type.bodySoft,
          ),
          if (VaultKeyStore.keychainCopyAvailable) ...[
            const SizedBox(height: 12),
            Text(
              'Restoring from iCloud Keychain turns off until you’ve taken the lost phone off your Apple account '
              'too. Turn it back on from Account.',
              style: context.type.bodySoft,
            ),
          ],
          const SizedBox(height: 24),
          const Eyebrow('Your recovery key'),
          const SizedBox(height: 8),
          TextField(
            controller: _typed,
            minLines: 2,
            maxLines: 3,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            enableSuggestions: false,
            style: context.type.mono(20),
            decoration: InputDecoration(hintText: 'XXXX-XXXX-XXXX-XXXX-…', errorText: _problem, errorMaxLines: 3),
            onChanged: (_) => _problem != null ? setState(() => _problem = null) : null,
          ),
          const SizedBox(height: 24),
          VButton(label: 'Remove $name', busy: _busy, onPressed: _busy ? null : _remove),
          const SizedBox(height: 20),
          Text(
            'Lost your recovery key too? Go back to Account, make a new one, then remove the phone.',
            style: context.type.caption,
          ),
        ],
      ),
    );
  }
}
