// From lib/services/iap_service.dart (The Men's Diary v1.4.0), shown unmodified.

import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import 'diary_service.dart';

class IAPService {
  IAPService._();
  static final IAPService instance = IAPService._();

  static const String kUnlockEverything = 'unlock_everything';
  static const String kTip1 = 'tip_1';
  static const String kTip3 = 'tip_3';
  static const String kTip5 = 'tip_5';

  static const Set<String> _productIds = {
    kUnlockEverything,
    kTip1,
    kTip3,
    kTip5,
  };

  StreamSubscription<List<PurchaseDetails>>? _subscription;

  void start() {
    _subscription = InAppPurchase.instance.purchaseStream.listen(
      _onPurchaseUpdate,
      onError: (Object e) => debugPrint('[IAP] stream error: $e'),
    );
  }

  void dispose() {
    _subscription?.cancel();
    _subscription = null;
  }

  Future<ProductDetailsResponse> queryProducts() =>
      InAppPurchase.instance.queryProductDetails(_productIds);

  Future<void> buyProduct(ProductDetails details) async {
    final param = PurchaseParam(productDetails: details);
    if (details.id == kUnlockEverything) {
      await InAppPurchase.instance.buyNonConsumable(purchaseParam: param);
    } else {
      await InAppPurchase.instance.buyConsumable(purchaseParam: param);
    }
  }

  Future<void> restorePurchases() =>
      InAppPurchase.instance.restorePurchases();

  // ---------------------------------------------------------------------------
  // Internal
  // ---------------------------------------------------------------------------

  Future<void> _onPurchaseUpdate(List<PurchaseDetails> purchases) async {
    for (final purchase in purchases) {
      switch (purchase.status) {
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          final delivered = await _deliver(purchase);
          if (delivered && purchase.pendingCompletePurchase) {
            await InAppPurchase.instance.completePurchase(purchase);
          }
        case PurchaseStatus.error:
          debugPrint('[IAP] error: ${purchase.error}');
          if (purchase.pendingCompletePurchase) {
            await InAppPurchase.instance.completePurchase(purchase);
          }
        case PurchaseStatus.canceled:
        case PurchaseStatus.pending:
          break;
      }
    }
  }

  /// Delivers a completed purchase. Returns `false` if the user is not
  /// authenticated — the purchase stays unacknowledged so Google Play
  /// re-delivers it on the next app launch.
  Future<bool> _deliver(PurchaseDetails purchase) async {
    if (FirebaseAuth.instance.currentUser == null) {
      debugPrint('[IAP] no authenticated user — purchase will be '
          're-delivered on next launch');
      return false;
    }

    final id = purchase.productID;

    String purchaseType = 'consumable';
    int amountCents = 0;

    switch (id) {
      case kUnlockEverything:
        purchaseType = 'non_consumable';
        amountCents = 299;
        await DiaryService.unlockProgression();
      case kTip1:
        amountCents = 100;
      case kTip3:
        amountCents = 300;
      case kTip5:
        amountCents = 500;
      default:
        debugPrint('[IAP] unknown product: $id');
        return true; // unknown product — still complete so it doesn't retry
    }

    await DiaryService.recordPurchase(
      productId: id,
      purchaseType: purchaseType,
      amountCents: amountCents,
      transactionId: purchase.purchaseID,
    );
    return true;
  }
}
