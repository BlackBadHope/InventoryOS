import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import '../pos/adapters.dart';
import '../pos/pos_models.dart';
import 'http_adapter_security.dart';

/// Deterministic FIFO pool of pre-provisioned Ukrainian Tax Service offline fiscal codes
/// allocated when Checkbox ПРРО is unreachable during a blackout or upstream outage.
final class OfflineFiscalCodePool {
  final String registrarFiscalId;
  final bool strictPool;
  final Queue<String> _codes;
  int _syntheticCounter = 0;

  OfflineFiscalCodePool({
    required this.registrarFiscalId,
    Iterable<String> preProvisionedCodes = const <String>[],
    this.strictPool = false,
  }) : _codes = Queue<String>.from(
          preProvisionedCodes.map((c) => c.trim()).where((c) => c.isNotEmpty),
        );

  int get remainingPreProvisionedCount => _codes.length;

  void addCodes(Iterable<String> codes) {
    for (final code in codes) {
      final trimmed = code.trim();
      if (trimmed.isNotEmpty) {
        _codes.addLast(trimmed);
      }
    }
  }

  String allocateNext({required bool isReturn}) {
    if (_codes.isNotEmpty) {
      return _codes.removeFirst();
    }
    if (strictPool) {
      throw StateError(
        'Offline fiscal code pool exhausted for registrar $registrarFiscalId; provision additional offline codes before continuing',
      );
    }
    _syntheticCounter++;
    final prefix = isReturn ? 'OFF-RET' : 'OFF';
    return '$prefix-$registrarFiscalId-${_syntheticCounter.toString().padLeft(6, '0')}';
  }
}

/// Pending offline receipt payload queued for idempotent replay to Checkbox ПРРО.
/// Never stores credentials, license keys, or Bearer JWTs.
@immutable
final class CheckboxOfflineOutboxEntry {
  final String idempotencyId;
  final String documentType;
  final String referenceId;
  final String offlineFiscalCode;
  final String endpointPath;
  final Map<String, Object?> requestPayload;
  final String queuedAt;
  final int attemptCount;
  final String? lastError;

  CheckboxOfflineOutboxEntry({
    required this.idempotencyId,
    required this.documentType,
    required this.referenceId,
    required this.offlineFiscalCode,
    required this.endpointPath,
    required Map<String, Object?> requestPayload,
    required this.queuedAt,
    this.attemptCount = 0,
    this.lastError,
  }) : requestPayload = Map<String, Object?>.unmodifiable(requestPayload);

  CheckboxOfflineOutboxEntry withFailure(String error) => CheckboxOfflineOutboxEntry(
        idempotencyId: idempotencyId,
        documentType: documentType,
        referenceId: referenceId,
        offlineFiscalCode: offlineFiscalCode,
        endpointPath: endpointPath,
        requestPayload: requestPayload,
        queuedAt: queuedAt,
        attemptCount: attemptCount + 1,
        lastError: error,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'idempotencyId': idempotencyId,
        'documentType': documentType,
        'referenceId': referenceId,
        'offlineFiscalCode': offlineFiscalCode,
        'endpointPath': endpointPath,
        'requestPayload': requestPayload,
        'queuedAt': queuedAt,
        'attemptCount': attemptCount,
        'lastError': lastError,
      };
}

/// Summary report returned by [CheckboxPrroHttpAdapter.flushOfflineQueue].
@immutable
final class OfflineFlushReport {
  final int attempted;
  final int flushed;
  final int failed;
  final int remaining;
  final Map<String, String> syncedFiscalNumbers;
  final List<String> errors;

  OfflineFlushReport({
    required this.attempted,
    required this.flushed,
    required this.failed,
    required this.remaining,
    required Map<String, String> syncedFiscalNumbers,
    required List<String> errors,
  })  : syncedFiscalNumbers = Map<String, String>.unmodifiable(syncedFiscalNumbers),
        errors = List<String>.unmodifiable(errors);

  @override
  String toString() =>
      'OfflineFlushReport(attempted: $attempted, flushed: $flushed, failed: $failed, remaining: $remaining)';
}

/// Production Ukrainian Checkbox ПРРО HTTP v1 adapter (`dart:io` `HttpClient`).
///
/// Implements both [FiscalAdapter] and [PrroFiscalPort] so it can be plugged directly into
/// [InventoryEngine] and [PosCommerceService].
///
/// Security & reliability guarantees:
/// - Rejects non-HTTPS [baseUrl] unless host is explicit loopback (`127.0.0.1`, `localhost`, `::1`).
/// - Enforces bounded connect/request timeouts and a `<= 512 KiB` streaming response cap.
/// - Authenticates via `POST /api/v1/cashier/signin` (`X-License-Key` + login/password or pin-code),
///   caches the Bearer JWT in memory, and retries automatically ONCE on HTTP `401`.
/// - Never logs, throws, or includes credentials, license key, or JWT in `toString()`, receipts,
///   outbox entries, or Event Log metadata.
/// - Automatically falls back to deterministic offline fiscal code allocation and queues pending
///   receipts on network errors (`SocketException`, `TimeoutException`, `HttpException`) or `5xx`,
///   draining them idempotently via [flushOfflineQueue] once connectivity returns.
final class CheckboxPrroHttpAdapter implements PrroFiscalPort {
  final Uri baseUrl;
  final String registrarFiscalId;
  final String merchantName;
  final String merchantTaxId;
  final String? cashierId;
  final String? shiftId;
  final int defaultVatTaxCode;
  final Clock clock;
  final EnvelopeSigner? signer;

  final String _licenseKey;
  final String? _login;
  final String? _password;
  final String? _pinCode;

  final SecureHttpTransport _transport;
  final OfflineFiscalCodePool _offlineCodePool;
  final FutureOr<void> Function(CheckboxOfflineOutboxEntry entry)? _onEnqueueOffline;
  final FutureOr<void> Function(CheckboxOfflineOutboxEntry entry, String onlineFiscalNumber)?
      _onOfflineEntryFlushed;

  String? _accessToken;
  Future<void>? _signInInFlight;
  Future<OfflineFlushReport>? _flushInFlight;
  final List<CheckboxOfflineOutboxEntry> _outbox = <CheckboxOfflineOutboxEntry>[];
  final List<OfflineFiscalQueueEntry> _offlineHistory = <OfflineFiscalQueueEntry>[];
  final Map<String, PrroFiscalReceipt> _offlineSaleReceiptCache = <String, PrroFiscalReceipt>{};
  final Map<String, PrroReturnReceipt> _offlineReturnReceiptCache = <String, PrroReturnReceipt>{};

  CheckboxPrroHttpAdapter({
    required Uri baseUrl,
    required String licenseKey,
    String? login,
    String? password,
    String? pinCode,
    this.registrarFiscalId = '4000123456',
    this.merchantName = 'InventoryOS Store',
    this.merchantTaxId = '12345678',
    this.cashierId,
    this.shiftId,
    this.defaultVatTaxCode = 1,
    Iterable<String> offlineFiscalCodes = const <String>[],
    bool strictOfflineCodePool = false,
    List<CheckboxOfflineOutboxEntry> initialOfflineQueue = const <CheckboxOfflineOutboxEntry>[],
    FutureOr<void> Function(CheckboxOfflineOutboxEntry entry)? onEnqueueOffline,
    FutureOr<void> Function(CheckboxOfflineOutboxEntry entry, String onlineFiscalNumber)?
        onOfflineEntryFlushed,
    this.clock = const SystemClock(),
    this.signer,
    Duration connectTimeout = kDefaultAdapterConnectTimeout,
    Duration requestTimeout = kDefaultAdapterRequestTimeout,
    int maxResponseBytes = kMaxAdapterResponseBytes,
    HttpClient? httpClient,
  })  : baseUrl = validateAdapterBaseUrl(baseUrl),
        _licenseKey = licenseKey.trim(),
        _login = login?.trim(),
        _password = password,
        _pinCode = pinCode?.trim(),
        _onEnqueueOffline = onEnqueueOffline,
        _onOfflineEntryFlushed = onOfflineEntryFlushed,
        _offlineCodePool = OfflineFiscalCodePool(
          registrarFiscalId: registrarFiscalId,
          preProvisionedCodes: offlineFiscalCodes,
          strictPool: strictOfflineCodePool,
        ),
        _transport = SecureHttpTransport(
          baseUrl: baseUrl,
          connectTimeout: connectTimeout,
          requestTimeout: requestTimeout,
          maxResponseBytes: maxResponseBytes,
          httpClient: httpClient,
        ) {
    if (_licenseKey.isEmpty) {
      throw ArgumentError.value('', 'licenseKey', 'Checkbox licenseKey must not be empty');
    }
    final hasPin = _pinCode != null && _pinCode.isNotEmpty;
    final hasLoginPass =
        _login != null && _login.isNotEmpty && _password != null && _password.isNotEmpty;
    if (!hasPin && !hasLoginPass) {
      throw ArgumentError(
        'CheckboxPrroHttpAdapter requires either pinCode or both login and password',
      );
    }
    for (final entry in initialOfflineQueue) {
      _outbox.add(entry);
      _offlineHistory.add(
        OfflineFiscalQueueEntry(
          queueId: entry.idempotencyId,
          documentType: entry.documentType == 'return'
              ? 'prro_return_receipt'
              : 'prro_sale_receipt',
          referenceId: entry.referenceId,
          offlineFiscalNumber: entry.offlineFiscalCode,
          payload: entry.requestPayload,
          queuedAt: entry.queuedAt,
        ),
      );
    }
  }

  /// Number of queued offline receipts waiting to be replayed to Checkbox ПРРО.
  int get pendingOfflineCount => _outbox.length;

  /// Number of remaining pre-provisioned offline fiscal codes.
  int get remainingOfflineCodesCount => _offlineCodePool.remainingPreProvisionedCount;

  /// Read-only view of pending outbox entries (contains zero credentials or JWTs).
  List<CheckboxOfflineOutboxEntry> get pendingOutboxEntries =>
      List<CheckboxOfflineOutboxEntry>.unmodifiable(_outbox);

  /// Whether a cashier Bearer JWT is currently cached in memory.
  bool get hasCachedAccessToken => _accessToken != null && _accessToken!.isNotEmpty;

  @override
  List<OfflineFiscalQueueEntry> get offlineQueue =>
      List<OfflineFiscalQueueEntry>.unmodifiable(_offlineHistory);

  @override
  List<OfflineFiscalQueueEntry> get pendingOfflineQueue =>
      List<OfflineFiscalQueueEntry>.unmodifiable(_offlineHistory.where((e) => !e.synced));

  Iterable<String> get _configuredSecrets => <String>[
        _licenseKey,
        if (_login != null) _login,
        if (_password != null) _password,
        if (_pinCode != null) _pinCode,
        if (_accessToken != null) _accessToken!,
      ];

  /// Authenticates the cashier against `POST /api/v1/cashier/signin` and caches the Bearer JWT.
  ///
  /// Concurrent calls coalesce onto a single in-flight signin request.
  Future<void> signIn() {
    final inFlight = _signInInFlight;
    if (inFlight != null) {
      return inFlight;
    }
    late final Future<void> future;
    future = () async {
      try {
        await _performSignIn();
      } finally {
        if (identical(_signInInFlight, future)) {
          _signInInFlight = null;
        }
      }
    }();
    _signInInFlight = future;
    return future;
  }

  Future<void> _performSignIn() async {
    const endpoint = '/api/v1/cashier/signin';
    final body = (_pinCode != null && _pinCode.isNotEmpty)
        ? <String, Object?>{'pin_code': _pinCode}
        : <String, Object?>{'login': _login, 'password': _password};

    final response = await _transport.send(
      method: 'POST',
      endpointPath: endpoint,
      headers: <String, String>{
        'X-License-Key': _licenseKey,
        'Accept': 'application/json',
        'X-Client-Name': 'InventoryOS',
        'X-Client-Version': '3.0',
      },
      contentType: 'application/json; charset=utf-8',
      body: jsonEncode(body),
    );

    if (response.isServerError) {
      throw AdapterHttpException(
        code: 'UPSTREAM_5XX',
        endpoint: endpoint,
        statusCode: response.statusCode,
        message: 'Checkbox ПРРО signin service unavailable (${response.statusCode})',
      );
    }
    if (!response.isSuccess) {
      throw AdapterHttpException(
        code: 'AUTH_FAILED',
        endpoint: endpoint,
        statusCode: response.statusCode,
        message: 'Checkbox ПРРО cashier signin rejected (${response.statusCode})',
      );
    }

    final json = response.decodeJsonObject(endpoint: endpoint);
    final rawToken = (json['access_token'] ?? json['accessToken'])?.toString().trim();
    if (rawToken == null || rawToken.isEmpty) {
      throw AdapterHttpException(
        code: 'AUTH_INVALID_RESPONSE',
        endpoint: endpoint,
        statusCode: response.statusCode,
        message: 'Checkbox ПРРО signin response missing access_token',
      );
    }
    _accessToken = rawToken;
  }

  /// Sends an authenticated POST request, automatically signing in if needed and retrying ONCE
  /// on HTTP `401` after refreshing the cached JWT.
  ///
  /// Uses compare-and-clear against `usedToken` so a stale `401` from a parallel request never
  /// wipes a freshly refreshed JWT.
  Future<BoundedHttpResponse> _postAuthenticated(
    String endpointPath,
    Map<String, Object?> payload,
  ) async {
    if (_accessToken == null || _accessToken!.isEmpty) {
      await signIn();
    }

    Future<BoundedHttpResponse> sendOnce(String token) {
      return _transport.send(
        method: 'POST',
        endpointPath: endpointPath,
        headers: <String, String>{
          HttpHeaders.authorizationHeader: 'Bearer $token',
          'X-License-Key': _licenseKey,
          'Accept': 'application/json',
          'X-Client-Name': 'InventoryOS',
          'X-Client-Version': '3.0',
        },
        contentType: 'application/json; charset=utf-8',
        body: jsonEncode(payload),
      );
    }

    var usedToken = _accessToken ?? '';
    var response = await sendOnce(usedToken);
    if (response.statusCode == HttpStatus.unauthorized) {
      if (_accessToken == usedToken) {
        _accessToken = null;
        await signIn();
      } else if (_accessToken == null || _accessToken!.isEmpty) {
        await signIn();
      }
      usedToken = _accessToken ?? '';
      response = await sendOnce(usedToken);
      if (response.statusCode == HttpStatus.unauthorized) {
        if (_accessToken == usedToken) {
          _accessToken = null;
        }
        throw AdapterHttpException(
          code: 'AUTH_FAILED',
          endpoint: endpointPath,
          statusCode: HttpStatus.unauthorized,
          message: 'Checkbox ПРРО rejected refreshed cashier token (401)',
        );
      }
    }
    return response;
  }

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
      cashierIdOverride: sale.cashierId,
      shiftIdOverride: sale.shiftId,
      paymentIntents: payments,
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
    String? idempotencyId,
    String? cashierIdOverride,
    String? shiftIdOverride,
    List<PaymentIntent>? paymentIntents,
  }) async {
    assertDomain(saleId.trim().isNotEmpty, 'INVALID_SALE_ID', 'saleId must not be empty');
    assertNonNegativeMinor(totalMinor, 'prro.totalMinor');
    assertNonNegativeMinor(taxMinor, 'prro.taxMinor');

    final ts = issuedAt ?? clock.nowUtc().toIso8601String();
    final receiptId = (idempotencyId != null && idempotencyId.trim().isNotEmpty)
        ? idempotencyId.trim()
        : _deterministicReceiptId('sell', saleId);
    final effectiveCashierId = cashierIdOverride ?? cashierId;
    final effectiveShiftId = shiftIdOverride ?? shiftId;

    final requestPayload = _buildSellPayload(
      receiptId: receiptId,
      saleId: saleId,
      totalMinor: totalMinor,
      taxMinor: taxMinor,
      currency: currency,
      lines: lines,
      paymentMethods: paymentMethods,
      paymentIntents: paymentIntents,
      cashierId: effectiveCashierId,
      shiftId: effectiveShiftId,
      issuedAt: ts,
    );

    const endpoint = '/api/v1/receipts/sell';
    try {
      final response = await _postAuthenticated(endpoint, requestPayload);
      if (response.isServerError) {
        throw AdapterHttpException(
          code: 'UPSTREAM_5XX',
          endpoint: endpoint,
          statusCode: response.statusCode,
          message: 'Checkbox ПРРО sell returned ${response.statusCode}',
        );
      }
      if (!response.isSuccess) {
        throw AdapterHttpException(
          code: 'PRRO_REJECTED',
          endpoint: endpoint,
          statusCode: response.statusCode,
          message: _extractSafeUpstreamError(response, fallback: 'Checkbox ПРРО rejected sell receipt'),
        );
      }

      final json = response.decodeJsonObject(endpoint: endpoint);
      final fiscalNumber = _extractFiscalNumber(json, fallbackId: receiptId);
      final taxQrUri = _extractTaxQrUri(
        json,
        fiscalNumber: fiscalNumber,
        amountMinor: totalMinor,
        currency: currency,
        isReturn: false,
      );
      final fiscalSig = await _computeOrExtractSignature(
        json: json,
        type: 'prro_sale_receipt',
        referenceId: saleId,
        fiscalNumber: fiscalNumber,
        amountMinor: totalMinor,
        taxMinor: taxMinor,
        currency: currency,
        offlineMode: false,
        issuedAt: ts,
      );

      final eReceipt = _buildSafeEReceipt(
        type: 'prro_sale_receipt',
        saleId: saleId,
        fiscalNumber: fiscalNumber,
        totalMinor: totalMinor,
        taxMinor: taxMinor,
        currency: currency,
        paymentMethods: paymentMethods,
        lines: lines,
        taxQrUri: taxQrUri,
        offlineMode: false,
        issuedAt: ts,
        idempotencyId: receiptId,
        cashierId: effectiveCashierId,
        shiftId: effectiveShiftId,
      );

      return PrroFiscalReceipt(
        saleId: saleId,
        fiscalNumber: fiscalNumber,
        fiscalSignature: fiscalSig,
        taxQrUri: taxQrUri,
        eReceiptPayload: eReceipt,
        totalMinor: totalMinor,
        currency: currency,
        offlineMode: false,
        queuedOffline: false,
        issuedAt: ts,
      );
    } catch (error) {
      if (!_isOfflineFallbackTrigger(error)) {
        rethrow;
      }
      return _fallbackOfflineSale(
        receiptId: receiptId,
        saleId: saleId,
        totalMinor: totalMinor,
        taxMinor: taxMinor,
        currency: currency,
        lines: lines,
        paymentMethods: paymentMethods,
        requestPayload: requestPayload,
        cashierId: effectiveCashierId,
        shiftId: effectiveShiftId,
        issuedAt: ts,
      );
    }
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
    String? idempotencyId,
    String? cashierIdOverride,
    String? shiftIdOverride,
    int? taxMinor,
  }) async {
    assertDomain(refundId.trim().isNotEmpty, 'INVALID_REFUND_ID', 'refundId must not be empty');
    assertDomain(saleId.trim().isNotEmpty, 'INVALID_SALE_ID', 'saleId must not be empty');
    assertPositiveMinor(amountMinor, 'prro.returnAmountMinor');

    final ts = issuedAt ?? clock.nowUtc().toIso8601String();
    final receiptId = (idempotencyId != null && idempotencyId.trim().isNotEmpty)
        ? idempotencyId.trim()
        : _deterministicReceiptId('return', refundId);
    final effectiveCashierId = cashierIdOverride ?? cashierId;
    final effectiveShiftId = shiftIdOverride ?? shiftId;
    final effectiveTaxMinor = taxMinor ?? 0;

    final requestPayload = _buildReturnPayload(
      receiptId: receiptId,
      refundId: refundId,
      saleId: saleId,
      originalFiscalNumber: originalFiscalNumber,
      amountMinor: amountMinor,
      taxMinor: effectiveTaxMinor,
      currency: currency,
      reason: reason,
      cashierId: effectiveCashierId,
      shiftId: effectiveShiftId,
      issuedAt: ts,
    );

    const endpoint = '/api/v1/receipts/return';
    try {
      final response = await _postAuthenticated(endpoint, requestPayload);
      if (response.isServerError) {
        throw AdapterHttpException(
          code: 'UPSTREAM_5XX',
          endpoint: endpoint,
          statusCode: response.statusCode,
          message: 'Checkbox ПРРО return returned ${response.statusCode}',
        );
      }
      if (!response.isSuccess) {
        throw AdapterHttpException(
          code: 'PRRO_REJECTED',
          endpoint: endpoint,
          statusCode: response.statusCode,
          message: _extractSafeUpstreamError(response, fallback: 'Checkbox ПРРО rejected return receipt'),
        );
      }

      final json = response.decodeJsonObject(endpoint: endpoint);
      final fiscalNumber = _extractFiscalNumber(json, fallbackId: receiptId);
      final taxQrUri = _extractTaxQrUri(
        json,
        fiscalNumber: fiscalNumber,
        amountMinor: amountMinor,
        currency: currency,
        isReturn: true,
      );
      final fiscalSig = await _computeOrExtractSignature(
        json: json,
        type: 'prro_return_receipt',
        referenceId: refundId,
        fiscalNumber: fiscalNumber,
        amountMinor: amountMinor,
        taxMinor: effectiveTaxMinor,
        currency: currency,
        offlineMode: false,
        issuedAt: ts,
      );

      final eReceipt = _buildSafeReturnEReceipt(
        refundId: refundId,
        saleId: saleId,
        originalFiscalNumber: originalFiscalNumber,
        fiscalNumber: fiscalNumber,
        amountMinor: amountMinor,
        currency: currency,
        reason: reason,
        taxQrUri: taxQrUri,
        offlineMode: false,
        issuedAt: ts,
        idempotencyId: receiptId,
        cashierId: effectiveCashierId,
        shiftId: effectiveShiftId,
      );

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
        offlineMode: false,
        queuedOffline: false,
        issuedAt: ts,
      );
    } catch (error) {
      if (!_isOfflineFallbackTrigger(error)) {
        rethrow;
      }
      return _fallbackOfflineReturn(
        receiptId: receiptId,
        refundId: refundId,
        saleId: saleId,
        originalFiscalNumber: originalFiscalNumber,
        amountMinor: amountMinor,
        taxMinor: effectiveTaxMinor,
        currency: currency,
        reason: reason,
        requestPayload: requestPayload,
        cashierId: effectiveCashierId,
        shiftId: effectiveShiftId,
        issuedAt: ts,
      );
    }
  }

  /// Replays queued offline blackout receipts to Checkbox ПРРО idempotently.
  ///
  /// - Single-flight guarded: concurrent calls coalesce onto the active flush future.
  /// - Confirmed `2xx` responses and idempotent duplicate responses (`409` or explicit
  ///   already-exists error codes) remove ONLY that entry by `idempotencyId`.
  /// - Failures (`SocketException`, `TimeoutException`, `5xx`, or other errors) update retry
  ///   metadata in-place so any new offline receipts enqueued mid-flush are 100% preserved.
  Future<OfflineFlushReport> flushOfflineQueue() {
    final inFlight = _flushInFlight;
    if (inFlight != null) {
      return inFlight;
    }
    late final Future<OfflineFlushReport> future;
    future = () async {
      try {
        return await _runFlushOfflineQueue();
      } finally {
        if (identical(_flushInFlight, future)) {
          _flushInFlight = null;
        }
      }
    }();
    _flushInFlight = future;
    return future;
  }

  Future<OfflineFlushReport> _runFlushOfflineQueue() async {
    if (_outbox.isEmpty) {
      return OfflineFlushReport(
        attempted: 0,
        flushed: 0,
        failed: 0,
        remaining: 0,
        syncedFiscalNumbers: const <String, String>{},
        errors: const <String>[],
      );
    }

    final snapshot = List<CheckboxOfflineOutboxEntry>.of(_outbox);
    final syncedNumbers = <String, String>{};
    final errors = <String>[];
    var flushedCount = 0;
    var failedCount = 0;

    for (final entry in snapshot) {
      try {
        final response = await _postAuthenticated(entry.endpointPath, entry.requestPayload);
        if (response.isSuccess || _isIdempotentAlreadyExists(response)) {
          String onlineFiscalNumber = entry.offlineFiscalCode;
          try {
            final json = response.decodeJsonObject(endpoint: entry.endpointPath);
            onlineFiscalNumber = _extractFiscalNumber(
              json,
              fallbackId: entry.offlineFiscalCode,
            );
          } catch (_) {
            // 2xx / 409 without JSON body still confirms idempotent persistence.
          }
          _outbox.removeWhere((e) => e.idempotencyId == entry.idempotencyId);
          syncedNumbers[entry.idempotencyId] = onlineFiscalNumber;
          _markHistorySynced(entry.idempotencyId, onlineFiscalNumber);
          await _onOfflineEntryFlushed?.call(entry, onlineFiscalNumber);
          flushedCount++;
        } else {
          final safeErr = _extractSafeUpstreamError(
            response,
            fallback: 'HTTP ${response.statusCode} flushing offline receipt ${entry.idempotencyId}',
          );
          final idx = _outbox.indexWhere((e) => e.idempotencyId == entry.idempotencyId);
          if (idx >= 0) {
            _outbox[idx] = _outbox[idx].withFailure(safeErr);
          }
          errors.add(safeErr);
          failedCount++;
        }
      } catch (error) {
        final safeErr = sanitizeUpstreamMessage(
          error.toString(),
          _configuredSecrets,
        );
        final idx = _outbox.indexWhere((e) => e.idempotencyId == entry.idempotencyId);
        if (idx >= 0) {
          _outbox[idx] = _outbox[idx].withFailure(safeErr);
        }
        errors.add(safeErr);
        failedCount++;
      }
    }

    return OfflineFlushReport(
      attempted: snapshot.length,
      flushed: flushedCount,
      failed: failedCount,
      remaining: _outbox.length,
      syncedFiscalNumbers: syncedNumbers,
      errors: errors,
    );
  }

  @override
  Future<int> syncOfflineQueue() async {
    final report = await flushOfflineQueue();
    return report.flushed;
  }

  void close({bool force = false}) {
    _transport.close(force: force);
  }

  Future<PrroFiscalReceipt> _fallbackOfflineSale({
    required String receiptId,
    required String saleId,
    required int totalMinor,
    required int taxMinor,
    required String currency,
    required List<Map<String, Object?>> lines,
    required List<String> paymentMethods,
    required Map<String, Object?> requestPayload,
    required String? cashierId,
    required String? shiftId,
    required String issuedAt,
  }) async {
    final cached = _offlineSaleReceiptCache[receiptId];
    if (cached != null) {
      return cached;
    }

    CheckboxOfflineOutboxEntry? existing;
    for (final entry in _outbox) {
      if (entry.idempotencyId == receiptId) {
        existing = entry;
        break;
      }
    }

    final String offlineCode;
    final String effectiveIssuedAt;
    if (existing != null) {
      offlineCode = existing.offlineFiscalCode;
      effectiveIssuedAt = existing.queuedAt;
    } else {
      offlineCode = _offlineCodePool.allocateNext(isReturn: false);
      effectiveIssuedAt = issuedAt;
      final queuedPayload = Map<String, Object?>.of(requestPayload)
        ..['fiscal_code'] = offlineCode
        ..['offline'] = true;

      final outboxEntry = CheckboxOfflineOutboxEntry(
        idempotencyId: receiptId,
        documentType: 'sell',
        referenceId: saleId,
        offlineFiscalCode: offlineCode,
        endpointPath: '/api/v1/receipts/sell',
        requestPayload: queuedPayload,
        queuedAt: effectiveIssuedAt,
      );
      _outbox.add(outboxEntry);
      await _onEnqueueOffline?.call(outboxEntry);
    }

    final taxQrUri = _buildTaxQrUri(
      fiscalNumber: offlineCode,
      amountMinor: totalMinor,
      currency: currency,
      isReturn: false,
    );
    final fiscalSig = await _computeOrExtractSignature(
      json: const <String, Object?>{},
      type: 'prro_sale_receipt',
      referenceId: saleId,
      fiscalNumber: offlineCode,
      amountMinor: totalMinor,
      taxMinor: taxMinor,
      currency: currency,
      offlineMode: true,
      issuedAt: effectiveIssuedAt,
    );
    final eReceipt = _buildSafeEReceipt(
      type: 'prro_sale_receipt',
      saleId: saleId,
      fiscalNumber: offlineCode,
      totalMinor: totalMinor,
      taxMinor: taxMinor,
      currency: currency,
      paymentMethods: paymentMethods,
      lines: lines,
      taxQrUri: taxQrUri,
      offlineMode: true,
      issuedAt: effectiveIssuedAt,
      idempotencyId: receiptId,
      cashierId: cashierId,
      shiftId: shiftId,
    );

    if (existing == null) {
      _offlineHistory.add(
        OfflineFiscalQueueEntry(
          queueId: receiptId,
          documentType: 'prro_sale_receipt',
          referenceId: saleId,
          offlineFiscalNumber: offlineCode,
          payload: eReceipt,
          queuedAt: effectiveIssuedAt,
        ),
      );
    }

    final receipt = PrroFiscalReceipt(
      saleId: saleId,
      fiscalNumber: offlineCode,
      fiscalSignature: fiscalSig,
      taxQrUri: taxQrUri,
      eReceiptPayload: eReceipt,
      totalMinor: totalMinor,
      currency: currency,
      offlineMode: true,
      queuedOffline: true,
      issuedAt: effectiveIssuedAt,
    );
    _offlineSaleReceiptCache[receiptId] = receipt;
    return receipt;
  }

  Future<PrroReturnReceipt> _fallbackOfflineReturn({
    required String receiptId,
    required String refundId,
    required String saleId,
    required String? originalFiscalNumber,
    required int amountMinor,
    required int taxMinor,
    required String currency,
    required String reason,
    required Map<String, Object?> requestPayload,
    required String? cashierId,
    required String? shiftId,
    required String issuedAt,
  }) async {
    final cached = _offlineReturnReceiptCache[receiptId];
    if (cached != null) {
      return cached;
    }

    CheckboxOfflineOutboxEntry? existing;
    for (final entry in _outbox) {
      if (entry.idempotencyId == receiptId) {
        existing = entry;
        break;
      }
    }

    final String offlineCode;
    final String effectiveIssuedAt;
    if (existing != null) {
      offlineCode = existing.offlineFiscalCode;
      effectiveIssuedAt = existing.queuedAt;
    } else {
      offlineCode = _offlineCodePool.allocateNext(isReturn: true);
      effectiveIssuedAt = issuedAt;
      final queuedPayload = Map<String, Object?>.of(requestPayload)
        ..['fiscal_code'] = offlineCode
        ..['offline'] = true;

      final outboxEntry = CheckboxOfflineOutboxEntry(
        idempotencyId: receiptId,
        documentType: 'return',
        referenceId: refundId,
        offlineFiscalCode: offlineCode,
        endpointPath: '/api/v1/receipts/return',
        requestPayload: queuedPayload,
        queuedAt: effectiveIssuedAt,
      );
      _outbox.add(outboxEntry);
      await _onEnqueueOffline?.call(outboxEntry);
    }

    final taxQrUri = _buildTaxQrUri(
      fiscalNumber: offlineCode,
      amountMinor: amountMinor,
      currency: currency,
      isReturn: true,
    );
    final fiscalSig = await _computeOrExtractSignature(
      json: const <String, Object?>{},
      type: 'prro_return_receipt',
      referenceId: refundId,
      fiscalNumber: offlineCode,
      amountMinor: amountMinor,
      taxMinor: taxMinor,
      currency: currency,
      offlineMode: true,
      issuedAt: effectiveIssuedAt,
    );
    final eReceipt = _buildSafeReturnEReceipt(
      refundId: refundId,
      saleId: saleId,
      originalFiscalNumber: originalFiscalNumber,
      fiscalNumber: offlineCode,
      amountMinor: amountMinor,
      currency: currency,
      reason: reason,
      taxQrUri: taxQrUri,
      offlineMode: true,
      issuedAt: effectiveIssuedAt,
      idempotencyId: receiptId,
      cashierId: cashierId,
      shiftId: shiftId,
    );

    if (existing == null) {
      _offlineHistory.add(
        OfflineFiscalQueueEntry(
          queueId: receiptId,
          documentType: 'prro_return_receipt',
          referenceId: refundId,
          offlineFiscalNumber: offlineCode,
          payload: eReceipt,
          queuedAt: effectiveIssuedAt,
        ),
      );
    }

    final receipt = PrroReturnReceipt(
      refundId: refundId,
      saleId: saleId,
      originalFiscalNumber: originalFiscalNumber,
      fiscalNumber: offlineCode,
      fiscalSignature: fiscalSig,
      taxQrUri: taxQrUri,
      eReceiptPayload: eReceipt,
      amountMinor: amountMinor,
      currency: currency,
      offlineMode: true,
      queuedOffline: true,
      issuedAt: effectiveIssuedAt,
    );
    _offlineReturnReceiptCache[receiptId] = receipt;
    return receipt;
  }

  Map<String, Object?> _buildSellPayload({
    required String receiptId,
    required String saleId,
    required int totalMinor,
    required int taxMinor,
    required String currency,
    required List<Map<String, Object?>> lines,
    required List<String> paymentMethods,
    required List<PaymentIntent>? paymentIntents,
    required String? cashierId,
    required String? shiftId,
    required String issuedAt,
  }) {
    final goods = <Map<String, Object?>>[];
    if (lines.isEmpty) {
      goods.add(<String, Object?>{
        'good': <String, Object?>{
          'code': saleId,
          'name': 'POS Sale $saleId',
          'price': totalMinor,
          'tax': <int>[_vatCodeForAmounts(totalMinor: totalMinor, taxMinor: taxMinor)],
        },
        'quantity': 1000,
        'is_return': false,
      });
    } else {
      // Derive tax-inclusive line totals so sum(good.price * quantity / 1000 - discounts)
      // matches totalMinor (sum(payments)) to 1 kopiyka on every taxed or discounted sale.
      final qtyMillis = <int>[];
      final targetLineTotals = <int>[];
      var targetSum = 0;

      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        final qty = (line['quantity'] as num?)?.toDouble() ?? 1.0;
        final qtyMilli = (qty * 1000).round().clamp(1, 1000000000);
        qtyMillis.add(qtyMilli);

        final lineTaxMinor = (line['taxMinor'] as int?) ?? 0;
        final int lineTotal;
        if (line['lineTotalMinor'] is int) {
          lineTotal = (line['lineTotalMinor'] as int).clamp(0, 1 << 62);
        } else if (line['unitPriceMinor'] is int) {
          final preTax = ((line['unitPriceMinor'] as int) * qty).round();
          lineTotal = (preTax + lineTaxMinor).clamp(0, 1 << 62);
        } else {
          lineTotal = lines.length == 1 ? totalMinor : 0;
        }
        targetLineTotals.add(lineTotal);
        targetSum += lineTotal;
      }

      // Absorb any order-level rounding remainder deterministically on the last line.
      final remainder = totalMinor - targetSum;
      if (remainder != 0 && targetLineTotals.isNotEmpty) {
        final adjusted = targetLineTotals.last + remainder;
        if (adjusted >= 0) {
          targetLineTotals[targetLineTotals.length - 1] = adjusted;
        }
      }

      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        final code = (line['itemTypeId'] ?? line['itemId'] ?? line['sku'] ?? line['code'] ?? 'ITEM-${i + 1}')
            .toString();
        final name = (line['label'] ?? line['name'] ?? code).toString();
        final qtyMilli = qtyMillis[i];
        final targetLineTotal = targetLineTotals[i];
        final lineTaxMinor = (line['taxMinor'] as int?) ?? 0;

        // Ceiling unit price guarantees computedLineTotal >= targetLineTotal, so any
        // fractional-quantity remainder is represented cleanly as a non-negative line discount.
        final taxInclusiveUnitPrice = targetLineTotal == 0
            ? 0
            : ((targetLineTotal * 1000) + qtyMilli - 1) ~/ qtyMilli;
        final computedLineTotal = ((taxInclusiveUnitPrice * qtyMilli) + 500) ~/ 1000;
        final roundingDiscount = computedLineTotal - targetLineTotal;

        final vatCode = _resolveLineVatCode(
          line: line,
          lineTotalMinor: targetLineTotal,
          lineTaxMinor: lineTaxMinor,
        );
        goods.add(<String, Object?>{
          'good': <String, Object?>{
            'code': code,
            'name': name,
            'price': taxInclusiveUnitPrice,
            'tax': <int>[vatCode],
          },
          'quantity': qtyMilli,
          'is_return': false,
          if (roundingDiscount > 0)
            'discounts': <Map<String, Object?>>[
              <String, Object?>{
                'type': 'DISCOUNT',
                'mode': 'VALUE',
                'value': roundingDiscount,
                'name': 'Rounding adjustment',
              },
            ],
        });
      }
    }

    final payments = <Map<String, Object?>>[];
    if (paymentIntents != null && paymentIntents.isNotEmpty) {
      for (final intent in paymentIntents) {
        final isCash = intent.method == PaymentMethod.cash;
        payments.add(<String, Object?>{
          'type': isCash ? 'CASH' : 'CASHLESS',
          'value': intent.amountMinor,
          'label': intent.method.wireName,
        });
      }
    } else if (paymentMethods.isEmpty) {
      payments.add(<String, Object?>{
        'type': 'CASHLESS',
        'value': totalMinor,
        'label': 'default',
      });
    } else if (paymentMethods.length == 1) {
      final method = paymentMethods.first;
      payments.add(<String, Object?>{
        'type': method == 'cash' ? 'CASH' : 'CASHLESS',
        'value': totalMinor,
        'label': method,
      });
    } else {
      final baseShare = totalMinor ~/ paymentMethods.length;
      final remainder = totalMinor - (baseShare * paymentMethods.length);
      for (var i = 0; i < paymentMethods.length; i++) {
        final method = paymentMethods[i];
        payments.add(<String, Object?>{
          'type': method == 'cash' ? 'CASH' : 'CASHLESS',
          'value': i == 0 ? baseShare + remainder : baseShare,
          'label': method,
        });
      }
    }

    return <String, Object?>{
      'id': receiptId,
      if (cashierId != null && cashierId.isNotEmpty) 'cashier_id': cashierId,
      if (shiftId != null && shiftId.isNotEmpty) 'shift_id': shiftId,
      'goods': goods,
      'payments': payments,
      'rounding': false,
      'context': <String, Object?>{
        'sale_id': saleId,
        'registrar_fiscal_id': registrarFiscalId,
        'total_minor': totalMinor,
        'tax_minor': taxMinor,
        'currency': currency,
        'issued_at': issuedAt,
        if (cashierId != null && cashierId.isNotEmpty) 'cashier_id': cashierId,
        if (shiftId != null && shiftId.isNotEmpty) 'shift_id': shiftId,
      },
    };
  }

  Map<String, Object?> _buildReturnPayload({
    required String receiptId,
    required String refundId,
    required String saleId,
    required String? originalFiscalNumber,
    required int amountMinor,
    required int taxMinor,
    required String currency,
    required String reason,
    required String? cashierId,
    required String? shiftId,
    required String issuedAt,
  }) {
    final vatCode = _vatCodeForAmounts(totalMinor: amountMinor, taxMinor: taxMinor);
    return <String, Object?>{
      'id': receiptId,
      if (cashierId != null && cashierId.isNotEmpty) 'cashier_id': cashierId,
      if (shiftId != null && shiftId.isNotEmpty) 'shift_id': shiftId,
      if (originalFiscalNumber != null && originalFiscalNumber.isNotEmpty)
        'related_receipt_id': originalFiscalNumber,
      'goods': <Map<String, Object?>>[
        <String, Object?>{
          'good': <String, Object?>{
            'code': 'RETURN-$saleId',
            'name': reason.trim().isEmpty ? 'Return $refundId' : reason.trim(),
            'price': amountMinor,
            'tax': <int>[vatCode],
          },
          'quantity': 1000,
          'is_return': true,
        },
      ],
      'payments': <Map<String, Object?>>[
        <String, Object?>{
          'type': 'CASHLESS',
          'value': amountMinor,
          'label': 'return',
        },
      ],
      'context': <String, Object?>{
        'refund_id': refundId,
        'sale_id': saleId,
        if (originalFiscalNumber != null && originalFiscalNumber.isNotEmpty)
          'original_fiscal_number': originalFiscalNumber,
        'registrar_fiscal_id': registrarFiscalId,
        'amount_minor': amountMinor,
        'tax_minor': taxMinor,
        'currency': currency,
        'reason': reason,
        'issued_at': issuedAt,
        if (cashierId != null && cashierId.isNotEmpty) 'cashier_id': cashierId,
        if (shiftId != null && shiftId.isNotEmpty) 'shift_id': shiftId,
      },
    };
  }

  int _resolveLineVatCode({
    required Map<String, Object?> line,
    required int lineTotalMinor,
    required int lineTaxMinor,
  }) {
    final explicitCode = line['taxCode'] ?? line['vatCode'];
    if (explicitCode is int) {
      return explicitCode;
    }
    final explicitBps = line['taxBps'] ?? line['vatRateBps'];
    if (explicitBps is int) {
      return _vatCodeForBps(explicitBps);
    }
    return _vatCodeForAmounts(totalMinor: lineTotalMinor, taxMinor: lineTaxMinor);
  }

  int _vatCodeForAmounts({required int totalMinor, required int taxMinor}) {
    if (taxMinor <= 0) {
      return 3; // 0% / VAT exempt
    }
    final netBase = totalMinor - taxMinor;
    if (netBase <= 0) {
      return defaultVatTaxCode;
    }
    final approxBps = ((taxMinor * 10000) / netBase).round();
    return _vatCodeForBps(approxBps);
  }

  int _vatCodeForBps(int bps) {
    if (bps <= 0) return 3; // 0%
    if (bps >= 1800) return 1; // 20%
    if (bps >= 1200) return 4; // 14%
    if (bps >= 500) return 2; // 7%
    return defaultVatTaxCode;
  }

  bool _isOfflineFallbackTrigger(Object error) {
    if (error is SocketException || error is TimeoutException || error is HttpException) {
      return true;
    }
    if (error is AdapterHttpException && error.code == 'UPSTREAM_5XX') {
      return true;
    }
    return false;
  }

  bool _isIdempotentAlreadyExists(BoundedHttpResponse response) {
    if (response.statusCode == HttpStatus.conflict) {
      return true;
    }
    if (response.statusCode == HttpStatus.badRequest || response.statusCode == 422) {
      final lower = response.bodyText.toLowerCase();
      return lower.contains('already_exists') ||
          lower.contains('already exists') ||
          lower.contains('duplicate');
    }
    return false;
  }

  String _extractFiscalNumber(Map<String, Object?> json, {required String fallbackId}) {
    final raw = (json['fiscal_code'] ?? json['fiscal_number'] ?? json['fiscalNumber'] ?? json['id'])
        ?.toString()
        .trim();
    return (raw != null && raw.isNotEmpty) ? raw : fallbackId;
  }

  String _extractTaxQrUri(
    Map<String, Object?> json, {
    required String fiscalNumber,
    required int amountMinor,
    required String currency,
    required bool isReturn,
  }) {
    final raw = (json['tax_url'] ?? json['qr_url'] ?? json['taxQrUri'])?.toString().trim();
    if (raw != null && raw.isNotEmpty) {
      return raw;
    }
    return _buildTaxQrUri(
      fiscalNumber: fiscalNumber,
      amountMinor: amountMinor,
      currency: currency,
      isReturn: isReturn,
    );
  }

  String _buildTaxQrUri({
    required String fiscalNumber,
    required int amountMinor,
    required String currency,
    required bool isReturn,
  }) {
    final amountMajor = (amountMinor / 100.0).toStringAsFixed(2);
    final signedMajor = isReturn ? '-$amountMajor' : amountMajor;
    return 'https://cabinet.tax.gov.ua/cashregs/check'
        '?id=${Uri.encodeQueryComponent(fiscalNumber)}'
        '&fn=${Uri.encodeQueryComponent(registrarFiscalId)}'
        '&sm=$signedMajor'
        '&cur=${Uri.encodeQueryComponent(currency)}';
  }

  Future<String> _computeOrExtractSignature({
    required Map<String, Object?> json,
    required String type,
    required String referenceId,
    required String fiscalNumber,
    required int amountMinor,
    required int taxMinor,
    required String currency,
    required bool offlineMode,
    required String issuedAt,
  }) async {
    final upstreamSig = (json['fiscal_signature'] ?? json['signature'])?.toString().trim();
    if (upstreamSig != null && upstreamSig.isNotEmpty) {
      return sanitizeUpstreamMessage(upstreamSig, _configuredSecrets, maxLength: 512);
    }
    final sigPayload = CanonicalJson.encode(<String, Object?>{
      'type': type,
      'referenceId': referenceId,
      'fiscalNumber': fiscalNumber,
      'registrarFiscalId': registrarFiscalId,
      'amountMinor': amountMinor,
      'taxMinor': taxMinor,
      'currency': currency,
      'offlineMode': offlineMode,
      'issuedAt': issuedAt,
    });
    if (signer != null) {
      return (await signer!.sign(sigPayload)).value;
    }
    return CanonicalJson.sha256StringHex(sigPayload);
  }

  Map<String, Object?> _buildSafeEReceipt({
    required String type,
    required String saleId,
    required String fiscalNumber,
    required int totalMinor,
    required int taxMinor,
    required String currency,
    required List<String> paymentMethods,
    required List<Map<String, Object?>> lines,
    required String taxQrUri,
    required bool offlineMode,
    required String issuedAt,
    required String idempotencyId,
    required String? cashierId,
    required String? shiftId,
  }) =>
      <String, Object?>{
        'type': type,
        'provider': 'checkbox_prro_v1',
        'idempotencyId': idempotencyId,
        'merchantName': merchantName,
        'merchantTaxId': merchantTaxId,
        'registrarFiscalId': registrarFiscalId,
        if (cashierId != null && cashierId.isNotEmpty) 'cashierId': cashierId,
        if (shiftId != null && shiftId.isNotEmpty) 'shiftId': shiftId,
        'fiscalNumber': fiscalNumber,
        'saleId': saleId,
        'totalMinor': totalMinor,
        'taxMinor': taxMinor,
        'currency': currency,
        'paymentMethods': paymentMethods,
        'lines': lines,
        'taxQrUri': taxQrUri,
        'deliveryChannels': const <String>['qr', 'sms', 'email'],
        'offlineMode': offlineMode,
        'issuedAt': issuedAt,
      };

  Map<String, Object?> _buildSafeReturnEReceipt({
    required String refundId,
    required String saleId,
    required String? originalFiscalNumber,
    required String fiscalNumber,
    required int amountMinor,
    required String currency,
    required String reason,
    required String taxQrUri,
    required bool offlineMode,
    required String issuedAt,
    required String idempotencyId,
    required String? cashierId,
    required String? shiftId,
  }) =>
      <String, Object?>{
        'type': 'prro_return_receipt',
        'provider': 'checkbox_prro_v1',
        'idempotencyId': idempotencyId,
        'merchantName': merchantName,
        'merchantTaxId': merchantTaxId,
        'registrarFiscalId': registrarFiscalId,
        if (cashierId != null && cashierId.isNotEmpty) 'cashierId': cashierId,
        if (shiftId != null && shiftId.isNotEmpty) 'shiftId': shiftId,
        'fiscalNumber': fiscalNumber,
        'originalFiscalNumber': originalFiscalNumber,
        'refundId': refundId,
        'saleId': saleId,
        'amountMinor': amountMinor,
        'currency': currency,
        'reason': reason,
        'taxQrUri': taxQrUri,
        'deliveryChannels': const <String>['qr', 'sms', 'email'],
        'offlineMode': offlineMode,
        'issuedAt': issuedAt,
      };

  void _markHistorySynced(String queueId, String onlineFiscalNumber) {
    for (var i = 0; i < _offlineHistory.length; i++) {
      if (_offlineHistory[i].queueId == queueId && !_offlineHistory[i].synced) {
        _offlineHistory[i] = _offlineHistory[i].markSynced(onlineFiscalNumber);
      }
    }
  }

  String _extractSafeUpstreamError(
    BoundedHttpResponse response, {
    required String fallback,
  }) {
    if (response.bodyBytes.isEmpty) {
      return '$fallback (status ${response.statusCode})';
    }
    try {
      final decoded = jsonDecode(response.bodyText);
      if (decoded is Map) {
        final msg = decoded['message'] ?? decoded['detail'] ?? decoded['error'];
        if (msg != null && msg.toString().trim().isNotEmpty) {
          return sanitizeUpstreamMessage(msg.toString(), _configuredSecrets);
        }
      }
    } catch (_) {
      // Ignore malformed error body; return sanitized fallback.
    }
    return sanitizeUpstreamMessage(
      '$fallback (status ${response.statusCode})',
      _configuredSecrets,
    );
  }

  /// Generates a deterministic UUID-shaped idempotency ID from operation + reference.
  static String _deterministicReceiptId(String kind, String ref) {
    final hex = sha256.convert(utf8.encode('inventoryos:checkbox:$kind:$ref')).toString();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-4${hex.substring(13, 16)}'
        '-8${hex.substring(17, 20)}-${hex.substring(20, 32)}';
  }

  @override
  String toString() =>
      'CheckboxPrroHttpAdapter(baseUrl: ${baseUrl.origin}, registrarFiscalId: $registrarFiscalId, authenticated: $hasCachedAccessToken, pendingOfflineCount: $pendingOfflineCount)';
}
