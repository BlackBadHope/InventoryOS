import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import 'sync_transport.dart';

@immutable
final class PeerSyncResult {
  final SyncHandshakeResponse handshake;
  final int pulledEventsCount;
  final List<SyncOperationOutcome> pushOutcomes;
  final int localRevision;
  final int remoteRevision;

  PeerSyncResult({
    required this.handshake,
    required this.pulledEventsCount,
    required List<SyncOperationOutcome> pushOutcomes,
    required this.localRevision,
    required this.remoteRevision,
  }) : pushOutcomes = List<SyncOperationOutcome>.unmodifiable(pushOutcomes);
}

@immutable
final class OfflineReconciliationResult {
  final List<SyncPushOperation> orderedOperations;
  final List<SyncOperationOutcome> outcomes;
  final List<Task> conflictTasks;

  OfflineReconciliationResult({
    required List<SyncPushOperation> orderedOperations,
    required List<SyncOperationOutcome> outcomes,
    required List<Task> conflictTasks,
  })  : orderedOperations = List<SyncPushOperation>.unmodifiable(orderedOperations),
        outcomes = List<SyncOperationOutcome>.unmodifiable(outcomes),
        conflictTasks = List<Task>.unmodifiable(conflictTasks);
}

final class _MediaAssemblyBuffer {
  final String mediaId;
  final int totalChunks;
  final int totalBytes;
  final String sha256Full;
  final Map<int, Uint8List> chunks = <int, Uint8List>{};

  _MediaAssemblyBuffer({
    required this.mediaId,
    required this.totalChunks,
    required this.totalBytes,
    required this.sha256Full,
  });
}

/// High-level causal offline-first Sync Engine wrapping [InventoryEngine], [ReceiptStore],
/// [DeviceAuthProvider], and core [SyncEngine] with pluggable [SyncTransport] support,
/// incoming envelope verification, media chunk integrity, and deterministic multi-device
/// offline conflict reconciliation (reserve / move / POS sale -> winner + `sync_conflict` Task).
final class CausalSyncEngine {
  final InventoryEngine engine;
  final ReceiptStore receiptStore;
  final DeviceAuthProvider authProvider;
  final String deviceId;
  final SyncEngine _coreSync;

  final Map<String, _MediaAssemblyBuffer> _pendingMedia = <String, _MediaAssemblyBuffer>{};
  final Map<String, Uint8List> _completedMedia = <String, Uint8List>{};

  CausalSyncEngine({
    required this.engine,
    required this.receiptStore,
    required this.authProvider,
    required this.deviceId,
  }) : _coreSync = SyncEngine(
          engine: engine,
          receipts: receiptStore,
          authProvider: authProvider,
          serverDeviceId: deviceId,
        );

  Uint8List? getCompletedMedia(String mediaId) => _completedMedia[mediaId];

  // ---------------------------------------------------------------------------
  // Inbound Server / Peer Handlers
  // ---------------------------------------------------------------------------

  Future<SyncHandshakeResponse> handleHandshake(SyncHandshakeRequest request) =>
      _coreSync.handshake(request);

  Future<SyncPullResponse> handlePull(
    SyncPullRequest request, {
    required String authToken,
  }) =>
      _coreSync.pull(request, authToken: authToken);

  Future<SyncPushResponse> handlePush(
    SyncPushRequest request, {
    required String authToken,
  }) async {
    // Authenticate once upfront for operations handled by extended POS/causal reconciliation
    final session = await authProvider.authenticate(
      deviceId: request.deviceId,
      authToken: authToken,
    );
    assertDomain(session != null, 'UNAUTHORIZED', 'Unauthenticated device: ${request.deviceId}');
    final user = engine.state.users[session!.actorId];
    assertDomain(user != null, 'UNAUTHORIZED', 'Unknown user: ${session.actorId}');
    assertDomain(user!.status == UserStatus.active, 'USER_SUSPENDED', 'User ${session.actorId} is suspended');
    if (request.actorId != null &&
        request.actorId!.trim().isNotEmpty &&
        request.actorId!.trim() != session.actorId) {
      throw DomainError(
        'ACTOR_MISMATCH',
        'Claimed actor "${request.actorId}" does not match authenticated session "${session.actorId}"',
      );
    }

    // Separate POS atomic quick-sale operations so they work seamlessly alongside core SyncEngine ops
    final outcomes = <SyncOperationOutcome>[];
    for (final op in request.operations) {
      if (op.type == 'pos_quick_sale') {
        final singleOutcome = await _handlePosQuickSale(session, op);
        outcomes.add(singleOutcome);
      } else {
        final resp = await _coreSync.push(
          SyncPushRequest(
            deviceId: request.deviceId,
            actorId: request.actorId,
            clientHlc: request.clientHlc,
            operations: <SyncPushOperation>[op],
          ),
          authToken: authToken,
        );
        for (final outcome in resp.outcomes) {
          final isDepletedSourceConflict =
              outcome.status == SyncOutcomeStatus.rejected &&
              (outcome.errorCode == 'SOURCE_PLACEMENT_NOT_FOUND' ||
                  outcome.errorCode == 'ITEM_NOT_PLACED') &&
              op.baseRevision < engine.currentRevision;
          if (isDepletedSourceConflict) {
            final task = await engine.recordSyncConflictTask(
              ctx: RequestContext(actorId: session.actorId, deviceId: deviceId),
              title: 'Sync conflict on ${op.type}',
              description:
                  'Concurrent stock depletion (${outcome.errorCode}): ${outcome.errorMessage ?? ''}',
              relatedItemId: op.payload['itemId'] as String?,
              relatedNodeId: (op.payload['fromNodeId'] ?? op.payload['nodeId']) as String?,
              metadata: <String, Object?>{
                'originDeviceId': session.deviceId,
                'idempotencyKey': op.idempotencyKey,
                'baseRevision': op.baseRevision,
                'clientHlc': op.clientHlc.toCanonicalString(),
              },
              remoteHlc: op.clientHlc,
            );
            outcomes.add(
              SyncOperationOutcome(
                status: SyncOutcomeStatus.conflict,
                idempotencyKey: outcome.idempotencyKey,
                receiptKey: outcome.receiptKey,
                type: outcome.type,
                errorCode: outcome.errorCode,
                errorMessage: outcome.errorMessage,
                conflict: ConflictReceipt(
                  receiptKey: outcome.receiptKey,
                  deviceId: session.deviceId,
                  idempotencyKey: outcome.idempotencyKey,
                  conflictType: SyncConflictType.insufficientStockConflict,
                  originalReceiptPreserved: false,
                  conflictTaskId: task.id,
                  targetEntityId: op.targetEntityId ?? op.payload['itemId'] as String?,
                  clientBaseRevision: op.baseRevision,
                  serverRevision: engine.currentRevision,
                  message: outcome.errorMessage ?? 'Source stock depleted by concurrent operation',
                  recordedAt: engine.clock.nowUtc().toIso8601String(),
                ),
              ),
            );
          } else {
            outcomes.add(outcome);
          }
        }
      }
    }

    return SyncPushResponse(
      serverRevision: engine.currentRevision,
      serverHlc: engine.currentHlc,
      headHash: engine.headHash,
      outcomes: outcomes,
    );
  }

  Future<MediaChunkAck> handleMediaChunk(
    MediaChunk chunk, {
    required String authToken,
  }) async {
    final session = await authProvider.authenticate(
      deviceId: chunk.originDeviceId,
      authToken: authToken,
    );
    assertDomain(session != null, 'UNAUTHORIZED', 'Unauthenticated device: ${chunk.originDeviceId}');
    assertDomain(
      chunk.actorId == session!.actorId,
      'ACTOR_MISMATCH',
      'Media chunk actorId "${chunk.actorId}" does not match authenticated "${session.actorId}"',
    );
    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    engine.authorize(ctx, Permissions.syncPush, allowBootstrap: false);

    assertDomain(
      chunk.chunkIndex >= 0 && chunk.chunkIndex < chunk.totalChunks,
      'INVALID_MEDIA_CHUNK_INDEX',
      'Chunk index ${chunk.chunkIndex} out of bounds for totalChunks ${chunk.totalChunks}',
    );
    final bytes = base64Decode(chunk.dataBase64);
    final chunkHash = crypto.sha256.convert(bytes).toString();
    assertDomain(
      chunkHash == chunk.sha256Chunk,
      'MEDIA_CHUNK_HASH_MISMATCH',
      'Chunk SHA-256 verification failed for ${chunk.mediaId}#${chunk.chunkIndex}',
    );

    final buf = _pendingMedia.putIfAbsent(
      chunk.mediaId,
      () => _MediaAssemblyBuffer(
        mediaId: chunk.mediaId,
        totalChunks: chunk.totalChunks,
        totalBytes: chunk.totalBytes,
        sha256Full: chunk.sha256Full,
      ),
    );
    buf.chunks[chunk.chunkIndex] = bytes;

    if (buf.chunks.length == buf.totalChunks) {
      final builder = BytesBuilder(copy: false);
      for (var i = 0; i < buf.totalChunks; i++) {
        builder.add(buf.chunks[i]!);
      }
      final full = builder.takeBytes();
      final fullHash = crypto.sha256.convert(full).toString();
      _pendingMedia.remove(chunk.mediaId);
      assertDomain(
        full.length == buf.totalBytes && fullHash == buf.sha256Full,
        'MEDIA_FULL_HASH_MISMATCH',
        'Reassembled media ${chunk.mediaId} failed size/SHA-256 verification',
      );
      _completedMedia[chunk.mediaId] = full;
      return MediaChunkAck(
        mediaId: chunk.mediaId,
        chunkIndex: chunk.chunkIndex,
        accepted: true,
        completed: true,
      );
    }

    return MediaChunkAck(
      mediaId: chunk.mediaId,
      chunkIndex: chunk.chunkIndex,
      accepted: true,
      completed: false,
    );
  }

  // ---------------------------------------------------------------------------
  // Outbound Client Sync (Handshake -> Verified Pull -> Authenticated Push)
  // ---------------------------------------------------------------------------

  Future<PeerSyncResult> syncWithTransport(
    SyncTransport transport, {
    required String authToken,
    required String actorId,
    List<SyncPushOperation> pendingOperations = const <SyncPushOperation>[],
    int pullBatchSize = 200,
    bool strictActorMode = true,
  }) async {
    final hs = await transport.handshake(SyncHandshakeRequest(
      deviceId: deviceId,
      authToken: authToken,
      clientHlc: engine.currentHlc,
      lastKnownRevision: engine.currentRevision,
      capabilities: const <String>['sync-v1', 'hlc', 'hash-chain', 'media-chunk'],
    ));
    engine.receiveRemoteHlc(hs.serverHlc);

    // 1. Pull authoritative deltas after local revision, verifying every envelope before append
    var pulledTotal = 0;
    var cursor = engine.currentRevision;
    var hasMore = true;
    while (hasMore) {
      final pullResp = await transport.pull(
        SyncPullRequest(
          deviceId: deviceId,
          actorId: actorId,
          sinceRevision: cursor,
          sinceHlc: engine.currentHlc,
          limit: pullBatchSize,
        ),
        authToken: authToken,
      );
      if (pullResp.events.isNotEmpty) {
        await _verifyAndApplyPulledEvents(
          pullResp.events,
          strictActorMode: strictActorMode,
        );
        pulledTotal += pullResp.events.length;
        cursor = pullResp.events.last.revision;
      }
      hasMore = pullResp.hasMore && pullResp.events.isNotEmpty;
    }

    // 2. Push local pending operations
    var outcomes = const <SyncOperationOutcome>[];
    var remoteRev = hs.serverRevision;
    if (pendingOperations.isNotEmpty) {
      final pushResp = await transport.push(
        SyncPushRequest(
          deviceId: deviceId,
          actorId: actorId,
          clientHlc: engine.currentHlc,
          operations: pendingOperations,
        ),
        authToken: authToken,
      );
      outcomes = pushResp.outcomes;
      remoteRev = pushResp.serverRevision;

      // 3. Pull back newly committed events (including any conflict tasks) so local DB converges
      var postCursor = engine.currentRevision;
      var postMore = remoteRev > postCursor;
      while (postMore) {
        final followPull = await transport.pull(
          SyncPullRequest(
            deviceId: deviceId,
            actorId: actorId,
            sinceRevision: postCursor,
            limit: pullBatchSize,
          ),
          authToken: authToken,
        );
        if (followPull.events.isNotEmpty) {
          await _verifyAndApplyPulledEvents(
            followPull.events,
            strictActorMode: strictActorMode,
          );
          pulledTotal += followPull.events.length;
          postCursor = followPull.events.last.revision;
        }
        postMore = followPull.hasMore && followPull.events.isNotEmpty;
      }
    }

    return PeerSyncResult(
      handshake: hs,
      pulledEventsCount: pulledTotal,
      pushOutcomes: outcomes,
      localRevision: engine.currentRevision,
      remoteRevision: remoteRev,
    );
  }

  /// Deterministically orders competing offline operations from multiple devices by total HLC order
  /// `(clientHlc, originDeviceId, idempotencyKey)`, applies the deterministic winner, preserves
  /// stock invariants, and creates `sync_conflict` tasks with full audit trail for losing conflicts.
  Future<OfflineReconciliationResult> reconcileOfflineOperations(
    List<SyncPushOperation> competingOperations, {
    required Map<String, String> authTokensByDevice,
  }) async {
    final sorted = List<SyncPushOperation>.of(competingOperations)
      ..sort((a, b) {
        final hlcCmp = a.clientHlc.compareTo(b.clientHlc);
        if (hlcCmp != 0) return hlcCmp;
        final devCmp = a.originDeviceId.compareTo(b.originDeviceId);
        if (devCmp != 0) return devCmp;
        return a.idempotencyKey.compareTo(b.idempotencyKey);
      });

    final outcomes = <SyncOperationOutcome>[];
    final conflictTasks = <Task>[];

    for (final op in sorted) {
      final token = authTokensByDevice[op.originDeviceId];
      assertDomain(
        token != null && token.isNotEmpty,
        'UNAUTHORIZED',
        'Missing auth token for device ${op.originDeviceId}',
      );
      final resp = await handlePush(
        SyncPushRequest(
          deviceId: op.originDeviceId,
          actorId: op.actorId,
          clientHlc: op.clientHlc,
          operations: <SyncPushOperation>[op],
        ),
        authToken: token!,
      );
      for (final outcome in resp.outcomes) {
        outcomes.add(outcome);
        final taskId = outcome.conflict?.conflictTaskId;
        if (taskId != null && engine.state.tasks.containsKey(taskId)) {
          conflictTasks.add(engine.state.tasks[taskId]!);
        }
      }
    }

    return OfflineReconciliationResult(
      orderedOperations: sorted,
      outcomes: outcomes,
      conflictTasks: conflictTasks,
    );
  }

  Future<void> _verifyAndApplyPulledEvents(
    List<EventEnvelope> incoming, {
    required bool strictActorMode,
  }) async {
    final existing = await engine.eventStore.readAll();
    final combined = <EventEnvelope>[...existing, ...incoming];
    final replayed = InventoryState.replay(combined);
    final issues = await IntegrityValidator.validate(
      eventLog: combined,
      state: replayed,
      verifier: engine.signer,
      strictActorMode: strictActorMode,
    );
    if (issues.isNotEmpty) {
      final summary = issues.map((i) => '${i.code}: ${i.message}').join('; ');
      throw DomainError('PULLED_EVENTS_INTEGRITY_FAILED', 'Rejected remote events: $summary');
    }
    await engine.eventStore.appendBatch(
      incoming,
      expectedBaseRevision: engine.currentRevision,
    );
    await engine.rebuildFromStore();
  }

  /// Atomic offline POS quick-sale sync operation: enforces RBAC (`sync:push` + `pos:sell`),
  /// collision-resistant immutable receipts, and detects concurrent stock depletion conflicts
  /// (creating a `sync_conflict` Task without privilege escalation).
  Future<SyncOperationOutcome> _handlePosQuickSale(
    AuthenticatedDeviceSession session,
    SyncPushOperation op,
  ) async {
    final rk = CollisionResistantKey.receiptKey(
      deviceId: session.deviceId,
      idempotencyKey: op.idempotencyKey,
    );
    if (op.originDeviceId != session.deviceId) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: 'DEVICE_SPOOFING_REJECTED',
        errorMessage: 'Operation originDeviceId does not match authenticated device',
      );
    }
    final opActor = op.actorId?.trim();
    if (opActor == null || opActor.isEmpty) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: 'ACTOR_REQUIRED',
        errorMessage: 'POS sync operations cannot be actorless',
      );
    }
    if (opActor != session.actorId) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: 'ACTOR_MISMATCH',
        errorMessage: 'Operation actorId does not match authenticated session',
      );
    }

    final opCtx = RequestContext(
      actorId: session.actorId,
      deviceId: session.deviceId,
      idempotencyKey: op.idempotencyKey,
      baseRevision: op.baseRevision,
      expectedEntityVersion: op.expectedEntityVersion,
    );
    // Enforce RBAC BEFORE any idempotency/conflict processing (zero privilege escalation!)
    try {
      engine.authorize(opCtx, Permissions.syncPush, allowBootstrap: false);
      engine.authorize(opCtx, Permissions.posSell, allowBootstrap: false);
    } on DomainError catch (err) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: err.code,
        errorMessage: err.message,
      );
    }
    engine.receiveRemoteHlc(op.clientHlc);

    final reqHash = op.canonicalRequestHash();
    final existing = await receiptStore.getByKey(rk);
    if (existing != null) {
      final ok = await existing.verifyIntegrity(engine.signer);
      if (!ok) {
        return SyncOperationOutcome(
          status: SyncOutcomeStatus.rejected,
          idempotencyKey: op.idempotencyKey,
          receiptKey: rk,
          type: op.type,
          errorCode: 'RECEIPT_TAMPER_DETECTED',
          errorMessage: 'Stored receipt failed signature verification',
        );
      }
      if (existing.requestHash == reqHash) {
        return SyncOperationOutcome(
          status: SyncOutcomeStatus.replayed,
          idempotencyKey: op.idempotencyKey,
          receiptKey: rk,
          type: op.type,
          revision: existing.revision,
          result: existing.response,
        );
      }
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.conflict,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: 'IDEMPOTENCY_CONFLICT',
        errorMessage: 'Idempotency key reused with conflicting payload; original receipt preserved',
        conflict: ConflictReceipt(
          receiptKey: rk,
          deviceId: session.deviceId,
          idempotencyKey: op.idempotencyKey,
          conflictType: SyncConflictType.idempotencyPayloadMismatch,
          originalReceiptPreserved: true,
          clientBaseRevision: op.baseRevision,
          serverRevision: engine.currentRevision,
          message: 'Conflicting POS sale payload for idempotency key "${op.idempotencyKey}"',
          recordedAt: engine.clock.nowUtc().toIso8601String(),
        ),
      );
    }

    final p = op.payload;
    final shiftId = p['shiftId'] as String;
    final itemId = p['itemId'] as String;
    final nodeId = p['nodeId'] as String;
    final quantity = (p['quantity'] as num).toDouble();
    final unitPriceMinor = p['unitPriceMinor'] as int;
    final PaymentMethod paymentMethod;
    try {
      paymentMethod = PaymentMethod.parse(p['paymentMethod'] as String? ?? 'cash');
    } on DomainError catch (err) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: err.code,
        errorMessage: err.message,
      );
    }

    // Pre-validate shift, node, item existence, quantity, and price BEFORE any write
    // so a failing pos_quick_sale never leaves an orphaned draft sale or payment.
    final shift = engine.state.posShifts[shiftId];
    if (shift == null || shift.status != PosShiftStatus.open) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: shift == null ? 'SHIFT_NOT_FOUND' : 'SHIFT_NOT_OPEN',
        errorMessage: shift == null ? 'POS shift not found: $shiftId' : 'POS shift is not open: $shiftId',
      );
    }
    final node = engine.state.nodes[nodeId];
    if (node == null || node.deleted) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: node == null ? 'NODE_NOT_FOUND' : 'NODE_DELETED',
        errorMessage: node == null ? 'Storage node not found: $nodeId' : 'Storage node is in trash: $nodeId',
      );
    }
    final item = engine.state.items[itemId];
    if (item == null || item.deleted) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: item == null ? 'ITEM_NOT_FOUND' : 'ITEM_DELETED',
        errorMessage: item == null ? 'Item not found: $itemId' : 'Item is in trash: $itemId',
      );
    }
    if (quantity <= 0 || unitPriceMinor <= 0) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: quantity <= 0 ? 'INVALID_QUANTITY' : 'INVALID_AMOUNT',
        errorMessage: quantity <= 0 ? 'Sale quantity must be positive' : 'Unit price must be positive',
      );
    }

    // Check causal version conflict or stock conflict BEFORE creating a draft sale
    final actualVer = op.targetEntityId == null ? null : engine.state.entityVersionFor(op.targetEntityId!);
    final isVersionConflict = op.expectedEntityVersion != null &&
        actualVer != null &&
        actualVer != op.expectedEntityVersion;

    final activeAtNode = engine.state.placements.values
        .where((pl) => pl.itemId == itemId && pl.nodeId == nodeId && pl.isActive)
        .fold<double>(0, (sum, pl) => sum + pl.quantity);
    final reservedAtNode = engine.state.activeReservedQuantity(itemId, nodeId);
    final availableAtNode = activeAtNode - reservedAtNode;
    final isStockConflict = (availableAtNode < quantity) && op.baseRevision < engine.currentRevision;

    if (isVersionConflict || isStockConflict) {
      final task = await engine.recordSyncConflictTask(
        ctx: RequestContext(actorId: session.actorId, deviceId: deviceId),
        title: 'Sync conflict on pos_quick_sale',
        description: isVersionConflict
            ? 'Concurrent POS sale version conflict on ${op.targetEntityId}: expected v${op.expectedEntityVersion}, actual v$actualVer'
            : 'Concurrent POS sale stock conflict on $itemId@$nodeId: requested $quantity, available $availableAtNode',
        relatedItemId: itemId,
        relatedNodeId: nodeId,
        metadata: <String, Object?>{
          'originDeviceId': session.deviceId,
          'idempotencyKey': op.idempotencyKey,
          'baseRevision': op.baseRevision,
          'clientHlc': op.clientHlc.toCanonicalString(),
        },
        remoteHlc: op.clientHlc,
      );
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.conflict,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: isVersionConflict ? 'CAUSAL_CONFLICT' : 'INSUFFICIENT_AVAILABLE_QUANTITY',
        errorMessage: isVersionConflict
            ? 'Concurrent modification on ${op.targetEntityId} blocked offline POS sale'
            : 'Insufficient available stock ($availableAtNode < $quantity) for concurrent offline POS sale',
        conflict: ConflictReceipt(
          receiptKey: rk,
          deviceId: session.deviceId,
          idempotencyKey: op.idempotencyKey,
          conflictType: isVersionConflict
              ? SyncConflictType.causalVersionConflict
              : SyncConflictType.insufficientStockConflict,
          originalReceiptPreserved: false,
          conflictTaskId: task.id,
          targetEntityId: op.targetEntityId ?? itemId,
          expectedEntityVersion: op.expectedEntityVersion,
          actualEntityVersion: actualVer,
          clientBaseRevision: op.baseRevision,
          serverRevision: engine.currentRevision,
          message: 'Concurrent offline POS sale conflict resolved deterministically',
          recordedAt: engine.clock.nowUtc().toIso8601String(),
        ),
      );
    }

    if (item.status != ItemStatus.active || availableAtNode < quantity) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: item.status != ItemStatus.active ? 'ITEM_NOT_ACTIVE' : 'INSUFFICIENT_STOCK',
        errorMessage: item.status != ItemStatus.active
            ? 'Item is not active: $itemId (${item.status.name})'
            : 'Insufficient available stock ($availableAtNode < $quantity) for POS sale',
      );
    }

    try {
      final sale = await engine.createSale(ctx: opCtx, shiftId: shiftId);
      final withLine = await engine.addSaleItem(
        ctx: opCtx,
        saleId: sale.id,
        itemId: itemId,
        nodeId: nodeId,
        quantity: quantity,
        unitPriceMinor: unitPriceMinor,
      );
      await engine.authorizeAndCapturePayment(
        ctx: opCtx,
        saleId: withLine.id,
        method: paymentMethod,
        amountMinor: withLine.totalMinor,
      );
      final completion = await engine.completeSale(
        ctx: opCtx,
        saleId: withLine.id,
      );
      final resultMap = <String, Object?>{
        'saleId': completion.sale.id,
        'totalMinor': completion.sale.totalMinor,
        'fiscalReceiptId': completion.fiscalReceipt?.id,
      };
      final receipt = await OperationReceipt.seal(
        deviceId: session.deviceId,
        idempotencyKey: op.idempotencyKey,
        operationType: op.type,
        requestHash: reqHash,
        revision: engine.currentRevision,
        response: resultMap,
        createdAt: engine.clock.nowUtc().toIso8601String(),
        signer: engine.signer,
      );
      await receiptStore.saveIfAbsent(receipt);
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.applied,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        revision: engine.currentRevision,
        result: resultMap,
      );
    } on DomainError catch (err) {
      return SyncOperationOutcome(
        status: SyncOutcomeStatus.rejected,
        idempotencyKey: op.idempotencyKey,
        receiptKey: rk,
        type: op.type,
        errorCode: err.code,
        errorMessage: err.message,
      );
    }
  }
}
