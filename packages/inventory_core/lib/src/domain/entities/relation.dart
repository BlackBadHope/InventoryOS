import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

enum RelationKind {
  contains('contains'),
  compatibleWith('compatible_with'),
  requires('requires'),
  controls('controls'),
  observes('observes'),
  adjacentTo('adjacent_to'),
  custom('custom');

  final String wireName;
  const RelationKind(this.wireName);

  static RelationKind parse(String raw) => RelationKind.values.firstWhere(
        (v) => v.wireName == raw || v.name == raw,
        orElse: () => throw DomainError('INVALID_RELATION_KIND', 'Unknown RelationKind: $raw'),
      );
}

@immutable
final class Relation {
  final String id;
  final RelationKind kind;
  final String fromId;
  final String toId;
  final String? label;
  final Map<String, Object?> metadata;

  const Relation._({
    required this.id,
    required this.kind,
    required this.fromId,
    required this.toId,
    required this.label,
    required this.metadata,
  });

  factory Relation.create({
    required String id,
    required RelationKind kind,
    required String fromId,
    required String toId,
    String? label,
    Map<String, Object?>? metadata,
  }) {
    final cleanFrom = normalizeId(fromId, 'relation.fromId');
    final cleanTo = normalizeId(toId, 'relation.toId');
    assertDomain(cleanFrom != cleanTo, 'INVALID_RELATION', 'Relation endpoints must differ');
    return Relation._(
      id: normalizeId(id, 'relation.id'),
      kind: kind,
      fromId: cleanFrom,
      toId: cleanTo,
      label: label == null ? null : normalizeName(label, 'relation.label'),
      metadata: freezeMetadata(metadata),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'kind': kind.wireName,
        'fromId': fromId,
        'toId': toId,
        'label': label,
        'metadata': metadata,
      };

  static Relation fromJson(Map<String, Object?> json) => Relation._(
        id: json['id'] as String,
        kind: RelationKind.parse(json['kind'] as String),
        fromId: json['fromId'] as String,
        toId: json['toId'] as String,
        label: json['label'] as String?,
        metadata: freezeMetadata((json['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>()),
      );
}
