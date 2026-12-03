import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:inventory_core/inventory_core.dart' hide DeviceIdentity;
import 'package:inventory_sync/inventory_sync.dart';

import 'smartis_host_service.dart';

/// Unified pure-Dart `dart:io` [HttpServer] hosting:
/// - ALL SyncV1 endpoints (`POST /v1/pair/complete`, `/v1/sync/handshake`,
///   `/v1/sync/pull`, `/v1/sync/push`, `/v1/sync/media`, `/v1/sync/stream` WS)
///   by delegating to an internal loopback [LanSyncServer]
/// - Authenticated SMARTIS CP1 & Advisory endpoints:
///   - `GET /health`
///   - `GET /v1/host/status`
///   - `POST /v1/smartis/interpret`
///   - `GET /v1/smartis/proposals`
///   - `POST /v1/smartis/proposals/:id/confirm`
///   - `POST /v1/smartis/proposals/:id/reject`
///   - `POST /v1/smartis/advise`
///   - `GET /v1/smartis/signals`
///   - `POST /v1/smartis/signals/:id/dismiss`
///   - `POST /v1/smartis/signals/:id/resolve`
final class SmartisHostServer {
  static const int defaultPort = 4787;
  static const String protocolVersion = 'smartis-cp1/sync-v1';

  final CausalSyncEngine syncEngine;
  final PairedPeerRegistry peerRegistry;
  final PairingManager pairingManager;
  final SmartisHostService smartisService;
  final E2eeSpaceKeyRing? e2eeKeyRing;
  final LanDiscoveryService? discoveryService;
  final String hostName;
  final String advertiseHost;
  final int maxBodyBytes;
  final int maxSmartisBodyBytes;

  late final LanSyncServer _lanSyncServer;
  HttpServer? _server;
  StreamSubscription<HttpRequest>? _reqSub;
  final Set<WebSocket> _proxiedSockets = <WebSocket>{};

  SmartisHostServer({
    required this.syncEngine,
    required this.peerRegistry,
    required this.pairingManager,
    required this.smartisService,
    this.e2eeKeyRing,
    this.discoveryService,
    this.hostName = 'InventoryOS SMARTIS Host',
    this.advertiseHost = '127.0.0.1',
    this.maxBodyBytes = 16 * 1024 * 1024,
    this.maxSmartisBodyBytes = 64 * 1024,
  }) {
    _lanSyncServer = LanSyncServer(
      syncEngine: syncEngine,
      peerRegistry: peerRegistry,
      pairingManager: pairingManager,
      e2eeKeyRing: e2eeKeyRing,
      discoveryService: null,
      advertiseHost: '127.0.0.1',
      maxBodyBytes: maxBodyBytes,
    );
  }

  bool get isRunning => _server != null;

  int get port {
    final s = _server;
    if (s == null) {
      throw const DomainError(
        'SERVER_NOT_RUNNING',
        'SmartisHostServer is not started',
      );
    }
    return s.port;
  }

  Uri get baseUri => Uri(scheme: 'http', host: advertiseHost, port: port);

  Uri get wsUri =>
      Uri(scheme: 'ws', host: advertiseHost, port: port, path: '/v1/sync/stream');

  LanPeerAdvertisement get advertisement => LanPeerAdvertisement(
        serviceName: hostName,
        deviceId: pairingManager.localIdentity.deviceId,
        host: advertiseHost,
        port: port,
        tlsFingerprintSha256: pairingManager.localIdentity.fingerprintSha256,
        useTls: false,
      );

  /// Starts the unified HTTP + WebSocket server.
  /// Defaults to `InternetAddress.anyIPv4` on port `4787` for LAN access;
  /// pass `bindAddress: InternetAddress.loopbackIPv4, bindPort: 0` for tests.
  Future<Uri> start({
    InternetAddress? bindAddress,
    int bindPort = defaultPort,
  }) async {
    if (_server != null) return baseUri;

    await _lanSyncServer.start(
      bindAddress: InternetAddress.loopbackIPv4,
      bindPort: 0,
    );
    try {
      final addr = bindAddress ?? InternetAddress.anyIPv4;
      final server = await HttpServer.bind(addr, bindPort);
      _server = server;
      _reqSub = server.listen(_handleRequest);
      if (discoveryService != null) {
        await discoveryService!.startAdvertising(advertisement);
      }
      return baseUri;
    } catch (_) {
      await _lanSyncServer.close();
      rethrow;
    }
  }

  /// Generates a short-lived signed QR pairing offer pointing at this unified host.
  Future<QrPairingOffer> createPairingOffer({
    required String boundActorId,
    Duration ttl = const Duration(minutes: 3),
    List<String> capabilities = const <String>[
      'sync-v1',
      'hlc',
      'hash-chain',
      'media-chunk',
      'smartis-cp1',
    ],
  }) {
    return pairingManager.createOffer(
      host: advertiseHost,
      port: port,
      boundActorId: boundActorId,
      ttl: ttl,
      useTls: false,
      capabilities: capabilities,
    );
  }

  /// Broadcasts a live commit notification to all connected SyncV1 WebSocket clients.
  void notifyEventsCommitted({String? originDeviceId}) {
    _lanSyncServer.notifyEventsCommitted(originDeviceId: originDeviceId);
  }

  /// Revokes [deviceId] immediately across both SyncV1 and SMARTIS routes.
  void revokeDevice(String deviceId) {
    _lanSyncServer.revokeDevice(deviceId);
  }

  Future<void> close() async {
    if (discoveryService != null) {
      await discoveryService!.stopAdvertising();
    }
    for (final ws in _proxiedSockets.toList()) {
      await ws.close(WebSocketStatus.goingAway, 'SERVER_SHUTDOWN').catchError((_) {});
    }
    _proxiedSockets.clear();
    await _reqSub?.cancel();
    _reqSub = null;
    final s = _server;
    _server = null;
    if (s != null) {
      await s.close(force: true);
    }
    await _lanSyncServer.close();
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final path = req.uri.path;
    final method = req.method.toUpperCase();
    try {
      // Minimal safe unauthenticated health probe
      if (method == 'GET' && path == '/health') {
        await _writeJson(req.response, HttpStatus.ok, <String, Object?>{
          'ok': true,
          'service': 'smartis-local-host',
          'protocolVersion': protocolVersion,
        });
        return;
      }

      // Authenticated Host Status
      if (method == 'GET' && path == '/v1/host/status') {
        await _handleHostStatus(req);
        return;
      }

      // Authenticated SMARTIS CP1 + Advisory Routes
      if (method == 'POST' && path == '/v1/smartis/interpret') {
        await _handleSmartisInterpret(req);
        return;
      }

      if (method == 'GET' && path == '/v1/smartis/proposals') {
        await _handleListProposals(req);
        return;
      }

      if (method == 'POST' && path == '/v1/smartis/advise') {
        await _handleAdvise(req);
        return;
      }

      if (method == 'GET' && path == '/v1/smartis/signals') {
        await _handleListSignals(req);
        return;
      }

      final segments =
          path.split('/').where((s) => s.isNotEmpty).toList(growable: false);
      if (method == 'POST' &&
          segments.length == 5 &&
          segments[0] == 'v1' &&
          segments[1] == 'smartis' &&
          segments[2] == 'proposals') {
        final proposalId = _decodePathId(segments[3], 'proposalId');
        final action = segments[4];
        if (action == 'confirm') {
          await _handleConfirmProposal(req, proposalId);
          return;
        }
        if (action == 'reject') {
          await _handleRejectProposal(req, proposalId);
          return;
        }
      }

      if (method == 'POST' &&
          segments.length == 5 &&
          segments[0] == 'v1' &&
          segments[1] == 'smartis' &&
          segments[2] == 'signals') {
        final signalId = _decodePathId(segments[3], 'signalId');
        final action = segments[4];
        if (action == 'dismiss') {
          await _handleDismissSignal(req, signalId);
          return;
        }
        if (action == 'resolve') {
          await _handleResolveSignal(req, signalId);
          return;
        }
      }

      // SyncV1 WebSocket stream proxy
      if (method == 'GET' && path == '/v1/sync/stream') {
        await _proxyWebSocket(req);
        return;
      }

      // SyncV1 HTTP routes proxied to internal LanSyncServer
      if (_isSyncV1Route(path)) {
        await _proxyToLanSyncServer(req);
        return;
      }

      await _writeJson(req.response, HttpStatus.notFound, <String, Object?>{
        'code': 'NOT_FOUND',
        'message': 'Unknown route: $method $path',
      });
    } on DomainError catch (err) {
      await _writeJson(req.response, _statusForDomainError(err.code), <String, Object?>{
        'code': err.code,
        'message': err.message,
      });
    } catch (_) {
      await _writeJson(
        req.response,
        HttpStatus.internalServerError,
        const <String, Object?>{
          'code': 'INTERNAL_SERVER_ERROR',
          'message': 'Internal server error',
        },
      );
    }
  }

  Future<void> _handleHostStatus(HttpRequest req) async {
    final session = await _authenticateSmartisRequest(
      req,
      signedPayload: _canonicalGetSignPayload(req.uri),
    );
    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    // Ensure caller is an active, non-suspended user with at least inventory:read.
    smartisService.engine.authorize(ctx, Permissions.inventoryRead, allowBootstrap: false);

    final pendingProposals = await smartisService.countPendingProposals();
    final supervisorStatus = smartisService.supervisorStatusJson;
    await _writeJson(req.response, HttpStatus.ok, <String, Object?>{
      'hostName': hostName,
      'deviceId': pairingManager.localIdentity.deviceId,
      'llmMode': smartisService.llmMode,
      'modelName': smartisService.modelName,
      'llmConfigured': smartisService.isLlmConfigured,
      if (supervisorStatus != null) 'supervisor': supervisorStatus,
      'pairedDevicesCount': peerRegistry.listActivePeers().length,
      'pendingSignalsCount': smartisService.countActiveSignals(),
      'pendingProposalsCount': pendingProposals,
      'serverRevision': smartisService.engine.currentRevision,
      'protocolVersion': protocolVersion,
    });
  }

  Future<void> _handleSmartisInterpret(HttpRequest req) async {
    final rawBody = await _readBodyString(req, limitBytes: maxSmartisBodyBytes);
    final session = await _authenticateSmartisRequest(req, signedPayload: rawBody);
    final json = _decodeJsonMap(rawBody);
    _rejectActorSpoofing(json, session);

    final input = json['input'];
    assertDomain(
      input is String && input.trim().isNotEmpty,
      'INVALID_INPUT',
      'Field "input" must be a non-empty string',
    );
    final languageHint = json['language'] is String ? json['language'] as String : null;
    Duration? ttl;
    if (json['ttlSeconds'] != null) {
      final rawTtl = json['ttlSeconds'];
      assertDomain(
        rawTtl is int && rawTtl > 0,
        'INVALID_PROPOSAL_TTL',
        'Field "ttlSeconds" must be a positive integer',
      );
      ttl = Duration(seconds: rawTtl as int);
    }
    final rawRequireDistinct = json['requireDistinctApprover'];
    if (rawRequireDistinct != null) {
      assertDomain(
        rawRequireDistinct is bool,
        'INVALID_INPUT',
        'Field "requireDistinctApprover" must be a boolean',
      );
    }
    final requireDistinctApprover = rawRequireDistinct == true;

    final rawPrivateOnly = json['privateOnly'];
    if (rawPrivateOnly != null) {
      assertDomain(
        rawPrivateOnly is bool,
        'INVALID_INPUT',
        'Field "privateOnly" must be a boolean',
      );
    }
    final privateOnly = rawPrivateOnly == true;

    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    final outcome = await smartisService.interpret(
      ctx: ctx,
      input: input as String,
      languageHint: languageHint,
      ttl: ttl,
      requireDistinctApprover: requireDistinctApprover,
      privateOnly: privateOnly,
    );
    await _writeJson(req.response, HttpStatus.ok, outcome.toJson());
  }

  Future<void> _handleListProposals(HttpRequest req) async {
    final session = await _authenticateSmartisRequest(
      req,
      signedPayload: _canonicalGetSignPayload(req.uri),
    );
    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    final statusFilter = req.uri.queryParameters['status'];
    final proposals = await smartisService.listProposals(
      ctx: ctx,
      statusFilter: statusFilter,
    );
    await _writeJson(req.response, HttpStatus.ok, <String, Object?>{
      'proposals': proposals,
      'count': proposals.length,
    });
  }

  Future<void> _handleConfirmProposal(HttpRequest req, String proposalId) async {
    final rawBody = await _readBodyString(req, limitBytes: maxSmartisBodyBytes);
    final session = await _authenticateSmartisRequest(req, signedPayload: rawBody);
    if (rawBody.trim().isNotEmpty) {
      final json = _decodeJsonMap(rawBody);
      _rejectActorSpoofing(json, session);
    }

    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    final outcome = await smartisService.confirmProposal(
      ctx: ctx,
      proposalId: proposalId,
    );
    notifyEventsCommitted(originDeviceId: session.deviceId);
    await _writeJson(req.response, HttpStatus.ok, outcome.toJson());
  }

  Future<void> _handleRejectProposal(HttpRequest req, String proposalId) async {
    final rawBody = await _readBodyString(req, limitBytes: maxSmartisBodyBytes);
    final session = await _authenticateSmartisRequest(req, signedPayload: rawBody);
    String reason = 'Rejected by operator';
    if (rawBody.trim().isNotEmpty) {
      final json = _decodeJsonMap(rawBody);
      _rejectActorSpoofing(json, session);
      if (json['reason'] != null) {
        assertDomain(
          json['reason'] is String && (json['reason'] as String).trim().isNotEmpty,
          'INVALID_REASON',
          'Field "reason" must be a non-empty string',
        );
        reason = (json['reason'] as String).trim();
      }
    }

    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    final rejected = await smartisService.rejectProposal(
      ctx: ctx,
      proposalId: proposalId,
      reason: reason,
    );
    notifyEventsCommitted(originDeviceId: session.deviceId);
    await _writeJson(req.response, HttpStatus.ok, <String, Object?>{
      'proposal': rejected.toJson(),
    });
  }

  Future<void> _handleAdvise(HttpRequest req) async {
    final rawBody = await _readBodyString(req, limitBytes: maxSmartisBodyBytes);
    final session = await _authenticateSmartisRequest(req, signedPayload: rawBody);
    if (rawBody.trim().isNotEmpty) {
      final json = _decodeJsonMap(rawBody);
      _rejectActorSpoofing(json, session);
    }

    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    final outcome = await smartisService.runAdvisorAndSignals(ctx: ctx);
    if (outcome.created.isNotEmpty) {
      notifyEventsCommitted(originDeviceId: session.deviceId);
    }
    await _writeJson(req.response, HttpStatus.ok, outcome.toJson());
  }

  Future<void> _handleListSignals(HttpRequest req) async {
    final session = await _authenticateSmartisRequest(
      req,
      signedPayload: _canonicalGetSignPayload(req.uri),
    );
    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    final statusFilter = req.uri.queryParameters['status'];
    final signals = smartisService.listSignals(
      ctx: ctx,
      statusFilter: statusFilter,
    );
    await _writeJson(req.response, HttpStatus.ok, <String, Object?>{
      'signals': signals,
      'count': signals.length,
    });
  }

  Future<void> _handleDismissSignal(HttpRequest req, String signalId) async {
    final rawBody = await _readBodyString(req, limitBytes: maxSmartisBodyBytes);
    final session = await _authenticateSmartisRequest(req, signedPayload: rawBody);
    String reason = 'Dismissed by operator';
    if (rawBody.trim().isNotEmpty) {
      final json = _decodeJsonMap(rawBody);
      _rejectActorSpoofing(json, session);
      if (json['reason'] != null) {
        assertDomain(
          json['reason'] is String && (json['reason'] as String).trim().isNotEmpty,
          'INVALID_REASON',
          'Field "reason" must be a non-empty string',
        );
        reason = (json['reason'] as String).trim();
      }
    }

    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    final updated = await smartisService.dismissSignal(
      ctx: ctx,
      signalId: signalId,
      reason: reason,
    );
    notifyEventsCommitted(originDeviceId: session.deviceId);
    await _writeJson(req.response, HttpStatus.ok, <String, Object?>{
      'signal': updated,
    });
  }

  Future<void> _handleResolveSignal(HttpRequest req, String signalId) async {
    final rawBody = await _readBodyString(req, limitBytes: maxSmartisBodyBytes);
    final session = await _authenticateSmartisRequest(req, signedPayload: rawBody);
    String resolution = 'Resolved by operator';
    if (rawBody.trim().isNotEmpty) {
      final json = _decodeJsonMap(rawBody);
      _rejectActorSpoofing(json, session);
      if (json['resolution'] != null) {
        assertDomain(
          json['resolution'] is String &&
              (json['resolution'] as String).trim().isNotEmpty,
          'INVALID_RESOLUTION',
          'Field "resolution" must be a non-empty string',
        );
        resolution = (json['resolution'] as String).trim();
      }
    }

    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    final updated = await smartisService.resolveSignal(
      ctx: ctx,
      signalId: signalId,
      resolution: resolution,
    );
    notifyEventsCommitted(originDeviceId: session.deviceId);
    await _writeJson(req.response, HttpStatus.ok, <String, Object?>{
      'signal': updated,
    });
  }

  /// Authenticates SMARTIS routes using `Authorization: Bearer <token>` bound to
  /// [PairedPeerRegistry] (with constant-time SHA-256 comparison, immediate
  /// revocation enforcement, optional `x-device-id` cross-check, and optional
  /// `x-lan-session-mac` HMAC-SHA256 verification when supplied).
  Future<AuthenticatedDeviceSession> _authenticateSmartisRequest(
    HttpRequest req, {
    required String signedPayload,
  }) async {
    final authHeader = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (!authHeader.startsWith('Bearer ')) {
      throw const DomainError(
        'MISSING_AUTH_TOKEN',
        'Missing Authorization: Bearer <token> header',
      );
    }
    final token = authHeader.substring('Bearer '.length).trim();
    assertDomain(token.isNotEmpty, 'MISSING_AUTH_TOKEN', 'Empty Bearer token');

    final headerDeviceId = req.headers.value('x-device-id')?.trim();
    final providedMac = req.headers.value('x-lan-session-mac')?.trim();

    if (headerDeviceId != null && headerDeviceId.isNotEmpty) {
      if (peerRegistry.isRevoked(headerDeviceId)) {
        throw DomainError(
          'DEVICE_REVOKED',
          'Device $headerDeviceId has been revoked',
        );
      }
      final session = await peerRegistry.authenticate(
        deviceId: headerDeviceId,
        authToken: token,
      );
      if (session == null) {
        throw const DomainError('UNAUTHORIZED', 'Invalid Bearer token or deviceId');
      }
      if (providedMac != null && providedMac.isNotEmpty) {
        final macOk = peerRegistry.verifyRequestMac(
          deviceId: session.deviceId,
          signedPayload: signedPayload,
          providedMacHex: providedMac,
        );
        if (!macOk) {
          throw const DomainError(
            'INVALID_SESSION_MAC',
            'Invalid x-lan-session-mac header',
          );
        }
      }
      return session;
    }

    // Resolve paired peer by constant-time SHA-256 match against Bearer token.
    final tokenSha256 = crypto.sha256.convert(utf8.encode(token)).toString();
    PairedPeerRecord? matched;
    for (final peer in peerRegistry.listPeers(includeRevoked: true)) {
      if (constantTimeEquals(peer.sessionTokenSha256, tokenSha256)) {
        matched = peer;
      }
    }
    if (matched == null) {
      throw const DomainError('UNAUTHORIZED', 'Invalid Bearer token');
    }
    if (matched.revoked || peerRegistry.isRevoked(matched.deviceId)) {
      throw DomainError(
        'DEVICE_REVOKED',
        'Device ${matched.deviceId} has been revoked',
      );
    }
    if (providedMac != null && providedMac.isNotEmpty) {
      final macOk = peerRegistry.verifyRequestMac(
        deviceId: matched.deviceId,
        signedPayload: signedPayload,
        providedMacHex: providedMac,
      );
      if (!macOk) {
        throw const DomainError(
          'INVALID_SESSION_MAC',
          'Invalid x-lan-session-mac header',
        );
      }
    }
    return AuthenticatedDeviceSession(
      deviceId: matched.deviceId,
      actorId: matched.actorId,
      capabilities: matched.capabilities,
    );
  }

  void _rejectActorSpoofing(
    Map<String, Object?> body,
    AuthenticatedDeviceSession session,
  ) {
    final claimedActor = body['actorId'];
    if (claimedActor != null) {
      if (claimedActor is! String || claimedActor.trim() != session.actorId) {
        throw const DomainError(
          'ACTOR_MISMATCH',
          'Request actorId does not match authenticated device session actor',
        );
      }
    }
  }

  bool _isSyncV1Route(String path) =>
      path == '/v1/health' ||
      path == '/v1/pair/complete' ||
      path.startsWith('/v1/sync/') ||
      path.startsWith('/lan/v1/sync/') ||
      path.startsWith('/api/v1/sync/');

  Future<void> _proxyToLanSyncServer(HttpRequest req) async {
    final bodyBytes = await _readBodyBytes(req, limitBytes: maxBodyBytes);
    final client = HttpClient();
    try {
      final targetUri = Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: _lanSyncServer.port,
        path: req.uri.path,
        query: req.uri.hasQuery ? req.uri.query : null,
      );
      final outReq = await client.openUrl(req.method, targetUri);
      _copyForwardHeaders(req.headers, outReq.headers);
      if (bodyBytes.isNotEmpty) {
        outReq.headers.contentLength = bodyBytes.length;
        outReq.add(bodyBytes);
      }
      final upstream = await outReq.close();
      final resBytes = await _readResponseBytes(upstream);
      req.response.statusCode = upstream.statusCode;
      if (upstream.headers.contentType != null) {
        req.response.headers.contentType = upstream.headers.contentType;
      }
      req.response.headers.set('x-content-type-options', 'nosniff');
      req.response.headers.set('cache-control', 'no-store');
      req.response.headers.contentLength = resBytes.length;
      req.response.add(resBytes);
      await req.response.close();
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _proxyWebSocket(HttpRequest req) async {
    final wsHeaders = <String, Object>{};
    for (final name in const <String>[
      HttpHeaders.authorizationHeader,
      'x-device-id',
      'x-lan-session-mac',
    ]) {
      final val = req.headers.value(name);
      if (val != null) wsHeaders[name] = val;
    }

    final upstreamUrl =
        'ws://127.0.0.1:${_lanSyncServer.port}${req.uri.path}${req.uri.hasQuery ? '?${req.uri.query}' : ''}';
    late final WebSocket upstreamWs;
    try {
      upstreamWs = await WebSocket.connect(upstreamUrl, headers: wsHeaders);
    } on WebSocketException {
      // Replay via plain HTTP to forward the exact 401/403 JSON response from LanSyncServer.
      await _proxyToLanSyncServer(req);
      return;
    }

    final clientWs = await WebSocketTransformer.upgrade(req);
    _proxiedSockets.add(clientWs);
    _proxiedSockets.add(upstreamWs);

    void cleanup() {
      _proxiedSockets.remove(clientWs);
      _proxiedSockets.remove(upstreamWs);
    }

    upstreamWs.listen(
      (data) {
        if (clientWs.readyState == WebSocket.open) {
          clientWs.add(data);
        }
      },
      onDone: () {
        cleanup();
        unawaited(
          clientWs
              .close(upstreamWs.closeCode, upstreamWs.closeReason)
              .catchError((_) {}),
        );
      },
      onError: (_) {
        cleanup();
        unawaited(clientWs.close().catchError((_) {}));
      },
    );

    clientWs.listen(
      (data) {
        if (upstreamWs.readyState == WebSocket.open) {
          upstreamWs.add(data);
        }
      },
      onDone: () {
        cleanup();
        unawaited(
          upstreamWs
              .close(clientWs.closeCode, clientWs.closeReason)
              .catchError((_) {}),
        );
      },
      onError: (_) {
        cleanup();
        unawaited(upstreamWs.close().catchError((_) {}));
      },
    );
  }

  static void _copyForwardHeaders(HttpHeaders src, HttpHeaders dst) {
    for (final name in const <String>[
      HttpHeaders.authorizationHeader,
      HttpHeaders.contentTypeHeader,
      HttpHeaders.acceptHeader,
      'x-device-id',
      'x-lan-session-mac',
    ]) {
      final val = src.value(name);
      if (val != null) {
        dst.set(name, val);
      }
    }
  }

  static String _canonicalGetSignPayload(Uri uri) =>
      'GET:${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';

  static String _decodePathId(String rawSegment, String fieldName) {
    final decoded = Uri.decodeComponent(rawSegment).trim();
    assertDomain(
      decoded.isNotEmpty &&
          !decoded.contains('/') &&
          !decoded.contains('\\') &&
          !decoded.contains('..') &&
          decoded.codeUnits.every((c) => c >= 32),
      'INVALID_ID',
      'Invalid $fieldName path parameter',
    );
    return decoded;
  }

  Future<Uint8List> _readBodyBytes(
    HttpRequest req, {
    required int limitBytes,
  }) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in req) {
      total += chunk.length;
      if (total > limitBytes) {
        throw DomainError(
          'PAYLOAD_TOO_LARGE',
          'Request body exceeds limit ($limitBytes bytes)',
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<String> _readBodyString(
    HttpRequest req, {
    required int limitBytes,
  }) async {
    final bytes = await _readBodyBytes(req, limitBytes: limitBytes);
    try {
      return utf8.decode(bytes);
    } catch (_) {
      throw const DomainError('INVALID_UTF8', 'Request body must be valid UTF-8');
    }
  }

  Future<Uint8List> _readResponseBytes(HttpClientResponse res) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Map<String, Object?> _decodeJsonMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) {
        throw const DomainError(
          'INVALID_JSON_OBJECT',
          'Request body must be a JSON object',
        );
      }
      return decoded.map((k, v) => MapEntry(k.toString(), v));
    } on DomainError {
      rethrow;
    } catch (_) {
      throw const DomainError('INVALID_JSON', 'Malformed JSON request body');
    }
  }

  Future<void> _writeJson(
    HttpResponse res,
    int statusCode,
    Map<String, Object?> body,
  ) async {
    final encoded = utf8.encode(CanonicalJson.encode(body));
    res.statusCode = statusCode;
    res.headers.contentType = ContentType.json;
    res.headers.set('x-content-type-options', 'nosniff');
    res.headers.set('cache-control', 'no-store');
    res.headers.contentLength = encoded.length;
    res.add(encoded);
    await res.close();
  }

  static int _statusForDomainError(String code) {
    switch (code) {
      case 'UNAUTHORIZED':
      case 'MISSING_AUTH_TOKEN':
      case 'INVALID_SESSION_MAC':
      case 'INVALID_PAIRING_SIGNATURE':
      case 'PAIRING_QR_EXPIRED':
      case 'PAIRING_NONCE_UNKNOWN':
        return HttpStatus.unauthorized;
      case 'DEVICE_REVOKED':
      case 'FORBIDDEN':
      case 'PERMISSION_DENIED':
      case 'USER_SUSPENDED':
      case 'ACTOR_MISMATCH':
      case 'ACTOR_REQUIRED':
      case 'DEVICE_SPOOFING_REJECTED':
      case 'DISTINCT_APPROVER_REQUIRED':
        return HttpStatus.forbidden;
      case 'PROPOSAL_NOT_FOUND':
      case 'SIGNAL_NOT_FOUND':
      case 'ITEM_NOT_FOUND':
      case 'NODE_NOT_FOUND':
      case 'ITEM_TYPE_NOT_FOUND':
        return HttpStatus.notFound;
      case 'INVALID_PROPOSAL_TRANSITION':
      case 'PROPOSAL_NOT_ACCEPTED':
      case 'PROPOSAL_NOT_APPROVED':
      case 'SIGNAL_NOT_ACTIVE':
      case 'PAIRING_NONCE_REPLAYED':
        return HttpStatus.conflict;
      case 'PROPOSAL_EXPIRED':
        return HttpStatus.gone;
      case 'PAYLOAD_TOO_LARGE':
        return HttpStatus.requestEntityTooLarge;
      case 'PROPOSAL_TAMPER_DETECTED':
      case 'SMARTIS_DRAFT_NOT_EXECUTABLE':
      case 'SMARTIS_DRAFT_MALFORMED':
      case 'INSUFFICIENT_AVAILABLE_QUANTITY':
      case 'ITEM_NOT_PLACED':
      case 'ITEM_ALREADY_PLACED':
        return HttpStatus.unprocessableEntity;
      default:
        return HttpStatus.badRequest;
    }
  }
}
