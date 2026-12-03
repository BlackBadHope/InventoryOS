import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

enum TaskKind {
  countDiscrepancy('count_discrepancy'),
  syncConflict('sync_conflict'),
  advisorReview('advisor_review'),
  manualReview('manual_review'),
  deviceAlert('device_alert');

  final String wireName;
  const TaskKind(this.wireName);

  static TaskKind parse(String raw) => TaskKind.values.firstWhere(
        (v) => v.wireName == raw || v.name == raw,
        orElse: () => throw DomainError('INVALID_TASK_KIND', 'Unknown TaskKind: $raw'),
      );
}

enum TaskSeverity {
  info,
  warning,
  critical;

  static TaskSeverity parse(String raw) => TaskSeverity.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_TASK_SEVERITY', 'Unknown TaskSeverity: $raw'),
      );
}

enum TaskStatus {
  open,
  resolved,
  dismissed;

  static TaskStatus parse(String raw) => TaskStatus.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_TASK_STATUS', 'Unknown TaskStatus: $raw'),
      );
}

enum TaskSource {
  inventoryCount('inventory_count'),
  sync('sync'),
  advisor('advisor'),
  device('device'),
  system('system'),
  manual('manual');

  final String wireName;
  const TaskSource(this.wireName);

  static TaskSource parse(String raw) => TaskSource.values.firstWhere(
        (v) => v.wireName == raw || v.name == raw,
        orElse: () => throw DomainError('INVALID_TASK_SOURCE', 'Unknown TaskSource: $raw'),
      );
}

@immutable
final class Task {
  final String id;
  final TaskKind kind;
  final TaskStatus status;
  final TaskSeverity severity;
  final TaskSource source;
  final String title;
  final String description;
  final String? relatedItemId;
  final String? relatedNodeId;
  final String? relatedEventId;
  final String createdAt;
  final String? resolvedAt;
  final String? resolvedBy;
  final String? resolution;
  final String? dismissedAt;
  final String? dismissedBy;
  final String? dismissalReason;
  final Map<String, Object?> metadata;
  final int version;

  const Task._({
    required this.id,
    required this.kind,
    required this.status,
    required this.severity,
    required this.source,
    required this.title,
    required this.description,
    required this.relatedItemId,
    required this.relatedNodeId,
    required this.relatedEventId,
    required this.createdAt,
    required this.resolvedAt,
    required this.resolvedBy,
    required this.resolution,
    required this.dismissedAt,
    required this.dismissedBy,
    required this.dismissalReason,
    required this.metadata,
    required this.version,
  });

  factory Task.create({
    required String id,
    required TaskKind kind,
    TaskStatus status = TaskStatus.open,
    required TaskSeverity severity,
    required TaskSource source,
    required String title,
    required String description,
    String? relatedItemId,
    String? relatedNodeId,
    String? relatedEventId,
    required String createdAt,
    String? resolvedAt,
    String? resolvedBy,
    String? resolution,
    String? dismissedAt,
    String? dismissedBy,
    String? dismissalReason,
    Map<String, Object?>? metadata,
    int version = 1,
  }) {
    assertIsoDateTime(createdAt, 'task.createdAt');
    if (resolvedAt != null) assertIsoDateTime(resolvedAt, 'task.resolvedAt');
    if (dismissedAt != null) assertIsoDateTime(dismissedAt, 'task.dismissedAt');
    return Task._(
      id: normalizeId(id, 'task.id'),
      kind: kind,
      status: status,
      severity: severity,
      source: source,
      title: normalizeName(title, 'task.title'),
      description: normalizeName(description, 'task.description'),
      relatedItemId: relatedItemId,
      relatedNodeId: relatedNodeId,
      relatedEventId: relatedEventId,
      createdAt: createdAt,
      resolvedAt: resolvedAt,
      resolvedBy: resolvedBy,
      resolution: resolution == null ? null : normalizeName(resolution, 'task.resolution'),
      dismissedAt: dismissedAt,
      dismissedBy: dismissedBy,
      dismissalReason: dismissalReason == null ? null : normalizeName(dismissalReason, 'task.dismissalReason'),
      metadata: freezeMetadata(metadata),
      version: version,
    );
  }

  Task resolve(String at, String resolution, String? actorId) {
    assertDomain(status == TaskStatus.open, 'TASK_NOT_OPEN', 'Only open tasks can be resolved');
    return Task.create(
      id: id,
      kind: kind,
      status: TaskStatus.resolved,
      severity: severity,
      source: source,
      title: title,
      description: description,
      relatedItemId: relatedItemId,
      relatedNodeId: relatedNodeId,
      relatedEventId: relatedEventId,
      createdAt: createdAt,
      resolvedAt: at,
      resolvedBy: actorId,
      resolution: resolution,
      metadata: metadata,
      version: version + 1,
    );
  }

  Task dismiss(String at, String reason, String? actorId) {
    assertDomain(status == TaskStatus.open, 'TASK_NOT_OPEN', 'Only open tasks can be dismissed');
    return Task.create(
      id: id,
      kind: kind,
      status: TaskStatus.dismissed,
      severity: severity,
      source: source,
      title: title,
      description: description,
      relatedItemId: relatedItemId,
      relatedNodeId: relatedNodeId,
      relatedEventId: relatedEventId,
      createdAt: createdAt,
      dismissedAt: at,
      dismissedBy: actorId,
      dismissalReason: reason,
      metadata: metadata,
      version: version + 1,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'kind': kind.wireName,
        'status': status.name,
        'severity': severity.name,
        'source': source.wireName,
        'title': title,
        'description': description,
        'relatedItemId': relatedItemId,
        'relatedNodeId': relatedNodeId,
        'relatedEventId': relatedEventId,
        'createdAt': createdAt,
        'resolvedAt': resolvedAt,
        'resolvedBy': resolvedBy,
        'resolution': resolution,
        'dismissedAt': dismissedAt,
        'dismissedBy': dismissedBy,
        'dismissalReason': dismissalReason,
        'metadata': metadata,
        'version': version,
      };

  static Task fromJson(Map<String, Object?> json) => Task._(
        id: json['id'] as String,
        kind: TaskKind.parse(json['kind'] as String),
        status: TaskStatus.parse(json['status'] as String),
        severity: TaskSeverity.parse(json['severity'] as String),
        source: TaskSource.parse(json['source'] as String),
        title: json['title'] as String,
        description: json['description'] as String,
        relatedItemId: json['relatedItemId'] as String?,
        relatedNodeId: json['relatedNodeId'] as String?,
        relatedEventId: json['relatedEventId'] as String?,
        createdAt: json['createdAt'] as String,
        resolvedAt: json['resolvedAt'] as String?,
        resolvedBy: json['resolvedBy'] as String?,
        resolution: json['resolution'] as String?,
        dismissedAt: json['dismissedAt'] as String?,
        dismissedBy: json['dismissedBy'] as String?,
        dismissalReason: json['dismissalReason'] as String?,
        metadata: freezeMetadata((json['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>()),
        version: json['version'] as int,
      );
}
