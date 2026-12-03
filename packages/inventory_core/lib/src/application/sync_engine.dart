import '../contracts/crypto.dart';
import '../contracts/sync_protocol.dart';
import '../domain/entities/item_type.dart';
import '../domain/entities/object_code.dart';
import '../domain/entities/pos_entities.dart';
import '../domain/entities/relation.dart';
import '../domain/entities/rule.dart';
import '../domain/entities/storage_node.dart';
import '../domain/entities/task.dart';
import '../domain/entities/user.dart';
import '../domain/errors.dart';
import '../domain/permissions.dart';
import 'inventory_engine.dart';
import 'ports.dart';

/// Offline-first causal SyncEngine closing:
/// - High-Risk Gap #1 (HLC + baseRevision/entityVersion causal conflict detection -> sync_conflict Task)
/// - High-Risk Gap #2 (authenticated device/actor boundary)
/// - Security Gap #2 (rejects actorless, viewer, suspended users in push)
/// - Security Gap #5 (conflicting idempotency key NEVER overwrites original success receipt)
/// - Security Gap #6 (collision-resistant receipt keys bound to authenticated deviceId)
final class SyncEngine {
  final InventoryEngine engine;
  final ReceiptStore receipts;
  final DeviceAuthProvider authProvider;
  final String serverDeviceId;

  const SyncEngine({
    required this.engine,
    required this.receipts,
    required this.authProvider,
    this.serverDeviceId = 'inventoryos-server',
  });

  /// Authenticates device + binds session to actorId and merges client HLC.
  Future<SyncHandshakeResponse> handshake(SyncHandshakeRequest request) async {
    assertDomain(request.protocolVersion == 'sync-v1', 'UNSUPPORTED_PROTOCOL', 'Expected sync-v1');
    final session = await authProvider.authenticate(
      deviceId: request.deviceId,
      authToken: request.authToken,
    );
    assertDomain(session != null, 'UNAUTHORIZED', 'Invalid device credentials for ${request.deviceId}');
    final user = engine.state.users[session!.actorId];
    assertDomain(user != null, 'UNAUTHORIZED', 'Bound actor ${session.actorId} not found');
    assertDomain(user!.status == UserStatus.active, 'USER_SUSPENDED', 'Bound actor ${session.actorId} is suspended');

    final mergedHlc = engine.receiveRemoteHlc(request.clientHlc);
    return SyncHandshakeResponse(
      serverDeviceId: serverDeviceId,
      authenticatedDeviceId: session.deviceId,
      authenticatedActorId: session.actorId,
      serverHlc: mergedHlc,
      serverRevision: engine.currentRevision,
      headHash: engine.headHash,
      capabilities: const <String>['sync-v1', 'hlc', 'hash-chain', 'media-chunk'],
    );
  }

  /// Pulls authoritative signed EventEnvelopes after [request.sinceRevision]. Requires `sync:read`.
  Future<SyncPullResponse> pull(
    SyncPullRequest request, {
    required String authToken,
  }) async {
    final session = await _authenticateDevice(request.deviceId, authToken, request.actorId);
    final ctx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    engine.authorize(ctx, Permissions.syncRead, allowBootstrap: false);

    final fetched = await engine.eventStore.readAfterRevision(
      request.sinceRevision,
      limit: request.limit + 1,
    );
    final hasMore = fetched.length > request.limit;
    final page = hasMore ? fetched.sublist(0, request.limit) : fetched;

    return SyncPullResponse(
      serverRevision: engine.currentRevision,
      serverHlc: engine.currentHlc,
      headHash: engine.headHash,
      hasMore: hasMore,
      events: page,
    );
  }

  /// Pushes offline operations with strict actor auth, collision-resistant idempotency,
  /// and HLC + entityVersion causal conflict detection.
  Future<SyncPushResponse> push(
    SyncPushRequest request, {
    required String authToken,
  }) async {
    final session = await _authenticateDevice(request.deviceId, authToken, request.actorId);
    final batchCtx = RequestContext(actorId: session.actorId, deviceId: session.deviceId);
    engine.authorize(batchCtx, Permissions.syncPush, allowBootstrap: false);
    engine.receiveRemoteHlc(request.clientHlc);

    final outcomes = <SyncOperationOutcome>[];
    for (final op in request.operations) {
      // Every operation MUST carry an actor matching authenticated session and matching originDeviceId
      if (op.originDeviceId != session.deviceId) {
        final rk = CollisionResistantKey.receiptKey(
          deviceId: session.deviceId,
          idempotencyKey: op.idempotencyKey,
        );
        outcomes.add(SyncOperationOutcome(
          status: SyncOutcomeStatus.rejected,
          idempotencyKey: op.idempotencyKey,
          receiptKey: rk,
          type: op.type,
          errorCode: 'DEVICE_SPOOFING_REJECTED',
          errorMessage: 'Operation originDeviceId "${op.originDeviceId}" does not match authenticated "${session.deviceId}"',
        ));
        continue;
      }

      final opActor = op.actorId?.trim();
      final rk = CollisionResistantKey.receiptKey(
        deviceId: session.deviceId,
        idempotencyKey: op.idempotencyKey,
      );

      if (opActor == null || opActor.isEmpty) {
        outcomes.add(SyncOperationOutcome(
          status: SyncOutcomeStatus.rejected,
          idempotencyKey: op.idempotencyKey,
          receiptKey: rk,
          type: op.type,
          errorCode: 'ACTOR_REQUIRED',
          errorMessage: 'Sync push operations cannot be actorless',
        ));
        continue;
      }

      if (opActor != session.actorId) {
        outcomes.add(SyncOperationOutcome(
          status: SyncOutcomeStatus.rejected,
          idempotencyKey: op.idempotencyKey,
          receiptKey: rk,
          type: op.type,
          errorCode: 'ACTOR_MISMATCH',
          errorMessage: 'Operation actorId "$opActor" does not match authenticated session "${session.actorId}"',
        ));
        continue;
      }

      // Check existing idempotency receipt FIRST (Gap #5: NEVER overwrite on conflict!)
      final reqHash = op.canonicalRequestHash();
      final existingReceipt = await receipts.getByKey(rk);
      if (existingReceipt != null) {
        final intact = await existingReceipt.verifyIntegrity(engine.signer);
        if (!intact) {
          outcomes.add(SyncOperationOutcome(
            status: SyncOutcomeStatus.rejected,
            idempotencyKey: op.idempotencyKey,
            receiptKey: rk,
            type: op.type,
            errorCode: 'RECEIPT_TAMPER_DETECTED',
            errorMessage: 'Stored receipt failed signature verification',
          ));
          continue;
        }
        if (existingReceipt.requestHash == reqHash) {
          outcomes.add(SyncOperationOutcome(
            status: SyncOutcomeStatus.replayed,
            idempotencyKey: op.idempotencyKey,
            receiptKey: rk,
            type: op.type,
            revision: existingReceipt.revision,
            result: existingReceipt.response,
          ));
          continue;
        }
        // Payload mismatch: preserve original receipt untouched!
        outcomes.add(SyncOperationOutcome(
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
            message: 'Conflicting payload for idempotency key "${op.idempotencyKey}"',
            recordedAt: engine.clock.nowUtc().toIso8601String(),
          ),
        ));
        continue;
      }

      // Enforce op-level RBAC BEFORE causal conflict detection or conflict task creation
      final requiredPerms = _requiredPermissionsForOperation(op);
      if (requiredPerms == null) {
        outcomes.add(SyncOperationOutcome(
          status: SyncOutcomeStatus.rejected,
          idempotencyKey: op.idempotencyKey,
          receiptKey: rk,
          type: op.type,
          errorCode: 'UNSUPPORTED_SYNC_OPERATION',
          errorMessage: 'Unsupported sync operation type: ${op.type}',
        ));
        continue;
      }

      final opCtx = RequestContext(
        actorId: session.actorId,
        deviceId: session.deviceId,
        idempotencyKey: op.idempotencyKey,
        baseRevision: op.baseRevision,
        expectedEntityVersion: op.expectedEntityVersion,
      );

      try {
        for (final perm in requiredPerms) {
          engine.authorize(opCtx, perm, allowBootstrap: false);
        }
        engine.receiveRemoteHlc(op.clientHlc);
      } on DomainError catch (err) {
        outcomes.add(SyncOperationOutcome(
          status: SyncOutcomeStatus.rejected,
          idempotencyKey: op.idempotencyKey,
          receiptKey: rk,
          type: op.type,
          errorCode: err.code,
          errorMessage: err.message,
        ));
        continue;
      }

      // Causal conflict detection via targetEntityId + expectedEntityVersion (High-Risk Gap #1)
      if (op.targetEntityId != null && op.expectedEntityVersion != null) {
        final actualVer = engine.state.entityVersionFor(op.targetEntityId!);
        if (actualVer != null && actualVer != op.expectedEntityVersion) {
          final task = await _recordSyncConflictTask(
            actorId: session.actorId,
            deviceId: session.deviceId,
            op: op,
            conflictReason:
                'Causal version conflict on ${op.targetEntityId}: expected v${op.expectedEntityVersion}, actual v$actualVer (baseRev=${op.baseRevision}, serverRev=${engine.currentRevision})',
          );
          outcomes.add(SyncOperationOutcome(
            status: SyncOutcomeStatus.conflict,
            idempotencyKey: op.idempotencyKey,
            receiptKey: rk,
            type: op.type,
            errorCode: 'CAUSAL_CONFLICT',
            errorMessage: 'Entity ${op.targetEntityId} modified concurrently',
            conflict: ConflictReceipt(
              receiptKey: rk,
              deviceId: session.deviceId,
              idempotencyKey: op.idempotencyKey,
              conflictType: SyncConflictType.causalVersionConflict,
              originalReceiptPreserved: false,
              conflictTaskId: task?.id,
              targetEntityId: op.targetEntityId,
              expectedEntityVersion: op.expectedEntityVersion,
              actualEntityVersion: actualVer,
              clientBaseRevision: op.baseRevision,
              serverRevision: engine.currentRevision,
              message: 'Concurrent modification detected via entityVersion/HLC',
              recordedAt: engine.clock.nowUtc().toIso8601String(),
            ),
          ));
          continue;
        }
      }

      // Execute operation through authoritative InventoryEngine (enforces RBAC & domain invariants)
      try {
        final result = await _dispatchOperation(opCtx, op);
        final receipt = await OperationReceipt.seal(
          deviceId: session.deviceId,
          idempotencyKey: op.idempotencyKey,
          operationType: op.type,
          requestHash: reqHash,
          revision: engine.currentRevision,
          response: result,
          createdAt: engine.clock.nowUtc().toIso8601String(),
          signer: engine.signer,
        );
        await receipts.saveIfAbsent(receipt);
        outcomes.add(SyncOperationOutcome(
          status: SyncOutcomeStatus.applied,
          idempotencyKey: op.idempotencyKey,
          receiptKey: rk,
          type: op.type,
          revision: engine.currentRevision,
          result: result,
        ));
      } on DomainError catch (err) {
        final isStockConflict = (err.code == 'INSUFFICIENT_AVAILABLE_QUANTITY' ||
                err.code == 'INSUFFICIENT_PLACEMENT_QUANTITY' ||
                err.code == 'INSUFFICIENT_STOCK' ||
                err.code == 'ITEM_ALREADY_AT_NODE') &&
            op.baseRevision < engine.currentRevision;
        if (isStockConflict) {
          final task = await _recordSyncConflictTask(
            actorId: session.actorId,
            deviceId: session.deviceId,
            op: op,
            conflictReason: 'Concurrent stock conflict (${err.code}): ${err.message}',
          );
          outcomes.add(SyncOperationOutcome(
            status: SyncOutcomeStatus.conflict,
            idempotencyKey: op.idempotencyKey,
            receiptKey: rk,
            type: op.type,
            errorCode: err.code,
            errorMessage: err.message,
            conflict: ConflictReceipt(
              receiptKey: rk,
              deviceId: session.deviceId,
              idempotencyKey: op.idempotencyKey,
              conflictType: SyncConflictType.insufficientStockConflict,
              originalReceiptPreserved: false,
              conflictTaskId: task?.id,
              targetEntityId: op.targetEntityId ?? op.payload['itemId'] as String?,
              clientBaseRevision: op.baseRevision,
              serverRevision: engine.currentRevision,
              message: err.message,
              recordedAt: engine.clock.nowUtc().toIso8601String(),
            ),
          ));
        } else {
          outcomes.add(SyncOperationOutcome(
            status: SyncOutcomeStatus.rejected,
            idempotencyKey: op.idempotencyKey,
            receiptKey: rk,
            type: op.type,
            errorCode: err.code,
            errorMessage: err.message,
          ));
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

  Future<AuthenticatedDeviceSession> _authenticateDevice(
    String deviceId,
    String authToken,
    String? claimedActorId,
  ) async {
    final session = await authProvider.authenticate(deviceId: deviceId, authToken: authToken);
    assertDomain(session != null, 'UNAUTHORIZED', 'Unauthenticated device: $deviceId');
    final user = engine.state.users[session!.actorId];
    assertDomain(user != null, 'UNAUTHORIZED', 'Unknown user: ${session.actorId}');
    assertDomain(user!.status == UserStatus.active, 'USER_SUSPENDED', 'User ${session.actorId} is suspended');
    if (claimedActorId != null && claimedActorId.trim().isNotEmpty && claimedActorId.trim() != session.actorId) {
      throw DomainError(
        'ACTOR_MISMATCH',
        'Claimed actor "$claimedActorId" does not match authenticated session "${session.actorId}"',
      );
    }
    return session;
  }

  List<String>? _requiredPermissionsForOperation(SyncPushOperation op) {
    switch (op.type) {
      case 'create_node':
      case 'create_item_type':
      case 'create_item':
      case 'place_item':
      case 'move_item':
      case 'consume_item':
      case 'count_item':
      case 'reserve_item':
      case 'release_reservation':
      case 'fulfill_reservation':
      case 'create_relation':
        return const <String>[Permissions.inventoryWrite];
      case 'receive_item':
        if (op.payload['resolveTaskId'] != null) {
          return const <String>[Permissions.inventoryWrite, Permissions.tasksManage];
        }
        return const <String>[Permissions.inventoryWrite];
      case 'assign_code':
      case 'revoke_code':
        return const <String>[Permissions.codesManage];
      case 'create_role':
      case 'create_user':
        return const <String>[Permissions.usersManage];
      case 'create_rule':
        return const <String>[Permissions.rulesManage];
      case 'open_shift':
      case 'close_shift':
        return const <String>[Permissions.posShift];
      case 'create_sale':
      case 'add_sale_item':
      case 'remove_sale_item':
      case 'authorize_and_capture_payment':
      case 'complete_sale':
        return const <String>[Permissions.posSell];
      case 'void_sale':
        return const <String>[Permissions.posVoid];
      case 'process_refund':
        return const <String>[Permissions.posRefund];
      default:
        return null;
    }
  }

  Future<Task?> _recordSyncConflictTask({
    required String actorId,
    required String deviceId,
    required SyncPushOperation op,
    required String conflictReason,
  }) async {
    var relatedItemId = op.payload['itemId'] as String?;
    var relatedNodeId = (op.payload['toNodeId'] ?? op.payload['fromNodeId'] ?? op.payload['nodeId']) as String?;
    if ((relatedItemId == null || relatedNodeId == null) && op.payload['saleId'] is String) {
      final sale = engine.state.posSales[op.payload['saleId'] as String];
      if (sale != null && sale.lines.isNotEmpty) {
        relatedItemId ??= sale.lines.first.itemId;
        relatedNodeId ??= sale.lines.first.nodeId;
      }
    }
    return engine.recordSyncConflictTask(
      ctx: RequestContext(actorId: actorId, deviceId: serverDeviceId),
      title: 'Sync conflict on ${op.type}',
      description: conflictReason,
      relatedItemId: relatedItemId,
      relatedNodeId: relatedNodeId,
      metadata: <String, Object?>{
        'originDeviceId': deviceId,
        'idempotencyKey': op.idempotencyKey,
        'baseRevision': op.baseRevision,
        'clientHlc': op.clientHlc.toCanonicalString(),
        'reportingActorId': actorId,
      },
      remoteHlc: op.clientHlc,
    );
  }

  Future<Map<String, Object?>> _dispatchOperation(RequestContext ctx, SyncPushOperation op) async {
    final p = op.payload;
    switch (op.type) {
      case 'create_node':
        final n = await engine.createNode(
          ctx: ctx,
          name: p['name'] as String,
          kind: NodeKind.parse(p['kind'] as String),
          parentId: p['parentId'] as String?,
          explicitId: p['id'] as String?,
        );
        return n.toJson();
      case 'create_item_type':
        final it = await engine.createItemType(
          ctx: ctx,
          sku: p['sku'] as String,
          name: p['name'] as String,
          trackingMode: TrackingMode.parse(p['trackingMode'] as String? ?? 'instance'),
          unit: p['unit'] as String? ?? 'each',
          defaultPriceMinor: p['defaultPriceMinor'] as int?,
          currency: p['currency'] as String?,
          explicitId: p['id'] as String?,
        );
        return it.toJson();
      case 'create_item':
        final item = await engine.createItem(
          ctx: ctx,
          typeId: p['typeId'] as String,
          quantity: (p['quantity'] as num? ?? 1).toDouble(),
          label: p['label'] as String?,
          reason: p['reason'] as String?,
          explicitId: p['id'] as String?,
        );
        return item.toJson();
      case 'place_item':
        final pl = await engine.placeItem(
          ctx: ctx,
          itemId: p['itemId'] as String,
          nodeId: p['nodeId'] as String,
          quantity: (p['quantity'] as num?)?.toDouble(),
          reason: p['reason'] as String?,
        );
        return pl.toJson();
      case 'move_item':
        final pl = await engine.moveItem(
          ctx: ctx,
          itemId: p['itemId'] as String,
          fromNodeId: p['fromNodeId'] as String?,
          toNodeId: p['toNodeId'] as String,
          quantity: (p['quantity'] as num?)?.toDouble(),
          reason: p['reason'] as String?,
        );
        return pl.toJson();
      case 'receive_item':
        final res = await engine.receiveItem(
          ctx: ctx,
          itemId: p['itemId'] as String,
          nodeId: p['nodeId'] as String,
          quantity: (p['quantity'] as num).toDouble(),
          reason: p['reason'] as String?,
          resolveTaskId: p['resolveTaskId'] as String?,
          resolution: p['resolution'] as String?,
        );
        return <String, Object?>{'item': res.item.toJson(), 'placement': res.placement.toJson()};
      case 'consume_item':
        final res = await engine.consumeItem(
          ctx: ctx,
          itemId: p['itemId'] as String,
          fromNodeId: p['fromNodeId'] as String?,
          quantity: (p['quantity'] as num?)?.toDouble(),
          reason: p['reason'] as String?,
        );
        return <String, Object?>{'consumedQuantity': res.consumedQuantity, 'itemStatus': res.itemStatus.name};
      case 'count_item':
        final res = await engine.countItem(
          ctx: ctx,
          itemId: p['itemId'] as String,
          nodeId: p['nodeId'] as String,
          countedQuantity: (p['quantity'] as num).toDouble(),
          applyAdjustment: p['applyAdjustment'] as bool? ?? false,
          reason: p['reason'] as String?,
        );
        return <String, Object?>{'delta': res.delta, 'adjusted': res.adjusted, 'taskId': res.discrepancyTask?.id};
      case 'reserve_item':
        final res = await engine.reserveItem(
          ctx: ctx,
          itemId: p['itemId'] as String,
          fromNodeId: p['fromNodeId'] as String?,
          quantity: (p['quantity'] as num).toDouble(),
          reason: p['reason'] as String,
        );
        return res.reservation.toJson();
      case 'release_reservation':
        final res = await engine.releaseReservation(
          ctx: ctx,
          reservationId: p['reservationId'] as String,
          reason: p['reason'] as String,
        );
        return res.reservation.toJson();
      case 'fulfill_reservation':
        final res = await engine.fulfillReservation(
          ctx: ctx,
          reservationId: p['reservationId'] as String,
          reason: p['reason'] as String,
        );
        return res.reservation.toJson();
      case 'assign_code':
        final c = await engine.assignCode(
          ctx: ctx,
          value: p['value'] as String,
          kind: ObjectCodeKind.parse(p['kind'] as String? ?? 'qr'),
          target: ObjectCodeTarget.fromJson((p['target'] as Map<Object?, Object?>).cast<String, Object?>()),
        );
        return c.toJson();
      case 'revoke_code':
        final c = await engine.revokeCode(
          ctx: ctx,
          codeId: p['codeId'] as String,
          reason: p['reason'] as String,
        );
        return c.toJson();
      case 'create_role':
        final r = await engine.createRole(
          ctx: ctx,
          name: p['name'] as String,
          permissions: (p['permissions'] as List<Object?>).cast<String>(),
        );
        return r.toJson();
      case 'create_user':
        final u = await engine.createUser(
          ctx: ctx,
          displayName: p['displayName'] as String,
          roleIds: (p['roleIds'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
        );
        return u.toJson();
      case 'create_relation':
        final rel = await engine.createRelation(
          ctx: ctx,
          kind: RelationKind.parse(p['kind'] as String),
          fromId: p['fromId'] as String,
          toId: p['toId'] as String,
          label: p['label'] as String?,
        );
        return rel.toJson();
      case 'create_rule':
        final rule = await engine.createRule(
          ctx: ctx,
          name: p['name'] as String,
          kind: RuleKind.parse(p['kind'] as String),
          scopeNodeId: p['scopeNodeId'] as String?,
          expression: p['expression'] as String,
          metadata: (p['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>(),
        );
        return rule.toJson();
      case 'open_shift':
        final shift = await engine.openShift(
          ctx: ctx,
          warehouseNodeId: p['warehouseNodeId'] as String,
          openingCashMinor: p['openingCashMinor'] as int,
          currency: p['currency'] as String,
          explicitId: p['id'] as String?,
        );
        return shift.toJson();
      case 'close_shift':
        final shift = await engine.closeShift(
          ctx: ctx,
          shiftId: p['shiftId'] as String,
          closingCashMinor: p['closingCashMinor'] as int,
          notes: p['notes'] as String?,
        );
        return shift.toJson();
      case 'create_sale':
        final sale = await engine.createSale(
          ctx: ctx,
          shiftId: p['shiftId'] as String,
          customerRef: p['customerRef'] as String?,
          explicitId: p['id'] as String?,
        );
        return sale.toJson();
      case 'add_sale_item':
        final sale = await engine.addSaleItem(
          ctx: ctx,
          saleId: p['saleId'] as String,
          itemId: p['itemId'] as String,
          nodeId: p['nodeId'] as String,
          quantity: (p['quantity'] as num).toDouble(),
          unitPriceMinor: p['unitPriceMinor'] as int,
          taxMinor: p['taxMinor'] as int? ?? 0,
          reservationId: p['reservationId'] as String?,
        );
        return sale.toJson();
      case 'remove_sale_item':
        final sale = await engine.removeSaleItem(
          ctx: ctx,
          saleId: p['saleId'] as String,
          lineId: p['lineId'] as String,
          reason: p['reason'] as String,
        );
        return sale.toJson();
      case 'authorize_and_capture_payment':
        final pay = await engine.authorizeAndCapturePayment(
          ctx: ctx,
          saleId: p['saleId'] as String,
          method: PaymentMethod.parse(p['method'] as String),
          amountMinor: p['amountMinor'] as int,
        );
        return pay.toJson();
      case 'complete_sale':
        final res = await engine.completeSale(
          ctx: ctx,
          saleId: p['saleId'] as String,
          issueFiscalReceipt: p['issueFiscalReceipt'] as bool? ?? true,
          printReceipt: p['printReceipt'] as bool? ?? false,
        );
        return <String, Object?>{
          'sale': res.sale.toJson(),
          'fiscalReceipt': res.fiscalReceipt?.toJson(),
          'printed': res.printed,
        };
      case 'void_sale':
        final sale = await engine.voidSale(
          ctx: ctx,
          saleId: p['saleId'] as String,
          reason: p['reason'] as String,
        );
        return sale.toJson();
      case 'process_refund':
        final refund = await engine.processRefund(
          ctx: ctx,
          saleId: p['saleId'] as String,
          shiftId: p['shiftId'] as String,
          amountMinor: p['amountMinor'] as int,
          reason: p['reason'] as String,
          restockItems: p['restockItems'] as bool? ?? true,
          restockNodeId: p['restockNodeId'] as String?,
        );
        return refund.toJson();
      default:
        throw DomainError('UNSUPPORTED_SYNC_OPERATION', 'Unsupported sync operation type: ${op.type}');
    }
  }
}
