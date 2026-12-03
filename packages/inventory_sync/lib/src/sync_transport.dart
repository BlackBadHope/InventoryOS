import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

enum SyncTransportKind {
  wifiLan('wifi_lan'),
  bleMesh('ble_mesh'),
  httpHost('http_host'),
  inMemory('in_memory');

  final String wireName;
  const SyncTransportKind(this.wireName);
}

@immutable
final class SyncTransportCapabilities {
  final SyncTransportKind kind;
  final int maxPayloadBytes;
  final bool supportsStreaming;
  final bool supportsMediaChunks;
  final bool supportsWifiUpgrade;
  final List<String> platformNotes;

  SyncTransportCapabilities({
    required this.kind,
    required this.maxPayloadBytes,
    required this.supportsStreaming,
    required this.supportsMediaChunks,
    required this.supportsWifiUpgrade,
    List<String> platformNotes = const <String>[],
  }) : platformNotes = List<String>.unmodifiable(platformNotes);
}

@immutable
final class MediaChunkAck {
  final String mediaId;
  final int chunkIndex;
  final bool accepted;
  final bool completed;
  final String? errorMessage;

  const MediaChunkAck({
    required this.mediaId,
    required this.chunkIndex,
    required this.accepted,
    required this.completed,
    this.errorMessage,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'mediaId': mediaId,
        'chunkIndex': chunkIndex,
        'accepted': accepted,
        'completed': completed,
        'errorMessage': errorMessage,
      };

  static MediaChunkAck fromJson(Map<String, Object?> json) => MediaChunkAck(
        mediaId: json['mediaId'] as String,
        chunkIndex: json['chunkIndex'] as int,
        accepted: json['accepted'] as bool,
        completed: json['completed'] as bool,
        errorMessage: json['errorMessage'] as String?,
      );
}

/// Clean pluggable SyncTransport abstraction supporting Wi-Fi LAN (LocalSend pattern),
/// BLE Mesh (MTU-chunked + Wi-Fi upgrade), HTTP SMARTIS Host/Enterprise, and InMemory peers.
abstract interface class SyncTransport {
  SyncTransportCapabilities get capabilities;

  Future<SyncHandshakeResponse> handshake(SyncHandshakeRequest request);

  Future<SyncPullResponse> pull(
    SyncPullRequest request, {
    required String authToken,
  });

  Future<SyncPushResponse> push(
    SyncPushRequest request, {
    required String authToken,
  });

  Future<MediaChunkAck> transferMediaChunk(
    MediaChunk chunk, {
    required String authToken,
  });

  Future<void> close();
}

/// Lossless JSON wire codec matching `contracts/sync-v1.json`.
abstract final class SyncV1JsonCodec {
  static Map<String, Object?> encodeHandshakeRequest(SyncHandshakeRequest r) => <String, Object?>{
        'protocolVersion': r.protocolVersion,
        'deviceId': r.deviceId,
        'authToken': r.authToken,
        'clientHlc': r.clientHlc.toJson(),
        'lastKnownRevision': r.lastKnownRevision,
        'capabilities': r.capabilities,
      };

  static SyncHandshakeRequest decodeHandshakeRequest(Map<String, Object?> j) => SyncHandshakeRequest(
        protocolVersion: j['protocolVersion'] as String? ?? 'sync-v1',
        deviceId: j['deviceId'] as String,
        authToken: j['authToken'] as String,
        clientHlc: Hlc.fromJson(_asMap(j['clientHlc'])),
        lastKnownRevision: j['lastKnownRevision'] as int,
        capabilities: (j['capabilities'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
      );

  static Map<String, Object?> encodeHandshakeResponse(SyncHandshakeResponse r) => <String, Object?>{
        'protocolVersion': r.protocolVersion,
        'serverDeviceId': r.serverDeviceId,
        'authenticatedDeviceId': r.authenticatedDeviceId,
        'authenticatedActorId': r.authenticatedActorId,
        'serverHlc': r.serverHlc.toJson(),
        'serverRevision': r.serverRevision,
        'headHash': r.headHash,
        'capabilities': r.capabilities,
      };

  static SyncHandshakeResponse decodeHandshakeResponse(Map<String, Object?> j) => SyncHandshakeResponse(
        protocolVersion: j['protocolVersion'] as String? ?? 'sync-v1',
        serverDeviceId: j['serverDeviceId'] as String,
        authenticatedDeviceId: j['authenticatedDeviceId'] as String,
        authenticatedActorId: j['authenticatedActorId'] as String,
        serverHlc: Hlc.fromJson(_asMap(j['serverHlc'])),
        serverRevision: j['serverRevision'] as int,
        headHash: j['headHash'] as String,
        capabilities: (j['capabilities'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
      );

  static Map<String, Object?> encodePullRequest(SyncPullRequest r) => <String, Object?>{
        'deviceId': r.deviceId,
        'actorId': r.actorId,
        'sinceRevision': r.sinceRevision,
        if (r.sinceHlc != null) 'sinceHlc': r.sinceHlc!.toJson(),
        'limit': r.limit,
      };

  static SyncPullRequest decodePullRequest(Map<String, Object?> j) => SyncPullRequest(
        deviceId: j['deviceId'] as String,
        actorId: j['actorId'] as String?,
        sinceRevision: j['sinceRevision'] as int,
        sinceHlc: j['sinceHlc'] == null ? null : Hlc.fromJson(_asMap(j['sinceHlc'])),
        limit: j['limit'] as int? ?? 200,
      );

  static Map<String, Object?> encodePullResponse(SyncPullResponse r) => <String, Object?>{
        'serverRevision': r.serverRevision,
        'serverHlc': r.serverHlc.toJson(),
        'headHash': r.headHash,
        'hasMore': r.hasMore,
        'events': r.events.map((e) => e.toJson()).toList(growable: false),
      };

  static SyncPullResponse decodePullResponse(Map<String, Object?> j) => SyncPullResponse(
        serverRevision: j['serverRevision'] as int,
        serverHlc: Hlc.fromJson(_asMap(j['serverHlc'])),
        headHash: j['headHash'] as String,
        hasMore: j['hasMore'] as bool,
        events: (j['events'] as List<Object?>)
            .map((e) => EventEnvelope.fromJson(_asMap(e)))
            .toList(growable: false),
      );

  static Map<String, Object?> encodePushOperation(SyncPushOperation op) => <String, Object?>{
        'idempotencyKey': op.idempotencyKey,
        'type': op.type,
        'originDeviceId': op.originDeviceId,
        'actorId': op.actorId,
        'baseRevision': op.baseRevision,
        'targetEntityId': op.targetEntityId,
        'expectedEntityVersion': op.expectedEntityVersion,
        'clientHlc': op.clientHlc.toJson(),
        'payload': op.payload,
      };

  static SyncPushOperation decodePushOperation(Map<String, Object?> j) => SyncPushOperation(
        idempotencyKey: j['idempotencyKey'] as String,
        type: j['type'] as String,
        originDeviceId: j['originDeviceId'] as String,
        actorId: j['actorId'] as String?,
        baseRevision: j['baseRevision'] as int,
        targetEntityId: j['targetEntityId'] as String?,
        expectedEntityVersion: j['expectedEntityVersion'] as int?,
        clientHlc: Hlc.fromJson(_asMap(j['clientHlc'])),
        payload: _asMap(j['payload']),
      );

  static Map<String, Object?> encodePushRequest(SyncPushRequest r) => <String, Object?>{
        'deviceId': r.deviceId,
        'actorId': r.actorId,
        'clientHlc': r.clientHlc.toJson(),
        'operations': r.operations.map(encodePushOperation).toList(growable: false),
      };

  static SyncPushRequest decodePushRequest(Map<String, Object?> j) => SyncPushRequest(
        deviceId: j['deviceId'] as String,
        actorId: j['actorId'] as String?,
        clientHlc: Hlc.fromJson(_asMap(j['clientHlc'])),
        operations: (j['operations'] as List<Object?>)
            .map((e) => decodePushOperation(_asMap(e)))
            .toList(growable: false),
      );

  static Map<String, Object?> encodeOutcome(SyncOperationOutcome o) => <String, Object?>{
        'status': o.status.wireName,
        'idempotencyKey': o.idempotencyKey,
        'receiptKey': o.receiptKey,
        'type': o.type,
        'revision': o.revision,
        'result': o.result,
        'conflict': o.conflict?.toJson(),
        if (o.errorCode != null)
          'error': <String, Object?>{
            'code': o.errorCode,
            'message': o.errorMessage ?? '',
          },
      };

  static SyncOperationOutcome decodeOutcome(Map<String, Object?> j) {
    final err = j['error'];
    final errMap = err is Map<Object?, Object?> ? _asMap(err) : null;
    final conflictRaw = j['conflict'];
    return SyncOperationOutcome(
      status: _parseOutcomeStatus(j['status'] as String),
      idempotencyKey: j['idempotencyKey'] as String,
      receiptKey: j['receiptKey'] as String,
      type: j['type'] as String,
      revision: j['revision'] as int?,
      result: j['result'] == null ? null : _asMap(j['result']),
      conflict: conflictRaw == null ? null : decodeConflictReceipt(_asMap(conflictRaw)),
      errorCode: errMap?['code'] as String?,
      errorMessage: errMap?['message'] as String?,
    );
  }

  static ConflictReceipt decodeConflictReceipt(Map<String, Object?> j) => ConflictReceipt(
        receiptKey: j['receiptKey'] as String,
        deviceId: j['deviceId'] as String,
        idempotencyKey: j['idempotencyKey'] as String,
        conflictType: _parseConflictType(j['conflictType'] as String),
        originalReceiptPreserved: j['originalReceiptPreserved'] as bool,
        conflictTaskId: j['conflictTaskId'] as String?,
        targetEntityId: j['targetEntityId'] as String?,
        expectedEntityVersion: j['expectedEntityVersion'] as int?,
        actualEntityVersion: j['actualEntityVersion'] as int?,
        clientBaseRevision: j['clientBaseRevision'] as int?,
        serverRevision: j['serverRevision'] as int?,
        message: j['message'] as String,
        recordedAt: j['recordedAt'] as String,
      );

  static Map<String, Object?> encodePushResponse(SyncPushResponse r) => <String, Object?>{
        'serverRevision': r.serverRevision,
        'serverHlc': r.serverHlc.toJson(),
        'headHash': r.headHash,
        'outcomes': r.outcomes.map(encodeOutcome).toList(growable: false),
      };

  static SyncPushResponse decodePushResponse(Map<String, Object?> j) => SyncPushResponse(
        serverRevision: j['serverRevision'] as int,
        serverHlc: Hlc.fromJson(_asMap(j['serverHlc'])),
        headHash: j['headHash'] as String,
        outcomes: (j['outcomes'] as List<Object?>)
            .map((e) => decodeOutcome(_asMap(e)))
            .toList(growable: false),
      );

  static Map<String, Object?> encodeMediaChunk(MediaChunk c) => <String, Object?>{
        'mediaId': c.mediaId,
        'ownerAggregateType': c.ownerAggregateType.wireName,
        'ownerAggregateId': c.ownerAggregateId,
        'contentType': c.contentType,
        'chunkIndex': c.chunkIndex,
        'totalChunks': c.totalChunks,
        'totalBytes': c.totalBytes,
        'sha256Chunk': c.sha256Chunk,
        'sha256Full': c.sha256Full,
        'dataBase64': c.dataBase64,
        'originDeviceId': c.originDeviceId,
        'actorId': c.actorId,
      };

  static MediaChunk decodeMediaChunk(Map<String, Object?> j) => MediaChunk(
        mediaId: j['mediaId'] as String,
        ownerAggregateType: AggregateType.parse(j['ownerAggregateType'] as String),
        ownerAggregateId: j['ownerAggregateId'] as String,
        contentType: j['contentType'] as String,
        chunkIndex: j['chunkIndex'] as int,
        totalChunks: j['totalChunks'] as int,
        totalBytes: j['totalBytes'] as int,
        sha256Chunk: j['sha256Chunk'] as String,
        sha256Full: j['sha256Full'] as String,
        dataBase64: j['dataBase64'] as String,
        originDeviceId: j['originDeviceId'] as String,
        actorId: j['actorId'] as String,
      );

  static SyncOutcomeStatus _parseOutcomeStatus(String wire) {
    for (final v in SyncOutcomeStatus.values) {
      if (v.wireName == wire) return v;
    }
    throw DomainError('INVALID_SYNC_OUTCOME', 'Unknown outcome status: $wire');
  }

  static SyncConflictType _parseConflictType(String wire) {
    for (final v in SyncConflictType.values) {
      if (v.wireName == wire) return v;
    }
    throw DomainError('INVALID_CONFLICT_TYPE', 'Unknown conflict type: $wire');
  }

  static Map<String, Object?> _asMap(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      throw DomainError('INVALID_JSON_OBJECT', 'Expected JSON map, got ${raw.runtimeType}');
    }
    return raw.map((k, v) => MapEntry(k.toString(), _deepNormalize(v)));
  }

  static Object? _deepNormalize(Object? val) {
    if (val is Map<Object?, Object?>) {
      return val.map((k, v) => MapEntry(k.toString(), _deepNormalize(v)));
    }
    if (val is List<Object?>) {
      return val.map(_deepNormalize).toList(growable: false);
    }
    return val;
  }
}
