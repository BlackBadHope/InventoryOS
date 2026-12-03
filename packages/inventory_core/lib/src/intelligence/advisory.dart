import 'package:meta/meta.dart';

import '../application/inventory_engine.dart';
import '../application/ports.dart';
import '../contracts/event_envelope.dart';
import '../domain/entities/rule.dart';
import '../domain/errors.dart';
import '../domain/permissions.dart';
import '../domain/primitives.dart';

enum AutomationProposalKind { moveItem, reviewCapacity, reviewRule, observeDevice, reorderStock }

enum AutomationProposalSeverity { info, warning, critical }

@immutable
final class AutomationProposal {
  final AutomationProposalKind kind;
  final AutomationProposalSeverity severity;
  final double confidence;
  final String reason;
  final String? ruleId;
  final String? nodeId;

  const AutomationProposal({
    required this.kind,
    required this.severity,
    required this.confidence,
    required this.reason,
    this.ruleId,
    this.nodeId,
  });

  String dedupeKey() => '${kind.name}|${ruleId ?? ""}|${nodeId ?? ""}|$reason';
}

/// Deterministic advisory engine evaluating capacity, compatibility, and reorder rules.
final class DeterministicInventoryAdvisor {
  const DeterministicInventoryAdvisor();

  List<AutomationProposal> propose(InventoryAutomationContext context) {
    final proposals = <AutomationProposal>[
      ..._evaluateCapacity(context),
      ..._evaluateCompatibility(context),
      ..._evaluateReorder(context),
    ];
    return List<AutomationProposal>.unmodifiable(proposals);
  }

  List<AutomationProposal> _evaluateCapacity(InventoryAutomationContext context) {
    final out = <AutomationProposal>[];
    for (final rule in context.rules.where((r) => r.kind == RuleKind.capacity)) {
      final maxActive = rule.metadata['maxActiveItems'];
      if (maxActive is! num) {
        out.add(AutomationProposal(
          kind: AutomationProposalKind.reviewRule,
          severity: AutomationProposalSeverity.warning,
          confidence: 1.0,
          ruleId: rule.id,
          nodeId: rule.scopeNodeId,
          reason: 'Capacity rule "${rule.name}" is missing numeric metadata.maxActiveItems',
        ));
        continue;
      }
      final scoped = context.currentInventory.where((row) => _inScope(row, rule.scopeNodeId)).toList();
      if (scoped.length > maxActive) {
        final scopeName = rule.scopeNodeId == null
            ? 'inventory'
            : context.nodes.where((n) => n.id == rule.scopeNodeId).map((n) => n.name).firstOrNull ?? rule.scopeNodeId!;
        out.add(AutomationProposal(
          kind: AutomationProposalKind.reviewCapacity,
          severity: AutomationProposalSeverity.critical,
          confidence: 1.0,
          ruleId: rule.id,
          nodeId: rule.scopeNodeId,
          reason: 'Capacity rule "${rule.name}" exceeded in $scopeName: ${scoped.length} > $maxActive',
        ));
      }
    }
    return out;
  }

  List<AutomationProposal> _evaluateCompatibility(InventoryAutomationContext context) {
    final out = <AutomationProposal>[];
    for (final rule in context.rules.where((r) => r.kind == RuleKind.compatibility)) {
      final requiredLabel = rule.metadata['requiredItemLabel'] as String?;
      final forbiddenLabel = rule.metadata['forbiddenItemLabel'] as String?;
      if (requiredLabel == null && forbiddenLabel == null) {
        out.add(AutomationProposal(
          kind: AutomationProposalKind.reviewRule,
          severity: AutomationProposalSeverity.warning,
          confidence: 1.0,
          ruleId: rule.id,
          nodeId: rule.scopeNodeId,
          reason: 'Compatibility rule "${rule.name}" needs requiredItemLabel or forbiddenItemLabel',
        ));
        continue;
      }
      final scoped = context.currentInventory.where((row) => _inScope(row, rule.scopeNodeId));
      for (final row in scoped) {
        final labels = <String>{...row.itemType.labels, ...?row.item.label == null ? null : <String>[row.item.label!]};
        if (forbiddenLabel != null && labels.contains(forbiddenLabel)) {
          out.add(AutomationProposal(
            kind: AutomationProposalKind.moveItem,
            severity: AutomationProposalSeverity.critical,
            confidence: 1.0,
            ruleId: rule.id,
            nodeId: row.node.id,
            reason: 'Forbidden label "$forbiddenLabel" found in "${row.node.name}" for item ${row.item.id}',
          ));
        }
        if (requiredLabel != null && !labels.contains(requiredLabel)) {
          out.add(AutomationProposal(
            kind: AutomationProposalKind.moveItem,
            severity: AutomationProposalSeverity.warning,
            confidence: 0.9,
            ruleId: rule.id,
            nodeId: row.node.id,
            reason: 'Item ${row.item.id} in "${row.node.name}" lacks required label "$requiredLabel"',
          ));
        }
      }
    }
    return out;
  }

  List<AutomationProposal> _evaluateReorder(InventoryAutomationContext context) {
    final out = <AutomationProposal>[];
    for (final rule in context.rules.where((r) => r.kind == RuleKind.reorder)) {
      final minQty = rule.metadata['minQuantity'];
      if (minQty is! num) continue;
      final scoped = context.currentInventory.where((row) => _inScope(row, rule.scopeNodeId));
      for (final row in scoped) {
        if (row.availableQuantity < minQty) {
          out.add(AutomationProposal(
            kind: AutomationProposalKind.reorderStock,
            severity: AutomationProposalSeverity.warning,
            confidence: 1.0,
            ruleId: rule.id,
            nodeId: row.node.id,
            reason: 'Available stock (${row.availableQuantity}) below minQuantity ($minQty) for ${row.itemType.sku}',
          ));
        }
      }
    }
    return out;
  }

  bool _inScope(CurrentInventoryRow row, String? scopeNodeId) {
    if (scopeNodeId == null) return true;
    return row.path.any((n) => n.id == scopeNodeId);
  }
}

enum SmartisSignalStatus { active, dismissed, resolved }

@immutable
final class SmartisSignal {
  final String id;
  final SmartisSignalStatus status;
  final AutomationProposalKind kind;
  final AutomationProposalSeverity severity;
  final String dedupeKey;
  final String reason;
  final String? ruleId;
  final String? nodeId;
  final String createdAt;
  final String updatedAt;
  final String? dismissalReason;

  const SmartisSignal({
    required this.id,
    required this.status,
    required this.kind,
    required this.severity,
    required this.dedupeKey,
    required this.reason,
    this.ruleId,
    this.nodeId,
    required this.createdAt,
    required this.updatedAt,
    this.dismissalReason,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'status': status.name,
        'kind': kind.name,
        'severity': severity.name,
        'dedupeKey': dedupeKey,
        'reason': reason,
        'ruleId': ruleId,
        'nodeId': nodeId,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'dismissalReason': dismissalReason,
      };
}

/// Deduplicating SMARTIS Signal Service backed by authoritative InventoryEngine events.
final class SmartisSignalService {
  final InventoryEngine engine;

  const SmartisSignalService(this.engine);

  Future<List<SmartisSignal>> ingestProposals({
    required RequestContext ctx,
    required List<AutomationProposal> proposals,
  }) async {
    engine.authorize(ctx, Permissions.proposalsPropose, allowBootstrap: false);
    final created = <SmartisSignal>[];
    final activeKeys = engine.state.smartisSignals.values
        .where((s) => s['status'] == 'active')
        .map((s) => s['dedupeKey'] as String)
        .toSet();

    for (final p in proposals) {
      final dk = p.dedupeKey();
      if (activeKeys.contains(dk)) continue;
      final nowIso = engine.clock.nowUtc().toIso8601String();
      final sig = SmartisSignal(
        id: engine.ids.nextId('sig'),
        status: SmartisSignalStatus.active,
        kind: p.kind,
        severity: p.severity,
        dedupeKey: dk,
        reason: p.reason,
        ruleId: p.ruleId,
        nodeId: p.nodeId,
        createdAt: nowIso,
        updatedAt: nowIso,
      );
      await engine.recordSmartisEvent(
        ctx: ctx,
        eventType: DomainEventType.smartisSignalCreated,
        aggregateType: AggregateType.smartisSignal,
        aggregateId: sig.id,
        entityVersion: 1,
        payload: <String, Object?>{'signal': sig.toJson()},
        requiredPermission: Permissions.proposalsPropose,
      );
      activeKeys.add(dk);
      created.add(sig);
    }
    return List<SmartisSignal>.unmodifiable(created);
  }

  Future<Map<String, Object?>> dismissSignal({
    required RequestContext ctx,
    required String signalId,
    required String reason,
  }) async {
    engine.authorize(ctx, Permissions.proposalsApprove, allowBootstrap: false);
    final raw = engine.state.smartisSignals[signalId];
    assertDomain(raw != null, 'SIGNAL_NOT_FOUND', 'Unknown signal: $signalId');
    assertDomain(raw!['status'] == 'active', 'SIGNAL_NOT_ACTIVE', 'Only active signals can be dismissed');
    final updated = <String, Object?>{
      ...raw,
      'status': 'dismissed',
      'dismissalReason': normalizeName(reason, 'dismissalReason'),
      'updatedAt': engine.clock.nowUtc().toIso8601String(),
    };
    await engine.recordSmartisEvent(
      ctx: ctx,
      eventType: DomainEventType.smartisSignalDismissed,
      aggregateType: AggregateType.smartisSignal,
      aggregateId: signalId,
      entityVersion: 2,
      payload: <String, Object?>{'signal': updated},
      requiredPermission: Permissions.proposalsApprove,
    );
    return updated;
  }
}
