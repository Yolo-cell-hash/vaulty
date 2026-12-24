import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import 'plan.dart';
import 'server_call.dart';

export 'plan.dart';

/// The paid plan: more room for photos, sold through Google Play on Android and
/// the App Store on iPhone (BILLING.md). The stores take the payment and hold
/// the card; Vaulty's server checks each purchase with them (functions/billing.js)
/// and gives the account its room.
abstract final class Billing {
  /// Off until the plan is set up in both stores: build with
  /// `--dart-define=BILLING=true` to sell it.
  static bool get enabled => _enabled;
  static bool _enabled = const bool.fromEnvironment('BILLING');

  @visibleForTesting
  static set enabledForTesting(bool on) => _enabled = on;

  /// The store. Tests swap in a fake.
  static PlanStore store = DeviceStore();

  /// The server's check. Tests swap in a fake.
  static PlanServer server = const FirebasePlanServer();
}

/// The tag a purchase carries so the server can tell whose it is: a version 5
/// UUID of the account id, which the App Store requires to be a UUID. Neither
/// store can turn it back into the account. Same as accountTag in
/// functions/billing.js.
String accountTag(String uid) => const Uuid().v5('b0a6b0f2-6f0e-4d0c-9a51-3f3a5b1f7c2e', uid);

/// One way to pay, priced by the store for this person's country.
@immutable
class PlanOffer {
  const PlanOffer({required this.period, required this.price, required this.amount, this.details});

  final PlanPeriod period;

  /// As the store writes it, currency and tax included: "₹799.00".
  final String price;

  /// The same as a number, only to compare the two periods.
  final double amount;

  /// The store's own record, for [PlanStore.buy].
  final ProductDetails? details;
}

/// What the store says happened to a purchase.
enum StoreStatus {
  /// Paid, now or before.
  paid,

  /// Waiting for a parent, a bank or a cash payment.
  waiting,

  /// The person closed the store's sheet.
  canceled,

  /// This phone's store account has the plan already.
  owned,

  failed,
}

@immutable
class StorePurchase {
  const StorePurchase({required this.status, required this.store, this.proof = '', this.details});

  final StoreStatus status;
  final StoreKind store;

  /// What the server checks with the store: Google's purchase token, or the
  /// transaction Apple signed.
  final String proof;
  final PurchaseDetails? details;
}

/// The store couldn't do what was asked.
class StoreException implements Exception {
  const StoreException([this.detail]);
  final String? detail;

  @override
  String toString() => 'StoreException($detail)';
}

/// The store on this phone.
abstract interface class PlanStore {
  /// Every purchase the store reports: new ones, ones finished while the app
  /// was closed, and the answer to [restore] (empty when there are none).
  Stream<List<StorePurchase>> get purchases;

  /// Both ways to pay; empty when the plan isn't in this store.
  Future<List<PlanOffer>> offers();

  /// Opens the store's sheet. The outcome arrives in [purchases].
  Future<void> buy(PlanOffer offer, {required String tag});

  /// Reports what this phone's store account already has. [ask] lets the App
  /// Store ask for a password to look again; only for someone who tapped
  /// Restore purchases.
  Future<void> restore({bool ask = false});

  /// Tells the store the purchase was delivered. One that's never finished is
  /// refunded by Google after three days, and offered again by Apple.
  Future<void> finish(StorePurchase purchase);

  /// The store's own page to change or cancel, for a plan from [store].
  Future<bool> manage(StoreKind store);
}

/// Google Play or the App Store, through the `in_app_purchase` plugin.
class DeviceStore implements PlanStore {
  static InAppPurchase get _iap => InAppPurchase.instance;

  @override
  Stream<List<StorePurchase>> get purchases => _iap.purchaseStream.map((all) => [for (final p in all) ?read(p)]);

  /// Null for a product that isn't the plan. Google leaves the id empty when a
  /// purchase was canceled or failed.
  @visibleForTesting
  static StorePurchase? read(PurchaseDetails p) {
    final ours = p.productID.isEmpty || p.productID == Plan.googleId || Plan.appleIds.containsKey(p.productID);
    if (!ours) return null;
    final proof = p.verificationData.serverVerificationData;
    return StorePurchase(
      status: switch (p.status) {
        PurchaseStatus.purchased || PurchaseStatus.restored => proof.isEmpty ? StoreStatus.failed : StoreStatus.paid,
        PurchaseStatus.pending => StoreStatus.waiting,
        PurchaseStatus.canceled => StoreStatus.canceled,
        PurchaseStatus.error =>
          (p.error?.message ?? '').contains('itemAlreadyOwned') ? StoreStatus.owned : StoreStatus.failed,
      },
      store: StoreKind.here,
      proof: proof,
      details: p,
    );
  }

  @override
  Future<List<PlanOffer>> offers() async {
    try {
      if (!await _iap.isAvailable()) throw const StoreException('not available');
      final ids = StoreKind.here == StoreKind.apple ? Plan.appleIds.keys.toSet() : {Plan.googleId};
      final found = await _iap.queryProductDetails(ids);
      if (found.error != null) throw StoreException(found.error!.message);
      return pick(found.productDetails);
    } on PlatformException catch (e) {
      throw StoreException(e.code);
    }
  }

  /// One offer per period. Google lists a base plan once for itself and once
  /// for each discount on it, and gives only the first step's price, so
  /// discounts are left out: the price shown is always the price that renews.
  @visibleForTesting
  static List<PlanOffer> pick(List<ProductDetails> products) {
    final offers = <PlanPeriod, PlanOffer>{};
    for (final p in products) {
      final PlanPeriod? period;
      if (p is GooglePlayProductDetails) {
        final i = p.subscriptionIndex;
        final offer = i == null ? null : p.productDetails.subscriptionOfferDetails?[i];
        if (offer == null || offer.offerId != null) continue;
        period = PlanPeriod.values.asNameMap()[offer.basePlanId];
      } else {
        period = Plan.appleIds[p.id];
      }
      if (period == null) continue;
      offers[period] = PlanOffer(period: period, price: p.price, amount: p.rawPrice, details: p);
    }
    return [for (final period in PlanPeriod.values) ?offers[period]];
  }

  @override
  Future<void> buy(PlanOffer offer, {required String tag}) async {
    try {
      // On Android the product carries its own offer token.
      final opened = await _iap.buyNonConsumable(
        purchaseParam: PurchaseParam(productDetails: offer.details!, applicationUserName: tag),
      );
      if (!opened) throw const StoreException('not opened');
    } on PlatformException catch (e) {
      throw StoreException(e.code);
    }
  }

  @override
  Future<void> restore({bool ask = false}) async {
    try {
      if (ask && StoreKind.here == StoreKind.apple) {
        // Backing out of Apple's password prompt still leaves what the phone knows.
        await _iap.getPlatformAddition<InAppPurchaseStoreKitPlatformAddition>().sync().catchError(
          (Object e) => debugPrint('App Store sync skipped: $e'),
        );
      }
      await _iap.restorePurchases();
    } on PlatformException catch (e) {
      throw StoreException(e.code);
    } on InAppPurchaseException catch (e) {
      throw StoreException(e.message);
    }
  }

  @override
  Future<void> finish(StorePurchase purchase) async {
    final details = purchase.details;
    // Safe to repeat: a finished one is left alone on both stores.
    if (details != null) await _iap.completePurchase(details);
  }

  @override
  Future<bool> manage(StoreKind store) async {
    if (store == StoreKind.apple && StoreKind.here == StoreKind.apple) {
      try {
        await _iap.getPlatformAddition<InAppPurchaseStoreKitPlatformAddition>().showManageSubscriptions();
        return true;
      } on PlatformException catch (e) {
        debugPrint('subscriptions sheet unavailable: ${e.code}');
      }
    }
    final appId = (await PackageInfo.fromPlatform()).packageName;
    return launchUrl(manageUrl(store, appId: appId), mode: LaunchMode.externalApplication);
  }

  @visibleForTesting
  static Uri manageUrl(StoreKind store, {required String appId}) => switch (store) {
    StoreKind.apple => Uri.parse('https://apps.apple.com/account/subscriptions'),
    StoreKind.google => Uri.https('play.google.com', '/store/account/subscriptions', {
      'sku': Plan.googleId,
      'package': appId,
    }),
  };
}

/// What the server made of a purchase.
enum PlanCheck { active, waiting, ended }

/// Why the server didn't accept a purchase.
enum PlanRefusal {
  /// Another Vaulty account has it, or it was bought for one.
  otherAccount,

  /// The store doesn't know it.
  invalid,

  /// No connection, or the store or server didn't answer. Worth trying again.
  unreachable,
}

class PlanRefused implements Exception {
  const PlanRefused(this.reason);
  final PlanRefusal reason;

  @override
  String toString() => 'PlanRefused(${reason.name})';
}

abstract interface class PlanServer {
  /// Checks a purchase with its store and gives the signed-in account its
  /// room. [restore] is true only for someone who asked for a purchase made on
  /// an account they no longer have.
  Future<PlanCheck> check(StorePurchase purchase, {required bool restore});
}

/// `checkPurchase` in functions/index.js.
class FirebasePlanServer implements PlanServer {
  const FirebasePlanServer();

  @override
  Future<PlanCheck> check(StorePurchase purchase, {required bool restore}) async {
    try {
      final answer = await ServerCall.call('checkPurchase', {
        'store': purchase.store.name,
        'purchase': purchase.proof,
        'restore': restore,
      });
      return switch (answer['status']) {
        'active' => PlanCheck.active,
        'pending' => PlanCheck.waiting,
        'ended' => PlanCheck.ended,
        _ => throw const PlanRefused(PlanRefusal.unreachable),
      };
    } on ServerError catch (e) {
      throw PlanRefused(refusalFor(e.status));
    }
  }

  @visibleForTesting
  static PlanRefusal refusalFor(String status) => switch (status) {
    'PERMISSION_DENIED' => PlanRefusal.otherAccount,
    'INVALID_ARGUMENT' => PlanRefusal.invalid,
    _ => PlanRefusal.unreachable,
  };
}
