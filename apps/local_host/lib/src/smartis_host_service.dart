import 'dart:async';

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import 'smartis_llm_client.dart';
import 'smartis_supervisor.dart';

/// Non-mutating dry-run preview produced by [SmartisHostService.interpret].
@immutable
final class SmartisDryRunPreview {
  final String summary;
  final String intent;
  final String action;
  final String draftStatus;
  final bool requiresConfirmation;
  final String riskLevel;
  final bool validForExecution;
  final String? validationWarning;
  final String? affectedEntityId;
  final String? affectedEntityLabel;
  final String? affectedNodeId;
  final String? affectedNodeLabel;
  final String? sourceNodeId;
  final String? sourceNodeLabel;
  final double? quantity;

  const SmartisDryRunPreview({
    required this.summary,
    required this.intent,
    required this.action,
    required this.draftStatus,
    required this.requiresConfirmation,
    required this.riskLevel,
    required this.validForExecution,
    this.validationWarning,
    this.affectedEntityId,
    this.affectedEntityLabel,
    this.affectedNodeId,
    this.affectedNodeLabel,
    this.sourceNodeId,
    this.sourceNodeLabel,
    this.quantity,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'summary': summary,
        'intent': intent,
        'action': action,
        'draftStatus': draftStatus,
        'requiresConfirmation': requiresConfirmation,
        'riskLevel': riskLevel,
        'validForExecution': validForExecution,
        'validationWarning': validationWarning,
        'affectedEntityId': affectedEntityId,
        'affectedEntityLabel': affectedEntityLabel,
        'affectedNodeId': affectedNodeId,
        'affectedNodeLabel': affectedNodeLabel,
        'sourceNodeId': sourceNodeId,
        'sourceNodeLabel': sourceNodeLabel,
        'quantity': quantity,
      };
}

/// Complete response of [SmartisHostService.interpret].
@immutable
final class SmartisInterpretOutcome {
  final SmartisInterpretationSource source;
  final String modelName;
  final String? fallbackReason;
  final String? rejectedIntent;
  final SmartisLlmAction action;
  final bool requiresConfirmation;
  final SmartisCommandDraft draft;
  final SmartisDryRunPreview preview;
  final SignedSmartisProposal? proposal;
  final String? queryAnswer;
  final SmartisSupervisorTelemetry? supervisor;

  const SmartisInterpretOutcome({
    required this.source,
    required this.modelName,
    required this.action,
    required this.requiresConfirmation,
    required this.draft,
    required this.preview,
    this.proposal,
    this.fallbackReason,
    this.rejectedIntent,
    this.queryAnswer,
    this.supervisor,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'source': source.wireName,
        'modelName': modelName,
        'fallbackReason': fallbackReason,
        if (rejectedIntent != null) 'rejectedIntent': rejectedIntent,
        'action': action.wireName,
        'requiresConfirmation': requiresConfirmation,
        'draft': draft.toJson(),
        'preview': preview.toJson(),
        'proposal': proposal?.toJson(),
        if (queryAnswer != null) 'queryAnswer': queryAnswer,
        if (supervisor != null) 'supervisor': supervisor!.toJson(),
      };
}

/// Result of confirming and executing a signed SMARTIS proposal.
@immutable
final class SmartisConfirmOutcome {
  final SignedSmartisProposal proposal;
  final bool executed;
  final SmartisExecutionResult? result;
  final int serverRevision;

  const SmartisConfirmOutcome({
    required this.proposal,
    required this.executed,
    required this.result,
    required this.serverRevision,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'proposal': proposal.toJson(),
        'executed': executed,
        'result': result?.toJson(),
        'serverRevision': serverRevision,
      };
}

/// Result of running [SmartisHostService.runAdvisorAndSignals].
@immutable
final class SmartisAdviseOutcome {
  final int evaluatedCount;
  final List<SmartisSignal> created;
  final List<Map<String, Object?>> activeSignals;

  SmartisAdviseOutcome({
    required this.evaluatedCount,
    required List<SmartisSignal> created,
    required List<Map<String, Object?>> activeSignals,
  })  : created = List<SmartisSignal>.unmodifiable(created),
        activeSignals = List<Map<String, Object?>>.unmodifiable(activeSignals);

  Map<String, Object?> toJson() => <String, Object?>{
        'evaluatedCount': evaluatedCount,
        'createdCount': created.length,
        'created': created.map((s) => s.toJson()).toList(growable: false),
        'activeCount': activeSignals.length,
        'signals': activeSignals,
      };
}

/// Core SMARTIS Local Host application service enforcing the strict AI Doctrine:
/// `intent -> draft -> preview -> confirm -> apply`.
///
/// The AI / LLM bridge NEVER mutates [InventoryEngine] directly. Every mutation
/// must pass through a tamper-evident cryptographically signed
/// [SignedSmartisProposal] verified with authenticated actor RBAC, expiry,
/// signature integrity, and fresh dry-run revalidation.
final class SmartisHostService {
  static const Set<SmartisIntent> _highRiskIntents = <SmartisIntent>{
    SmartisIntent.softDeleteEntity,
    SmartisIntent.revokeCode,
    SmartisIntent.consumeItem,
    SmartisIntent.fulfillReservation,
  };

  static const Set<SmartisIntent> _mediumRiskIntents = <SmartisIntent>{
    SmartisIntent.moveItem,
    SmartisIntent.receiveItem,
    SmartisIntent.countItem,
    SmartisIntent.reserveItem,
    SmartisIntent.releaseReservation,
    SmartisIntent.placeItem,
  };

  final InventoryEngine engine;
  final SmartisProposalLifecycle proposalLifecycle;
  final SmartisSignalService signalService;
  final DeterministicSmartisInterpreter interpreter;
  final DeterministicInventoryAdvisor advisor;
  final SmartisLlmClient llmClient;
  final SmartisSupervisor? supervisor;
  final Duration defaultProposalTtl;
  final double? defaultLowStockThreshold;
  final Duration expiryWarningWindow;
  final void Function({String? originDeviceId})? onEventsCommitted;

  Future<void> _mutationQueue = Future<void>.value();

  SmartisHostService({
    required this.engine,
    required this.proposalLifecycle,
    SmartisSignalService? signalService,
    DeterministicSmartisInterpreter? interpreter,
    DeterministicInventoryAdvisor? advisor,
    SmartisLlmClient? llmClient,
    this.supervisor,
    this.defaultProposalTtl = const Duration(minutes: 15),
    this.defaultLowStockThreshold = 5.0,
    this.expiryWarningWindow = const Duration(days: 7),
    this.onEventsCommitted,
  })  : signalService = signalService ?? SmartisSignalService(engine),
        interpreter = interpreter ?? proposalLifecycle.interpreter,
        advisor = advisor ?? const DeterministicInventoryAdvisor(),
        llmClient = llmClient ?? SmartisLlmClient();

  bool get isLlmConfigured =>
      (supervisor?.config.hasAnyLlmConfigured ?? false) ||
      llmClient.config.isConfigured;

  String get llmMode => isLlmConfigured
      ? SmartisInterpretationSource.llmGguf.wireName
      : SmartisInterpretationSource.deterministicOffline.wireName;

  String get modelName =>
      supervisor?.config.tier2ModelName ?? llmClient.config.modelName;

  Map<String, Object?>? get supervisorStatusJson =>
      supervisor?.toSafeStatusJson();

  /// Interprets natural-language input via the Multi-Tier SMARTIS Supervisor
  /// (when configured) or direct LLM client (with fail-open deterministic
  /// fallback), builds a dry-run preview, and persists a signed expiring
  /// [SignedSmartisProposal] when the draft is `ready`.
  ///
  /// NEVER mutates inventory items, nodes, placements, or reservations.
  Future<SmartisInterpretOutcome> interpret({
    required RequestContext ctx,
    required String input,
    String? languageHint,
    Duration? ttl,
    bool requireDistinctApprover = false,
    bool privateOnly = false,
  }) async {
    // Enforce authenticated caller RBAC upfront before touching inventory or LLM.
    engine.authorize(ctx, Permissions.proposalsPropose, allowBootstrap: false);
    engine.authorize(ctx, Permissions.inventoryRead, allowBootstrap: false);

    final trimmed = input.trim();
    assertDomain(trimmed.isNotEmpty, 'INVALID_INPUT', 'Command input is required');
    assertDomain(
      trimmed.length <= 4096,
      'INPUT_TOO_LONG',
      'Command input exceeds maximum length of 4096 characters',
    );

    if (ttl != null) {
      assertDomain(
        ttl > Duration.zero && ttl <= const Duration(hours: 24),
        'INVALID_PROPOSAL_TTL',
        'Proposal TTL must be between 1s and 24h',
      );
    }

    final automationContext = engine.buildAutomationContext(ctx);
    SmartisInterpretationResult interpreted;
    SmartisSupervisorTelemetry? supervisorTelemetry;
    if (supervisor != null) {
      final supResult = await supervisor!.interpret(
        input: trimmed,
        context: automationContext,
        languageHint: languageHint,
        privateOnly: privateOnly,
      );
      interpreted = supResult.interpretation;
      supervisorTelemetry = supResult.telemetry;
    } else {
      interpreted = await llmClient.interpret(
        input: trimmed,
        context: automationContext,
        languageHint: languageHint,
      );
    }

    final preview = _buildDryRunPreview(
      interpreted: interpreted,
      context: automationContext,
      ctx: ctx,
    );

    SignedSmartisProposal? proposal;
    if (interpreted.draft.status == SmartisDraftStatus.ready &&
        (interpreted.action == SmartisLlmAction.propose ||
            interpreted.action == SmartisLlmAction.confirm)) {
      proposal = await _synchronized(() async {
        final created = await proposalLifecycle.propose(
          ctx: ctx,
          draft: interpreted.draft,
          ttl: ttl ?? defaultProposalTtl,
          requireDistinctApprover: requireDistinctApprover,
        );
        onEventsCommitted?.call(originDeviceId: ctx.deviceId);
        return created;
      });
    }

    return SmartisInterpretOutcome(
      source: interpreted.source,
      modelName: interpreted.modelName,
      fallbackReason: interpreted.fallbackReason,
      rejectedIntent: interpreted.rejectedIntent,
      action: interpreted.action,
      requiresConfirmation: preview.requiresConfirmation,
      draft: interpreted.draft,
      preview: preview,
      proposal: proposal,
      queryAnswer: interpreted.queryAnswer,
      supervisor: supervisorTelemetry,
    );
  }

  /// Lists proposals for callers holding `proposals:read`.
  Future<List<Map<String, Object?>>> listProposals({
    required RequestContext ctx,
    String? statusFilter,
  }) async {
    engine.authorize(ctx, Permissions.proposalsRead, allowBootstrap: false);
    final all = await proposalLifecycle.store.listAll();
    final now = engine.clock.nowUtc();

    final normalizedFilter = statusFilter?.trim().toLowerCase();
    final out = <Map<String, Object?>>[];
    for (final p in all) {
      final isExpired = (p.status == SmartisProposalStatus.proposed ||
              p.status == SmartisProposalStatus.accepted) &&
          now.isAfter(DateTime.parse(p.policy.expiresAt));
      final effectiveStatus = isExpired ? 'expired' : p.status.name;
      if (normalizedFilter != null &&
          normalizedFilter.isNotEmpty &&
          effectiveStatus != normalizedFilter) {
        continue;
      }
      final validSignature = await p.verifyIntegrity(engine.signer);
      out.add(<String, Object?>{
        ...p.toJson(),
        'effectiveStatus': effectiveStatus,
        'expired': isExpired,
        'integrityValid': validSignature,
      });
    }
    out.sort((a, b) {
      final aCreated = (a['policy'] as Map<String, Object?>)['createdAt'] as String;
      final bCreated = (b['policy'] as Map<String, Object?>)['createdAt'] as String;
      return bCreated.compareTo(aCreated);
    });
    return List<Map<String, Object?>>.unmodifiable(out);
  }

  /// Counts currently pending (non-expired `proposed` or `accepted`) proposals.
  Future<int> countPendingProposals() async {
    final all = await proposalLifecycle.store.listAll();
    final now = engine.clock.nowUtc();
    var count = 0;
    for (final p in all) {
      if (p.status == SmartisProposalStatus.proposed ||
          p.status == SmartisProposalStatus.accepted) {
        if (!now.isAfter(DateTime.parse(p.policy.expiresAt))) {
          count++;
        }
      }
    }
    return count;
  }

  /// Confirms and executes a signed proposal under strict actor RBAC,
  /// expiry enforcement, cryptographic tamper detection, and fresh dry-run
  /// revalidation against live [InventoryEngine] state.
  Future<SmartisConfirmOutcome> confirmProposal({
    required RequestContext ctx,
    required String proposalId,
  }) {
    return _synchronized(() async {
      // Check approval + execution permissions upfront so partial state changes never happen.
      engine.authorize(ctx, Permissions.proposalsApprove, allowBootstrap: false);
      engine.authorize(ctx, Permissions.proposalsExecute, allowBootstrap: false);

      final existing = await proposalLifecycle.store.getById(proposalId);
      assertDomain(existing != null, 'PROPOSAL_NOT_FOUND', 'Unknown proposal: $proposalId');
      if (existing!.status == SmartisProposalStatus.executed ||
          existing.status == SmartisProposalStatus.rejected ||
          existing.status == SmartisProposalStatus.failed) {
        throw DomainError(
          'INVALID_PROPOSAL_TRANSITION',
          'Proposal "$proposalId" is in state "${existing.status.name}" and cannot be confirmed',
        );
      }
      final verified = await existing.verifyIntegrity(engine.signer);
      assertDomain(
        verified,
        'PROPOSAL_TAMPER_DETECTED',
        'Proposal "$proposalId" failed cryptographic integrity verification',
      );
      final now = engine.clock.nowUtc();
      final expiresAt = DateTime.parse(existing.policy.expiresAt);
      assertDomain(
        !now.isAfter(expiresAt),
        'PROPOSAL_EXPIRED',
        'Proposal "$proposalId" expired at ${existing.policy.expiresAt}',
      );

      // Verify actor ALSO holds the underlying inventory mutation permission upfront.
      engine.authorize(ctx, existing.policy.requiredPermission, allowBootstrap: false);

      if (existing.status == SmartisProposalStatus.proposed) {
        await proposalLifecycle.accept(ctx: ctx, proposalId: proposalId);
      } else if (existing.status != SmartisProposalStatus.accepted) {
        throw DomainError(
          'INVALID_PROPOSAL_TRANSITION',
          'Proposal "$proposalId" is in state "${existing.status.name}" and cannot be confirmed',
        );
      }

      final executed = await proposalLifecycle.executeAccepted(
        ctx: ctx,
        proposalId: proposalId,
      );
      onEventsCommitted?.call(originDeviceId: ctx.deviceId);
      return SmartisConfirmOutcome(
        proposal: executed,
        executed: executed.status == SmartisProposalStatus.executed,
        result: executed.result,
        serverRevision: engine.currentRevision,
      );
    });
  }

  /// Rejects a pending proposal with an audited reason.
  Future<SignedSmartisProposal> rejectProposal({
    required RequestContext ctx,
    required String proposalId,
    required String reason,
  }) {
    return _synchronized(() async {
      final rejected = await proposalLifecycle.reject(
        ctx: ctx,
        proposalId: proposalId,
        reason: reason,
      );
      onEventsCommitted?.call(originDeviceId: ctx.deviceId);
      return rejected;
    });
  }

  /// Runs [DeterministicInventoryAdvisor] plus low-stock threshold, item expiry,
  /// and open discrepancy/sync-conflict checks, persisting deduplicated
  /// [SmartisSignal] inbox records.
  Future<SmartisAdviseOutcome> runAdvisorAndSignals({
    required RequestContext ctx,
  }) {
    return _synchronized(() async {
      engine.authorize(ctx, Permissions.proposalsPropose, allowBootstrap: false);
      engine.authorize(ctx, Permissions.inventoryRead, allowBootstrap: false);

      final automationContext = engine.buildAutomationContext(ctx);
      final proposals = <AutomationProposal>[
        ...advisor.propose(automationContext),
        ..._evaluateLowStockThresholds(automationContext),
        ..._evaluateItemExpiries(automationContext, engine.clock.nowUtc()),
        ..._evaluateOpenDiscrepanciesAndConflicts(automationContext),
      ];

      final created = await signalService.ingestProposals(
        ctx: ctx,
        proposals: proposals,
      );
      if (created.isNotEmpty) {
        onEventsCommitted?.call(originDeviceId: ctx.deviceId);
      }

      final activeSignals = engine.state.smartisSignals.values
          .where((s) => s['status'] == 'active')
          .toList(growable: false);

      return SmartisAdviseOutcome(
        evaluatedCount: proposals.length,
        created: created,
        activeSignals: activeSignals,
      );
    });
  }

  /// Lists SMARTIS signals for callers holding `signals:read`.
  List<Map<String, Object?>> listSignals({
    required RequestContext ctx,
    String? statusFilter,
  }) {
    final all = engine.listSmartisSignals(ctx);
    final norm = statusFilter?.trim().toLowerCase();
    final filtered = (norm == null || norm.isEmpty)
        ? all.toList()
        : all.where((s) => (s['status'] as String?) == norm).toList();
    filtered.sort((a, b) {
      final aCreated = (a['createdAt'] as String?) ?? '';
      final bCreated = (b['createdAt'] as String?) ?? '';
      return bCreated.compareTo(aCreated);
    });
    return List<Map<String, Object?>>.unmodifiable(filtered);
  }

  /// Counts currently active signals.
  int countActiveSignals() => engine.state.smartisSignals.values
      .where((s) => s['status'] == 'active')
      .length;

  /// Dismisses an active SMARTIS signal with an audited reason.
  Future<Map<String, Object?>> dismissSignal({
    required RequestContext ctx,
    required String signalId,
    required String reason,
  }) {
    return _synchronized(() async {
      final updated = await signalService.dismissSignal(
        ctx: ctx,
        signalId: signalId,
        reason: reason,
      );
      onEventsCommitted?.call(originDeviceId: ctx.deviceId);
      return updated;
    });
  }

  /// Resolves an active SMARTIS signal and appends an authoritative
  /// [DomainEventType.smartisSignalResolved] event.
  Future<Map<String, Object?>> resolveSignal({
    required RequestContext ctx,
    required String signalId,
    required String resolution,
  }) {
    return _synchronized(() async {
      engine.authorize(ctx, Permissions.proposalsApprove, allowBootstrap: false);
      final raw = engine.state.smartisSignals[signalId];
      assertDomain(raw != null, 'SIGNAL_NOT_FOUND', 'Unknown signal: $signalId');
      assertDomain(
        raw!['status'] == 'active',
        'SIGNAL_NOT_ACTIVE',
        'Only active signals can be resolved',
      );
      final cleanResolution = normalizeName(resolution, 'resolution');
      final nowIso = engine.clock.nowUtc().toIso8601String();
      final updated = <String, Object?>{
        ...raw,
        'status': SmartisSignalStatus.resolved.name,
        'resolution': cleanResolution,
        'resolvedBy': ctx.actorId!.trim(),
        'resolvedAt': nowIso,
        'updatedAt': nowIso,
      };
      await engine.recordSmartisEvent(
        ctx: ctx,
        eventType: DomainEventType.smartisSignalResolved,
        aggregateType: AggregateType.smartisSignal,
        aggregateId: signalId,
        entityVersion: 2,
        payload: <String, Object?>{'signal': updated},
        requiredPermission: Permissions.proposalsApprove,
      );
      onEventsCommitted?.call(originDeviceId: ctx.deviceId);
      return updated;
    });
  }

  SmartisDryRunPreview _buildDryRunPreview({
    required SmartisInterpretationResult interpreted,
    required InventoryAutomationContext context,
    required RequestContext ctx,
  }) {
    final draft = interpreted.draft;
    final cmd = draft.command;

    String? affectedEntityId;
    String? affectedEntityLabel;
    String? affectedNodeId;
    String? affectedNodeLabel;
    String? sourceNodeId;
    String? sourceNodeLabel;
    double? quantity;

    if (cmd != null) {
      final rawQty = cmd['quantity'];
      if (rawQty is num && rawQty.isFinite) {
        quantity = rawQty.toDouble();
      }
      affectedEntityId = (cmd['itemId'] ??
              cmd['entityId'] ??
              cmd['reservationId'] ??
              cmd['codeId'] ??
              cmd['typeId'])
          as String?;
      affectedNodeId = (cmd['toNodeId'] ?? cmd['nodeId'] ?? cmd['parentId']) as String?;
      sourceNodeId = cmd['fromNodeId'] as String?;

      if (affectedEntityId != null) {
        final item = context.items.where((i) => i.id == affectedEntityId).firstOrNull;
        if (item != null) {
          final itemType =
              context.itemTypes.where((t) => t.id == item.typeId).firstOrNull;
          affectedEntityLabel = item.label ?? itemType?.name ?? item.id;
        } else {
          final itemType = context.itemTypes
              .where((t) => t.id == affectedEntityId)
              .firstOrNull;
          affectedEntityLabel = itemType?.name ?? affectedEntityId;
        }
      } else if (cmd['name'] is String) {
        affectedEntityLabel = cmd['name'] as String;
      } else if (cmd['title'] is String) {
        affectedEntityLabel = cmd['title'] as String;
      }

      if (affectedNodeId != null) {
        affectedNodeLabel = context.nodes
            .where((n) => n.id == affectedNodeId)
            .map((n) => n.name)
            .firstOrNull;
      }
      if (sourceNodeId != null) {
        sourceNodeLabel = context.nodes
            .where((n) => n.id == sourceNodeId)
            .map((n) => n.name)
            .firstOrNull;
      }
    }

    final isBulkOrLarge = (quantity != null && quantity >= 10) ||
        (affectedEntityId != null &&
            context.items
                .where((i) => i.id == affectedEntityId)
                .any((i) => context.itemTypes
                    .any((t) => t.id == i.typeId && t.trackingMode == TrackingMode.bulk)));

    final isDestructiveOrFinancial = _highRiskIntents.contains(draft.intent);
    final riskLevel = isDestructiveOrFinancial || isBulkOrLarge
        ? 'high'
        : _mediumRiskIntents.contains(draft.intent)
            ? 'medium'
            : 'low';

    // AI Doctrine: any state-changing ready draft ALWAYS requires explicit human
    // confirmation (especially destructive, bulk, and financial/reservation intents).
    final requiresConfirmation = draft.status == SmartisDraftStatus.ready
        ? true
        : (isDestructiveOrFinancial || isBulkOrLarge
            ? true
            : interpreted.requiresConfirmation);

    var validForExecution = false;
    String? validationWarning;
    if (draft.status == SmartisDraftStatus.ready) {
      try {
        interpreter.revalidateDraftForExecution(draft, engine, ctx);
        validForExecution = true;
      } on DomainError catch (err) {
        validForExecution = false;
        validationWarning = '${err.code}: ${err.message}';
      }
    }

    return SmartisDryRunPreview(
      summary: draft.explanation,
      intent: draft.intent.wireName,
      action: interpreted.action.wireName,
      draftStatus: draft.status.wireName,
      requiresConfirmation: requiresConfirmation,
      riskLevel: riskLevel,
      validForExecution: validForExecution,
      validationWarning: validationWarning,
      affectedEntityId: affectedEntityId,
      affectedEntityLabel: affectedEntityLabel,
      affectedNodeId: affectedNodeId,
      affectedNodeLabel: affectedNodeLabel,
      sourceNodeId: sourceNodeId,
      sourceNodeLabel: sourceNodeLabel,
      quantity: quantity,
    );
  }

  List<AutomationProposal> _evaluateLowStockThresholds(
    InventoryAutomationContext context,
  ) {
    final out = <AutomationProposal>[];
    final reorderRuleNodeIds = context.rules
        .where((r) => r.kind == RuleKind.reorder && r.metadata['minQuantity'] is num)
        .map((r) => r.scopeNodeId)
        .toSet();
    final hasGlobalReorderRule = reorderRuleNodeIds.contains(null);

    for (final row in context.currentInventory) {
      final itemMin = row.item.metadata['minQuantity'];
      final typeMin = row.itemType.metadata['minQuantity'];
      final explicitThreshold = itemMin is num
          ? itemMin.toDouble()
          : typeMin is num
              ? typeMin.toDouble()
              : null;

      final coveredByReorderRule =
          hasGlobalReorderRule || row.path.any((n) => reorderRuleNodeIds.contains(n.id));
      final threshold = explicitThreshold ??
          (coveredByReorderRule ? null : defaultLowStockThreshold);
      if (threshold == null) continue;

      if (row.availableQuantity < threshold) {
        final severity = row.availableQuantity <= 0
            ? AutomationProposalSeverity.critical
            : AutomationProposalSeverity.warning;
        out.add(AutomationProposal(
          kind: AutomationProposalKind.reorderStock,
          severity: severity,
          confidence: 1.0,
          ruleId: 'low-stock:${row.item.id}',
          nodeId: row.node.id,
          reason:
              'Low stock for "${row.item.label ?? row.itemType.name}" (${row.itemType.sku}) in "${row.node.name}": available ${row.availableQuantity} < threshold $threshold',
        ));
      }
    }
    return out;
  }

  List<AutomationProposal> _evaluateItemExpiries(
    InventoryAutomationContext context,
    DateTime nowUtc,
  ) {
    final out = <AutomationProposal>[];
    final activeNodeByItem = <String, String>{};
    for (final row in context.currentInventory) {
      activeNodeByItem[row.item.id] = row.node.id;
    }

    for (final item in context.items) {
      if (item.status != ItemStatus.active || item.deleted) continue;
      final rawExpiry = item.metadata['expiresAt'] ?? item.metadata['expiryDate'];
      if (rawExpiry is! String || rawExpiry.trim().isEmpty) continue;
      final parsed = DateTime.tryParse(rawExpiry.trim());
      if (parsed == null) continue;
      final expiryUtc = parsed.toUtc();
      final label = item.label ?? item.id;
      final nodeId = activeNodeByItem[item.id];

      if (!expiryUtc.isAfter(nowUtc)) {
        out.add(AutomationProposal(
          kind: AutomationProposalKind.reviewRule,
          severity: AutomationProposalSeverity.critical,
          confidence: 1.0,
          ruleId: 'expiry:${item.id}',
          nodeId: nodeId,
          reason:
              'Item "$label" (${item.id}) expired on ${expiryUtc.toIso8601String()}',
        ));
      } else if (expiryUtc.difference(nowUtc) <= expiryWarningWindow) {
        out.add(AutomationProposal(
          kind: AutomationProposalKind.reviewRule,
          severity: AutomationProposalSeverity.warning,
          confidence: 1.0,
          ruleId: 'expiry:${item.id}',
          nodeId: nodeId,
          reason:
              'Item "$label" (${item.id}) expires soon on ${expiryUtc.toIso8601String()}',
        ));
      }
    }
    return out;
  }

  List<AutomationProposal> _evaluateOpenDiscrepanciesAndConflicts(
    InventoryAutomationContext context,
  ) {
    final out = <AutomationProposal>[];
    for (final task in context.tasks) {
      if (task.status != TaskStatus.open) continue;
      if (task.kind != TaskKind.countDiscrepancy &&
          task.kind != TaskKind.syncConflict) {
        continue;
      }
      final severity = task.severity == TaskSeverity.critical
          ? AutomationProposalSeverity.critical
          : AutomationProposalSeverity.warning;
      out.add(AutomationProposal(
        kind: AutomationProposalKind.reviewRule,
        severity: severity,
        confidence: 1.0,
        ruleId: 'task:${task.id}',
        nodeId: task.relatedNodeId,
        reason: 'Open ${task.kind.wireName} (${task.id}): ${task.title}',
      ));
    }
    return out;
  }

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _mutationQueue = _mutationQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (err, st) {
        completer.completeError(err, st);
      }
    });
    return completer.future;
  }
}
