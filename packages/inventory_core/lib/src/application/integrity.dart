import 'package:meta/meta.dart';

import '../contracts/crypto.dart';
import '../contracts/event_envelope.dart';
import '../contracts/sync_protocol.dart';
import '../domain/entities/object_code.dart';
import '../domain/entities/reservation.dart';
import '../domain/entities/storage_node.dart';
import 'ports.dart';
import 'projection.dart';

enum IntegritySeverity { warning, critical }

@immutable
final class IntegrityIssue {
  final String code;
  final IntegritySeverity severity;
  final String entityType;
  final String entityId;
  final String? relatedEntityId;
  final String message;

  const IntegrityIssue({
    required this.code,
    required this.severity,
    required this.entityType,
    required this.entityId,
    this.relatedEntityId,
    required this.message,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'code': code,
        'severity': severity.name,
        'entityType': entityType,
        'entityId': entityId,
        'relatedEntityId': relatedEntityId,
        'message': message,
      };
}

/// Comprehensive integrity verifier closing WarehouseOS invariants +
/// Security Gaps #8 (hash-chain, snapshot, receipt tamper detection) and #9 (strict actor integrity).
abstract final class IntegrityValidator {
  static Future<List<IntegrityIssue>> validate({
    required List<EventEnvelope> eventLog,
    required InventoryState state,
    required EnvelopeSigner verifier,
    SignedStateSnapshot? snapshot,
    List<OperationReceipt>? receipts,
    bool strictActorMode = true,
  }) async {
    final issues = <IntegrityIssue>[];

    // 1. Cryptographic Event-Log Hash Chain, Sequence & Signature Verification (Gap #8)
    var expectedPrevHash = HashChainConstants.genesisHash;
    var expectedRevision = 1;
    for (final env in eventLog) {
      if (env.revision != expectedRevision) {
        issues.add(IntegrityIssue(
          code: 'EVENT_LOG_GAP_OR_REORDER',
          severity: IntegritySeverity.critical,
          entityType: 'eventEnvelope',
          entityId: env.eventId,
          message: 'Expected revision $expectedRevision but found ${env.revision} (possible event deletion/reordering)',
        ));
      }
      if (env.prevHash != expectedPrevHash) {
        issues.add(IntegrityIssue(
          code: 'EVENT_HASH_CHAIN_BROKEN',
          severity: IntegritySeverity.critical,
          entityType: 'eventEnvelope',
          entityId: env.eventId,
          message: 'Envelope prevHash does not match previous eventHash',
        ));
      }
      final sigValid = await env.verifyIntegrity(verifier);
      if (!sigValid) {
        issues.add(IntegrityIssue(
          code: 'EVENT_TAMPER_DETECTED',
          severity: IntegritySeverity.critical,
          entityType: 'eventEnvelope',
          entityId: env.eventId,
          message: 'Envelope hash or cryptographic signature verification failed',
        ));
      }
      // Strict actor diagnostics (Gap #9): detect missing actor on non-bootstrap events
      if (strictActorMode && !env.bootstrapMode && (env.actorId == null || env.actorId!.trim().isEmpty)) {
        issues.add(IntegrityIssue(
          code: 'MISSING_EVENT_ACTOR',
          severity: IntegritySeverity.critical,
          entityType: 'eventEnvelope',
          entityId: env.eventId,
          message: 'Non-bootstrap event ${env.eventType.wireName} is missing actorId in strict mode',
        ));
      }
      if (env.actorId != null && !state.users.containsKey(env.actorId)) {
        issues.add(IntegrityIssue(
          code: 'ORPHAN_ACTOR_REFERENCE',
          severity: IntegritySeverity.critical,
          entityType: 'eventEnvelope',
          entityId: env.eventId,
          relatedEntityId: env.actorId,
          message: 'Event references missing user ${env.actorId}',
        ));
      }
      expectedPrevHash = env.eventHash;
      expectedRevision = env.revision + 1;
    }

    // 2. Snapshot Tamper & Role Escalation Detection (Gap #8)
    if (snapshot != null) {
      final snapValid = await snapshot.verifyIntegrity(verifier);
      if (!snapValid) {
        issues.add(IntegrityIssue(
          code: 'SNAPSHOT_TAMPER_DETECTED',
          severity: IntegritySeverity.critical,
          entityType: 'snapshot',
          entityId: 'rev-${snapshot.revision}',
          message: 'Snapshot stateHash or cryptographic signature verification failed',
        ));
      }
      final replaySubset = eventLog.where((e) => e.revision <= snapshot.revision);
      final replayedState = InventoryState.replay(replaySubset);
      final replayedHash = CanonicalJson.sha256Hex(replayedState.toCanonicalStateJson());
      if (replayedState.revision != snapshot.revision ||
          replayedHash != CanonicalJson.sha256Hex(snapshot.stateJson) ||
          replayedState.headHash != snapshot.headHash) {
        issues.add(IntegrityIssue(
          code: 'SNAPSHOT_LOG_DIVERGENCE',
          severity: IntegritySeverity.critical,
          entityType: 'snapshot',
          entityId: 'rev-${snapshot.revision}',
          message: 'Snapshot state diverges from authoritative event log (possible role escalation or offline tampering)',
        ));
      }
    }

    // 3. Receipt Tamper Detection (Gap #8)
    if (receipts != null) {
      for (final receipt in receipts) {
        final expectedKey = CollisionResistantKey.receiptKey(
          deviceId: receipt.deviceId,
          idempotencyKey: receipt.idempotencyKey,
        );
        final validSig = await receipt.verifyIntegrity(verifier);
        if (!validSig || expectedKey != receipt.receiptKey) {
          issues.add(IntegrityIssue(
            code: 'RECEIPT_TAMPER_DETECTED',
            severity: IntegritySeverity.critical,
            entityType: 'operationReceipt',
            entityId: receipt.receiptKey,
            message: 'Operation receipt signature or composite key is invalid',
          ));
        }
      }
    }

    // 4. Domain Referential & Quantity Invariants (WarehouseOS 100% parity)
    for (final node in state.nodes.values) {
      if (node.parentId != null && !state.nodes.containsKey(node.parentId)) {
        issues.add(IntegrityIssue(
          code: 'ORPHAN_NODE_PARENT',
          severity: IntegritySeverity.critical,
          entityType: 'node',
          entityId: node.id,
          relatedEntityId: node.parentId,
          message: 'Node "${node.name}" references missing parent node',
        ));
      }
      final cycle = _detectNodeCycle(node.id, state.nodes);
      if (cycle != null) {
        issues.add(IntegrityIssue(
          code: 'NODE_PARENT_CYCLE',
          severity: IntegritySeverity.critical,
          entityType: 'node',
          entityId: node.id,
          relatedEntityId: cycle,
          message: 'Node hierarchy contains cycle at $cycle',
        ));
      }
    }

    final activeCodeValues = <String, String>{};
    for (final code in state.codes.values) {
      if (code.status == ObjectCodeStatus.active) {
        final existing = activeCodeValues[code.value];
        if (existing != null) {
          issues.add(IntegrityIssue(
            code: 'DUPLICATE_ACTIVE_CODE_VALUE',
            severity: IntegritySeverity.critical,
            entityType: 'objectCode',
            entityId: code.id,
            relatedEntityId: existing,
            message: 'Active code value "${code.value}" is assigned more than once',
          ));
        } else {
          activeCodeValues[code.value] = code.id;
        }
      }
      final targetExists = switch (code.target.kind) {
        ObjectCodeTargetKind.node => state.nodes.containsKey(code.target.id),
        ObjectCodeTargetKind.itemType => state.itemTypes.containsKey(code.target.id),
        ObjectCodeTargetKind.item => state.items.containsKey(code.target.id),
        ObjectCodeTargetKind.reservation => state.reservations.containsKey(code.target.id),
      };
      if (!targetExists) {
        issues.add(IntegrityIssue(
          code: 'ORPHAN_CODE_TARGET',
          severity: IntegritySeverity.critical,
          entityType: 'objectCode',
          entityId: code.id,
          relatedEntityId: code.target.id,
          message: 'Code "${code.value}" references missing ${code.target.kind.name}',
        ));
      }
    }

    for (final item in state.items.values) {
      if (!state.itemTypes.containsKey(item.typeId)) {
        issues.add(IntegrityIssue(
          code: 'ORPHAN_ITEM_TYPE',
          severity: IntegritySeverity.critical,
          entityType: 'item',
          entityId: item.id,
          relatedEntityId: item.typeId,
          message: 'Item references missing itemType ${item.typeId}',
        ));
      }
      final activeQty = state.activePlacementsForItem(item.id).fold<double>(0, (s, p) => s + p.quantity);
      if (activeQty > item.quantity + 1e-9) {
        issues.add(IntegrityIssue(
          code: 'ACTIVE_PLACEMENT_QUANTITY_EXCEEDED',
          severity: IntegritySeverity.critical,
          entityType: 'item',
          entityId: item.id,
          message: 'Active placed quantity ($activeQty) exceeds item quantity (${item.quantity})',
        ));
      }
    }

    final roleNames = <String, String>{};
    for (final role in state.roles.values) {
      final norm = role.name.toLowerCase();
      if (roleNames.containsKey(norm)) {
        issues.add(IntegrityIssue(
          code: 'DUPLICATE_ROLE_NAME',
          severity: IntegritySeverity.warning,
          entityType: 'role',
          entityId: role.id,
          relatedEntityId: roleNames[norm],
          message: 'Duplicate role name "${role.name}"',
        ));
      } else {
        roleNames[norm] = role.id;
      }
    }

    for (final user in state.users.values) {
      for (final rid in user.roleIds) {
        if (!state.roles.containsKey(rid)) {
          issues.add(IntegrityIssue(
            code: 'ORPHAN_USER_ROLE',
            severity: IntegritySeverity.critical,
            entityType: 'user',
            entityId: user.id,
            relatedEntityId: rid,
            message: 'User "${user.displayName}" references missing role $rid',
          ));
        }
      }
    }

    for (final placement in state.placements.values) {
      if (!state.items.containsKey(placement.itemId)) {
        issues.add(IntegrityIssue(
          code: 'ORPHAN_PLACEMENT_ITEM',
          severity: IntegritySeverity.critical,
          entityType: 'placement',
          entityId: placement.id,
          relatedEntityId: placement.itemId,
          message: 'Placement references missing item',
        ));
      }
      if (!state.nodes.containsKey(placement.nodeId)) {
        issues.add(IntegrityIssue(
          code: 'ORPHAN_PLACEMENT_NODE',
          severity: IntegritySeverity.critical,
          entityType: 'placement',
          entityId: placement.id,
          relatedEntityId: placement.nodeId,
          message: 'Placement references missing node',
        ));
      }
    }

    final reservedByItemNode = <String, double>{};
    for (final res in state.reservations.values) {
      if (!state.items.containsKey(res.itemId)) {
        issues.add(IntegrityIssue(
          code: 'ORPHAN_RESERVATION_ITEM',
          severity: IntegritySeverity.critical,
          entityType: 'reservation',
          entityId: res.id,
          relatedEntityId: res.itemId,
          message: 'Reservation references missing item',
        ));
      }
      if (!state.nodes.containsKey(res.nodeId)) {
        issues.add(IntegrityIssue(
          code: 'ORPHAN_RESERVATION_NODE',
          severity: IntegritySeverity.critical,
          entityType: 'reservation',
          entityId: res.id,
          relatedEntityId: res.nodeId,
          message: 'Reservation references missing node',
        ));
      }
      if (strictActorMode && res.actorId == null) {
        issues.add(IntegrityIssue(
          code: 'MISSING_RESERVATION_ACTOR',
          severity: IntegritySeverity.critical,
          entityType: 'reservation',
          entityId: res.id,
          message: 'Reservation is missing actorId in strict mode',
        ));
      }
      if (res.status == ReservationStatus.active) {
        final k = '${res.itemId}::${res.nodeId}';
        reservedByItemNode[k] = (reservedByItemNode[k] ?? 0) + res.quantity;
      }
    }

    for (final entry in reservedByItemNode.entries) {
      final parts = entry.key.split('::');
      final itemId = parts[0];
      final nodeId = parts[1];
      final placedAtNode = state
          .activePlacementsAt(itemId, nodeId)
          .fold<double>(0, (s, p) => s + p.quantity);
      if (entry.value > placedAtNode + 1e-9) {
        issues.add(IntegrityIssue(
          code: 'ACTIVE_RESERVATION_QUANTITY_EXCEEDED',
          severity: IntegritySeverity.critical,
          entityType: 'item',
          entityId: itemId,
          relatedEntityId: nodeId,
          message: 'Reserved quantity (${entry.value}) exceeds active placement ($placedAtNode) at node $nodeId',
        ));
      }
    }

    return List<IntegrityIssue>.unmodifiable(issues);
  }

  static String? _detectNodeCycle(String startId, Map<String, StorageNode> nodes) {
    final visited = <String>{startId};
    var current = nodes[startId]?.parentId;
    while (current != null) {
      if (!visited.add(current)) return current;
      current = nodes[current]?.parentId;
    }
    return null;
  }
}
