import 'package:meta/meta.dart';

import '../domain/entities/pos_entities.dart';

@immutable
final class PaymentAuthorizationResult {
  final bool approved;
  final String providerRef;
  final String? errorCode;
  final String? failureReason;

  const PaymentAuthorizationResult({
    required this.approved,
    required this.providerRef,
    this.errorCode,
    this.failureReason,
  });
}

@immutable
final class PaymentCaptureResult {
  final bool captured;
  final String providerRef;
  final String? errorCode;
  final String? failureReason;

  const PaymentCaptureResult({
    required this.captured,
    required this.providerRef,
    this.errorCode,
    this.failureReason,
  });
}

@immutable
final class PaymentRefundResult {
  final bool refunded;
  final String providerRef;
  final String? errorCode;
  final String? failureReason;

  const PaymentRefundResult({
    required this.refunded,
    required this.providerRef,
    this.errorCode,
    this.failureReason,
  });
}

abstract interface class PaymentAdapter {
  Future<PaymentAuthorizationResult> authorize({
    required String paymentId,
    required String saleId,
    required PaymentMethod method,
    required int amountMinor,
    required String currency,
  });

  Future<PaymentCaptureResult> capture({
    required String paymentId,
    required String providerRef,
    required int amountMinor,
    required String currency,
  });

  Future<PaymentRefundResult> refund({
    required String paymentId,
    required String providerRef,
    required int amountMinor,
    required String currency,
    required String reason,
  });
}

@immutable
final class FiscalIssueResult {
  final String fiscalNumber;
  final String fiscalSignature;
  final String qrPayload;

  const FiscalIssueResult({
    required this.fiscalNumber,
    required this.fiscalSignature,
    required this.qrPayload,
  });
}

abstract interface class FiscalAdapter {
  Future<FiscalIssueResult> issueReceipt({
    required SaleOrder sale,
    required List<PaymentIntent> payments,
    required String issuedAt,
  });
}

@immutable
final class PrintReceiptResult {
  final bool printed;
  final String? jobId;
  final String? errorMessage;

  const PrintReceiptResult({
    required this.printed,
    this.jobId,
    this.errorMessage,
  });
}

abstract interface class PrinterAdapter {
  Future<PrintReceiptResult> printReceipt({
    required SaleOrder sale,
    required FiscalReceipt receipt,
  });
}

final class LocalCashPaymentAdapter implements PaymentAdapter {
  int _seq = 0;

  @override
  Future<PaymentAuthorizationResult> authorize({
    required String paymentId,
    required String saleId,
    required PaymentMethod method,
    required int amountMinor,
    required String currency,
  }) async {
    _seq++;
    return PaymentAuthorizationResult(
      approved: true,
      providerRef: 'local-auth-$_seq-$paymentId',
    );
  }

  @override
  Future<PaymentCaptureResult> capture({
    required String paymentId,
    required String providerRef,
    required int amountMinor,
    required String currency,
  }) async =>
      PaymentCaptureResult(captured: true, providerRef: providerRef);

  @override
  Future<PaymentRefundResult> refund({
    required String paymentId,
    required String providerRef,
    required int amountMinor,
    required String currency,
    required String reason,
  }) async =>
      PaymentRefundResult(refunded: true, providerRef: 'refund-$providerRef');
}

final class LocalOfflineFiscalAdapter implements FiscalAdapter {
  int _counter = 0;

  @override
  Future<FiscalIssueResult> issueReceipt({
    required SaleOrder sale,
    required List<PaymentIntent> payments,
    required String issuedAt,
  }) async {
    _counter++;
    final numStr = 'OFF-${_counter.toString().padLeft(8, '0')}';
    return FiscalIssueResult(
      fiscalNumber: numStr,
      fiscalSignature: 'sig:$numStr:${sale.id}:${sale.totalMinor}',
      qrPayload: 'https://fiscal.inventoryos.local/r/$numStr?total=${sale.totalMinor}&cur=${sale.currency}',
    );
  }
}

final class VirtualPrinterAdapter implements PrinterAdapter {
  final List<String> printedReceiptIds = <String>[];

  @override
  Future<PrintReceiptResult> printReceipt({
    required SaleOrder sale,
    required FiscalReceipt receipt,
  }) async {
    printedReceiptIds.add(receipt.id);
    return PrintReceiptResult(printed: true, jobId: 'job-${printedReceiptIds.length}');
  }
}
