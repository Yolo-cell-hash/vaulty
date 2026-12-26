import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:vaulty/screens/account_screen.dart';
import 'package:vaulty/screens/plan_screen.dart';
import 'package:vaulty/services/account_service.dart';
import 'package:vaulty/services/billing.dart';
import 'package:vaulty/services/item_sync.dart';
import 'package:vaulty/services/photo_server.dart';
import 'package:vaulty/services/photo_sync.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/state/account_state.dart';
import 'package:vaulty/state/plan_state.dart';
import 'package:vaulty/state/sync_state.dart';
import 'package:vaulty/theme/app_theme.dart';

/// The paid plan: what the stores say, what the server says, and what the
/// person sees. The server's own rules are tested in functions/test.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the app and the server agree', () {
    final server = File('functions/billing.js').readAsStringSync();

    test('on what the plan gives', () {
      expect(server, contains('PLUS_QUOTA = 10 * GIB'));
      expect(Plan.quotaBytes, 10 * 1024 * 1024 * 1024);
      expect(Plan.storage, '10 GB');
    });

    test('on the product ids', () {
      expect(server, contains('google: { ${Plan.googleId}: {'));
      for (final id in Plan.appleIds.keys) {
        expect(server, contains('$id: { quota'));
      }
    });

    test('on whose a purchase is', () {
      expect(accountTag('u1'), File('test/fixtures/account_tag_u1.txt').readAsStringSync().trim());
      expect(accountTag('u1'), isNot(accountTag('u2')));
    });

    test('on the app’s id', () {
      final android = File('android/app/build.gradle.kts').readAsStringSync();
      final id = RegExp(r'applicationId = "([^"]+)"').firstMatch(android)![1]!;
      expect(File('functions/.env.vaulty-e33af').readAsStringSync(), contains('STORE_APP_ID=$id\n'));
      expect(
        File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync(),
        contains('PRODUCT_BUNDLE_IDENTIFIER = $id;'),
      );
    });
  });

  test('the plan is off unless a build turns it on', () => expect(Billing.enabled, isFalse));

  group('reading the store', () {
    PurchaseDetails purchase(PurchaseStatus status, {String id = 'plus', String proof = 'token', String? error}) =>
        PurchaseDetails(
          productID: id,
          transactionDate: null,
          status: status,
          verificationData: PurchaseVerificationData(
            localVerificationData: '',
            serverVerificationData: proof,
            source: 'test',
          ),
        )..error = error == null ? null : IAPError(source: 'test', code: 'purchase_error', message: error);

    test('each outcome is told apart, and other products are ignored', () {
      StoreStatus? read(PurchaseDetails p) => DeviceStore.read(p)?.status;
      expect(read(purchase(PurchaseStatus.purchased)), StoreStatus.paid);
      expect(read(purchase(PurchaseStatus.restored, id: 'plus_yearly')), StoreStatus.paid);
      expect(read(purchase(PurchaseStatus.pending)), StoreStatus.waiting);
      expect(read(purchase(PurchaseStatus.canceled, id: '', proof: '')), StoreStatus.canceled);
      expect(read(purchase(PurchaseStatus.error, id: '', proof: '')), StoreStatus.failed);
      expect(
        read(purchase(PurchaseStatus.error, id: '', proof: '', error: 'BillingResponse.itemAlreadyOwned')),
        StoreStatus.owned,
      );
      // Google can report success with nothing bought.
      expect(read(purchase(PurchaseStatus.purchased, id: '', proof: '')), StoreStatus.failed);
      expect(read(purchase(PurchaseStatus.purchased, id: 'coins')), isNull);
    });

    test('Google’s base plans become the two prices, and discounts are left out', () {
      SubscriptionOfferDetailsWrapper offer(String base, String price, int micros, {String? offerId}) =>
          SubscriptionOfferDetailsWrapper(
            basePlanId: base,
            offerId: offerId,
            offerTags: const [],
            offerIdToken: '$base-${offerId ?? 'base'}',
            pricingPhases: [
              PricingPhaseWrapper(
                billingCycleCount: 0,
                billingPeriod: 'P1M',
                formattedPrice: price,
                priceAmountMicros: micros,
                priceCurrencyCode: 'INR',
                recurrenceMode: RecurrenceMode.infiniteRecurring,
              ),
            ],
          );
      final products = GooglePlayProductDetails.fromProductDetails(
        ProductDetailsWrapper(
          description: '',
          name: 'Plus',
          productId: 'plus',
          productType: ProductType.subs,
          title: 'Plus',
          subscriptionOfferDetails: [
            offer('yearly', '₹10.00', 10000000, offerId: 'intro'),
            offer('yearly', '₹799.00', 799000000),
            offer('monthly', '₹99.00', 99000000),
            offer('weekly', '₹30.00', 30000000),
          ],
        ),
      );
      final offers = DeviceStore.pick(products);
      expect(offers.map((o) => (o.period, o.price)), [(PlanPeriod.monthly, '₹99.00'), (PlanPeriod.yearly, '₹799.00')]);
      expect((offers.last.details! as GooglePlayProductDetails).offerToken, 'yearly-base');
      expect(yearlySaving(offers.first, offers.last), 32);
    });

    test('the App Store’s two products become the two prices', () {
      ProductDetails product(String id, String price, double raw) =>
          ProductDetails(id: id, title: '', description: '', price: price, rawPrice: raw, currencyCode: 'USD');
      final offers = DeviceStore.pick([
        product('plus_yearly', r'$19.99', 19.99),
        product('plus_monthly', r'$1.99', 1.99),
        product('other', r'$5.00', 5),
      ]);
      expect(offers.map((o) => (o.period, o.price)), [(PlanPeriod.monthly, r'$1.99'), (PlanPeriod.yearly, r'$19.99')]);
    });

    test('a year that isn’t cheaper claims no saving', () {
      const month = PlanOffer(period: PlanPeriod.monthly, price: '1', amount: 1);
      expect(yearlySaving(month, const PlanOffer(period: PlanPeriod.yearly, price: '12', amount: 12)), isNull);
      expect(yearlySaving(null, const PlanOffer(period: PlanPeriod.yearly, price: '12', amount: 12)), isNull);
    });

    test('managing a plan opens the store that sold it', () {
      expect(
        DeviceStore.manageUrl(StoreKind.google, appId: 'com.example').toString(),
        'https://play.google.com/store/account/subscriptions?sku=plus&package=com.example',
      );
      expect(DeviceStore.manageUrl(StoreKind.apple, appId: 'x').host, 'apps.apple.com');
    });

    test('the server’s refusals are told apart', () {
      expect(FirebasePlanServer.refusalFor('PERMISSION_DENIED'), PlanRefusal.otherAccount);
      expect(FirebasePlanServer.refusalFor('INVALID_ARGUMENT'), PlanRefusal.invalid);
      for (final status in ['UNAVAILABLE', 'INTERNAL', 'UNAUTHENTICATED', 'UNREACHABLE']) {
        expect(FirebasePlanServer.refusalFor(status), PlanRefusal.unreachable, reason: status);
      }
    });
  });

  test('an account’s record is read, whatever is missing from it', () {
    expect(StorageUse.read(null).bytes, 0);
    expect(StorageUse.read(const {'bytes': 5}).planQuota, isNull);
    expect(storageUsed(const StorageUse(PhotoSync.defaultQuota ~/ 2)), .5);
    final paid = StorageUse.read({
      'bytes': 1024,
      'quota': Plan.quotaBytes,
      'plan': {
        'store': 'google',
        'period': 'yearly',
        'active': true,
        'until': Timestamp.fromDate(DateTime(2027, 1, 5, 12)),
        'renews': null,
      },
    });
    expect(storageUsed(paid), 1024 / Plan.quotaBytes);
    expect(paid.plan!.active, isTrue);
    expect(paid.plan!.period, PlanPeriod.yearly);
    expect(paid.plan!.renews, isNull);
    expect(planLine(paid.plan!), 'Paid until 5 January 2027');
    expect(
      StorageUse.read(const {
        'plan': {'store': 'other'},
      }).plan,
      isNull,
    );
  });

  group('buying', () {
    late _Store store;
    late _Server server;
    late _Use use;
    late _Sync sync;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      initialSettings = const AppSettings(onboarded: true, name: 'Sam');
      Billing.enabledForTesting = true;
      Billing.store = store = _Store();
      Billing.server = server = _Server();
      ItemSyncNotifier.photoServer = use = _Use();
      AccountNotifier.auth = _Auth();
      sync = _Sync();
      addTearDown(() {
        Billing.enabledForTesting = false;
        Billing.store = DeviceStore();
        Billing.server = const FirebasePlanServer();
        ItemSyncNotifier.photoServer = const FirebasePhotoServer();
        AccountNotifier.auth = const FirebaseAccountAuth();
      });
    });

    Future<ProviderContainer> start() async {
      final container = ProviderContainer(overrides: [itemSyncProvider.overrideWith(() => sync)]);
      addTearDown(container.dispose);
      await container.read(accountProvider.future);
      container.listen(planProvider, (_, _) {});
      container.listen(roomProvider, (_, _) {});
      await pumpEventQueue();
      return container;
    }

    const yearly = PlanOffer(period: PlanPeriod.yearly, price: '₹799.00', amount: 799);
    const paid = StorePurchase(status: StoreStatus.paid, store: StoreKind.google, proof: 't1');

    test('a purchase goes to the server first, then is finished', () async {
      final c = await start();
      store.onBuy = () => store.send([paid]);
      expect(await c.read(planProvider.notifier).buy(yearly), PlanOutcome.active);
      expect(store.tags, [accountTag('u1')]);
      expect(server.asked, [('t1', false)]);
      expect(store.finished, ['t1']);
      expect(c.read(planProvider), PlanStep.idle);
    });

    test('closing the store’s sheet changes nothing', () async {
      final c = await start();
      store.onBuy = () => store.send(const [StorePurchase(status: StoreStatus.canceled, store: StoreKind.google)]);
      expect(await c.read(planProvider.notifier).buy(yearly), PlanOutcome.canceled);
      expect(server.asked, isEmpty);
      expect(c.read(planProvider), PlanStep.idle);
    });

    test('a payment that needs approval waits, then turns on by itself', () async {
      final c = await start();
      store.onBuy = () => store.send(const [StorePurchase(status: StoreStatus.waiting, store: StoreKind.google)]);
      expect(await c.read(planProvider.notifier).buy(yearly), PlanOutcome.waiting);
      expect(c.read(planProvider), PlanStep.waiting);
      store.send([paid]);
      await pumpEventQueue();
      expect(c.read(planProvider), PlanStep.idle);
      expect(store.finished, ['t1']);
    });

    test('paid but the server can’t be reached: kept unfinished, and tried again', () async {
      final before = PlanNotifier.retries;
      PlanNotifier.retries = const [Duration(milliseconds: 20)];
      addTearDown(() => PlanNotifier.retries = before);
      final c = await start();
      server.fail = PlanRefusal.unreachable;
      store.onBuy = () => store.send([paid]);
      expect(await c.read(planProvider.notifier).buy(yearly), PlanOutcome.unconfirmed);
      expect(store.finished, isEmpty);
      server.fail = null;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(server.asked, [('t1', false), ('t1', false)]);
      expect(store.finished, ['t1']);
    });

    test('a purchase the server refuses is never marked finished in the store', () async {
      final c = await start();
      store.onBuy = () => store.send([paid]);
      server.fail = PlanRefusal.invalid;
      expect(await c.read(planProvider.notifier).buy(yearly), PlanOutcome.failed);
      server.fail = PlanRefusal.otherAccount;
      expect(await c.read(planProvider.notifier).buy(yearly), PlanOutcome.otherAccount);
      expect(store.finished, isEmpty);
    });

    test('the store failing to open says so', () async {
      final c = await start();
      store.onBuy = () => throw const StoreException('billing_unavailable');
      expect(await c.read(planProvider.notifier).buy(yearly), PlanOutcome.failed);
      expect(c.read(planProvider), PlanStep.idle);
    });

    test('a plan this store account already has is looked up instead', () async {
      final c = await start();
      store.owned = [paid];
      store.onBuy = () => store.send(const [StorePurchase(status: StoreStatus.owned, store: StoreKind.google)]);
      expect(await c.read(planProvider.notifier).buy(yearly), PlanOutcome.active);
      expect(server.asked, [('t1', true)]);
      // And Apple's version of the same.
      server.asked.clear();
      store.onBuy = () => throw const StoreException('storekit_duplicate_product_object');
      expect(await c.read(planProvider.notifier).buy(yearly), PlanOutcome.active);
      expect(server.asked, [('t1', true)]);
    });

    test('restoring: found, ended, or nothing there', () async {
      final c = await start();
      expect(await c.read(planProvider.notifier).restore(), PlanOutcome.nothing);
      store.owned = [paid];
      expect(await c.read(planProvider.notifier).restore(), PlanOutcome.active);
      expect(server.asked, [('t1', true)]);
      expect(store.asks, [false, true, true], reason: 'quietly at launch, then as asked');
      server.answer = PlanCheck.ended;
      expect(await c.read(planProvider.notifier).restore(), PlanOutcome.nothing);
    });

    void restorePatience(Duration patience) {
      final before = PlanNotifier.restorePatience;
      PlanNotifier.restorePatience = patience;
      addTearDown(() => PlanNotifier.restorePatience = before);
    }

    test('restoring waits for the server once the store has found something', () async {
      restorePatience(const Duration(milliseconds: 20));
      final c = await start();
      store.owned = [paid];
      server.hold = Completer();
      PlanOutcome? outcome;
      final done = c.read(planProvider.notifier).restore().then((o) => outcome = o);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(outcome, isNull, reason: 'not “nothing to restore” while it’s being checked');
      expect(c.read(planProvider), PlanStep.confirming);
      server.hold!.complete();
      await done;
      expect(outcome, PlanOutcome.active);
    });

    test('a store that never answers has nothing to restore', () async {
      restorePatience(const Duration(milliseconds: 20));
      final c = await start();
      store.silent = true;
      expect(await c.read(planProvider.notifier).restore(), PlanOutcome.nothing);
      expect(c.read(planProvider), PlanStep.idle);
    });

    test('an empty list from the store doesn’t end a purchase', () async {
      final c = await start();
      PlanOutcome? outcome;
      store.onBuy = () => store.send(const []);
      final done = c.read(planProvider.notifier).buy(yearly).then((o) => outcome = o);
      await pumpEventQueue();
      expect(outcome, isNull);
      expect(c.read(planProvider), PlanStep.asking);
      store.send([paid]);
      await done;
      expect(outcome, PlanOutcome.active);
    });

    test('what the look at launch finds isn’t the answer to a restore', () async {
      store.gate = Completer();
      final c = await start();
      final restored = c.read(planProvider.notifier).restore();
      await pumpEventQueue();
      expect(store.asks, [false], reason: 'waits for the one at launch');
      store.gate!.complete();
      // Nothing at launch; the App Store finds it once it has asked again.
      store.ownedAfterAsking = [paid];
      expect(await restored, PlanOutcome.active);
      expect(store.asks, [false, true]);
      expect(server.asked, [('t1', true)]);
    });

    group('a look at launch slower than anyone waits for', () {
      late Completer<void> launch;

      setUp(() {
        final before = PlanNotifier.launchPatience;
        PlanNotifier.launchPatience = const Duration(milliseconds: 20);
        addTearDown(() => PlanNotifier.launchPatience = before);
        launch = store.gate = Completer();
      });

      test('doesn’t end a restore with its own empty list', () async {
        final c = await start();
        final own = store.gate = Completer();
        PlanOutcome? outcome;
        final done = c.read(planProvider.notifier).restore().then((o) => outcome = o);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(store.asks, [false, true], reason: 'stopped waiting for the one at launch');
        launch.complete();
        await pumpEventQueue();
        expect(outcome, isNull);
        expect(c.read(planProvider), PlanStep.asking);
        store.ownedAfterAsking = [paid];
        own.complete();
        await done;
        expect(outcome, PlanOutcome.active);
        expect(server.asked, [('t1', true)]);
      });

      test('nor when the list comes long after the look returned', () async {
        store.gate = null;
        final late = store.delivery = Completer();
        final c = await start();
        final own = store.delivery = Completer();
        PlanOutcome? outcome;
        final done = c.read(planProvider.notifier).restore().then((o) => outcome = o);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(store.asks, [false, true]);
        late.complete();
        await pumpEventQueue();
        expect(outcome, isNull);
        store.ownedAfterAsking = [paid];
        own.complete();
        await done;
        expect(outcome, PlanOutcome.active);
        expect(server.asked, [('t1', true)]);
      });

      test('nor keeps two empty lists from meaning there’s nothing', () async {
        store.gate = null;
        final late = store.delivery = Completer();
        final c = await start();
        final own = store.delivery = Completer();
        PlanOutcome? outcome;
        final done = c.read(planProvider.notifier).restore().then((o) => outcome = o);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        own.complete();
        await pumpEventQueue();
        expect(outcome, isNull, reason: 'whose list it was isn’t known until both are in');
        late.complete();
        await done;
        expect(outcome, PlanOutcome.nothing);
      });

      test('nor keeps one that found nothing from ending', () async {
        restorePatience(const Duration(milliseconds: 20));
        final c = await start();
        store.gate = null;
        expect(await c.read(planProvider.notifier).restore(), PlanOutcome.nothing);
        launch.complete();
        await pumpEventQueue();
        expect(await c.read(planProvider.notifier).restore(), PlanOutcome.nothing);
        expect(c.read(planProvider), PlanStep.idle);
      });
    });

    test('a restore the server missed is still a restore when it’s tried again', () async {
      final before = PlanNotifier.retries;
      PlanNotifier.retries = const [Duration(milliseconds: 20)];
      addTearDown(() => PlanNotifier.retries = before);
      final c = await start();
      server.fail = PlanRefusal.unreachable;
      store.owned = [paid];
      expect(await c.read(planProvider.notifier).restore(), PlanOutcome.unconfirmed);
      server.fail = null;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(server.asked, [('t1', true), ('t1', true)]);
      expect(store.finished, ['t1']);
    });

    test('“already owned” with nobody waiting doesn’t make the next purchase a restore', () async {
      await start();
      store.send(const [StorePurchase(status: StoreStatus.owned, store: StoreKind.google)]);
      await pumpEventQueue();
      expect(store.asks, [false, false]);
      store.send([paid]);
      await pumpEventQueue();
      expect(server.asked, [('t1', false)]);
    });

    test('an answer for the last account ends nothing for the next one', () async {
      final auth = AccountNotifier.auth = _Auth();
      final c = await start();
      store.onBuy = () => store.send([paid]);
      final hold = server.hold = Completer();
      final first = c.read(planProvider.notifier).buy(yearly);
      await pumpEventQueue();
      auth.uid = 'u2';
      c.invalidate(accountProvider);
      await c.read(accountProvider.future);
      await pumpEventQueue();
      expect(await first, PlanOutcome.canceled);

      server.hold = null;
      store.onBuy = null;
      PlanOutcome? outcome;
      final second = c.read(planProvider.notifier).buy(yearly).then((o) => outcome = o);
      await pumpEventQueue();
      expect(store.tags, [accountTag('u1'), accountTag('u2')]);
      hold.complete();
      await pumpEventQueue();
      expect(outcome, isNull);
      expect(c.read(planProvider), PlanStep.asking);
      store.send(const [StorePurchase(status: StoreStatus.canceled, store: StoreKind.google)]);
      await second;
      expect(outcome, PlanOutcome.canceled);
    });

    test('at launch, a purchase the server never heard of is sent, without taking another account’s', () async {
      store.owned = [paid];
      await start();
      expect(server.asked, [('t1', false)]);
      expect(store.finished, ['t1']);
    });

    test('signed out, the store is left alone', () async {
      AccountNotifier.auth = _Auth(signedIn: false);
      store.owned = [paid];
      final c = await start();
      expect(store.asks, isEmpty);
      expect(await c.read(planProvider.notifier).buy(yearly), PlanOutcome.canceled);
    });

    test('more room sends the photos that were waiting', () async {
      await start();
      expect(sync.nows, 0);
      use.now.add(const StorageUse(PhotoSync.defaultQuota, planQuota: Plan.quotaBytes));
      await pumpEventQueue();
      expect(sync.nows, 1);
      use.now.add(const StorageUse(PhotoSync.defaultQuota + 5, planQuota: Plan.quotaBytes));
      await pumpEventQueue();
      expect(sync.nows, 1);
    });

    group('the screen', () {
      Future<void> open(WidgetTester tester, {Widget home = const PlanScreen(), double text = 1}) async {
        tester.view.physicalSize = const Size(412, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [itemSyncProvider.overrideWith(() => sync)],
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              builder: (context, child) =>
                  MediaQuery.withClampedTextScaling(minScaleFactor: text, maxScaleFactor: text, child: child!),
              home: home,
            ),
          ),
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
      }

      testWidgets('says what it gives and what it costs before anyone pays', (tester) async {
        await open(tester);
        expect(find.textContaining('10 GB for your photos'), findsOneWidget);
        expect(find.textContaining('40 times the room you have now'), findsOneWidget);
        expect(find.text('₹799.00 a year'), findsOneWidget);
        expect(find.text('Yearly, 32% less than paying monthly'), findsOneWidget);
        expect(find.text('₹99.00 a month'), findsOneWidget);
        expect(find.textContaining('₹799.00 a year, charged to your Google Play account. It renews'), findsOneWidget);
        expect(find.text('Restore purchases'), findsOneWidget);
        expect(find.text('Terms of use'), findsOneWidget);
        expect(find.text('Privacy policy'), findsOneWidget);
        await tester.tap(find.text('₹99.00 a month'));
        await tester.pump();
        expect(find.textContaining('₹99.00 a month, charged to'), findsOneWidget);
      });

      testWidgets('buys the picked price and shows the plan once the server says so', (tester) async {
        await open(tester);
        await tester.tap(find.text('₹99.00 a month'));
        await tester.pump();
        store.onBuy = () => store.send([paid]);
        await tester.tap(find.text('Subscribe'));
        await tester.pump();
        await tester.pump();
        expect(store.bought, [PlanPeriod.monthly]);
        use.now.add(
          StorageUse(
            5,
            planQuota: Plan.quotaBytes,
            plan: PlanStatus(store: StoreKind.google, active: true, until: DateTime(2027, 1, 23), renews: true),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('Renews on 23 January 2027'), findsOneWidget);
        expect(find.text('Manage or cancel'), findsOneWidget);
        expect(find.text('Subscribe'), findsNothing);
        await tester.tap(find.text('Manage or cancel'));
        await tester.pump();
        expect(store.managed, [StoreKind.google]);
        await tester.pump(const Duration(seconds: 5));
      });

      testWidgets('no prices: offline can try again, and a country without it says so', (tester) async {
        store.offersFail = true;
        await open(tester);
        expect(find.textContaining('Couldn’t get prices from Google Play'), findsOneWidget);
        expect(find.text('Subscribe'), findsNothing);
        store
          ..offersFail = false
          ..forSale = const [];
        await tester.tap(find.text('Try again'));
        await tester.pump();
        await tester.pump();
        expect(find.textContaining('isn’t in Google Play for your country yet'), findsOneWidget);
      });

      testWidgets('an ended plan says the photos are safe, and sells it again', (tester) async {
        use.first = StorageUse(
          2 * PhotoSync.defaultQuota,
          plan: PlanStatus(store: StoreKind.apple, active: false, until: DateTime(2026, 12, 1)),
        );
        await open(tester);
        expect(find.textContaining('ended on 1 December 2026. Your photos are safe'), findsOneWidget);
        expect(find.text('Subscribe'), findsOneWidget);
      });

      testWidgets('fits at twice the text size', (tester) async {
        await open(tester, text: 2);
        expect(tester.takeException(), isNull);
      });

      testWidgets('is reached from Account, which shows the plan', (tester) async {
        await open(tester, home: const AccountScreen());
        expect(find.text('Get more room'), findsOneWidget);
        await tester.tap(find.text('Get more room'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(PlanScreen), findsOneWidget);
      });

      testWidgets('Account hides it while the plan is off', (tester) async {
        Billing.enabledForTesting = false;
        await open(tester, home: const AccountScreen());
        expect(find.text('Get more room'), findsNothing);
      });

      testWidgets('deleting an account that pays says the store has to cancel it', (tester) async {
        use.first = StorageUse(
          5,
          planQuota: Plan.quotaBytes,
          plan: PlanStatus(store: StoreKind.google, active: true, until: DateTime(2027, 1, 23), renews: true),
        );
        await open(tester, home: const AccountScreen());
        expect(find.text('Renews on 23 January 2027'), findsOneWidget);
        await tester.ensureVisible(find.text('Delete account'));
        await tester.tap(find.text('Delete account'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.textContaining('It doesn’t cancel Vaulty Plus: do that in Google Play'), findsOneWidget);
      });

      Future<void> askToDelete(WidgetTester tester) async {
        await open(tester, home: const AccountScreen());
        await tester.ensureVisible(find.text('Delete account'));
        await tester.tap(find.text('Delete account'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.textContaining('This can’t be undone.'), findsOneWidget);
      }

      testWidgets('deleting before the plan is known says it for anyone who might pay', (tester) async {
        use.silent = true;
        await askToDelete(tester);
        expect(
          find.textContaining('If you pay for Vaulty Plus, this doesn’t cancel it: do that in Google Play or the App'),
          findsOneWidget,
        );
      });

      testWidgets('deleting a free account says nothing about paying', (tester) async {
        await askToDelete(tester);
        expect(find.textContaining('Vaulty Plus, this'), findsNothing);
        expect(find.textContaining('charging'), findsNothing);
      });

      testWidgets('nor while there’s no plan to pay for', (tester) async {
        Billing.enabledForTesting = false;
        use.silent = true;
        await askToDelete(tester);
        expect(find.textContaining('charging'), findsNothing);
      });
    });
  });
}

class _Store implements PlanStore {
  final _events = StreamController<List<StorePurchase>>.broadcast();
  void Function()? onBuy;
  List<StorePurchase> owned = const [];

  /// Found only once the App Store has asked for a password.
  List<StorePurchase>? ownedAfterAsking;

  /// Holds back every answer to [restore] until it completes, or for good.
  Completer<void>? gate;

  /// Holds back only the list, as Apple's plugin does: [restore] has returned.
  Completer<void>? delivery;
  bool silent = false;
  bool offersFail = false;
  List<PlanOffer> forSale = const [
    PlanOffer(period: PlanPeriod.monthly, price: '₹99.00', amount: 99),
    PlanOffer(period: PlanPeriod.yearly, price: '₹799.00', amount: 799),
  ];
  final tags = <String>[], finished = <String>[], asks = <bool>[];
  final bought = <PlanPeriod>[], managed = <StoreKind>[];

  void send(List<StorePurchase> all) => _events.add(all);

  @override
  Stream<List<StorePurchase>> get purchases => _events.stream;

  @override
  Future<List<PlanOffer>> offers() async => offersFail ? throw const StoreException('offline') : forSale;

  @override
  Future<void> buy(PlanOffer offer, {required String tag}) async {
    tags.add(tag);
    bought.add(offer.period);
    onBuy?.call();
  }

  @override
  Future<void> restore({bool ask = false}) async {
    asks.add(ask);
    final delivered = delivery;
    await gate?.future;
    if (silent) return;
    void list() => send(ask ? ownedAfterAsking ?? owned : owned);
    delivered == null ? list() : unawaited(delivered.future.then((_) => list()));
  }

  @override
  Future<void> finish(StorePurchase purchase) async => finished.add(purchase.proof);

  @override
  Future<bool> manage(StoreKind store) async {
    managed.add(store);
    return true;
  }
}

class _Server implements PlanServer {
  final asked = <(String, bool)>[];
  PlanCheck answer = PlanCheck.active;
  PlanRefusal? fail;

  /// Holds back the answer until it completes.
  Completer<void>? hold;

  @override
  Future<PlanCheck> check(StorePurchase purchase, {required bool restore}) async {
    asked.add((purchase.proof, restore));
    await hold?.future;
    if (fail case final reason?) throw PlanRefused(reason);
    return answer;
  }
}

/// Only what the server counts; nothing here sends photos.
class _Use implements PhotoServer {
  StorageUse first = const StorageUse(PhotoSync.defaultQuota ~/ 4);
  final now = StreamController<StorageUse>.broadcast();

  /// The server hasn't said anything yet.
  bool silent = false;

  @override
  Stream<StorageUse> watchUsage(String uid) async* {
    if (!silent) yield first;
    yield* now.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Auth implements AccountAuth {
  _Auth({this.signedIn = true});
  final bool signedIn;
  String uid = 'u1';

  @override
  Future<Account?> current() async =>
      signedIn ? Account(uid: uid, method: SignInMethod.google, email: 'sam@example.com') : null;

  @override
  Stream<void> ended() => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sync extends ItemSyncNotifier {
  int nows = 0;

  @override
  SyncStatus build() => const SyncStatus();

  @override
  void soon() {}

  @override
  Future<SyncResult?> now() async {
    nows++;
    return null;
  }
}
