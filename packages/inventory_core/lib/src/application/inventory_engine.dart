import 'package:meta/meta.dart';

import '../contracts/crypto.dart';
import '../contracts/event_envelope.dart';
import '../contracts/hlc.dart';
import '../contracts/pos_adapters.dart';
import '../contracts/sync_protocol.dart';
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
import '../domain/permissions.dart';
import '../domain/primitives.dart';
import 'audit.dart';
import 'integrity.dart';
import 'ports.dart';
import 'projection.dart';

part 'inventory_engine_extensions.dart';

@immutable
final class CurrentInventoryRow {
  final Item item;
  final ItemType itemType;
  final Placement placement;
  final StorageNode node;
  final List<StorageNode> path;
  final double reservedQuantity;
  final double availableQuantity;

  CurrentInventoryRow({
    required this.item,
    required this.itemType,
    required this.placement,
    required this.node,
    required List<StorageNode> path,
    required this.reservedQuantity,
    required this.availableQuantity,
  }) : path = List<StorageNode>.unmodifiable(path);
}

@immutable
final class InventoryAutomationContext {
  final List<StorageNode> nodes;
  final List<ItemType> itemTypes;
  final List<Item> items;
  final List<Placement> placements;
  final List<CurrentInventoryRow> currentInventory;
  final List<Rule> rules;
  final List<Relation> relations;
  final List<Reservation> reservations;
  final List<ObjectCode> codes;
  final List<Task> tasks;

  InventoryAutomationContext({
    required List<StorageNode> nodes,
    required List<ItemType> itemTypes,
    required List<Item> items,
    required List<Placement> placements,
    required List<CurrentInventoryRow> currentInventory,
    required List<Rule> rules,
    required List<Relation> relations,
    required List<Reservation> reservations,
    required List<ObjectCode> codes,
    required List<Task> tasks,
  })  : nodes = List<StorageNode>.unmodifiable(nodes),
        itemTypes = List<ItemType>.unmodifiable(itemTypes),
        items = List<Item>.unmodifiable(items),
        placements = List<Placement>.unmodifiable(placements),
        currentInventory = List<CurrentInventoryRow>.unmodifiable(currentInventory),
        rules = List<Rule>.unmodifiable(rules),
        relations = List<Relation>.unmodifiable(relations),
        reservations = List<Reservation>.unmodifiable(reservations),
        codes = List<ObjectCode>.unmodifiable(codes),
        tasks = List<Task>.unmodifiable(tasks);
}

@immutable
final class CodeResolution {
  final ObjectCode code;
  final StorageNode? node;
  final ItemType? itemType;
  final Item? item;
  final Reservation? reservation;

  const CodeResolution({
    required this.code,
    this.node,
    this.itemType,
    this.item,
    this.reservation,
  });
}

@immutable
final class ConsumptionResult {
  final EventEnvelope event;
  final double consumedQuantity;
  final double remainingQuantity;
  final Placement? remainingPlacement;
  final ItemStatus itemStatus;

  const ConsumptionResult({
    required this.event,
    required this.consumedQuantity,
    required this.remainingQuantity,
    required this.remainingPlacement,
    required this.itemStatus,
  });
}

@immutable
final class CountResult {
  final EventEnvelope countEvent;
  final EventEnvelope? adjustmentEvent;
  final double expectedQuantity;
  final double countedQuantity;
  final double delta;
  final bool adjusted;
  final Placement? currentPlacement;
  final Task? discrepancyTask;

  const CountResult({
    required this.countEvent,
    this.adjustmentEvent,
    required this.expectedQuantity,
    required this.countedQuantity,
    required this.delta,
    required this.adjusted,
    this.currentPlacement,
    this.discrepancyTask,
  });
}

@immutable
final class ReceiveResult {
  final EventEnvelope event;
  final double receivedQuantity;
  final Item item;
  final Placement placement;
  final Task? resolvedTask;

  const ReceiveResult({
    required this.event,
    required this.receivedQuantity,
    required this.item,
    required this.placement,
    this.resolvedTask,
  });
}

@immutable
final class ReservationResult {
  final Reservation reservation;
  final EventEnvelope event;
  final double availableQuantity;

  const ReservationResult({
    required this.reservation,
    required this.event,
    required this.availableQuantity,
  });
}

@immutable
final class FulfillmentResult {
  final Reservation reservation;
  final EventEnvelope consumedEvent;
  final EventEnvelope fulfillmentEvent;
  final double consumedQuantity;
  final double remainingQuantity;
  final Placement? remainingPlacement;
  final ItemStatus itemStatus;

  const FulfillmentResult({
    required this.reservation,
    required this.consumedEvent,
    required this.fulfillmentEvent,
    required this.consumedQuantity,
    required this.remainingQuantity,
    required this.remainingPlacement,
    required this.itemStatus,
  });
}

@immutable
final class SaleCompletionResult {
  final SaleOrder sale;
  final FiscalReceipt? fiscalReceipt;
  final List<EventEnvelope> committedEvents;
  final bool printed;

  SaleCompletionResult({
    required this.sale,
    required this.fiscalReceipt,
    required List<EventEnvelope> committedEvents,
    required this.printed,
  }) : committedEvents = List<EventEnvelope>.unmodifiable(committedEvents);
}

@immutable
final class DeviceIngestionResult {
  final DeviceIdentity device;
  final EventEnvelope telemetryEvent;
  final CodeResolution? resolvedCode;
  final Task? createdTask;

  const DeviceIngestionResult({
    required this.device,
    required this.telemetryEvent,
    this.resolvedCode,
    this.createdTask,
  });
}

final class _PendingEvent {
  final String? eventId;
  final DomainEventType eventType;
  final AggregateType aggregateType;
  final String aggregateId;
  final int entityVersion;
  final Map<String, Object?> payload;

  const _PendingEvent({
    this.eventId,
    required this.eventType,
    required this.aggregateType,
    required this.aggregateId,
    required this.entityVersion,
    required this.payload,
  });
}

/// Authoritative Event-Sourced InventoryOS Application Engine.
final class InventoryEngine {
  final EventStore eventStore;
  final EnvelopeSigner signer;
  final SnapshotStore? snapshotStore;
  final Clock clock;
  final IdGenerator ids;
  final SecurityMode securityMode;
  final String localDeviceId;
  final int scanRateLimitPerMinute;
  final PaymentAdapter? paymentAdapter;
  final FiscalAdapter? fiscalAdapter;
  final PrinterAdapter? printerAdapter;

  InventoryState _state = InventoryState();
  Hlc _hlc;
  final Map<String, List<int>> _scanWindowsMs = <String, List<int>>{};

  InventoryEngine({
    required this.eventStore,
    required this.signer,
    this.snapshotStore,
    this.clock = const SystemClock(),
    IdGenerator? ids,
    this.securityMode = SecurityMode.secured,
    this.localDeviceId = 'local-node',
    this.scanRateLimitPerMinute = 120,
    this.paymentAdapter,
    this.fiscalAdapter,
    this.printerAdapter,
  })  : ids = ids ?? RandomIdGenerator(),
        _hlc = Hlc.initial(localDeviceId, clock.nowUtc().millisecondsSinceEpoch);

  InventoryState get state => _state;
  Hlc get currentHlc => _hlc;
  int get currentRevision => _state.revision;
  String get headHash => _state.headHash;

  /// Advances the engine's Hybrid Logical Clock from a remote client HLC.
  Hlc receiveRemoteHlc(Hlc remoteHlc) {
    _hlc = _hlc.receive(remoteHlc, clock.nowUtc().millisecondsSinceEpoch);
    return _hlc;
  }

  /// Rehydrates in-memory projection deterministically from authoritative EventStore.
  /// Uses a cryptographically verified checkpoint + verified tail delta fast-path when available,
  /// automatically falling back to full event-log replay if no valid checkpoint exists.
  Future<void> rebuildFromStore() async {
    final effectiveSnapStore = snapshotStore ?? (eventStore is SnapshotStore ? eventStore as SnapshotStore : null);
    if (effectiveSnapStore != null) {
      final snapshot = await effectiveSnapStore.loadLatest();
      if (snapshot != null && await snapshot.verifyIntegrity(signer)) {
        final latestRev = await eventStore.latestRevision();
        var anchorValid = snapshot.revision >= 0 && snapshot.revision <= latestRev;
        EventEnvelope? anchorEvent;
        if (anchorValid) {
          if (snapshot.revision == 0) {
            anchorValid = snapshot.headHash == HashChainConstants.genesisHash;
          } else {
            final anchorList = await eventStore.readAfterRevision(snapshot.revision - 1, limit: 1);
            if (anchorList.isEmpty ||
                anchorList.first.revision != snapshot.revision ||
                anchorList.first.eventHash != snapshot.headHash ||
                !(await anchorList.first.verifyIntegrity(signer))) {
              anchorValid = false;
            } else {
              anchorEvent = anchorList.first;
            }
          }
        }
        if (anchorValid) {
          final tail = await eventStore.readAfterRevision(snapshot.revision);
          var tailValid = true;
          var expectedPrev = snapshot.headHash;
          var expectedRev = snapshot.revision + 1;
          for (final env in tail) {
            if (env.revision != expectedRev ||
                env.prevHash != expectedPrev ||
                !(await env.verifyIntegrity(signer))) {
              tailValid = false;
              break;
            }
            expectedPrev = env.eventHash;
            expectedRev++;
          }
          if (tailValid && expectedRev - 1 == latestRev) {
            final hydrated = InventoryState.fromSnapshotJson(snapshot.stateJson);
            for (final env in tail) {
              hydrated.apply(env);
            }
            _state = hydrated;
            if (tail.isNotEmpty) {
              _hlc = _hlc.receive(tail.last.hlc, clock.nowUtc().millisecondsSinceEpoch, driftGuardMs: null);
            } else if (anchorEvent != null) {
              _hlc = _hlc.receive(anchorEvent.hlc, clock.nowUtc().millisecondsSinceEpoch, driftGuardMs: null);
            }
            return;
          }
        }
      }
    }

    final all = await eventStore.readAll();
    _state = InventoryState.replay(all);
    if (all.isNotEmpty) {
      _hlc = _hlc.receive(all.last.hlc, clock.nowUtc().millisecondsSinceEpoch, driftGuardMs: null);
    }
  }

  /// Enforces strict secured mode and granular RBAC permissions.
  void authorize(RequestContext ctx, String requiredPermission, {bool allowBootstrap = true}) {
    final actorId = ctx.actorId?.trim();
    if (actorId == null || actorId.isEmpty) {
      if (securityMode == SecurityMode.bootstrap && allowBootstrap) {
        return;
      }
      throw const DomainError(
        'ACTOR_REQUIRED',
        'Authenticated actorId is required in secured mode',
      );
    }
    final user = _state.users[actorId];
    if (user == null) {
      throw DomainError('UNAUTHORIZED', 'Unknown actor: $actorId');
    }
    if (user.status != UserStatus.active) {
      throw DomainError('USER_SUSPENDED', 'Actor "$actorId" is suspended');
    }
    final perms = _state.effectivePermissionsFor(actorId);
    if (!perms.contains(requiredPermission)) {
      throw DomainError(
        'FORBIDDEN',
        'Actor "$actorId" lacks required permission "$requiredPermission"',
      );
    }
  }

  void authorizeAny(RequestContext ctx, List<String> anyPermissions) {
    final actorId = ctx.actorId?.trim();
    if (actorId == null || actorId.isEmpty) {
      if (securityMode == SecurityMode.bootstrap) return;
      throw const DomainError('ACTOR_REQUIRED', 'Authenticated actorId is required in secured mode');
    }
    final user = _state.users[actorId];
    if (user == null) throw DomainError('UNAUTHORIZED', 'Unknown actor: $actorId');
    if (user.status != UserStatus.active) throw DomainError('USER_SUSPENDED', 'Actor "$actorId" is suspended');
    final perms = _state.effectivePermissionsFor(actorId);
    for (final perm in anyPermissions) {
      if (perms.contains(perm)) return;
    }
    throw DomainError(
      'FORBIDDEN',
      'Actor "$actorId" lacks any of required permissions: ${anyPermissions.join(", ")}',
    );
  }

  Future<List<EventEnvelope>> _commitBatch(
    RequestContext ctx,
    List<_PendingEvent> pending, {
    String? causalTransactionId,
    Hlc? remoteHlc,
  }) async {
    assertDomain(pending.isNotEmpty, 'EMPTY_BATCH', 'Cannot commit empty event batch');
    final now = clock.nowUtc();
    final nowMs = now.millisecondsSinceEpoch;
    final nowIso = now.toIso8601String();
    final baseRev = _state.revision;
    var prevHash = _state.headHash;
    var rev = baseRev;
    final device = ctx.deviceId.trim().isEmpty ? localDeviceId : ctx.deviceId.trim();
    final isBootstrap = securityMode == SecurityMode.bootstrap && (ctx.actorId == null || ctx.actorId!.trim().isEmpty);

    var nextHlc = remoteHlc != null ? _hlc.receive(remoteHlc, nowMs) : _hlc;
    final envelopes = <EventEnvelope>[];
    for (var i = 0; i < pending.length; i++) {
      final item = pending[i];
      nextHlc = nextHlc.tick(nowMs);
      rev++;
      final eventId = item.eventId ?? ids.nextId('evt');
      final idemKey = ctx.idempotencyKey != null
          ? (pending.length == 1 ? ctx.idempotencyKey! : '${ctx.idempotencyKey!}#$i')
          : eventId;
      final env = await EventEnvelope.seal(
        revision: rev,
        eventId: eventId,
        eventType: item.eventType,
        aggregateType: item.aggregateType,
        aggregateId: item.aggregateId,
        hlc: nextHlc,
        occurredAt: nowIso,
        originDeviceId: device,
        actorId: ctx.actorId?.trim().isEmpty ?? true ? null : ctx.actorId!.trim(),
        bootstrapMode: isBootstrap,
        causalTransactionId: causalTransactionId,
        baseRevision: ctx.baseRevision ?? baseRev,
        entityVersion: item.entityVersion,
        idempotencyKey: idemKey,
        prevHash: prevHash,
        payload: item.payload,
        signer: signer,
      );
      envelopes.add(env);
      prevHash = env.eventHash;
    }

    await eventStore.appendBatch(envelopes, expectedBaseRevision: baseRev);
    for (final env in envelopes) {
      _state.apply(env);
    }
    _hlc = nextHlc;
    return envelopes;
  }

  /// Appends a SMARTIS proposal/signal lifecycle event through the authoritative log.
  Future<EventEnvelope> recordSmartisEvent({
    required RequestContext ctx,
    required DomainEventType eventType,
    required AggregateType aggregateType,
    required String aggregateId,
    required int entityVersion,
    required Map<String, Object?> payload,
    required String requiredPermission,
  }) async {
    authorize(ctx, requiredPermission);
    final committed = await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: eventType,
        aggregateType: aggregateType,
        aggregateId: aggregateId,
        entityVersion: entityVersion,
        payload: payload,
      ),
    ]);
    return committed.single;
  }

  /// Records a sync_conflict task attributed to the authenticated sync actor
  /// (requires `sync:push`, never escalates privileges to admin).
  Future<Task> recordSyncConflictTask({
    required RequestContext ctx,
    required String title,
    required String description,
    String? relatedItemId,
    String? relatedNodeId,
    Map<String, Object?>? metadata,
    Hlc? remoteHlc,
  }) async {
    authorize(ctx, Permissions.syncPush, allowBootstrap: false);
    final validItemId = relatedItemId != null && _state.items.containsKey(relatedItemId) ? relatedItemId : null;
    final validNodeId = relatedNodeId != null && _state.nodes.containsKey(relatedNodeId) ? relatedNodeId : null;
    final id = ids.nextId('task');
    await _commitBatch(
      ctx,
      <_PendingEvent>[
        _PendingEvent(
          eventType: DomainEventType.taskCreated,
          aggregateType: AggregateType.task,
          aggregateId: id,
          entityVersion: 1,
          payload: <String, Object?>{
            'kind': TaskKind.syncConflict.wireName,
            'severity': TaskSeverity.critical.name,
            'source': TaskSource.sync.wireName,
            'title': normalizeName(title, 'task.title'),
            'description': normalizeName(description, 'task.description'),
            'relatedItemId': validItemId,
            'relatedNodeId': validNodeId,
            'relatedEventId': null,
            'metadata': freezeMetadata(metadata),
          },
        ),
      ],
      remoteHlc: remoteHlc,
    );
    return _state.tasks[id]!;
  }

  // ---- RBAC ----

  Future<Role> createRole({
    required RequestContext ctx,
    required String name,
    required List<String> permissions,
    Map<String, Object?>? metadata,
    String? explicitId,
  }) async {
    authorize(ctx, Permissions.usersManage);
    final normalizedName = normalizeName(name, 'role.name');
    final duplicate = _state.roles.values.any((r) => r.name.toLowerCase() == normalizedName.toLowerCase());
    assertDomain(!duplicate, 'DUPLICATE_ROLE_NAME', 'Role "$normalizedName" already exists');
    final normPerms = Permissions.normalize(permissions);
    assertDomain(normPerms.isNotEmpty, 'ROLE_PERMISSIONS_REQUIRED', 'Role must contain at least one permission');
    final id = explicitId ?? ids.nextId('role');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.roleCreated,
        aggregateType: AggregateType.role,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'name': normalizedName,
          'permissions': normPerms,
          'metadata': freezeMetadata(metadata),
        },
      ),
    ]);
    return _state.roles[id]!;
  }

  Future<User> createUser({
    required RequestContext ctx,
    required String displayName,
    List<String> roleIds = const <String>[],
    Map<String, Object?>? metadata,
    String? explicitId,
  }) async {
    authorize(ctx, Permissions.usersManage);
    final cleanName = normalizeName(displayName, 'user.displayName');
    for (final rid in roleIds) {
      assertDomain(_state.roles.containsKey(rid), 'ROLE_NOT_FOUND', 'Unknown role: $rid');
    }
    final id = explicitId ?? ids.nextId('user');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.userCreated,
        aggregateType: AggregateType.user,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'displayName': cleanName,
          'roleIds': roleIds,
          'metadata': freezeMetadata(metadata),
        },
      ),
    ]);
    return _state.users[id]!;
  }

  Future<User> assignUserRole({
    required RequestContext ctx,
    required String userId,
    required String roleId,
  }) async {
    authorize(ctx, Permissions.usersManage);
    final user = _requireUser(userId);
    assertDomain(_state.roles.containsKey(roleId), 'ROLE_NOT_FOUND', 'Unknown role: $roleId');
    assertDomain(user.status == UserStatus.active, 'USER_NOT_ACTIVE', 'Only active users can receive roles');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.userRoleAssigned,
        aggregateType: AggregateType.user,
        aggregateId: userId,
        entityVersion: user.version + 1,
        payload: <String, Object?>{'roleId': roleId},
      ),
    ]);
    return _state.users[userId]!;
  }

  Future<User> suspendUser({required RequestContext ctx, required String userId}) async {
    authorize(ctx, Permissions.usersManage);
    final user = _requireUser(userId);
    assertDomain(user.status == UserStatus.active, 'USER_NOT_ACTIVE', 'Only active users can be suspended');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.userSuspended,
        aggregateType: AggregateType.user,
        aggregateId: userId,
        entityVersion: user.version + 1,
        payload: const <String, Object?>{},
      ),
    ]);
    return _state.users[userId]!;
  }

  Future<User> activateUser({required RequestContext ctx, required String userId}) async {
    authorize(ctx, Permissions.usersManage);
    final user = _requireUser(userId);
    assertDomain(user.status == UserStatus.suspended, 'USER_NOT_SUSPENDED', 'Only suspended users can be activated');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.userActivated,
        aggregateType: AggregateType.user,
        aggregateId: userId,
        entityVersion: user.version + 1,
        payload: const <String, Object?>{},
      ),
    ]);
    return _state.users[userId]!;
  }
  // ---- NODES & CODES ----

  Future<StorageNode> createNode({
    required RequestContext ctx,
    required String name,
    required NodeKind kind,
    String? parentId,
    List<String>? labels,
    Map<String, Object?>? metadata,
    String? explicitId,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final cleanName = normalizeName(name, 'node.name');
    if (parentId != null) {
      _requireActiveNode(parentId);
    }
    final id = explicitId ?? ids.nextId('node');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.nodeCreated,
        aggregateType: AggregateType.node,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'name': cleanName,
          'kind': kind.name,
          'parentId': parentId,
          'labels': freezeLabels(labels),
          'metadata': freezeMetadata(metadata),
        },
      ),
    ]);
    return _state.nodes[id]!;
  }

  Future<ObjectCode> assignCode({
    required RequestContext ctx,
    required String value,
    ObjectCodeKind kind = ObjectCodeKind.qr,
    required ObjectCodeTarget target,
    String? explicitId,
  }) async {
    authorize(ctx, Permissions.codesManage);
    final normalized = normalizeName(value, 'objectCode.value');
    _assertCodeTargetExists(target);
    final alreadyActive = _state.codes.values.any(
      (c) => c.status == ObjectCodeStatus.active && c.value == normalized,
    );
    assertDomain(!alreadyActive, 'DUPLICATE_ACTIVE_CODE', 'Active code "$normalized" is already assigned');
    final id = explicitId ?? ids.nextId('code');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.codeAssigned,
        aggregateType: AggregateType.code,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'value': normalized,
          'kind': kind.name,
          'target': target.toJson(),
        },
      ),
    ]);
    return _state.codes[id]!;
  }

  Future<ObjectCode> revokeCode({
    required RequestContext ctx,
    required String codeId,
    required String reason,
  }) async {
    authorize(ctx, Permissions.codesManage);
    final code = _state.codes[codeId];
    assertDomain(code != null, 'CODE_NOT_FOUND', 'Unknown code: $codeId');
    assertDomain(code!.status == ObjectCodeStatus.active, 'CODE_NOT_ACTIVE', 'Only active codes can be revoked');
    final cleanReason = normalizeName(reason, 'revokeReason');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.codeRevoked,
        aggregateType: AggregateType.code,
        aggregateId: codeId,
        entityVersion: code.version + 1,
        payload: <String, Object?>{'reason': cleanReason},
      ),
    ]);
    return _state.codes[codeId]!;
  }

  /// Resolves a scanned code value. Requires `codes:scan` or `inventory:read`,
  /// enforces per-actor/device scan rate limits, and writes an immutable `code_scanned` audit event (Gap #10).
  Future<CodeResolution> resolveCode({
    required RequestContext ctx,
    required String value,
  }) async {
    authorizeAny(ctx, const <String>[Permissions.codesScan, Permissions.inventoryRead]);
    _enforceScanRateLimit(ctx);
    final normalized = normalizeName(value, 'objectCode.value');
    final code = _state.codes.values.cast<ObjectCode?>().firstWhere(
          (c) => c != null && c.status == ObjectCodeStatus.active && c.value == normalized,
          orElse: () => null,
        );
    assertDomain(code != null, 'CODE_NOT_FOUND', 'No active code found for value "$normalized"');

    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.codeScanned,
        aggregateType: AggregateType.code,
        aggregateId: code!.id,
        entityVersion: code.version,
        payload: <String, Object?>{
          'value': normalized,
          'targetKind': code.target.kind.name,
          'targetId': code.target.id,
        },
      ),
    ]);

    return switch (code.target.kind) {
      ObjectCodeTargetKind.node => CodeResolution(code: code, node: _state.nodes[code.target.id]),
      ObjectCodeTargetKind.itemType => CodeResolution(code: code, itemType: _state.itemTypes[code.target.id]),
      ObjectCodeTargetKind.item => CodeResolution(code: code, item: _state.items[code.target.id]),
      ObjectCodeTargetKind.reservation => CodeResolution(code: code, reservation: _state.reservations[code.target.id]),
    };
  }

  // ---- ITEM TYPES, ITEMS, PLACEMENTS, MOVEMENTS ----

  Future<ItemType> createItemType({
    required RequestContext ctx,
    required String sku,
    required String name,
    TrackingMode trackingMode = TrackingMode.instance,
    String unit = 'each',
    int? defaultPriceMinor,
    String? currency,
    List<String>? labels,
    Map<String, Object?>? metadata,
    String? explicitId,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final cleanSku = normalizeName(sku, 'itemType.sku');
    final dup = _state.itemTypes.values.any((t) => t.sku.toLowerCase() == cleanSku.toLowerCase());
    assertDomain(!dup, 'DUPLICATE_SKU', 'SKU "$cleanSku" already exists');
    if (defaultPriceMinor != null) assertNonNegativeMinor(defaultPriceMinor, 'defaultPriceMinor');
    if (currency != null) assertCurrencyCode(currency);
    final id = explicitId ?? ids.nextId('itype');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.itemTypeCreated,
        aggregateType: AggregateType.itemType,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'sku': cleanSku,
          'name': normalizeName(name, 'itemType.name'),
          'trackingMode': trackingMode.name,
          'unit': normalizeName(unit, 'itemType.unit'),
          'defaultPriceMinor': defaultPriceMinor,
          'currency': currency,
          'labels': freezeLabels(labels),
          'metadata': freezeMetadata(metadata),
        },
      ),
    ]);
    return _state.itemTypes[id]!;
  }

  Future<Item> createItem({
    required RequestContext ctx,
    required String typeId,
    double quantity = 1,
    String? label,
    Map<String, Object?>? metadata,
    String? reason,
    String? explicitId,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final itemType = _state.itemTypes[typeId];
    assertDomain(itemType != null, 'ITEM_TYPE_NOT_FOUND', 'Unknown itemType: $typeId');
    assertPositiveQuantity(quantity);
    if (itemType!.trackingMode == TrackingMode.instance) {
      assertDomain(quantity == 1, 'INSTANCE_QUANTITY_MUST_BE_ONE', 'Instance-tracked items must have quantity 1');
    }
    final id = explicitId ?? ids.nextId('item');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.itemCreated,
        aggregateType: AggregateType.item,
        aggregateId: id,
        entityVersion: 1,
        payload: <String, Object?>{
          'typeId': typeId,
          'quantity': quantity,
          'label': label == null ? null : normalizeName(label, 'item.label'),
          'metadata': freezeMetadata(metadata),
          'reason': reason,
        },
      ),
    ]);
    return _state.items[id]!;
  }

  Future<Placement> placeItem({
    required RequestContext ctx,
    required String itemId,
    required String nodeId,
    double? quantity,
    String? reason,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final item = _requireActiveItem(itemId);
    _requireActiveNode(nodeId);
    final active = _state.activePlacementsForItem(itemId);
    final reqQty = quantity ?? item.quantity;
    assertPositiveQuantity(reqQty);
    final placedQty = active.fold<double>(0, (s, p) => s + p.quantity);
    assertDomain(
      placedQty + reqQty <= item.quantity + 1e-9,
      'ITEM_PLACEMENT_QUANTITY_EXCEEDED',
      'Active placement quantity cannot exceed item quantity',
    );
    final alreadyAtNode = active.any((p) => p.nodeId == nodeId);
    assertDomain(!alreadyAtNode, 'ITEM_ALREADY_AT_NODE', 'Item already has an active placement at node $nodeId');
    final placementId = ids.nextId('pl');
    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.itemPlaced,
        aggregateType: AggregateType.item,
        aggregateId: itemId,
        entityVersion: item.version + 1,
        payload: <String, Object?>{
          'placementId': placementId,
          'toNodeId': nodeId,
          'quantity': reqQty,
          'reason': reason,
        },
      ),
    ]);
    return _state.placements[placementId]!;
  }

  /// Moves item completely or partially (split), merging cleanly if an active placement already exists at [toNodeId].
  Future<Placement> moveItem({
    required RequestContext ctx,
    required String itemId,
    String? fromNodeId,
    required String toNodeId,
    double? quantity,
    String? reason,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final item = _requireActiveItem(itemId);
    _requireActiveNode(toNodeId);
    if (fromNodeId != null) _requireActiveNode(fromNodeId);

    final active = _state.activePlacementsForItem(itemId);
    assertDomain(active.isNotEmpty, 'ITEM_NOT_PLACED', 'Item has no active placement to move');
    final source = _resolveSourcePlacement(active, fromNodeId);
    assertDomain(source.nodeId != toNodeId, 'ITEM_ALREADY_AT_NODE', 'Item is already placed at destination node');

    final moveQty = quantity ?? source.quantity;
    assertPositiveQuantity(moveQty);
    final reserved = _state.activeReservedQuantity(itemId, source.nodeId);
    final available = source.quantity - reserved;
    assertDomain(
      moveQty <= available + 1e-9,
      'INSUFFICIENT_PLACEMENT_QUANTITY',
      'Move quantity ($moveQty) exceeds available quantity ($available)',
    );

    final remainingQty = source.quantity - moveQty;
    final remainingPlacementId = remainingQty > 1e-9 ? ids.nextId('pl') : null;
    final existingDest = active.cast<Placement?>().firstWhere(
          (p) => p != null && p.nodeId == toNodeId,
          orElse: () => null,
        );
    final newPlacementId = ids.nextId('pl');
    final newDestQty = moveQty + (existingDest?.quantity ?? 0);

    await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.itemMoved,
        aggregateType: AggregateType.item,
        aggregateId: itemId,
        entityVersion: item.version + 1,
        payload: <String, Object?>{
          'closedPlacementId': source.id,
          'fromNodeId': source.nodeId,
          'toNodeId': toNodeId,
          'quantity': moveQty,
          'remainingPlacementId': remainingPlacementId,
          'remainingQuantity': remainingQty > 1e-9 ? remainingQty : null,
          'mergedClosedPlacementId': existingDest?.id,
          'newPlacementId': newPlacementId,
          'newPlacementQuantity': newDestQty,
          'reason': reason,
        },
      ),
    ]);
    return _state.placements[newPlacementId]!;
  }

  /// Receives stock into [nodeId].
  /// Closes Security Gap #7: if [resolveTaskId] is provided, strictly validates that the task
  /// is open, has kind `count_discrepancy`, and matches BOTH `relatedItemId == itemId` and `relatedNodeId == nodeId`.
  Future<ReceiveResult> receiveItem({
    required RequestContext ctx,
    required String itemId,
    required String nodeId,
    required double quantity,
    String? reason,
    String? resolveTaskId,
    String? resolution,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final item = _requireActiveItem(itemId);
    _requireActiveNode(nodeId);
    assertPositiveQuantity(quantity);

    Task? taskToResolve;
    if (resolveTaskId != null) {
      authorize(ctx, Permissions.tasksManage);
      taskToResolve = _requireTask(resolveTaskId);
      assertDomain(taskToResolve.status == TaskStatus.open, 'TASK_NOT_OPEN', 'Task is not open');
      assertDomain(
        taskToResolve.kind == TaskKind.countDiscrepancy,
        'TASK_KIND_MISMATCH',
        'receiveItem may only resolve count_discrepancy tasks, got ${taskToResolve.kind.wireName}',
      );
      assertDomain(
        taskToResolve.relatedItemId == itemId && taskToResolve.relatedNodeId == nodeId,
        'TASK_RELATION_MISMATCH',
        'Task $resolveTaskId is not bound to item $itemId at node $nodeId',
      );
    }

    final activeAtNode = _state.activePlacementsForItem(itemId).where((p) => p.nodeId == nodeId).toList();
    assertDomain(activeAtNode.length <= 1, 'DESTINATION_PLACEMENT_AMBIGUOUS', 'Multiple active placements at node');
    final existing = activeAtNode.isEmpty ? null : activeAtNode.first;
    final newPlacementId = ids.nextId('pl');
    final newPlacementQty = (existing?.quantity ?? 0) + quantity;
    final newItemQty = item.quantity + quantity;

    final pending = <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.itemReceived,
        aggregateType: AggregateType.item,
        aggregateId: itemId,
        entityVersion: item.version + 1,
        payload: <String, Object?>{
          'closedPlacementId': existing?.id,
          'newPlacementId': newPlacementId,
          'toNodeId': nodeId,
          'quantity': quantity,
          'newPlacementQuantity': newPlacementQty,
          'previousItemQuantity': item.quantity,
          'newItemQuantity': newItemQty,
          'reason': reason,
        },
      ),
    ];

    if (taskToResolve != null) {
      pending.add(_PendingEvent(
        eventType: DomainEventType.taskResolved,
        aggregateType: AggregateType.task,
        aggregateId: taskToResolve.id,
        entityVersion: taskToResolve.version + 1,
        payload: <String, Object?>{
          'resolution': normalizeName(resolution ?? 'Resolved by receive workflow', 'resolution'),
        },
      ));
    }

    final committed = await _commitBatch(ctx, pending);
    return ReceiveResult(
      event: committed.first,
      receivedQuantity: quantity,
      item: _state.items[itemId]!,
      placement: _state.placements[newPlacementId]!,
      resolvedTask: taskToResolve == null ? null : _state.tasks[taskToResolve.id],
    );
  }

  Future<ConsumptionResult> consumeItem({
    required RequestContext ctx,
    required String itemId,
    String? fromNodeId,
    double? quantity,
    String? reason,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final item = _requireActiveItem(itemId);
    if (fromNodeId != null) _requireActiveNode(fromNodeId);
    final active = _state.activePlacementsForItem(itemId);
    assertDomain(active.isNotEmpty, 'ITEM_NOT_PLACED', 'Item has no active placement to consume');
    final source = _resolveSourcePlacement(active, fromNodeId);

    final qty = quantity ?? source.quantity;
    assertPositiveQuantity(qty);
    final reserved = _state.activeReservedQuantity(itemId, source.nodeId);
    final available = source.quantity - reserved;
    assertDomain(
      qty <= available + 1e-9,
      'INSUFFICIENT_PLACEMENT_QUANTITY',
      'Consume quantity exceeds available source placement quantity',
    );
    final remainingQty = source.quantity - qty;
    final remPlacementId = remainingQty > 1e-9 ? ids.nextId('pl') : null;
    final totalActiveAfter = active.fold<double>(0, (s, p) => s + p.quantity) - qty;
    final itemQtyAfter = item.quantity - qty;
    assertDomain(itemQtyAfter >= -1e-9, 'ITEM_QUANTITY_UNDERFLOW', 'Consume quantity exceeds item quantity');
    final cleanItemQty = itemQtyAfter < 1e-9 ? 0.0 : itemQtyAfter;
    final statusAfter = totalActiveAfter <= 1e-9 && cleanItemQty <= 1e-9 ? ItemStatus.consumed : ItemStatus.active;

    final committed = await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.itemConsumed,
        aggregateType: AggregateType.item,
        aggregateId: itemId,
        entityVersion: item.version + 1,
        payload: <String, Object?>{
          'closedPlacementId': source.id,
          'fromNodeId': source.nodeId,
          'quantity': qty,
          'remainingPlacementId': remPlacementId,
          'remainingQuantity': remainingQty > 1e-9 ? remainingQty : null,
          'itemQuantityAfter': cleanItemQty,
          'itemStatusAfter': statusAfter.name,
          'reason': reason,
        },
      ),
    ]);
    return ConsumptionResult(
      event: committed.single,
      consumedQuantity: qty,
      remainingQuantity: remainingQty < 1e-9 ? 0.0 : remainingQty,
      remainingPlacement: remPlacementId == null ? null : _state.placements[remPlacementId],
      itemStatus: statusAfter,
    );
  }

  Future<CountResult> countItem({
    required RequestContext ctx,
    required String itemId,
    required String nodeId,
    required double countedQuantity,
    bool applyAdjustment = false,
    String? reason,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final item = _requireActiveItem(itemId);
    _requireActiveNode(nodeId);
    assertNonNegativeQuantity(countedQuantity);
    final active = _state.activePlacementsForItem(itemId);
    assertDomain(active.isNotEmpty, 'ITEM_NOT_PLACED', 'Item has no active placement to count');
    final source = _resolveSourcePlacement(active, nodeId);
    final expected = source.quantity;
    final delta = countedQuantity - expected;

    if (!applyAdjustment || delta == 0 || delta > 0) {
      final pending = <_PendingEvent>[
        _PendingEvent(
          eventType: DomainEventType.itemCounted,
          aggregateType: AggregateType.item,
          aggregateId: itemId,
          entityVersion: item.version,
          payload: <String, Object?>{
            'placementId': source.id,
            'nodeId': source.nodeId,
            'expectedQuantity': expected,
            'countedQuantity': countedQuantity,
            'delta': delta,
            'adjustmentRequested': applyAdjustment,
            'reason': reason,
          },
        ),
      ];
      String? taskId;
      if (delta != 0) {
        taskId = ids.nextId('task');
        pending.add(_PendingEvent(
          eventType: DomainEventType.taskCreated,
          aggregateType: AggregateType.task,
          aggregateId: taskId,
          entityVersion: 1,
          payload: <String, Object?>{
            'kind': TaskKind.countDiscrepancy.wireName,
            'severity': delta < 0 ? TaskSeverity.critical.name : TaskSeverity.warning.name,
            'source': TaskSource.inventoryCount.wireName,
            'title': 'Count discrepancy for ${item.label ?? item.id}',
            'description': 'Expected $expected, counted $countedQuantity (delta $delta) at node ${source.nodeId}',
            'relatedItemId': item.id,
            'relatedNodeId': source.nodeId,
            'metadata': <String, Object?>{
              'expectedQuantity': expected,
              'countedQuantity': countedQuantity,
              'delta': delta,
            },
          },
        ));
      }
      final committed = await _commitBatch(ctx, pending);
      return CountResult(
        countEvent: committed.first,
        expectedQuantity: expected,
        countedQuantity: countedQuantity,
        delta: delta,
        adjusted: false,
        currentPlacement: source,
        discrepancyTask: taskId == null ? null : _state.tasks[taskId],
      );
    }

    // Shortage with explicit applyAdjustment == true
    final adjustmentQty = delta.abs();
    final reserved = _state.activeReservedQuantity(itemId, source.nodeId);
    assertDomain(
      countedQuantity >= reserved - 1e-9,
      'COUNT_BELOW_RESERVED_QUANTITY',
      'Count cannot reduce placement below active reserved quantity',
    );
    final itemQtyAfter = item.quantity - adjustmentQty;
    assertDomain(itemQtyAfter >= -1e-9, 'ITEM_QUANTITY_UNDERFLOW', 'Adjustment quantity exceeds item quantity');
    final cleanItemQty = itemQtyAfter < 1e-9 ? 0.0 : itemQtyAfter;
    final statusAfter = cleanItemQty <= 1e-9 ? ItemStatus.consumed : ItemStatus.active;
    final adjustedPlacementId = countedQuantity > 1e-9 ? ids.nextId('pl') : null;

    final committed = await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.itemCounted,
        aggregateType: AggregateType.item,
        aggregateId: itemId,
        entityVersion: item.version,
        payload: <String, Object?>{
          'placementId': source.id,
          'nodeId': source.nodeId,
          'expectedQuantity': expected,
          'countedQuantity': countedQuantity,
          'delta': delta,
          'adjustmentRequested': true,
          'reason': reason,
        },
      ),
      _PendingEvent(
        eventType: DomainEventType.itemAdjusted,
        aggregateType: AggregateType.item,
        aggregateId: itemId,
        entityVersion: item.version + 1,
        payload: <String, Object?>{
          'closedPlacementId': source.id,
          'adjustedPlacementId': adjustedPlacementId,
          'nodeId': source.nodeId,
          'countedQuantity': countedQuantity,
          'adjustmentQuantity': adjustmentQty,
          'itemQuantityAfter': cleanItemQty,
          'itemStatusAfter': statusAfter.name,
          'reason': reason,
        },
      ),
    ]);
    return CountResult(
      countEvent: committed[0],
      adjustmentEvent: committed[1],
      expectedQuantity: expected,
      countedQuantity: countedQuantity,
      delta: delta,
      adjusted: true,
      currentPlacement: adjustedPlacementId == null ? null : _state.placements[adjustedPlacementId],
    );
  }

  // ---- RESERVATIONS ----

  Future<ReservationResult> reserveItem({
    required RequestContext ctx,
    required String itemId,
    String? fromNodeId,
    required double quantity,
    required String reason,
    String? explicitId,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    _requireActiveItem(itemId);
    if (fromNodeId != null) _requireActiveNode(fromNodeId);
    assertPositiveQuantity(quantity);
    final active = _state.activePlacementsForItem(itemId);
    assertDomain(active.isNotEmpty, 'ITEM_NOT_PLACED', 'Item has no active placement to reserve');
    final source = _resolveSourcePlacement(active, fromNodeId);
    final reserved = _state.activeReservedQuantity(itemId, source.nodeId);
    final available = source.quantity - reserved;
    assertDomain(
      quantity <= available + 1e-9,
      'INSUFFICIENT_AVAILABLE_QUANTITY',
      'Reservation quantity exceeds available placement quantity',
    );
    final resId = explicitId ?? ids.nextId('res');
    final committed = await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.itemReserved,
        aggregateType: AggregateType.reservation,
        aggregateId: resId,
        entityVersion: 1,
        payload: <String, Object?>{
          'itemId': itemId,
          'nodeId': source.nodeId,
          'placementId': source.id,
          'quantity': quantity,
          'reason': normalizeName(reason, 'reservation.reason'),
        },
      ),
    ]);
    return ReservationResult(
      reservation: _state.reservations[resId]!,
      event: committed.single,
      availableQuantity: available - quantity,
    );
  }

  Future<ReservationResult> releaseReservation({
    required RequestContext ctx,
    required String reservationId,
    required String reason,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final res = _requireReservation(reservationId);
    assertDomain(res.status == ReservationStatus.active, 'RESERVATION_NOT_ACTIVE', 'Reservation is not active');
    final committed = await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.reservationReleased,
        aggregateType: AggregateType.reservation,
        aggregateId: reservationId,
        entityVersion: res.version + 1,
        payload: <String, Object?>{'reason': normalizeName(reason, 'releaseReason')},
      ),
    ]);
    final placedAtNode = _state.activePlacementsForItem(res.itemId)
        .where((p) => p.nodeId == res.nodeId)
        .fold<double>(0, (s, p) => s + p.quantity);
    final stillReserved = _state.activeReservedQuantity(res.itemId, res.nodeId);
    return ReservationResult(
      reservation: _state.reservations[reservationId]!,
      event: committed.single,
      availableQuantity: placedAtNode - stillReserved,
    );
  }

  Future<FulfillmentResult> fulfillReservation({
    required RequestContext ctx,
    required String reservationId,
    required String reason,
  }) async {
    authorize(ctx, Permissions.inventoryWrite);
    final res = _requireReservation(reservationId);
    assertDomain(res.status == ReservationStatus.active, 'RESERVATION_NOT_ACTIVE', 'Reservation is not active');
    final item = _requireActiveItem(res.itemId);
    final activeAtNode = _state.activePlacementsForItem(res.itemId).where((p) => p.nodeId == res.nodeId).toList();
    assertDomain(activeAtNode.length == 1, 'SOURCE_PLACEMENT_MISSING', 'Expected single active placement at reserved node');
    final source = activeAtNode.first;
    assertDomain(
      res.quantity <= source.quantity + 1e-9,
      'INSUFFICIENT_PLACEMENT_QUANTITY',
      'Reservation quantity exceeds source placement quantity',
    );
    final remainingQty = source.quantity - res.quantity;
    final remPlacementId = remainingQty > 1e-9 ? ids.nextId('pl') : null;
    final totalActiveAfter = _state.activePlacementsForItem(item.id).fold<double>(0, (s, p) => s + p.quantity) - res.quantity;
    final itemQtyAfter = item.quantity - res.quantity;
    assertDomain(itemQtyAfter >= -1e-9, 'ITEM_QUANTITY_UNDERFLOW', 'Fulfillment exceeds item quantity');
    final cleanItemQty = itemQtyAfter < 1e-9 ? 0.0 : itemQtyAfter;
    final statusAfter = totalActiveAfter <= 1e-9 && cleanItemQty <= 1e-9 ? ItemStatus.consumed : ItemStatus.active;
    final cleanReason = normalizeName(reason, 'fulfillmentReason');

    final committed = await _commitBatch(ctx, <_PendingEvent>[
      _PendingEvent(
        eventType: DomainEventType.itemConsumed,
        aggregateType: AggregateType.item,
        aggregateId: item.id,
        entityVersion: item.version + 1,
        payload: <String, Object?>{
          'closedPlacementId': source.id,
          'fromNodeId': source.nodeId,
          'quantity': res.quantity,
          'remainingPlacementId': remPlacementId,
          'remainingQuantity': remainingQty > 1e-9 ? remainingQty : null,
          'itemQuantityAfter': cleanItemQty,
          'itemStatusAfter': statusAfter.name,
          'reason': cleanReason,
          'metadata': <String, Object?>{'reservationId': res.id},
        },
      ),
      _PendingEvent(
        eventType: DomainEventType.reservationFulfilled,
        aggregateType: AggregateType.reservation,
        aggregateId: res.id,
        entityVersion: res.version + 1,
        payload: <String, Object?>{
          'placementId': source.id,
          'reason': cleanReason,
        },
      ),
    ]);
    return FulfillmentResult(
      reservation: _state.reservations[res.id]!,
      consumedEvent: committed[0],
      fulfillmentEvent: committed[1],
      consumedQuantity: res.quantity,
      remainingQuantity: remainingQty < 1e-9 ? 0.0 : remainingQty,
      remainingPlacement: remPlacementId == null ? null : _state.placements[remPlacementId],
      itemStatus: statusAfter,
    );
  }
}
