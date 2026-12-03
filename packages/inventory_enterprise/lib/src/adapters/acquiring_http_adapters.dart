import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import '../pos/adapters.dart';
import '../pos/pos_models.dart';
import 'http_adapter_security.dart';

final RegExp _hex64Pattern = RegExp(r'^[0-9a-fA-F]{64}$');

// ---------------------------------------------------------------------------
// 1. Monobank Ukrainian QR & Payment Link Acquiring HTTP Adapter
// ---------------------------------------------------------------------------

/// Production Monobank Acquiring HTTP adapter (`dart:io` `HttpClient`) for
/// [PosTenderMethod.qrInstant] and [PosTenderMethod.paymentLink].
///
/// Implements both [QrPaymentAdapter] (for [PosCommerceService]) and [PaymentAdapter]
/// (for [InventoryEngine]).
///
/// Security guarantees:
/// - Rejects non-HTTPS [baseUrl] unless host is explicit loopback (`127.0.0.1`, `localhost`, `::1`).
/// - Enforces bounded connect/request timeouts and a `<= 512 KiB` streaming response cap.
/// - Authenticates via `X-Token` header; never exposes the token in `toString()`, receipts,
///   or exception messages.
/// - Provides constant-time HMAC-SHA256 webhook signature verification with replay skew guard.
final class MonobankQrAcquiringAdapter implements QrPaymentAdapter, PaymentAdapter {
  final Uri baseUrl;
  final int defaultValiditySeconds;
  final String? webhookUrl;
  final String? redirectUrl;
  final Clock clock;

  final String _merchantToken;
  final SecureHttpTransport _transport;

  MonobankQrAcquiringAdapter({
    Uri? baseUrl,
    required String merchantToken,
    this.defaultValiditySeconds = 900,
    this.webhookUrl,
    this.redirectUrl,
    this.clock = const SystemClock(),
    Duration connectTimeout = kDefaultAdapterConnectTimeout,
    Duration requestTimeout = kDefaultAdapterRequestTimeout,
    int maxResponseBytes = kMaxAdapterResponseBytes,
    HttpClient? httpClient,
  })  : baseUrl = validateAdapterBaseUrl(baseUrl ?? Uri.parse('https://api.monobank.ua')),
        _merchantToken = merchantToken.trim(),
        _transport = SecureHttpTransport(
          baseUrl: baseUrl ?? Uri.parse('https://api.monobank.ua'),
          connectTimeout: connectTimeout,
          requestTimeout: requestTimeout,
          maxResponseBytes: maxResponseBytes,
          httpClient: httpClient,
        ) {
    if (_merchantToken.isEmpty) {
      throw ArgumentError.value('', 'merchantToken', 'Monobank X-Token must not be empty');
    }
    if (defaultValiditySeconds <= 0) {
      throw ArgumentError.value(
        defaultValiditySeconds,
        'defaultValiditySeconds',
        'Must be positive',
      );
    }
  }

  Iterable<String> get _configuredSecrets => <String>[_merchantToken];

  /// Constant-time HMAC-SHA256 webhook signature verification with optional replay skew guard.
  static bool verifyWebhookSignature({
    required String payload,
    required String signatureBase64,
    required String sharedSecretHmacKey,
    DateTime? timestamp,
    Duration maxSkew = const Duration(minutes: 5),
    DateTime? now,
  }) {
    if (sharedSecretHmacKey.isEmpty || signatureBase64.trim().isEmpty || maxSkew.isNegative) {
      return false;
    }
    if (timestamp != null) {
      final referenceNow = (now ?? DateTime.now().toUtc()).toUtc();
      final delta = referenceNow.difference(timestamp.toUtc()).abs();
      if (delta > maxSkew) {
        return false;
      }
    }
    final List<int> providedBytes;
    try {
      providedBytes = base64Decode(signatureBase64.trim());
    } catch (_) {
      return false;
    }
    if (providedBytes.isEmpty) {
      return false;
    }
    final expectedBytes =
        Hmac(sha256, utf8.encode(sharedSecretHmacKey)).convert(utf8.encode(payload)).bytes;
    return constantTimeEqualsBytes(providedBytes, expectedBytes);
  }

  @override
  Future<QrPaymentPayload> generateQrPayment({
    required String saleId,
    required int amountMinor,
    required String currency,
    required PosTenderMethod method,
    String? merchantId,
  }) async {
    assertDomain(saleId.trim().isNotEmpty, 'INVALID_SALE_ID', 'saleId must not be empty');
    assertPositiveMinor(amountMinor, 'monobank.amountMinor');
    assertDomain(
      method == PosTenderMethod.qrInstant || method == PosTenderMethod.paymentLink,
      'UNSUPPORTED_TENDER_METHOD',
      'MonobankQrAcquiringAdapter only supports qr_instant and payment_link (got ${method.wireName})',
    );

    const endpoint = '/api/merchant/invoice/create';
    final requestBody = <String, Object?>{
      'amount': amountMinor,
      'ccy': _iso4217NumericCode(currency),
      'merchantPaymInfo': <String, Object?>{
        'reference': saleId,
        'destination': 'InventoryOS POS ${method.wireName} $saleId',
        if (merchantId != null && merchantId.trim().isNotEmpty) 'comment': merchantId.trim(),
      },
      'validity': defaultValiditySeconds,
      'paymentType': 'debit',
      if (webhookUrl != null && webhookUrl!.trim().isNotEmpty) 'webHookUrl': webhookUrl!.trim(),
      if (redirectUrl != null && redirectUrl!.trim().isNotEmpty) 'redirectUrl': redirectUrl!.trim(),
    };

    final response = await _transport.send(
      method: 'POST',
      endpointPath: endpoint,
      headers: <String, String>{
        'X-Token': _merchantToken,
        'Accept': 'application/json',
      },
      contentType: 'application/json; charset=utf-8',
      body: jsonEncode(requestBody),
    );

    if (!response.isSuccess) {
      throw AdapterHttpException(
        code: response.statusCode == HttpStatus.unauthorized || response.statusCode == HttpStatus.forbidden
            ? 'AUTH_FAILED'
            : 'MONOBANK_CREATE_FAILED',
        endpoint: endpoint,
        statusCode: response.statusCode,
        message: _extractSafeError(response, fallback: 'Monobank invoice creation failed'),
      );
    }

    final json = response.decodeJsonObject(endpoint: endpoint);
    final invoiceId = json['invoiceId']?.toString().trim();
    final pageUrl = (json['pageUrl'] ?? json['qrUrl'] ?? json['qrUri'])?.toString().trim();
    if (invoiceId == null || invoiceId.isEmpty || pageUrl == null || pageUrl.isEmpty) {
      throw AdapterHttpException(
        code: 'INVALID_RESPONSE',
        endpoint: endpoint,
        statusCode: response.statusCode,
        message: 'Monobank invoice creation response missing invoiceId or pageUrl',
      );
    }

    final expiresAt = clock
        .nowUtc()
        .add(Duration(seconds: defaultValiditySeconds))
        .toIso8601String();
    return QrPaymentPayload(
      paymentRef: invoiceId,
      qrUri: pageUrl,
      amountMinor: amountMinor,
      currency: currency.toUpperCase(),
      expiresAt: expiresAt,
    );
  }

  @override
  Future<QrPaymentStatusResult> checkPaymentStatus({required String paymentRef}) async {
    final trimmedRef = paymentRef.trim();
    assertDomain(trimmedRef.isNotEmpty, 'INVALID_INVOICE_ID', 'paymentRef/invoiceId must not be empty');

    const endpoint = '/api/merchant/invoice/status';
    final response = await _transport.send(
      method: 'GET',
      endpointPath: endpoint,
      queryParameters: <String, String>{'invoiceId': trimmedRef},
      headers: <String, String>{
        'X-Token': _merchantToken,
        'Accept': 'application/json',
      },
    );

    if (!response.isSuccess) {
      throw AdapterHttpException(
        code: response.statusCode == HttpStatus.unauthorized || response.statusCode == HttpStatus.forbidden
            ? 'AUTH_FAILED'
            : 'MONOBANK_STATUS_FAILED',
        endpoint: endpoint,
        statusCode: response.statusCode,
        message: _extractSafeError(response, fallback: 'Monobank invoice status check failed'),
      );
    }

    final json = response.decodeJsonObject(endpoint: endpoint);
    final rawStatus = (json['status']?.toString().trim().toLowerCase()) ?? '';
    final state = switch (rawStatus) {
      'success' => QrPaymentState.paid,
      'created' || 'processing' || 'hold' => QrPaymentState.pending,
      'expired' => QrPaymentState.expired,
      _ => QrPaymentState.failed,
    };

    final modifiedDate = (json['modifiedDate'] ?? json['createdDate'])?.toString().trim();
    final rawFailure = (json['failureReason'] ?? json['errText'])?.toString().trim();
    final safeFailure = (rawFailure != null && rawFailure.isNotEmpty)
        ? sanitizeUpstreamMessage(rawFailure, _configuredSecrets)
        : (state == QrPaymentState.paid ? null : 'Monobank invoice status is $rawStatus');

    return QrPaymentStatusResult(
      state: state,
      providerRef: (json['invoiceId']?.toString().trim().isNotEmpty ?? false)
          ? json['invoiceId'].toString().trim()
          : trimmedRef,
      paidAt: state == QrPaymentState.paid
          ? (modifiedDate != null && modifiedDate.isNotEmpty
              ? modifiedDate
              : clock.nowUtc().toIso8601String())
          : null,
      failureReason: state == QrPaymentState.paid ? null : safeFailure,
    );
  }

  /// Cancels or refunds a Monobank invoice via `POST /api/merchant/invoice/cancel`.
  Future<PaymentRefundResult> cancelInvoice({
    required String invoiceId,
    int? amountMinor,
    String? extRef,
    String? reason,
  }) async {
    final trimmedId = invoiceId.trim();
    assertDomain(trimmedId.isNotEmpty, 'INVALID_INVOICE_ID', 'invoiceId must not be empty');
    if (amountMinor != null) {
      assertPositiveMinor(amountMinor, 'monobank.cancelAmountMinor');
    }

    const endpoint = '/api/merchant/invoice/cancel';
    final requestBody = <String, Object?>{
      'invoiceId': trimmedId,
      if (amountMinor != null) 'amount': amountMinor,
      if (extRef != null && extRef.trim().isNotEmpty) 'extRef': extRef.trim(),
    };

    final response = await _transport.send(
      method: 'POST',
      endpointPath: endpoint,
      headers: <String, String>{
        'X-Token': _merchantToken,
        'Accept': 'application/json',
      },
      contentType: 'application/json; charset=utf-8',
      body: jsonEncode(requestBody),
    );

    if (!response.isSuccess) {
      return PaymentRefundResult(
        refunded: false,
        providerRef: trimmedId,
        errorCode: 'MONOBANK_CANCEL_${response.statusCode}',
        failureReason: _extractSafeError(response, fallback: 'Monobank invoice cancel rejected'),
      );
    }

    final json = response.decodeJsonObject(endpoint: endpoint);
    final rawStatus = (json['status']?.toString().trim().toLowerCase()) ?? 'processing';
    final accepted = rawStatus == 'processing' ||
        rawStatus == 'success' ||
        rawStatus == 'reversed' ||
        rawStatus == 'canceled' ||
        rawStatus == 'cancelled';
    final cancelRef = (json['extRef'] ?? json['cancelRef'] ?? trimmedId).toString().trim();

    return PaymentRefundResult(
      refunded: accepted,
      providerRef: cancelRef.isEmpty ? trimmedId : cancelRef,
      errorCode: accepted ? null : 'MONOBANK_CANCEL_STATUS',
      failureReason: accepted ? null : 'Unexpected Monobank cancel status: $rawStatus',
    );
  }

  @override
  Future<PaymentRefundResult> refundQrPayment({
    required String providerRef,
    required int amountMinor,
    required String currency,
    required String reason,
  }) =>
      cancelInvoice(
        invoiceId: providerRef,
        amountMinor: amountMinor,
        reason: reason,
      );

  @override
  Future<PaymentAuthorizationResult> authorize({
    required String paymentId,
    required String saleId,
    required PaymentMethod method,
    required int amountMinor,
    required String currency,
  }) async {
    assertDomain(
      method == PaymentMethod.qrInstant || method == PaymentMethod.paymentLink,
      'UNSUPPORTED_TENDER_METHOD',
      'MonobankQrAcquiringAdapter only supports qr_instant and payment_link (got ${method.wireName})',
    );
    final tenderMethod = method == PaymentMethod.paymentLink
        ? PosTenderMethod.paymentLink
        : PosTenderMethod.qrInstant;
    final payload = await generateQrPayment(
      saleId: saleId,
      amountMinor: amountMinor,
      currency: currency,
      method: tenderMethod,
    );
    return PaymentAuthorizationResult(
      approved: true,
      providerRef: payload.paymentRef,
    );
  }

  @override
  Future<PaymentCaptureResult> capture({
    required String paymentId,
    required String providerRef,
    required int amountMinor,
    required String currency,
  }) async {
    final status = await checkPaymentStatus(paymentRef: providerRef);
    final paid = status.state == QrPaymentState.paid;
    return PaymentCaptureResult(
      captured: paid,
      providerRef: status.providerRef,
      errorCode: paid ? null : 'MONOBANK_NOT_PAID',
      failureReason: paid ? null : status.failureReason,
    );
  }

  @override
  Future<PaymentRefundResult> refund({
    required String paymentId,
    required String providerRef,
    required int amountMinor,
    required String currency,
    required String reason,
  }) =>
      cancelInvoice(
        invoiceId: providerRef,
        amountMinor: amountMinor,
        extRef: paymentId,
        reason: reason,
      );

  void close({bool force = false}) {
    _transport.close(force: force);
  }

  String _extractSafeError(BoundedHttpResponse response, {required String fallback}) {
    if (response.bodyBytes.isEmpty) {
      return '$fallback (status ${response.statusCode})';
    }
    try {
      final decoded = jsonDecode(response.bodyText);
      if (decoded is Map) {
        final msg = decoded['errText'] ?? decoded['message'] ?? decoded['error'];
        if (msg != null && msg.toString().trim().isNotEmpty) {
          return sanitizeUpstreamMessage(msg.toString(), _configuredSecrets);
        }
      }
    } catch (_) {
      // Fall through to sanitized fallback.
    }
    return sanitizeUpstreamMessage(
      '$fallback (status ${response.statusCode})',
      _configuredSecrets,
    );
  }

  static int _iso4217NumericCode(String currency) {
    final upper = currency.trim().toUpperCase();
    return switch (upper) {
      'UAH' => 980,
      'USD' => 840,
      'EUR' => 978,
      'GBP' => 826,
      'PLN' => 985,
      _ => int.tryParse(upper) ??
          (throw DomainError('UNSUPPORTED_CURRENCY', 'Unsupported ISO-4217 currency: $currency')),
    };
  }

  @override
  String toString() => 'MonobankQrAcquiringAdapter(baseUrl: ${baseUrl.origin})';
}

// ---------------------------------------------------------------------------
// 2. Stripe Terminal SoftPOS NFC HTTP Adapter
// ---------------------------------------------------------------------------

/// Structured Stripe PaymentIntent response returned by [StripeTerminalSoftPosAdapter].
/// Never embeds API secret keys.
@immutable
final class StripePaymentIntentResult {
  final String id;
  final String status;
  final int amountMinor;
  final String currency;
  final String idempotencyKey;
  final String? last4;
  final String? cardScheme;
  final String? authCode;
  final String? errorCode;
  final String? failureReason;

  const StripePaymentIntentResult({
    required this.id,
    required this.status,
    required this.amountMinor,
    required this.currency,
    required this.idempotencyKey,
    this.last4,
    this.cardScheme,
    this.authCode,
    this.errorCode,
    this.failureReason,
  });

  bool get isSucceeded => status == 'succeeded';
  bool get requiresCapture => status == 'requires_capture';
  bool get isCanceled => status == 'canceled';

  @override
  String toString() =>
      'StripePaymentIntentResult(id: $id, status: $status, amountMinor: $amountMinor, currency: $currency)';
}

/// Production Stripe Terminal SoftPOS NFC HTTP adapter (`dart:io` `HttpClient`) for
/// [PosTenderMethod.softposNfc] / [PaymentMethod.nfcTapToPay].
///
/// Implements both [SoftPosTapToPayAdapter] (for [PosCommerceService]) and [PaymentAdapter]
/// (for [InventoryEngine]).
///
/// Security guarantees:
/// - Rejects non-HTTPS [baseUrl] unless host is explicit loopback (`127.0.0.1`, `localhost`, `::1`).
/// - Enforces bounded connect/request timeouts and a `<= 512 KiB` streaming response cap.
/// - Authenticates via `Authorization: Bearer ...` and attaches a deterministic `Idempotency-Key`
///   to every mutating Stripe API call to prevent double charges on retry.
/// - Never leaks secret keys in `toString()`, receipts, or exception messages.
/// - Verifies Stripe `Stripe-Signature` (`t=<unix>,v1=<hmac_sha256>`) using constant-time
///   HMAC comparison + replay window validation.
final class StripeTerminalSoftPosAdapter implements SoftPosTapToPayAdapter, PaymentAdapter {
  final Uri baseUrl;
  final String? stripeAccount;
  final String? stripeVersion;
  final Clock clock;

  static const int _maxSafeUnixSeconds = 8640000000000;
  static const Set<String> _stripeRefundReasons = <String>{
    'duplicate',
    'fraudulent',
    'requested_by_customer',
  };

  final String _secretKey;
  final SecureHttpTransport _transport;
  int _refundNonce = 0;

  StripeTerminalSoftPosAdapter({
    Uri? baseUrl,
    required String secretKey,
    this.stripeAccount,
    this.stripeVersion,
    this.clock = const SystemClock(),
    Duration connectTimeout = kDefaultAdapterConnectTimeout,
    Duration requestTimeout = kDefaultAdapterRequestTimeout,
    int maxResponseBytes = kMaxAdapterResponseBytes,
    HttpClient? httpClient,
  })  : baseUrl = validateAdapterBaseUrl(baseUrl ?? Uri.parse('https://api.stripe.com')),
        _secretKey = secretKey.trim(),
        _transport = SecureHttpTransport(
          baseUrl: baseUrl ?? Uri.parse('https://api.stripe.com'),
          connectTimeout: connectTimeout,
          requestTimeout: requestTimeout,
          maxResponseBytes: maxResponseBytes,
          httpClient: httpClient,
        ) {
    if (_secretKey.isEmpty) {
      throw ArgumentError.value('', 'secretKey', 'Stripe secretKey must not be empty');
    }
  }

  Iterable<String> get _configuredSecrets => <String>[_secretKey];

  /// Verifies a Stripe `Stripe-Signature` header (`t=<unix>,v1=<hmac_sha256>`) using
  /// constant-time HMAC-SHA256 comparison and a strict replay timestamp window.
  static bool verifyStripeWebhookSignature({
    required String payload,
    required String stripeSignatureHeader,
    required String webhookSecret,
    required DateTime now,
    Duration tolerance = const Duration(minutes: 5),
  }) {
    if (webhookSecret.isEmpty || stripeSignatureHeader.trim().isEmpty || tolerance.isNegative) {
      return false;
    }

    int? timestampSec;
    final v1Signatures = <String>[];

    for (final rawPart in stripeSignatureHeader.split(',')) {
      final part = rawPart.trim();
      if (part.isEmpty) continue;
      final eqIdx = part.indexOf('=');
      if (eqIdx <= 0 || eqIdx == part.length - 1) {
        return false;
      }
      final key = part.substring(0, eqIdx).trim();
      final value = part.substring(eqIdx + 1).trim();
      if (key == 't') {
        final parsed = int.tryParse(value);
        if (parsed == null || parsed < 0 || parsed > _maxSafeUnixSeconds) {
          return false;
        }
        if (timestampSec != null && timestampSec != parsed) {
          return false;
        }
        timestampSec = parsed;
      } else if (key == 'v1') {
        if (!_hex64Pattern.hasMatch(value)) {
          return false;
        }
        v1Signatures.add(value.toLowerCase());
      }
    }

    if (timestampSec == null || v1Signatures.isEmpty) {
      return false;
    }

    final signedAt = DateTime.fromMillisecondsSinceEpoch(timestampSec * 1000, isUtc: true);
    final skew = now.toUtc().difference(signedAt).abs();
    if (skew > tolerance) {
      return false;
    }

    final signedPayload = '$timestampSec.$payload';
    final expectedHex =
        Hmac(sha256, utf8.encode(webhookSecret)).convert(utf8.encode(signedPayload)).toString();

    var matched = false;
    for (final sig in v1Signatures) {
      if (constantTimeEqualsString(sig, expectedHex)) {
        matched = true;
      }
    }
    return matched;
  }

  /// Creates a Stripe Terminal `card_present` PaymentIntent (`POST /v1/payment_intents`).
  Future<StripePaymentIntentResult> createPaymentIntent({
    required String saleId,
    required int amountMinor,
    required String currency,
    String? idempotencyKey,
    String? cardTokenHint,
    String captureMethod = 'manual',
  }) async {
    assertDomain(saleId.trim().isNotEmpty, 'INVALID_SALE_ID', 'saleId must not be empty');
    assertPositiveMinor(amountMinor, 'stripe.amountMinor');
    assertDomain(currency.trim().isNotEmpty, 'INVALID_CURRENCY', 'currency must not be empty');

    const endpoint = '/v1/payment_intents';
    final effectiveKey = _resolveIdempotencyKey(
      explicitKey: idempotencyKey,
      operation: 'create',
      parts: <String>[saleId.trim(), '$amountMinor', currency.trim().toLowerCase()],
    );

    final fields = <String, String>{
      'amount': amountMinor.toString(),
      'currency': currency.trim().toLowerCase(),
      'payment_method_types[]': 'card_present',
      'capture_method': captureMethod,
      'metadata[sale_id]': saleId.trim(),
      if (cardTokenHint != null && cardTokenHint.trim().isNotEmpty)
        'metadata[card_hint]': cardTokenHint.trim(),
    };

    final response = await _sendStripePost(
      endpointPath: endpoint,
      idempotencyKey: effectiveKey,
      formFields: fields,
    );

    return _parseIntentResponse(
      response: response,
      endpoint: endpoint,
      fallbackAmountMinor: amountMinor,
      fallbackCurrency: currency.trim().toUpperCase(),
      idempotencyKey: effectiveKey,
    );
  }

  /// Captures an authorized Stripe Terminal PaymentIntent (`POST /v1/payment_intents/:id/capture`).
  Future<StripePaymentIntentResult> capturePaymentIntent({
    required String paymentIntentId,
    int? amountToCaptureMinor,
    String? idempotencyKey,
  }) async {
    final safeId = validateSafePathSegment(paymentIntentId, parameterName: 'paymentIntentId');
    if (amountToCaptureMinor != null) {
      assertPositiveMinor(amountToCaptureMinor, 'stripe.amountToCaptureMinor');
    }

    final endpoint = '/v1/payment_intents/$safeId/capture';
    final effectiveKey = _resolveIdempotencyKey(
      explicitKey: idempotencyKey,
      operation: 'capture',
      parts: <String>[safeId, if (amountToCaptureMinor != null) '$amountToCaptureMinor'],
    );

    final fields = <String, String>{
      if (amountToCaptureMinor != null) 'amount_to_capture': amountToCaptureMinor.toString(),
    };

    final response = await _sendStripePost(
      endpointPath: endpoint,
      idempotencyKey: effectiveKey,
      formFields: fields,
    );

    return _parseIntentResponse(
      response: response,
      endpoint: endpoint,
      fallbackAmountMinor: amountToCaptureMinor ?? 0,
      fallbackCurrency: 'UAH',
      idempotencyKey: effectiveKey,
      fallbackId: safeId,
    );
  }

  /// Cancels a Stripe Terminal PaymentIntent (`POST /v1/payment_intents/:id/cancel`).
  Future<StripePaymentIntentResult> cancelPaymentIntent({
    required String paymentIntentId,
    String? cancellationReason,
    String? idempotencyKey,
  }) async {
    final safeId = validateSafePathSegment(paymentIntentId, parameterName: 'paymentIntentId');
    final endpoint = '/v1/payment_intents/$safeId/cancel';
    final effectiveKey = _resolveIdempotencyKey(
      explicitKey: idempotencyKey,
      operation: 'cancel',
      parts: <String>[safeId, if (cancellationReason != null) cancellationReason.trim()],
    );

    final fields = <String, String>{
      if (cancellationReason != null && cancellationReason.trim().isNotEmpty)
        'cancellation_reason': cancellationReason.trim(),
    };

    final response = await _sendStripePost(
      endpointPath: endpoint,
      idempotencyKey: effectiveKey,
      formFields: fields,
    );

    return _parseIntentResponse(
      response: response,
      endpoint: endpoint,
      fallbackAmountMinor: 0,
      fallbackCurrency: 'UAH',
      idempotencyKey: effectiveKey,
      fallbackId: safeId,
    );
  }

  @override
  Future<SoftPosChargeResult> chargeTap({
    required String saleId,
    required int amountMinor,
    required String currency,
    String? idempotencyKey,
    String? cardTokenHint,
  }) async {
    var intent = await createPaymentIntent(
      saleId: saleId,
      amountMinor: amountMinor,
      currency: currency,
      idempotencyKey: idempotencyKey,
      cardTokenHint: cardTokenHint,
    );

    if (intent.requiresCapture) {
      intent = await capturePaymentIntent(
        paymentIntentId: intent.id,
        amountToCaptureMinor: amountMinor,
        idempotencyKey: idempotencyKey != null && idempotencyKey.trim().isNotEmpty
            ? '${idempotencyKey.trim()}:capture'
            : null,
      );
    }

    if (intent.isSucceeded) {
      return SoftPosChargeResult(
        approved: true,
        providerRef: intent.id,
        last4: intent.last4,
        cardScheme: intent.cardScheme,
        authCode: intent.authCode,
      );
    }

    return SoftPosChargeResult(
      approved: false,
      providerRef: intent.id,
      last4: intent.last4,
      cardScheme: intent.cardScheme,
      errorCode: intent.errorCode ?? 'STRIPE_${intent.status.toUpperCase()}',
      failureReason: intent.failureReason ?? 'Stripe Terminal charge status: ${intent.status}',
    );
  }

  /// Creates a real Stripe Refund (`POST /v1/refunds`) for a captured PaymentIntent.
  ///
  /// Supports partial and repeat refunds on the same PaymentIntent by validating
  /// `amountMinor > 0` and deriving a collision-free `Idempotency-Key`.
  Future<PaymentRefundResult> createRefund({
    required String paymentIntentId,
    required int amountMinor,
    required String currency,
    String? reason,
    String? refundId,
    String? idempotencyKey,
  }) async {
    final safeId = validateSafePathSegment(paymentIntentId, parameterName: 'paymentIntentId');
    assertPositiveMinor(amountMinor, 'stripe.refundAmountMinor');
    assertDomain(currency.trim().isNotEmpty, 'INVALID_CURRENCY', 'currency must not be empty');

    const endpoint = '/v1/refunds';
    final effectiveKey = _resolveRefundIdempotencyKey(
      explicitKey: idempotencyKey,
      refundId: refundId,
      paymentIntentId: safeId,
      amountMinor: amountMinor,
    );

    final trimmedReason = reason?.trim() ?? '';
    final stripeReason = _stripeRefundReasons.contains(trimmedReason)
        ? trimmedReason
        : (trimmedReason.isNotEmpty ? 'requested_by_customer' : null);

    final fields = <String, String>{
      'payment_intent': safeId,
      'amount': amountMinor.toString(),
      if (stripeReason != null) 'reason': stripeReason,
      if (trimmedReason.isNotEmpty && !_stripeRefundReasons.contains(trimmedReason))
        'metadata[reason]': trimmedReason,
      if (refundId != null && refundId.trim().isNotEmpty) 'metadata[refund_id]': refundId.trim(),
    };

    final response = await _sendStripePost(
      endpointPath: endpoint,
      idempotencyKey: effectiveKey,
      formFields: fields,
    );

    return _parseRefundResponse(
      response: response,
      endpoint: endpoint,
      fallbackId: safeId,
    );
  }

  @override
  Future<PaymentRefundResult> refundTap({
    required String providerRef,
    required int amountMinor,
    required String currency,
    required String reason,
    String? refundId,
    String? idempotencyKey,
  }) {
    return createRefund(
      paymentIntentId: providerRef,
      amountMinor: amountMinor,
      currency: currency,
      reason: reason,
      refundId: refundId,
      idempotencyKey: idempotencyKey,
    );
  }

  @override
  Future<PaymentAuthorizationResult> authorize({
    required String paymentId,
    required String saleId,
    required PaymentMethod method,
    required int amountMinor,
    required String currency,
  }) async {
    assertDomain(
      method == PaymentMethod.nfcTapToPay,
      'UNSUPPORTED_TENDER_METHOD',
      'StripeTerminalSoftPosAdapter only supports nfc_tap_to_pay (got ${method.wireName})',
    );
    final intent = await createPaymentIntent(
      saleId: saleId,
      amountMinor: amountMinor,
      currency: currency,
      idempotencyKey: 'stripe-auth-$paymentId',
      captureMethod: 'manual',
    );
    final approved = intent.requiresCapture || intent.isSucceeded;
    return PaymentAuthorizationResult(
      approved: approved,
      providerRef: intent.id,
      errorCode: approved ? null : (intent.errorCode ?? 'STRIPE_${intent.status.toUpperCase()}'),
      failureReason: approved ? null : intent.failureReason,
    );
  }

  @override
  Future<PaymentCaptureResult> capture({
    required String paymentId,
    required String providerRef,
    required int amountMinor,
    required String currency,
  }) async {
    final intent = await capturePaymentIntent(
      paymentIntentId: providerRef,
      amountToCaptureMinor: amountMinor,
      idempotencyKey: 'stripe-capture-$paymentId',
    );
    return PaymentCaptureResult(
      captured: intent.isSucceeded,
      providerRef: intent.id,
      errorCode: intent.isSucceeded ? null : (intent.errorCode ?? 'STRIPE_CAPTURE_FAILED'),
      failureReason: intent.isSucceeded ? null : intent.failureReason,
    );
  }

  @override
  Future<PaymentRefundResult> refund({
    required String paymentId,
    required String providerRef,
    required int amountMinor,
    required String currency,
    required String reason,
    String? refundId,
    String? idempotencyKey,
  }) {
    final trimmedPaymentId = paymentId.trim();
    final effectiveRefundId = (refundId != null && refundId.trim().isNotEmpty)
        ? refundId.trim()
        : null;
    final effectiveKey = (idempotencyKey != null && idempotencyKey.trim().isNotEmpty)
        ? idempotencyKey.trim()
        : (effectiveRefundId != null
            ? _resolveIdempotencyKey(
                explicitKey: null,
                operation: 'refund',
                parts: <String>[providerRef.trim(), trimmedPaymentId, effectiveRefundId, '$amountMinor'],
              )
            : null);
    return createRefund(
      paymentIntentId: providerRef,
      amountMinor: amountMinor,
      currency: currency,
      reason: reason,
      refundId: effectiveRefundId,
      idempotencyKey: effectiveKey,
    );
  }

  void close({bool force = false}) {
    _transport.close(force: force);
  }

  Future<BoundedHttpResponse> _sendStripePost({
    required String endpointPath,
    required String idempotencyKey,
    required Map<String, String> formFields,
  }) {
    final encodedBody = formFields.entries
        .map(
          (e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');

    final headers = <String, String>{
      HttpHeaders.authorizationHeader: 'Bearer $_secretKey',
      'Idempotency-Key': idempotencyKey,
      'Accept': 'application/json',
      if (stripeAccount != null && stripeAccount!.trim().isNotEmpty)
        'Stripe-Account': stripeAccount!.trim(),
      if (stripeVersion != null && stripeVersion!.trim().isNotEmpty)
        'Stripe-Version': stripeVersion!.trim(),
    };

    return _transport.send(
      method: 'POST',
      endpointPath: endpointPath,
      headers: headers,
      contentType: 'application/x-www-form-urlencoded; charset=utf-8',
      body: encodedBody,
    );
  }

  StripePaymentIntentResult _parseIntentResponse({
    required BoundedHttpResponse response,
    required String endpoint,
    required int fallbackAmountMinor,
    required String fallbackCurrency,
    required String idempotencyKey,
    String? fallbackId,
  }) {
    if (!response.isSuccess) {
      String? errCode;
      String errMessage = 'Stripe API request failed (status ${response.statusCode})';
      if (response.bodyBytes.isNotEmpty) {
        try {
          final decoded = jsonDecode(response.bodyText);
          if (decoded is Map && decoded['error'] is Map) {
            final errMap = decoded['error'] as Map;
            errCode = errMap['code']?.toString().trim();
            final rawMsg = errMap['message']?.toString().trim();
            if (rawMsg != null && rawMsg.isNotEmpty) {
              errMessage = sanitizeUpstreamMessage(rawMsg, _configuredSecrets);
            }
          }
        } catch (_) {
          // Ignore malformed upstream error body.
        }
      }
      throw AdapterHttpException(
        code: response.statusCode == HttpStatus.unauthorized || response.statusCode == HttpStatus.forbidden
            ? 'AUTH_FAILED'
            : (errCode != null && errCode.isNotEmpty ? errCode : 'STRIPE_HTTP_ERROR'),
        endpoint: endpoint,
        statusCode: response.statusCode,
        message: sanitizeUpstreamMessage(errMessage, _configuredSecrets),
      );
    }

    final json = response.decodeJsonObject(endpoint: endpoint);
    final id = (json['id']?.toString().trim().isNotEmpty ?? false)
        ? json['id'].toString().trim()
        : (fallbackId ?? '');
    if (id.isEmpty) {
      throw AdapterHttpException(
        code: 'INVALID_RESPONSE',
        endpoint: endpoint,
        statusCode: response.statusCode,
        message: 'Stripe PaymentIntent response missing id',
      );
    }
    final status = (json['status']?.toString().trim().toLowerCase()) ?? 'unknown';
    final amount = (json['amount'] is int) ? json['amount'] as int : fallbackAmountMinor;
    final currency = (json['currency']?.toString().trim().isNotEmpty ?? false)
        ? json['currency'].toString().trim().toUpperCase()
        : fallbackCurrency;

    String? last4;
    String? cardScheme;
    String? authCode;

    final latestCharge = json['latest_charge'];
    if (latestCharge is Map) {
      final pmd = latestCharge['payment_method_details'];
      if (pmd is Map) {
        final cardPresent = pmd['card_present'] ?? pmd['card'];
        if (cardPresent is Map) {
          last4 = cardPresent['last4']?.toString();
          cardScheme = cardPresent['brand']?.toString().toUpperCase();
          authCode = cardPresent['authorization_code']?.toString();
        }
      }
    }
    last4 ??= json['last4']?.toString();
    cardScheme ??= json['card_scheme']?.toString().toUpperCase();
    authCode ??= json['authorization_code']?.toString();

    String? errorCode;
    String? failureReason;
    final lastError = json['last_payment_error'];
    if (lastError is Map) {
      errorCode = lastError['code']?.toString();
      final rawMsg = lastError['message']?.toString();
      if (rawMsg != null && rawMsg.isNotEmpty) {
        failureReason = sanitizeUpstreamMessage(rawMsg, _configuredSecrets);
      }
    }

    return StripePaymentIntentResult(
      id: id,
      status: status,
      amountMinor: amount,
      currency: currency,
      idempotencyKey: idempotencyKey,
      last4: last4,
      cardScheme: cardScheme,
      authCode: authCode,
      errorCode: errorCode,
      failureReason: failureReason,
    );
  }

  PaymentRefundResult _parseRefundResponse({
    required BoundedHttpResponse response,
    required String endpoint,
    required String fallbackId,
  }) {
    if (!response.isSuccess) {
      String? errCode;
      String errMessage = 'Stripe refund request failed (status ${response.statusCode})';
      if (response.bodyBytes.isNotEmpty) {
        try {
          final decoded = jsonDecode(response.bodyText);
          if (decoded is Map && decoded['error'] is Map) {
            final errMap = decoded['error'] as Map;
            errCode = errMap['code']?.toString().trim();
            final rawMsg = errMap['message']?.toString().trim();
            if (rawMsg != null && rawMsg.isNotEmpty) {
              errMessage = sanitizeUpstreamMessage(rawMsg, _configuredSecrets);
            }
          }
        } catch (_) {
          // Ignore malformed upstream error body.
        }
      }
      throw AdapterHttpException(
        code: response.statusCode == HttpStatus.unauthorized || response.statusCode == HttpStatus.forbidden
            ? 'AUTH_FAILED'
            : (errCode != null && errCode.isNotEmpty ? errCode : 'STRIPE_HTTP_ERROR'),
        endpoint: endpoint,
        statusCode: response.statusCode,
        message: sanitizeUpstreamMessage(errMessage, _configuredSecrets),
      );
    }

    final json = response.decodeJsonObject(endpoint: endpoint);
    final refundObjId = (json['id']?.toString().trim().isNotEmpty ?? false)
        ? json['id'].toString().trim()
        : fallbackId;
    final status = (json['status']?.toString().trim().toLowerCase()) ?? 'unknown';
    final refunded = status == 'succeeded' || status == 'pending';
    final failureReasonRaw = json['failure_reason']?.toString().trim();
    final safeFailureReason = (failureReasonRaw != null && failureReasonRaw.isNotEmpty)
        ? sanitizeUpstreamMessage(failureReasonRaw, _configuredSecrets)
        : null;

    return PaymentRefundResult(
      refunded: refunded,
      providerRef: refundObjId,
      errorCode: refunded ? null : 'STRIPE_REFUND_${status.toUpperCase()}',
      failureReason: refunded ? null : (safeFailureReason ?? 'Stripe Refund status: $status'),
    );
  }

  String _resolveRefundIdempotencyKey({
    required String? explicitKey,
    required String? refundId,
    required String paymentIntentId,
    required int amountMinor,
  }) {
    if (explicitKey != null && explicitKey.trim().isNotEmpty) {
      return explicitKey.trim();
    }
    if (refundId != null && refundId.trim().isNotEmpty) {
      return _resolveIdempotencyKey(
        explicitKey: null,
        operation: 'refund',
        parts: <String>[paymentIntentId, refundId.trim(), '$amountMinor'],
      );
    }
    _refundNonce++;
    return _resolveIdempotencyKey(
      explicitKey: null,
      operation: 'refund',
      parts: <String>[
        paymentIntentId,
        '$amountMinor',
        '${clock.nowUtc().microsecondsSinceEpoch}',
        '$_refundNonce',
      ],
    );
  }

  static String _resolveIdempotencyKey({
    required String? explicitKey,
    required String operation,
    required List<String> parts,
  }) {
    if (explicitKey != null && explicitKey.trim().isNotEmpty) {
      return explicitKey.trim();
    }
    final digest = sha256
        .convert(utf8.encode('inventoryos:stripe:$operation:${parts.join('|')}'))
        .toString()
        .substring(0, 32);
    return 'stripe-$operation-$digest';
  }

  @override
  String toString() => 'StripeTerminalSoftPosAdapter(baseUrl: ${baseUrl.origin})';
}
