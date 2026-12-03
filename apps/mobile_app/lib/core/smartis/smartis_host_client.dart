import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:inventory_core/inventory_core.dart';

/// Thrown when the paired SMARTIS Local Host is offline, unreachable, timed out,
/// or does not expose SMARTIS endpoints (triggering seamless fail-open to the
/// local deterministic offline parser).
class SmartisHostUnreachableException implements Exception {
  const SmartisHostUnreachableException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => 'SmartisHostUnreachableException: $message';
}

/// Thrown when a reachable SMARTIS Local Host returns a 4xx business/auth error.
class SmartisHostApiException implements Exception {
  const SmartisHostApiException({
    required this.statusCode,
    required this.code,
    required this.message,
  });

  final int statusCode;
  final String code;
  final String message;

  @override
  String toString() => 'SmartisHostApiException($statusCode/$code): $message';
}

@immutable
class SmartisHostStatus {
  const SmartisHostStatus({
    required this.hostName,
    required this.llmMode,
    this.modelName,
    required this.pairedDevicesCount,
    required this.pendingSignalsCount,
    required this.pendingProposalsCount,
  });

  final String hostName;
  final String llmMode;
  final String? modelName;
  final int pairedDevicesCount;
  final int pendingSignalsCount;
  final int pendingProposalsCount;

  bool get isLlmActive =>
      llmMode == 'llm_gguf' ||
      llmMode == 'llm' ||
      llmMode == 'qwen3' ||
      llmMode == 'online';

  static SmartisHostStatus fromJson(
    Map<String, dynamic> json, {
    required String fallbackHostName,
  }) {
    return SmartisHostStatus(
      hostName: (json['hostName'] as String?)?.trim().isNotEmpty == true
          ? (json['hostName'] as String).trim()
          : fallbackHostName,
      llmMode: (json['llmMode'] as String?) ??
          (json['mode'] as String?) ??
          'deterministic_offline',
      modelName: json['modelName'] as String? ?? json['llmModel'] as String?,
      pairedDevicesCount: (json['pairedDevicesCount'] as num?)?.toInt() ?? 0,
      pendingSignalsCount: (json['pendingSignalsCount'] as num?)?.toInt() ?? 0,
      pendingProposalsCount:
          (json['pendingProposalsCount'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class SmartisProposalView {
  const SmartisProposalView({
    required this.id,
    required this.status,
    required this.intent,
    required this.draftStatus,
    required this.language,
    required this.input,
    required this.explanation,
    required this.previewSummary,
    required this.requiresConfirmation,
    required this.isHighRisk,
    required this.source,
    required this.expiresAt,
    required this.createdAt,
    required this.proposedBy,
    this.approvedBy,
    this.executionActorId,
    this.command,
    this.candidates = const <String>[],
    this.rejectionReason,
    this.failureReason,
    this.fromRemoteHost = false,
  });

  final String id;
  final String status;
  final String intent;
  final String draftStatus;
  final String language;
  final String input;
  final String explanation;
  final String previewSummary;
  final bool requiresConfirmation;
  final bool isHighRisk;
  final String source;
  final String expiresAt;
  final String createdAt;
  final String proposedBy;
  final String? approvedBy;
  final String? executionActorId;
  final Map<String, Object?>? command;
  final List<String> candidates;
  final String? rejectionReason;
  final String? failureReason;
  final bool fromRemoteHost;

  bool get isPending =>
      id.isNotEmpty &&
      status == 'proposed' &&
      draftStatus == 'ready' &&
      requiresConfirmation;
  bool get isFromLlm => source == 'llm_gguf' || source == 'llm';

  static bool isHighRiskIntent(String intentWireName) {
    return intentWireName == SmartisIntent.softDeleteEntity.wireName ||
        intentWireName == SmartisIntent.consumeItem.wireName ||
        intentWireName == SmartisIntent.countItem.wireName ||
        intentWireName == SmartisIntent.fulfillReservation.wireName ||
        intentWireName == SmartisIntent.revokeCode.wireName;
  }

  static SmartisProposalView fromSignedProposal(
    SignedSmartisProposal proposal, {
    String? previewSummary,
    String source = 'deterministic_offline',
    bool fromRemoteHost = false,
    bool? requiresConfirmation,
  }) {
    final intentWire = proposal.draft.intent.wireName;
    final highRisk = isHighRiskIntent(intentWire) ||
        proposal.policy.requireDistinctApprover;
    return SmartisProposalView(
      id: proposal.id,
      status: proposal.status.name,
      intent: intentWire,
      draftStatus: proposal.draft.status.wireName,
      language: proposal.draft.language.name,
      input: proposal.draft.input,
      explanation: proposal.draft.explanation,
      previewSummary:
          previewSummary ?? _buildLocalPreviewSummary(proposal.draft),
      requiresConfirmation: requiresConfirmation ?? true,
      isHighRisk: highRisk,
      source: source,
      expiresAt: proposal.policy.expiresAt,
      createdAt: proposal.policy.createdAt,
      proposedBy: proposal.policy.proposedBy,
      approvedBy: proposal.policy.approvedBy,
      executionActorId: proposal.policy.executionActorId,
      command: proposal.draft.command,
      candidates: proposal.draft.candidates,
      rejectionReason: proposal.rejectionReason,
      failureReason: proposal.failureReason,
      fromRemoteHost: fromRemoteHost,
    );
  }

  static SmartisProposalView fromHostJson(Map<String, dynamic> raw) {
    final proposalMap = raw['proposal'] is Map
        ? (raw['proposal'] as Map).cast<String, dynamic>()
        : raw;
    final draftMap = proposalMap['draft'] is Map
        ? (proposalMap['draft'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final policyMap = proposalMap['policy'] is Map
        ? (proposalMap['policy'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final previewMap = raw['preview'] is Map
        ? (raw['preview'] as Map).cast<String, dynamic>()
        : (proposalMap['preview'] is Map
            ? (proposalMap['preview'] as Map).cast<String, dynamic>()
            : const <String, dynamic>{});

    final intent = (draftMap['intent'] as String?) ??
        (raw['intent'] as String?) ??
        (previewMap['intent'] as String?) ??
        'unsupported';
    final draftStatus = (draftMap['status'] as String?) ??
        (raw['draftStatus'] as String?) ??
        'ready';
    final explanation = (draftMap['explanation'] as String?) ??
        (raw['explanation'] as String?) ??
        (previewMap['summary'] as String?) ??
        '';
    final queryAnswer = raw['queryAnswer'] as String?;
    final validationWarning = previewMap['validationWarning'] as String?;
    final basePreviewSummary = (queryAnswer != null && queryAnswer.trim().isNotEmpty)
        ? queryAnswer.trim()
        : ((previewMap['summary'] as String?) ??
            (raw['previewSummary'] as String?) ??
            (raw['summary'] as String?) ??
            explanation);
    final previewSummary =
        (validationWarning != null && validationWarning.trim().isNotEmpty)
            ? '$basePreviewSummary · ${validationWarning.trim()}'
            : basePreviewSummary;
    final source = (raw['source'] as String?) ??
        (proposalMap['source'] as String?) ??
        (previewMap['source'] as String?) ??
        'llm_gguf';
    final requiresConf = (raw['requiresConfirmation'] as bool?) ??
        (raw['requires_confirmation'] as bool?) ??
        (previewMap['requiresConfirmation'] as bool?) ??
        (previewMap['requires_confirmation'] as bool?) ??
        true;
    final highRisk = isHighRiskIntent(intent) ||
        previewMap['riskLevel'] == 'high' ||
        (previewMap['highRisk'] as bool? ?? false) ||
        (raw['highRisk'] as bool? ?? false) ||
        (policyMap['requireDistinctApprover'] as bool? ?? false);

    return SmartisProposalView(
      id: (proposalMap['id'] as String?) ?? (raw['proposalId'] as String?) ?? '',
      status: (proposalMap['status'] as String?) ??
          (raw['status'] as String?) ??
          'proposed',
      intent: intent,
      draftStatus: draftStatus,
      language: (draftMap['language'] as String?) ?? 'unknown',
      input: (draftMap['input'] as String?) ?? (raw['input'] as String?) ?? '',
      explanation: explanation,
      previewSummary: previewSummary.isNotEmpty ? previewSummary : explanation,
      requiresConfirmation: requiresConf,
      isHighRisk: highRisk,
      source: source,
      expiresAt: (policyMap['expiresAt'] as String?) ??
          (raw['expiresAt'] as String?) ??
          '',
      createdAt: (policyMap['createdAt'] as String?) ??
          (raw['createdAt'] as String?) ??
          '',
      proposedBy: (policyMap['proposedBy'] as String?) ?? '',
      approvedBy: policyMap['approvedBy'] as String?,
      executionActorId: policyMap['executionActorId'] as String?,
      command: draftMap['command'] is Map
          ? (draftMap['command'] as Map).cast<String, Object?>()
          : null,
      candidates: (draftMap['candidates'] as List<Object?>? ?? const [])
          .map((e) => '$e')
          .toList(growable: false),
      rejectionReason: proposalMap['rejectionReason'] as String?,
      failureReason: proposalMap['failureReason'] as String?,
      fromRemoteHost: true,
    );
  }

  static String _buildLocalPreviewSummary(SmartisCommandDraft draft) {
    final cmd = draft.command;
    if (cmd == null || cmd.isEmpty) return draft.explanation;
    final parts = <String>[draft.explanation];
    final qty = cmd['quantity'] ?? cmd['countedQuantity'];
    if (qty != null) parts.add('qty: $qty');
    final name = cmd['name'] ?? cmd['label'];
    if (name != null) parts.add('name: $name');
    final reason = cmd['reason'];
    if (reason != null) parts.add('reason: $reason');
    return parts.join(' · ');
  }
}

@immutable
class SmartisSignalView {
  const SmartisSignalView({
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
    this.suggestedCommand,
    this.fromRemoteHost = false,
  });

  final String id;
  final String status;
  final String kind;
  final String severity;
  final String dedupeKey;
  final String reason;
  final String? ruleId;
  final String? nodeId;
  final String createdAt;
  final String updatedAt;
  final String? dismissalReason;
  final String? suggestedCommand;
  final bool fromRemoteHost;

  bool get isActive => status == 'active';
  bool get isActionable =>
      isActive &&
      (suggestedCommand != null ||
          kind == AutomationProposalKind.reorderStock.name ||
          kind == AutomationProposalKind.moveItem.name);

  static SmartisSignalView fromJsonMap(
    Map<String, Object?> json, {
    bool fromRemoteHost = false,
    String? suggestedCommand,
  }) {
    return SmartisSignalView(
      id: (json['id'] as String?) ?? '',
      status: (json['status'] as String?) ?? 'active',
      kind: (json['kind'] as String?) ?? 'reviewRule',
      severity: (json['severity'] as String?) ?? 'info',
      dedupeKey: (json['dedupeKey'] as String?) ?? '',
      reason: (json['reason'] as String?) ?? '',
      ruleId: json['ruleId'] as String?,
      nodeId: json['nodeId'] as String?,
      createdAt: (json['createdAt'] as String?) ?? '',
      updatedAt: (json['updatedAt'] as String?) ?? '',
      dismissalReason: json['dismissalReason'] as String?,
      suggestedCommand:
          suggestedCommand ?? (json['suggestedCommand'] as String?),
      fromRemoteHost: fromRemoteHost,
    );
  }
}

/// Real `dart:io` HTTP client for the InventoryOS SMARTIS Local Host (`/v1/smartis/*`).
/// Fails cleanly with [SmartisHostUnreachableException] on connection/timeout/5xx
/// so [SmartisController] can seamlessly fall back to the local offline parser.
class SmartisHostClient {
  SmartisHostClient({
    required this.baseUri,
    required this.authToken,
    this.hostDisplayName = 'SMARTIS Local Host',
    this.timeout = const Duration(seconds: 6),
    this.maxResponseBytes = 1024 * 1024,
    HttpClient? httpClient,
  }) : _http = httpClient ?? HttpClient()
          ..connectionTimeout = const Duration(seconds: 3);

  final Uri baseUri;
  final String authToken;
  final String hostDisplayName;
  final Duration timeout;
  final int maxResponseBytes;
  final HttpClient _http;

  void close({bool force = false}) {
    _http.close(force: force);
  }

  Future<SmartisHostStatus> fetchStatus() async {
    final json = await _requestJson('GET', '/v1/host/status', treat404AsUnreachable: true);
    return SmartisHostStatus.fromJson(json, fallbackHostName: hostDisplayName);
  }

  Future<SmartisProposalView> interpret({
    required String text,
    String? languageHint,
  }) async {
    final json = await _requestJson(
      'POST',
      '/v1/smartis/interpret',
      body: <String, Object?>{
        'input': text,
        'text': text,
        'language': ?languageHint,
      },
    );
    return SmartisProposalView.fromHostJson(json);
  }

  Future<List<SmartisProposalView>> listProposals() async {
    final json = await _requestJson('GET', '/v1/smartis/proposals');
    final rawList = (json['proposals'] as List<Object?>?) ??
        (json['items'] as List<Object?>?) ??
        const <Object?>[];
    return rawList
        .whereType<Map>()
        .map((e) => SmartisProposalView.fromHostJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Future<SmartisProposalView> confirmProposal(String proposalId) async {
    final json = await _requestJson(
      'POST',
      '/v1/smartis/proposals/${Uri.encodeComponent(proposalId)}/confirm',
      body: const <String, Object?>{},
    );
    return SmartisProposalView.fromHostJson(json);
  }

  Future<SmartisProposalView> rejectProposal(
    String proposalId, {
    String reason = 'Rejected by operator',
  }) async {
    final json = await _requestJson(
      'POST',
      '/v1/smartis/proposals/${Uri.encodeComponent(proposalId)}/reject',
      body: <String, Object?>{'reason': reason},
    );
    return SmartisProposalView.fromHostJson(json);
  }

  Future<List<SmartisSignalView>> runAdvisor() async {
    final json = await _requestJson(
      'POST',
      '/v1/smartis/advise',
      body: const <String, Object?>{},
    );
    final rawList = (json['signals'] as List<Object?>?) ??
        (json['created'] as List<Object?>?) ??
        const <Object?>[];
    if (rawList.isNotEmpty) {
      return rawList
          .whereType<Map>()
          .map((e) => SmartisSignalView.fromJsonMap(
                e.cast<String, Object?>(),
                fromRemoteHost: true,
              ))
          .toList(growable: false);
    }
    return listSignals();
  }

  Future<List<SmartisSignalView>> listSignals() async {
    final json = await _requestJson('GET', '/v1/smartis/signals');
    final rawList = (json['signals'] as List<Object?>?) ??
        (json['items'] as List<Object?>?) ??
        const <Object?>[];
    return rawList
        .whereType<Map>()
        .map((e) => SmartisSignalView.fromJsonMap(
              e.cast<String, Object?>(),
              fromRemoteHost: true,
            ))
        .toList(growable: false);
  }

  Future<SmartisSignalView> dismissSignal(
    String signalId, {
    String reason = 'Dismissed by operator',
  }) async {
    final json = await _requestJson(
      'POST',
      '/v1/smartis/signals/${Uri.encodeComponent(signalId)}/dismiss',
      body: <String, Object?>{'reason': reason},
    );
    final sigMap = json['signal'] is Map
        ? (json['signal'] as Map).cast<String, Object?>()
        : json.cast<String, Object?>();
    return SmartisSignalView.fromJsonMap(sigMap, fromRemoteHost: true);
  }

  Future<SmartisSignalView> resolveSignal(
    String signalId, {
    String resolution = 'Resolved by operator',
  }) async {
    final json = await _requestJson(
      'POST',
      '/v1/smartis/signals/${Uri.encodeComponent(signalId)}/resolve',
      body: <String, Object?>{
        'resolution': resolution,
        'reason': resolution,
      },
    );
    final sigMap = json['signal'] is Map
        ? (json['signal'] as Map).cast<String, Object?>()
        : json.cast<String, Object?>();
    return SmartisSignalView.fromJsonMap(sigMap, fromRemoteHost: true);
  }

  Future<Map<String, dynamic>> _requestJson(
    String method,
    String path, {
    Map<String, Object?>? body,
    bool treat404AsUnreachable = false,
  }) async {
    final uri = baseUri.resolve(path);
    try {
      final req = await _http.openUrl(method, uri).timeout(timeout);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $authToken');
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final resp = await req.close().timeout(timeout);
      final bytes = await _readBoundedBytes(resp).timeout(timeout);
      final decodedText = utf8.decode(bytes, allowMalformed: true).trim();
      Map<String, dynamic> decoded = <String, dynamic>{};
      if (decodedText.isNotEmpty) {
        final raw = jsonDecode(decodedText);
        if (raw is Map<String, dynamic>) {
          decoded = raw;
        } else if (raw is Map) {
          decoded = raw.cast<String, dynamic>();
        }
      }

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return decoded;
      }
      if (resp.statusCode >= 500 || (treat404AsUnreachable && resp.statusCode == 404)) {
        throw SmartisHostUnreachableException(
          'Host returned HTTP ${resp.statusCode}',
        );
      }
      throw SmartisHostApiException(
        statusCode: resp.statusCode,
        code: (decoded['code'] as String?) ?? 'HTTP_${resp.statusCode}',
        message: (decoded['message'] as String?) ??
            (decoded['error'] as String?) ??
            'Host rejected request (HTTP ${resp.statusCode})',
      );
    } on SmartisHostUnreachableException {
      rethrow;
    } on SmartisHostApiException {
      rethrow;
    } on TimeoutException catch (e) {
      throw SmartisHostUnreachableException('Host request timed out', e);
    } on SocketException catch (e) {
      throw SmartisHostUnreachableException('Host socket unreachable', e);
    } on HttpException catch (e) {
      throw SmartisHostUnreachableException('Host HTTP error', e);
    } on FormatException catch (e) {
      throw SmartisHostUnreachableException('Host returned invalid JSON', e);
    }
  }

  Future<List<int>> _readBoundedBytes(HttpClientResponse resp) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in resp) {
      total += chunk.length;
      if (total > maxResponseBytes) {
        throw const SmartisHostUnreachableException(
          'Host response exceeded safety size cap',
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }
}
