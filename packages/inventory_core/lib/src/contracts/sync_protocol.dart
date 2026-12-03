import 'package:meta/meta.dart';

import 'crypto.dart';
import 'event_envelope.dart';
import 'hlc.dart';

enum SyncConflictType {
  idempotencyPayloadMismatch('idempotency_payload_mismatch'),
  causalVersionConflict('causal_version_conflict'),
  insufficientStockConflict('insufficient_stock_conflict');

  final String wireName;
  const SyncConflictType(this.wireName);
}

enum SyncOutcomeStatus {
  applied('applied'),
  replayed('replayed'),
  conflict('conflict'),
  rejected('rejected');

  final String wireName;
  const SyncOutcomeStatus(this.wireName);
}

@immutable
final class SyncHandshakeRequest {
  final String protocolVersion;
  final String deviceId;
  final String authToken;
  final Hlc clientHlc;
  final int lastKnownRevision;
  final List<String> capabilities;

  SyncHandshakeRequest({
    this.protocolVersion = 'sync-v1',
    required this.deviceId,
    required this.authToken,
    required this.clientHlc,
    required this.lastKnownRevision,
    List<String> capabilities = const <String>[],
  }) : capabilities = List<String>.unmodifiable(capabilities);
}

@immutable
final class SyncHandshakeResponse {
  final String protocolVersion;
  final String serverDeviceId;
  final String authenticatedDeviceId;
  final String authenticatedActorId;
  final Hlc serverHlc;
  final int serverRevision;
  final String headHash;
  final List<String> capabilities;

  SyncHandshakeResponse({
    this.protocolVersion = 'sync-v1',
    required this.serverDeviceId,
    required this.authenticatedDeviceId,
    required this.authenticatedActorId,
    required this.serverHlc,
    required this.serverRevision,
    required this.headHash,
    List<String> capabilities = const <String>[],
  }) : capabilities = List<String>.unmodifiable(capabilities);
}

@immutable
final class SyncPullRequest {
  final String deviceId;
  final String? actorId;
  final int sinceRevision;
  final Hlc? sinceHlc;
  final int limit;

  const SyncPullRequest({
    required this.deviceId,
    required this.actorId,
    required this.sinceRevision,
    this.sinceHlc,
    this.limit = 200,
  });
}

@immutable
final class SyncPullResponse {
  final int serverRevision;
  final Hlc serverHlc;
  final String headHash;
  final bool hasMore;
  final List<EventEnvelope> events;

  SyncPullResponse({
    required this.serverRevision,
    required this.serverHlc,
    required this.headHash,
    required this.hasMore,
    required List<EventEnvelope> events,
  }) : events = List<EventEnvelope>.unmodifiable(events);
}

@immutable
final class SyncPushOperation {
  final String idempotencyKey;
  final String type;
  final String originDeviceId;
  final String? actorId;
  final int baseRevision;
  final String? targetEntityId;
  final int? expectedEntityVersion;
  final Hlc clientHlc;
  final Map<String, Object?> payload;

  SyncPushOperation({
    required this.idempotencyKey,
    required this.type,
    required this.originDeviceId,
    required this.actorId,
    required this.baseRevision,
    this.targetEntityId,
    this.expectedEntityVersion,
    required this.clientHlc,
    required Map<String, Object?> payload,
  }) : payload = Map<String, Object?>.unmodifiable(payload);

  String canonicalRequestHash() => CanonicalJson.sha256Hex(<String, Object?>{
        'type': type,
        'originDeviceId': originDeviceId,
        'actorId': actorId,
        'targetEntityId': targetEntityId,
        'expectedEntityVersion': expectedEntityVersion,
        'payload': payload,
      });
}

@immutable
final class SyncPushRequest {
  final String deviceId;
  final String? actorId;
  final Hlc clientHlc;
  final List<SyncPushOperation> operations;

  SyncPushRequest({
    required this.deviceId,
    required this.actorId,
    required this.clientHlc,
    required List<SyncPushOperation> operations,
  }) : operations = List<SyncPushOperation>.unmodifiable(operations);
}

@immutable
final class OperationReceipt {
  final String receiptKey;
  final String deviceId;
  final String idempotencyKey;
  final String operationType;
  final String requestHash;
  final int revision;
  final Map<String, Object?> response;
  final String createdAt;
  final EnvelopeSignature signature;

  OperationReceipt({
    required this.receiptKey,
    required this.deviceId,
    required this.idempotencyKey,
    required this.operationType,
    required this.requestHash,
    required this.revision,
    required Map<String, Object?> response,
    required this.createdAt,
    required this.signature,
  }) : response = Map<String, Object?>.unmodifiable(response);

  Map<String, Object?> signableBody() => <String, Object?>{
        'receiptKey': receiptKey,
        'deviceId': deviceId,
        'idempotencyKey': idempotencyKey,
        'operationType': operationType,
        'requestHash': requestHash,
        'revision': revision,
        'response': response,
        'createdAt': createdAt,
      };

  static Future<OperationReceipt> seal({
    required String deviceId,
    required String idempotencyKey,
    required String operationType,
    required String requestHash,
    required int revision,
    required Map<String, Object?> response,
    required String createdAt,
    required EnvelopeSigner signer,
  }) async {
    final key = CollisionResistantKey.receiptKey(
      deviceId: deviceId,
      idempotencyKey: idempotencyKey,
    );
    final body = <String, Object?>{
      'receiptKey': key,
      'deviceId': deviceId,
      'idempotencyKey': idempotencyKey,
      'operationType': operationType,
      'requestHash': requestHash,
      'revision': revision,
      'response': response,
      'createdAt': createdAt,
    };
    final sig = await signer.sign(CanonicalJson.sha256Hex(body));
    return OperationReceipt(
      receiptKey: key,
      deviceId: deviceId,
      idempotencyKey: idempotencyKey,
      operationType: operationType,
      requestHash: requestHash,
      revision: revision,
      response: response,
      createdAt: createdAt,
      signature: sig,
    );
  }

  Future<bool> verifyIntegrity(EnvelopeSigner verifier) =>
      verifier.verify(CanonicalJson.sha256Hex(signableBody()), signature);

  Map<String, Object?> toJson() => <String, Object?>{
        ...signableBody(),
        'signature': signature.toJson(),
      };
}

@immutable
final class ConflictReceipt {
  final String receiptKey;
  final String deviceId;
  final String idempotencyKey;
  final SyncConflictType conflictType;
  final bool originalReceiptPreserved;
  final String? conflictTaskId;
  final String? targetEntityId;
  final int? expectedEntityVersion;
  final int? actualEntityVersion;
  final int? clientBaseRevision;
  final int? serverRevision;
  final String message;
  final String recordedAt;

  const ConflictReceipt({
    required this.receiptKey,
    required this.deviceId,
    required this.idempotencyKey,
    required this.conflictType,
    required this.originalReceiptPreserved,
    this.conflictTaskId,
    this.targetEntityId,
    this.expectedEntityVersion,
    this.actualEntityVersion,
    this.clientBaseRevision,
    this.serverRevision,
    required this.message,
    required this.recordedAt,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'receiptKey': receiptKey,
        'deviceId': deviceId,
        'idempotencyKey': idempotencyKey,
        'conflictType': conflictType.wireName,
        'originalReceiptPreserved': originalReceiptPreserved,
        'conflictTaskId': conflictTaskId,
        'targetEntityId': targetEntityId,
        'expectedEntityVersion': expectedEntityVersion,
        'actualEntityVersion': actualEntityVersion,
        'clientBaseRevision': clientBaseRevision,
        'serverRevision': serverRevision,
        'message': message,
        'recordedAt': recordedAt,
      };
}

@immutable
final class SyncOperationOutcome {
  final SyncOutcomeStatus status;
  final String idempotencyKey;
  final String receiptKey;
  final String type;
  final int? revision;
  final Map<String, Object?>? result;
  final ConflictReceipt? conflict;
  final String? errorCode;
  final String? errorMessage;

  const SyncOperationOutcome({
    required this.status,
    required this.idempotencyKey,
    required this.receiptKey,
    required this.type,
    this.revision,
    this.result,
    this.conflict,
    this.errorCode,
    this.errorMessage,
  });
}

@immutable
final class SyncPushResponse {
  final int serverRevision;
  final Hlc serverHlc;
  final String headHash;
  final List<SyncOperationOutcome> outcomes;

  SyncPushResponse({
    required this.serverRevision,
    required this.serverHlc,
    required this.headHash,
    required List<SyncOperationOutcome> outcomes,
  }) : outcomes = List<SyncOperationOutcome>.unmodifiable(outcomes);
}

@immutable
final class MediaChunk {
  final String mediaId;
  final AggregateType ownerAggregateType;
  final String ownerAggregateId;
  final String contentType;
  final int chunkIndex;
  final int totalChunks;
  final int totalBytes;
  final String sha256Chunk;
  final String sha256Full;
  final String dataBase64;
  final String originDeviceId;
  final String actorId;

  const MediaChunk({
    required this.mediaId,
    required this.ownerAggregateType,
    required this.ownerAggregateId,
    required this.contentType,
    required this.chunkIndex,
    required this.totalChunks,
    required this.totalBytes,
    required this.sha256Chunk,
    required this.sha256Full,
    required this.dataBase64,
    required this.originDeviceId,
    required this.actorId,
  });
}
