import 'package:flutter/foundation.dart';

/// What's for sale. Prices are never written here: each store has its own for
/// every country, and the app shows what the store says.
abstract final class Plan {
  static const name = 'Vaulty Plus';

  /// Must match PLUS_QUOTA in functions/billing.js. The App Store wants the
  /// size said before someone subscribes (guideline 3.1.2).
  static const quotaBytes = 10 * 1024 * 1024 * 1024;
  static const storage = '10 GB';

  /// The ids in Google Play (one subscription, a base plan per period) and the
  /// App Store (a product per period). Permanent once made, so they leave the
  /// app's name out.
  static const googleId = 'plus';
  static const appleIds = {'plus_monthly': PlanPeriod.monthly, 'plus_yearly': PlanPeriod.yearly};

  static final terms = Uri.parse('https://vaulty-e33af.web.app/terms/');
  static final privacy = Uri.parse('https://vaulty-e33af.web.app/privacy/');
}

/// The names are the base plans' ids in Google Play.
enum PlanPeriod { monthly, yearly }

enum StoreKind {
  google('Google Play'),
  apple('the App Store');

  const StoreKind(this.label);
  final String label;

  /// The one on this phone.
  static StoreKind get here => defaultTargetPlatform == TargetPlatform.iOS ? apple : google;
}

/// An account's paid plan, as the server last heard from the store.
@immutable
class PlanStatus {
  const PlanStatus({required this.store, required this.active, required this.until, this.period, this.renews});

  final StoreKind store;
  final bool active;

  /// When it renews or ends.
  final DateTime until;
  final PlanPeriod? period;

  /// False once canceled; null when the store hasn't said.
  final bool? renews;
}
