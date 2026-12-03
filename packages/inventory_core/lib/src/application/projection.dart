import '../contracts/crypto.dart';
import '../contracts/event_envelope.dart';
import '../domain/entities/aux_entities.dart';
import '../domain/entities/item.dart';
import '../domain/entities/item_type.dart';
import '../domain/entities/movement_event.dart';
import '../domain/entities/object_code.dart';
import '../domain/entities/placement.dart';
import '../domain/entities/pos_entities.dart';
import '../domain/entities/relation.dart';
import '../domain/entities/reservation.dart';
import '../domain/entities/role.dart';
import '../domain/entities/rule.dart';
import '../domain/entities/storage_node.dart';
import '../domain/entities/task.dart';
import '../domain/entities/user.dart';
import '../domain/errors.dart';
import 'ports.dart';

/// Pure deterministic read-model projection folded exclusively from authoritative EventEnvelopes.
final class InventoryState {
  int revision = 0;
  String headHash = HashChainConstants.genesisHash;

  final Map<String, Role> roles = <String, Role>{};
  final Map<String, User> users = <String, User>{};
  final Map<String, StorageNode> nodes = <String, StorageNode>{};
  final Map<String, ItemType> itemTypes = <String, ItemType>{};
  final Map<String, Item> items = <String, Item>{};
  final Map<String, Placement> placements = <String, Placement>{};
  final Map<String, Reservation> reservations = <String, Reservation>{};
  final Map<String, ObjectCode> codes = <String, ObjectCode>{};
  final Map<String, Relation> relations = <String, Relation>{};
  final Map<String, Rule> rules = <String, Rule>{};
  final Map<String, Task> tasks = <String, Task>{};
  final Map<String, Tag> tags = <String, Tag>{};
  final Map<String, Set<String>> entityTagIds = <String, Set<String>>{};
  final Map<String, SavedView> savedViews = <String, SavedView>{};
  final Map<String, TrashEntry> trash = <String, TrashEntry>{};
  final Map<String, DeviceIdentity> devices = <String, DeviceIdentity>{};
  final Map<String, Map<String, Object?>> smartisProposals = <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> smartisSignals = <String, Map<String, Object?>>{};
  final Map<String, PosShift> posShifts = <String, PosShift>{};
  final Map<String, SaleOrder> posSales = <String, SaleOrder>{};
  final Map<String, PaymentIntent> posPayments = <String, PaymentIntent>{};
  final Map<String, FiscalReceipt> posReceipts = <String, FiscalReceipt>{};
  final Map<String, RefundRecord> posRefunds = <String, RefundRecord>{};
  final List<MovementEvent> movementEvents = <MovementEvent>[];
  final List<Map<String, Object?>> codeScanAudits = <Map<String, Object?>>[];

  // O(1) secondary indexes maintained deterministically on every apply() and fromSnapshotJson().
  final Map<String, Map<String, Placement>> _activePlacementsByItem = <String, Map<String, Placement>>{};
  final Map<String, Map<String, Placement>> _activePlacementsByItemNode = <String, Map<String, Placement>>{};
  final Map<String, Map<String, Placement>> _activePlacementsByNode = <String, Map<String, Placement>>{};
  final Map<String, Map<String, Reservation>> _activeReservationsByItemNode = <String, Map<String, Reservation>>{};
  final Map<String, Map<String, PaymentIntent>> _paymentsBySale = <String, Map<String, PaymentIntent>>{};

  void _indexPlacement(Placement pl) {
    final prev = placements[pl.id];
    if (prev != null && prev.isActive) {
      _removeActivePlacementIndex(prev);
    }
    placements[pl.id] = pl;
    if (pl.isActive) {
      (_activePlacementsByItem[pl.itemId] ??= <String, Placement>{})[pl.id] = pl;
      (_activePlacementsByItemNode['${pl.itemId}::${pl.nodeId}'] ??= <String, Placement>{})[pl.id] = pl;
      (_activePlacementsByNode[pl.nodeId] ??= <String, Placement>{})[pl.id] = pl;
    }
  }

  void _removeActivePlacementIndex(Placement pl) {
    final byItem = _activePlacementsByItem[pl.itemId];
    if (byItem != null) {
      byItem.remove(pl.id);
      if (byItem.isEmpty) _activePlacementsByItem.remove(pl.itemId);
    }
    final inKey = '${pl.itemId}::${pl.nodeId}';
    final byItemNode = _activePlacementsByItemNode[inKey];
    if (byItemNode != null) {
      byItemNode.remove(pl.id);
      if (byItemNode.isEmpty) _activePlacementsByItemNode.remove(inKey);
    }
    final byNode = _activePlacementsByNode[pl.nodeId];
    if (byNode != null) {
      byNode.remove(pl.id);
      if (byNode.isEmpty) _activePlacementsByNode.remove(pl.nodeId);
    }
  }

  void _indexReservation(Reservation res) {
    final prev = reservations[res.id];
    if (prev != null && prev.status == ReservationStatus.active) {
      final prevKey = '${prev.itemId}::${prev.nodeId}';
      final bucket = _activeReservationsByItemNode[prevKey];
      if (bucket != null) {
        bucket.remove(prev.id);
        if (bucket.isEmpty) _activeReservationsByItemNode.remove(prevKey);
      }
    }
    reservations[res.id] = res;
    if (res.status == ReservationStatus.active) {
      (_activeReservationsByItemNode['${res.itemId}::${res.nodeId}'] ??= <String, Reservation>{})[res.id] = res;
    }
  }

  void _indexPayment(PaymentIntent pay) {
    posPayments[pay.id] = pay;
    (_paymentsBySale[pay.saleId] ??= <String, PaymentIntent>{})[pay.id] = pay;
  }

  static InventoryState replay(Iterable<EventEnvelope> envelopes) {
    final state = InventoryState();
    for (final env in envelopes) {
      state.apply(env);
    }
    return state;
  }

  /// Hydrates an [InventoryState] directly from a verified [SignedStateSnapshot.stateJson]
  /// including all O(1) secondary indexes.
  static InventoryState fromSnapshotJson(Map<String, Object?> json) {
    final state = InventoryState()
      ..revision = json['revision'] as int
      ..headHash = json['headHash'] as String;

    Map<String, Object?> mapAt(String key) {
      final raw = json[key];
      if (raw is Map<Object?, Object?>) return raw.cast<String, Object?>();
      return const <String, Object?>{};
    }

    Map<String, Object?> castEntry(Object? v) => (v as Map<Object?, Object?>).cast<String, Object?>();

    for (final e in mapAt('roles').entries) {
      state.roles[e.key] = Role.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('users').entries) {
      state.users[e.key] = User.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('nodes').entries) {
      state.nodes[e.key] = StorageNode.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('itemTypes').entries) {
      state.itemTypes[e.key] = ItemType.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('items').entries) {
      state.items[e.key] = Item.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('placements').entries) {
      state._indexPlacement(Placement.fromJson(castEntry(e.value)));
    }
    for (final e in mapAt('reservations').entries) {
      state._indexReservation(Reservation.fromJson(castEntry(e.value)));
    }
    for (final e in mapAt('codes').entries) {
      state.codes[e.key] = ObjectCode.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('relations').entries) {
      state.relations[e.key] = Relation.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('rules').entries) {
      state.rules[e.key] = Rule.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('tasks').entries) {
      state.tasks[e.key] = Task.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('tags').entries) {
      state.tags[e.key] = Tag.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('entityTagIds').entries) {
      final list = (e.value as List<Object?>? ?? const <Object?>[]).cast<String>();
      state.entityTagIds[e.key] = Set<String>.from(list);
    }
    for (final e in mapAt('savedViews').entries) {
      state.savedViews[e.key] = SavedView.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('trash').entries) {
      final m = castEntry(e.value);
      state.trash[e.key] = TrashEntry(
        id: m['id'] as String,
        entityType: m['entityType'] as String,
        entityId: m['entityId'] as String,
        deletedBy: m['deletedBy'] as String,
        deletedAt: m['deletedAt'] as String,
        reason: m['reason'] as String,
        restored: m['restored'] as bool? ?? false,
        restoredAt: m['restoredAt'] as String?,
        restoredBy: m['restoredBy'] as String?,
        restoreReason: m['restoreReason'] as String?,
      );
    }
    for (final e in mapAt('devices').entries) {
      state.devices[e.key] = DeviceIdentity.fromJson(castEntry(e.value));
    }
    for (final e in mapAt('smartisProposals').entries) {
      state.smartisProposals[e.key] = Map<String, Object?>.unmodifiable(castEntry(e.value));
    }
    for (final e in mapAt('smartisSignals').entries) {
      state.smartisSignals[e.key] = Map<String, Object?>.unmodifiable(castEntry(e.value));
    }
    for (final e in mapAt('posShifts').entries) {
      final m = castEntry(e.value);
      state.posShifts[e.key] = PosShift(
        id: m['id'] as String,
        deviceId: m['deviceId'] as String,
        warehouseNodeId: m['warehouseNodeId'] as String,
        status: PosShiftStatus.values.byName(m['status'] as String),
        currency: m['currency'] as String,
        openingCashMinor: m['openingCashMinor'] as int,
        cashSalesMinor: m['cashSalesMinor'] as int? ?? 0,
        cashRefundsMinor: m['cashRefundsMinor'] as int? ?? 0,
        closingCashMinor: m['closingCashMinor'] as int?,
        discrepancyMinor: m['discrepancyMinor'] as int?,
        openedBy: m['openedBy'] as String,
        openedAt: m['openedAt'] as String,
        closedBy: m['closedBy'] as String?,
        closedAt: m['closedAt'] as String?,
        version: m['version'] as int? ?? 1,
      );
    }
    for (final e in mapAt('posSales').entries) {
      final m = castEntry(e.value);
      state.posSales[e.key] = SaleOrder(
        id: m['id'] as String,
        shiftId: m['shiftId'] as String,
        status: SaleStatus.values.byName(m['status'] as String),
        currency: m['currency'] as String,
        cashierId: m['cashierId'] as String,
        customerRef: m['customerRef'] as String?,
        lines: (m['lines'] as List<Object?>? ?? const <Object?>[])
            .map((l) => SaleLineItem.fromJson((l as Map<Object?, Object?>).cast<String, Object?>()))
            .toList(growable: false),
        paymentIds: (m['paymentIds'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
        stockConsumptionEventIds:
            (m['stockConsumptionEventIds'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
        fiscalReceiptId: m['fiscalReceiptId'] as String?,
        createdAt: m['createdAt'] as String,
        completedAt: m['completedAt'] as String?,
        voidedAt: m['voidedAt'] as String?,
        voidReason: m['voidReason'] as String?,
        refundedMinor: m['refundedMinor'] as int? ?? 0,
        version: m['version'] as int? ?? 1,
      );
    }
    for (final e in mapAt('posPayments').entries) {
      final m = castEntry(e.value);
      state._indexPayment(PaymentIntent(
        id: m['id'] as String,
        saleId: m['saleId'] as String,
        method: PaymentMethod.parse(m['method'] as String),
        status: PaymentStatus.values.byName(m['status'] as String),
        amountMinor: m['amountMinor'] as int,
        currency: m['currency'] as String,
        providerRef: m['providerRef'] as String,
        createdAt: m['createdAt'] as String,
        capturedAt: m['capturedAt'] as String?,
        errorCode: m['errorCode'] as String?,
        failureReason: m['failureReason'] as String?,
      ));
    }
    for (final e in mapAt('posReceipts').entries) {
      final m = castEntry(e.value);
      state.posReceipts[e.key] = FiscalReceipt(
        id: m['id'] as String,
        saleId: m['saleId'] as String,
        fiscalNumber: m['fiscalNumber'] as String,
        totalMinor: m['totalMinor'] as int,
        currency: m['currency'] as String,
        fiscalSignature: m['fiscalSignature'] as String,
        qrPayload: m['qrPayload'] as String,
        printed: m['printed'] as bool? ?? false,
        issuedAt: m['issuedAt'] as String,
      );
    }
    for (final e in mapAt('posRefunds').entries) {
      final m = castEntry(e.value);
      state.posRefunds[e.key] = RefundRecord(
        id: m['id'] as String,
        saleId: m['saleId'] as String,
        shiftId: m['shiftId'] as String,
        amountMinor: m['amountMinor'] as int,
        currency: m['currency'] as String,
        reason: m['reason'] as String,
        restocked: m['restocked'] as bool,
        restockNodeId: m['restockNodeId'] as String?,
        restockedEventIds: (m['restockedEventIds'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
        processedBy: m['processedBy'] as String,
        processedAt: m['processedAt'] as String,
      );
    }
    final rawMovements = json['movementEvents'];
    if (rawMovements is List<Object?>) {
      for (final m in rawMovements) {
        state.movementEvents.add(MovementEvent.fromJson(castEntry(m)));
      }
    }
    final rawAudits = json['codeScanAudits'];
    if (rawAudits is List<Object?>) {
      for (final a in rawAudits) {
        state.codeScanAudits.add(Map<String, Object?>.from(castEntry(a)));
      }
    }

    return state;
  }

  int? entityVersionFor(String entityId) {
    if (items.containsKey(entityId)) return items[entityId]!.version;
    if (nodes.containsKey(entityId)) return nodes[entityId]!.version;
    if (placements.containsKey(entityId)) return placements[entityId]!.version;
    if (reservations.containsKey(entityId)) return reservations[entityId]!.version;
    if (codes.containsKey(entityId)) return codes[entityId]!.version;
    if (tasks.containsKey(entityId)) return tasks[entityId]!.version;
    if (users.containsKey(entityId)) return users[entityId]!.version;
    if (roles.containsKey(entityId)) return roles[entityId]!.version;
    if (itemTypes.containsKey(entityId)) return itemTypes[entityId]!.version;
    if (rules.containsKey(entityId)) return rules[entityId]!.version;
    if (devices.containsKey(entityId)) return devices[entityId]!.version;
    if (posShifts.containsKey(entityId)) return posShifts[entityId]!.version;
    if (posSales.containsKey(entityId)) return posSales[entityId]!.version;
    return null;
  }

  void apply(EventEnvelope env) {
    final p = env.payload;
    switch (env.eventType) {
      case DomainEventType.roleCreated:
        roles[env.aggregateId] = Role.create(
          id: env.aggregateId,
          name: p['name'] as String,
          permissions: (p['permissions'] as List<Object?>).cast<String>(),
          createdAt: env.occurredAt,
          metadata: (p['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>(),
          version: env.entityVersion,
        );
      case DomainEventType.userCreated:
        users[env.aggregateId] = User.create(
          id: env.aggregateId,
          displayName: p['displayName'] as String,
          roleIds: (p['roleIds'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
          createdAt: env.occurredAt,
          metadata: (p['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>(),
          version: env.entityVersion,
        );
      case DomainEventType.userRoleAssigned:
        users[env.aggregateId] = users[env.aggregateId]!.assignRole(p['roleId'] as String);
      case DomainEventType.userSuspended:
        users[env.aggregateId] = users[env.aggregateId]!.suspend();
      case DomainEventType.userActivated:
        users[env.aggregateId] = users[env.aggregateId]!.activate();
      case DomainEventType.nodeCreated:
        nodes[env.aggregateId] = StorageNode.create(
          id: env.aggregateId,
          name: p['name'] as String,
          kind: NodeKind.parse(p['kind'] as String),
          parentId: p['parentId'] as String?,
          labels: (p['labels'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
          metadata: (p['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>(),
          version: env.entityVersion,
        );
      case DomainEventType.itemTypeCreated:
        itemTypes[env.aggregateId] = ItemType.create(
          id: env.aggregateId,
          sku: p['sku'] as String,
          name: p['name'] as String,
          trackingMode: TrackingMode.parse(p['trackingMode'] as String),
          unit: p['unit'] as String? ?? 'each',
          defaultPriceMinor: p['defaultPriceMinor'] as int?,
          currency: p['currency'] as String?,
          labels: (p['labels'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
          metadata: (p['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>(),
          version: env.entityVersion,
        );
      case DomainEventType.itemCreated:
        final item = Item.create(
          id: env.aggregateId,
          typeId: p['typeId'] as String,
          quantity: (p['quantity'] as num).toDouble(),
          label: p['label'] as String?,
          metadata: (p['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>(),
          version: env.entityVersion,
        );
        items[item.id] = item;
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_created',
          itemId: item.id,
          quantity: item.quantity,
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: p['reason'] as String?,
        ));
      case DomainEventType.itemPlaced:
        final pl = Placement.create(
          id: p['placementId'] as String,
          itemId: env.aggregateId,
          nodeId: p['toNodeId'] as String,
          quantity: (p['quantity'] as num).toDouble(),
          startedAt: env.occurredAt,
        );
        _indexPlacement(pl);
        final item = items[env.aggregateId];
        if (item != null) items[item.id] = item.withQuantity(item.quantity, version: env.entityVersion);
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_placed',
          itemId: env.aggregateId,
          placementId: pl.id,
          toNodeId: pl.nodeId,
          quantity: pl.quantity,
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: p['reason'] as String?,
        ));
      case DomainEventType.itemMoved:
        _indexPlacement(placements[p['closedPlacementId'] as String]!.close(env.occurredAt));
        final remId = p['remainingPlacementId'] as String?;
        if (remId != null) {
          _indexPlacement(Placement.create(
            id: remId,
            itemId: env.aggregateId,
            nodeId: p['fromNodeId'] as String,
            quantity: (p['remainingQuantity'] as num).toDouble(),
            startedAt: env.occurredAt,
          ));
        }
        final mergedId = p['mergedClosedPlacementId'] as String?;
        if (mergedId != null) {
          _indexPlacement(placements[mergedId]!.close(env.occurredAt));
        }
        final newPl = Placement.create(
          id: p['newPlacementId'] as String,
          itemId: env.aggregateId,
          nodeId: p['toNodeId'] as String,
          quantity: (p['newPlacementQuantity'] as num).toDouble(),
          startedAt: env.occurredAt,
        );
        _indexPlacement(newPl);
        final item = items[env.aggregateId]!;
        items[item.id] = item.withQuantity(item.quantity, version: env.entityVersion);
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_moved',
          itemId: env.aggregateId,
          placementId: newPl.id,
          fromNodeId: p['fromNodeId'] as String,
          toNodeId: p['toNodeId'] as String,
          quantity: (p['quantity'] as num).toDouble(),
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: p['reason'] as String?,
        ));
      case DomainEventType.itemReceived:
        final closedId = p['closedPlacementId'] as String?;
        if (closedId != null) _indexPlacement(placements[closedId]!.close(env.occurredAt));
        final newPl = Placement.create(
          id: p['newPlacementId'] as String,
          itemId: env.aggregateId,
          nodeId: p['toNodeId'] as String,
          quantity: (p['newPlacementQuantity'] as num).toDouble(),
          startedAt: env.occurredAt,
        );
        _indexPlacement(newPl);
        final item = items[env.aggregateId]!;
        items[item.id] = item.withQuantity((p['newItemQuantity'] as num).toDouble(), status: ItemStatus.active, version: env.entityVersion);
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_received',
          itemId: env.aggregateId,
          placementId: newPl.id,
          toNodeId: p['toNodeId'] as String,
          quantity: (p['quantity'] as num).toDouble(),
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: p['reason'] as String?,
        ));
      case DomainEventType.itemConsumed:
        final closedId = p['closedPlacementId'] as String;
        _indexPlacement(placements[closedId]!.close(env.occurredAt));
        final remId = p['remainingPlacementId'] as String?;
        if (remId != null) {
          _indexPlacement(Placement.create(
            id: remId,
            itemId: env.aggregateId,
            nodeId: p['fromNodeId'] as String,
            quantity: (p['remainingQuantity'] as num).toDouble(),
            startedAt: env.occurredAt,
          ));
        }
        final item = items[env.aggregateId]!;
        items[item.id] = item.withQuantity(
          (p['itemQuantityAfter'] as num).toDouble(),
          status: ItemStatus.parse(p['itemStatusAfter'] as String),
          version: env.entityVersion,
        );
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_consumed',
          itemId: env.aggregateId,
          placementId: closedId,
          fromNodeId: p['fromNodeId'] as String,
          quantity: (p['quantity'] as num).toDouble(),
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: p['reason'] as String?,
          metadata: (p['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>() ?? const <String, Object?>{},
        ));
      case DomainEventType.itemCounted:
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_counted',
          itemId: env.aggregateId,
          placementId: p['placementId'] as String?,
          fromNodeId: p['nodeId'] as String,
          quantity: (p['countedQuantity'] as num).toDouble(),
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: p['reason'] as String?,
          metadata: <String, Object?>{
            'expectedQuantity': p['expectedQuantity'],
            'countedQuantity': p['countedQuantity'],
            'delta': p['delta'],
            'adjustmentRequested': p['adjustmentRequested'],
          },
        ));
      case DomainEventType.itemAdjusted:
        final closedId = p['closedPlacementId'] as String;
        _indexPlacement(placements[closedId]!.close(env.occurredAt));
        final adjId = p['adjustedPlacementId'] as String?;
        if (adjId != null) {
          _indexPlacement(Placement.create(
            id: adjId,
            itemId: env.aggregateId,
            nodeId: p['nodeId'] as String,
            quantity: (p['countedQuantity'] as num).toDouble(),
            startedAt: env.occurredAt,
          ));
        }
        final item = items[env.aggregateId]!;
        items[item.id] = item.withQuantity(
          (p['itemQuantityAfter'] as num).toDouble(),
          status: ItemStatus.parse(p['itemStatusAfter'] as String),
          version: env.entityVersion,
        );
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_adjusted',
          itemId: env.aggregateId,
          placementId: closedId,
          fromNodeId: p['nodeId'] as String,
          quantity: (p['adjustmentQuantity'] as num).toDouble(),
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: p['reason'] as String?,
        ));
      case DomainEventType.itemLost:
        final item = items[env.aggregateId]!;
        items[item.id] = item.withQuantity(0, status: ItemStatus.lost, version: env.entityVersion);
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_lost',
          itemId: env.aggregateId,
          fromNodeId: p['fromNodeId'] as String?,
          quantity: (p['quantity'] as num).toDouble(),
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: p['reason'] as String?,
        ));
      default:
        _applySecondary(env, p);
    }
    revision = env.revision;
    headHash = env.eventHash;
  }
  void _applySecondary(EventEnvelope env, Map<String, Object?> p) {
    switch (env.eventType) {
      case DomainEventType.itemReserved:
        final res = Reservation.create(
          id: env.aggregateId,
          itemId: p['itemId'] as String,
          nodeId: p['nodeId'] as String,
          quantity: (p['quantity'] as num).toDouble(),
          reason: p['reason'] as String,
          createdAt: env.occurredAt,
          actorId: env.actorId,
          version: env.entityVersion,
        );
        _indexReservation(res);
        final item = items[res.itemId];
        if (item != null) items[item.id] = item.withQuantity(item.quantity, version: item.version + 1);
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_reserved',
          itemId: res.itemId,
          placementId: p['placementId'] as String?,
          fromNodeId: res.nodeId,
          quantity: res.quantity,
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: res.reason,
        ));
      case DomainEventType.reservationReleased:
        final res = reservations[env.aggregateId]!;
        _indexReservation(res.release(env.occurredAt, p['reason'] as String, env.actorId));
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_reservation_released',
          itemId: res.itemId,
          fromNodeId: res.nodeId,
          quantity: res.quantity,
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: p['reason'] as String,
        ));
      case DomainEventType.reservationFulfilled:
        final res = reservations[env.aggregateId]!;
        _indexReservation(res.fulfill(env.occurredAt, p['reason'] as String, env.actorId));
        movementEvents.add(MovementEvent(
          id: env.eventId,
          type: 'item_reservation_fulfilled',
          itemId: res.itemId,
          placementId: p['placementId'] as String?,
          fromNodeId: res.nodeId,
          quantity: res.quantity,
          occurredAt: env.occurredAt,
          actorId: env.actorId,
          reason: p['reason'] as String,
          metadata: <String, Object?>{'reservationId': res.id},
        ));
      case DomainEventType.codeAssigned:
        codes[env.aggregateId] = ObjectCode.create(
          id: env.aggregateId,
          value: p['value'] as String,
          kind: ObjectCodeKind.parse(p['kind'] as String),
          target: ObjectCodeTarget.fromJson((p['target'] as Map<Object?, Object?>).cast<String, Object?>()),
          createdAt: env.occurredAt,
          version: env.entityVersion,
        );
      case DomainEventType.codeRevoked:
        codes[env.aggregateId] = codes[env.aggregateId]!.revoke(env.occurredAt, p['reason'] as String);
      case DomainEventType.codeScanned:
        codeScanAudits.add(<String, Object?>{
          'eventId': env.eventId,
          'codeId': env.aggregateId,
          'value': p['value'],
          'actorId': env.actorId,
          'deviceId': env.originDeviceId,
          'occurredAt': env.occurredAt,
        });
      case DomainEventType.relationCreated:
        relations[env.aggregateId] = Relation.create(
          id: env.aggregateId,
          kind: RelationKind.parse(p['kind'] as String),
          fromId: p['fromId'] as String,
          toId: p['toId'] as String,
          label: p['label'] as String?,
          metadata: (p['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>(),
        );
      case DomainEventType.ruleCreated:
        rules[env.aggregateId] = Rule.create(
          id: env.aggregateId,
          name: p['name'] as String,
          kind: RuleKind.parse(p['kind'] as String),
          enabled: p['enabled'] as bool? ?? true,
          scopeNodeId: p['scopeNodeId'] as String?,
          expression: p['expression'] as String,
          labels: (p['labels'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
          metadata: (p['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>(),
          version: env.entityVersion,
        );
      case DomainEventType.taskCreated:
        tasks[env.aggregateId] = Task.create(
          id: env.aggregateId,
          kind: TaskKind.parse(p['kind'] as String),
          severity: TaskSeverity.parse(p['severity'] as String),
          source: TaskSource.parse(p['source'] as String),
          title: p['title'] as String,
          description: p['description'] as String,
          relatedItemId: p['relatedItemId'] as String?,
          relatedNodeId: p['relatedNodeId'] as String?,
          relatedEventId: p['relatedEventId'] as String?,
          createdAt: env.occurredAt,
          metadata: (p['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>(),
          version: env.entityVersion,
        );
      case DomainEventType.taskResolved:
        tasks[env.aggregateId] = tasks[env.aggregateId]!.resolve(env.occurredAt, p['resolution'] as String, env.actorId);
      case DomainEventType.taskDismissed:
        tasks[env.aggregateId] = tasks[env.aggregateId]!.dismiss(env.occurredAt, p['reason'] as String, env.actorId);
      case DomainEventType.tagCreated:
        tags[env.aggregateId] = Tag.create(
          id: env.aggregateId,
          name: p['name'] as String,
          colorHex: p['colorHex'] as String?,
          createdAt: env.occurredAt,
        );
      case DomainEventType.entityTagged:
        (entityTagIds['${p['entityType']}:${p['entityId']}'] ??= <String>{}).add(p['tagId'] as String);
      case DomainEventType.savedViewCreated:
        savedViews[env.aggregateId] = SavedView.create(
          id: env.aggregateId,
          name: p['name'] as String,
          query: (p['query'] as Map<Object?, Object?>).cast<String, Object?>(),
          createdBy: env.actorId ?? 'bootstrap',
          createdAt: env.occurredAt,
        );
      case DomainEventType.entitySoftDeleted:
        final entityType = p['entityType'] as String;
        final entityId = p['entityId'] as String;
        trash[env.aggregateId] = TrashEntry(
          id: env.aggregateId,
          entityType: entityType,
          entityId: entityId,
          deletedBy: env.actorId ?? 'bootstrap',
          deletedAt: env.occurredAt,
          reason: p['reason'] as String,
        );
        if (entityType == 'item' && items.containsKey(entityId)) {
          items[entityId] = items[entityId]!.withDeleted(deleted: true, deletedAt: env.occurredAt);
        } else if (entityType == 'node' && nodes.containsKey(entityId)) {
          nodes[entityId] = nodes[entityId]!.copyWith(deleted: true, deletedAt: env.occurredAt, version: nodes[entityId]!.version + 1);
        }
      case DomainEventType.entityRestored:
        final entry = trash[env.aggregateId]!;
        trash[entry.id] = entry.markRestored(restoredAt: env.occurredAt, restoredBy: env.actorId ?? 'bootstrap', reason: p['reason'] as String);
        if (entry.entityType == 'item' && items.containsKey(entry.entityId)) {
          items[entry.entityId] = items[entry.entityId]!.withDeleted(deleted: false);
        } else if (entry.entityType == 'node' && nodes.containsKey(entry.entityId)) {
          nodes[entry.entityId] = nodes[entry.entityId]!.copyWith(deleted: false, clearDeletedAt: true, version: nodes[entry.entityId]!.version + 1);
        }
      case DomainEventType.deviceRegistered:
        devices[env.aggregateId] = DeviceIdentity.create(
          deviceId: env.aggregateId,
          name: p['name'] as String,
          kind: DeviceKind.parse(p['kind'] as String),
          capabilities: (p['capabilities'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
          publicKey: p['publicKey'] as String,
          boundUserId: p['boundUserId'] as String?,
          nodeId: p['nodeId'] as String?,
          registeredAt: env.occurredAt,
          version: env.entityVersion,
        );
      case DomainEventType.deviceRevoked:
        devices[env.aggregateId] = devices[env.aggregateId]!.revoke();
      case DomainEventType.deviceTelemetryRecorded:
        devices[env.aggregateId] = devices[env.aggregateId]!.withTelemetry(
          env.occurredAt,
          (p['telemetry'] as Map<Object?, Object?>).cast<String, Object?>(),
        );
      case DomainEventType.smartisProposalCreated:
      case DomainEventType.smartisProposalApproved:
      case DomainEventType.smartisProposalRejected:
      case DomainEventType.smartisProposalExecuted:
      case DomainEventType.smartisProposalFailed:
        smartisProposals[env.aggregateId] = Map<String, Object?>.unmodifiable(
          (p['proposal'] as Map<Object?, Object?>).cast<String, Object?>(),
        );
      case DomainEventType.smartisSignalCreated:
      case DomainEventType.smartisSignalDismissed:
      case DomainEventType.smartisSignalResolved:
        smartisSignals[env.aggregateId] = Map<String, Object?>.unmodifiable(
          (p['signal'] as Map<Object?, Object?>).cast<String, Object?>(),
        );
      case DomainEventType.shiftOpened:
        posShifts[env.aggregateId] = PosShift(
          id: env.aggregateId,
          deviceId: p['deviceId'] as String,
          warehouseNodeId: p['warehouseNodeId'] as String,
          status: PosShiftStatus.open,
          currency: p['currency'] as String,
          openingCashMinor: p['openingCashMinor'] as int,
          openedBy: p['openedBy'] as String,
          openedAt: env.occurredAt,
          version: env.entityVersion,
        );
      case DomainEventType.shiftClosed:
        posShifts[env.aggregateId] = posShifts[env.aggregateId]!.close(
          closingCashMinor: p['closingCashMinor'] as int,
          closedBy: p['closedBy'] as String,
          closedAt: env.occurredAt,
        );
      case DomainEventType.saleCreated:
        posSales[env.aggregateId] = SaleOrder(
          id: env.aggregateId,
          shiftId: p['shiftId'] as String,
          status: SaleStatus.draft,
          currency: p['currency'] as String,
          cashierId: p['cashierId'] as String,
          customerRef: p['customerRef'] as String?,
          createdAt: env.occurredAt,
          version: env.entityVersion,
        );
      case DomainEventType.saleItemAdded:
        final sale = posSales[env.aggregateId]!;
        final line = SaleLineItem.fromJson((p['line'] as Map<Object?, Object?>).cast<String, Object?>());
        posSales[sale.id] = sale.copyWith(lines: <SaleLineItem>[...sale.lines, line]);
      case DomainEventType.saleItemRemoved:
        final sale = posSales[env.aggregateId]!;
        final lineId = p['lineId'] as String;
        posSales[sale.id] = sale.copyWith(lines: sale.lines.where((l) => l.lineId != lineId).toList(growable: false));
      case DomainEventType.paymentAuthorized:
        _indexPayment(PaymentIntent(
          id: env.aggregateId,
          saleId: p['saleId'] as String,
          method: PaymentMethod.parse(p['method'] as String),
          status: PaymentStatus.authorized,
          amountMinor: p['amountMinor'] as int,
          currency: p['currency'] as String,
          providerRef: p['providerRef'] as String,
          createdAt: env.occurredAt,
        ));
      case DomainEventType.paymentCaptured:
        _indexPayment(posPayments[env.aggregateId]!.markCaptured(env.occurredAt, p['providerRef'] as String));
      case DomainEventType.paymentFailed:
        _indexPayment(PaymentIntent(
          id: env.aggregateId,
          saleId: p['saleId'] as String,
          method: PaymentMethod.parse(p['method'] as String),
          status: PaymentStatus.failed,
          amountMinor: p['amountMinor'] as int,
          currency: p['currency'] as String,
          providerRef: '',
          createdAt: env.occurredAt,
          errorCode: p['errorCode'] as String?,
          failureReason: p['reason'] as String?,
        ));
      case DomainEventType.fiscalReceiptIssued:
        posReceipts[env.aggregateId] = FiscalReceipt(
          id: env.aggregateId,
          saleId: p['saleId'] as String,
          fiscalNumber: p['fiscalNumber'] as String,
          totalMinor: p['totalMinor'] as int,
          currency: p['currency'] as String,
          fiscalSignature: p['fiscalSignature'] as String,
          qrPayload: p['qrPayload'] as String,
          printed: p['printed'] as bool? ?? false,
          issuedAt: env.occurredAt,
        );
      case DomainEventType.saleCompleted:
        final sale = posSales[env.aggregateId]!;
        final payIds = (p['paymentIds'] as List<Object?>).cast<String>();
        final stockIds = (p['stockConsumptionEventIds'] as List<Object?>).cast<String>();
        posSales[sale.id] = sale.copyWith(
          status: SaleStatus.completed,
          paymentIds: payIds,
          stockConsumptionEventIds: stockIds,
          fiscalReceiptId: p['fiscalReceiptId'] as String?,
          completedAt: env.occurredAt,
          version: env.entityVersion,
        );
        var cashPaid = 0;
        for (final pid in payIds) {
          final pay = posPayments[pid];
          if (pay != null && pay.method == PaymentMethod.cash) cashPaid += pay.amountMinor;
        }
        if (cashPaid > 0 && posShifts.containsKey(sale.shiftId)) {
          posShifts[sale.shiftId] = posShifts[sale.shiftId]!.withCashDelta(salesDelta: cashPaid);
        }
      case DomainEventType.saleVoided:
        posSales[env.aggregateId] = posSales[env.aggregateId]!.copyWith(
          status: SaleStatus.voided,
          voidedAt: env.occurredAt,
          voidReason: p['reason'] as String,
          version: env.entityVersion,
        );
      case DomainEventType.refundProcessed:
        final refund = RefundRecord(
          id: env.aggregateId,
          saleId: p['saleId'] as String,
          shiftId: p['shiftId'] as String,
          amountMinor: p['amountMinor'] as int,
          currency: p['currency'] as String,
          reason: p['reason'] as String,
          restocked: p['restocked'] as bool,
          restockNodeId: p['restockNodeId'] as String?,
          restockedEventIds: (p['restockedEventIds'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
          processedBy: p['processedBy'] as String,
          processedAt: env.occurredAt,
        );
        posRefunds[refund.id] = refund;
        final sale = posSales[refund.saleId]!;
        final nextRefunded = sale.refundedMinor + refund.amountMinor;
        posSales[sale.id] = sale.copyWith(
          refundedMinor: nextRefunded,
          status: nextRefunded >= sale.totalMinor ? SaleStatus.refunded : sale.status,
        );
        if (posShifts.containsKey(refund.shiftId)) {
          final hadCash = sale.paymentIds.any((pid) => posPayments[pid]?.method == PaymentMethod.cash);
          if (hadCash) {
            posShifts[refund.shiftId] = posShifts[refund.shiftId]!.withCashDelta(refundsDelta: refund.amountMinor);
          }
        }
      default:
        break;
    }
  }

  Map<String, Object?> toCanonicalStateJson() => <String, Object?>{
        'revision': revision,
        'headHash': headHash,
        'roles': <String, Object?>{for (final e in roles.entries) e.key: e.value.toJson()},
        'users': <String, Object?>{for (final e in users.entries) e.key: e.value.toJson()},
        'nodes': <String, Object?>{for (final e in nodes.entries) e.key: e.value.toJson()},
        'itemTypes': <String, Object?>{for (final e in itemTypes.entries) e.key: e.value.toJson()},
        'items': <String, Object?>{for (final e in items.entries) e.key: e.value.toJson()},
        'placements': <String, Object?>{for (final e in placements.entries) e.key: e.value.toJson()},
        'reservations': <String, Object?>{for (final e in reservations.entries) e.key: e.value.toJson()},
        'codes': <String, Object?>{for (final e in codes.entries) e.key: e.value.toJson()},
        'relations': <String, Object?>{for (final e in relations.entries) e.key: e.value.toJson()},
        'rules': <String, Object?>{for (final e in rules.entries) e.key: e.value.toJson()},
        'tasks': <String, Object?>{for (final e in tasks.entries) e.key: e.value.toJson()},
        'tags': <String, Object?>{for (final e in tags.entries) e.key: e.value.toJson()},
        'entityTagIds': <String, Object?>{
          for (final e in entityTagIds.entries) e.key: (e.value.toList()..sort()),
        },
        'savedViews': <String, Object?>{for (final e in savedViews.entries) e.key: e.value.toJson()},
        'trash': <String, Object?>{for (final e in trash.entries) e.key: e.value.toJson()},
        'devices': <String, Object?>{for (final e in devices.entries) e.key: e.value.toJson()},
        'smartisProposals': <String, Object?>{for (final e in smartisProposals.entries) e.key: e.value},
        'smartisSignals': <String, Object?>{for (final e in smartisSignals.entries) e.key: e.value},
        'posShifts': <String, Object?>{for (final e in posShifts.entries) e.key: e.value.toJson()},
        'posSales': <String, Object?>{for (final e in posSales.entries) e.key: e.value.toJson()},
        'posPayments': <String, Object?>{for (final e in posPayments.entries) e.key: e.value.toJson()},
        'posReceipts': <String, Object?>{for (final e in posReceipts.entries) e.key: e.value.toJson()},
        'posRefunds': <String, Object?>{for (final e in posRefunds.entries) e.key: e.value.toJson()},
        'movementEvents': movementEvents.map((m) => m.toJson()).toList(growable: false),
        'codeScanAudits': codeScanAudits,
      };

  Future<SignedStateSnapshot> exportSignedSnapshot({
    required EnvelopeSigner signer,
    required String createdAt,
  }) async {
    final json = toCanonicalStateJson();
    final stateHash = CanonicalJson.sha256Hex(json);
    final body = <String, Object?>{
      'revision': revision,
      'headHash': headHash,
      'stateHash': stateHash,
      'createdAt': createdAt,
    };
    final sig = await signer.sign(CanonicalJson.sha256Hex(body));
    return SignedStateSnapshot(
      revision: revision,
      headHash: headHash,
      stateHash: stateHash,
      createdAt: createdAt,
      stateJson: json,
      signature: sig,
    );
  }

  List<Placement> activePlacementsForItem(String itemId) {
    final bucket = _activePlacementsByItem[itemId];
    if (bucket == null || bucket.isEmpty) return const <Placement>[];
    return bucket.values.toList(growable: false);
  }

  List<Placement> activePlacementsAt(String itemId, String nodeId) {
    final bucket = _activePlacementsByItemNode['$itemId::$nodeId'];
    if (bucket == null || bucket.isEmpty) return const <Placement>[];
    return bucket.values.toList(growable: false);
  }

  bool hasActivePlacementsInNode(String nodeId) {
    final bucket = _activePlacementsByNode[nodeId];
    return bucket != null && bucket.isNotEmpty;
  }

  double activeReservedQuantity(String itemId, String nodeId) {
    final bucket = _activeReservationsByItemNode['$itemId::$nodeId'];
    if (bucket == null || bucket.isEmpty) return 0.0;
    var sum = 0.0;
    for (final r in bucket.values) {
      sum += r.quantity;
    }
    return sum;
  }

  List<PaymentIntent> paymentsForSale(String saleId) {
    final bucket = _paymentsBySale[saleId];
    if (bucket == null || bucket.isEmpty) return const <PaymentIntent>[];
    return bucket.values.toList(growable: false);
  }

  List<String> effectivePermissionsFor(String userId) {
    final user = users[userId];
    if (user == null) throw DomainError('USER_NOT_FOUND', 'Unknown user: $userId');
    final perms = <String>{};
    for (final rid in user.roleIds) {
      final role = roles[rid];
      if (role != null) perms.addAll(role.permissions);
    }
    final list = perms.toList()..sort();
    return List<String>.unmodifiable(list);
  }
}
