import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/account_state.dart';
import '../state/vault_state.dart' show ReadOnlyVault;
import '../theme/app_theme.dart';
import 'common.dart';
import 'glyphs.dart';

/// True, after saying why, when the vault is open read-only (signed out and
/// offline, or on a phone not approved yet). Every change starts with this.
bool blockedWhileReadOnly(BuildContext context) {
  final container = ProviderScope.containerOf(context, listen: false);
  if (!container.read(readOnlyProvider)) return false;
  toaster(context)(ReadOnlyVault(signedIn: container.read(accountProvider).value != null).message, icon: G.lock);
  return true;
}

/// Says that an item wasn't saved. What was typed is still there to try again.
void tellNotSaved(Toast toast, Object error) {
  // Not the error itself: the database's holds what was being saved.
  debugPrint('item not saved: ${error.runtimeType}');
  if (error is ReadOnlyVault) return toast(error.message, icon: G.lock);
  toast('Couldn’t save that. Try again.', icon: G.warning);
}

/// Across the top of the read-only vault: why nothing can change, and the
/// way back to signing in, or to having this phone approved.
class ReadOnlyBanner extends ConsumerWidget {
  const ReadOnlyBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vc;
    final signedIn = ref.watch(accountProvider.select((a) => a.value != null));
    return Material(
      color: c.warnSoft,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 8, 8, 8),
          child: Row(
            children: [
              VIcon(G.lock, size: 18, color: c.ink),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  signedIn
                      ? 'Read-only until this phone is approved.'
                      : 'Read-only. Connect to the internet to sign in.',
                  style: context.type.caption.copyWith(color: c.ink, fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: () => ref.read(readOnlyProvider.notifier).set(false),
                child: Text(signedIn ? 'Approve' : 'Sign in'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
