part of 'inventory_engine.dart';

/// Extended InventoryOS Engine capabilities: Relations, Rules, Tasks, Tags, SavedViews,
/// Bucket/Trash, Device/Smart-Home Boundary, Day-1 Mobile POS, and Granular Permission-Gated Reads.
extension InventoryEngineExtensions on InventoryEngine {
  // ---- RELATIONS, RULES, TASKS, TAGS, SAVED VIEWS, TRASH ----

  Future<Relation> createRelation({
    required RequestContext ctx,
    required RelationKind kind,
    required String fromId,
    required String toId,
    String? label,
    Map<String, Object?>? metadata,
  }) async {
    authorize(ctx, Permissions.rulesManage);
    assertDomain(_entityExistsForRelation(fromId), 'ENTITY_NOT_FOUND', 'Unknown relation source: $fromId');
    assertDomain(_entityExistsForRelation(toId), 'ENTITY_NOT_FOUND', 'Unknown relation target: $toId');
    assertDomain(fromId != toId, 'INVALID_RELATION', 'Relation endpoints must differ');
    final id = ids.nextId('rel');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.relationCreated,
        aggregateType: AggregateType.relation,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'kind': kind.wireName,
          'fromId': fromId,
          'toId': toId,
          'label': label == null ? null : normalizeName(label, 'relation.label'),
          'metadata': freezeMetadata(metadata),
        },
      ),
    ]);
    return _state.relations[id]!;
  }

  Future<Rule> createRule({
    required RequestContext ctx,
    required String name,
    required RuleKind kind,
    bool enabled = true,
    String? scopeNodeId,
    required String expression,
    List<String>? labels,
    Map<String, Object?>? metadata,
  }) async {
    authorize(ctx, Permissions.rulesManage);
    if (scopeNodeId != null) _requireActiveNode(scopeNodeId);
    final id = ids.nextId('rule');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.ruleCreated,
        aggregateType: AggregateType.rule,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'name': normalizeName(name, 'rule.name'),
          'kind': kind.name,
          'enabled': enabled,
          'scopeNodeId': scopeNodeId,
          'expression': normalizeName(expression, 'rule.expression'),
          'labels': freezeLabels(labels),
          'metadata': freezeMetadata(metadata),
        },
      ),
    ]);
    return _state.rules[id]!;
  }

  Future<Task> createTask({
    required RequestContext ctx,
    required TaskKind kind,
    required TaskSeverity severity,
    TaskSource source = TaskSource.manual,
    required String title,
    required String description,
    String? relatedItemId,
    String? relatedNodeId,
    String? relatedEventId,
    Map<String, Object?>? metadata,
  }) async {
    authorize(ctx, Permissions.tasksManage);
    if (relatedItemId != null) _requireItem(relatedItemId);
    if (relatedNodeId != null) _requireNode(relatedNodeId);
    final id = ids.nextId('task');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.taskCreated,
        aggregateType: AggregateType.task,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'kind': kind.wireName,
          'severity': severity.name,
          'source': source.wireName,
          'title': normalizeName(title, 'task.title'),
          'description': normalizeName(description, 'task.description'),
          'relatedItemId': relatedItemId,
          'relatedNodeId': relatedNodeId,
          'relatedEventId': relatedEventId,
          'metadata': freezeMetadata(metadata),
        },
      ),
    ]);
    return _state.tasks[id]!;
  }

  Future<Task> resolveTask({
    required RequestContext ctx,
    required String taskId,
    required String resolution,
  }) async {
    authorize(ctx, Permissions.tasksManage);
    final task = _requireTask(taskId);
    assertDomain(task.status == TaskStatus.open, 'TASK_NOT_OPEN', 'Only open tasks can be resolved');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.taskResolved,
        aggregateType: AggregateType.task,
        aggregateId: taskId,
        entityVersion: task.version + 1,
        payload: <String, Object?>{'resolution': normalizeName(resolution, 'resolution')},
      ),
    ]);
    return _state.tasks[taskId]!;
  }

  Future<Task> dismissTask({
    required RequestContext ctx,
    required String taskId,
    required String reason,
  }) async {
    authorize(ctx, Permissions.tasksManage);
    final task = _requireTask(taskId);
    assertDomain(task.status == TaskStatus.open, 'TASK_NOT_OPEN', 'Only open tasks can be dismissed');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.taskDismissed,
        aggregateType: AggregateType.task,
        aggregateId: taskId,
        entityVersion: task.version + 1,
        payload: <String, Object?>{'reason': normalizeName(reason, 'reason')},
      ),
    ]);
    return _state.tasks[taskId]!;
  }

  Future<Tag> createTag({
    required RequestContext ctx,
    required String name,
    String? colorHex,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final id = ids.nextId('tag');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.tagCreated,
        aggregateType: AggregateType.tag,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{'name': normalizeName(name, 'tag.name'), 'colorHex': colorHex},
      ),
    ]);
    return _state.tags[id]!;
  }

  Future<void> tagEntity({
    required RequestContext ctx,
    required String entityType,
    required String entityId,
    required String tagId,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    assertDomain(_state.tags.containsKey(tagId), 'TAG_NOT_FOUND', 'Unknown tag: $tagId');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.entityTagged,
        aggregateType: AggregateType.tag,
        aggregateId: tagId,
        entityVersion: 1,
        payload: <String, Object?>{'entityType': entityType, 'entityId': entityId, 'tagId': tagId},
      ),
    ]);
  }

  Future<SavedView> createSavedView({
    required RequestContext ctx,
    required String name,
    required Map<String, Object?> query,
  }) async {
    authorize(ctx, Permissions.inventoryRead);
    final id = ids.nextId('view');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.savedViewCreated,
        aggregateType: AggregateType.savedView,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{'name': normalizeName(name, 'savedView.name'), 'query': freezeMetadata(query)},
      ),
    ]);
    return _state.savedViews[id]!;
  }

  /// Soft-deletes an item or node into the recoverable Bucket/Trash with mandatory reason.
  Future<TrashEntry> softDeleteEntity({
    required RequestContext ctx,
    required String entityType,
    required String entityId,
    required String reason,
  }) async {
    authorize(ctx, Permissions.trashManage);
    final cleanReason = normalizeName(reason, 'deleteReason');
    if (entityType == 'item') {
      final item = _requireActiveItem(entityId);
      assertDomain(
        _state.activePlacementsForItem(item.id).isEmpty,
        'CANNOT_DELETE_PLACED_ITEM',
        'Consume or clear active placements before soft-deleting item $entityId',
      );
    } else if (entityType == 'node') {
      _requireActiveNode(entityId);
      final hasPlaced = _state.hasActivePlacementsInNode(entityId);
      assertDomain(!hasPlaced, 'CANNOT_DELETE_OCCUPIED_NODE', 'Move items out of node $entityId before soft-deleting');
    } else {
      throw DomainError('UNSUPPORTED_DELETE_TYPE', 'Soft-delete supports item or node, got $entityType');
    }
    final trashId = ids.nextId('trash');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.entitySoftDeleted,
        aggregateType: AggregateType.trash,
        aggregateId: trashId,
        entityVersion: 1,
        payload: <String, Object?>{
          'entityType': entityType,
          'entityId': entityId,
          'reason': cleanReason,
        },
      ),
    ]);
    return _state.trash[trashId]!;
  }

  Future<TrashEntry> restoreEntity({
    required RequestContext ctx,
    required String trashId,
    required String reason,
  }) async {
    authorize(ctx, Permissions.trashManage);
    final entry = _state.trash[trashId];
    assertDomain(entry != null, 'TRASH_ENTRY_NOT_FOUND', 'Unknown trash entry: $trashId');
    assertDomain(!entry!.restored, 'ALREADY_RESTORED', 'Trash entry is already restored');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.entityRestored,
        aggregateType: AggregateType.trash,
        aggregateId: trashId,
        entityVersion: 2,
        payload: <String, Object?>{'reason': normalizeName(reason, 'restoreReason')},
      ),
    ]);
    return _state.trash[trashId]!;
  }

  // ---- DEVICES & SMART-HOME BOUNDARY (Supervisor High-Risk Gap #5) ----

  Future<DeviceIdentity> registerDevice({
    required RequestContext ctx,
    required String deviceId,
    required String name,
    required DeviceKind kind,
    required String publicKey,
    List<String> capabilities = const <String>[],
    String? boundUserId,
    String? nodeId,
  }) async {
    authorize(ctx, Permissions.devicesManage);
    if (boundUserId != null) _requireUser(boundUserId);
    if (nodeId != null) _requireActiveNode(nodeId);
    final cleanId = normalizeId(deviceId, 'deviceId');
    assertDomain(!_state.devices.containsKey(cleanId), 'DUPLICATE_DEVICE', 'Device $cleanId already exists');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.deviceRegistered,
        aggregateType: AggregateType.device,
        aggregateId: cleanId,
        entityVersion: 1,
        payload: <String, Object?>{
          'name': normalizeName(name, 'device.name'),
          'kind': kind.wireName,
          'publicKey': normalizeName(publicKey, 'device.publicKey'),
          'capabilities': freezeLabels(capabilities),
          'boundUserId': boundUserId,
          'nodeId': nodeId,
        },
      ),
    ]);
    return _state.devices[cleanId]!;
  }

  Future<DeviceIdentity> revokeDevice({
    required RequestContext ctx,
    required String deviceId,
  }) async {
    authorize(ctx, Permissions.devicesManage);
    final dev = _state.devices[deviceId];
    assertDomain(dev != null, 'DEVICE_NOT_FOUND', 'Unknown device: $deviceId');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.deviceRevoked,
        aggregateType: AggregateType.device,
        aggregateId: deviceId,
        entityVersion: dev!.version + 1,
        payload: const <String, Object?>{},
      ),
    ]);
    return _state.devices[deviceId]!;
  }

  /// Capability-bearing scanner/sensor ingestion flow:
  /// verifies device is active, optionally resolves scanned code, records telemetry event,
  /// and creates a `device_alert` task if [alertTitle] is raised.
  Future<DeviceIngestionResult> ingestDeviceEvent({
    required RequestContext ctx,
    required String deviceId,
    required Map<String, Object?> telemetry,
    String? scannedCodeValue,
    String? alertTitle,
    String? alertDescription,
    TaskSeverity alertSeverity = TaskSeverity.warning,
  }) async {
    final dev = _state.devices[deviceId];
    assertDomain(dev != null, 'DEVICE_NOT_FOUND', 'Unknown device: $deviceId');
    assertDomain(dev!.status == DeviceStatus.active, 'DEVICE_REVOKED', 'Device $deviceId is revoked');
    final effectiveCtx = RequestContext(
      actorId: ctx.actorId ?? dev.boundUserId,
      deviceId: deviceId,
      idempotencyKey: ctx.idempotencyKey,
    );
    authorizeAny(effectiveCtx, const <String>[Permissions.devicesManage, Permissions.codesScan, Permissions.inventoryWrite]);

    CodeResolution? resolution;
    if (scannedCodeValue != null) {
      resolution = await resolveCode(ctx: effectiveCtx, value: scannedCodeValue);
    }

    final committed = await _commitBatch(effectiveCtx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.deviceTelemetryRecorded,
        aggregateType: AggregateType.device,
        aggregateId: deviceId,
        entityVersion: _state.devices[deviceId]!.version + 1,
        payload: <String, Object?>{
          'telemetry': freezeMetadata(telemetry),
          'scannedCodeValue': scannedCodeValue,
        },
      ),
    ]);

    Task? createdTask;
    if (alertTitle != null) {
      createdTask = await createTask(
        ctx: effectiveCtx,
        kind: TaskKind.deviceAlert,
        severity: alertSeverity,
        source: TaskSource.device,
        title: alertTitle,
        description: alertDescription ?? 'Alert raised by device ${dev.name}',
        relatedItemId: resolution?.item?.id,
        relatedNodeId: resolution?.node?.id ?? dev.nodeId,
        relatedEventId: committed.single.eventId,
        metadata: <String, Object?>{'deviceId': deviceId},
      );
    }

    return DeviceIngestionResult(
      device: _state.devices[deviceId]!,
      telemetryEvent: committed.single,
      resolvedCode: resolution,
      createdTask: createdTask,
    );
  }
  // ---- DAY-1 MOBILE POS ----

  Future<PosShift> openShift({
    required RequestContext ctx,
    required String warehouseNodeId,
    required int openingCashMinor,
    required String currency,
    String? explicitId,
  }) async {
    authorize(ctx, Permissions.posShift);
    _requireActiveNode(warehouseNodeId);
    assertNonNegativeMinor(openingCashMinor, 'openingCashMinor');
    assertCurrencyCode(currency);
    final alreadyOpen = _state.posShifts.values.any(
      (s) => s.deviceId == ctx.deviceId && s.status == PosShiftStatus.open,
    );
    assertDomain(!alreadyOpen, 'SHIFT_ALREADY_OPEN', 'Device ${ctx.deviceId} already has an open shift');
    final id = explicitId ?? ids.nextId('shift');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.shiftOpened,
        aggregateType: AggregateType.posShift,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'shiftId': id,
          'deviceId': ctx.deviceId,
          'warehouseNodeId': warehouseNodeId,
          'openingCashMinor': openingCashMinor,
          'currency': currency,
          'openedBy': ctx.actorId ?? 'bootstrap',
        },
      ),
    ]);
    return _state.posShifts[id]!;
  }

  Future<PosShift> closeShift({
    required RequestContext ctx,
    required String shiftId,
    required int closingCashMinor,
    String? notes,
  }) async {
    authorize(ctx, Permissions.posShift);
    final shift = _requireShift(shiftId);
    assertDomain(shift.status == PosShiftStatus.open, 'SHIFT_NOT_OPEN', 'Shift is already closed');
    assertNonNegativeMinor(closingCashMinor, 'closingCashMinor');
    final hasDraftSales = _state.posSales.values.any((s) => s.shiftId == shiftId && s.status == SaleStatus.draft);
    assertDomain(!hasDraftSales, 'SHIFT_HAS_DRAFT_SALES', 'Complete or void open draft sales before closing shift');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.shiftClosed,
        aggregateType: AggregateType.posShift,
        aggregateId: shiftId,
        entityVersion: shift.version + 1,
        payload: <String, Object?>{
          'shiftId': shiftId,
          'closingCashMinor': closingCashMinor,
          'expectedCashMinor': shift.expectedCashMinor,
          'discrepancyMinor': closingCashMinor - shift.expectedCashMinor,
          'closedBy': ctx.actorId ?? 'bootstrap',
          'notes': notes,
        },
      ),
    ]);
    return _state.posShifts[shiftId]!;
  }

  Future<SaleOrder> createSale({
    required RequestContext ctx,
    required String shiftId,
    String? customerRef,
    String? explicitId,
  }) async {
    authorize(ctx, Permissions.posSell);
    final shift = _requireShift(shiftId);
    assertDomain(shift.status == PosShiftStatus.open, 'SHIFT_NOT_OPEN', 'Cannot create sale on closed shift');
    final id = explicitId ?? ids.nextId('sale');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.saleCreated,
        aggregateType: AggregateType.posSale,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'saleId': id,
          'shiftId': shiftId,
          'currency': shift.currency,
          'cashierId': ctx.actorId ?? 'bootstrap',
          'customerRef': customerRef,
        },
      ),
    ]);
    return _state.posSales[id]!;
  }

  Future<SaleOrder> addSaleItem({
    required RequestContext ctx,
    required String saleId,
    required String itemId,
    required String nodeId,
    required double quantity,
    required int unitPriceMinor,
    int taxMinor = 0,
    String? reservationId,
  }) async {
    authorize(ctx, Permissions.posSell);
    final sale = _requireSale(saleId);
    assertDomain(sale.status == SaleStatus.draft, 'SALE_NOT_DRAFT', 'Can only add items to draft sale');
    final item = _requireActiveItem(itemId);
    _requireActiveNode(nodeId);
    assertPositiveQuantity(quantity);
    assertNonNegativeMinor(unitPriceMinor, 'unitPriceMinor');
    assertNonNegativeMinor(taxMinor, 'taxMinor');
    final lineTotalMinor = (unitPriceMinor * quantity).round() + taxMinor;
    final line = SaleLineItem(
      lineId: ids.nextId('line'),
      itemId: item.id,
      itemTypeId: item.typeId,
      nodeId: nodeId,
      reservationId: reservationId,
      quantity: quantity,
      unitPriceMinor: unitPriceMinor,
      taxMinor: taxMinor,
      lineTotalMinor: lineTotalMinor,
      label: item.label ?? _state.itemTypes[item.typeId]?.name,
    );
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.saleItemAdded,
        aggregateType: AggregateType.posSale,
        aggregateId: saleId,
        entityVersion: sale.version + 1,
        payload: <String, Object?>{'saleId': saleId, 'line': line.toJson()},
      ),
    ]);
    return _state.posSales[saleId]!;
  }

  Future<SaleOrder> removeSaleItem({
    required RequestContext ctx,
    required String saleId,
    required String lineId,
    required String reason,
  }) async {
    authorize(ctx, Permissions.posSell);
    final sale = _requireSale(saleId);
    assertDomain(sale.status == SaleStatus.draft, 'SALE_NOT_DRAFT', 'Can only remove items from draft sale');
    assertDomain(sale.lines.any((l) => l.lineId == lineId), 'LINE_NOT_FOUND', 'Line $lineId not in sale $saleId');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.saleItemRemoved,
        aggregateType: AggregateType.posSale,
        aggregateId: saleId,
        entityVersion: sale.version + 1,
        payload: <String, Object?>{'saleId': saleId, 'lineId': lineId, 'reason': normalizeName(reason, 'reason')},
      ),
    ]);
    return _state.posSales[saleId]!;
  }

  Future<PaymentIntent> authorizeAndCapturePayment({
    required RequestContext ctx,
    required String saleId,
    required PaymentMethod method,
    required int amountMinor,
  }) async {
    authorize(ctx, Permissions.posSell);
    final sale = _requireSale(saleId);
    assertDomain(sale.status == SaleStatus.draft, 'SALE_NOT_DRAFT', 'Cannot pay for non-draft sale');
    assertPositiveMinor(amountMinor, 'amountMinor');
    final adapter = paymentAdapter ?? LocalCashPaymentAdapter();
    final paymentId = ids.nextId('pay');
    final auth = await adapter.authorize(
      paymentId: paymentId,
      saleId: saleId,
      method: method,
      amountMinor: amountMinor,
      currency: sale.currency,
    );
    if (!auth.approved) {
      await _commitBatch(ctx, <_PendingEvent>[
        _PendingEvent(
          eventType: DomainEventType.paymentFailed,
          aggregateType: AggregateType.posPayment,
          aggregateId: paymentId,
          entityVersion: 1,
          payload: <String, Object?>{
            'paymentId': paymentId,
            'saleId': saleId,
            'method': method.wireName,
            'amountMinor': amountMinor,
            'currency': sale.currency,
            'errorCode': auth.errorCode ?? 'AUTH_DECLINED',
            'reason': auth.failureReason ?? 'Payment authorization declined',
          },
        ),
      ]);
      throw DomainError(auth.errorCode ?? 'PAYMENT_DECLINED', auth.failureReason ?? 'Payment declined');
    }

    final cap = await adapter.capture(
      paymentId: paymentId,
      providerRef: auth.providerRef,
      amountMinor: amountMinor,
      currency: sale.currency,
    );
    if (!cap.captured) {
      await _commitBatch(ctx, <_PendingEvent>[
        _PendingEvent(
          eventType: DomainEventType.paymentFailed,
          aggregateType: AggregateType.posPayment,
          aggregateId: paymentId,
          entityVersion: 1,
          payload: <String, Object?>{
            'paymentId': paymentId,
            'saleId': saleId,
            'method': method.wireName,
            'amountMinor': amountMinor,
            'currency': sale.currency,
            'errorCode': cap.errorCode ?? 'CAPTURE_FAILED',
            'reason': cap.failureReason ?? 'Payment capture failed',
          },
        ),
      ]);
      throw DomainError(cap.errorCode ?? 'PAYMENT_CAPTURE_FAILED', cap.failureReason ?? 'Capture failed');
    }

    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.paymentAuthorized,
        aggregateType: AggregateType.posPayment,
        aggregateId: paymentId,
        entityVersion: 1,
        payload: <String, Object?>{
          'paymentId': paymentId,
          'saleId': saleId,
          'method': method.wireName,
          'amountMinor': amountMinor,
          'currency': sale.currency,
          'providerRef': auth.providerRef,
        },
      ),
      _PendingEvent(
        eventType: DomainEventType.paymentCaptured,
        aggregateType: AggregateType.posPayment,
        aggregateId: paymentId,
        entityVersion: 2,
        payload: <String, Object?>{
          'paymentId': paymentId,
          'saleId': saleId,
          'amountMinor': amountMinor,
          'currency': sale.currency,
          'providerRef': cap.providerRef,
        },
      ),
    ]);
    return _state.posPayments[paymentId]!;
  }

  /// Atomically completes a POS sale: verifies captured payment covers total,
  /// validates & consumes/fulfills all stock lines, issues fiscal receipt, and commits
  /// ALL events in ONE single causal transaction (all-or-nothing!).
  Future<SaleCompletionResult> completeSale({
    required RequestContext ctx,
    required String saleId,
    bool issueFiscalReceipt = true,
    bool printReceipt = false,
    Map<String, Object?>? metadata,
  }) async {
    authorize(ctx, Permissions.posSell);
    final sale = _requireSale(saleId);
    assertDomain(sale.status == SaleStatus.draft, 'SALE_NOT_DRAFT', 'Sale is already finalized');
    assertDomain(sale.lines.isNotEmpty, 'EMPTY_SALE', 'Cannot complete a sale with no line items');
    final shift = _requireShift(sale.shiftId);
    assertDomain(shift.status == PosShiftStatus.open, 'SHIFT_NOT_OPEN', 'Shift is closed');

    final capturedPayments = _state
        .paymentsForSale(saleId)
        .where((p) => p.status == PaymentStatus.captured)
        .toList(growable: false);
    final capturedTotal = capturedPayments.fold<int>(0, (s, p) => s + p.amountMinor);
    assertDomain(
      capturedTotal >= sale.totalMinor && capturedPayments.isNotEmpty,
      'INSUFFICIENT_PAYMENT',
      'Captured payment ($capturedTotal) is less than sale total (${sale.totalMinor})',
    );

    // Pre-validate every stock line against simulated running inventory before mutating anything!
    final txId = ids.nextId('tx-sale');
    final pending = <_PendingEvent>[];
    final stockConsumptionEventIds = <String>[];
    final runningItemQty = <String, double>{};
    final runningItemVersion = <String, int>{};
    final runningPlacementByKey = <String, Placement?>{};
    final fulfilledReservationIds = <String>{};
    final fulfilledReservedQtyByKey = <String, double>{};

    for (final line in sale.lines) {
      final item = _requireActiveItem(line.itemId);
      final curItemQty = runningItemQty[item.id] ?? item.quantity;
      final curItemVer = runningItemVersion[item.id] ?? item.version;
      final plKey = '${line.itemId}::${line.nodeId}';
      final Placement? source;
      if (runningPlacementByKey.containsKey(plKey)) {
        source = runningPlacementByKey[plKey];
      } else {
        final atNode = _state.activePlacementsAt(line.itemId, line.nodeId);
        source = atNode.length == 1 ? atNode.first : null;
      }
      assertDomain(source != null, 'INSUFFICIENT_STOCK', 'No active placement for item ${line.itemId} at ${line.nodeId}');

      Reservation? fulfilledReservation;
      if (line.reservationId != null) {
        final resId = line.reservationId!;
        assertDomain(
          fulfilledReservationIds.add(resId),
          'DUPLICATE_RESERVATION_IN_SALE',
          'Reservation $resId is referenced multiple times in sale $saleId',
        );
        final res = _requireReservation(resId);
        assertDomain(res.status == ReservationStatus.active, 'RESERVATION_NOT_ACTIVE', 'Reservation ${res.id} not active');
        assertDomain(res.itemId == line.itemId && res.nodeId == line.nodeId, 'RESERVATION_MISMATCH', 'Reservation target mismatch');
        assertDomain((res.quantity - line.quantity).abs() < 1e-9, 'RESERVATION_QTY_MISMATCH', 'Line quantity must match reservation');
        assertDomain(line.quantity <= source!.quantity + 1e-9, 'INSUFFICIENT_STOCK', 'Not enough stock for reservation');
        fulfilledReservation = res;
      } else {
        final alreadyFulfilled = fulfilledReservedQtyByKey[plKey] ?? 0.0;
        final rawReserved = _state.activeReservedQuantity(line.itemId, line.nodeId) - alreadyFulfilled;
        final reserved = rawReserved > 0.0 ? rawReserved : 0.0;
        final avail = source!.quantity - reserved;
        assertDomain(line.quantity <= avail + 1e-9, 'INSUFFICIENT_STOCK', 'Insufficient available stock for ${line.itemId}');
      }

      final remQty = source.quantity - line.quantity;
      final remPlId = remQty > 1e-9 ? ids.nextId('pl') : null;
      final nextItemQty = curItemQty - line.quantity;
      assertDomain(nextItemQty >= -1e-9, 'ITEM_QUANTITY_UNDERFLOW', 'Sale exceeds item quantity');
      final cleanItemQty = nextItemQty < 1e-9 ? 0.0 : nextItemQty;
      final statusAfter = cleanItemQty <= 1e-9 ? ItemStatus.consumed : ItemStatus.active;
      final consumeEventId = ids.nextId('evt');

      pending.add(_PendingEvent(
        eventId: consumeEventId,
        eventType: DomainEventType.itemConsumed,
        aggregateType: AggregateType.item,
        aggregateId: item.id,
        entityVersion: curItemVer + 1,
        payload: <String, Object?>{
          'closedPlacementId': source.id,
          'fromNodeId': source.nodeId,
          'quantity': line.quantity,
          'remainingPlacementId': remPlId,
          'remainingQuantity': remQty > 1e-9 ? remQty : null,
          'itemQuantityAfter': cleanItemQty,
          'itemStatusAfter': statusAfter.name,
          'reason': 'POS sale $saleId',
          'metadata': <String, Object?>{'saleId': saleId, 'reservationId': line.reservationId},
        },
      ));
      stockConsumptionEventIds.add(consumeEventId);

      if (fulfilledReservation != null) {
        pending.add(_PendingEvent(
          eventType: DomainEventType.reservationFulfilled,
          aggregateType: AggregateType.reservation,
          aggregateId: fulfilledReservation.id,
          entityVersion: fulfilledReservation.version + 1,
          payload: <String, Object?>{'placementId': source.id, 'reason': 'Fulfilled by POS sale $saleId'},
        ));
        fulfilledReservedQtyByKey[plKey] = (fulfilledReservedQtyByKey[plKey] ?? 0.0) + fulfilledReservation.quantity;
      }

      runningItemQty[item.id] = cleanItemQty;
      runningItemVersion[item.id] = curItemVer + 1;
      if (remPlId != null) {
        runningPlacementByKey[plKey] = Placement.create(
          id: remPlId,
          itemId: item.id,
          nodeId: source.nodeId,
          quantity: remQty,
          startedAt: clock.nowUtc().toIso8601String(),
        );
      } else {
        runningPlacementByKey[plKey] = null;
      }
    }

    String? receiptId;
    FiscalIssueResult? fiscalResult;
    if (issueFiscalReceipt) {
      receiptId = ids.nextId('rcpt');
      final fAdapter = fiscalAdapter ?? LocalOfflineFiscalAdapter();
      fiscalResult = await fAdapter.issueReceipt(
        sale: sale,
        payments: capturedPayments,
        issuedAt: clock.nowUtc().toIso8601String(),
      );
      pending.add(_PendingEvent(
        eventType: DomainEventType.fiscalReceiptIssued,
        aggregateType: AggregateType.posReceipt,
        aggregateId: receiptId,
        entityVersion: 1,
        payload: <String, Object?>{
          'receiptId': receiptId,
          'saleId': saleId,
          'fiscalNumber': fiscalResult.fiscalNumber,
          'totalMinor': sale.totalMinor,
          'currency': sale.currency,
          'fiscalSignature': fiscalResult.fiscalSignature,
          'qrPayload': fiscalResult.qrPayload,
          'printed': false,
        },
      ));
    }

    pending.add(_PendingEvent(
      eventType: DomainEventType.saleCompleted,
      aggregateType: AggregateType.posSale,
      aggregateId: saleId,
      entityVersion: sale.version + 1,
      payload: <String, Object?>{
        'saleId': saleId,
        'shiftId': sale.shiftId,
        'subtotalMinor': sale.subtotalMinor,
        'taxMinor': sale.taxMinor,
        'totalMinor': sale.totalMinor,
        'currency': sale.currency,
        'paymentIds': capturedPayments.map((p) => p.id).toList(growable: false),
        'stockConsumptionEventIds': stockConsumptionEventIds,
        'fiscalReceiptId': receiptId,
        'completedBy': ctx.actorId ?? 'bootstrap',
        if (metadata != null) 'metadata': freezeMetadata(metadata),
      },
    ));

    final committed = await _commitBatch(ctx, pending, causalTransactionId: txId);
    final completedSale = _state.posSales[saleId]!;
    final receipt = receiptId == null ? null : _state.posReceipts[receiptId];
    var printed = false;
    if (printReceipt && receipt != null && printerAdapter != null) {
      final res = await printerAdapter!.printReceipt(sale: completedSale, receipt: receipt);
      printed = res.printed;
    }
    return SaleCompletionResult(
      sale: completedSale,
      fiscalReceipt: receipt,
      committedEvents: committed,
      printed: printed,
    );
  }

  Future<SaleOrder> voidSale({
    required RequestContext ctx,
    required String saleId,
    required String reason,
  }) async {
    authorize(ctx, Permissions.posVoid);
    final sale = _requireSale(saleId);
    assertDomain(sale.status == SaleStatus.draft, 'SALE_NOT_DRAFT', 'Only draft sales can be voided; use refund for completed sales');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.saleVoided,
        aggregateType: AggregateType.posSale,
        aggregateId: saleId,
        entityVersion: sale.version + 1,
        payload: <String, Object?>{
          'saleId': saleId,
          'reason': normalizeName(reason, 'voidReason'),
          'voidedBy': ctx.actorId ?? 'bootstrap',
        },
      ),
    ]);
    return _state.posSales[saleId]!;
  }

  /// Processes a full or partial refund for a completed sale, optionally restocking items atomically.
  Future<RefundRecord> processRefund({
    required RequestContext ctx,
    required String saleId,
    required String shiftId,
    required int amountMinor,
    required String reason,
    bool restockItems = true,
    String? restockNodeId,
    Map<String, double>? restockQuantitiesByLineId,
    Map<String, String>? restockNodeIdsByLineId,
    Map<String, Map<String, double>>? restockByLineAndNode,
    Map<String, Object?>? metadata,
  }) async {
    authorize(ctx, Permissions.posRefund);
    final sale = _requireSale(saleId);
    assertDomain(sale.status == SaleStatus.completed, 'SALE_NOT_COMPLETED', 'Only completed sales can be refunded');
    final shift = _requireShift(shiftId);
    assertDomain(shift.status == PosShiftStatus.open, 'SHIFT_NOT_OPEN', 'Shift must be open to process refund');
    assertPositiveMinor(amountMinor, 'refundAmountMinor');
    assertDomain(
      sale.refundedMinor + amountMinor <= sale.totalMinor,
      'REFUND_EXCEEDS_SALE_TOTAL',
      'Refund exceeds remaining refundable sale total',
    );
    if (restockNodeId != null) _requireActiveNode(restockNodeId);

    final linesById = <String, SaleLineItem>{for (final l in sale.lines) l.lineId: l};
    if (restockQuantitiesByLineId != null) {
      for (final entry in restockQuantitiesByLineId.entries) {
        final line = linesById[entry.key];
        assertDomain(line != null, 'LINE_NOT_FOUND', 'Restock line "${entry.key}" not found in sale $saleId');
        assertDomain(
          entry.value.isFinite && entry.value >= 0.0,
          'INVALID_QUANTITY',
          'Restock quantity for line "${entry.key}" must be non-negative',
        );
        assertDomain(
          entry.value <= line!.quantity + 1e-9,
          'REFUND_QTY_EXCEEDED',
          'Restock quantity (${entry.value}) for line "${entry.key}" exceeds sold quantity (${line.quantity})',
        );
      }
    }
    if (restockByLineAndNode != null) {
      for (final entry in restockByLineAndNode.entries) {
        final line = linesById[entry.key];
        assertDomain(line != null, 'LINE_NOT_FOUND', 'Restock line "${entry.key}" not found in sale $saleId');
        var totalForLine = 0.0;
        for (final nodeEntry in entry.value.entries) {
          assertDomain(
            nodeEntry.value.isFinite && nodeEntry.value > 0.0,
            'INVALID_QUANTITY',
            'Restock quantity for line "${entry.key}" at node "${nodeEntry.key}" must be positive',
          );
          _requireActiveNode(nodeEntry.key);
          totalForLine += nodeEntry.value;
        }
        assertDomain(
          totalForLine <= line!.quantity + 1e-9,
          'REFUND_QTY_EXCEEDED',
          'Restock quantity ($totalForLine) for line "${entry.key}" exceeds sold quantity (${line.quantity})',
        );
      }
    }

    final txId = ids.nextId('tx-refund');
    final pending = <_PendingEvent>[];
    final restockedEventIds = <String>[];
    if (restockItems) {
      final runningItemQty = <String, double>{};
      final runningItemVersion = <String, int>{};
      final runningPlacementByKey = <String, Placement>{};
      for (final line in sale.lines) {
        final Map<String, double> perNodeAllocations;
        if (restockByLineAndNode != null) {
          perNodeAllocations = restockByLineAndNode[line.lineId] ?? const <String, double>{};
        } else if (restockQuantitiesByLineId != null) {
          final q = restockQuantitiesByLineId[line.lineId] ?? 0.0;
          if (q <= 1e-9) {
            perNodeAllocations = const <String, double>{};
          } else {
            final targetNode = restockNodeIdsByLineId?[line.lineId] ?? restockNodeId ?? line.nodeId;
            perNodeAllocations = <String, double>{targetNode: q};
          }
        } else {
          perNodeAllocations = <String, double>{restockNodeId ?? line.nodeId: line.quantity};
        }

        for (final alloc in perNodeAllocations.entries) {
          final targetNode = alloc.key;
          final qtyToRestock = alloc.value;
          if (qtyToRestock <= 1e-9) continue;
          assertPositiveQuantity(qtyToRestock);
          _requireActiveNode(targetNode);
          final item = _requireItem(line.itemId);
          final curItemQty = runningItemQty[item.id] ?? item.quantity;
          final curItemVer = runningItemVersion[item.id] ?? item.version;
          final plKey = '${item.id}::$targetNode';
          Placement? existing = runningPlacementByKey[plKey];
          if (existing == null) {
            final existingAtNode = _state.activePlacementsForItem(item.id).where((p) => p.nodeId == targetNode).toList();
            existing = existingAtNode.isEmpty ? null : existingAtNode.first;
          }
          final newPlId = ids.nextId('pl');
          final nextPlQty = (existing?.quantity ?? 0.0) + qtyToRestock;
          final nextItemQty = curItemQty + qtyToRestock;
          final nextItemVer = curItemVer + 1;
          final restockEventId = ids.nextId('evt');
          pending.add(_PendingEvent(
            eventId: restockEventId,
            eventType: DomainEventType.itemReceived,
            aggregateType: AggregateType.item,
            aggregateId: item.id,
            entityVersion: nextItemVer,
            payload: <String, Object?>{
              'closedPlacementId': existing?.id,
              'newPlacementId': newPlId,
              'toNodeId': targetNode,
              'quantity': qtyToRestock,
              'newPlacementQuantity': nextPlQty,
              'previousItemQuantity': curItemQty,
              'newItemQuantity': nextItemQty,
              'reason': 'POS refund restock for sale $saleId',
            },
          ));
          restockedEventIds.add(restockEventId);
          runningItemQty[item.id] = nextItemQty;
          runningItemVersion[item.id] = nextItemVer;
          runningPlacementByKey[plKey] = Placement.create(
            id: newPlId,
            itemId: item.id,
            nodeId: targetNode,
            quantity: nextPlQty,
            startedAt: clock.nowUtc().toIso8601String(),
          );
        }
      }
    }

    final refundId = ids.nextId('ref');
    pending.add(_PendingEvent(
      eventType: DomainEventType.refundProcessed,
      aggregateType: AggregateType.posRefund,
      aggregateId: refundId,
      entityVersion: 1,
      payload: <String, Object?>{
        'refundId': refundId,
        'saleId': saleId,
        'shiftId': shiftId,
        'amountMinor': amountMinor,
        'currency': sale.currency,
        'reason': normalizeName(reason, 'refundReason'),
        'restocked': restockItems && restockedEventIds.isNotEmpty,
        'restockNodeId': restockNodeId,
        'restockedEventIds': restockedEventIds,
        'processedBy': ctx.actorId ?? 'bootstrap',
        if (metadata != null) 'metadata': freezeMetadata(metadata),
      },
    ));

    await _commitBatch(ctx, pending, causalTransactionId: txId);
    return _state.posRefunds[refundId]!;
  }

  // ---- GRANULAR PERMISSION-GATED READS (Security Gap #11) ----

  List<Role> listRoles(RequestContext ctx) {
    authorize(ctx, Permissions.rolesRead);
    return List<Role>.unmodifiable(_state.roles.values);
  }

  List<User> listUsers(RequestContext ctx, {UserStatus? status}) {
    authorize(ctx, Permissions.usersRead);
    final list = status == null
        ? _state.users.values
        : _state.users.values.where((u) => u.status == status);
    return List<User>.unmodifiable(list);
  }

  List<String> getEffectivePermissions(RequestContext ctx, String userId) {
    authorize(ctx, Permissions.usersRead);
    return _state.effectivePermissionsFor(userId);
  }

  List<StorageNode> listNodes(RequestContext ctx, {bool includeDeleted = false}) {
    authorize(ctx, Permissions.inventoryRead);
    return List<StorageNode>.unmodifiable(
      _state.nodes.values.where((n) => includeDeleted || !n.deleted),
    );
  }

  List<ItemType> listItemTypes(RequestContext ctx) {
    authorize(ctx, Permissions.inventoryRead);
    return List<ItemType>.unmodifiable(_state.itemTypes.values);
  }

  List<Item> listItems(RequestContext ctx, {bool includeDeleted = false}) {
    authorize(ctx, Permissions.inventoryRead);
    return List<Item>.unmodifiable(
      _state.items.values.where((i) => includeDeleted || !i.deleted),
    );
  }

  List<ObjectCode> listCodes(RequestContext ctx, {ObjectCodeStatus? status}) {
    authorize(ctx, Permissions.codesRead);
    final list = status == null
        ? _state.codes.values
        : _state.codes.values.where((c) => c.status == status);
    return List<ObjectCode>.unmodifiable(list);
  }

  List<Task> listTasks(RequestContext ctx, {TaskStatus? status}) {
    authorize(ctx, Permissions.tasksRead);
    final list = status == null
        ? _state.tasks.values
        : _state.tasks.values.where((t) => t.status == status);
    return List<Task>.unmodifiable(list);
  }

  List<Reservation> listReservations(RequestContext ctx, {ReservationStatus? status}) {
    authorize(ctx, Permissions.inventoryRead);
    final list = status == null
        ? _state.reservations.values
        : _state.reservations.values.where((r) => r.status == status);
    return List<Reservation>.unmodifiable(list);
  }

  List<Relation> listRelations(RequestContext ctx) {
    authorize(ctx, Permissions.inventoryRead);
    return List<Relation>.unmodifiable(_state.relations.values);
  }

  List<Rule> listRules(RequestContext ctx) {
    authorize(ctx, Permissions.inventoryRead);
    return List<Rule>.unmodifiable(_state.rules.values);
  }

  List<TrashEntry> listTrash(RequestContext ctx) {
    authorize(ctx, Permissions.inventoryRead);
    return List<TrashEntry>.unmodifiable(_state.trash.values);
  }

  List<DeviceIdentity> listDevices(RequestContext ctx) {
    authorize(ctx, Permissions.inventoryRead);
    return List<DeviceIdentity>.unmodifiable(_state.devices.values);
  }

  List<Map<String, Object?>> listSmartisProposals(RequestContext ctx) {
    authorize(ctx, Permissions.proposalsRead);
    return List<Map<String, Object?>>.unmodifiable(_state.smartisProposals.values);
  }

  List<Map<String, Object?>> listSmartisSignals(RequestContext ctx) {
    authorize(ctx, Permissions.signalsRead);
    return List<Map<String, Object?>>.unmodifiable(_state.smartisSignals.values);
  }

  List<PosShift> listShifts(RequestContext ctx) {
    authorize(ctx, Permissions.posRead);
    return List<PosShift>.unmodifiable(_state.posShifts.values);
  }

  List<SaleOrder> listSales(RequestContext ctx) {
    authorize(ctx, Permissions.posRead);
    return List<SaleOrder>.unmodifiable(_state.posSales.values);
  }

  List<CurrentInventoryRow> listCurrentInventory(RequestContext ctx) {
    authorize(ctx, Permissions.inventoryRead);
    final rows = <CurrentInventoryRow>[];
    for (final pl in _state.placements.values.where((p) => p.isActive)) {
      final item = _state.items[pl.itemId];
      final node = _state.nodes[pl.nodeId];
      if (item == null || item.deleted || node == null || node.deleted) continue;
      final itemType = _state.itemTypes[item.typeId];
      if (itemType == null) continue;
      final reserved = _state.activeReservedQuantity(item.id, node.id);
      rows.add(CurrentInventoryRow(
        item: item,
        itemType: itemType,
        placement: pl,
        node: node,
        path: _nodePath(node.id),
        reservedQuantity: reserved,
        availableQuantity: pl.quantity - reserved,
      ));
    }
    return List<CurrentInventoryRow>.unmodifiable(rows);
  }

  List<MovementEvent> getItemEventHistory(RequestContext ctx, String itemId) {
    authorize(ctx, Permissions.inventoryRead);
    return List<MovementEvent>.unmodifiable(
      _state.movementEvents.where((e) => e.itemId == itemId),
    );
  }

  Future<List<ActorAuditEntry>> getActorAuditTrail(RequestContext ctx, String targetActorId) async {
    authorize(ctx, Permissions.auditRead);
    final log = await eventStore.readAll();
    return ActorAuditService.buildForActor(log, targetActorId);
  }

  InventoryAutomationContext buildAutomationContext(RequestContext ctx) {
    authorize(ctx, Permissions.inventoryRead);
    return InventoryAutomationContext(
      nodes: _state.nodes.values.where((n) => !n.deleted).toList(growable: false),
      itemTypes: _state.itemTypes.values.toList(growable: false),
      items: _state.items.values.where((i) => !i.deleted).toList(growable: false),
      placements: _state.placements.values.toList(growable: false),
      currentInventory: listCurrentInventory(ctx),
      rules: _state.rules.values.where((r) => r.enabled).toList(growable: false),
      relations: _state.relations.values.toList(growable: false),
      reservations: _state.reservations.values.toList(growable: false),
      codes: _state.codes.values.toList(growable: false),
      tasks: _state.tasks.values.toList(growable: false),
    );
  }

  Future<SignedStateSnapshot> exportSignedSnapshot(RequestContext ctx) async {
    authorize(ctx, Permissions.syncRead);
    return _state.exportSignedSnapshot(
      signer: signer,
      createdAt: clock.nowUtc().toIso8601String(),
    );
  }

  Future<List<IntegrityIssue>> checkIntegrity(
    RequestContext ctx, {
    SignedStateSnapshot? snapshot,
    List<OperationReceipt>? receipts,
    bool strictActorMode = true,
  }) async {
    authorize(ctx, Permissions.inventoryRead);
    final log = await eventStore.readAll();
    return IntegrityValidator.validate(
      eventLog: log,
      state: _state,
      verifier: signer,
      snapshot: snapshot,
      receipts: receipts,
      strictActorMode: strictActorMode,
    );
  }

  // ---- INTERNAL HELPERS ----

  User _requireUser(String id) {
    final u = _state.users[id];
    assertDomain(u != null, 'USER_NOT_FOUND', 'Unknown user: $id');
    return u!;
  }

  StorageNode _requireNode(String id) {
    final n = _state.nodes[id];
    assertDomain(n != null, 'NODE_NOT_FOUND', 'Unknown node: $id');
    return n!;
  }

  StorageNode _requireActiveNode(String id) {
    final n = _requireNode(id);
    assertDomain(!n.deleted, 'NODE_DELETED', 'Node $id is in trash');
    return n;
  }

  Item _requireItem(String id) {
    final i = _state.items[id];
    assertDomain(i != null, 'ITEM_NOT_FOUND', 'Unknown item: $id');
    return i!;
  }

  Item _requireActiveItem(String id) {
    final i = _requireItem(id);
    assertDomain(!i.deleted, 'ITEM_DELETED', 'Item $id is in trash');
    assertDomain(i.status == ItemStatus.active, 'ITEM_NOT_ACTIVE', 'Item $id is ${i.status.name}');
    return i;
  }

  Reservation _requireReservation(String id) {
    final r = _state.reservations[id];
    assertDomain(r != null, 'RESERVATION_NOT_FOUND', 'Unknown reservation: $id');
    return r!;
  }

  Task _requireTask(String id) {
    final t = _state.tasks[id];
    assertDomain(t != null, 'TASK_NOT_FOUND', 'Unknown task: $id');
    return t!;
  }

  PosShift _requireShift(String id) {
    final s = _state.posShifts[id];
    assertDomain(s != null, 'SHIFT_NOT_FOUND', 'Unknown POS shift: $id');
    return s!;
  }

  SaleOrder _requireSale(String id) {
    final s = _state.posSales[id];
    assertDomain(s != null, 'SALE_NOT_FOUND', 'Unknown POS sale: $id');
    return s!;
  }

  bool _entityExistsForRelation(String id) =>
      _state.nodes.containsKey(id) || _state.items.containsKey(id) || _state.devices.containsKey(id);

  void _assertCodeTargetExists(ObjectCodeTarget target) {
    final ok = switch (target.kind) {
      ObjectCodeTargetKind.node => _state.nodes.containsKey(target.id),
      ObjectCodeTargetKind.itemType => _state.itemTypes.containsKey(target.id),
      ObjectCodeTargetKind.item => _state.items.containsKey(target.id),
      ObjectCodeTargetKind.reservation => _state.reservations.containsKey(target.id),
    };
    assertDomain(ok, 'CODE_TARGET_NOT_FOUND', 'Target ${target.kind.name}:${target.id} does not exist');
  }

  Placement _resolveSourcePlacement(List<Placement> active, String? fromNodeId) {
    if (fromNodeId != null) {
      final matches = active.where((p) => p.nodeId == fromNodeId).toList();
      assertDomain(matches.length == 1, 'SOURCE_PLACEMENT_NOT_FOUND', 'Item has no unique active placement at $fromNodeId');
      return matches.first;
    }
    assertDomain(
      active.length == 1,
      'SOURCE_PLACEMENT_AMBIGUOUS',
      'Item has multiple active placements; specify fromNodeId',
    );
    return active.first;
  }

  List<StorageNode> _nodePath(String nodeId) {
    final path = <StorageNode>[];
    final seen = <String>{};
    String? current = nodeId;
    while (current != null && seen.add(current)) {
      final n = _state.nodes[current];
      if (n == null) break;
      path.insert(0, n);
      current = n.parentId;
    }
    return path;
  }

  void _enforceScanRateLimit(RequestContext ctx) {
    final bucketKey = '${ctx.deviceId}:${ctx.actorId ?? "anon"}';
    final nowMs = clock.nowUtc().millisecondsSinceEpoch;
    final cutoff = nowMs - 60000;
    final timestamps = _scanWindowsMs.putIfAbsent(bucketKey, () => <int>[]);
    timestamps.removeWhere((t) => t < cutoff);
    assertDomain(
      timestamps.length < scanRateLimitPerMinute,
      'SCAN_RATE_LIMIT_EXCEEDED',
      'Code scan rate limit ($scanRateLimitPerMinute/min) exceeded',
    );
    timestamps.add(nowMs);
  }
}
