import 'dart:typed_data';

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import '../access/context_access_policy.dart';

/// POS tender methods supported in single and split/mixed checkouts.
enum PosTenderMethod {
  cash('cash'),
  softposNfc('softpos_nfc'),
  qrInstant('qr_instant'),
  paymentLink('payment_link');

  final String wireName;
  const PosTenderMethod(this.wireName);

  PaymentMethod toCorePaymentMethod() => switch (this) {
        PosTenderMethod.cash => PaymentMethod.cash,
        PosTenderMethod.softposNfc => PaymentMethod.nfcTapToPay,
        PosTenderMethod.qrInstant => PaymentMethod.qrInstant,
        PosTenderMethod.paymentLink => PaymentMethod.paymentLink,
      };

  static PosTenderMethod parse(String raw) => PosTenderMethod.values.firstWhere(
        (v) => v.wireName == raw || v.name == raw || (raw == 'nfc_tap_to_pay' && v == PosTenderMethod.softposNfc),
        orElse: () => throw DomainError('INVALID_TENDER_METHOD', 'Unknown PosTenderMethod: $raw'),
      );
}

enum DiscountKind { percentBps, fixedMinor }

/// Line-level or order-level discount specification.
@immutable
final class PosDiscount {
  final DiscountKind kind;
  final int value;
  final String? reason;

  PosDiscount({
    required this.kind,
    required this.value,
    this.reason,
  }) {
    assertDomain(value >= 0, 'INVALID_DISCOUNT', 'Discount value must be >= 0');
    if (kind == DiscountKind.percentBps) {
      assertDomain(value <= 10000, 'INVALID_DISCOUNT', 'Percentage discount cannot exceed 10000 bps (100%)');
    }
  }

  factory PosDiscount.percentBps(int bps, {String? reason}) => PosDiscount(
        kind: DiscountKind.percentBps,
        value: bps,
        reason: reason,
      );

  factory PosDiscount.fixedMinor(int amountMinor, {String? reason}) => PosDiscount(
        kind: DiscountKind.fixedMinor,
        value: amountMinor,
        reason: reason,
      );

  int computeMinor(int baseMinor) {
    assertDomain(baseMinor >= 0, 'INVALID_AMOUNT', 'Discount base must be >= 0');
    if (baseMinor == 0 || value == 0) return 0;
    return switch (kind) {
      DiscountKind.percentBps => ((baseMinor * value) ~/ 10000).clamp(0, baseMinor),
      DiscountKind.fixedMinor => value.clamp(0, baseMinor),
    };
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'kind': kind.name,
        'value': value,
        'reason': reason,
      };
}

/// Cryptographically signed supervisor approval token for over-limit discounts or refunds.
@immutable
final class SupervisorOverrideToken {
  final String overrideId;
  final String supervisorId;
  final String cashierId;
  final int maxApprovedDiscountBps;
  final String reason;
  final String issuedAt;
  final String expiresAt;
  final EnvelopeSignature signature;

  const SupervisorOverrideToken({
    required this.overrideId,
    required this.supervisorId,
    required this.cashierId,
    required this.maxApprovedDiscountBps,
    required this.reason,
    required this.issuedAt,
    required this.expiresAt,
    required this.signature,
  });

  String signingMessage() => CanonicalJson.encode(<String, Object?>{
        'type': 'supervisor_override_v1',
        'overrideId': overrideId,
        'supervisorId': supervisorId,
        'cashierId': cashierId,
        'maxApprovedDiscountBps': maxApprovedDiscountBps,
        'reason': reason,
        'issuedAt': issuedAt,
        'expiresAt': expiresAt,
      });

  static Future<SupervisorOverrideToken> issue({
    required String overrideId,
    required String supervisorId,
    required String cashierId,
    required int maxApprovedDiscountBps,
    required String reason,
    required DateTime issuedAt,
    required DateTime expiresAt,
    required EnvelopeSigner signer,
  }) async {
    assertDomain(overrideId.trim().isNotEmpty, 'INVALID_OVERRIDE', 'overrideId is required');
    assertDomain(supervisorId.trim().isNotEmpty, 'INVALID_OVERRIDE', 'supervisorId is required');
    assertDomain(cashierId.trim().isNotEmpty, 'INVALID_OVERRIDE', 'cashierId is required');
    assertDomain(
      maxApprovedDiscountBps >= 0 && maxApprovedDiscountBps <= 10000,
      'INVALID_OVERRIDE',
      'maxApprovedDiscountBps must be in 0..10000',
    );
    assertDomain(reason.trim().isNotEmpty, 'INVALID_OVERRIDE', 'Override reason is required');
    assertDomain(expiresAt.isAfter(issuedAt), 'INVALID_OVERRIDE', 'expiresAt must be after issuedAt');

    final issuedIso = issuedAt.toUtc().toIso8601String();
    final expiresIso = expiresAt.toUtc().toIso8601String();
    final msg = CanonicalJson.encode(<String, Object?>{
      'type': 'supervisor_override_v1',
      'overrideId': overrideId.trim(),
      'supervisorId': supervisorId.trim(),
      'cashierId': cashierId.trim(),
      'maxApprovedDiscountBps': maxApprovedDiscountBps,
      'reason': reason.trim(),
      'issuedAt': issuedIso,
      'expiresAt': expiresIso,
    });
    final sig = await signer.sign(msg);
    return SupervisorOverrideToken(
      overrideId: overrideId.trim(),
      supervisorId: supervisorId.trim(),
      cashierId: cashierId.trim(),
      maxApprovedDiscountBps: maxApprovedDiscountBps,
      reason: reason.trim(),
      issuedAt: issuedIso,
      expiresAt: expiresIso,
      signature: sig,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'overrideId': overrideId,
        'supervisorId': supervisorId,
        'cashierId': cashierId,
        'maxApprovedDiscountBps': maxApprovedDiscountBps,
        'reason': reason,
        'issuedAt': issuedAt,
        'expiresAt': expiresAt,
        'signature': signature.toJson(),
      };
}

/// Commercial policy rules for POS checkout and refunds.
@immutable
final class PosCommercePolicy {
  /// Maximum effective discount (in basis points, e.g. 1000 = 10.00%) a cashier may grant without supervisor override.
  final int maxCashierDiscountBps;

  /// Default VAT/tax rate in basis points (e.g. 2000 = 20% Ukrainian VAT).
  final int defaultTaxBps;

  /// Whether refunds always require a [SupervisorOverrideToken].
  final bool requireSupervisorForRefund;

  const PosCommercePolicy({
    this.maxCashierDiscountBps = 1000,
    this.defaultTaxBps = 2000,
    this.requireSupervisorForRefund = false,
  });
}

@immutable
final class PosCartLineRequest {
  final String itemId;
  final String nodeId;
  final double quantity;
  final int unitPriceMinor;
  final PosDiscount? discount;
  final int? taxBps;
  final String? reservationId;
  final String? label;

  PosCartLineRequest({
    required this.itemId,
    required this.nodeId,
    required this.quantity,
    required this.unitPriceMinor,
    this.discount,
    this.taxBps,
    this.reservationId,
    this.label,
  }) {
    assertPositiveQuantity(quantity);
    assertNonNegativeMinor(unitPriceMinor, 'unitPriceMinor');
    if (taxBps != null) {
      assertDomain(taxBps! >= 0 && taxBps! <= 10000, 'INVALID_TAX_BPS', 'taxBps must be in 0..10000');
    }
  }
}

@immutable
final class PosTenderInput {
  final PosTenderMethod method;
  final int amountMinor;
  final String? reference;

  PosTenderInput({
    required this.method,
    required this.amountMinor,
    this.reference,
  }) {
    assertPositiveMinor(amountMinor, 'tender.amountMinor');
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'method': method.wireName,
        'amountMinor': amountMinor,
        'reference': reference,
      };
}

@immutable
final class PosCalculatedLine {
  final PosCartLineRequest request;
  final int grossMinor;
  final int lineDiscountMinor;
  final int allocatedOrderDiscountMinor;
  final int taxableMinor;
  final int taxBps;
  final int taxMinor;
  final int netLineTotalMinor;

  const PosCalculatedLine({
    required this.request,
    required this.grossMinor,
    required this.lineDiscountMinor,
    required this.allocatedOrderDiscountMinor,
    required this.taxableMinor,
    required this.taxBps,
    required this.taxMinor,
    required this.netLineTotalMinor,
  });

  int get totalDiscountMinor => lineDiscountMinor + allocatedOrderDiscountMinor;

  /// Effective net unit price (excluding tax) passed into [InventoryEngine.addSaleItem]
  /// using `.floor()` so integer rounding never exceeds `netLineTotalMinor`.
  int get effectivePreTaxUnitPriceMinor =>
      request.quantity > 0 ? (taxableMinor / request.quantity).floor() : 0;
}

@immutable
final class PosTotalsBreakdown {
  final List<PosCalculatedLine> lines;
  final int grossMinor;
  final int lineDiscountMinor;
  final int orderDiscountMinor;
  final int totalDiscountMinor;
  final int effectiveDiscountBps;
  final int taxableMinor;
  final int taxMinor;
  final int netTotalMinor;

  PosTotalsBreakdown({
    required List<PosCalculatedLine> lines,
    required this.grossMinor,
    required this.lineDiscountMinor,
    required this.orderDiscountMinor,
    required this.totalDiscountMinor,
    required this.effectiveDiscountBps,
    required this.taxableMinor,
    required this.taxMinor,
    required this.netTotalMinor,
  }) : lines = List<PosCalculatedLine>.unmodifiable(lines);

  Map<String, Object?> toJson() => <String, Object?>{
        'grossMinor': grossMinor,
        'lineDiscountMinor': lineDiscountMinor,
        'orderDiscountMinor': orderDiscountMinor,
        'totalDiscountMinor': totalDiscountMinor,
        'effectiveDiscountBps': effectiveDiscountBps,
        'taxableMinor': taxableMinor,
        'taxMinor': taxMinor,
        'netTotalMinor': netTotalMinor,
      };
}

@immutable
final class PosCapturedTender {
  final PosTenderMethod method;
  final int tenderedMinor;
  final int appliedMinor;
  final String paymentId;
  final String providerRef;
  final String? cardLast4;
  final String? cardScheme;
  final String? authCode;
  final String? qrUri;

  const PosCapturedTender({
    required this.method,
    required this.tenderedMinor,
    required this.appliedMinor,
    required this.paymentId,
    required this.providerRef,
    this.cardLast4,
    this.cardScheme,
    this.authCode,
    this.qrUri,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'method': method.wireName,
        'tenderedMinor': tenderedMinor,
        'appliedMinor': appliedMinor,
        'paymentId': paymentId,
        'providerRef': providerRef,
        'cardLast4': cardLast4,
        'cardScheme': cardScheme,
        'authCode': authCode,
        'qrUri': qrUri,
      };
}

/// Ukrainian ПРРО / e-Receipt document (online or offline blackout queue).
@immutable
final class PrroFiscalReceipt {
  final String type;
  final String saleId;
  final String fiscalNumber;
  final String fiscalSignature;
  final String taxQrUri;
  final Map<String, Object?> eReceiptPayload;
  final int totalMinor;
  final String currency;
  final bool offlineMode;
  final bool queuedOffline;
  final String issuedAt;

  PrroFiscalReceipt({
    this.type = 'prro_sale_receipt',
    required this.saleId,
    required this.fiscalNumber,
    required this.fiscalSignature,
    required this.taxQrUri,
    required Map<String, Object?> eReceiptPayload,
    required this.totalMinor,
    required this.currency,
    required this.offlineMode,
    required this.queuedOffline,
    required this.issuedAt,
  }) : eReceiptPayload = Map<String, Object?>.unmodifiable(eReceiptPayload);

  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'saleId': saleId,
        'fiscalNumber': fiscalNumber,
        'fiscalSignature': fiscalSignature,
        'taxQrUri': taxQrUri,
        'eReceiptPayload': eReceiptPayload,
        'totalMinor': totalMinor,
        'currency': currency,
        'offlineMode': offlineMode,
        'queuedOffline': queuedOffline,
        'issuedAt': issuedAt,
      };
}

/// Ukrainian ПРРО fiscal return receipt (`prro_return_receipt`).
@immutable
final class PrroReturnReceipt {
  final String type;
  final String refundId;
  final String saleId;
  final String? originalFiscalNumber;
  final String fiscalNumber;
  final String fiscalSignature;
  final String taxQrUri;
  final Map<String, Object?> eReceiptPayload;
  final int amountMinor;
  final String currency;
  final bool offlineMode;
  final bool queuedOffline;
  final String issuedAt;

  PrroReturnReceipt({
    this.type = 'prro_return_receipt',
    required this.refundId,
    required this.saleId,
    this.originalFiscalNumber,
    required this.fiscalNumber,
    required this.fiscalSignature,
    required this.taxQrUri,
    required Map<String, Object?> eReceiptPayload,
    required this.amountMinor,
    required this.currency,
    required this.offlineMode,
    required this.queuedOffline,
    required this.issuedAt,
  }) : eReceiptPayload = Map<String, Object?>.unmodifiable(eReceiptPayload);

  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'refundId': refundId,
        'saleId': saleId,
        'originalFiscalNumber': originalFiscalNumber,
        'fiscalNumber': fiscalNumber,
        'fiscalSignature': fiscalSignature,
        'taxQrUri': taxQrUri,
        'eReceiptPayload': eReceiptPayload,
        'amountMinor': amountMinor,
        'currency': currency,
        'offlineMode': offlineMode,
        'queuedOffline': queuedOffline,
        'issuedAt': issuedAt,
      };
}

@immutable
final class PosCheckoutResult {
  final SaleOrder sale;
  final PosTotalsBreakdown totals;
  final List<PosCapturedTender> tenders;
  final int cashTenderedMinor;
  final int cashChangeDueMinor;
  final FiscalReceipt? fiscalReceipt;
  final PrroFiscalReceipt? prroReceipt;
  final bool printed;
  final Uint8List? escPosBytes;
  final AccessPolicyDecision? accessDecision;
  final SupervisorOverrideToken? appliedOverride;

  PosCheckoutResult({
    required this.sale,
    required this.totals,
    required List<PosCapturedTender> tenders,
    required this.cashTenderedMinor,
    required this.cashChangeDueMinor,
    this.fiscalReceipt,
    this.prroReceipt,
    required this.printed,
    this.escPosBytes,
    this.accessDecision,
    this.appliedOverride,
  }) : tenders = List<PosCapturedTender>.unmodifiable(tenders);
}

/// Explicit physical stock disposition for returned merchandise.
enum RefundDisposition {
  restockToShelf('restock_to_shelf'),
  damagedDefect('damaged_defect'),
  writeOffScrap('write_off_scrap');

  final String wireName;
  const RefundDisposition(this.wireName);

  static RefundDisposition parse(String raw) => RefundDisposition.values.firstWhere(
        (v) => v.wireName == raw || v.name == raw,
        orElse: () => throw DomainError('INVALID_REFUND_DISPOSITION', 'Unknown RefundDisposition: $raw'),
      );
}

@immutable
final class RefundLineRequest {
  final String lineId;
  final double quantity;
  final RefundDisposition disposition;
  final String? restockNodeId;

  RefundLineRequest({
    required this.lineId,
    required this.quantity,
    required this.disposition,
    this.restockNodeId,
  }) {
    assertDomain(lineId.trim().isNotEmpty, 'INVALID_REFUND_LINE', 'lineId is required');
    assertPositiveQuantity(quantity);
  }
}

@immutable
final class RefundLineOutcome {
  final String lineId;
  final String itemId;
  final double refundedQuantity;
  final double cumulativeRefundedQuantity;
  final RefundDisposition disposition;
  final int amountMinor;
  final String? restockedNodeId;

  const RefundLineOutcome({
    required this.lineId,
    required this.itemId,
    required this.refundedQuantity,
    required this.cumulativeRefundedQuantity,
    required this.disposition,
    required this.amountMinor,
    this.restockedNodeId,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'lineId': lineId,
        'itemId': itemId,
        'refundedQuantity': refundedQuantity,
        'cumulativeRefundedQuantity': cumulativeRefundedQuantity,
        'disposition': disposition.wireName,
        'amountMinor': amountMinor,
        'restockedNodeId': restockedNodeId,
      };
}

@immutable
final class PosRefundResult {
  final RefundRecord refundRecord;
  final List<RefundLineOutcome> lineOutcomes;
  final PrroReturnReceipt prroReturnReceipt;
  final SupervisorOverrideToken? appliedOverride;
  final AccessPolicyDecision? accessDecision;

  PosRefundResult({
    required this.refundRecord,
    required List<RefundLineOutcome> lineOutcomes,
    required this.prroReturnReceipt,
    this.appliedOverride,
    this.accessDecision,
  }) : lineOutcomes = List<RefundLineOutcome>.unmodifiable(lineOutcomes);
}

/// Immutable Shift Z-Report reconciled directly from the authoritative Event Log.
@immutable
final class ShiftZReport {
  final String shiftId;
  final String deviceId;
  final String warehouseNodeId;
  final String currency;
  final PosShiftStatus status;
  final String openedBy;
  final String openedAt;
  final String? closedBy;
  final String? closedAt;
  final int openingFloatMinor;
  final int salesCount;
  final int refundsCount;
  final int grossSalesMinor;
  final int discountsTotalMinor;
  final int taxTotalMinor;
  final int netSalesMinor;
  final Map<String, int> totalsByTender;
  final int refundsTotalMinor;
  final int cashRefundsMinor;
  final int expectedCashMinor;
  final int? countedCashMinor;
  final int? cashVarianceMinor;
  final String? immutableCloseEventId;
  final String reportHash;

  ShiftZReport({
    required this.shiftId,
    required this.deviceId,
    required this.warehouseNodeId,
    required this.currency,
    required this.status,
    required this.openedBy,
    required this.openedAt,
    this.closedBy,
    this.closedAt,
    required this.openingFloatMinor,
    required this.salesCount,
    required this.refundsCount,
    required this.grossSalesMinor,
    required this.discountsTotalMinor,
    required this.taxTotalMinor,
    required this.netSalesMinor,
    required Map<String, int> totalsByTender,
    required this.refundsTotalMinor,
    required this.cashRefundsMinor,
    required this.expectedCashMinor,
    this.countedCashMinor,
    this.cashVarianceMinor,
    this.immutableCloseEventId,
    required this.reportHash,
  }) : totalsByTender = Map<String, int>.unmodifiable(totalsByTender);

  Map<String, Object?> toJson() => <String, Object?>{
        'shiftId': shiftId,
        'deviceId': deviceId,
        'warehouseNodeId': warehouseNodeId,
        'currency': currency,
        'status': status.name,
        'openedBy': openedBy,
        'openedAt': openedAt,
        'closedBy': closedBy,
        'closedAt': closedAt,
        'openingFloatMinor': openingFloatMinor,
        'salesCount': salesCount,
        'refundsCount': refundsCount,
        'grossSalesMinor': grossSalesMinor,
        'discountsTotalMinor': discountsTotalMinor,
        'taxTotalMinor': taxTotalMinor,
        'netSalesMinor': netSalesMinor,
        'totalsByTender': totalsByTender,
        'refundsTotalMinor': refundsTotalMinor,
        'cashRefundsMinor': cashRefundsMinor,
        'expectedCashMinor': expectedCashMinor,
        'countedCashMinor': countedCashMinor,
        'cashVarianceMinor': cashVarianceMinor,
        'immutableCloseEventId': immutableCloseEventId,
        'reportHash': reportHash,
      };
}
