import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_enterprise/inventory_enterprise.dart';
import 'package:test/test.dart';

String _monoHmacBase64(String payload, String secret) {
  final digest = Hmac(sha256, utf8.encode(secret)).convert(utf8.encode(payload));
  return base64Encode(digest.bytes);
}

String _stripeSigHeader({
  required String payload,
  required String webhookSecret,
  required int timestampSec,
  List<String> extraV1 = const <String>[],
}) {
  final v1 = Hmac(sha256, utf8.encode(webhookSecret))
      .convert(utf8.encode('$timestampSec.$payload'))
      .toString();
  final parts = <String>[
    't=$timestampSec',
    for (final extra in extraV1) 'v1=$extra',
    'v1=$v1',
  ];
  return parts.join(',');
}

void main() {
  group('1. Checkbox ПРРО HTTP Adapter (Real Loopback E2E)', () {
    test('signin -> sell -> 401 refresh retry -> return -> blackout offline fallback -> flushOfflineQueue idempotency',
        () async {
      const licenseKey = 'lic_super_secret_checkbox_key_991';
      const cashierLogin = 'cashier_olena';
      const cashierPassword = 'super_secret_password_777';

      var signInCount = 0;
      var activeToken = '';
      var expireNextTokenOnce = false;
      var forceOutage503 = false;
      var forceSingleFlushFailId = '';
      final seenReceiptIds = <String, String>{};
      final recordedRequests = <Map<String, Object?>>[];

      Future<HttpServer> startCheckboxServer({int port = 0}) async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
        server.listen((HttpRequest req) async {
          final bodyText = await utf8.decoder.bind(req).join();
          final path = req.uri.path;
          final licHeader = req.headers.value('x-license-key');
          final authHeader = req.headers.value(HttpHeaders.authorizationHeader);

          recordedRequests.add(<String, Object?>{
            'method': req.method,
            'path': path,
            'hasLicense': licHeader == licenseKey,
            'auth': authHeader,
            'body': bodyText.isNotEmpty ? jsonDecode(bodyText) : null,
          });

          if (forceOutage503) {
            req.response.statusCode = HttpStatus.serviceUnavailable;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(<String, Object?>{
              'message': 'Temporary outage echoing $licenseKey and $cashierPassword',
            }));
            await req.response.close();
            return;
          }

          if (path == '/api/v1/cashier/signin' && req.method == 'POST') {
            final payload = jsonDecode(bodyText) as Map<String, dynamic>;
            final okCreds = licHeader == licenseKey &&
                ((payload['login'] == cashierLogin && payload['password'] == cashierPassword) ||
                    payload['pin_code'] == '998877');
            if (!okCreds) {
              req.response.statusCode = HttpStatus.unauthorized;
              req.response.write(jsonEncode(<String, Object?>{'message': 'Invalid credentials'}));
              await req.response.close();
              return;
            }
            signInCount++;
            activeToken = 'jwt_secret_token_v$signInCount';
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(<String, Object?>{'access_token': activeToken}));
            await req.response.close();
            return;
          }

          if (path == '/api/v1/receipts/sell' || path == '/api/v1/receipts/return') {
            if (expireNextTokenOnce) {
              expireNextTokenOnce = false;
              req.response.statusCode = HttpStatus.unauthorized;
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode(<String, Object?>{'message': 'Token expired'}));
              await req.response.close();
              return;
            }
            if (licHeader != licenseKey || authHeader != 'Bearer $activeToken') {
              req.response.statusCode = HttpStatus.unauthorized;
              req.response.write(jsonEncode(<String, Object?>{'message': 'Unauthorized'}));
              await req.response.close();
              return;
            }
            final payload = jsonDecode(bodyText) as Map<String, dynamic>;
            final receiptId = payload['id'] as String;

            if (forceSingleFlushFailId == receiptId) {
              forceSingleFlushFailId = '';
              req.response.statusCode = HttpStatus.internalServerError;
              req.response.write(jsonEncode(<String, Object?>{'message': 'Transient 500'}));
              await req.response.close();
              return;
            }

            if (seenReceiptIds.containsKey(receiptId)) {
              req.response.statusCode = HttpStatus.conflict;
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode(<String, Object?>{
                'code': 'already_exists',
                'fiscal_code': seenReceiptIds[receiptId],
              }));
              await req.response.close();
              return;
            }

            final prefix = path.endsWith('/return') ? 'CBX-RET' : 'CBX-SELL';
            final fiscalCode = (payload['offline'] == true && payload['fiscal_code'] != null)
                ? 'SYNC-${payload['fiscal_code']}'
                : '$prefix-${seenReceiptIds.length + 1}';
            seenReceiptIds[receiptId] = fiscalCode;

            req.response.statusCode = HttpStatus.created;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(<String, Object?>{
              'id': receiptId,
              'fiscal_code': fiscalCode,
              'tax_url': 'https://cabinet.tax.gov.ua/cashregs/check?id=$fiscalCode',
            }));
            await req.response.close();
            return;
          }

          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });
        return server;
      }

      var server = await startCheckboxServer();
      final serverPort = server.port;
      final baseUrl = Uri.parse('http://127.0.0.1:$serverPort');

      final enqueuedEntries = <CheckboxOfflineOutboxEntry>[];
      final flushedEntries = <String, String>{};

      final adapter = CheckboxPrroHttpAdapter(
        baseUrl: baseUrl,
        licenseKey: licenseKey,
        login: cashierLogin,
        password: cashierPassword,
        registrarFiscalId: '4000999888',
        cashierId: 'cashier-42',
        shiftId: 'shift-2026-01',
        offlineFiscalCodes: const <String>['OFF-POOL-001', 'OFF-POOL-002', 'OFF-POOL-003'],
        strictOfflineCodePool: true,
        onEnqueueOffline: enqueuedEntries.add,
        onOfflineEntryFlushed: (entry, onlineNum) {
          flushedEntries[entry.idempotencyId] = onlineNum;
        },
        clock: FixedClock(DateTime.utc(2026, 12, 3, 10, 0, 0)),
      );

      addTearDown(() async {
        adapter.close(force: true);
        await server.close(force: true);
      });

      // 1) Initial signin + online sell
      final sale1 = await adapter.fiscalizeSale(
        saleId: 'sale-001',
        totalMinor: 24000,
        taxMinor: 4000,
        currency: 'UAH',
        lines: const <Map<String, Object?>>[
          <String, Object?>{
            'itemTypeId': 'sku-coffee',
            'label': 'Espresso Beans 1kg',
            'quantity': 2.0,
            'unitPriceMinor': 12000,
            'taxMinor': 4000,
            'lineTotalMinor': 24000,
            'taxBps': 2000,
          },
        ],
        paymentMethods: const <String>['softpos_nfc'],
      );
      expect(sale1.offlineMode, isFalse);
      expect(sale1.queuedOffline, isFalse);
      expect(sale1.fiscalNumber, equals('CBX-SELL-1'));
      expect(signInCount, equals(1));
      expect(adapter.pendingOfflineCount, equals(0));

      // Verify sell wire payload (kopiyky, VAT code 1 = 20%, cashier/shift linkage, idempotency id)
      final sellReq = recordedRequests.last;
      final sellBody = sellReq['body'] as Map<String, dynamic>;
      expect(sellBody['cashier_id'], equals('cashier-42'));
      expect(sellBody['shift_id'], equals('shift-2026-01'));
      expect(sellBody['id'], isA<String>());
      final good0 = ((sellBody['goods'] as List).first as Map<String, dynamic>)['good']
          as Map<String, dynamic>;
      expect(good0['price'], equals(12000));
      expect(good0['tax'], equals(<int>[1]));
      final pay0 = (sellBody['payments'] as List).first as Map<String, dynamic>;
      expect(pay0['value'], equals(24000));
      expect(pay0['type'], equals('CASHLESS'));

      // 2) 401 token expiry triggers ONE automatic re-signin and succeeds on retry
      expireNextTokenOnce = true;
      final sale2 = await adapter.fiscalizeSale(
        saleId: 'sale-002',
        totalMinor: 10700,
        taxMinor: 700,
        currency: 'UAH',
        lines: const <Map<String, Object?>>[
          <String, Object?>{
            'itemTypeId': 'sku-med',
            'label': 'Medical Kit',
            'quantity': 1,
            'unitPriceMinor': 10700,
            'taxMinor': 700,
            'lineTotalMinor': 10700,
            'taxBps': 700,
          },
        ],
        paymentMethods: const <String>['cash'],
      );
      expect(sale2.offlineMode, isFalse);
      expect(sale2.fiscalNumber, equals('CBX-SELL-2'));
      expect(signInCount, equals(2));

      // 3) Online return receipt
      final ret1 = await adapter.fiscalizeReturn(
        refundId: 'ref-001',
        saleId: 'sale-001',
        originalFiscalNumber: sale1.fiscalNumber,
        amountMinor: 12000,
        currency: 'UAH',
        reason: 'Customer return',
        taxMinor: 2000,
      );
      expect(ret1.offlineMode, isFalse);
      expect(ret1.fiscalNumber, equals('CBX-RET-3'));

      // 4) Blackout #1: upstream HTTP 503 -> falls back to pre-provisioned offline code OFF-POOL-001
      forceOutage503 = true;
      final offlineSale503 = await adapter.fiscalizeSale(
        saleId: 'sale-offline-503',
        totalMinor: 5000,
        taxMinor: 0,
        currency: 'UAH',
        lines: const <Map<String, Object?>>[],
        paymentMethods: const <String>['cash'],
      );
      expect(offlineSale503.offlineMode, isTrue);
      expect(offlineSale503.queuedOffline, isTrue);
      expect(offlineSale503.fiscalNumber, equals('OFF-POOL-001'));
      expect(adapter.pendingOfflineCount, equals(1));
      expect(adapter.remainingOfflineCodesCount, equals(2));

      // 5) Blackout #2: full network outage (server stopped -> SocketException) -> OFF-POOL-002
      forceOutage503 = false;
      await server.close(force: true);
      final offlineReturnSocket = await adapter.fiscalizeReturn(
        refundId: 'ref-offline-sock',
        saleId: 'sale-002',
        originalFiscalNumber: sale2.fiscalNumber,
        amountMinor: 5000,
        currency: 'UAH',
        reason: 'Blackout refund',
      );
      expect(offlineReturnSocket.offlineMode, isTrue);
      expect(offlineReturnSocket.queuedOffline, isTrue);
      expect(offlineReturnSocket.fiscalNumber, equals('OFF-POOL-002'));
      expect(adapter.pendingOfflineCount, equals(2));
      expect(enqueuedEntries, hasLength(2));

      // 6) Server restored; simulate partial flush where entry #2 fails 500 once (kept in queue!)
      server = await startCheckboxServer(port: serverPort);
      forceSingleFlushFailId = enqueuedEntries[1].idempotencyId;
      final partialReport = await adapter.flushOfflineQueue();
      expect(partialReport.attempted, equals(2));
      expect(partialReport.flushed, equals(1));
      expect(partialReport.failed, equals(1));
      expect(partialReport.remaining, equals(1));
      expect(adapter.pendingOfflineCount, equals(1));
      expect(partialReport.syncedFiscalNumbers[enqueuedEntries[0].idempotencyId],
          equals('SYNC-OFF-POOL-001'));

      // 7) Flush again -> remaining entry drains cleanly
      final secondReport = await adapter.flushOfflineQueue();
      expect(secondReport.attempted, equals(1));
      expect(secondReport.flushed, equals(1));
      expect(secondReport.failed, equals(0));
      expect(secondReport.remaining, equals(0));
      expect(adapter.pendingOfflineCount, equals(0));
      expect(flushedEntries.length, equals(2));

      // 8) Replaying already-synced entry (server returns 409 already_exists) succeeds idempotently
      final replayAdapter = CheckboxPrroHttpAdapter(
        baseUrl: baseUrl,
        licenseKey: licenseKey,
        pinCode: '998877',
        initialOfflineQueue: <CheckboxOfflineOutboxEntry>[enqueuedEntries.first],
      );
      addTearDown(() => replayAdapter.close(force: true));
      final idempotentReport = await replayAdapter.flushOfflineQueue();
      expect(idempotentReport.flushed, equals(1));
      expect(idempotentReport.failed, equals(0));
      expect(replayAdapter.pendingOfflineCount, equals(0));

      // 9) Secret hygiene: ZERO credentials/JWT/licenseKey in toString(), receipts, or outbox
      final serializedArtifacts = jsonEncode(<String, Object?>{
        'adapter': adapter.toString(),
        'sale1': sale1.toJson(),
        'ret1': ret1.toJson(),
        'offlineSale': offlineSale503.toJson(),
        'outbox': enqueuedEntries.map((e) => e.toJson()).toList(),
      });
      for (final secret in <String>[licenseKey, cashierPassword, activeToken, 'jwt_secret_token_v1']) {
        expect(serializedArtifacts, isNot(contains(secret)));
      }
    });
  });

  group('2. Monobank QR Acquiring HTTP Adapter (Real Loopback E2E)', () {
    test('invoice create -> status poll -> cancel -> webhook HMAC valid / forged / stale rejection',
        () async {
      const merchantToken = 'mono_secret_x_token_883921';
      final invoiceStatuses = <String, String>{};
      var createCalls = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final token = req.headers.value('x-token');
        if (token != merchantToken) {
          req.response.statusCode = HttpStatus.forbidden;
          req.response.write(jsonEncode(<String, Object?>{
            'errText': 'Forbidden for token $token',
          }));
          await req.response.close();
          return;
        }

        final path = req.uri.path;
        if (path == '/api/merchant/invoice/create' && req.method == 'POST') {
          final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
          expect(body['amount'], equals(45000));
          expect(body['ccy'], equals(980));
          createCalls++;
          final invoiceId = 'mono_inv_$createCalls';
          invoiceStatuses[invoiceId] = 'created';
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{
            'invoiceId': invoiceId,
            'pageUrl': 'https://pay.mbnk.biz/$invoiceId',
          }));
          await req.response.close();
          return;
        }

        if (path == '/api/merchant/invoice/status' && req.method == 'GET') {
          final invoiceId = req.uri.queryParameters['invoiceId'] ?? '';
          final st = invoiceStatuses[invoiceId] ?? 'failure';
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{
            'invoiceId': invoiceId,
            'status': st,
            'modifiedDate': '2026-12-03T10:05:00Z',
          }));
          await req.response.close();
          return;
        }

        if (path == '/api/merchant/invoice/cancel' && req.method == 'POST') {
          final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
          final invoiceId = body['invoiceId'] as String;
          invoiceStatuses[invoiceId] = 'reversed';
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{
            'status': 'processing',
            'extRef': body['extRef'] ?? 'cancel-$invoiceId',
          }));
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final adapter = MonobankQrAcquiringAdapter(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        merchantToken: merchantToken,
        clock: FixedClock(DateTime.utc(2026, 12, 3, 10, 0, 0)),
      );
      addTearDown(() => adapter.close(force: true));

      // Create QR invoice
      final qr = await adapter.generateQrPayment(
        saleId: 'sale-mono-1',
        amountMinor: 45000,
        currency: 'UAH',
        method: PosTenderMethod.qrInstant,
      );
      expect(qr.paymentRef, equals('mono_inv_1'));
      expect(qr.qrUri, equals('https://pay.mbnk.biz/mono_inv_1'));

      // Poll pending -> paid
      final pending = await adapter.checkPaymentStatus(paymentRef: qr.paymentRef);
      expect(pending.state, equals(QrPaymentState.pending));

      invoiceStatuses[qr.paymentRef] = 'success';
      final paid = await adapter.checkPaymentStatus(paymentRef: qr.paymentRef);
      expect(paid.state, equals(QrPaymentState.paid));
      expect(paid.paidAt, equals('2026-12-03T10:05:00Z'));

      // Cancel / refund
      final cancel = await adapter.refundQrPayment(
        providerRef: qr.paymentRef,
        amountMinor: 45000,
        currency: 'UAH',
        reason: 'Order canceled',
      );
      expect(cancel.refunded, isTrue);
      expect(invoiceStatuses[qr.paymentRef], equals('reversed'));

      // Unsupported tender rejected
      await expectLater(
        () => adapter.generateQrPayment(
          saleId: 'sale-cash',
          amountMinor: 1000,
          currency: 'UAH',
          method: PosTenderMethod.cash,
        ),
        throwsA(isA<DomainError>()),
      );

      // Secret never leaks in toString()
      expect(adapter.toString(), isNot(contains(merchantToken)));

      // Webhook HMAC-SHA256 verification + replay skew guard
      const webhookSecret = 'mono_hmac_shared_secret_key_xyz';
      const webhookPayload = '{"invoiceId":"mono_inv_1","status":"success","amount":45000}';
      final validSig = _monoHmacBase64(webhookPayload, webhookSecret);
      final now = DateTime.utc(2026, 12, 3, 10, 10, 0);

      expect(
        MonobankQrAcquiringAdapter.verifyWebhookSignature(
          payload: webhookPayload,
          signatureBase64: validSig,
          sharedSecretHmacKey: webhookSecret,
          timestamp: now.subtract(const Duration(seconds: 45)),
          maxSkew: const Duration(minutes: 5),
          now: now,
        ),
        isTrue,
      );
      // Forged signature rejected
      expect(
        MonobankQrAcquiringAdapter.verifyWebhookSignature(
          payload: webhookPayload,
          signatureBase64: _monoHmacBase64(webhookPayload, 'wrong_secret'),
          sharedSecretHmacKey: webhookSecret,
          timestamp: now,
          now: now,
        ),
        isFalse,
      );
      // Tampered payload rejected
      expect(
        MonobankQrAcquiringAdapter.verifyWebhookSignature(
          payload: '{"invoiceId":"mono_inv_1","status":"success","amount":1}',
          signatureBase64: validSig,
          sharedSecretHmacKey: webhookSecret,
          timestamp: now,
          now: now,
        ),
        isFalse,
      );
      // Stale replay rejected
      expect(
        MonobankQrAcquiringAdapter.verifyWebhookSignature(
          payload: webhookPayload,
          signatureBase64: validSig,
          sharedSecretHmacKey: webhookSecret,
          timestamp: now.subtract(const Duration(minutes: 10)),
          maxSkew: const Duration(minutes: 5),
          now: now,
        ),
        isFalse,
      );
      // Invalid base64 rejected safely
      expect(
        MonobankQrAcquiringAdapter.verifyWebhookSignature(
          payload: webhookPayload,
          signatureBase64: '!!!not-valid-base64!!!',
          sharedSecretHmacKey: webhookSecret,
        ),
        isFalse,
      );
    });
  });

  group('3. Stripe Terminal SoftPOS HTTP Adapter (Real Loopback E2E)', () {
    test('payment_intent create (with Idempotency-Key) -> capture -> cancel -> webhook t=,v1= checks',
        () async {
      const secretKey = 'sk_test_stripe_terminal_fixture_4410';
      final observedIdempotencyKeys = <String>[];
      final intentsByIdemKey = <String, Map<String, Object?>>{};
      final intentsById = <String, Map<String, Object?>>{};
      var piCounter = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final auth = req.headers.value(HttpHeaders.authorizationHeader);
        final idemKey = req.headers.value('idempotency-key');

        if (auth != 'Bearer $secretKey') {
          req.response.statusCode = HttpStatus.unauthorized;
          req.response.write(jsonEncode(<String, Object?>{
            'error': <String, Object?>{
              'code': 'invalid_api_key',
              'message': 'Invalid key echoed: $secretKey',
            },
          }));
          await req.response.close();
          return;
        }
        if (idemKey == null || idemKey.trim().isEmpty) {
          req.response.statusCode = HttpStatus.badRequest;
          req.response.write(jsonEncode(<String, Object?>{
            'error': <String, Object?>{'message': 'Missing Idempotency-Key'},
          }));
          await req.response.close();
          return;
        }
        observedIdempotencyKeys.add(idemKey);

        final path = req.uri.path;
        final bodyText = await utf8.decoder.bind(req).join();
        final form = Uri.splitQueryString(bodyText);

        if (path == '/v1/payment_intents' && req.method == 'POST') {
          final existing = intentsByIdemKey[idemKey];
          if (existing != null) {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(existing));
            await req.response.close();
            return;
          }
          piCounter++;
          final id = 'pi_term_$piCounter';
          final intent = <String, Object?>{
            'id': id,
            'status': 'requires_capture',
            'amount': int.parse(form['amount']!),
            'currency': form['currency']!,
            'latest_charge': <String, Object?>{
              'payment_method_details': <String, Object?>{
                'card_present': <String, Object?>{
                  'last4': '4242',
                  'brand': 'visa',
                  'authorization_code': 'AUTH9012',
                },
              },
            },
          };
          intentsByIdemKey[idemKey] = intent;
          intentsById[id] = intent;
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(intent));
          await req.response.close();
          return;
        }

        final captureMatch = RegExp(r'^/v1/payment_intents/([A-Za-z0-9_\-]+)/capture$').firstMatch(path);
        if (captureMatch != null && req.method == 'POST') {
          final id = captureMatch.group(1)!;
          final intent = Map<String, Object?>.of(intentsById[id]!);
          intent['status'] = 'succeeded';
          intentsById[id] = intent;
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(intent));
          await req.response.close();
          return;
        }

        final cancelMatch = RegExp(r'^/v1/payment_intents/([A-Za-z0-9_\-]+)/cancel$').firstMatch(path);
        if (cancelMatch != null && req.method == 'POST') {
          final id = cancelMatch.group(1)!;
          final intent = Map<String, Object?>.of(intentsById[id]!);
          intent['status'] = 'canceled';
          intentsById[id] = intent;
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(intent));
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final adapter = StripeTerminalSoftPosAdapter(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        secretKey: secretKey,
      );
      addTearDown(() => adapter.close(force: true));

      // Create PaymentIntent + retry produces identical Idempotency-Key and same PI (no double charge!)
      final pi1 = await adapter.createPaymentIntent(
        saleId: 'sale-stripe-1',
        amountMinor: 32500,
        currency: 'UAH',
      );
      final pi1Retry = await adapter.createPaymentIntent(
        saleId: 'sale-stripe-1',
        amountMinor: 32500,
        currency: 'UAH',
      );
      expect(pi1.id, equals('pi_term_1'));
      expect(pi1Retry.id, equals(pi1.id));
      expect(pi1.idempotencyKey, equals(pi1Retry.idempotencyKey));
      expect(pi1.requiresCapture, isTrue);
      expect(observedIdempotencyKeys.first, equals(pi1.idempotencyKey));

      // Capture PaymentIntent
      final captured = await adapter.capturePaymentIntent(
        paymentIntentId: pi1.id,
        amountToCaptureMinor: 32500,
      );
      expect(captured.isSucceeded, isTrue);
      expect(captured.last4, equals('4242'));
      expect(captured.cardScheme, equals('VISA'));
      expect(captured.authCode, equals('AUTH9012'));

      // Cancel PaymentIntent
      final canceled = await adapter.cancelPaymentIntent(
        paymentIntentId: pi1.id,
        cancellationReason: 'requested_by_customer',
      );
      expect(canceled.isCanceled, isTrue);

      // Full SoftPosTapToPayAdapter chargeTap (create + auto-capture)
      final tap = await adapter.chargeTap(
        saleId: 'sale-stripe-tap-2',
        amountMinor: 19900,
        currency: 'UAH',
      );
      expect(tap.approved, isTrue);
      expect(tap.providerRef, equals('pi_term_2'));
      expect(tap.last4, equals('4242'));
      expect(tap.cardScheme, equals('VISA'));

      // Path-traversal ID rejected before hitting network
      await expectLater(
        () => adapter.capturePaymentIntent(paymentIntentId: '../evil'),
        throwsArgumentError,
      );

      // Secret never leaks in toString()
      expect(adapter.toString(), isNot(contains(secretKey)));

      // Stripe webhook verification (t=<unix>,v1=<hmac_sha256>)
      const whSecret = 'whsec_test_stripe_terminal_999';
      const whPayload = '{"id":"evt_1","type":"payment_intent.succeeded"}';
      final now = DateTime.utc(2026, 12, 3, 12, 0, 0);
      final validTs = now.subtract(const Duration(seconds: 90)).millisecondsSinceEpoch ~/ 1000;
      final validHeader = _stripeSigHeader(
        payload: whPayload,
        webhookSecret: whSecret,
        timestampSec: validTs,
        extraV1: <String>['0' * 64],
      );

      expect(
        StripeTerminalSoftPosAdapter.verifyStripeWebhookSignature(
          payload: whPayload,
          stripeSignatureHeader: validHeader,
          webhookSecret: whSecret,
          now: now,
          tolerance: const Duration(minutes: 5),
        ),
        isTrue,
      );
      // Forged v1 rejected
      expect(
        StripeTerminalSoftPosAdapter.verifyStripeWebhookSignature(
          payload: whPayload,
          stripeSignatureHeader: 't=$validTs,v1=${'a' * 64}',
          webhookSecret: whSecret,
          now: now,
        ),
        isFalse,
      );
      // Expired timestamp rejected
      final expiredTs = now.subtract(const Duration(minutes: 10)).millisecondsSinceEpoch ~/ 1000;
      final expiredHeader = _stripeSigHeader(
        payload: whPayload,
        webhookSecret: whSecret,
        timestampSec: expiredTs,
      );
      expect(
        StripeTerminalSoftPosAdapter.verifyStripeWebhookSignature(
          payload: whPayload,
          stripeSignatureHeader: expiredHeader,
          webhookSecret: whSecret,
          now: now,
          tolerance: const Duration(minutes: 5),
        ),
        isFalse,
      );
      // Tampered payload rejected
      expect(
        StripeTerminalSoftPosAdapter.verifyStripeWebhookSignature(
          payload: '{"id":"evt_1","type":"payment_intent.canceled"}',
          stripeSignatureHeader: validHeader,
          webhookSecret: whSecret,
          now: now,
        ),
        isFalse,
      );
    });
  });

  group('4. Security & Transport Hardening Invariants', () {
    test('rejects non-loopback http:// URLs and embedded credentials, accepts https:// and loopback',
        () {
      expect(
        () => CheckboxPrroHttpAdapter(
          baseUrl: Uri.parse('http://api.checkbox.ua'),
          licenseKey: 'lic',
          pinCode: '1234',
        ),
        throwsArgumentError,
      );
      expect(
        () => MonobankQrAcquiringAdapter(
          baseUrl: Uri.parse('http://api.monobank.ua'),
          merchantToken: 'tok',
        ),
        throwsArgumentError,
      );
      expect(
        () => StripeTerminalSoftPosAdapter(
          baseUrl: Uri.parse('http://192.168.1.10:8080'),
          secretKey: 'sk_test_1',
        ),
        throwsArgumentError,
      );
      expect(
        () => StripeTerminalSoftPosAdapter(
          baseUrl: Uri.parse('https://user:pass@api.stripe.com'),
          secretKey: 'sk_test_1',
        ),
        throwsArgumentError,
      );
      expect(
        () => validateAdapterBaseUrl(Uri.parse('https://api.checkbox.ua')),
        returnsNormally,
      );
      expect(
        () => validateAdapterBaseUrl(Uri.parse('http://127.0.0.1:8080')),
        returnsNormally,
      );
      expect(
        () => validateAdapterBaseUrl(Uri.parse('http://localhost:8080')),
        returnsNormally,
      );
      expect(
        () => validateAdapterBaseUrl(Uri.parse('http://[::1]:8080')),
        returnsNormally,
      );
    });

    test('redacts secrets echoed in upstream error responses and rejects oversized responses (> cap)',
        () async {
      const secretKey = 'sk_test_never_leak_this_fixture_777';
      const monoToken = 'mono_never_leak_token_555';

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final path = req.uri.path;
        if (path == '/v1/payment_intents') {
          // Malicious/misconfigured upstream echoing secret in error body
          req.response.statusCode = HttpStatus.badRequest;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{
            'error': <String, Object?>{
              'code': 'bad_request',
              'message': 'Upstream rejected key $secretKey due to policy',
            },
          }));
          await req.response.close();
          return;
        }
        if (path == '/api/merchant/invoice/create') {
          // Oversized chunked response > 512 KiB
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.headers.chunkedTransferEncoding = true;
          final chunk = List<int>.filled(64 * 1024, 0x41);
          for (var i = 0; i < 10; i++) {
            req.response.add(chunk);
            await req.response.flush();
          }
          await req.response.close();
          return;
        }
        if (path == '/api/v1/cashier/signin') {
          // Slow server to verify bounded requestTimeout -> offline fallback
          await Future<void>.delayed(const Duration(milliseconds: 400));
          req.response.statusCode = HttpStatus.ok;
          req.response.write(jsonEncode(<String, Object?>{'access_token': 'late_tok'}));
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final stripe = StripeTerminalSoftPosAdapter(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        secretKey: secretKey,
      );
      addTearDown(() => stripe.close(force: true));

      try {
        await stripe.createPaymentIntent(
          saleId: 'sale-err',
          amountMinor: 1000,
          currency: 'UAH',
        );
        fail('Expected AdapterHttpException');
      } on AdapterHttpException catch (err) {
        expect(err.toString(), isNot(contains(secretKey)));
        expect(err.message, contains('[REDACTED]'));
      }

      // Oversized response > 512 KiB rejected with HttpResponseTooLargeException
      final mono = MonobankQrAcquiringAdapter(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        merchantToken: monoToken,
      );
      addTearDown(() => mono.close(force: true));

      await expectLater(
        () => mono.generateQrPayment(
          saleId: 'sale-huge',
          amountMinor: 1000,
          currency: 'UAH',
          method: PosTenderMethod.qrInstant,
        ),
        throwsA(isA<HttpResponseTooLargeException>()),
      );

      // Timeout triggers Checkbox offline blackout fallback cleanly
      final checkbox = CheckboxPrroHttpAdapter(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        licenseKey: 'lic_timeout_test',
        pinCode: '1122',
        offlineFiscalCodes: const <String>['OFF-TIMEOUT-001'],
        requestTimeout: const Duration(milliseconds: 80),
      );
      addTearDown(() => checkbox.close(force: true));

      final receipt = await checkbox.fiscalizeSale(
        saleId: 'sale-timeout',
        totalMinor: 2500,
        taxMinor: 0,
        currency: 'UAH',
        lines: const <Map<String, Object?>>[],
        paymentMethods: const <String>['cash'],
      );
      expect(receipt.offlineMode, isTrue);
      expect(receipt.fiscalNumber, equals('OFF-TIMEOUT-001'));
      expect(checkbox.pendingOfflineCount, equals(1));
    });
  });

  group('5. Red-Team Wave C1 Financial & Security Regression Tests', () {
    test('P0 Checkbox flushOfflineQueue preserves mid-flush enqueued receipts & single-flight coalesces',
        () async {
      final flushStarted = Completer<void>();
      final allowFlushContinue = Completer<void>();
      final replayedIds = <String>[];
      var allowOnline = false;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final bodyText = await utf8.decoder.bind(req).join();
        final path = req.uri.path;

        if (!allowOnline) {
          req.response.statusCode = HttpStatus.serviceUnavailable;
          req.response.write(jsonEncode(<String, Object?>{'message': 'blackout'}));
          await req.response.close();
          return;
        }

        if (path == '/api/v1/cashier/signin') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{'access_token': 'jwt_flush_1'}));
          await req.response.close();
          return;
        }

        if (path == '/api/v1/receipts/sell') {
          final payload = jsonDecode(bodyText) as Map<String, dynamic>;
          final id = payload['id'] as String;
          replayedIds.add(id);

          if (id == 'idem-offline-1') {
            if (!flushStarted.isCompleted) flushStarted.complete();
            await allowFlushContinue.future;
          } else if (id == 'idem-offline-mid') {
            // Simulate a transient failure for mid-flush sale so it queues offline during flush.
            req.response.statusCode = HttpStatus.serviceUnavailable;
            req.response.write(jsonEncode(<String, Object?>{'message': 'transient_503'}));
            await req.response.close();
            return;
          }

          req.response.statusCode = HttpStatus.created;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{
            'id': id,
            'fiscal_code': 'FISC-$id',
          }));
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final adapter = CheckboxPrroHttpAdapter(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        licenseKey: 'lic_flush_test',
        pinCode: '1234',
        offlineFiscalCodes: const <String>['OFF-FL-001', 'OFF-FL-002'],
      );
      addTearDown(() => adapter.close(force: true));

      // 1. Queue first receipt during blackout
      final r1 = await adapter.fiscalizeSale(
        saleId: 'sale-fl-1',
        idempotencyId: 'idem-offline-1',
        totalMinor: 5000,
        taxMinor: 0,
        currency: 'UAH',
        lines: const <Map<String, Object?>>[],
        paymentMethods: const <String>['cash'],
      );
      expect(r1.offlineMode, isTrue);
      expect(adapter.pendingOfflineCount, equals(1));

      // 2. Restore online and fire TWO concurrent flushes
      allowOnline = true;
      final flush1Future = adapter.flushOfflineQueue();
      await flushStarted.future;
      final flush2Future = adapter.flushOfflineQueue();

      // 3. While flush is in-flight, enqueue a brand new offline receipt
      final rMid = await adapter.fiscalizeSale(
        saleId: 'sale-fl-mid',
        idempotencyId: 'idem-offline-mid',
        totalMinor: 7500,
        taxMinor: 0,
        currency: 'UAH',
        lines: const <Map<String, Object?>>[],
        paymentMethods: const <String>['cash'],
      );
      expect(rMid.offlineMode, isTrue);
      expect(rMid.fiscalNumber, equals('OFF-FL-002'));

      // 4. Complete the in-flight flush
      allowFlushContinue.complete();
      final reports = await Future.wait<OfflineFlushReport>(<Future<OfflineFlushReport>>[
        flush1Future,
        flush2Future,
      ]);

      // Single-flight: both callers received the same report and idem-offline-1 replayed ONCE
      expect(reports[0].flushed, equals(1));
      expect(reports[1].flushed, equals(1));
      expect(replayedIds.where((id) => id == 'idem-offline-1').length, equals(1));

      // Mid-flush offline receipt MUST be 100% preserved in _outbox!
      expect(adapter.pendingOfflineCount, equals(1));
      expect(adapter.pendingOutboxEntries.single.idempotencyId, equals('idem-offline-mid'));
      expect(adapter.pendingOutboxEntries.single.offlineFiscalCode, equals('OFF-FL-002'));
    });

    test('P0 Stripe refundTap & refund call POST /v1/refunds with distinct Idempotency-Keys & validate amount > 0',
        () async {
      const secretKey = 'sk_test_refund_regression_888';
      final refundRequests = <Map<String, Object?>>[];
      var refundSeq = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final bodyText = await utf8.decoder.bind(req).join();
        final path = req.uri.path;
        final idemKey = req.headers.value('idempotency-key') ?? '';

        if (path == '/v1/refunds' && req.method == 'POST') {
          refundSeq++;
          final form = Uri.splitQueryString(bodyText);
          refundRequests.add(<String, Object?>{
            'path': path,
            'idempotencyKey': idemKey,
            'form': form,
          });
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{
            'id': 're_test_$refundSeq',
            'object': 'refund',
            'status': 'succeeded',
            'amount': int.parse(form['amount']!),
            'payment_intent': form['payment_intent'],
          }));
          await req.response.close();
          return;
        }

        // Fail loudly if /cancel is ever erroneously called by refundTap / refund
        req.response.statusCode = HttpStatus.badRequest;
        req.response.write(jsonEncode(<String, Object?>{
          'error': <String, Object?>{'code': 'unexpected_endpoint', 'message': 'Unexpected $path'},
        }));
        await req.response.close();
      });

      final adapter = StripeTerminalSoftPosAdapter(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        secretKey: secretKey,
      );
      addTearDown(() => adapter.close(force: true));

      // Non-positive amounts rejected before touching network
      await expectLater(
        () => adapter.refundTap(
          providerRef: 'pi_captured_1',
          amountMinor: 0,
          currency: 'UAH',
          reason: 'requested_by_customer',
        ),
        throwsA(isA<DomainError>()),
      );
      await expectLater(
        () => adapter.refund(
          paymentId: 'pay-1',
          providerRef: 'pi_captured_1',
          amountMinor: -500,
          currency: 'UAH',
          reason: 'requested_by_customer',
        ),
        throwsA(isA<DomainError>()),
      );
      expect(refundRequests, isEmpty);

      // First partial refund via refundTap
      final r1 = await adapter.refundTap(
        providerRef: 'pi_captured_1',
        amountMinor: 10000,
        currency: 'UAH',
        reason: 'Partial item return',
      );
      expect(r1.refunded, isTrue);
      expect(r1.providerRef, equals('re_test_1'));

      // Second partial refund on the SAME payment intent with the SAME amount
      final r2 = await adapter.refundTap(
        providerRef: 'pi_captured_1',
        amountMinor: 10000,
        currency: 'UAH',
        reason: 'requested_by_customer',
      );
      expect(r2.refunded, isTrue);
      expect(r2.providerRef, equals('re_test_2'));

      // Third partial refund via PaymentAdapter.refund()
      final r3 = await adapter.refund(
        paymentId: 'pay-1',
        providerRef: 'pi_captured_1',
        amountMinor: 5000,
        currency: 'UAH',
        reason: 'duplicate',
      );
      expect(r3.refunded, isTrue);
      expect(r3.providerRef, equals('re_test_3'));

      expect(refundRequests.length, equals(3));
      final keys = refundRequests.map((r) => r['idempotencyKey'] as String).toSet();
      expect(keys.length, equals(3), reason: 'Every partial/repeat refund MUST have a distinct Idempotency-Key');

      final form1 = refundRequests[0]['form'] as Map<String, String>;
      expect(form1['payment_intent'], equals('pi_captured_1'));
      expect(form1['amount'], equals('10000'));
      expect(form1['reason'], equals('requested_by_customer'));
      expect(form1['metadata[reason]'], equals('Partial item return'));

      final form3 = refundRequests[2]['form'] as Map<String, String>;
      expect(form3['payment_intent'], equals('pi_captured_1'));
      expect(form3['amount'], equals('5000'));
      expect(form3['reason'], equals('duplicate'));
    });

    test('P1 Checkbox _buildSellPayload preserves exact tax-inclusive sum(goods) == sum(payments) parity',
        () async {
      final capturedPayloads = <Map<String, dynamic>>[];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final bodyText = await utf8.decoder.bind(req).join();
        if (req.uri.path == '/api/v1/cashier/signin') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{'access_token': 'jwt_vat_1'}));
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/receipts/sell') {
          capturedPayloads.add(jsonDecode(bodyText) as Map<String, dynamic>);
          req.response.statusCode = HttpStatus.created;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{'fiscal_code': 'FISC-VAT-1'}));
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final adapter = CheckboxPrroHttpAdapter(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        licenseKey: 'lic_vat_parity',
        pinCode: '1234',
      );
      addTearDown(() => adapter.close(force: true));

      // Exact PosCommerceService SaleLine format:
      // Line 1: qty=2, pre-tax unitPriceMinor=10000 (100.00 UAH), 20% VAT taxMinor=4000, lineTotalMinor=24000
      // Line 2: qty=3, pre-tax unitPriceMinor=278, taxMinor=166, lineTotalMinor=1000 (non-divisible by 3!)
      // Total: 25000 minor (250.00 UAH)
      await adapter.fiscalizeSale(
        saleId: 'sale-vat-20',
        totalMinor: 25000,
        taxMinor: 4166,
        currency: 'UAH',
        lines: const <Map<String, Object?>>[
          <String, Object?>{
            'itemId': 'sku-espresso',
            'label': 'Espresso Machine',
            'quantity': 2,
            'unitPriceMinor': 10000,
            'taxMinor': 4000,
            'lineTotalMinor': 24000,
          },
          <String, Object?>{
            'itemId': 'sku-filter',
            'label': 'Paper Filter Pack',
            'quantity': 3,
            'unitPriceMinor': 278,
            'taxMinor': 166,
            'lineTotalMinor': 1000,
          },
        ],
        paymentMethods: const <String>['softpos_nfc'],
      );

      expect(capturedPayloads.length, equals(1));
      final payload = capturedPayloads.single;
      final goods = (payload['goods'] as List<dynamic>).cast<Map<String, dynamic>>();
      final payments = (payload['payments'] as List<dynamic>).cast<Map<String, dynamic>>();

      var goodsSum = 0;
      for (final g in goods) {
        final goodObj = g['good'] as Map<String, dynamic>;
        final price = goodObj['price'] as int;
        final qtyMilli = g['quantity'] as int;
        var lineNet = ((price * qtyMilli) + 500) ~/ 1000;
        final discounts = (g['discounts'] as List<dynamic>?)?.cast<Map<String, dynamic>>();
        if (discounts != null) {
          for (final d in discounts) {
            lineNet -= d['value'] as int;
          }
        }
        goodsSum += lineNet;
      }

      var paymentsSum = 0;
      for (final p in payments) {
        paymentsSum += p['value'] as int;
      }

      expect(goodsSum, equals(25000));
      expect(paymentsSum, equals(25000));
      expect(goodsSum, equals(paymentsSum));
      // Line 1 exact tax-inclusive unit price is 12000 (120.00 UAH), zero discount needed
      expect((goods[0]['good'] as Map<String, dynamic>)['price'], equals(12000));
      expect(goods[0].containsKey('discounts'), isFalse);
    });

    test('P1 Checkbox repeat offline sell/return with same idempotencyId does not burn fiscal code or duplicate outbox',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        req.response.statusCode = HttpStatus.serviceUnavailable;
        req.response.write(jsonEncode(<String, Object?>{'message': 'outage'}));
        await req.response.close();
      });

      final adapter = CheckboxPrroHttpAdapter(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        licenseKey: 'lic_dedup_test',
        pinCode: '1234',
        offlineFiscalCodes: const <String>['OFF-DD-001', 'OFF-DD-002', 'OFF-DD-003'],
      );
      addTearDown(() => adapter.close(force: true));

      final sell1 = await adapter.fiscalizeSale(
        saleId: 'sale-dedup-1',
        totalMinor: 12000,
        taxMinor: 2000,
        currency: 'UAH',
        lines: const <Map<String, Object?>>[],
        paymentMethods: const <String>['cash'],
      );
      final sell2 = await adapter.fiscalizeSale(
        saleId: 'sale-dedup-1',
        totalMinor: 12000,
        taxMinor: 2000,
        currency: 'UAH',
        lines: const <Map<String, Object?>>[],
        paymentMethods: const <String>['cash'],
      );

      expect(sell1.fiscalNumber, equals('OFF-DD-001'));
      expect(sell2.fiscalNumber, equals('OFF-DD-001'));
      expect(adapter.pendingOfflineCount, equals(1));
      expect(adapter.remainingOfflineCodesCount, equals(2));

      final ret1 = await adapter.fiscalizeReturn(
        refundId: 'ref-dedup-1',
        saleId: 'sale-dedup-1',
        amountMinor: 5000,
        currency: 'UAH',
        reason: 'Customer return',
      );
      final ret2 = await adapter.fiscalizeReturn(
        refundId: 'ref-dedup-1',
        saleId: 'sale-dedup-1',
        amountMinor: 5000,
        currency: 'UAH',
        reason: 'Customer return',
      );

      expect(ret1.fiscalNumber, equals('OFF-DD-002'));
      expect(ret2.fiscalNumber, equals('OFF-DD-002'));
      expect(adapter.pendingOfflineCount, equals(2));
      expect(adapter.remainingOfflineCodesCount, equals(1));
    });

    test('P1 Checkbox concurrent 401 coalesces signIn and stale 401 never clobbers fresh JWT', () async {
      var signInCount = 0;
      var activeToken = 'jwt_initial_1';
      var sellAttemptsWithExpired = 0;
      final twoExpiredArrived = Completer<void>();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final bodyText = await utf8.decoder.bind(req).join();
        final path = req.uri.path;
        final auth = req.headers.value(HttpHeaders.authorizationHeader);

        if (path == '/api/v1/cashier/signin') {
          signInCount++;
          // Small delay to ensure concurrent requests overlap during signin
          await Future<void>.delayed(const Duration(milliseconds: 25));
          activeToken = 'jwt_v$signInCount';
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{'access_token': activeToken}));
          await req.response.close();
          return;
        }

        if (path == '/api/v1/receipts/sell') {
          final payload = jsonDecode(bodyText) as Map<String, dynamic>;
          final id = payload['id'] as String;

          // First token jwt_v1 is expired: wait until BOTH parallel requests arrive with jwt_v1,
          // then return 401 to req A immediately and delay req B's stale 401 by 60ms (after jwt_v2 is issued!).
          if (auth == 'Bearer jwt_v1') {
            sellAttemptsWithExpired++;
            if (sellAttemptsWithExpired == 2 && !twoExpiredArrived.isCompleted) {
              twoExpiredArrived.complete();
            }
            await twoExpiredArrived.future;
            if (id == 'idem-conc-b') {
              await Future<void>.delayed(const Duration(milliseconds: 60));
            }
            req.response.statusCode = HttpStatus.unauthorized;
            req.response.write(jsonEncode(<String, Object?>{'message': 'Token expired'}));
            await req.response.close();
            return;
          }

          expect(auth, equals('Bearer jwt_v2'));
          req.response.statusCode = HttpStatus.created;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, Object?>{'fiscal_code': 'FISC-$id'}));
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final adapter = CheckboxPrroHttpAdapter(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        licenseKey: 'lic_401_race',
        pinCode: '1234',
      );
      addTearDown(() => adapter.close(force: true));

      // Prime initial signIn -> jwt_v1 (signInCount == 1)
      await adapter.signIn();
      expect(signInCount, equals(1));

      // Fire 2 parallel sells with jwt_v1; both get 401 (one stale after jwt_v2 is already cached)
      final results = await Future.wait<PrroFiscalReceipt>(<Future<PrroFiscalReceipt>>[
        adapter.fiscalizeSale(
          saleId: 'sale-conc-a',
          idempotencyId: 'idem-conc-a',
          totalMinor: 1000,
          taxMinor: 0,
          currency: 'UAH',
          lines: const <Map<String, Object?>>[],
          paymentMethods: const <String>['cash'],
        ),
        adapter.fiscalizeSale(
          saleId: 'sale-conc-b',
          idempotencyId: 'idem-conc-b',
          totalMinor: 2000,
          taxMinor: 0,
          currency: 'UAH',
          lines: const <Map<String, Object?>>[],
          paymentMethods: const <String>['cash'],
        ),
      ]);

      expect(results[0].offlineMode, isFalse);
      expect(results[1].offlineMode, isFalse);
      expect(results[0].fiscalNumber, equals('FISC-idem-conc-a'));
      expect(results[1].fiscalNumber, equals('FISC-idem-conc-b'));
      // Exactly 2 signIns total (1 initial + 1 refresh); stale 401 did NOT trigger a 3rd signIn or wipe jwt_v2!
      expect(signInCount, equals(2));
      expect(adapter.hasCachedAccessToken, isTrue);
    });

    test('P1 Stripe verifyStripeWebhookSignature rejects huge overflowing t= cleanly with false', () {
      const whSecret = 'whsec_overflow_test';
      const payload = '{"id":"evt_overflow"}';
      final now = DateTime.utc(2026, 12, 3, 12, 0, 0);
      final dummyV1 = 'a' * 64;

      for (final badTimestamp in const <String>[
        '99999999999999999',
        '99999999999999999999999999',
        '8640000000001',
        '-100',
      ]) {
        expect(
          StripeTerminalSoftPosAdapter.verifyStripeWebhookSignature(
            payload: payload,
            stripeSignatureHeader: 't=$badTimestamp,v1=$dummyV1',
            webhookSecret: whSecret,
            now: now,
          ),
          isFalse,
          reason: 'Timestamp t=$badTimestamp must return false without throwing',
        );
      }
    });
  });
}
