import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/billing.dart';
import '../services/photo_server.dart';
import '../services/photo_sync.dart';
import '../state/plan_state.dart';
import '../state/sync_state.dart';
import '../theme/app_theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/nav_bar.dart';
import 'onboarding/onboarding_widgets.dart';

/// Where a plan stands, in a line: "Renews on 5 January 2027".
String planLine(PlanStatus plan) {
  final date = DateFormat('d MMMM y').format(plan.until.toLocal());
  if (!plan.active) return 'Ended on $date';
  return switch (plan.renews) {
    true => 'Renews on $date',
    false => 'Ends on $date',
    null => 'Paid until $date',
  };
}

/// You → Account → Get more room: what the paid plan gives, both ways to pay
/// at the store's own prices, and the plan the account has.
class PlanScreen extends ConsumerStatefulWidget {
  const PlanScreen({super.key});

  @override
  ConsumerState<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends ConsumerState<PlanScreen> {
  PlanPeriod _picked = PlanPeriod.yearly;

  static String get _store => StoreKind.here.label;

  Future<void> _ask(Future<PlanOutcome> Function() job, {bool restoring = false}) async {
    final toast = toaster(context);
    final outcome = await job();
    switch (outcome) {
      case PlanOutcome.active:
        Haptics.success();
        toast('${Plan.name} is on', icon: G.check);
      case PlanOutcome.unconfirmed:
        toast('You’ve paid. ${Plan.name} turns on when Vaulty can check with $_store', icon: G.clock);
      case PlanOutcome.otherAccount:
        toast('Another Vaulty account is using this ${Plan.name}. Sign in with that one', icon: G.warning);
      case PlanOutcome.nothing:
        toast('No ${Plan.name} to restore on this phone’s store account', icon: G.info);
      case PlanOutcome.failed:
        toast(
          restoring
              ? 'Couldn’t check with $_store. Try again'
              : 'That didn’t go through. If you were charged, tap Restore purchases',
          icon: G.warning,
        );
      // The page says it's waiting; closing the store's sheet needs no answer.
      case PlanOutcome.waiting || PlanOutcome.canceled:
        break;
    }
  }

  Future<void> _open(Future<bool> Function() job) async {
    final toast = toaster(context);
    final opened = await job().catchError((Object _) => false);
    if (!opened) toast('Couldn’t open that page', icon: G.warning);
  }

  @override
  Widget build(BuildContext context) {
    final plan = ref.watch(storageProvider).value?.plan;
    final step = ref.watch(planProvider);
    final active = plan != null && plan.active;
    return Scaffold(
      appBar: vAppBar(
        context,
        leading: VIconButton(G.chevronLeft, label: 'Back', onTap: () => Navigator.pop(context)),
        largeTitle: Plan.name,
      ),
      body: ListView(
        padding: context.pageInsets + const EdgeInsets.fromLTRB(Space.page, 4, Space.page, 40),
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: active ? 'You have room\nfor your ' : 'More room for\nyour '),
                TextSpan(text: 'photos.', style: context.type.accent),
              ],
            ),
            style: context.type.headline.copyWith(fontSize: 34),
          ),
          const SizedBox(height: 10),
          if (active) ..._current(plan) else ..._offer(plan, step),
          const SizedBox(height: 16),
          ListGroup(
            children: [
              if (!active)
                ListRow(
                  title: 'Restore purchases',
                  subtitle: 'If you’ve already paid for ${Plan.name}',
                  glyph: G.repeat,
                  chevron: false,
                  onTap: step == PlanStep.asking || step == PlanStep.confirming
                      ? null
                      : () => _ask(ref.read(planProvider.notifier).restore, restoring: true),
                ),
              ListRow(
                title: 'Terms of use',
                glyph: G.notes,
                onTap: () => _open(() => launchUrl(Plan.terms, mode: LaunchMode.externalApplication)),
              ),
              ListRow(
                title: 'Privacy policy',
                glyph: G.shield,
                onTap: () => _open(() => launchUrl(Plan.privacy, mode: LaunchMode.externalApplication)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _current(PlanStatus plan) => [
    Text(
      '${Plan.name} gives you ${Plan.storage} for encrypted photos and documents, on all your phones.',
      style: context.type.bodySoft,
    ),
    const SizedBox(height: 22),
    ListGroup(
      children: [
        ListRow(title: Plan.name, subtitle: planLine(plan), glyph: G.sparkle),
        ListRow(
          title: plan.renews == false ? 'Manage subscription' : 'Manage or cancel',
          subtitle: 'In ${plan.store.label}',
          glyph: G.arrowUpRight,
          onTap: () => _open(() => Billing.store.manage(plan.store)),
        ),
      ],
    ),
  ];

  List<Widget> _offer(PlanStatus? ended, PlanStep step) {
    final free = (ref.watch(storageProvider).value ?? const StorageUse(0)).bonus + PhotoSync.defaultQuota;
    final times = Plan.quotaBytes ~/ free;
    return [
      Text(
        '${Plan.storage} for your photos and documents, $times times the room you have now. '
        'Everything else in Vaulty stays free.',
        style: context.type.bodySoft,
      ),
      const SizedBox(height: 22),
      const FeatureLine(glyph: G.phone, text: 'One plan for all the phones on your account'),
      const FeatureLine(glyph: G.lock, text: 'Encrypted on your phone first, so we can’t see them'),
      const FeatureLine(
        glyph: G.archive,
        text: 'If you stop paying, nothing is deleted. New photos and PDFs wait for room',
      ),
      const SizedBox(height: 14),
      if (ended != null) ...[
        NoteCard(
          glyph: G.clock,
          text:
              'Your last plan ended on ${DateFormat('d MMMM y').format(ended.until.toLocal())}. Your photos are safe.',
        ),
        const SizedBox(height: 14),
      ],
      if (step == PlanStep.waiting)
        const NoteCard(
          glyph: G.clock,
          text: 'Waiting for your payment to be approved. ${Plan.name} turns on by itself once it is.',
        )
      else
        ref
            .watch(planOffersProvider)
            .when(
              skipLoadingOnRefresh: false,
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(child: CircularProgressIndicator.adaptive()),
              ),
              error: (_, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  NoteCard(glyph: G.cloudOff, text: 'Couldn’t get prices from $_store. Check your connection.'),
                  const SizedBox(height: 14),
                  VButton(
                    label: 'Try again',
                    kind: ButtonStyleKind.outline,
                    onPressed: () => ref.invalidate(planOffersProvider),
                  ),
                ],
              ),
              data: (offers) => offers.isEmpty
                  ? NoteCard(glyph: G.info, text: '${Plan.name} isn’t in $_store for your country yet.')
                  : _prices(offers, step),
            ),
    ];
  }

  Widget _prices(List<PlanOffer> offers, PlanStep step) {
    final picked = offers.where((o) => o.period == _picked).firstOrNull ?? offers.last;
    final monthly = offers.where((o) => o.period == PlanPeriod.monthly).firstOrNull;
    final busy = step == PlanStep.asking || step == PlanStep.confirming;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final offer in offers.reversed)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _PriceTile(
              offer: offer,
              saving: offer.period == PlanPeriod.yearly ? yearlySaving(monthly, offer) : null,
              selected: offer == picked,
              onTap: busy ? null : () => setState(() => _picked = offer.period),
            ),
          ),
        const SizedBox(height: 6),
        VButton(
          label: switch (step) {
            PlanStep.confirming => 'Checking your payment…',
            _ => 'Subscribe',
          },
          busy: busy,
          onPressed: busy ? null : () => _ask(() => ref.read(planProvider.notifier).buy(picked)),
        ),
        const SizedBox(height: 12),
        Text(
          '${priceLine(picked)}, charged to your $_payer account. It renews by itself until you cancel, which you '
          'can do any time in $_store.',
          style: context.type.caption,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  static String get _payer => StoreKind.here == StoreKind.apple ? 'Apple' : 'Google Play';
}

/// "₹799.00 a year".
String priceLine(PlanOffer offer) => '${offer.price} a ${offer.period == PlanPeriod.yearly ? 'year' : 'month'}';

/// How much less a year costs than twelve months, in whole percent; null when
/// it isn't less.
int? yearlySaving(PlanOffer? monthly, PlanOffer yearly) {
  if (monthly == null || monthly.amount <= 0) return null;
  final percent = ((1 - yearly.amount / (monthly.amount * 12)) * 100).floor();
  return percent > 0 ? percent : null;
}

class _PriceTile extends StatelessWidget {
  const _PriceTile({required this.offer, required this.selected, this.saving, this.onTap});

  final PlanOffer offer;
  final bool selected;
  final int? saving;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.vc;
    final name = offer.period == PlanPeriod.yearly ? 'Yearly' : 'Monthly';
    return Pressable(
      onTap: onTap,
      scale: .99,
      selected: selected,
      semanticLabel: [name, priceLine(offer), if (saving != null) 'save $saving percent'].join(', '),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          color: selected ? c.brandSoft : null,
          borderRadius: BorderRadius.circular(Radii.m),
          border: Border.all(color: selected ? c.brand : c.line, width: selected ? 1.6 : 1.2),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(priceLine(offer), style: context.type.item),
                  const SizedBox(height: 2),
                  Text(saving == null ? name : '$name, $saving% less than paying monthly', style: context.type.caption),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? c.brand : null,
                border: selected ? null : Border.all(color: c.inkFaint, width: 1.4),
              ),
              child: selected
                  ? Center(child: VIcon(G.check, size: 14, color: context.isDark ? c.bg : Colors.white, stroke: 2.2))
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
