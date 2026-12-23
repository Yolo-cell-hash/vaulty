import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/onboarding/onboarding_widgets.dart';
import '../services/settings.dart';
import '../state/usage_state.dart';
import '../theme/app_theme.dart';
import 'adaptive.dart';
import 'common.dart';
import 'glyphs.dart';
import 'mascot.dart';

/// Asks, once, whether Vaulty may send usage data. Only where people have to
/// be asked first. Nothing is sent before a yes, and swiping it away is a no.
Future<void> askAboutUsage(BuildContext context, WidgetRef ref) async {
  if (ref.read(settingsProvider).analytics != null || !await ref.read(mustAskProvider.future)) return;
  if (!context.mounted) return;
  final yes = await showVSheet<bool>(context, (_) => const UsageSheet(), isScrollControlled: true);
  await ref.read(settingsProvider.notifier).change((s) => s.copyWith(analytics: yes ?? false));
}

class UsageSheet extends StatelessWidget {
  const UsageSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.page, 8, Space.page, Space.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // On a short screen the text scrolls, so both answers stay in view.
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Mascot(size: 64, prop: MascotProp.magnifier, animate: false),
                    const SizedBox(height: 14),
                    Text.rich(
                      TextSpan(
                        children: [
                          const TextSpan(text: 'Help us make it '),
                          TextSpan(text: 'better?', style: context.type.accent),
                        ],
                      ),
                      style: context.type.headline,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Vaulty can tell us how it’s used, through Google Analytics. Nothing is sent unless you say yes.',
                      style: context.type.bodySoft,
                    ),
                    const SizedBox(height: 20),
                    const FeatureLine(glyph: G.check, text: 'Which screens and buttons get used'),
                    const FeatureLine(
                      glyph: G.check,
                      text: 'Which features are on, and rough counts like “4-10 items”',
                    ),
                    const FeatureLine(glyph: G.check, text: 'Phone model, app version, rough location and a random ID'),
                    const FeatureLine(
                      glyph: G.lock,
                      text: 'Never your titles, details, names, dates, photos, PDFs or searches',
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            // Two equal buttons: no is as easy as yes.
            VButton(label: 'Yes, share', kind: ButtonStyleKind.outline, onPressed: () => Navigator.pop(context, true)),
            const SizedBox(height: 10),
            VButton(label: 'No thanks', kind: ButtonStyleKind.outline, onPressed: () => Navigator.pop(context, false)),
            const SizedBox(height: 14),
            Center(child: Text('You can change this any time under You.', style: context.type.caption)),
          ],
        ),
      ),
    );
  }
}
