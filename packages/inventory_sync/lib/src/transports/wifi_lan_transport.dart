import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:inventory_core/inventory_core.dart' hide DeviceIdentity;
import 'package:meta/meta.dart';

import '../security/pairing_and_e2ee.dart';
import '../sync_transport.dart';

/// mDNS / Bonjour advertisement record for `_inventoryos._tcp` LAN peer discovery.
@immutable
final class LanPeerAdvertisement {
  final String serviceName;
  final String deviceId;
  final String host;
  final int port;
  final String protocolVersion;
  final String tlsFingerprintSha256;
  final bool useTls;

  const LanPeerAdvertisement({
    required this.serviceName,
    required this.deviceId,
    required this.host,
    required this.port,
    this.protocolVersion = 'sync-v1',
    required this.tlsFingerprintSha256,
    this.useTls = true,
  });

  Uri get baseUri => Uri(
        scheme: useTls ? 'https' : 'http',
        host: host,
        port: port,
      );

  Uri get wsBaseUri => Uri(
        scheme: useTls ? 'wss' : 'ws',
        host: host,
        port: port,
      );
}

/// Legacy QR-pairing payload retained for backward compatibility with Milestone 1 tests.
/// For Phase 2 signed Ed25519 + X25519 ECDH + HKDF-SHA256 pairing, use [QrPairingOffer].
@immutable
final class QrPairingPayload {
  final String deviceId;
  final String host;
  final int port;
  final String ecdhPublicKeyBase64;
  final String pairingNonce;
  final String expiresAtIso;

  const QrPairingPayload({
    required this.deviceId,
    required this.host,
    required this.port,
    required this.ecdhPublicKeyBase64,
    required this.pairingNonce,
    required this.expiresAtIso,
  });

  String encodeQrUri() =>
      'inventoryos://pair?d=${Uri.encodeComponent(deviceId)}&h=${Uri.encodeComponent(host)}&p=$port'
      '&pk=${Uri.encodeComponent(ecdhPublicKeyBase64)}&n=${Uri.encodeComponent(pairingNonce)}'
      '&exp=${Uri.encodeComponent(expiresAtIso)}';

  static QrPairingPayload decodeQrUri(String rawUri) {
    final uri = Uri.parse(rawUri);
    assertDomain(
      uri.scheme == 'inventoryos' && uri.host == 'pair',
      'INVALID_PAIRING_QR',
      'Invalid InventoryOS pairing URI',
    );
    final q = uri.queryParameters;
    final port = int.tryParse(q['p'] ?? '');
    assertDomain(
      q['d'] != null && q['h'] != null && port != null && q['pk'] != null && q['n'] != null && q['exp'] != null,
      'INVALID_PAIRING_QR',
      'Missing required fields in pairing QR URI',
    );
    return QrPairingPayload(
      deviceId: q['d']!,
      host: q['h']!,
      port: port!,
      ecdhPublicKeyBase64: q['pk']!,
      pairingNonce: q['n']!,
      expiresAtIso: q['exp']!,
    );
  }
}

/// Authenticated LAN pairing session established after QR ECDH key exchange.
@immutable
final class LanPairingSession {
  final String localDeviceId;
  final String peerDeviceId;
  final String derivedSessionKeyHex;
  final String establishedAtIso;

  const LanPairingSession({
    required this.localDeviceId,
    required this.peerDeviceId,
    required this.derivedSessionKeyHex,
    required this.establishedAtIso,
  });

  /// Legacy deterministic helper retained for Milestone 1 test compatibility.
  static LanPairingSession deriveFromSharedSecret({
    required String localDeviceId,
    required QrPairingPayload peerQr,
    required String sharedSecretBase64,
    required DateTime nowUtc,
  }) {
    final expiry = DateTime.parse(peerQr.expiresAtIso).toUtc();
    assertDomain(!nowUtc.isAfter(expiry), 'PAIRING_QR_EXPIRED', 'QR pairing payload has expired');
    final material = 'inventoryos-lan-v1|$localDeviceId|${peerQr.deviceId}|${peerQr.pairingNonce}|$sharedSecretBase64';
    final sessionKey = crypto.sha256.convert(utf8.encode(material)).toString();
    return LanPairingSession(
      localDeviceId: localDeviceId,
      peerDeviceId: peerQr.deviceId,
      derivedSessionKeyHex: sessionKey,
      establishedAtIso: nowUtc.toUtc().toIso8601String(),
    );
  }
}

/// Result of completing a live QR X25519 ECDH + HKDF-SHA256 pairing handshake
/// with a remote [LanSyncServer] via `POST /v1/pair/complete`.
@immutable
final class QrPairingClientResult {
  final LanPeerAdvertisement peer;
  final LanPairingSession pairingSession;
  final String authToken;
  final String boundActorId;
  final Uint8List masterE2eeKeyBytes;
  final int serverRevision;
  final List<String> capabilities;

  QrPairingClientResult({
    required this.peer,
    required this.pairingSession,
    required this.authToken,
    required this.boundActorId,
    required Uint8List masterE2eeKeyBytes,
    required this.serverRevision,
    List<String> capabilities = const <String>[],
  })  : masterE2eeKeyBytes = Uint8List.fromList(masterE2eeKeyBytes),
        capabilities = List<String>.unmodifiable(capabilities);
}

/// Live push notification received over `GET /v1/sync/stream` WebSocket.
@immutable
final class LanSyncStreamNotification {
  final String type;
  final String serverDeviceId;
  final int serverRevision;
  final String? headHash;
  final String? originDeviceId;

  const LanSyncStreamNotification({
    required this.type,
    required this.serverDeviceId,
    required this.serverRevision,
    this.headHash,
    this.originDeviceId,
  });

  static LanSyncStreamNotification? tryParse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return null;
      final type = decoded['type'] as String? ?? '';
      if (type.isEmpty) return null;
      return LanSyncStreamNotification(
        type: type,
        serverDeviceId: decoded['serverDeviceId'] as String? ?? '',
        serverRevision: decoded['serverRevision'] as int? ?? 0,
        headHash: decoded['headHash'] as String?,
        originDeviceId: decoded['originDeviceId'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Live WebSocket event stream connection to a peer's `GET /v1/sync/stream`.
final class LanSyncEventStream {
  final io.WebSocket _socket;
  final StreamController<LanSyncStreamNotification> _controller =
      StreamController<LanSyncStreamNotification>.broadcast();
  final Completer<void> _doneCompleter = Completer<void>();
  late final StreamSubscription<Object?> _sub;
  bool _closed = false;

  LanSyncEventStream._(this._socket) {
    _sub = _socket.listen(
      (Object? data) {
        if (data is String) {
          final parsed = LanSyncStreamNotification.tryParse(data);
          if (parsed != null && !_controller.isClosed) {
            _controller.add(parsed);
          }
        }
      },
      onDone: () {
        _closed = true;
        if (!_controller.isClosed) {
          unawaited(_controller.close());
        }
        if (!_doneCompleter.isCompleted) {
          _doneCompleter.complete();
        }
      },
      onError: (Object err, StackTrace st) {
        if (!_controller.isClosed) {
          _controller.addError(err, st);
        }
      },
    );
  }

  Stream<LanSyncStreamNotification> get notifications => _controller.stream;

  Future<void> get done => _doneCompleter.future;

  int? get closeCode => _socket.closeCode;

  String? get closeReason => _socket.closeReason;

  bool get isClosed => _closed || _socket.readyState != io.WebSocket.open;

  void sendPing() {
    if (!isClosed) {
      _socket.add(jsonEncode(const <String, Object?>{'type': 'ping'}));
    }
  }

  Future<void> close() async {
    _closed = true;
    await _sub.cancel();
    await _socket.close(io.WebSocketStatus.normalClosure, 'client_close').catchError((_) {});
    if (!_controller.isClosed) {
      await _controller.close();
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }
}

/// Pluggable mDNS / Bonjour discovery driver (implemented by [UdpMulticastLanDiscoveryDriver]).
abstract interface class LanDiscoveryDriver {
  Future<List<LanPeerAdvertisement>> discoverPeers({Duration timeout = const Duration(seconds: 3)});
  Future<void> advertiseSelf(LanPeerAdvertisement advertisement);
  Future<void> stopAdvertising();
}

/// Wi-Fi LAN Peer-to-Peer SyncTransport using real `dart:io` [io.HttpClient] and
/// [io.WebSocket] (with optional legacy `package:http` client injection for Milestone 1 tests).
final class WifiLanTransport implements SyncTransport {
  static const String mdnsServiceType = '_inventoryos._tcp';

  final LanPeerAdvertisement peer;
  final LanPairingSession? pairingSession;
  final http.Client? _legacyClient;
  final io.HttpClient? _ioClient;
  final bool _ownsIoClient;
  final Duration requestTimeout;

  WifiLanTransport({
    required this.peer,
    this.pairingSession,
    http.Client? httpClient,
    io.HttpClient? ioHttpClient,
    this.requestTimeout = const Duration(seconds: 15),
  })  : _legacyClient = httpClient,
        _ioClient = httpClient == null ? (ioHttpClient ?? io.HttpClient()) : null,
        _ownsIoClient = httpClient == null && ioHttpClient == null;

  /// Executes a live QR pairing handshake against a remote [LanSyncServer]
  /// over real `dart:io` HTTP (`POST /v1/pair/complete`):
  /// 1. Validates QR offer expiry & Ed25519 signature
  /// 2. Generates ephemeral X25519 keypair & signs completion request
  /// 3. POSTs to `POST /v1/pair/complete`
  /// 4. Computes X25519 ECDH + HKDF-SHA256 keys, verifies host confirmation MAC,
  ///    and decrypts the AES-256-GCM sealed session grant.
  static Future<QrPairingClientResult> pairWithOffer({
    required QrPairingOffer offer,
    required DeviceIdentity localIdentity,
    Clock clock = const SystemClock(),
    io.HttpClient? ioHttpClient,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final now = clock.nowUtc();
    assertDomain(!offer.isExpired(now), 'PAIRING_QR_EXPIRED', 'QR pairing offer has expired');
    final sigOk = await offer.verifySignature();
    assertDomain(sigOk, 'INVALID_PAIRING_SIGNATURE', 'Host QR offer Ed25519 signature is invalid');

    final localEphemeralKp = await EcdhKeyAgreement.generateEphemeralKeyPair();
    final localEphemeralPubB64 = await EcdhKeyAgreement.extractPublicKeyBase64(localEphemeralKp);

    final signable = QrPairingCompletionRequest.canonicalSigningString(
      nonce: offer.nonce,
      hostDeviceId: offer.deviceId,
      hostEphemeralPubKey: offer.ephemeralPubKey,
      clientDeviceId: localIdentity.deviceId,
      clientEphemeralPubKey: localEphemeralPubB64,
      clientIdentityPubKey: localIdentity.publicKeyBase64,
    );
    final signature = await localIdentity.signBase64(utf8.encode(signable));

    final reqBody = QrPairingCompletionRequest(
      nonce: offer.nonce,
      clientDeviceId: localIdentity.deviceId,
      clientDisplayName: localIdentity.displayName,
      clientEphemeralPubKey: localEphemeralPubB64,
      clientIdentityPubKey: localIdentity.publicKeyBase64,
      signature: signature,
    );

    final client = ioHttpClient ?? io.HttpClient();
    final ownsClient = ioHttpClient == null;
    try {
      final uri = offer.baseUri.replace(path: '/v1/pair/complete');
      final httpReq = await client.postUrl(uri).timeout(timeout);
      httpReq.headers.contentType = io.ContentType.json;
      httpReq.headers.set('x-device-id', localIdentity.deviceId);
      httpReq.headers.set('x-inventoryos-protocol', 'sync-v1');
      final encoded = utf8.encode(CanonicalJson.encode(reqBody.toJson()));
      httpReq.headers.contentLength = encoded.length;
      httpReq.add(encoded);
      final httpRes = await httpReq.close().timeout(timeout);
      final bodyStr = await utf8.decoder.bind(httpRes).join().timeout(timeout);
      final map = _decodeResponseObject(httpRes.statusCode, bodyStr);
      final pairResp = QrPairingCompletionResponse.fromJson(map);

      assertDomain(
        pairResp.hostDeviceId == offer.deviceId && pairResp.hostIdentityPubKey == offer.identityPubKey,
        'PAIRING_HOST_MISMATCH',
        'Server identity did not match QR offer identity',
      );

      final derived = await EcdhKeyAgreement.deriveKeys(
        localEphemeralKeyPair: localEphemeralKp,
        remoteEphemeralPubKeyBase64: offer.ephemeralPubKey,
        nonce: offer.nonce,
        hostDeviceId: offer.deviceId,
        clientDeviceId: localIdentity.deviceId,
        hostEphemeralPubKeyBase64: offer.ephemeralPubKey,
        clientEphemeralPubKeyBase64: localEphemeralPubB64,
        hostIdentityPubKeyBase64: offer.identityPubKey,
        clientIdentityPubKeyBase64: localIdentity.publicKeyBase64,
      );

      assertDomain(
        constantTimeEquals(derived.confirmationMacHex, pairResp.confirmationMacHex),
        'PAIRING_CONFIRMATION_FAILED',
        'Host ECDH confirmation MAC verification failed',
      );

      final grant = await E2eeSpaceCipher.decryptJson(
        encrypted: pairResp.encryptedSessionGrant,
        expectedSpaceId: 'pair-grant:${offer.deviceId}',
        expectedEventId: offer.nonce,
        keyBytes: derived.grantKeyBytes,
      );
      final grantedToken = grant['sessionToken'] as String? ?? '';
      final boundActorId = grant['boundActorId'] as String? ?? '';
      assertDomain(
        constantTimeEquals(grantedToken, derived.authToken) && boundActorId.isNotEmpty,
        'PAIRING_GRANT_INVALID',
        'Decrypted session grant token/actor mismatch',
      );

      final hostFingerprint = crypto.sha256.convert(base64Decode(offer.identityPubKey)).toString();
      final peerAd = LanPeerAdvertisement(
        serviceName: pairResp.hostDisplayName,
        deviceId: offer.deviceId,
        host: offer.host,
        port: offer.port,
        tlsFingerprintSha256: hostFingerprint,
        useTls: offer.useTls,
      );
      final session = LanPairingSession(
        localDeviceId: localIdentity.deviceId,
        peerDeviceId: offer.deviceId,
        derivedSessionKeyHex: derived.sessionMacKeyHex,
        establishedAtIso: now.toIso8601String(),
      );

      return QrPairingClientResult(
        peer: peerAd,
        pairingSession: session,
        authToken: grantedToken,
        boundActorId: boundActorId,
        masterE2eeKeyBytes: derived.masterE2eeKeyBytes,
        serverRevision: pairResp.serverRevision,
        capabilities: pairResp.capabilities,
      );
    } finally {
      if (ownsClient) {
        client.close(force: true);
      }
    }
  }

  @override
  SyncTransportCapabilities get capabilities => SyncTransportCapabilities(
        kind: SyncTransportKind.wifiLan,
        maxPayloadBytes: 16 * 1024 * 1024,
        supportsStreaming: true,
        supportsMediaChunks: true,
        supportsWifiUpgrade: false,
        platformNotes: <String>[
          'mdnsService=$mdnsServiceType',
          'peerDeviceId=${peer.deviceId}',
          'paired=${pairingSession != null}',
        ],
      );

  @override
  Future<SyncHandshakeResponse> handshake(SyncHandshakeRequest request) async {
    final json = await _postJson(
      '/v1/sync/handshake',
      SyncV1JsonCodec.encodeHandshakeRequest(request),
      deviceId: request.deviceId,
      authToken: request.authToken,
    );
    return SyncV1JsonCodec.decodeHandshakeResponse(json);
  }

  @override
  Future<SyncPullResponse> pull(
    SyncPullRequest request, {
    required String authToken,
  }) async {
    if (_legacyClient != null) {
      // Retain Milestone 1 MockClient POST-body compatibility when injected.
      final json = await _postJson(
        '/v1/sync/pull',
        SyncV1JsonCodec.encodePullRequest(request),
        deviceId: request.deviceId,
        authToken: authToken,
      );
      return SyncV1JsonCodec.decodePullResponse(json);
    }

    final query = <String, String>{
      'sinceRevision': '${request.sinceRevision}',
      'limit': '${request.limit}',
      if (request.actorId != null && request.actorId!.isNotEmpty) 'actorId': request.actorId!,
      if (request.sinceHlc != null) 'sinceHlc': request.sinceHlc!.toCanonicalString(),
    };
    final json = await _getJson(
      '/v1/sync/pull',
      queryParameters: query,
      deviceId: request.deviceId,
      authToken: authToken,
    );
    return SyncV1JsonCodec.decodePullResponse(json);
  }

  @override
  Future<SyncPushResponse> push(
    SyncPushRequest request, {
    required String authToken,
  }) async {
    final json = await _postJson(
      '/v1/sync/push',
      SyncV1JsonCodec.encodePushRequest(request),
      deviceId: request.deviceId,
      authToken: authToken,
    );
    return SyncV1JsonCodec.decodePushResponse(json);
  }

  @override
  Future<MediaChunkAck> transferMediaChunk(
    MediaChunk chunk, {
    required String authToken,
  }) async {
    final json = await _postJson(
      '/v1/sync/media',
      SyncV1JsonCodec.encodeMediaChunk(chunk),
      deviceId: chunk.originDeviceId,
      authToken: authToken,
    );
    return MediaChunkAck.fromJson(json);
  }

  /// Splits [bytes] into SHA-256-verified chunks and uploads them via `POST /v1/sync/media`.
  Future<List<MediaChunkAck>> uploadMediaBytes({
    required String mediaId,
    required AggregateType ownerAggregateType,
    required String ownerAggregateId,
    required String contentType,
    required Uint8List bytes,
    required String originDeviceId,
    required String actorId,
    required String authToken,
    int chunkSizeBytes = 64 * 1024,
  }) async {
    assertDomain(chunkSizeBytes > 0, 'INVALID_CHUNK_SIZE', 'chunkSizeBytes must be > 0');
    final fullHash = crypto.sha256.convert(bytes).toString();
    final totalChunks = bytes.isEmpty ? 1 : (bytes.length + chunkSizeBytes - 1) ~/ chunkSizeBytes;
    final acks = <MediaChunkAck>[];
    for (var i = 0; i < totalChunks; i++) {
      final start = i * chunkSizeBytes;
      final end = (start + chunkSizeBytes) > bytes.length ? bytes.length : (start + chunkSizeBytes);
      final slice = bytes.isEmpty ? Uint8List(0) : Uint8List.sublistView(bytes, start, end);
      final chunkHash = crypto.sha256.convert(slice).toString();
      final ack = await transferMediaChunk(
        MediaChunk(
          mediaId: mediaId,
          ownerAggregateType: ownerAggregateType,
          ownerAggregateId: ownerAggregateId,
          contentType: contentType,
          chunkIndex: i,
          totalChunks: totalChunks,
          totalBytes: bytes.length,
          sha256Chunk: chunkHash,
          sha256Full: fullHash,
          dataBase64: base64Encode(slice),
          originDeviceId: originDeviceId,
          actorId: actorId,
        ),
        authToken: authToken,
      );
      acks.add(ack);
    }
    return acks;
  }

  /// Downloads reassembled media bytes from `GET /v1/sync/media/:mediaId` and
  /// strictly verifies the returned `x-media-sha256` digest.
  Future<Uint8List> downloadMedia(
    String mediaId, {
    required String deviceId,
    required String authToken,
    String? expectedSha256,
  }) async {
    final client = _ioClient;
    assertDomain(client != null, 'UNSUPPORTED_OPERATION', 'downloadMedia requires real dart:io HttpClient');
    final uri = peer.baseUri.replace(path: '/v1/sync/media/${Uri.encodeComponent(mediaId)}');
    final req = await client!.getUrl(uri).timeout(requestTimeout);
    _applyHeaders(
      req.headers,
      deviceId: deviceId,
      authToken: authToken,
      signedPayload: _canonicalGetSignPayload(uri),
    );
    final res = await req.close().timeout(requestTimeout);
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      _throwHttpError(res.statusCode, utf8.decode(bytes, allowMalformed: true));
    }
    final actualSha = crypto.sha256.convert(bytes).toString();
    final headerSha = res.headers.value('x-media-sha256')?.trim();
    if (headerSha != null && headerSha.isNotEmpty) {
      assertDomain(
        constantTimeEquals(actualSha, headerSha.toLowerCase()),
        'MEDIA_FULL_HASH_MISMATCH',
        'Downloaded media SHA-256 did not match server header',
      );
    }
    if (expectedSha256 != null && expectedSha256.isNotEmpty) {
      assertDomain(
        constantTimeEquals(actualSha, expectedSha256.toLowerCase()),
        'MEDIA_FULL_HASH_MISMATCH',
        'Downloaded media SHA-256 did not match expected digest',
      );
    }
    return bytes;
  }

  /// Connects to the peer's live WebSocket notification stream (`GET /v1/sync/stream`).
  Future<LanSyncEventStream> connectEventStream({
    required String deviceId,
    required String authToken,
  }) async {
    final wsUri = peer.wsBaseUri.replace(path: '/v1/sync/stream');
    final httpEquivalentUri = peer.baseUri.replace(path: '/v1/sync/stream');
    final headers = <String, Object>{
      'authorization': 'Bearer $authToken',
      'x-device-id': deviceId,
      'x-inventoryos-protocol': 'sync-v1',
    };
    final mac = _computeSessionMac(_canonicalGetSignPayload(httpEquivalentUri));
    if (mac != null) {
      headers['x-lan-session-mac'] = mac;
    }
    final ws = await io.WebSocket.connect(
      wsUri.toString(),
      headers: headers,
      customClient: _ioClient,
    ).timeout(requestTimeout);
    return LanSyncEventStream._(ws);
  }

  Future<Map<String, Object?>> _getJson(
    String path, {
    required Map<String, String> queryParameters,
    required String deviceId,
    required String authToken,
  }) async {
    final uri = peer.baseUri.replace(path: path, queryParameters: queryParameters);
    final client = _ioClient!;
    final req = await client.getUrl(uri).timeout(requestTimeout);
    _applyHeaders(
      req.headers,
      deviceId: deviceId,
      authToken: authToken,
      signedPayload: _canonicalGetSignPayload(uri),
    );
    final res = await req.close().timeout(requestTimeout);
    final bodyStr = await utf8.decoder.bind(res).join().timeout(requestTimeout);
    return _decodeResponseObject(res.statusCode, bodyStr);
  }

  Future<Map<String, Object?>> _postJson(
    String path,
    Map<String, Object?> body, {
    required String deviceId,
    required String authToken,
  }) async {
    final uri = peer.baseUri.replace(path: path);
    final payloadStr = CanonicalJson.encode(body);
    final mac = _computeSessionMac(payloadStr);

    if (_legacyClient != null) {
      final headers = <String, String>{
        'content-type': 'application/json',
        'x-device-id': deviceId,
        'authorization': 'Bearer $authToken',
        'x-inventoryos-protocol': 'sync-v1',
        if (mac != null) 'x-lan-session-mac': mac,
      };
      final response = await _legacyClient.post(uri, headers: headers, body: payloadStr);
      return _decodeResponseObject(response.statusCode, response.body);
    }

    final client = _ioClient!;
    final req = await client.postUrl(uri).timeout(requestTimeout);
    req.headers.contentType = io.ContentType.json;
    _applyHeaders(
      req.headers,
      deviceId: deviceId,
      authToken: authToken,
      signedPayload: payloadStr,
    );
    final encoded = utf8.encode(payloadStr);
    req.headers.contentLength = encoded.length;
    req.add(encoded);
    final res = await req.close().timeout(requestTimeout);
    final bodyStr = await utf8.decoder.bind(res).join().timeout(requestTimeout);
    return _decodeResponseObject(res.statusCode, bodyStr);
  }

  void _applyHeaders(
    io.HttpHeaders headers, {
    required String deviceId,
    required String authToken,
    required String signedPayload,
  }) {
    headers.set('x-device-id', deviceId);
    headers.set(io.HttpHeaders.authorizationHeader, 'Bearer $authToken');
    headers.set('x-inventoryos-protocol', 'sync-v1');
    final mac = _computeSessionMac(signedPayload);
    if (mac != null) {
      headers.set('x-lan-session-mac', mac);
    }
  }

  String? _computeSessionMac(String signedPayload) {
    final session = pairingSession;
    if (session == null) return null;
    return crypto.Hmac(crypto.sha256, utf8.encode(session.derivedSessionKeyHex))
        .convert(utf8.encode(signedPayload))
        .toString();
  }

  static String _canonicalGetSignPayload(Uri uri) =>
      'GET:${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';

  static Map<String, Object?> _decodeResponseObject(int statusCode, String bodyStr) {
    final Object? decoded;
    try {
      decoded = jsonDecode(bodyStr);
    } catch (_) {
      throw DomainError('INVALID_LAN_RESPONSE', 'HTTP $statusCode: invalid JSON response');
    }
    if (decoded is! Map<Object?, Object?>) {
      throw DomainError('INVALID_LAN_RESPONSE', 'HTTP $statusCode: non-object response');
    }
    final map = decoded.map((k, v) => MapEntry(k.toString(), v));
    if (statusCode < 200 || statusCode >= 300) {
      throw DomainError(
        map['code'] as String? ?? 'LAN_HTTP_$statusCode',
        'HTTP $statusCode: ${map['message'] as String? ?? 'LAN sync request failed'}',
      );
    }
    return map;
  }

  static Never _throwHttpError(int statusCode, String bodyStr) {
    try {
      final decoded = jsonDecode(bodyStr);
      if (decoded is Map<Object?, Object?>) {
        final code = decoded['code'] as String? ?? 'LAN_HTTP_$statusCode';
        final msg = decoded['message'] as String? ?? 'LAN sync request failed';
        throw DomainError(code, 'HTTP $statusCode: $msg');
      }
    } on DomainError {
      rethrow;
    } catch (_) {
      // Fall through to generic HTTP error.
    }
    throw DomainError('LAN_HTTP_$statusCode', 'HTTP $statusCode: $bodyStr');
  }

  @override
  Future<void> close() async {
    if (_ownsIoClient) {
      _ioClient?.close(force: true);
    }
  }
}
