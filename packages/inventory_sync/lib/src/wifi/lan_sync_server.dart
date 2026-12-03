import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import '../causal_sync_engine.dart';
import '../security/pairing_and_e2ee.dart';
import '../sync_transport.dart';
import '../transports/wifi_lan_transport.dart';
import 'mdns_discovery.dart';

@immutable
final class _StoredMediaMeta {
  final String mediaId;
  final String contentType;
  final String sha256Full;
  final int totalBytes;

  const _StoredMediaMeta({
    required this.mediaId,
    required this.contentType,
    required this.sha256Full,
    required this.totalBytes,
  });
}

/// Real `dart:io` [HttpServer] + [WebSocketTransformer] LAN SyncV1 server:
/// - `POST /v1/pair/complete` (QR X25519 ECDH + HKDF-SHA256 pairing)
/// - `POST /v1/sync/handshake`
/// - `GET /v1/sync/pull` & `POST /v1/sync/pull`
/// - `POST /v1/sync/push`
/// - `POST /v1/sync/media` & `GET /v1/sync/media/:mediaId`
/// - `GET /v1/sync/stream` (authenticated live WebSocket commit notifications)
final class LanSyncServer {
  final CausalSyncEngine syncEngine;
  final PairedPeerRegistry peerRegistry;
  final PairingManager pairingManager;
  final E2eeSpaceKeyRing? e2eeKeyRing;
  final LanDiscoveryService? discoveryService;
  final String advertiseHost;
  final int maxBodyBytes;

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _reqSub;
  final Map<String, Set<WebSocket>> _wsByDevice = <String, Set<WebSocket>>{};
  final Map<String, _StoredMediaMeta> _mediaMeta = <String, _StoredMediaMeta>{};
  late final PeerRevocationListener _revocationListener;

  LanSyncServer({
    required this.syncEngine,
    required this.peerRegistry,
    required this.pairingManager,
    this.e2eeKeyRing,
    this.discoveryService,
    this.advertiseHost = '127.0.0.1',
    this.maxBodyBytes = 16 * 1024 * 1024,
  }) {
    _revocationListener = _onDeviceRevoked;
    peerRegistry.addRevocationListener(_revocationListener);
  }

  bool get isRunning => _server != null;

  int get port {
    final s = _server;
    if (s == null) {
      throw const DomainError('SERVER_NOT_RUNNING', 'LanSyncServer is not started');
    }
    return s.port;
  }

  String get host => advertiseHost;

  Uri get baseUri => Uri(scheme: 'http', host: advertiseHost, port: port);

  Uri get wsUri => Uri(scheme: 'ws', host: advertiseHost, port: port, path: '/v1/sync/stream');

  int get activeWebSocketCount =>
      _wsByDevice.values.fold<int>(0, (sum, set) => sum + set.length);

  LanPeerAdvertisement get advertisement => LanPeerAdvertisement(
        serviceName: pairingManager.localIdentity.displayName,
        deviceId: pairingManager.localIdentity.deviceId,
        host: advertiseHost,
        port: port,
        tlsFingerprintSha256: pairingManager.localIdentity.fingerprintSha256,
        useTls: false,
      );

  /// Starts binding the real HTTP + WebSocket server on [bindAddress]:[bindPort].
  /// Use `bindPort: 0` for an ephemeral OS-assigned port.
  Future<Uri> start({
    InternetAddress? bindAddress,
    int bindPort = 0,
  }) async {
    if (_server != null) return baseUri;
    final addr = bindAddress ?? InternetAddress.loopbackIPv4;
    final server = await HttpServer.bind(addr, bindPort);
    _server = server;
    _reqSub = server.listen(_handleRequest);
    if (discoveryService != null) {
      await discoveryService!.startAdvertising(advertisement);
    }
    return baseUri;
  }

  /// Generates a short-lived signed QR pairing offer pointing to this server.
  Future<QrPairingOffer> createPairingOffer({
    required String boundActorId,
    Duration ttl = const Duration(minutes: 3),
    List<String> capabilities = const <String>['sync-v1', 'hlc', 'hash-chain', 'media-chunk'],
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

  /// Revokes [deviceId] immediately and disconnects any live WebSocket streams.
  void revokeDevice(String deviceId) {
    peerRegistry.revokeDevice(deviceId, nowUtc: pairingManager.clock.nowUtc());
  }

  /// Broadcasts a live commit notification to all authenticated WebSocket peers.
  void notifyEventsCommitted({String? originDeviceId}) {
    final frame = jsonEncode(<String, Object?>{
      'type': 'events_committed',
      'serverDeviceId': syncEngine.deviceId,
      'serverRevision': syncEngine.engine.currentRevision,
      'headHash': syncEngine.engine.headHash,
      'serverHlc': syncEngine.engine.currentHlc.toJson(),
      if (originDeviceId != null) 'originDeviceId': originDeviceId,
    });
    for (final entry in _wsByDevice.entries.toList()) {
      for (final ws in entry.value.toList()) {
        if (ws.readyState == WebSocket.open) {
          try {
            ws.add(frame);
          } catch (_) {
            // Closed peer cleaned up by onDone/onError.
          }
        }
      }
    }
  }

  void _onDeviceRevoked(String deviceId) {
    final sockets = _wsByDevice.remove(deviceId);
    if (sockets == null) return;
    for (final ws in sockets.toList()) {
      unawaited(ws.close(4003, 'DEVICE_REVOKED').catchError((_) {}));
    }
  }

  Future<void> close() async {
    peerRegistry.removeRevocationListener(_revocationListener);
    if (discoveryService != null) {
      await discoveryService!.stopAdvertising();
    }
    for (final set in _wsByDevice.values.toList()) {
      for (final ws in set.toList()) {
        await ws.close(WebSocketStatus.goingAway, 'SERVER_SHUTDOWN').catchError((_) {});
      }
    }
    _wsByDevice.clear();
    await _reqSub?.cancel();
    _reqSub = null;
    final s = _server;
    _server = null;
    if (s != null) {
      await s.close(force: true);
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final path = req.uri.path;
    final method = req.method.toUpperCase();
    try {
      if (method == 'GET' && path == '/v1/health') {
        await _writeJson(req.response, HttpStatus.ok, <String, Object?>{
          'status': 'ok',
          'deviceId': syncEngine.deviceId,
          'protocolVersion': 'sync-v1',
          'serverRevision': syncEngine.engine.currentRevision,
        });
        return;
      }

      if (method == 'POST' && path == '/v1/pair/complete') {
        await _handlePairComplete(req);
        return;
      }

      if (method == 'POST' &&
          (path == '/v1/sync/handshake' ||
              path == '/lan/v1/sync/handshake' ||
              path == '/api/v1/sync/handshake')) {
        await _handleHandshake(req);
        return;
      }

      if ((method == 'GET' || method == 'POST') &&
          (path == '/v1/sync/pull' ||
              path == '/lan/v1/sync/pull' ||
              path == '/api/v1/sync/pull')) {
        await _handlePull(req);
        return;
      }

      if (method == 'POST' &&
          (path == '/v1/sync/push' ||
              path == '/lan/v1/sync/push' ||
              path == '/api/v1/sync/push')) {
        await _handlePush(req);
        return;
      }

      if (method == 'POST' &&
          (path == '/v1/sync/media' ||
              path == '/lan/v1/sync/media/chunk' ||
              path == '/api/v1/sync/media/chunk')) {
        await _handleMediaUpload(req);
        return;
      }

      if (method == 'GET' && path.startsWith('/v1/sync/media/')) {
        final rawId = path.substring('/v1/sync/media/'.length);
        final mediaId = Uri.decodeComponent(rawId);
        await _handleMediaDownload(req, mediaId);
        return;
      }

      if (method == 'GET' && path == '/v1/sync/stream') {
        await _handleWebSocketStream(req);
        return;
      }

      await _writeJson(req.response, HttpStatus.notFound, <String, Object?>{
        'code': 'NOT_FOUND',
        'message': 'Unknown SyncV1 route: $method $path',
      });
    } on DomainError catch (err) {
      await _writeJson(req.response, _statusForDomainError(err.code), <String, Object?>{
        'code': err.code,
        'message': err.message,
      });
    } catch (err) {
      await _writeJson(req.response, HttpStatus.internalServerError, <String, Object?>{
        'code': 'INTERNAL_SERVER_ERROR',
        'message': 'Unexpected LAN server error: $err',
      });
    }
  }

  Future<void> _handlePairComplete(HttpRequest req) async {
    final rawBody = await _readBodyString(req);
    final json = _decodeJsonMap(rawBody);
    final pairReq = QrPairingCompletionRequest.fromJson(json);
    final completion = await pairingManager.completeOffer(
      request: pairReq,
      serverRevision: syncEngine.engine.currentRevision,
      remoteHost: req.connectionInfo?.remoteAddress.address,
      remotePort: req.connectionInfo?.remotePort,
    );
    await _writeJson(req.response, HttpStatus.ok, completion.response.toJson());
  }

  Future<void> _handleHandshake(HttpRequest req) async {
    final rawBody = await _readBodyString(req);
    final json = _decodeJsonMap(rawBody);
    final hsReq = SyncV1JsonCodec.decodeHandshakeRequest(json);
    final token = _requireBearerToken(req);
    final headerDeviceId = req.headers.value('x-device-id')?.trim();
    if (headerDeviceId != null && headerDeviceId.isNotEmpty && headerDeviceId != hsReq.deviceId) {
      throw const DomainError('DEVICE_SPOOFING_REJECTED', 'x-device-id header does not match body deviceId');
    }
    if (!constantTimeEquals(token, hsReq.authToken)) {
      throw const DomainError('UNAUTHORIZED', 'Bearer token does not match handshake authToken');
    }
    _checkRevocationAndMac(
      req: req,
      deviceId: hsReq.deviceId,
      signedPayload: rawBody,
    );
    final resp = await syncEngine.handleHandshake(hsReq);
    await _writeJson(req.response, HttpStatus.ok, SyncV1JsonCodec.encodeHandshakeResponse(resp));
  }

  Future<void> _handlePull(HttpRequest req) async {
    final token = _requireBearerToken(req);
    final SyncPullRequest pullReq;
    final String signedPayload;

    if (req.method.toUpperCase() == 'GET') {
      final q = req.uri.queryParameters;
      final deviceId = (req.headers.value('x-device-id') ?? q['deviceId'] ?? '').trim();
      assertDomain(deviceId.isNotEmpty, 'UNAUTHORIZED', 'Missing x-device-id header for pull');
      final sinceRevision = int.tryParse(q['sinceRevision'] ?? '0');
      assertDomain(sinceRevision != null && sinceRevision >= 0, 'INVALID_PULL_REQUEST', 'Invalid sinceRevision');
      final limit = int.tryParse(q['limit'] ?? '200');
      assertDomain(limit != null && limit >= 1 && limit <= 1000, 'INVALID_PULL_REQUEST', 'Invalid limit');
      final actorId = q['actorId'];
      Hlc? sinceHlc;
      if (q['sinceHlc'] != null && q['sinceHlc']!.isNotEmpty) {
        sinceHlc = Hlc.parse(q['sinceHlc']!);
      }
      pullReq = SyncPullRequest(
        deviceId: deviceId,
        actorId: actorId,
        sinceRevision: sinceRevision!,
        sinceHlc: sinceHlc,
        limit: limit!,
      );
      signedPayload = _canonicalGetSignPayload(req.uri);
    } else {
      final rawBody = await _readBodyString(req);
      final json = _decodeJsonMap(rawBody);
      pullReq = SyncV1JsonCodec.decodePullRequest(json);
      final headerDeviceId = req.headers.value('x-device-id')?.trim();
      if (headerDeviceId != null && headerDeviceId.isNotEmpty && headerDeviceId != pullReq.deviceId) {
        throw const DomainError('DEVICE_SPOOFING_REJECTED', 'x-device-id header does not match pull deviceId');
      }
      signedPayload = rawBody;
    }

    _checkRevocationAndMac(
      req: req,
      deviceId: pullReq.deviceId,
      signedPayload: signedPayload,
    );
    final resp = await syncEngine.handlePull(pullReq, authToken: token);
    await _writeJson(req.response, HttpStatus.ok, SyncV1JsonCodec.encodePullResponse(resp));
  }

  Future<void> _handlePush(HttpRequest req) async {
    final token = _requireBearerToken(req);
    final rawBody = await _readBodyString(req);
    final json = _decodeJsonMap(rawBody);
    final pushReq = SyncV1JsonCodec.decodePushRequest(json);
    final headerDeviceId = req.headers.value('x-device-id')?.trim();
    if (headerDeviceId != null && headerDeviceId.isNotEmpty && headerDeviceId != pushReq.deviceId) {
      throw const DomainError('DEVICE_SPOOFING_REJECTED', 'x-device-id header does not match push deviceId');
    }
    _checkRevocationAndMac(
      req: req,
      deviceId: pushReq.deviceId,
      signedPayload: rawBody,
    );

    // Enforce active actor + sync:push permission at the HTTP boundary BEFORE
    // delegating so Viewer / suspended actors always receive HTTP 403.
    final session = await syncEngine.authProvider.authenticate(
      deviceId: pushReq.deviceId,
      authToken: token,
    );
    assertDomain(session != null, 'UNAUTHORIZED', 'Unauthenticated device: ${pushReq.deviceId}');
    final user = syncEngine.engine.state.users[session!.actorId];
    assertDomain(user != null, 'UNAUTHORIZED', 'Unknown user: ${session.actorId}');
    assertDomain(user!.status == UserStatus.active, 'USER_SUSPENDED', 'User ${session.actorId} is suspended');
    if (pushReq.actorId != null &&
        pushReq.actorId!.trim().isNotEmpty &&
        pushReq.actorId!.trim() != session.actorId) {
      throw DomainError(
        'ACTOR_MISMATCH',
        'Claimed actor "${pushReq.actorId}" does not match authenticated "${session.actorId}"',
      );
    }
    syncEngine.engine.authorize(
      RequestContext(actorId: session.actorId, deviceId: session.deviceId),
      Permissions.syncPush,
      allowBootstrap: false,
    );

    final revBefore = syncEngine.engine.currentRevision;
    final resp = await syncEngine.handlePush(pushReq, authToken: token);
    if (resp.serverRevision > revBefore) {
      notifyEventsCommitted(originDeviceId: session.deviceId);
    }
    await _writeJson(req.response, HttpStatus.ok, SyncV1JsonCodec.encodePushResponse(resp));
  }

  Future<void> _handleMediaUpload(HttpRequest req) async {
    final token = _requireBearerToken(req);
    final rawBody = await _readBodyString(req);
    final json = _decodeJsonMap(rawBody);
    final chunk = SyncV1JsonCodec.decodeMediaChunk(json);
    final headerDeviceId = req.headers.value('x-device-id')?.trim();
    if (headerDeviceId != null && headerDeviceId.isNotEmpty && headerDeviceId != chunk.originDeviceId) {
      throw const DomainError('DEVICE_SPOOFING_REJECTED', 'x-device-id header does not match chunk originDeviceId');
    }
    _checkRevocationAndMac(
      req: req,
      deviceId: chunk.originDeviceId,
      signedPayload: rawBody,
    );
    final ack = await syncEngine.handleMediaChunk(chunk, authToken: token);
    if (ack.completed) {
      _mediaMeta[chunk.mediaId] = _StoredMediaMeta(
        mediaId: chunk.mediaId,
        contentType: chunk.contentType,
        sha256Full: chunk.sha256Full,
        totalBytes: chunk.totalBytes,
      );
    }
    await _writeJson(req.response, HttpStatus.ok, ack.toJson());
  }

  Future<void> _handleMediaDownload(HttpRequest req, String mediaId) async {
    final token = _requireBearerToken(req);
    final deviceId = (req.headers.value('x-device-id') ?? '').trim();
    assertDomain(deviceId.isNotEmpty, 'UNAUTHORIZED', 'Missing x-device-id header');
    _checkRevocationAndMac(
      req: req,
      deviceId: deviceId,
      signedPayload: _canonicalGetSignPayload(req.uri),
    );
    final session = await syncEngine.authProvider.authenticate(
      deviceId: deviceId,
      authToken: token,
    );
    assertDomain(session != null, 'UNAUTHORIZED', 'Unauthenticated device: $deviceId');
    final user = syncEngine.engine.state.users[session!.actorId];
    assertDomain(user != null, 'UNAUTHORIZED', 'Unknown user: ${session.actorId}');
    assertDomain(user!.status == UserStatus.active, 'USER_SUSPENDED', 'User ${session.actorId} is suspended');
    syncEngine.engine.authorize(
      RequestContext(actorId: session.actorId, deviceId: session.deviceId),
      Permissions.syncRead,
      allowBootstrap: false,
    );

    final bytes = syncEngine.getCompletedMedia(mediaId);
    if (bytes == null) {
      await _writeJson(req.response, HttpStatus.notFound, <String, Object?>{
        'code': 'MEDIA_NOT_FOUND',
        'message': 'Media not found: $mediaId',
      });
      return;
    }

    final meta = _mediaMeta[mediaId];
    final sha256Hex = crypto.sha256.convert(bytes).toString();
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      meta?.contentType ?? 'application/octet-stream',
    );
    req.response.headers.set('x-media-id', mediaId);
    req.response.headers.set('x-media-sha256', sha256Hex);
    req.response.headers.contentLength = bytes.length;
    req.response.add(bytes);
    await req.response.close();
  }

  Future<void> _handleWebSocketStream(HttpRequest req) async {
    final token = _requireBearerToken(req);
    final deviceId = (req.headers.value('x-device-id') ?? '').trim();
    assertDomain(deviceId.isNotEmpty, 'UNAUTHORIZED', 'Missing x-device-id header');
    _checkRevocationAndMac(
      req: req,
      deviceId: deviceId,
      signedPayload: _canonicalGetSignPayload(req.uri),
    );
    final session = await syncEngine.authProvider.authenticate(
      deviceId: deviceId,
      authToken: token,
    );
    assertDomain(session != null, 'UNAUTHORIZED', 'Unauthenticated device: $deviceId');
    final user = syncEngine.engine.state.users[session!.actorId];
    assertDomain(user != null, 'UNAUTHORIZED', 'Unknown user: ${session.actorId}');
    assertDomain(user!.status == UserStatus.active, 'USER_SUSPENDED', 'User ${session.actorId} is suspended');
    syncEngine.engine.authorize(
      RequestContext(actorId: session.actorId, deviceId: session.deviceId),
      Permissions.syncRead,
      allowBootstrap: false,
    );

    if (!WebSocketTransformer.isUpgradeRequest(req)) {
      await _writeJson(req.response, HttpStatus.upgradeRequired, <String, Object?>{
        'code': 'WEBSOCKET_UPGRADE_REQUIRED',
        'message': 'Expected WebSocket upgrade request on /v1/sync/stream',
      });
      return;
    }

    final ws = await WebSocketTransformer.upgrade(req);
    final deviceSet = _wsByDevice.putIfAbsent(session.deviceId, () => <WebSocket>{});
    deviceSet.add(ws);

    ws.add(jsonEncode(<String, Object?>{
      'type': 'hello',
      'serverDeviceId': syncEngine.deviceId,
      'authenticatedDeviceId': session.deviceId,
      'authenticatedActorId': session.actorId,
      'serverRevision': syncEngine.engine.currentRevision,
      'headHash': syncEngine.engine.headHash,
    }));

    ws.listen(
      (Object? data) {
        if (peerRegistry.isRevoked(session.deviceId)) {
          unawaited(ws.close(4003, 'DEVICE_REVOKED').catchError((_) {}));
          return;
        }
        if (data is String) {
          try {
            final parsed = jsonDecode(data);
            if (parsed is Map<Object?, Object?> && parsed['type'] == 'ping') {
              ws.add(jsonEncode(<String, Object?>{
                'type': 'pong',
                'serverRevision': syncEngine.engine.currentRevision,
              }));
            }
          } catch (_) {
            // Ignore malformed client keepalive frames.
          }
        }
      },
      onDone: () {
        deviceSet.remove(ws);
        if (deviceSet.isEmpty) {
          _wsByDevice.remove(session.deviceId);
        }
      },
      onError: (_) {
        deviceSet.remove(ws);
        if (deviceSet.isEmpty) {
          _wsByDevice.remove(session.deviceId);
        }
      },
      cancelOnError: true,
    );
  }

  String _requireBearerToken(HttpRequest req) {
    final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (!auth.startsWith('Bearer ')) {
      throw const DomainError('MISSING_AUTH_TOKEN', 'Missing Authorization: Bearer <token> header');
    }
    final token = auth.substring('Bearer '.length).trim();
    assertDomain(token.isNotEmpty, 'MISSING_AUTH_TOKEN', 'Empty Bearer token');
    return token;
  }

  void _checkRevocationAndMac({
    required HttpRequest req,
    required String deviceId,
    required String signedPayload,
  }) {
    if (peerRegistry.isRevoked(deviceId)) {
      throw DomainError('DEVICE_REVOKED', 'Device $deviceId has been revoked');
    }
    final providedMac = req.headers.value('x-lan-session-mac')?.trim();
    final macOk = peerRegistry.verifyRequestMac(
      deviceId: deviceId,
      signedPayload: signedPayload,
      providedMacHex: providedMac,
    );
    if (!macOk) {
      throw const DomainError('INVALID_SESSION_MAC', 'Missing or invalid x-lan-session-mac header');
    }
  }

  static String _canonicalGetSignPayload(Uri uri) =>
      'GET:${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';

  Future<String> _readBodyString(HttpRequest req) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in req) {
      total += chunk.length;
      if (total > maxBodyBytes) {
        throw DomainError(
          'PAYLOAD_TOO_LARGE',
          'Request body exceeds maxBodyBytes ($maxBodyBytes)',
        );
      }
      builder.add(chunk);
    }
    return utf8.decode(builder.takeBytes());
  }

  Map<String, Object?> _decodeJsonMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) {
        throw const DomainError('INVALID_JSON_OBJECT', 'Request body must be a JSON object');
      }
      return decoded.map((k, v) => MapEntry(k.toString(), v));
    } on DomainError {
      rethrow;
    } catch (_) {
      throw const DomainError('INVALID_JSON', 'Malformed JSON request body');
    }
  }

  Future<void> _writeJson(HttpResponse res, int statusCode, Map<String, Object?> body) async {
    final encoded = utf8.encode(CanonicalJson.encode(body));
    res.statusCode = statusCode;
    res.headers.contentType = ContentType.json;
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
        return HttpStatus.forbidden;
      case 'PAIRING_NONCE_REPLAYED':
        return HttpStatus.conflict;
      case 'PAYLOAD_TOO_LARGE':
        return HttpStatus.requestEntityTooLarge;
      case 'MEDIA_CHUNK_HASH_MISMATCH':
      case 'MEDIA_FULL_HASH_MISMATCH':
        return HttpStatus.unprocessableEntity;
      default:
        return HttpStatus.badRequest;
    }
  }
}
