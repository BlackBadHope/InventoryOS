import 'package:meta/meta.dart';

import '../application/inventory_engine.dart';
import '../application/ports.dart';
import '../contracts/crypto.dart';
import '../contracts/event_envelope.dart';
import '../domain/errors.dart';
import '../domain/permissions.dart';
import '../domain/primitives.dart';
import 'smartis_interpreter.dart';

enum SmartisProposalStatus {
  proposed,
  accepted,
  rejected,
  executed,
  failed,
  expired;

  static SmartisProposalStatus parse(String raw) => SmartisProposalStatus.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_PROPOSAL_STATUS', 'Unknown proposal status: $raw'),
      );
}

/// Execution policy closing Supervisor High-Risk Gap #4 & Security Gaps #3/#4.
@immutable
final class ProposalExecutionPolicy {
  final String proposedBy;
  final String? approvedBy;
  final String? executionActorId;
  final String requiredPermission;
  final String createdAt;
  final String expiresAt;
  final bool requireDryRunRevalidation;
  final bool requireDistinctApprover;

  const ProposalExecutionPolicy({
    required this.proposedBy,
    this.approvedBy,
    this.executionActorId,
    required this.requiredPermission,
    required this.createdAt,
    required this.expiresAt,
    this.requireDryRunRevalidation = true,
    this.requireDistinctApprover = false,
  });

  ProposalExecutionPolicy copyWith({
    String? approvedBy,
    String? executionActorId,
  }) =>
      ProposalExecutionPolicy(
        proposedBy: proposedBy,
        approvedBy: approvedBy ?? this.approvedBy,
        executionActorId: executionActorId ?? this.executionActorId,
        requiredPermission: requiredPermission,
        createdAt: createdAt,
        expiresAt: expiresAt,
        requireDryRunRevalidation: requireDryRunRevalidation,
        requireDistinctApprover: requireDistinctApprover,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'proposedBy': proposedBy,
        'approvedBy': approvedBy,
        'executionActorId': executionActorId,
        'requiredPermission': requiredPermission,
        'createdAt': createdAt,
        'expiresAt': expiresAt,
        'requireDryRunRevalidation': requireDryRunRevalidation,
        'requireDistinctApprover': requireDistinctApprover,
      };

  static ProposalExecutionPolicy fromJson(Map<String, Object?> json) => ProposalExecutionPolicy(
        proposedBy: json['proposedBy'] as String,
        approvedBy: json['approvedBy'] as String?,
        executionActorId: json['executionActorId'] as String?,
        requiredPermission: json['requiredPermission'] as String,
        createdAt: json['createdAt'] as String,
        expiresAt: json['expiresAt'] as String,
        requireDryRunRevalidation: json['requireDryRunRevalidation'] as bool? ?? true,
        requireDistinctApprover: json['requireDistinctApprover'] as bool? ?? false,
      );
}

/// Tamper-evident cryptographically signed SMARTIS CP1 Proposal.
@immutable
final class SignedSmartisProposal {
  static const String schemaVersion = 'cp1';

  final String id;
  final SmartisProposalStatus status;
  final SmartisCommandDraft draft;
  final ProposalExecutionPolicy policy;
  final String payloadHash;
  final EnvelopeSignature signature;
  final String? acceptedAt;
  final String? rejectedAt;
  final String? executedAt;
  final String? rejectionReason;
  final String? failureReason;
  final SmartisExecutionResult? result;

  const SignedSmartisProposal({
    required this.id,
    required this.status,
    required this.draft,
    required this.policy,
    required this.payloadHash,
    required this.signature,
    this.acceptedAt,
    this.rejectedAt,
    this.executedAt,
    this.rejectionReason,
    this.failureReason,
    this.result,
  });

  Map<String, Object?> signableBody() => <String, Object?>{
        'schemaVersion': schemaVersion,
        'id': id,
        'status': status.name,
        'draft': draft.toJson(),
        'policy': policy.toJson(),
        'acceptedAt': acceptedAt,
        'rejectedAt': rejectedAt,
        'executedAt': executedAt,
        'rejectionReason': rejectionReason,
        'failureReason': failureReason,
        'result': result?.toJson(),
      };

  static Future<SignedSmartisProposal> seal({
    required String id,
    required SmartisProposalStatus status,
    required SmartisCommandDraft draft,
    required ProposalExecutionPolicy policy,
    required EnvelopeSigner signer,
    String? acceptedAt,
    String? rejectedAt,
    String? executedAt,
    String? rejectionReason,
    String? failureReason,
    SmartisExecutionResult? result,
  }) async {
    final body = <String, Object?>{
      'schemaVersion': schemaVersion,
      'id': id,
      'status': status.name,
      'draft': draft.toJson(),
      'policy': policy.toJson(),
      'acceptedAt': acceptedAt,
      'rejectedAt': rejectedAt,
      'executedAt': executedAt,
      'rejectionReason': rejectionReason,
      'failureReason': failureReason,
      'result': result?.toJson(),
    };
    final hash = CanonicalJson.sha256Hex(body);
    final sig = await signer.sign(hash);
    return SignedSmartisProposal(
      id: id,
      status: status,
      draft: draft,
      policy: policy,
      payloadHash: hash,
      signature: sig,
      acceptedAt: acceptedAt,
      rejectedAt: rejectedAt,
      executedAt: executedAt,
      rejectionReason: rejectionReason,
      failureReason: failureReason,
      result: result,
    );
  }

  Future<bool> verifyIntegrity(EnvelopeSigner verifier) async {
    final recomputed = CanonicalJson.sha256Hex(signableBody());
    if (recomputed != payloadHash) return false;
    return verifier.verify(payloadHash, signature);
  }

  Map<String, Object?> toJson() => <String, Object?>{
        ...signableBody(),
        'payloadHash': payloadHash,
        'signature': signature.toJson(),
      };

  static SignedSmartisProposal fromJson(Map<String, Object?> json) => SignedSmartisProposal(
        id: json['id'] as String,
        status: SmartisProposalStatus.parse(json['status'] as String),
        draft: SmartisCommandDraft.fromJson((json['draft'] as Map<Object?, Object?>).cast<String, Object?>()),
        policy: ProposalExecutionPolicy.fromJson((json['policy'] as Map<Object?, Object?>).cast<String, Object?>()),
        payloadHash: json['payloadHash'] as String,
        signature: EnvelopeSignature.fromJson((json['signature'] as Map<Object?, Object?>).cast<String, Object?>()),
        acceptedAt: json['acceptedAt'] as String?,
        rejectedAt: json['rejectedAt'] as String?,
        executedAt: json['executedAt'] as String?,
        rejectionReason: json['rejectionReason'] as String?,
        failureReason: json['failureReason'] as String?,
      );
}

abstract interface class SmartisProposalStore {
  Future<void> save(SignedSmartisProposal proposal);
  Future<SignedSmartisProposal?> getById(String id);
  Future<List<SignedSmartisProposal>> listAll();
}

final class InMemorySmartisProposalStore implements SmartisProposalStore {
  final Map<String, Map<String, Object?>> _serialized = <String, Map<String, Object?>>{};

  /// Exposed only for adversarial tamper tests (simulating tampered smartis.proposals.json).
  @visibleForTesting
  Map<String, Map<String, Object?>> get rawMutableJsonForTesting => _serialized;

  @override
  Future<void> save(SignedSmartisProposal proposal) async {
    _serialized[proposal.id] = proposal.toJson();
  }

  @override
  Future<SignedSmartisProposal?> getById(String id) async {
    final raw = _serialized[id];
    return raw == null ? null : SignedSmartisProposal.fromJson(raw);
  }

  @override
  Future<List<SignedSmartisProposal>> listAll() async =>
      _serialized.values.map(SignedSmartisProposal.fromJson).toList(growable: false);
}

/// Tamper-evident, actor-gated SMARTIS Proposal Lifecycle Manager.
final class SmartisProposalLifecycle {
  final SmartisProposalStore store;
  final InventoryEngine engine;
  final DeterministicSmartisInterpreter interpreter;
  final Duration defaultTtl;

  const SmartisProposalLifecycle({
    required this.store,
    required this.engine,
    required this.interpreter,
    this.defaultTtl = const Duration(minutes: 15),
  });

  Future<SignedSmartisProposal> propose({
    required RequestContext ctx,
    required SmartisCommandDraft draft,
    Duration? ttl,
    bool requireDistinctApprover = false,
  }) async {
    engine.authorize(ctx, Permissions.proposalsPropose, allowBootstrap: false);
    final actorId = ctx.actorId!.trim();
    final now = engine.clock.nowUtc();
    final expires = now.add(ttl ?? defaultTtl);
    final id = engine.ids.nextId('prop');
    final policy = ProposalExecutionPolicy(
      proposedBy: actorId,
      requiredPermission: draft.intent.requiredPermission,
      createdAt: now.toIso8601String(),
      expiresAt: expires.toIso8601String(),
      requireDryRunRevalidation: true,
      requireDistinctApprover: requireDistinctApprover,
    );
    final proposal = await SignedSmartisProposal.seal(
      id: id,
      status: SmartisProposalStatus.proposed,
      draft: draft,
      policy: policy,
      signer: engine.signer,
    );
    await store.save(proposal);
    await engine.recordSmartisEvent(
      ctx: ctx,
      eventType: DomainEventType.smartisProposalCreated,
      aggregateType: AggregateType.smartisProposal,
      aggregateId: id,
      entityVersion: 1,
      payload: <String, Object?>{'proposal': proposal.toJson()},
      requiredPermission: Permissions.proposalsPropose,
    );
    return proposal;
  }

  Future<SignedSmartisProposal> accept({
    required RequestContext ctx,
    required String proposalId,
  }) async {
    engine.authorize(ctx, Permissions.proposalsApprove, allowBootstrap: false);
    final proposal = await _loadAndVerify(proposalId);
    _assertNotExpired(proposal);
    assertDomain(proposal.status == SmartisProposalStatus.proposed, 'INVALID_PROPOSAL_TRANSITION', 'Proposal is not in proposed state');
    assertDomain(proposal.draft.status == SmartisDraftStatus.ready, 'SMARTIS_DRAFT_NOT_EXECUTABLE', 'Only ready drafts can be accepted');
    final approver = ctx.actorId!.trim();
    if (proposal.policy.requireDistinctApprover) {
      assertDomain(approver != proposal.policy.proposedBy, 'DISTINCT_APPROVER_REQUIRED', 'Proposer cannot self-approve this proposal');
    }

    final updated = await SignedSmartisProposal.seal(
      id: proposal.id,
      status: SmartisProposalStatus.accepted,
      draft: proposal.draft,
      policy: proposal.policy.copyWith(approvedBy: approver),
      acceptedAt: engine.clock.nowUtc().toIso8601String(),
      signer: engine.signer,
    );
    await store.save(updated);
    await engine.recordSmartisEvent(
      ctx: ctx,
      eventType: DomainEventType.smartisProposalApproved,
      aggregateType: AggregateType.smartisProposal,
      aggregateId: updated.id,
      entityVersion: 2,
      payload: <String, Object?>{'proposal': updated.toJson()},
      requiredPermission: Permissions.proposalsApprove,
    );
    return updated;
  }

  Future<SignedSmartisProposal> reject({
    required RequestContext ctx,
    required String proposalId,
    required String reason,
  }) async {
    engine.authorize(ctx, Permissions.proposalsApprove, allowBootstrap: false);
    final proposal = await _loadAndVerify(proposalId);
    assertDomain(proposal.status == SmartisProposalStatus.proposed, 'INVALID_PROPOSAL_TRANSITION', 'Only proposed drafts can be rejected');
    final cleanReason = normalizeName(reason, 'rejectionReason');
    final updated = await SignedSmartisProposal.seal(
      id: proposal.id,
      status: SmartisProposalStatus.rejected,
      draft: proposal.draft,
      policy: proposal.policy,
      rejectedAt: engine.clock.nowUtc().toIso8601String(),
      rejectionReason: cleanReason,
      signer: engine.signer,
    );
    await store.save(updated);
    await engine.recordSmartisEvent(
      ctx: ctx,
      eventType: DomainEventType.smartisProposalRejected,
      aggregateType: AggregateType.smartisProposal,
      aggregateId: updated.id,
      entityVersion: 2,
      payload: <String, Object?>{'proposal': updated.toJson()},
      requiredPermission: Permissions.proposalsApprove,
    );
    return updated;
  }

  /// Executes an accepted, verified, non-expired proposal after dry-run revalidation and RBAC checks.
  Future<SignedSmartisProposal> executeAccepted({
    required RequestContext ctx,
    required String proposalId,
  }) async {
    engine.authorize(ctx, Permissions.proposalsExecute, allowBootstrap: false);
    final proposal = await _loadAndVerify(proposalId);
    _assertNotExpired(proposal);
    assertDomain(proposal.status == SmartisProposalStatus.accepted, 'PROPOSAL_NOT_ACCEPTED', 'Proposal must be accepted before execution');
    assertDomain(proposal.policy.approvedBy != null, 'PROPOSAL_NOT_APPROVED', 'Proposal is missing approvedBy');
    // Check that execution actor ALSO holds the underlying action's required permission!
    engine.authorize(ctx, proposal.policy.requiredPermission, allowBootstrap: false);

    final executorId = ctx.actorId!.trim();
    try {
      // Dry-run revalidation against live state before mutating
      interpreter.revalidateDraftForExecution(proposal.draft, engine, ctx);
      final execResult = await interpreter.execute(draft: proposal.draft, engine: engine, ctx: ctx);
      final executed = await SignedSmartisProposal.seal(
        id: proposal.id,
        status: execResult.executed ? SmartisProposalStatus.executed : SmartisProposalStatus.failed,
        draft: proposal.draft,
        policy: proposal.policy.copyWith(executionActorId: executorId),
        acceptedAt: proposal.acceptedAt,
        executedAt: engine.clock.nowUtc().toIso8601String(),
        result: execResult,
        failureReason: execResult.executed ? null : execResult.explanation,
        signer: engine.signer,
      );
      await store.save(executed);
      await engine.recordSmartisEvent(
        ctx: ctx,
        eventType: execResult.executed
            ? DomainEventType.smartisProposalExecuted
            : DomainEventType.smartisProposalFailed,
        aggregateType: AggregateType.smartisProposal,
        aggregateId: executed.id,
        entityVersion: 3,
        payload: <String, Object?>{'proposal': executed.toJson()},
        requiredPermission: Permissions.proposalsExecute,
      );
      return executed;
    } on DomainError catch (err) {
      final failed = await SignedSmartisProposal.seal(
        id: proposal.id,
        status: SmartisProposalStatus.failed,
        draft: proposal.draft,
        policy: proposal.policy.copyWith(executionActorId: executorId),
        acceptedAt: proposal.acceptedAt,
        failureReason: '${err.code}: ${err.message}',
        signer: engine.signer,
      );
      await store.save(failed);
      await engine.recordSmartisEvent(
        ctx: ctx,
        eventType: DomainEventType.smartisProposalFailed,
        aggregateType: AggregateType.smartisProposal,
        aggregateId: failed.id,
        entityVersion: 3,
        payload: <String, Object?>{'proposal': failed.toJson()},
        requiredPermission: Permissions.proposalsExecute,
      );
      rethrow;
    }
  }

  Future<SignedSmartisProposal> _loadAndVerify(String proposalId) async {
    final proposal = await store.getById(proposalId);
    assertDomain(proposal != null, 'PROPOSAL_NOT_FOUND', 'Unknown proposal: $proposalId');
    final valid = await proposal!.verifyIntegrity(engine.signer);
    assertDomain(valid, 'PROPOSAL_TAMPER_DETECTED', 'Proposal "$proposalId" failed cryptographic integrity verification');
    return proposal;
  }

  void _assertNotExpired(SignedSmartisProposal proposal) {
    final now = engine.clock.nowUtc();
    final expires = DateTime.parse(proposal.policy.expiresAt);
    assertDomain(!now.isAfter(expires), 'PROPOSAL_EXPIRED', 'Proposal "${proposal.id}" expired at ${proposal.policy.expiresAt}');
  }
}
