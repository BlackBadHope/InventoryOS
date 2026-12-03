import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

enum PosShiftStatus { open, closed }

enum SaleStatus { draft, completed, voided, refunded }

enum PaymentMethod {
  cash('cash'),
  cardTerminal('card_terminal'),
  nfcTapToPay('nfc_tap_to_pay'),
  qrInstant('qr_instant'),
  paymentLink('payment_link'),
  mixed('mixed');

  final String wireName;
  const PaymentMethod(this.wireName);

  static PaymentMethod parse(String raw) {
    if (raw == 'softpos_nfc') return PaymentMethod.nfcTapToPay;
    return PaymentMethod.values.firstWhere(
      (v) => v.wireName == raw || v.name == raw,
      orElse: () => throw DomainError('INVALID_PAYMENT_METHOD', 'Unknown PaymentMethod: $raw'),
    );
  }
}

enum PaymentStatus { authorized, captured, failed, refunded }

@immutable
final class PosShift {
  final String id;
  final String deviceId;
  final String warehouseNodeId;
  final PosShiftStatus status;
  final String currency;
  final int openingCashMinor;
  final int cashSalesMinor;
  final int cashRefundsMinor;
  final int? closingCashMinor;
  final int? discrepancyMinor;
  final String openedBy;
  final String openedAt;
  final String? closedBy;
  final String? closedAt;
  final int version;

  const PosShift({
    required this.id,
    required this.deviceId,
    required this.warehouseNodeId,
    required this.status,
    required this.currency,
    required this.openingCashMinor,
    this.cashSalesMinor = 0,
    this.cashRefundsMinor = 0,
    this.closingCashMinor,
    this.discrepancyMinor,
    required this.openedBy,
    required this.openedAt,
    this.closedBy,
    this.closedAt,
    this.version = 1,
  });

  int get expectedCashMinor => openingCashMinor + cashSalesMinor - cashRefundsMinor;

  PosShift withCashDelta({int salesDelta = 0, int refundsDelta = 0}) => PosShift(
        id: id,
        deviceId: deviceId,
        warehouseNodeId: warehouseNodeId,
        status: status,
        currency: currency,
        openingCashMinor: openingCashMinor,
        cashSalesMinor: cashSalesMinor + salesDelta,
        cashRefundsMinor: cashRefundsMinor + refundsDelta,
        closingCashMinor: closingCashMinor,
        discrepancyMinor: discrepancyMinor,
        openedBy: openedBy,
        openedAt: openedAt,
        closedBy: closedBy,
        closedAt: closedAt,
        version: version + 1,
      );

  PosShift close({
    required int closingCashMinor,
    required String closedBy,
    required String closedAt,
  }) {
    assertDomain(status == PosShiftStatus.open, 'SHIFT_NOT_OPEN', 'Shift is already closed');
    assertNonNegativeMinor(closingCashMinor, 'closingCashMinor');
    return PosShift(
      id: id,
      deviceId: deviceId,
      warehouseNodeId: warehouseNodeId,
      status: PosShiftStatus.closed,
      currency: currency,
      openingCashMinor: openingCashMinor,
      cashSalesMinor: cashSalesMinor,
      cashRefundsMinor: cashRefundsMinor,
      closingCashMinor: closingCashMinor,
      discrepancyMinor: closingCashMinor - expectedCashMinor,
      openedBy: openedBy,
      openedAt: openedAt,
      closedBy: closedBy,
      closedAt: closedAt,
      version: version + 1,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'deviceId': deviceId,
        'warehouseNodeId': warehouseNodeId,
        'status': status.name,
        'currency': currency,
        'openingCashMinor': openingCashMinor,
        'cashSalesMinor': cashSalesMinor,
        'cashRefundsMinor': cashRefundsMinor,
        'expectedCashMinor': expectedCashMinor,
        'closingCashMinor': closingCashMinor,
        'discrepancyMinor': discrepancyMinor,
        'openedBy': openedBy,
        'openedAt': openedAt,
        'closedBy': closedBy,
        'closedAt': closedAt,
        'version': version,
      };
}

@immutable
final class SaleLineItem {
  final String lineId;
  final String itemId;
  final String itemTypeId;
  final String nodeId;
  final String? reservationId;
  final double quantity;
  final int unitPriceMinor;
  final int taxMinor;
  final int lineTotalMinor;
  final String? label;

  const SaleLineItem({
    required this.lineId,
    required this.itemId,
    required this.itemTypeId,
    required this.nodeId,
    this.reservationId,
    required this.quantity,
    required this.unitPriceMinor,
    required this.taxMinor,
    required this.lineTotalMinor,
    this.label,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'lineId': lineId,
        'itemId': itemId,
        'itemTypeId': itemTypeId,
        'nodeId': nodeId,
        'reservationId': reservationId,
        'quantity': quantity,
        'unitPriceMinor': unitPriceMinor,
        'taxMinor': taxMinor,
        'lineTotalMinor': lineTotalMinor,
        'label': label,
      };

  static SaleLineItem fromJson(Map<String, Object?> json) => SaleLineItem(
        lineId: json['lineId'] as String,
        itemId: json['itemId'] as String,
        itemTypeId: json['itemTypeId'] as String,
        nodeId: json['nodeId'] as String,
        reservationId: json['reservationId'] as String?,
        quantity: (json['quantity'] as num).toDouble(),
        unitPriceMinor: json['unitPriceMinor'] as int,
        taxMinor: json['taxMinor'] as int,
        lineTotalMinor: json['lineTotalMinor'] as int,
        label: json['label'] as String?,
      );
}

@immutable
final class SaleOrder {
  final String id;
  final String shiftId;
  final SaleStatus status;
  final String currency;
  final String cashierId;
  final String? customerRef;
  final List<SaleLineItem> lines;
  final List<String> paymentIds;
  final List<String> stockConsumptionEventIds;
  final String? fiscalReceiptId;
  final String createdAt;
  final String? completedAt;
  final String? voidedAt;
  final String? voidReason;
  final int refundedMinor;
  final int version;

  SaleOrder({
    required this.id,
    required this.shiftId,
    required this.status,
    required this.currency,
    required this.cashierId,
    this.customerRef,
    List<SaleLineItem> lines = const <SaleLineItem>[],
    List<String> paymentIds = const <String>[],
    List<String> stockConsumptionEventIds = const <String>[],
    this.fiscalReceiptId,
    required this.createdAt,
    this.completedAt,
    this.voidedAt,
    this.voidReason,
    this.refundedMinor = 0,
    this.version = 1,
  })  : lines = List<SaleLineItem>.unmodifiable(lines),
        paymentIds = List<String>.unmodifiable(paymentIds),
        stockConsumptionEventIds = List<String>.unmodifiable(stockConsumptionEventIds);

  int get subtotalMinor => lines.fold<int>(0, (sum, l) => sum + (l.lineTotalMinor - l.taxMinor));
  int get taxMinor => lines.fold<int>(0, (sum, l) => sum + l.taxMinor);
  int get totalMinor => lines.fold<int>(0, (sum, l) => sum + l.lineTotalMinor);

  SaleOrder copyWith({
    SaleStatus? status,
    List<SaleLineItem>? lines,
    List<String>? paymentIds,
    List<String>? stockConsumptionEventIds,
    String? fiscalReceiptId,
    String? completedAt,
    String? voidedAt,
    String? voidReason,
    int? refundedMinor,
    int? version,
  }) =>
      SaleOrder(
        id: id,
        shiftId: shiftId,
        status: status ?? this.status,
        currency: currency,
        cashierId: cashierId,
        customerRef: customerRef,
        lines: lines ?? this.lines,
        paymentIds: paymentIds ?? this.paymentIds,
        stockConsumptionEventIds: stockConsumptionEventIds ?? this.stockConsumptionEventIds,
        fiscalReceiptId: fiscalReceiptId ?? this.fiscalReceiptId,
        createdAt: createdAt,
        completedAt: completedAt ?? this.completedAt,
        voidedAt: voidedAt ?? this.voidedAt,
        voidReason: voidReason ?? this.voidReason,
        refundedMinor: refundedMinor ?? this.refundedMinor,
        version: version ?? this.version + 1,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'shiftId': shiftId,
        'status': status.name,
        'currency': currency,
        'cashierId': cashierId,
        'customerRef': customerRef,
        'lines': lines.map((l) => l.toJson()).toList(growable: false),
        'subtotalMinor': subtotalMinor,
        'taxMinor': taxMinor,
        'totalMinor': totalMinor,
        'paymentIds': paymentIds,
        'stockConsumptionEventIds': stockConsumptionEventIds,
        'fiscalReceiptId': fiscalReceiptId,
        'createdAt': createdAt,
        'completedAt': completedAt,
        'voidedAt': voidedAt,
        'voidReason': voidReason,
        'refundedMinor': refundedMinor,
        'version': version,
      };
}

@immutable
final class PaymentIntent {
  final String id;
  final String saleId;
  final PaymentMethod method;
  final PaymentStatus status;
  final int amountMinor;
  final String currency;
  final String providerRef;
  final String createdAt;
  final String? capturedAt;
  final String? errorCode;
  final String? failureReason;

  const PaymentIntent({
    required this.id,
    required this.saleId,
    required this.method,
    required this.status,
    required this.amountMinor,
    required this.currency,
    required this.providerRef,
    required this.createdAt,
    this.capturedAt,
    this.errorCode,
    this.failureReason,
  });

  PaymentIntent markCaptured(String at, String providerRef) => PaymentIntent(
        id: id,
        saleId: saleId,
        method: method,
        status: PaymentStatus.captured,
        amountMinor: amountMinor,
        currency: currency,
        providerRef: providerRef,
        createdAt: createdAt,
        capturedAt: at,
      );

  PaymentIntent markRefunded() => PaymentIntent(
        id: id,
        saleId: saleId,
        method: method,
        status: PaymentStatus.refunded,
        amountMinor: amountMinor,
        currency: currency,
        providerRef: providerRef,
        createdAt: createdAt,
        capturedAt: capturedAt,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'saleId': saleId,
        'method': method.wireName,
        'status': status.name,
        'amountMinor': amountMinor,
        'currency': currency,
        'providerRef': providerRef,
        'createdAt': createdAt,
        'capturedAt': capturedAt,
        'errorCode': errorCode,
        'failureReason': failureReason,
      };
}

@immutable
final class FiscalReceipt {
  final String id;
  final String saleId;
  final String fiscalNumber;
  final int totalMinor;
  final String currency;
  final String fiscalSignature;
  final String qrPayload;
  final bool printed;
  final String issuedAt;

  const FiscalReceipt({
    required this.id,
    required this.saleId,
    required this.fiscalNumber,
    required this.totalMinor,
    required this.currency,
    required this.fiscalSignature,
    required this.qrPayload,
    required this.printed,
    required this.issuedAt,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'saleId': saleId,
        'fiscalNumber': fiscalNumber,
        'totalMinor': totalMinor,
        'currency': currency,
        'fiscalSignature': fiscalSignature,
        'qrPayload': qrPayload,
        'printed': printed,
        'issuedAt': issuedAt,
      };
}

@immutable
final class RefundRecord {
  final String id;
  final String saleId;
  final String shiftId;
  final int amountMinor;
  final String currency;
  final String reason;
  final bool restocked;
  final String? restockNodeId;
  final List<String> restockedEventIds;
  final String processedBy;
  final String processedAt;

  RefundRecord({
    required this.id,
    required this.saleId,
    required this.shiftId,
    required this.amountMinor,
    required this.currency,
    required this.reason,
    required this.restocked,
    this.restockNodeId,
    List<String> restockedEventIds = const <String>[],
    required this.processedBy,
    required this.processedAt,
  }) : restockedEventIds = List<String>.unmodifiable(restockedEventIds);

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'saleId': saleId,
        'shiftId': shiftId,
        'amountMinor': amountMinor,
        'currency': currency,
        'reason': reason,
        'restocked': restocked,
        'restockNodeId': restockNodeId,
        'restockedEventIds': restockedEventIds,
        'processedBy': processedBy,
        'processedAt': processedAt,
      };
}
