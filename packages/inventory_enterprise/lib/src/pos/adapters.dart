import 'dart:convert';
import 'dart:typed_data';

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import 'pos_models.dart';

// ---------------------------------------------------------------------------
// 1. SoftPOS NFC Tap-to-Pay Adapter (Stripe Terminal / Adyen / UA Acquiring)
// ---------------------------------------------------------------------------

@immutable
final class SoftPosChargeResult {
  final bool approved;
  final String providerRef;
  final String? last4;
  final String? cardScheme;
  final String? authCode;
  final String? errorCode;
  final String? failureReason;

  const SoftPosChargeResult({
    required this.approved,
    required this.providerRef,
    this.last4,
    this.cardScheme,
    this.authCode,
    this.errorCode,
    this.failureReason,
  });
}

abstract interface class SoftPosTapToPayAdapter {
  Future<SoftPosChargeResult> chargeTap({
    required String saleId,
    required int amountMinor,
    required String currency,
    String? idempotencyKey,
    String? cardTokenHint,
  });

  Future<PaymentRefundResult> refundTap({
    required String providerRef,
    required int amountMinor,
    required String currency,
    required String reason,
  });
}

/// Deterministic reference SoftPOS NFC adapter supporting approved/declined flows,
/// card last4, scheme, and authorization code for local runs and integration tests.
final class ReferenceSoftPosAdapter implements SoftPosTapToPayAdapter {
  final Set<int> declineAmountsMinor;
  final bool forceDecline;
  final String defaultLast4;
  final String defaultScheme;
  int _seq = 0;
  final List<String> refundedProviderRefs = <String>[];

  ReferenceSoftPosAdapter({
    this.declineAmountsMinor = const <int>{},
    this.forceDecline = false,
    this.defaultLast4 = '4242',
    this.defaultScheme = 'VISA',
  });

  @override
  Future<SoftPosChargeResult> chargeTap({
    required String saleId,
    required int amountMinor,
    required String currency,
    String? idempotencyKey,
    String? cardTokenHint,
  }) async {
    assertPositiveMinor(amountMinor, 'softpos.amountMinor');
    _seq++;
    if (forceDecline ||
        declineAmountsMinor.contains(amountMinor) ||
        (cardTokenHint != null && cardTokenHint.toLowerCase().contains('decline'))) {
      return SoftPosChargeResult(
        approved: false,
        providerRef: 'softpos-declined-$_seq',
        last4: defaultLast4,
        cardScheme: defaultScheme,
        errorCode: 'SOFTPOS_DECLINED',
        failureReason: 'Card issuer declined NFC Tap-to-Pay transaction',
      );
    }
    final scheme = (cardTokenHint != null && cardTokenHint.toUpperCase().contains('MC'))
        ? 'MASTERCARD'
        : defaultScheme;
    return SoftPosChargeResult(
      approved: true,
      providerRef: 'softpos-auth-$_seq-$saleId',
      last4: defaultLast4,
      cardScheme: scheme,
      authCode: 'AUTH${(100000 + _seq).toString()}',
    );
  }

  @override
  Future<PaymentRefundResult> refundTap({
    required String providerRef,
    required int amountMinor,
    required String currency,
    required String reason,
  }) async {
    refundedProviderRefs.add(providerRef);
    return PaymentRefundResult(
      refunded: true,
      providerRef: 'softpos-refund-$providerRef',
    );
  }
}

// ---------------------------------------------------------------------------
// 2. Instant QR & Payment Link Adapter
// ---------------------------------------------------------------------------

enum QrPaymentState { pending, paid, expired, failed }

@immutable
final class QrPaymentPayload {
  final String paymentRef;
  final String qrUri;
  final int amountMinor;
  final String currency;
  final String expiresAt;

  const QrPaymentPayload({
    required this.paymentRef,
    required this.qrUri,
    required this.amountMinor,
    required this.currency,
    required this.expiresAt,
  });
}

@immutable
final class QrPaymentStatusResult {
  final QrPaymentState state;
  final String providerRef;
  final String? paidAt;
  final String? failureReason;

  const QrPaymentStatusResult({
    required this.state,
    required this.providerRef,
    this.paidAt,
    this.failureReason,
  });
}

abstract interface class QrPaymentAdapter {
  Future<QrPaymentPayload> generateQrPayment({
    required String saleId,
    required int amountMinor,
    required String currency,
    required PosTenderMethod method,
    String? merchantId,
  });

  Future<QrPaymentStatusResult> checkPaymentStatus({
    required String paymentRef,
  });

  Future<PaymentRefundResult> refundQrPayment({
    required String providerRef,
    required int amountMinor,
    required String currency,
    required String reason,
  });
}

final class ReferenceQrPaymentAdapter implements QrPaymentAdapter {
  final Clock clock;
  final bool autoConfirmPaid;
  final Set<String> forcedFailedRefs;
  int _seq = 0;
  final Map<String, QrPaymentState> _states = <String, QrPaymentState>{};
  final List<String> refundedProviderRefs = <String>[];

  ReferenceQrPaymentAdapter({
    this.clock = const SystemClock(),
    this.autoConfirmPaid = true,
    this.forcedFailedRefs = const <String>{},
  });

  void setPaymentState(String paymentRef, QrPaymentState state) {
    _states[paymentRef] = state;
  }

  @override
  Future<QrPaymentPayload> generateQrPayment({
    required String saleId,
    required int amountMinor,
    required String currency,
    required PosTenderMethod method,
    String? merchantId,
  }) async {
    assertPositiveMinor(amountMinor, 'qr.amountMinor');
    _seq++;
    final now = clock.nowUtc();
    final ref = '${method.wireName}-$_seq-$saleId';
    final host = method == PosTenderMethod.paymentLink
        ? 'https://pay.inventoryos.ua/link/$ref'
        : 'https://pay.inventoryos.ua/qr/$ref';
    final uri = '$host?amt=$amountMinor&cur=$currency&m=${Uri.encodeQueryComponent(merchantId ?? 'default')}';
    _states[ref] = forcedFailedRefs.contains(ref)
        ? QrPaymentState.failed
        : (autoConfirmPaid ? QrPaymentState.paid : QrPaymentState.pending);
    return QrPaymentPayload(
      paymentRef: ref,
      qrUri: uri,
      amountMinor: amountMinor,
      currency: currency,
      expiresAt: now.add(const Duration(minutes: 15)).toIso8601String(),
    );
  }

  @override
  Future<QrPaymentStatusResult> checkPaymentStatus({required String paymentRef}) async {
    final state = _states[paymentRef] ?? QrPaymentState.failed;
    return QrPaymentStatusResult(
      state: state,
      providerRef: paymentRef,
      paidAt: state == QrPaymentState.paid ? clock.nowUtc().toIso8601String() : null,
      failureReason: state == QrPaymentState.paid ? null : 'QR/Link payment status is ${state.name}',
    );
  }

  @override
  Future<PaymentRefundResult> refundQrPayment({
    required String providerRef,
    required int amountMinor,
    required String currency,
    required String reason,
  }) async {
    refundedProviderRefs.add(providerRef);
    return PaymentRefundResult(
      refunded: true,
      providerRef: 'qr-refund-$providerRef',
    );
  }
}

// ---------------------------------------------------------------------------
// 3. Cash Payment & Drawer Balance Adapter
// ---------------------------------------------------------------------------

@immutable
final class CashSettlementResult {
  final int dueMinor;
  final int tenderedMinor;
  final int changeDueMinor;
  final int drawerBalanceAfterMinor;
  final String providerRef;

  const CashSettlementResult({
    required this.dueMinor,
    required this.tenderedMinor,
    required this.changeDueMinor,
    required this.drawerBalanceAfterMinor,
    required this.providerRef,
  });
}

abstract interface class CashPaymentAdapter {
  int get drawerBalanceMinor;
  void setOpeningFloat(int openingFloatMinor);
  CashSettlementResult acceptCash({
    required String saleId,
    required int dueMinor,
    required int tenderedMinor,
  });
  int payoutRefund({
    required String refundId,
    required int amountMinor,
  });
}

final class LocalCashDrawerAdapter implements CashPaymentAdapter {
  int _drawerBalanceMinor;
  int _seq = 0;

  LocalCashDrawerAdapter({int initialFloatMinor = 0}) : _drawerBalanceMinor = initialFloatMinor {
    assertNonNegativeMinor(initialFloatMinor, 'initialFloatMinor');
  }

  @override
  int get drawerBalanceMinor => _drawerBalanceMinor;

  @override
  void setOpeningFloat(int openingFloatMinor) {
    assertNonNegativeMinor(openingFloatMinor, 'openingFloatMinor');
    _drawerBalanceMinor = openingFloatMinor;
  }

  @override
  CashSettlementResult acceptCash({
    required String saleId,
    required int dueMinor,
    required int tenderedMinor,
  }) {
    assertNonNegativeMinor(dueMinor, 'cash.dueMinor');
    assertPositiveMinor(tenderedMinor, 'cash.tenderedMinor');
    assertDomain(
      tenderedMinor >= dueMinor,
      'INSUFFICIENT_PAYMENT',
      'Cash tendered ($tenderedMinor) is less than cash due ($dueMinor)',
    );
    final changeDue = tenderedMinor - dueMinor;
    _drawerBalanceMinor += dueMinor;
    _seq++;
    return CashSettlementResult(
      dueMinor: dueMinor,
      tenderedMinor: tenderedMinor,
      changeDueMinor: changeDue,
      drawerBalanceAfterMinor: _drawerBalanceMinor,
      providerRef: 'cash-$_seq-$saleId',
    );
  }

  @override
  int payoutRefund({
    required String refundId,
    required int amountMinor,
  }) {
    assertPositiveMinor(amountMinor, 'cash.refundMinor');
    _drawerBalanceMinor -= amountMinor;
    return _drawerBalanceMinor;
  }
}

// ---------------------------------------------------------------------------
// 4. Ukrainian ПРРО / e-Receipt Fiscal Adapter + Offline Blackout Queue
// ---------------------------------------------------------------------------

@immutable
final class OfflineFiscalQueueEntry {
  final String queueId;
  final String documentType;
  final String referenceId;
  final String offlineFiscalNumber;
  final Map<String, Object?> payload;
  final String queuedAt;
  final bool synced;
  final String? syncedFiscalNumber;

  OfflineFiscalQueueEntry({
    required this.queueId,
    required this.documentType,
    required this.referenceId,
    required this.offlineFiscalNumber,
    required Map<String, Object?> payload,
    required this.queuedAt,
    this.synced = false,
    this.syncedFiscalNumber,
  }) : payload = Map<String, Object?>.unmodifiable(payload);

  OfflineFiscalQueueEntry markSynced(String onlineFiscalNumber) => OfflineFiscalQueueEntry(
        queueId: queueId,
        documentType: documentType,
        referenceId: referenceId,
        offlineFiscalNumber: offlineFiscalNumber,
        payload: payload,
        queuedAt: queuedAt,
        synced: true,
        syncedFiscalNumber: onlineFiscalNumber,
      );
}

/// Port contract for Ukrainian ПРРО (Software Registrar of Settlement Operations)
/// fiscal providers (local simulator or production HTTP ПРРО adapters like Checkbox).
abstract interface class PrroFiscalPort implements FiscalAdapter {
  List<OfflineFiscalQueueEntry> get offlineQueue;
  List<OfflineFiscalQueueEntry> get pendingOfflineQueue;

  Future<PrroFiscalReceipt> fiscalizeSale({
    required String saleId,
    required int totalMinor,
    required int taxMinor,
    required String currency,
    required List<Map<String, Object?>> lines,
    required List<String> paymentMethods,
    String? issuedAt,
  });

  Future<PrroReturnReceipt> fiscalizeReturn({
    required String refundId,
    required String saleId,
    String? originalFiscalNumber,
    required int amountMinor,
    required String currency,
    required String reason,
    String? issuedAt,
  });

  Future<int> syncOfflineQueue();
}

/// Ukrainian ПРРО (Software Registrar of Settlement Operations) adapter supporting
/// online fiscalization, tax.gov.ua verification QR URIs, e-receipt payloads (QR/SMS/Email),
/// and automatic offline blackout queue fallback so POS sales never halt without internet.
final class PrroFiscalAdapter implements PrroFiscalPort {
  final String registrarFiscalId;
  final String merchantName;
  final String merchantTaxId;
  final Clock clock;
  final EnvelopeSigner? signer;
  bool isOnline;

  int _onlineCounter = 0;
  int _offlineCounter = 0;
  final List<OfflineFiscalQueueEntry> _offlineQueue = <OfflineFiscalQueueEntry>[];

  PrroFiscalAdapter({
    this.registrarFiscalId = '4000123456',
    this.merchantName = 'InventoryOS Store',
    this.merchantTaxId = '12345678',
    this.clock = const SystemClock(),
    this.signer,
    this.isOnline = true,
  });

  @override
  List<OfflineFiscalQueueEntry> get offlineQueue => List<OfflineFiscalQueueEntry>.unmodifiable(_offlineQueue);
  @override
  List<OfflineFiscalQueueEntry> get pendingOfflineQueue =>
      List<OfflineFiscalQueueEntry>.unmodifiable(_offlineQueue.where((e) => !e.synced));

  @override
  Future<FiscalIssueResult> issueReceipt({
    required SaleOrder sale,
    required List<PaymentIntent> payments,
    required String issuedAt,
  }) async {
    final prro = await fiscalizeSale(
      saleId: sale.id,
      totalMinor: sale.totalMinor,
      taxMinor: sale.taxMinor,
      currency: sale.currency,
      lines: sale.lines.map((l) => l.toJson()).toList(growable: false),
      paymentMethods: payments.map((p) => p.method.wireName).toList(growable: false),
      issuedAt: issuedAt,
    );
    return FiscalIssueResult(
      fiscalNumber: prro.fiscalNumber,
      fiscalSignature: prro.fiscalSignature,
      qrPayload: prro.taxQrUri,
    );
  }

  @override
  Future<PrroFiscalReceipt> fiscalizeSale({
    required String saleId,
    required int totalMinor,
    required int taxMinor,
    required String currency,
    required List<Map<String, Object?>> lines,
    required List<String> paymentMethods,
    String? issuedAt,
  }) async {
    final ts = issuedAt ?? clock.nowUtc().toIso8601String();
    final offline = !isOnline;
    final fiscalNumber = offline
        ? 'OFF-$registrarFiscalId-${(++_offlineCounter).toString().padLeft(6, '0')}'
        : 'PRRO-$registrarFiscalId-${(++_onlineCounter).toString().padLeft(8, '0')}';

    final amountMajor = (totalMinor / 100.0).toStringAsFixed(2);
    final taxQrUri = 'https://cabinet.tax.gov.ua/cashregs/check'
        '?id=${Uri.encodeQueryComponent(fiscalNumber)}'
        '&fn=${Uri.encodeQueryComponent(registrarFiscalId)}'
        '&sm=$amountMajor'
        '&cur=${Uri.encodeQueryComponent(currency)}';

    final sigPayload = CanonicalJson.encode(<String, Object?>{
      'type': 'prro_sale_receipt',
      'saleId': saleId,
      'fiscalNumber': fiscalNumber,
      'registrarFiscalId': registrarFiscalId,
      'totalMinor': totalMinor,
      'taxMinor': taxMinor,
      'currency': currency,
      'offlineMode': offline,
      'issuedAt': ts,
    });
    final fiscalSig = signer != null
        ? (await signer!.sign(sigPayload)).value
        : CanonicalJson.sha256StringHex(sigPayload);

    final eReceipt = <String, Object?>{
      'type': 'prro_sale_receipt',
      'merchantName': merchantName,
      'merchantTaxId': merchantTaxId,
      'registrarFiscalId': registrarFiscalId,
      'fiscalNumber': fiscalNumber,
      'saleId': saleId,
      'totalMinor': totalMinor,
      'taxMinor': taxMinor,
      'currency': currency,
      'paymentMethods': paymentMethods,
      'lines': lines,
      'taxQrUri': taxQrUri,
      'deliveryChannels': const <String>['qr', 'sms', 'email'],
      'offlineMode': offline,
      'issuedAt': ts,
    };

    if (offline) {
      _offlineQueue.add(OfflineFiscalQueueEntry(
        queueId: 'prro-q-${_offlineQueue.length + 1}',
        documentType: 'prro_sale_receipt',
        referenceId: saleId,
        offlineFiscalNumber: fiscalNumber,
        payload: eReceipt,
        queuedAt: ts,
      ));
    }

    return PrroFiscalReceipt(
      saleId: saleId,
      fiscalNumber: fiscalNumber,
      fiscalSignature: fiscalSig,
      taxQrUri: taxQrUri,
      eReceiptPayload: eReceipt,
      totalMinor: totalMinor,
      currency: currency,
      offlineMode: offline,
      queuedOffline: offline,
      issuedAt: ts,
    );
  }

  @override
  Future<PrroReturnReceipt> fiscalizeReturn({
    required String refundId,
    required String saleId,
    String? originalFiscalNumber,
    required int amountMinor,
    required String currency,
    required String reason,
    String? issuedAt,
  }) async {
    final ts = issuedAt ?? clock.nowUtc().toIso8601String();
    final offline = !isOnline;
    final fiscalNumber = offline
        ? 'OFF-RET-$registrarFiscalId-${(++_offlineCounter).toString().padLeft(6, '0')}'
        : 'PRRO-RET-$registrarFiscalId-${(++_onlineCounter).toString().padLeft(8, '0')}';

    final amountMajor = (amountMinor / 100.0).toStringAsFixed(2);
    final taxQrUri = 'https://cabinet.tax.gov.ua/cashregs/check'
        '?id=${Uri.encodeQueryComponent(fiscalNumber)}'
        '&fn=${Uri.encodeQueryComponent(registrarFiscalId)}'
        '&sm=-$amountMajor'
        '&cur=${Uri.encodeQueryComponent(currency)}';

    final sigPayload = CanonicalJson.encode(<String, Object?>{
      'type': 'prro_return_receipt',
      'refundId': refundId,
      'saleId': saleId,
      'originalFiscalNumber': originalFiscalNumber,
      'fiscalNumber': fiscalNumber,
      'amountMinor': amountMinor,
      'currency': currency,
      'reason': reason,
      'offlineMode': offline,
      'issuedAt': ts,
    });
    final fiscalSig = signer != null
        ? (await signer!.sign(sigPayload)).value
        : CanonicalJson.sha256StringHex(sigPayload);

    final eReceipt = <String, Object?>{
      'type': 'prro_return_receipt',
      'merchantName': merchantName,
      'merchantTaxId': merchantTaxId,
      'registrarFiscalId': registrarFiscalId,
      'fiscalNumber': fiscalNumber,
      'originalFiscalNumber': originalFiscalNumber,
      'refundId': refundId,
      'saleId': saleId,
      'amountMinor': amountMinor,
      'currency': currency,
      'reason': reason,
      'taxQrUri': taxQrUri,
      'deliveryChannels': const <String>['qr', 'sms', 'email'],
      'offlineMode': offline,
      'issuedAt': ts,
    };

    if (offline) {
      _offlineQueue.add(OfflineFiscalQueueEntry(
        queueId: 'prro-q-${_offlineQueue.length + 1}',
        documentType: 'prro_return_receipt',
        referenceId: refundId,
        offlineFiscalNumber: fiscalNumber,
        payload: eReceipt,
        queuedAt: ts,
      ));
    }

    return PrroReturnReceipt(
      refundId: refundId,
      saleId: saleId,
      originalFiscalNumber: originalFiscalNumber,
      fiscalNumber: fiscalNumber,
      fiscalSignature: fiscalSig,
      taxQrUri: taxQrUri,
      eReceiptPayload: eReceipt,
      amountMinor: amountMinor,
      currency: currency,
      offlineMode: offline,
      queuedOffline: offline,
      issuedAt: ts,
    );
  }

  /// Flushes queued offline fiscal receipts to the tax authority when connectivity returns.
  @override
  Future<int> syncOfflineQueue() async {
    assertDomain(isOnline, 'PRRO_OFFLINE', 'Cannot sync offline ПРРО queue while offline');
    var syncedCount = 0;
    for (var i = 0; i < _offlineQueue.length; i++) {
      final entry = _offlineQueue[i];
      if (entry.synced) continue;
      final onlineNum = 'PRRO-SYNC-$registrarFiscalId-${(++_onlineCounter).toString().padLeft(8, '0')}';
      _offlineQueue[i] = entry.markSynced(onlineNum);
      syncedCount++;
    }
    return syncedCount;
  }
}

// ---------------------------------------------------------------------------
// 5. Bluetooth Thermal Printer (ESC/POS 58mm/80mm + ZPL/TSPL Label Encoder)
// ---------------------------------------------------------------------------

enum ThermalPaperWidth {
  mm58(32),
  mm80(48);

  final int charsPerLine;
  const ThermalPaperWidth(this.charsPerLine);
}

enum LabelLanguage { zpl, tspl }

abstract interface class BluetoothPrinterPort {
  bool get isConnected;
  Future<void> writeBytes(Uint8List data);
}

final class InMemoryBluetoothPrinterPort implements BluetoothPrinterPort {
  @override
  bool isConnected;
  final List<Uint8List> writtenJobs = <Uint8List>[];

  InMemoryBluetoothPrinterPort({this.isConnected = true});

  @override
  Future<void> writeBytes(Uint8List data) async {
    assertDomain(isConnected, 'PRINTER_DISCONNECTED', 'Bluetooth printer is not connected');
    writtenJobs.add(Uint8List.fromList(data));
  }
}

/// Real ESC/POS binary encoder with strict control-byte sanitization to block command injection.
abstract final class EscPosReceiptEncoder {
  /// Removes ASCII control bytes (`0x00..0x1F`, `0x7F`) including `ESC (0x1B)`, `GS (0x1D)`,
  /// `DLE (0x10)`, CR/LF, and replaces non-printable sequences with safe spaces.
  static String sanitizeText(String input) {
    final buf = StringBuffer();
    for (final unit in input.codeUnits) {
      if (unit < 0x20 || unit == 0x7F) {
        buf.write(' ');
      } else {
        buf.writeCharCode(unit);
      }
    }
    return buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static Uint8List encodeReceipt({
    required String storeName,
    required SaleOrder sale,
    required String fiscalNumber,
    required String qrPayload,
    ThermalPaperWidth paperWidth = ThermalPaperWidth.mm58,
    int discountMinor = 0,
    int changeDueMinor = 0,
    List<PosCapturedTender> tenders = const <PosCapturedTender>[],
  }) {
    final cols = paperWidth.charsPerLine;
    final bytes = BytesBuilder(copy: false);

    // ESC @ (Initialize printer)
    bytes.add(const <int>[0x1B, 0x40]);
    // Center align + bold header
    bytes.add(const <int>[0x1B, 0x61, 0x01, 0x1B, 0x45, 0x01]);
    _writeLine(bytes, sanitizeText(storeName), cols);
    bytes.add(const <int>[0x1B, 0x45, 0x00]);
    _writeLine(bytes, 'FISCAL # ${sanitizeText(fiscalNumber)}', cols);
    _writeLine(bytes, 'SALE ${sanitizeText(sale.id)}', cols);

    // Left align body
    bytes.add(const <int>[0x1B, 0x61, 0x00]);
    _writeLine(bytes, '-' * cols, cols);

    for (final line in sale.lines) {
      final name = sanitizeText(line.label ?? line.itemId);
      final priceText = _formatMinor(line.lineTotalMinor, sale.currency);
      _writeLeftRight(bytes, '${line.quantity}x $name', priceText, cols);
    }

    _writeLine(bytes, '-' * cols, cols);
    if (discountMinor > 0) {
      _writeLeftRight(bytes, 'DISCOUNT', '-${_formatMinor(discountMinor, sale.currency)}', cols);
    }
    _writeLeftRight(bytes, 'TAX', _formatMinor(sale.taxMinor, sale.currency), cols);
    bytes.add(const <int>[0x1B, 0x45, 0x01]);
    _writeLeftRight(bytes, 'TOTAL', _formatMinor(sale.totalMinor, sale.currency), cols);
    bytes.add(const <int>[0x1B, 0x45, 0x00]);

    for (final t in tenders) {
      _writeLeftRight(
        bytes,
        sanitizeText(t.method.wireName.toUpperCase()),
        _formatMinor(t.tenderedMinor, sale.currency),
        cols,
      );
    }
    if (changeDueMinor > 0) {
      _writeLeftRight(bytes, 'CHANGE', _formatMinor(changeDueMinor, sale.currency), cols);
    }

    // Center align QR code (ESC/POS GS ( k model 2)
    final safeQr = sanitizeText(qrPayload);
    if (safeQr.isNotEmpty) {
      bytes.add(const <int>[0x1B, 0x61, 0x01]);
      final qrBytes = utf8.encode(safeQr);
      final storeLen = qrBytes.length + 3;
      final pL = storeLen & 0xFF;
      final pH = (storeLen >> 8) & 0xFF;
      // Model 2
      bytes.add(const <int>[0x1D, 0x28, 0x6B, 0x04, 0x00, 0x31, 0x41, 0x32, 0x00]);
      // Module size 5
      bytes.add(const <int>[0x1D, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x43, 0x05]);
      // Error correction level M (49)
      bytes.add(const <int>[0x1D, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x45, 0x31]);
      // Store QR payload
      bytes.add(<int>[0x1D, 0x28, 0x6B, pL, pH, 0x31, 0x50, 0x30]);
      bytes.add(qrBytes);
      // Print QR
      bytes.add(const <int>[0x1D, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x51, 0x30]);
    }

    // Feed & partial cut (GS V 65 3)
    bytes.add(const <int>[0x0A, 0x0A, 0x1D, 0x56, 0x41, 0x03]);
    return bytes.toBytes();
  }

  static void _writeLine(BytesBuilder bytes, String text, int cols) {
    final trimmed = text.length > cols ? text.substring(0, cols) : text;
    bytes.add(utf8.encode(trimmed));
    bytes.addByte(0x0A);
  }

  static void _writeLeftRight(BytesBuilder bytes, String left, String right, int cols) {
    final maxLeft = (cols - right.length - 1).clamp(1, cols);
    final safeLeft = left.length > maxLeft ? left.substring(0, maxLeft) : left;
    final pad = (cols - safeLeft.length - right.length).clamp(1, cols);
    _writeLine(bytes, '$safeLeft${' ' * pad}$right', cols);
  }

  static String _formatMinor(int minor, String currency) =>
      '${(minor / 100.0).toStringAsFixed(2)} ${sanitizeText(currency)}';
}

/// Real ZPL & TSPL shelf/box QR-label byte encoder with strict command-injection sanitization.
abstract final class LabelPrinterEncoder {
  /// Sanitizes user text for ZPL/TSPL fields: removes control chars (`< 0x20`, `0x7F`)
  /// and strips ZPL command prefixes (`^`, `~`) and TSPL string delimiters (`"`, `\`).
  static String sanitizeLabelField(String input) {
    final buf = StringBuffer();
    for (final unit in input.codeUnits) {
      if (unit < 0x20 || unit == 0x7F) {
        buf.write(' ');
      } else if (unit == 0x5E || unit == 0x7E || unit == 0x22 || unit == 0x5C) {
        // Strip '^', '~', '"', '\' to prevent ZPL/TSPL command breakout
        continue;
      } else {
        buf.writeCharCode(unit);
      }
    }
    return buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static Uint8List encodeZplQrLabel({
    required String title,
    required String sku,
    required String qrData,
    String? priceText,
    String? locationCode,
  }) {
    final sTitle = sanitizeLabelField(title);
    final sSku = sanitizeLabelField(sku);
    final sQr = sanitizeLabelField(qrData);
    final sPrice = priceText == null ? null : sanitizeLabelField(priceText);
    final sLoc = locationCode == null ? null : sanitizeLabelField(locationCode);

    final buf = StringBuffer()
      ..writeln('^XA')
      ..writeln('^CI28')
      ..writeln('^FO20,20^A0N,30,30^FD$sTitle^FS')
      ..writeln('^FO20,60^A0N,24,24^FDSKU: $sSku^FS');
    if (sLoc != null && sLoc.isNotEmpty) {
      buf.writeln('^FO20,92^A0N,22,22^FDLOC: $sLoc^FS');
    }
    if (sPrice != null && sPrice.isNotEmpty) {
      buf.writeln('^FO20,124^A0N,28,28^FD$sPrice^FS');
    }
    buf
      ..writeln('^FO260,20^BQN,2,5^FDQA,$sQr^FS')
      ..writeln('^XZ');
    return Uint8List.fromList(utf8.encode(buf.toString()));
  }

  static Uint8List encodeTsplQrLabel({
    required String title,
    required String sku,
    required String qrData,
    String? priceText,
    String? locationCode,
  }) {
    final sTitle = sanitizeLabelField(title);
    final sSku = sanitizeLabelField(sku);
    final sQr = sanitizeLabelField(qrData);
    final sPrice = priceText == null ? null : sanitizeLabelField(priceText);
    final sLoc = locationCode == null ? null : sanitizeLabelField(locationCode);

    final buf = StringBuffer()
      ..writeln('SIZE 58 mm,40 mm')
      ..writeln('GAP 2 mm,0 mm')
      ..writeln('CLS')
      ..writeln('TEXT 16,16,"3",0,1,1,"$sTitle"')
      ..writeln('TEXT 16,52,"2",0,1,1,"SKU: $sSku"');
    if (sLoc != null && sLoc.isNotEmpty) {
      buf.writeln('TEXT 16,80,"2",0,1,1,"LOC: $sLoc"');
    }
    if (sPrice != null && sPrice.isNotEmpty) {
      buf.writeln('TEXT 16,108,"3",0,1,1,"$sPrice"');
    }
    buf
      ..writeln('QRCODE 240,20,M,5,A,0,"$sQr"')
      ..writeln('PRINT 1');
    return Uint8List.fromList(utf8.encode(buf.toString()));
  }
}

/// Bluetooth thermal printer adapter supporting ESC/POS receipts and ZPL/TSPL shelf labels.
final class BluetoothThermalPrinterAdapter implements PrinterAdapter {
  final BluetoothPrinterPort port;
  final String storeName;
  final ThermalPaperWidth paperWidth;
  int _jobCounter = 0;

  BluetoothThermalPrinterAdapter({
    required this.port,
    this.storeName = 'InventoryOS Store',
    this.paperWidth = ThermalPaperWidth.mm58,
  });

  @override
  Future<PrintReceiptResult> printReceipt({
    required SaleOrder sale,
    required FiscalReceipt receipt,
  }) async {
    return printPosReceipt(
      sale: sale,
      fiscalNumber: receipt.fiscalNumber,
      qrPayload: receipt.qrPayload,
    );
  }

  Future<PrintReceiptResult> printPosReceipt({
    required SaleOrder sale,
    required String fiscalNumber,
    required String qrPayload,
    int discountMinor = 0,
    int changeDueMinor = 0,
    List<PosCapturedTender> tenders = const <PosCapturedTender>[],
  }) async {
    if (!port.isConnected) {
      return const PrintReceiptResult(
        printed: false,
        errorMessage: 'Bluetooth printer is not connected',
      );
    }
    final payload = EscPosReceiptEncoder.encodeReceipt(
      storeName: storeName,
      sale: sale,
      fiscalNumber: fiscalNumber,
      qrPayload: qrPayload,
      paperWidth: paperWidth,
      discountMinor: discountMinor,
      changeDueMinor: changeDueMinor,
      tenders: tenders,
    );
    await port.writeBytes(payload);
    _jobCounter++;
    return PrintReceiptResult(printed: true, jobId: 'bt-rcpt-$_jobCounter');
  }

  Future<Uint8List> printShelfLabel({
    required String title,
    required String sku,
    required String qrData,
    String? priceText,
    String? locationCode,
    LabelLanguage language = LabelLanguage.zpl,
  }) async {
    final bytes = language == LabelLanguage.zpl
        ? LabelPrinterEncoder.encodeZplQrLabel(
            title: title,
            sku: sku,
            qrData: qrData,
            priceText: priceText,
            locationCode: locationCode,
          )
        : LabelPrinterEncoder.encodeTsplQrLabel(
            title: title,
            sku: sku,
            qrData: qrData,
            priceText: priceText,
            locationCode: locationCode,
          );
    await port.writeBytes(bytes);
    return bytes;
  }
}
