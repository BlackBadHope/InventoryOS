import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:inventory_core/inventory_core.dart';

import '../security/pairing_and_e2ee.dart';
import '../sync_transport.dart';

/// SyncV1 HTTP transport targeting local SMARTIS Host or Enterprise InventoryOS Server.
/// Uses real `dart:io` [io.HttpClient] by default (with optional legacy `package:http`
/// client injection for Milestone 1 tests).
final class HttpSyncTransport implements SyncTransport {
  final Uri baseUri;
  final http.Client? _legacyClient;
  final io.HttpClient? _ioClient;
  final bool _ownsIoClient;
  final Map<String, String> defaultHeaders;
  final String apiPrefix;
  final Duration requestTimeout;

  HttpSyncTransport({
    required this.baseUri,
    http.Client? httpClient,
    io.HttpClient? ioHttpClient,
    this.defaultHeaders = const <String, String>{},
    this.apiPrefix = '/v1',
    this.requestTimeout = const Duration(seconds: 15),
  })  : _legacyClient = httpClient,
        _ioClient = httpClient == null ? (ioHttpClient ?? io.HttpClient()) : null,
        _ownsIoClient = httpClient == null && ioHttpClient == null;

  @override
  SyncTransportCapabilities get capabilities => SyncTransportCapabilities(
        kind: SyncTransportKind.httpHost,
        maxPayloadBytes: 32 * 1024 * 1024,
        supportsStreaming: false,
        supportsMediaChunks: true,
        supportsWifiUpgrade: false,
        platformNotes: <String>['endpoint=$baseUri', 'protocol=sync-v1'],
      );

  @override
  Future<SyncHandshakeResponse> handshake(SyncHandshakeRequest request) async {
    final json = await _post(
      '$apiPrefix/sync/handshake',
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
      final json = await _post(
        '$apiPrefix/sync/pull',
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
    final json = await _get(
      '$apiPrefix/sync/pull',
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
    final json = await _post(
      '$apiPrefix/sync/push',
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
    final json = await _post(
      '$apiPrefix/sync/media',
      SyncV1JsonCodec.encodeMediaChunk(chunk),
      deviceId: chunk.originDeviceId,
      authToken: authToken,
    );
    return MediaChunkAck.fromJson(json);
  }

  Future<Uint8List> downloadMedia(
    String mediaId, {
    required String deviceId,
    required String authToken,
    String? expectedSha256,
  }) async {
    final client = _ioClient;
    assertDomain(client != null, 'UNSUPPORTED_OPERATION', 'downloadMedia requires real dart:io HttpClient');
    final uri = _resolveUri('$apiPrefix/sync/media/${Uri.encodeComponent(mediaId)}');
    final req = await client!.getUrl(uri).timeout(requestTimeout);
    for (final e in defaultHeaders.entries) {
      req.headers.set(e.key, e.value);
    }
    req.headers.set('x-device-id', deviceId);
    req.headers.set(io.HttpHeaders.authorizationHeader, 'Bearer $authToken');
    req.headers.set('x-inventoryos-protocol', 'sync-v1');
    final res = await req.close().timeout(requestTimeout);
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw DomainError(
        'HTTP_${res.statusCode}',
        'HTTP ${res.statusCode}: ${utf8.decode(bytes, allowMalformed: true)}',
      );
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

  Uri _resolveUri(String relativePath, {Map<String, String>? queryParameters}) {
    final trimmedBase = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    return baseUri.replace(
      path: '$trimmedBase$relativePath',
      queryParameters: queryParameters,
    );
  }

  Future<Map<String, Object?>> _get(
    String relativePath, {
    required Map<String, String> queryParameters,
    required String deviceId,
    required String authToken,
  }) async {
    final uri = _resolveUri(relativePath, queryParameters: queryParameters);
    final req = await _ioClient!.getUrl(uri).timeout(requestTimeout);
    for (final e in defaultHeaders.entries) {
      req.headers.set(e.key, e.value);
    }
    req.headers.set('x-device-id', deviceId);
    req.headers.set(io.HttpHeaders.authorizationHeader, 'Bearer $authToken');
    req.headers.set('x-inventoryos-protocol', 'sync-v1');
    final res = await req.close().timeout(requestTimeout);
    final bodyStr = await utf8.decoder.bind(res).join().timeout(requestTimeout);
    return _decodeResponse(res.statusCode, bodyStr);
  }

  Future<Map<String, Object?>> _post(
    String relativePath,
    Map<String, Object?> payload, {
    required String deviceId,
    required String authToken,
  }) async {
    final uri = _resolveUri(relativePath);
    final encodedBody = CanonicalJson.encode(payload);

    if (_legacyClient != null) {
      final response = await _legacyClient.post(
        uri,
        headers: <String, String>{
          ...defaultHeaders,
          'content-type': 'application/json',
          'x-device-id': deviceId,
          'authorization': 'Bearer $authToken',
          'x-inventoryos-protocol': 'sync-v1',
        },
        body: encodedBody,
      );
      return _decodeResponse(response.statusCode, response.body);
    }

    final req = await _ioClient!.postUrl(uri).timeout(requestTimeout);
    for (final e in defaultHeaders.entries) {
      req.headers.set(e.key, e.value);
    }
    req.headers.contentType = io.ContentType.json;
    req.headers.set('x-device-id', deviceId);
    req.headers.set(io.HttpHeaders.authorizationHeader, 'Bearer $authToken');
    req.headers.set('x-inventoryos-protocol', 'sync-v1');
    final bytes = utf8.encode(encodedBody);
    req.headers.contentLength = bytes.length;
    req.add(bytes);
    final res = await req.close().timeout(requestTimeout);
    final bodyStr = await utf8.decoder.bind(res).join().timeout(requestTimeout);
    return _decodeResponse(res.statusCode, bodyStr);
  }

  static Map<String, Object?> _decodeResponse(int statusCode, String bodyStr) {
    final Object? decoded;
    try {
      decoded = jsonDecode(bodyStr);
    } catch (_) {
      throw DomainError('INVALID_HTTP_RESPONSE', 'HTTP $statusCode: invalid JSON response');
    }
    if (decoded is! Map<Object?, Object?>) {
      throw DomainError('INVALID_HTTP_RESPONSE', 'HTTP $statusCode: non-object response');
    }
    final map = decoded.map((k, v) => MapEntry(k.toString(), v));
    if (statusCode < 200 || statusCode >= 300) {
      throw DomainError(
        map['code'] as String? ?? 'HTTP_$statusCode',
        'HTTP $statusCode: ${map['message'] as String? ?? 'Sync HTTP error'}',
      );
    }
    return map;
  }

  @override
  Future<void> close() async {
    if (_ownsIoClient) {
      _ioClient?.close(force: true);
    }
  }
}
