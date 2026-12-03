import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_core/inventory_core.dart';

import '../core/platform/ocr_service.dart';
import '../core/smartis/smartis_host_client.dart';
import 'inventory_controller.dart';
import 'sync_controller.dart';

/// Injectable OCR service provider (defaults to real on-device ML Kit / desktop fallback).
final ocrCaptureServiceProvider = Provider<OcrCaptureService>(
  (ref) => OcrCaptureService(),
);

enum SmartisConnectionMode {
  hostAi,
  hostDeterministic,
  offlineLocal,
}

@immutable
class SmartisUiState {
  const SmartisUiState({
    required this.mode,
    this.hostName,
    this.hostDeviceId,
    this.llmModelName,
    this.failedOpenFromHost = false,
    this.isBusy = false,
    this.activeProposal,
    this.proposals = const <SmartisProposalView>[],
    this.signals = const <SmartisSignalView>[],
    this.lastError,
  });

  final SmartisConnectionMode mode;
  final String? hostName;
  final String? hostDeviceId;
  final String? llmModelName;
  final bool failedOpenFromHost;
  final bool isBusy;
  final SmartisProposalView? activeProposal;
  final List<SmartisProposalView> proposals;
  final List<SmartisSignalView> signals;
  final String? lastError;

  bool get isConnectedToHost =>
      mode == SmartisConnectionMode.hostAi ||
      mode == SmartisConnectionMode.hostDeterministic;

  int get activeSignalCount => signals.where((s) => s.isActive).length;

  SmartisUiState copyWith({
    SmartisConnectionMode? mode,
    String? hostName,
    bool clearHostName = false,
    String? hostDeviceId,
    bool clearHostDeviceId = false,
    String? llmModelName,
    bool clearLlmModelName = false,
    bool? failedOpenFromHost,
    bool? isBusy,
    SmartisProposalView? activeProposal,
    bool clearActiveProposal = false,
    List<SmartisProposalView>? proposals,
    List<SmartisSignalView>? signals,
    String? lastError,
    bool clearError = false,
  }) {
    return SmartisUiState(
      mode: mode ?? this.mode,
      hostName: clearHostName ? null : (hostName ?? this.hostName),
      hostDeviceId:
          clearHostDeviceId ? null : (hostDeviceId ?? this.hostDeviceId),
      llmModelName:
          clearLlmModelName ? null : (llmModelName ?? this.llmModelName),
      failedOpenFromHost: failedOpenFromHost ?? this.failedOpenFromHost,
      isBusy: isBusy ?? this.isBusy,
      activeProposal: clearActiveProposal
          ? null
          : (activeProposal ?? this.activeProposal),
      proposals: proposals ?? this.proposals,
      signals: signals ?? this.signals,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Proposal store backed by the authoritative SQLite-rebuilt [InventoryEngine]
/// projection (`engine.state.smartisProposals`) with in-memory write-through.
class EngineBackedSmartisProposalStore implements SmartisProposalStore {
  EngineBackedSmartisProposalStore(this._engineGetter);

  final InventoryEngine Function() _engineGetter;
  final Map<String, Map<String, Object?>> _cache = <String, Map<String, Object?>>{};

  @override
  Future<void> save(SignedSmartisProposal proposal) async {
    _cache[proposal.id] = proposal.toJson();
  }

  @override
  Future<SignedSmartisProposal?> getById(String id) async {
    final fromEngine = _engineGetter().state.smartisProposals[id];
    final raw = fromEngine ?? _cache[id];
    if (raw == null) return null;
    return SignedSmartisProposal.fromJson(raw);
  }

  @override
  Future<List<SignedSmartisProposal>> listAll() async {
    final merged = <String, Map<String, Object?>>{
      ..._cache,
      ..._engineGetter().state.smartisProposals,
    };
    return merged.values
        .map(SignedSmartisProposal.fromJson)
        .toList(growable: false);
  }
}

class SmartisController extends AsyncNotifier<SmartisUiState> {
  final DeterministicSmartisInterpreter _interpreter =
      DeterministicSmartisInterpreter();
  final DeterministicInventoryAdvisor _advisor =
      const DeterministicInventoryAdvisor();
  late final EngineBackedSmartisProposalStore _proposalStore;

  SmartisHostClient? _activeClient;
  PairedHttpHostEndpoint? _activeEndpoint;
  int _idempSeq = 0;
  bool _pairingInProgress = false;
  Future<void>? _refreshInFlight;

  @override
  Future<SmartisUiState> build() async {
    await ref.read(inventoryControllerProvider.future);
    _proposalStore = EngineBackedSmartisProposalStore(
      () => ref.read(inventoryControllerProvider.notifier).engine,
    );

    ref.onDispose(() {
      _activeClient?.close(force: true);
      _activeClient = null;
    });

    // React cleanly when paired peers change in SyncController (e.g. after QR pairing).
    ref.listen<AsyncValue<SyncUiState>>(syncControllerProvider, (prev, next) {
      if (_pairingInProgress) return;
      final prevCount = prev?.valueOrNull?.activePairedCount ?? -1;
      final nextCount = next.valueOrNull?.activePairedCount ?? -1;
      if (prevCount != nextCount) {
        refreshHostConnection();
      }
    });

    final initial = SmartisUiState(
      mode: SmartisConnectionMode.offlineLocal,
      proposals: _loadLocalProposals(),
      signals: _loadLocalSignals(),
    );

    // Best-effort probe of any already-paired SMARTIS Local Host.
    return _probeHostAndMerge(initial, showFailOpenOnDisconnect: false);
  }

  RequestContext _ctx() {
    final inv = ref.read(inventoryControllerProvider.notifier);
    _idempSeq++;
    return RequestContext(
      actorId: inv.activeActorId,
      deviceId: inv.deviceId,
      idempotencyKey:
          'smartis-${inv.deviceId}-${inv.clock.nowUtc().microsecondsSinceEpoch}-$_idempSeq',
    );
  }

  SmartisProposalLifecycle _localLifecycle() {
    final inv = ref.read(inventoryControllerProvider.notifier);
    return SmartisProposalLifecycle(
      store: _proposalStore,
      engine: inv.engine,
      interpreter: _interpreter,
    );
  }

  List<SmartisProposalView> _loadLocalProposals() {
    final inv = ref.read(inventoryControllerProvider.notifier);
    if (!inv.isReady) return const <SmartisProposalView>[];
    final out = <SmartisProposalView>[];
    for (final raw in inv.engine.state.smartisProposals.values) {
      try {
        final signed = SignedSmartisProposal.fromJson(raw);
        out.add(SmartisProposalView.fromSignedProposal(signed));
      } catch (_) {
        // Ignore malformed legacy entries if any.
      }
    }
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List<SmartisProposalView>.unmodifiable(out);
  }

  List<SmartisSignalView> _loadLocalSignals() {
    final inv = ref.read(inventoryControllerProvider.notifier);
    if (!inv.isReady) return const <SmartisSignalView>[];
    final out = <SmartisSignalView>[];
    for (final raw in inv.engine.state.smartisSignals.values) {
      out.add(
        SmartisSignalView.fromJsonMap(
          raw,
          suggestedCommand: _suggestedCommandForSignalMap(raw),
        ),
      );
    }
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List<SmartisSignalView>.unmodifiable(out);
  }

  String? _suggestedCommandForSignalMap(Map<String, Object?> raw) {
    final kind = raw['kind'] as String?;
    final reason = (raw['reason'] as String?) ?? '';
    final inv = ref.read(inventoryControllerProvider.notifier);
    if (!inv.isReady) return null;
    final state = inv.engine.state;
    if (kind == AutomationProposalKind.reorderStock.name) {
      final nodeId = raw['nodeId'] as String?;
      final nodeName =
          nodeId != null ? state.nodes[nodeId]?.name : null;
      // Try matching item SKU mentioned in reason.
      for (final row in inv.engine.listCurrentInventory(_ctx())) {
        if (reason.contains(row.itemType.sku) ||
            reason.contains(row.itemType.name)) {
          final targetNode = nodeName ?? row.node.name;
          final label = row.item.label?.trim().isNotEmpty == true
              ? row.item.label!
              : row.itemType.name;
          return 'receive 10 $label in $targetNode';
        }
      }
    }
    return null;
  }

  /// Probes paired Wi-Fi LAN peers from [SyncController] to discover an active
  /// SMARTIS Local Host (`/v1/host/status`). Fails open cleanly to offline mode.
  Future<void> refreshHostConnection() {
    final existing = _refreshInFlight;
    if (existing != null) return existing;
    final run = () async {
      final current = state.valueOrNull ??
          SmartisUiState(
            mode: SmartisConnectionMode.offlineLocal,
            proposals: _loadLocalProposals(),
            signals: _loadLocalSignals(),
          );
      final updated = await _probeHostAndMerge(
        current,
        showFailOpenOnDisconnect: current.isConnectedToHost,
      );
      state = AsyncData(updated);
    }();
    _refreshInFlight = run;
    return run.whenComplete(() {
      if (identical(_refreshInFlight, run)) {
        _refreshInFlight = null;
      }
    });
  }

  Future<SmartisUiState> _probeHostAndMerge(
    SmartisUiState current, {
    required bool showFailOpenOnDisconnect,
  }) async {
    // Ensure SyncController is initialized if possible.
    final syncVal = ref.read(syncControllerProvider);
    if (!syncVal.hasValue) {
      try {
        await ref.read(syncControllerProvider.future);
      } catch (_) {
        return current.copyWith(
          mode: SmartisConnectionMode.offlineLocal,
          clearHostName: true,
          clearHostDeviceId: true,
          clearLlmModelName: true,
        );
      }
    }

    final syncNotifier = ref.read(syncControllerProvider.notifier);
    final endpoints = syncNotifier.activeHttpHostEndpoints;
    if (endpoints.isEmpty) {
      _closeClient();
      return current.copyWith(
        mode: SmartisConnectionMode.offlineLocal,
        clearHostName: true,
        clearHostDeviceId: true,
        clearLlmModelName: true,
        failedOpenFromHost: false,
        proposals: _loadLocalProposals(),
        signals: _loadLocalSignals(),
      );
    }

    for (final ep in endpoints) {
      final candidate = SmartisHostClient(
        baseUri: ep.baseUri,
        authToken: ep.authToken,
        hostDisplayName: ep.displayName,
      );
      try {
        final status = await candidate.fetchStatus();
        _closeClient();
        _activeClient = candidate;
        _activeEndpoint = ep;

        List<SmartisProposalView> remoteProposals = const [];
        List<SmartisSignalView> remoteSignals = const [];
        try {
          remoteProposals = await candidate.listProposals();
        } catch (_) {
          remoteProposals = _loadLocalProposals();
        }
        try {
          remoteSignals = await candidate.listSignals();
        } catch (_) {
          remoteSignals = _loadLocalSignals();
        }

        final pending = remoteProposals
            .where((p) => p.isPending)
            .toList(growable: false);

        return current.copyWith(
          mode: status.isLlmActive
              ? SmartisConnectionMode.hostAi
              : SmartisConnectionMode.hostDeterministic,
          hostName: status.hostName,
          hostDeviceId: ep.deviceId,
          llmModelName: status.modelName,
          failedOpenFromHost: false,
          proposals: remoteProposals,
          activeProposal:
              pending.isNotEmpty ? pending.first : current.activeProposal,
          signals: remoteSignals,
          clearError: true,
        );
      } on SmartisHostUnreachableException {
        candidate.close(force: true);
      } on SmartisHostApiException {
        // e.g. 401/403 on host status -> treat peer as non-SMARTIS or unauthorized
        candidate.close(force: true);
      }
    }

    // No paired peer answered as a reachable SMARTIS Host -> seamless fail-open.
    _closeClient();
    return current.copyWith(
      mode: SmartisConnectionMode.offlineLocal,
      clearHostName: true,
      clearHostDeviceId: true,
      clearLlmModelName: true,
      failedOpenFromHost: showFailOpenOnDisconnect,
      proposals: _loadLocalProposals(),
      signals: _loadLocalSignals(),
    );
  }

  void _closeClient() {
    _activeClient?.close(force: true);
    _activeClient = null;
    _activeEndpoint = null;
  }

  /// Pairs with a SMARTIS Local Host using the real QR pairing flow from
  /// [SyncController], then immediately probes `/v1/host/status`.
  Future<void> pairHostByQrPayload(String qrPayload) async {
    final current = state.valueOrNull;
    if (current != null) {
      state = AsyncData(current.copyWith(isBusy: true, clearError: true));
    }
    _pairingInProgress = true;
    try {
      await ref.read(syncControllerProvider.future);
      await ref
          .read(syncControllerProvider.notifier)
          .pairWithQrUri(qrPayload);
      final base = state.valueOrNull ??
          SmartisUiState(
            mode: SmartisConnectionMode.offlineLocal,
            proposals: _loadLocalProposals(),
            signals: _loadLocalSignals(),
          );
      final updated = await _probeHostAndMerge(
        base,
        showFailOpenOnDisconnect: false,
      );
      state = AsyncData(updated.copyWith(isBusy: false));
    } catch (e) {
      final after = state.valueOrNull;
      if (after != null) {
        state = AsyncData(after.copyWith(isBusy: false, lastError: '$e'));
      }
      rethrow;
    } finally {
      _pairingInProgress = false;
      final after = state.valueOrNull;
      if (after != null && after.isBusy) {
        state = AsyncData(after.copyWith(isBusy: false));
      }
    }
  }

  /// Interprets a natural-language command (UK / EN / RU).
  /// Strictly enforces AI Doctrine: NEVER mutates inventory here — only creates
  /// a signed, expiring Proposal Preview awaiting explicit user confirmation.
  /// Seamlessly fails open to local deterministic offline parser if Host is down.
  Future<SmartisProposalView> interpretCommand(
    String rawText, {
    String? languageHint,
  }) async {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      throw DomainError('EMPTY_COMMAND', 'Command text cannot be empty');
    }

    final current = state.valueOrNull ?? await future;
    state = AsyncData(current.copyWith(isBusy: true, clearError: true));

    // Try paired SMARTIS Local Host first if connected.
    final client = _activeClient;
    if (client != null && current.isConnectedToHost) {
      try {
        final proposal = await client.interpret(
          text: trimmed,
          languageHint: languageHint,
        );
        final list = <SmartisProposalView>[
          proposal,
          ...current.proposals.where((p) => p.id != proposal.id),
        ];
        state = AsyncData(
          current.copyWith(
            isBusy: false,
            activeProposal: proposal,
            proposals: list,
            failedOpenFromHost: false,
            clearError: true,
          ),
        );
        return proposal;
      } on SmartisHostUnreachableException {
        // Seamless fail-open to local offline deterministic parser!
        _closeClient();
        return _interpretLocally(
          trimmed,
          baseState: current.copyWith(
            mode: SmartisConnectionMode.offlineLocal,
            clearHostName: true,
            clearHostDeviceId: true,
            clearLlmModelName: true,
            failedOpenFromHost: true,
          ),
        );
      } catch (e) {
        state = AsyncData(current.copyWith(isBusy: false, lastError: '$e'));
        rethrow;
      }
    }

    // 100% Offline Mobile Fast-Path.
    return _interpretLocally(trimmed, baseState: current);
  }

  Future<SmartisProposalView> _interpretLocally(
    String text, {
    required SmartisUiState baseState,
  }) async {
    try {
      final inv = ref.read(inventoryControllerProvider.notifier);
      final view = await inv.runSerializedMutation(() async {
        final ctx = _ctx();
        final autoCtx = inv.engine.buildAutomationContext(ctx);
        final draft = _interpreter.draft(text, autoCtx);

        if (draft.status == SmartisDraftStatus.ready) {
          final lifecycle = _localLifecycle();
          final signed = await lifecycle.propose(ctx: ctx, draft: draft);
          await inv.refresh();
          return SmartisProposalView.fromSignedProposal(signed);
        }
        // Non-ready draft (needs_clarification / unsupported / invalid):
        // return safe preview card WITHOUT creating an executable proposal or mutating DB!
        final nowIso = inv.clock.nowUtc().toIso8601String();
        return SmartisProposalView(
          id: 'draft-${inv.clock.nowUtc().microsecondsSinceEpoch}',
          status: 'proposed',
          intent: draft.intent.wireName,
          draftStatus: draft.status.wireName,
          language: draft.language.name,
          input: draft.input,
          explanation: draft.explanation,
          previewSummary: draft.explanation,
          requiresConfirmation: true,
          isHighRisk: SmartisProposalView.isHighRiskIntent(draft.intent.wireName),
          source: 'deterministic_offline',
          expiresAt: nowIso,
          createdAt: nowIso,
          proposedBy: inv.activeActorId,
          command: draft.command,
          candidates: draft.candidates,
          fromRemoteHost: false,
        );
      });

      final localList = _loadLocalProposals();
      final merged = <SmartisProposalView>[
        if (!localList.any((p) => p.id == view.id)) view,
        ...localList,
      ];

      state = AsyncData(
        baseState.copyWith(
          isBusy: false,
          activeProposal: view,
          proposals: merged,
          clearError: true,
        ),
      );
      return view;
    } catch (e) {
      state = AsyncData(baseState.copyWith(isBusy: false, lastError: '$e'));
      rethrow;
    }
  }

  /// Explicitly confirms and executes a pending proposal after user tap.
  Future<SmartisProposalView> confirmProposal(SmartisProposalView proposal) async {
    final current = state.valueOrNull ?? await future;
    state = AsyncData(current.copyWith(isBusy: true, clearError: true));

    if (proposal.fromRemoteHost) {
      final client = _activeClient;
      if (client == null) {
        final err = DomainError(
          'SMARTIS_HOST_OFFLINE',
          'Paired SMARTIS Host disconnected before confirmation; re-interpret offline.',
        );
        state = AsyncData(
          current.copyWith(
            mode: SmartisConnectionMode.offlineLocal,
            clearHostName: true,
            clearHostDeviceId: true,
            clearLlmModelName: true,
            failedOpenFromHost: true,
            isBusy: false,
            lastError: err.message,
          ),
        );
        throw err;
      }
      try {
        final executed = await client.confirmProposal(proposal.id);
        // Best-effort sync back to local SQLite so inventory views stay up to date.
        final hostId = _activeEndpoint?.deviceId;
        if (hostId != null) {
          try {
            await ref.read(syncControllerProvider.notifier).syncWithPeer(hostId);
          } catch (_) {
            // Non-fatal if peer sync wasn't configured for same space.
          }
        }
        await ref.read(inventoryControllerProvider.notifier).refresh();
        final updatedList = <SmartisProposalView>[
          executed,
          ...current.proposals.where((p) => p.id != executed.id),
        ];
        state = AsyncData(
          current.copyWith(
            isBusy: false,
            activeProposal: executed,
            proposals: updatedList,
            clearError: true,
          ),
        );
        return executed;
      } on SmartisHostUnreachableException catch (e) {
        _closeClient();
        state = AsyncData(
          current.copyWith(
            mode: SmartisConnectionMode.offlineLocal,
            clearHostName: true,
            clearHostDeviceId: true,
            clearLlmModelName: true,
            failedOpenFromHost: true,
            isBusy: false,
            lastError: e.message,
          ),
        );
        rethrow;
      } catch (e) {
        state = AsyncData(current.copyWith(isBusy: false, lastError: '$e'));
        rethrow;
      }
    }

    // Local SQLite execution via real SmartisProposalLifecycle (accept -> executeAccepted).
    try {
      final inv = ref.read(inventoryControllerProvider.notifier);
      final executedView = await inv.runSerializedMutation(() async {
        final lifecycle = _localLifecycle();
        await lifecycle.accept(ctx: _ctx(), proposalId: proposal.id);
        final executedSigned = await lifecycle.executeAccepted(
          ctx: _ctx(),
          proposalId: proposal.id,
        );
        await inv.refresh();
        return SmartisProposalView.fromSignedProposal(executedSigned);
      });
      state = AsyncData(
        current.copyWith(
          isBusy: false,
          activeProposal: executedView,
          proposals: _loadLocalProposals(),
          clearError: true,
        ),
      );
      return executedView;
    } catch (e) {
      state = AsyncData(current.copyWith(isBusy: false, lastError: '$e'));
      rethrow;
    }
  }

  /// Explicitly rejects a pending proposal without mutating inventory.
  Future<SmartisProposalView> rejectProposal(
    SmartisProposalView proposal, {
    String reason = 'Rejected by operator',
  }) async {
    final current = state.valueOrNull ?? await future;
    state = AsyncData(current.copyWith(isBusy: true, clearError: true));

    if (proposal.fromRemoteHost && _activeClient != null) {
      try {
        final rejected =
            await _activeClient!.rejectProposal(proposal.id, reason: reason);
        final updatedList = <SmartisProposalView>[
          rejected,
          ...current.proposals.where((p) => p.id != rejected.id),
        ];
        state = AsyncData(
          current.copyWith(
            isBusy: false,
            activeProposal: rejected,
            proposals: updatedList,
            clearError: true,
          ),
        );
        return rejected;
      } on SmartisHostUnreachableException {
        _closeClient();
        state = AsyncData(
          current.copyWith(
            mode: SmartisConnectionMode.offlineLocal,
            clearHostName: true,
            clearHostDeviceId: true,
            clearLlmModelName: true,
            failedOpenFromHost: true,
            isBusy: false,
            clearActiveProposal: true,
          ),
        );
        return proposal;
      } catch (e) {
        state = AsyncData(current.copyWith(isBusy: false, lastError: '$e'));
        rethrow;
      }
    }

    // Non-persisted clarification draft: just clear preview.
    if (proposal.id.startsWith('draft-')) {
      state = AsyncData(
        current.copyWith(
          isBusy: false,
          clearActiveProposal: true,
          clearError: true,
        ),
      );
      return proposal;
    }

    try {
      final inv = ref.read(inventoryControllerProvider.notifier);
      final rejectedView = await inv.runSerializedMutation(() async {
        final lifecycle = _localLifecycle();
        final rejectedSigned = await lifecycle.reject(
          ctx: _ctx(),
          proposalId: proposal.id,
          reason: reason,
        );
        await inv.refresh();
        return SmartisProposalView.fromSignedProposal(rejectedSigned);
      });
      state = AsyncData(
        current.copyWith(
          isBusy: false,
          activeProposal: rejectedView,
          proposals: _loadLocalProposals(),
          clearError: true,
        ),
      );
      return rejectedView;
    } catch (e) {
      state = AsyncData(current.copyWith(isBusy: false, lastError: '$e'));
      rethrow;
    }
  }

  /// Runs real deterministic advisor + low-stock + expiry + open conflict checks
  /// and ingests deduplicated signals into SQLite (or connected SMARTIS Host).
  Future<List<SmartisSignalView>> runAdvisor() async {
    final current = state.valueOrNull ?? await future;
    state = AsyncData(current.copyWith(isBusy: true, clearError: true));

    final client = _activeClient;
    if (client != null && current.isConnectedToHost) {
      try {
        await client.runAdvisor();
        final signals = await client.listSignals();
        state = AsyncData(
          current.copyWith(
            isBusy: false,
            signals: signals,
            failedOpenFromHost: false,
            clearError: true,
          ),
        );
        return signals;
      } on SmartisHostUnreachableException {
        _closeClient();
        return _runAdvisorLocally(
          current.copyWith(
            mode: SmartisConnectionMode.offlineLocal,
            clearHostName: true,
            clearHostDeviceId: true,
            clearLlmModelName: true,
            failedOpenFromHost: true,
          ),
        );
      } catch (e) {
        state = AsyncData(current.copyWith(isBusy: false, lastError: '$e'));
        rethrow;
      }
    }

    return _runAdvisorLocally(current);
  }

  Future<List<SmartisSignalView>> _runAdvisorLocally(
    SmartisUiState baseState,
  ) async {
    try {
      final inv = ref.read(inventoryControllerProvider.notifier);
      await inv.runSerializedMutation(() async {
        final ctx = _ctx();
        final autoCtx = inv.engine.buildAutomationContext(ctx);
        final proposals = <AutomationProposal>[
          ..._advisor.propose(autoCtx),
          ..._evaluateOperationalSignals(autoCtx, inv.clock.nowUtc()),
        ];
        final signalService = SmartisSignalService(inv.engine);
        if (proposals.isNotEmpty) {
          await signalService.ingestProposals(ctx: ctx, proposals: proposals);
          await inv.refresh();
        }
      });
      final updatedSignals = _loadLocalSignals();
      state = AsyncData(
        baseState.copyWith(
          isBusy: false,
          signals: updatedSignals,
          clearError: true,
        ),
      );
      return updatedSignals;
    } catch (e) {
      state = AsyncData(baseState.copyWith(isBusy: false, lastError: '$e'));
      rethrow;
    }
  }

  /// Deterministic low-stock, expiry, and open discrepancy/conflict checks
  /// complementing [DeterministicInventoryAdvisor] rule evaluations.
  List<AutomationProposal> _evaluateOperationalSignals(
    InventoryAutomationContext autoCtx,
    DateTime nowUtc,
  ) {
    final out = <AutomationProposal>[];

    // 1. Low stock check using Item/ItemType metadata['minQuantity'] (or <= 1 when zero reorder rule exists).
    final hasReorderRule =
        autoCtx.rules.any((r) => r.kind == RuleKind.reorder);
    for (final row in autoCtx.currentInventory) {
      final attrMin = row.item.metadata['minQuantity'] ??
          row.itemType.metadata['minQuantity'];
      if (attrMin is num && row.availableQuantity < attrMin) {
        out.add(
          AutomationProposal(
            kind: AutomationProposalKind.reorderStock,
            severity: row.availableQuantity <= 0
                ? AutomationProposalSeverity.critical
                : AutomationProposalSeverity.warning,
            confidence: 1.0,
            nodeId: row.node.id,
            reason:
                'Low stock (${row.availableQuantity} < $attrMin) for ${row.itemType.sku} (${row.itemType.name}) in ${row.node.name}',
          ),
        );
      } else if (!hasReorderRule && row.availableQuantity <= 1) {
        out.add(
          AutomationProposal(
            kind: AutomationProposalKind.reorderStock,
            severity: row.availableQuantity <= 0
                ? AutomationProposalSeverity.critical
                : AutomationProposalSeverity.warning,
            confidence: 0.9,
            nodeId: row.node.id,
            reason:
                'Low stock (${row.availableQuantity}) for ${row.itemType.sku} (${row.itemType.name}) in ${row.node.name}',
          ),
        );
      }

      // 2. Expiry check from item metadata['expiresAt'] / metadata['expiryDate'].
      final rawExp =
          row.item.metadata['expiresAt'] ?? row.item.metadata['expiryDate'];
      if (rawExp is String) {
        final exp = DateTime.tryParse(rawExp)?.toUtc();
        if (exp != null) {
          final daysLeft = exp.difference(nowUtc).inDays;
          if (daysLeft <= 14) {
            out.add(
              AutomationProposal(
                kind: AutomationProposalKind.observeDevice,
                severity: daysLeft <= 0
                    ? AutomationProposalSeverity.critical
                    : AutomationProposalSeverity.warning,
                confidence: 1.0,
                nodeId: row.node.id,
                reason: daysLeft <= 0
                    ? 'Expired item ${row.itemType.sku} (${row.item.id}) expired on $rawExp'
                    : 'Expiring soon ($daysLeft d) for ${row.itemType.sku} (${row.item.id})',
              ),
            );
          }
        }
      }
    }

    // 3. Open discrepancy / sync conflict tasks.
    for (final task in autoCtx.tasks) {
      if (task.status == TaskStatus.open &&
          (task.kind == TaskKind.syncConflict ||
              task.kind == TaskKind.countDiscrepancy)) {
        out.add(
          AutomationProposal(
            kind: AutomationProposalKind.reviewRule,
            severity: AutomationProposalSeverity.warning,
            confidence: 1.0,
            reason: 'Open ${task.kind.name}: ${task.title}',
          ),
        );
      }
    }

    return out;
  }

  Future<void> dismissSignal(
    SmartisSignalView signal, {
    String reason = 'Dismissed by operator',
  }) async {
    final current = state.valueOrNull ?? await future;
    state = AsyncData(current.copyWith(isBusy: true, clearError: true));

    if (signal.fromRemoteHost && _activeClient != null) {
      try {
        await _activeClient!.dismissSignal(signal.id, reason: reason);
        final refreshed = await _activeClient!.listSignals();
        state = AsyncData(
          current.copyWith(isBusy: false, signals: refreshed, clearError: true),
        );
        return;
      } on SmartisHostUnreachableException {
        _closeClient();
        state = AsyncData(
          current.copyWith(
            mode: SmartisConnectionMode.offlineLocal,
            clearHostName: true,
            clearHostDeviceId: true,
            clearLlmModelName: true,
            failedOpenFromHost: true,
            isBusy: false,
            signals: _loadLocalSignals(),
          ),
        );
        return;
      } catch (e) {
        state = AsyncData(current.copyWith(isBusy: false, lastError: '$e'));
        rethrow;
      }
    }

    try {
      final inv = ref.read(inventoryControllerProvider.notifier);
      await inv.runSerializedMutation(() async {
        await SmartisSignalService(inv.engine).dismissSignal(
          ctx: _ctx(),
          signalId: signal.id,
          reason: reason,
        );
        await inv.refresh();
      });
      state = AsyncData(
        current.copyWith(
          isBusy: false,
          signals: _loadLocalSignals(),
          clearError: true,
        ),
      );
    } catch (e) {
      state = AsyncData(current.copyWith(isBusy: false, lastError: '$e'));
      rethrow;
    }
  }

  Future<void> resolveSignal(
    SmartisSignalView signal, {
    String resolution = 'Resolved by operator',
  }) async {
    final current = state.valueOrNull ?? await future;
    state = AsyncData(current.copyWith(isBusy: true, clearError: true));

    if (signal.fromRemoteHost && _activeClient != null) {
      try {
        await _activeClient!.resolveSignal(signal.id, resolution: resolution);
        final refreshed = await _activeClient!.listSignals();
        state = AsyncData(
          current.copyWith(isBusy: false, signals: refreshed, clearError: true),
        );
        return;
      } on SmartisHostUnreachableException {
        _closeClient();
        state = AsyncData(
          current.copyWith(
            mode: SmartisConnectionMode.offlineLocal,
            clearHostName: true,
            clearHostDeviceId: true,
            clearLlmModelName: true,
            failedOpenFromHost: true,
            isBusy: false,
            signals: _loadLocalSignals(),
          ),
        );
        return;
      } catch (e) {
        state = AsyncData(current.copyWith(isBusy: false, lastError: '$e'));
        rethrow;
      }
    }

    try {
      final inv = ref.read(inventoryControllerProvider.notifier);
      await inv.runSerializedMutation(() async {
        final eng = inv.engine;
        final ctx = _ctx();
        eng.authorize(ctx, Permissions.proposalsApprove, allowBootstrap: false);
        final raw = eng.state.smartisSignals[signal.id];
        assertDomain(raw != null, 'SIGNAL_NOT_FOUND', 'Unknown signal: ${signal.id}');
        assertDomain(
          raw!['status'] == 'active',
          'SIGNAL_NOT_ACTIVE',
          'Only active signals can be resolved',
        );
        final updated = <String, Object?>{
          ...raw,
          'status': 'resolved',
          'dismissalReason': normalizeName(resolution, 'resolution'),
          'updatedAt': eng.clock.nowUtc().toIso8601String(),
        };
        await eng.recordSmartisEvent(
          ctx: ctx,
          eventType: DomainEventType.smartisSignalResolved,
          aggregateType: AggregateType.smartisSignal,
          aggregateId: signal.id,
          entityVersion: 2,
          payload: <String, Object?>{'signal': updated},
          requiredPermission: Permissions.proposalsApprove,
        );
        await inv.refresh();
      });
      state = AsyncData(
        current.copyWith(
          isBusy: false,
          signals: _loadLocalSignals(),
          clearError: true,
        ),
      );
    } catch (e) {
      state = AsyncData(current.copyWith(isBusy: false, lastError: '$e'));
      rethrow;
    }
  }

  /// Creates a safe, unapplied Proposal Preview draft from an actionable signal
  /// (never mutating inventory before user confirmation).
  Future<SmartisProposalView?> createProposalFromSignal(
    SmartisSignalView signal,
  ) async {
    final cmd = signal.suggestedCommand;
    if (cmd == null || cmd.trim().isEmpty) return null;
    return interpretCommand(cmd);
  }
}

final smartisControllerProvider =
    AsyncNotifierProvider<SmartisController, SmartisUiState>(
  SmartisController.new,
);
