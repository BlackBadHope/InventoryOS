import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

enum NodeKind {
  warehouse,
  room,
  zone,
  rack,
  shelf,
  bin,
  box,
  container,
  device,
  custom;

  static NodeKind parse(String raw) => NodeKind.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_NODE_KIND', 'Unknown NodeKind: $raw'),
      );
}

@immutable
final class StorageNode {
  final String id;
  final String name;
  final NodeKind kind;
  final String? parentId;
  final List<String> labels;
  final Map<String, Object?> metadata;
  final int version;
  final bool deleted;
  final String? deletedAt;

  const StorageNode._({
    required this.id,
    required this.name,
    required this.kind,
    required this.parentId,
    required this.labels,
    required this.metadata,
    required this.version,
    required this.deleted,
    required this.deletedAt,
  });

  factory StorageNode.create({
    required String id,
    required String name,
    required NodeKind kind,
    String? parentId,
    Iterable<String>? labels,
    Map<String, Object?>? metadata,
    int version = 1,
    bool deleted = false,
    String? deletedAt,
  }) {
    final cleanId = normalizeId(id, 'node.id');
    assertDomain(cleanId != parentId, 'INVALID_NODE_PARENT', 'A node cannot be its own parent');
    return StorageNode._(
      id: cleanId,
      name: normalizeName(name, 'node.name'),
      kind: kind,
      parentId: parentId,
      labels: freezeLabels(labels),
      metadata: freezeMetadata(metadata),
      version: version,
      deleted: deleted,
      deletedAt: deletedAt,
    );
  }

  StorageNode copyWith({
    int? version,
    bool? deleted,
    String? deletedAt,
    bool clearDeletedAt = false,
  }) =>
      StorageNode._(
        id: id,
        name: name,
        kind: kind,
        parentId: parentId,
        labels: labels,
        metadata: metadata,
        version: version ?? this.version,
        deleted: deleted ?? this.deleted,
        deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'kind': kind.name,
        'parentId': parentId,
        'labels': labels,
        'metadata': metadata,
        'version': version,
        'deleted': deleted,
        'deletedAt': deletedAt,
      };

  static StorageNode fromJson(Map<String, Object?> json) => StorageNode._(
        id: json['id'] as String,
        name: json['name'] as String,
        kind: NodeKind.parse(json['kind'] as String),
        parentId: json['parentId'] as String?,
        labels: List<String>.unmodifiable((json['labels'] as List<Object?>? ?? const <Object?>[]).cast<String>()),
        metadata: freezeMetadata((json['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>()),
        version: json['version'] as int,
        deleted: json['deleted'] as bool? ?? false,
        deletedAt: json['deletedAt'] as String?,
      );
}
