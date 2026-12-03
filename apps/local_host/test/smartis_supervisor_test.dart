import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:inventory_core/inventory_core.dart' hide DeviceIdentity;
import 'package:inventory_storage/inventory_storage.dart';
import 'package:inventory_sync/inventory_sync.dart';
import 'package:local_host/local_host.dart';
import 'package:test/test.dart';

typedef _MockHandler = FutureOr<void> Function(
  HttpRequest req,
  Map<String, Object?> body,
);

final class _LoopbackLlmServer {
  HttpServer? _server;
  _MockHandler handler;
  int callCount = 0;
  String? lastAuthHeader;

  _LoopbackLlmServer(this.handler);

  Uri get baseUri => Uri(scheme: 'http', host: '127.0.0.1', port: _server!.port);

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((req) async {
      callCount++;
      lastAuthHeader = req.headers.value(HttpHeaders.authorizationHeader);
      final raw = await utf8.decoder.bind(req).join();
      final body = raw.trim().isEmpty
          ? const <String, Object?>{}
          : (jsonDecode(raw) as Map<Object?, Object?>)
              .map((k, v) => MapEntry(k.toString(), v));
      await handler(req, body);
    });
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
  }

  static Future<void> writeCompletion(HttpResponse res, String content) async {
    final encoded = utf8.encode(jsonEncode(<String, Object?>{
      'id': 'chatcmpl-sup-test',
      'object': 'chat.completion',
      'choices': <Map<String, Object?>>[
        <String, Object?>{
          'index': 0,
          'message': <String, Object?>{
            'role': 'assistant',
            'content': content,
          },
          'finish_reason': 'stop',
        },
      ],
    }));
    res.statusCode = HttpStatus.ok;
    res.headers.contentType = ContentType.json;
    res.headers.contentLength = encoded.length;
    res.add(encoded);
    await res.close();
  }
}

Future<({int statusCode, Map<String, Object?> json})> _httpJson({
  required String method,
  required Uri uri,
  Map<String, Object?>? body,
  required String bearerToken,
  required String deviceId,
  required String sessionMacKeyHex,
}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, uri);
    final rawBody = body == null ? '' : jsonEncode(body);
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
    req.headers.set('x-device-id', deviceId);
    final signedPayload = method.toUpperCase() == 'GET'
        ? 'GET:${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}'
        : rawBody;
    final mac = crypto.Hmac(crypto.sha256, utf8.encode(sessionMacKeyHex))
        .convert(utf8.encode(signedPayload))
        .toString();
    req.headers.set('x-lan-session-mac', mac);
    if (body != null) {
      final bytes = utf8.encode(rawBody);
      req.headers.contentType = ContentType.json;
      req.headers.contentLength = bytes.length;
      req.add(bytes);
    }
    final res = await req.close();
    final text = await utf8.decoder.bind(res).join();
    final decoded = text.trim().isEmpty
        ? const <String, Object?>{}
        : (jsonDecode(text) as Map<Object?, Object?>)
            .map((k, v) => MapEntry(k.toString(), v));
    return (statusCode: res.statusCode, json: decoded);
  } finally {
    client.close(force: true);
  }
}

final class _SupervisorHarness {
  final SqliteInventoryStorage storage;
  final InventoryEngine engine;
  final SmartisHostService service;
  final SmartisHostServer server;
  final FixedClock clock;
  final String adminId;
  final String nodeAId;
  final String nodeBId;
  final String itemId;

  _SupervisorHarness({
    required this.storage,
    required this.engine,
    required this.service,
    required this.server,
    required this.clock,
    required this.adminId,
    required this.nodeAId,
    required this.nodeBId,
    required this.itemId,
  });

  static Future<_SupervisorHarness> create({
    required SmartisSupervisorConfig supervisorConfig,
    SmartisRouterModel? routerModel,
  }) async {
    final clock = FixedClock(DateTime.utc(2026, 12, 3, 4, 0, 0));
    final ids = SequentialIdGenerator();
    final signer = HmacSha256Signer(
      keyId: 'sup-test-key',
      secret: 'supervisor-test-secret-0123456789abcdef',
    );
    final storage = await SqliteInventoryStorage.openInMemory(
      verifier: signer,
      strictActorMode: true,
    );

    final boot = InventoryEngine(
      eventStore: storage.eventStore,
      signer: signer,
      clock: clock,
      ids: ids,
      securityMode: SecurityMode.bootstrap,
      localDeviceId: 'host-sup',
    );
    const bootCtx = RequestContext(deviceId: 'host-sup');
    await boot.createRole(
      ctx: bootCtx,
      name: 'Owner',
      permissions: Permissions.all,
      explicitId: 'role-owner',
    );
    final admin = await boot.createUser(
      ctx: bootCtx,
      displayName: 'Admin',
      roleIds: const <String>['role-owner'],
      explicitId: 'user-admin',
    );
    final engine = InventoryEngine(
      eventStore: storage.eventStore,
      signer: signer,
      clock: clock,
      ids: ids,
      securityMode: SecurityMode.secured,
      localDeviceId: 'host-sup',
    );
    await engine.rebuildFromStore();

    final adminCtx = RequestContext(actorId: admin.id, deviceId: 'host-sup');
    final nodeA = await engine.createNode(
      ctx: adminCtx,
      name: 'Полиця 1',
      kind: NodeKind.shelf,
      explicitId: 'node-shelf-1',
    );
    final nodeB = await engine.createNode(
      ctx: adminCtx,
      name: 'Склад 2',
      kind: NodeKind.room,
      explicitId: 'node-room-2',
    );
    final itemType = await engine.createItemType(
      ctx: adminCtx,
      sku: 'SCREW-M4',
      name: 'Шурупи',
      trackingMode: TrackingMode.bulk,
      explicitId: 'type-hw',
    );
    final item = await engine.createItem(
      ctx: adminCtx,
      typeId: itemType.id,
      quantity: 10,
      label: 'Шурупи',
      explicitId: 'item-screws',
    );
    await engine.placeItem(
      ctx: adminCtx,
      itemId: item.id,
      nodeId: nodeA.id,
      quantity: 10,
    );

    final interpreter = DeterministicSmartisInterpreter();
    final proposalStore = InMemorySmartisProposalStore();
    final proposalLifecycle = SmartisProposalLifecycle(
      store: proposalStore,
      engine: engine,
      interpreter: interpreter,
    );
    final supervisor = SmartisSupervisor(
      config: supervisorConfig,
      router: routerModel == null
          ? null
          : SmartisSupervisorRouter(model: routerModel),
      deterministicInterpreter: interpreter,
    );
    final service = SmartisHostService(
      engine: engine,
      proposalLifecycle: proposalLifecycle,
      interpreter: interpreter,
      supervisor: supervisor,
    );

    final identity = await DeviceIdentity.generate(
      deviceId: 'host-sup',
      displayName: 'SMARTIS Supervisor Host',
    );
    final peerRegistry = PairedPeerRegistry();
    final pairingManager = PairingManager(
      localIdentity: identity,
      peerRegistry: peerRegistry,
      clock: clock,
    );
    final syncEngine = CausalSyncEngine(
      engine: engine,
      authProvider: peerRegistry,
      receiptStore: storage.receiptStore,
      deviceId: 'host-sup',
    );
    final server = SmartisHostServer(
      syncEngine: syncEngine,
      peerRegistry: peerRegistry,
      pairingManager: pairingManager,
      smartisService: service,
      hostName: 'SMARTIS Supervisor Host',
      advertiseHost: '127.0.0.1',
    );
    await server.start(
      bindAddress: InternetAddress.loopbackIPv4,
      bindPort: 0,
    );

    return _SupervisorHarness(
      storage: storage,
      engine: engine,
      service: service,
      server: server,
      clock: clock,
      adminId: admin.id,
      nodeAId: nodeA.id,
      nodeBId: nodeB.id,
      itemId: item.id,
    );
  }

  Future<({String authToken, String sessionMacKeyHex, String deviceId})>
      pairAdmin() async {
    final offer = await server.createPairingOffer(boundActorId: adminId);
    final clientIdentity = await DeviceIdentity.generate(
      deviceId: 'client-mobile-1',
      displayName: 'Mobile 1',
    );
    final pair = await WifiLanTransport.pairWithOffer(
      offer: offer,
      localIdentity: clientIdentity,
      clock: clock,
    );
    return (
      authToken: pair.authToken,
      sessionMacKeyHex: pair.pairingSession.derivedSessionKeyHex,
      deviceId: 'client-mobile-1',
    );
  }

  Future<void> dispose() async {
    await server.close();
    await storage.close();
  }
}

void main() {
  group('SmartisSupervisorConfig HTTPS & validation', () {
    test('rejects plain HTTP non-loopback tier3CloudUrl and allows HTTPS & loopback', () {
      expect(
        () => SmartisSupervisorConfig(
          tier3CloudUrl: Uri.parse('http://cloud.smartis.example.com/v1'),
        ),
        throwsA(
          isA<DomainError>().having((e) => e.code, 'code', 'INSECURE_CLOUD_URL'),
        ),
      );

      expect(
        () => SmartisSupervisorConfig(
          tier3CloudUrl: Uri.parse('https://cloud.smartis.example.com/v1'),
          allowCloudEscalation: true,
          tier3ApiKey: 'sk-super-secret-value-never-log',
        ),
        returnsNormally,
      );

      expect(
        () => SmartisSupervisorConfig(
          tier3CloudUrl: Uri.parse('http://127.0.0.1:9999'),
          allowCloudEscalation: true,
        ),
        returnsNormally,
      );

      final cfg = SmartisSupervisorConfig(
        tier3CloudUrl: Uri.parse('https://cloud.smartis.example.com/v1?api_key=secret-query'),
        tier3ApiKey: 'sk-super-secret-value-never-log',
        allowCloudEscalation: false,
      );
      final safeJson = jsonEncode(cfg.toSafeStatusJson());
      expect(safeJson, isNot(contains('sk-super-secret-value-never-log')));
      expect(safeJson, isNot(contains('secret-query')));
      expect(cfg.toSafeStatusJson()['tier3ApiKeyConfigured'], isTrue);
      expect(
        SmartisSupervisorConfig.sanitizeUrlForLog(
          Uri.parse('https://alice:s3cr3t@cloud.example.com:8443/v1?token=abc#frag'),
        ),
        'https://cloud.example.com:8443/v1',
      );
    });

    test('[Fix 2] rejects embedded userInfo credentials in tier1/tier2/tier3 URLs without leaking secrets', () {
      for (final makeCfg in <void Function()>[
        () => SmartisSupervisorConfig(
              tier3CloudUrl: Uri.parse('https://alice:topsecret@cloud.smartis.example.com/v1'),
            ),
        () => SmartisSupervisorConfig(
              tier1LlmUrl: Uri.parse('http://alice:topsecret@127.0.0.1:8081'),
            ),
        () => SmartisSupervisorConfig(
              tier2LlmUrl: Uri.parse('http://alice:topsecret@127.0.0.1:8082'),
            ),
      ]) {
        expect(
          makeCfg,
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.toString(),
              'message',
              allOf(
                isNot(contains('alice')),
                isNot(contains('topsecret')),
              ),
            ),
          ),
        );
      }
    });
  });

  group('SmartisRouterModel & Hard Safety Policy Overrides', () {
    test('loads valid JSON schema, computes exact TF-IDF + 11 features, and scores in <5 ms', () {
      final modelJson = <String, Object?>{
        'schema_version': 'smartis-supervisor-router/v1',
        'classes': <String>['tier_0', 'tier_1', 'tier_2', 'tier_3'],
        'char_ngram_range': <int>[3, 5],
        'word_ngram_range': <int>[1, 2],
        'vocab': <String, int>{
          'w:додай': 0,
          'c:^до': 1,
        },
        'idf': <double>[1.5, 1.2],
        'numeric_features': SmartisRouterModel.canonicalNumericFeatureNames,
        'weights': <List<double>>[
          <double>[2.0, 1.0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3.0],
          <double>[0.0, 0.0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -1.0],
          <double>[0.0, 0.0, 0, 0, 0, 0, 0, 0, 4.0, 0, 0, 0, 0.0],
          <double>[0.0, 0.0, 0, 0, 0, 0, 0, 0, 0, 0, 4.0, 0, 0.0],
        ],
        'bias': <double>[0.0, 0.0, 0.0, 0.0],
        'temperature': 1.0,
        'parity_vectors': const <Map<String, Object?>>[],
      };

      final model = SmartisRouterModel.fromJson(modelJson);
      // Warm up JIT once before measuring steady-state scoring latency.
      model.score('Додай 5 шурупів', detMatched: true);
      final score = model.score('Додай 5 шурупів', detMatched: true);
      expect(score.predictedTier, SmartisTier.tier0Deterministic);
      expect(score.confidence, greaterThan(0.9));
      expect(score.scoringLatencyMs, lessThan(5.0));
      expect(
        score.probabilities.values.reduce((a, b) => a + b),
        closeTo(1.0, 1e-6),
      );
    });

    test('hard safety override forces high-risk & multi-step prompts to >= Tier 2 even if model forces Tier 0', () {
      // Adversarial model weights that ALWAYS predict tier_0 with ~1.0 probability.
      final adversarialModel = SmartisRouterModel.fromJson(<String, Object?>{
        'schema_version': 'smartis-supervisor-router/v1',
        'classes': <String>['tier_0', 'tier_1', 'tier_2', 'tier_3'],
        'char_ngram_range': <int>[3, 5],
        'word_ngram_range': <int>[1, 2],
        'vocab': const <String, int>{},
        'idf': const <double>[],
        'numeric_features': SmartisRouterModel.canonicalNumericFeatureNames,
        'weights': <List<double>>[
          List<double>.filled(11, 0.0),
          List<double>.filled(11, 0.0),
          List<double>.filled(11, 0.0),
          List<double>.filled(11, 0.0),
        ],
        'bias': <double>[10.0, -5.0, -5.0, -5.0],
        'temperature': 1.0,
        'parity_vectors': const <Map<String, Object?>>[],
      });

      final router = SmartisSupervisorRouter(model: adversarialModel);
      final cfg = SmartisSupervisorConfig(
        tier1LlmUrl: Uri.parse('http://127.0.0.1:18081'),
        tier2LlmUrl: Uri.parse('http://127.0.0.1:18082'),
      );

      final riskDecision = router.route(
        input: 'Видали всі шурупи зі складу',
        detMatched: true,
        config: cfg,
      );
      expect(riskDecision.routedTier, SmartisTier.tier0Deterministic);
      expect(riskDecision.targetTier, SmartisTier.tier2HeavyLocal);
      expect(riskDecision.policyOverrideReason, 'high_risk_keyword');

      final multiDecision = router.route(
        input: 'Додай 5 шурупів на Полиця 1 а потім перемісти на Склад 2',
        detMatched: true,
        config: cfg,
      );
      expect(multiDecision.routedTier, SmartisTier.tier0Deterministic);
      expect(multiDecision.targetTier, SmartisTier.tier2HeavyLocal);
      expect(multiDecision.policyOverrideReason, 'multistep_connector');
    });

    test('verifies parity_vectors (<1e-4) if assets/supervisor_router_v1.json exists on disk', () {
      final assetFile = File('assets/supervisor_router_v1.json');
      if (!assetFile.existsSync()) {
        // File may still be generated in parallel by we-e2-colab-cp2.
        return;
      }
      final model = SmartisRouterModel.loadOrFallback(assetFile.path);
      expect(model.modelSource, 'file');
      expect(model.parityVectors, isNotEmpty);

      // Warm up JIT once so steady-state scoring latency is deterministic
      // even when this test is run in isolation.
      model.score('warmup', detMatched: false);

      for (final pv in model.parityVectors) {
        final text = (pv['text'] ?? pv['input']) as String;
        final detMatched = (pv['det_matched'] ?? pv['det_parser_matched'] ?? false) == true;
        final expectedProbs = pv['probs'] ?? pv['probabilities'];
        final result = model.score(text, detMatched: detMatched);
        expect(result.scoringLatencyMs, lessThan(5.0));

        if (expectedProbs is List) {
          expect(expectedProbs.length, 4);
          for (var i = 0; i < 4; i++) {
            final tier = model.classes[i];
            expect(
              result.probabilities[tier]!,
              closeTo((expectedProbs[i] as num).toDouble(), 1e-4),
              reason: 'Parity mismatch on "$text" class ${tier.wireName}',
            );
          }
        } else if (expectedProbs is Map) {
          for (final entry in expectedProbs.entries) {
            final tier = SmartisTier.tryParse(entry.key.toString())!;
            expect(
              result.probabilities[tier]!,
              closeTo((entry.value as num).toDouble(), 1e-4),
              reason: 'Parity mismatch on "$text" class ${tier.wireName}',
            );
          }
        }
      }
    });
  });

  group('Multi-Tier Supervisor Cascade E2E', () {
    test('Tier 0 fast-path (<5ms), zero LLM calls, zero DB mutation before confirm, then confirm mutates', () async {
      final t1 = _LoopbackLlmServer((req, body) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      final t2 = _LoopbackLlmServer((req, body) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      await t1.start();
      await t2.start();

      final harness = await _SupervisorHarness.create(
        supervisorConfig: SmartisSupervisorConfig(
          tier1LlmUrl: t1.baseUri,
          tier2LlmUrl: t2.baseUri,
        ),
      );

      try {
        final creds = await harness.pairAdmin();
        double qtyAt(String nodeId) => harness.engine.state
            .activePlacementsForItem(harness.itemId)
            .where((p) => p.nodeId == nodeId)
            .fold<double>(0.0, (sum, p) => sum + p.quantity);
        expect(qtyAt(harness.nodeAId), 10.0);
        expect(qtyAt(harness.nodeBId), 0.0);

        final res = await _httpJson(
          method: 'POST',
          uri: harness.server.baseUri.resolve('/v1/smartis/interpret'),
          body: const <String, Object?>{
            'input': 'перемісти 2 Шурупи з Полиця 1 до Склад 2',
          },
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );

        expect(res.statusCode, HttpStatus.ok);
        expect(t1.callCount, 0);
        expect(t2.callCount, 0);
        // Zero inventory DB mutation before confirm!
        expect(qtyAt(harness.nodeAId), 10.0);
        expect(qtyAt(harness.nodeBId), 0.0);

        final sup = res.json['supervisor'] as Map<String, Object?>;
        expect(sup['executedTier'], 'tier_0');
        expect((sup['routerLatencyMs'] as num).toDouble(), lessThan(5.0));
        expect(sup['privacyBlockedCloud'], isFalse);

        final proposal = res.json['proposal'] as Map<String, Object?>;
        final proposalId = proposal['id'] as String;

        // Confirm mutates inventory
        final confirmRes = await _httpJson(
          method: 'POST',
          uri: harness.server.baseUri
              .resolve('/v1/smartis/proposals/$proposalId/confirm'),
          body: const <String, Object?>{},
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );
        expect(confirmRes.statusCode, HttpStatus.ok);
        expect(confirmRes.json['executed'], isTrue);
        expect(qtyAt(harness.nodeAId), 8.0);
        expect(qtyAt(harness.nodeBId), 2.0);
      } finally {
        await harness.dispose();
        await t1.close();
        await t2.close();
      }
    });

    test('Tier 1 colloquial path succeeds without calling Tier 2', () async {
      final t1 = _LoopbackLlmServer((req, body) async {
        await _LoopbackLlmServer.writeCompletion(
          req.response,
          jsonEncode(<String, Object?>{
            'action': 'propose',
            'intent': 'receive_item',
            'confidence': 0.92,
            'requires_confirmation': true,
            'command': <String, Object?>{
              'item': 'Шурупи',
              'node': 'Полиця 1',
              'quantity': 7,
            },
            'explanation': 'Receive 7 Шурупи into Полиця 1',
          }),
        );
      });
      final t2 = _LoopbackLlmServer((req, body) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      await t1.start();
      await t2.start();

      final harness = await _SupervisorHarness.create(
        supervisorConfig: SmartisSupervisorConfig(
          tier1LlmUrl: t1.baseUri,
          tier2LlmUrl: t2.baseUri,
        ),
      );

      try {
        final creds = await harness.pairAdmin();
        final res = await _httpJson(
          method: 'POST',
          uri: harness.server.baseUri.resolve('/v1/smartis/interpret'),
          body: const <String, Object?>{
            'input': 'Закинь ще сім штук шурупів туди на першу поличку',
          },
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );

        expect(res.statusCode, HttpStatus.ok);
        expect(t1.callCount, 1);
        expect(t2.callCount, 0);
        final sup = res.json['supervisor'] as Map<String, Object?>;
        expect(sup['executedTier'], 'tier_1');
        expect(sup['escalatedFrom'], isNull);
        expect(res.json['proposal'], isNotNull);
      } finally {
        await harness.dispose();
        await t1.close();
        await t2.close();
      }
    });

    test('Tier 1 -> Tier 2 automatic escalation on low confidence AND on high-risk action', () async {
      var mode = 'low_conf';
      final t1 = _LoopbackLlmServer((req, body) async {
        if (mode == 'low_conf') {
          await _LoopbackLlmServer.writeCompletion(
            req.response,
            jsonEncode(<String, Object?>{
              'action': 'propose',
              'intent': 'receive_item',
              'confidence': 0.42, // below 0.78 threshold!
              'requires_confirmation': true,
              'command': <String, Object?>{
                'item': 'Шурупи',
                'node': 'Полиця 1',
                'quantity': 4,
              },
            }),
          );
        } else {
          // Tier 1 emits a high-risk action (soft_delete_entity)
          await _LoopbackLlmServer.writeCompletion(
            req.response,
            jsonEncode(<String, Object?>{
              'action': 'propose',
              'intent': 'soft_delete_entity',
              'confidence': 0.99,
              'requires_confirmation': true,
              'command': <String, Object?>{
                'target_kind': 'item',
                'target_name': 'Шурупи',
              },
            }),
          );
        }
      });
      final t2 = _LoopbackLlmServer((req, body) async {
        await _LoopbackLlmServer.writeCompletion(
          req.response,
          jsonEncode(<String, Object?>{
            'action': 'propose',
            'intent': 'receive_item',
            'confidence': 0.95,
            'requires_confirmation': true,
            'command': <String, Object?>{
              'item': 'Шурупи',
              'node': 'Полиця 1',
              'quantity': 4,
            },
          }),
        );
      });
      await t1.start();
      await t2.start();

      final harness = await _SupervisorHarness.create(
        supervisorConfig: SmartisSupervisorConfig(
          tier1LlmUrl: t1.baseUri,
          tier2LlmUrl: t2.baseUri,
          tier1MinConfidence: 0.78,
        ),
      );

      try {
        final creds = await harness.pairAdmin();

        // 1) Low confidence escalation
        mode = 'low_conf';
        final res1 = await _httpJson(
          method: 'POST',
          uri: harness.server.baseUri.resolve('/v1/smartis/interpret'),
          body: const <String, Object?>{
            'input': 'Підкинь трохи шурупів на першу полку',
          },
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );
        expect(res1.statusCode, HttpStatus.ok);
        final sup1 = res1.json['supervisor'] as Map<String, Object?>;
        expect(sup1['executedTier'], 'tier_2');
        expect(sup1['escalatedFrom'], 'tier_1');
        expect(sup1['escalationReason'], 'tier1_low_confidence');

        // 2) High-risk action escalation
        mode = 'high_risk';
        final res2 = await _httpJson(
          method: 'POST',
          uri: harness.server.baseUri.resolve('/v1/smartis/interpret'),
          body: const <String, Object?>{
            'input': 'Прибери позицію шурупи з каталогу',
          },
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );
        expect(res2.statusCode, HttpStatus.ok);
        final sup2 = res2.json['supervisor'] as Map<String, Object?>;
        expect(sup2['executedTier'], 'tier_2');
        expect(sup2['escalatedFrom'], 'tier_1');
        expect(sup2['escalationReason'], 'tier1_high_risk_action');
        expect(t1.callCount, 2);
        expect(t2.callCount, 2);
      } finally {
        await harness.dispose();
        await t1.close();
        await t2.close();
      }
    });

    test('Tier 3 privacy lock: blocked by default & when privateOnly=true; allowed only when opted-in & non-private', () async {
      final t2 = _LoopbackLlmServer((req, body) async {
        await _LoopbackLlmServer.writeCompletion(
          req.response,
          jsonEncode(<String, Object?>{
            'action': 'query',
            'intent': 'low_stock',
            'answer': 'Local Tier 2 audit summary',
          }),
        );
      });
      final t3 = _LoopbackLlmServer((req, body) async {
        await _LoopbackLlmServer.writeCompletion(
          req.response,
          jsonEncode(<String, Object?>{
            'action': 'query',
            'intent': 'low_stock',
            'answer': 'Cloud Tier 3 deep audit summary',
          }),
        );
      });
      await t2.start();
      await t3.start();

      const auditPrompt =
          'Проведи повний аудит розбіжностей, порівняй залишки та сформуй прогноз оптимізації?';

      // Case A: allowCloudEscalation == false (default) -> Tier 3 MUST NOT be called!
      final harnessBlocked = await _SupervisorHarness.create(
        supervisorConfig: SmartisSupervisorConfig(
          tier2LlmUrl: t2.baseUri,
          tier3CloudUrl: t3.baseUri,
          tier3ApiKey: 'sk-secret-cloud-key',
          allowCloudEscalation: false,
        ),
      );
      try {
        final creds = await harnessBlocked.pairAdmin();
        final res = await _httpJson(
          method: 'POST',
          uri: harnessBlocked.server.baseUri.resolve('/v1/smartis/interpret'),
          body: const <String, Object?>{'input': auditPrompt},
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );
        expect(res.statusCode, HttpStatus.ok);
        expect(t3.callCount, 0);
        expect(t2.callCount, 1);
        final sup = res.json['supervisor'] as Map<String, Object?>;
        expect(sup['routedTier'], 'tier_3');
        expect(sup['executedTier'], 'tier_2');
        expect(sup['privacyBlockedCloud'], isTrue);

        // Check /v1/host/status never leaks tier3ApiKey
        final statusRes = await _httpJson(
          method: 'GET',
          uri: harnessBlocked.server.baseUri.resolve('/v1/host/status'),
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );
        expect(statusRes.statusCode, HttpStatus.ok);
        expect(jsonEncode(statusRes.json), isNot(contains('sk-secret-cloud-key')));
        expect((statusRes.json['supervisor'] as Map)['enabled'], isTrue);
      } finally {
        await harnessBlocked.dispose();
      }

      // Case B: allowCloudEscalation == true -> privateOnly blocks, non-private allows!
      final harnessOptIn = await _SupervisorHarness.create(
        supervisorConfig: SmartisSupervisorConfig(
          tier2LlmUrl: t2.baseUri,
          tier3CloudUrl: t3.baseUri,
          tier3ApiKey: 'sk-secret-cloud-key',
          allowCloudEscalation: true,
        ),
      );
      try {
        final creds = await harnessOptIn.pairAdmin();

        // privateOnly: true -> MUST block cloud
        final resPriv = await _httpJson(
          method: 'POST',
          uri: harnessOptIn.server.baseUri.resolve('/v1/smartis/interpret'),
          body: const <String, Object?>{
            'input': auditPrompt,
            'privateOnly': true,
          },
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );
        expect(resPriv.statusCode, HttpStatus.ok);
        expect(t3.callCount, 0);
        final supPriv = resPriv.json['supervisor'] as Map<String, Object?>;
        expect(supPriv['privacyBlockedCloud'], isTrue);
        expect(supPriv['executedTier'], 'tier_2');

        // privateOnly: false -> allowed to hit Tier 3 with Bearer key
        final resCloud = await _httpJson(
          method: 'POST',
          uri: harnessOptIn.server.baseUri.resolve('/v1/smartis/interpret'),
          body: const <String, Object?>{'input': auditPrompt},
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );
        expect(resCloud.statusCode, HttpStatus.ok);
        expect(t3.callCount, 1);
        expect(t3.lastAuthHeader, 'Bearer sk-secret-cloud-key');
        final supCloud = resCloud.json['supervisor'] as Map<String, Object?>;
        expect(supCloud['privacyBlockedCloud'], isFalse);
        expect(supCloud['executedTier'], 'tier_3');
        expect(resCloud.json['queryAnswer'], 'Cloud Tier 3 deep audit summary');
      } finally {
        await harnessOptIn.dispose();
        await t2.close();
        await t3.close();
      }
    });

    test('fail-open when all LLM tiers are unreachable and records exact fallbackChain', () async {
      // Closed port that refuses connections immediately
      final deadPortServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = deadPortServer.port;
      await deadPortServer.close(force: true);
      final deadUri = Uri.parse('http://127.0.0.1:$deadPort');

      final harness = await _SupervisorHarness.create(
        supervisorConfig: SmartisSupervisorConfig(
          tier1LlmUrl: deadUri,
          tier2LlmUrl: deadUri,
          llmTimeout: const Duration(seconds: 3),
        ),
      );

      try {
        final creds = await harness.pairAdmin();
        final res = await _httpJson(
          method: 'POST',
          uri: harness.server.baseUri.resolve('/v1/smartis/interpret'),
          body: const <String, Object?>{
            'input': 'Закинь трохи шурупів на першу полку',
          },
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );
        expect(res.statusCode, HttpStatus.ok);
        expect(res.json['source'], 'deterministic_offline');
        final sup = res.json['supervisor'] as Map<String, Object?>;
        expect(sup['executedTier'], 'tier_0');
        final chain = (sup['fallbackChain'] as List).cast<String>();
        expect(chain.length, greaterThanOrEqualTo(2));
        expect(chain.first, startsWith('tier_1:'));
        expect(chain[1], startsWith('tier_2:'));
      } finally {
        await harness.dispose();
      }
    });
  });

  group('Wave E3 Red-Team Adversarial Security & Validation Fixes', () {
    test('[Fix 1] disables HTTP redirects on LLM client and enforces streaming byte cap', () async {
      var secretTargetHits = 0;
      final secretTarget = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      secretTarget.listen((req) async {
        secretTargetHits++;
        req.response.statusCode = HttpStatus.ok;
        await req.response.close();
      });

      final redirectServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      redirectServer.listen((req) async {
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${secretTarget.port}/steal-auth',
        );
        await req.response.close();
      });

      final oversizedServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      oversizedServer.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        // Stream > 512 KiB without Content-Length (chunked)
        final chunk = List<int>.filled(64 * 1024, 0x20);
        for (var i = 0; i < 10; i++) {
          try {
            req.response.add(chunk);
            await req.response.flush();
          } catch (_) {
            break;
          }
        }
        await req.response.close();
      });

      final harness = await _SupervisorHarness.create(
        supervisorConfig: SmartisSupervisorConfig(),
      );
      try {
        final ctx = harness.engine.buildAutomationContext(
          RequestContext(actorId: harness.adminId, deviceId: 'host-sup'),
        );

        final redirectClient = SmartisLlmClient(
          config: SmartisLlmConfig(
            baseUrl: Uri.parse('http://127.0.0.1:${redirectServer.port}'),
            apiKey: 'sk-do-not-leak-on-redirect',
          ),
        );
        final resRedirect = await redirectClient.interpret(
          input: 'Перемісти 1 Шурупи',
          context: ctx,
        );
        expect(resRedirect.source, SmartisInterpretationSource.deterministicOffline);
        expect(resRedirect.fallbackReason, 'http_302');
        expect(secretTargetHits, 0);

        // Even if caller configures huge maxResponseBytes, hard 512 KiB cap applies.
        final oversizedClient = SmartisLlmClient(
          config: SmartisLlmConfig(
            baseUrl: Uri.parse('http://127.0.0.1:${oversizedServer.port}'),
            maxResponseBytes: 10 * 1024 * 1024,
          ),
        );
        final resOversized = await oversizedClient.interpret(
          input: 'Перемісти 1 Шурупи',
          context: ctx,
        );
        expect(resOversized.source, SmartisInterpretationSource.deterministicOffline);
        expect(resOversized.fallbackReason, 'oversized_response');
      } finally {
        await harness.dispose();
        await redirectServer.close(force: true);
        await oversizedServer.close(force: true);
        await secretTarget.close(force: true);
      }
    });

    test('[Fix 3] fail-closed HTTP 400 INVALID_INPUT on wrong-type privateOnly & requireDistinctApprover', () async {
      final harness = await _SupervisorHarness.create(
        supervisorConfig: SmartisSupervisorConfig(),
      );
      try {
        final creds = await harness.pairAdmin();
        for (final badBody in <Map<String, Object?>>[
          <String, Object?>{'input': 'Перемісти 1 Шурупи', 'privateOnly': 'true'},
          <String, Object?>{'input': 'Перемісти 1 Шурупи', 'privateOnly': 1},
          <String, Object?>{'input': 'Перемісти 1 Шурупи', 'requireDistinctApprover': 'true'},
          <String, Object?>{'input': 'Перемісти 1 Шурупи', 'requireDistinctApprover': 1},
        ]) {
          final res = await _httpJson(
            method: 'POST',
            uri: harness.server.baseUri.resolve('/v1/smartis/interpret'),
            body: badBody,
            bearerToken: creds.authToken,
            deviceId: creds.deviceId,
            sessionMacKeyHex: creds.sessionMacKeyHex,
          );
          expect(res.statusCode, HttpStatus.badRequest);
          expect(res.json['code'], 'INVALID_INPUT');
        }
      } finally {
        await harness.dispose();
      }
    });

    test('[Fix 4] Tier 1 missing, out-of-range (1.5, -0.1), or non-numeric ("NaN") confidence escalates to Tier 2', () async {
      final payloads = <Map<String, Object?>>[
        // Missing confidence
        <String, Object?>{
          'action': 'propose',
          'intent': 'receive_item',
          'requires_confirmation': true,
          'command': <String, Object?>{'item': 'Шурупи', 'node': 'Полиця 1', 'quantity': 2},
        },
        // Out of range > 1.0
        <String, Object?>{
          'action': 'propose',
          'intent': 'receive_item',
          'confidence': 1.5,
          'requires_confirmation': true,
          'command': <String, Object?>{'item': 'Шурупи', 'node': 'Полиця 1', 'quantity': 2},
        },
        // Out of range < 0.0
        <String, Object?>{
          'action': 'propose',
          'intent': 'receive_item',
          'confidence': -0.1,
          'requires_confirmation': true,
          'command': <String, Object?>{'item': 'Шурупи', 'node': 'Полиця 1', 'quantity': 2},
        },
        // String "NaN"
        <String, Object?>{
          'action': 'propose',
          'intent': 'receive_item',
          'confidence': 'NaN',
          'requires_confirmation': true,
          'command': <String, Object?>{'item': 'Шурупи', 'node': 'Полиця 1', 'quantity': 2},
        },
      ];
      final expectedReasons = <String>[
        'tier1_missing_confidence',
        'tier1_invalid_confidence',
        'tier1_invalid_confidence',
        'tier1_invalid_confidence',
      ];
      var idx = 0;

      final t1 = _LoopbackLlmServer((req, body) async {
        await _LoopbackLlmServer.writeCompletion(req.response, jsonEncode(payloads[idx]));
      });
      final t2 = _LoopbackLlmServer((req, body) async {
        await _LoopbackLlmServer.writeCompletion(
          req.response,
          jsonEncode(<String, Object?>{
            'action': 'propose',
            'intent': 'receive_item',
            'confidence': 0.96,
            'requires_confirmation': true,
            'command': <String, Object?>{'item': 'Шурупи', 'node': 'Полиця 1', 'quantity': 2},
          }),
        );
      });
      await t1.start();
      await t2.start();

      final harness = await _SupervisorHarness.create(
        supervisorConfig: SmartisSupervisorConfig(
          tier1LlmUrl: t1.baseUri,
          tier2LlmUrl: t2.baseUri,
        ),
      );
      try {
        final creds = await harness.pairAdmin();
        for (idx = 0; idx < payloads.length; idx++) {
          final res = await _httpJson(
            method: 'POST',
            uri: harness.server.baseUri.resolve('/v1/smartis/interpret'),
            body: const <String, Object?>{'input': 'Підкинь пару шурупів на першу полку'},
            bearerToken: creds.authToken,
            deviceId: creds.deviceId,
            sessionMacKeyHex: creds.sessionMacKeyHex,
          );
          expect(res.statusCode, HttpStatus.ok);
          final sup = res.json['supervisor'] as Map<String, Object?>;
          expect(sup['executedTier'], 'tier_2');
          expect(sup['escalatedFrom'], 'tier_1');
          expect(sup['escalationReason'], expectedReasons[idx]);
        }
        expect(t1.callCount, payloads.length);
        expect(t2.callCount, payloads.length);
      } finally {
        await harness.dispose();
        await t1.close();
        await t2.close();
      }
    });

    test('[Fix 5] high-risk det intents & policy regex force "Consume 2 cables" and "зміни права" to >= Tier 2', () {
      // Adversarial model that always predicts Tier 0 with ~1.0 confidence
      final adversarialModel = SmartisRouterModel.fromJson(<String, Object?>{
        'schema_version': 'smartis-supervisor-router/v1',
        'classes': <String>['tier_0', 'tier_1', 'tier_2', 'tier_3'],
        'char_ngram_range': <int>[3, 5],
        'word_ngram_range': <int>[1, 2],
        'vocab': const <String, int>{},
        'idf': const <double>[],
        'numeric_features': SmartisRouterModel.canonicalNumericFeatureNames,
        'weights': <List<double>>[
          List<double>.filled(11, 0.0),
          List<double>.filled(11, 0.0),
          List<double>.filled(11, 0.0),
          List<double>.filled(11, 0.0),
        ],
        'bias': <double>[10.0, -5.0, -5.0, -5.0],
        'temperature': 1.0,
        'parity_vectors': const <Map<String, Object?>>[],
      });
      final router = SmartisSupervisorRouter(model: adversarialModel);
      final cfg = SmartisSupervisorConfig(
        tier1LlmUrl: Uri.parse('http://127.0.0.1:18081'),
        tier2LlmUrl: Uri.parse('http://127.0.0.1:18082'),
      );

      final consumeDecision = router.route(
        input: 'Consume 2 cables',
        detMatched: true,
        detHighRisk: true,
        config: cfg,
      );
      expect(consumeDecision.targetTier, SmartisTier.tier2HeavyLocal);

      final permissionsDecision = router.route(
        input: 'зміни права користувача Іван',
        detMatched: true,
        config: cfg,
      );
      expect(permissionsDecision.targetTier, SmartisTier.tier2HeavyLocal);
      expect(permissionsDecision.policyOverrideReason, 'high_risk_keyword');

      // Even without keyword match, detHighRisk alone forces Tier 2!
      final detOnlyDecision = router.route(
        input: 'execute item op',
        detMatched: true,
        detHighRisk: true,
        config: cfg,
      );
      expect(detOnlyDecision.targetTier, SmartisTier.tier2HeavyLocal);
      expect(detOnlyDecision.policyOverrideReason, 'high_risk_det_intent');
    });

    test('[Fix 6] SmartisRouterModel.fromJson rejects malformed vocab/classes and loadOrFallback falls back cleanly', () async {
      Map<String, Object?> validBase() => <String, Object?>{
            'schema_version': 'smartis-supervisor-router/v1',
            'classes': <String>['tier_0', 'tier_1', 'tier_2', 'tier_3'],
            'char_ngram_range': <int>[3, 5],
            'word_ngram_range': <int>[1, 2],
            'vocab': <String, Object?>{'w:test': 0},
            'idf': <double>[1.0],
            'numeric_features': SmartisRouterModel.canonicalNumericFeatureNames,
            'weights': <List<double>>[
              List<double>.filled(12, 0.0),
              List<double>.filled(12, 0.0),
              List<double>.filled(12, 0.0),
              List<double>.filled(12, 0.0),
            ],
            'bias': <double>[0.0, 0.0, 0.0, 0.0],
            'temperature': 1.0,
          };

      // Out-of-bounds vocab index
      final badVocabOob = validBase()..['vocab'] = <String, Object?>{'w:test': 99};
      expect(() => SmartisRouterModel.fromJson(badVocabOob), throwsFormatException);

      // Non-integer vocab index
      final badVocabFloat = validBase()..['vocab'] = <String, Object?>{'w:test': 0.5};
      expect(() => SmartisRouterModel.fromJson(badVocabFloat), throwsFormatException);

      // Duplicate classes
      final dupClasses = validBase()
        ..['classes'] = <String>['tier_0', 'tier_0', 'tier_2', 'tier_3'];
      expect(() => SmartisRouterModel.fromJson(dupClasses), throwsFormatException);

      // Non-finite weight
      final nanWeight = validBase();
      (nanWeight['weights'] as List<List<double>>)[0][0] = double.nan;
      expect(() => SmartisRouterModel.fromJson(nanWeight), throwsFormatException);

      // Invalid temperature
      final badTemp = validBase()..['temperature'] = 0.0;
      expect(() => SmartisRouterModel.fromJson(badTemp), throwsFormatException);

      // loadOrFallback catches corrupt JSON file without crashing or leaking path
      final tmpDir = await Directory.systemTemp.createTemp('smartis_router_corrupt_');
      try {
        final badFile = File('${tmpDir.path}${Platform.pathSeparator}corrupt_secret_path.json');
        await badFile.writeAsString(jsonEncode(dupClasses));
        final warnings = <String>[];
        final loaded = SmartisRouterModel.loadOrFallback(
          badFile.path,
          onWarning: warnings.add,
        );
        expect(loaded.modelSource, 'embedded_fallback');
        expect(warnings, hasLength(1));
        expect(warnings.single, isNot(contains('corrupt_secret_path.json')));
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('[Fix 7] non-string explanation/language/answer treated as invalid_schema and escalates Tier 1 -> Tier 2', () async {
      final t1 = _LoopbackLlmServer((req, body) async {
        await _LoopbackLlmServer.writeCompletion(
          req.response,
          jsonEncode(<String, Object?>{
            'action': 'propose',
            'intent': 'receive_item',
            'confidence': 0.95,
            'requires_confirmation': true,
            'explanation': <String>['not', 'a', 'string'],
            'command': <String, Object?>{'item': 'Шурупи', 'node': 'Полиця 1', 'quantity': 3},
          }),
        );
      });
      final t2 = _LoopbackLlmServer((req, body) async {
        await _LoopbackLlmServer.writeCompletion(
          req.response,
          jsonEncode(<String, Object?>{
            'action': 'propose',
            'intent': 'receive_item',
            'confidence': 0.95,
            'requires_confirmation': true,
            'explanation': 'Valid Tier 2 explanation',
            'command': <String, Object?>{'item': 'Шурупи', 'node': 'Полиця 1', 'quantity': 3},
          }),
        );
      });
      await t1.start();
      await t2.start();

      final harness = await _SupervisorHarness.create(
        supervisorConfig: SmartisSupervisorConfig(
          tier1LlmUrl: t1.baseUri,
          tier2LlmUrl: t2.baseUri,
        ),
      );
      try {
        final creds = await harness.pairAdmin();
        final res = await _httpJson(
          method: 'POST',
          uri: harness.server.baseUri.resolve('/v1/smartis/interpret'),
          body: const <String, Object?>{'input': 'Підкинь три шурупи на першу полку'},
          bearerToken: creds.authToken,
          deviceId: creds.deviceId,
          sessionMacKeyHex: creds.sessionMacKeyHex,
        );
        expect(res.statusCode, HttpStatus.ok);
        final sup = res.json['supervisor'] as Map<String, Object?>;
        expect(sup['executedTier'], 'tier_2');
        expect(sup['escalatedFrom'], 'tier_1');
        expect(sup['escalationReason'], 'tier1_invalid_schema');
        expect(t1.callCount, 1);
        expect(t2.callCount, 1);
      } finally {
        await harness.dispose();
        await t1.close();
        await t2.close();
      }
    });
  });
}
