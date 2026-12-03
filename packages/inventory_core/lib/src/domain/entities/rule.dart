import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

enum RuleKind {
  capacity,
  compatibility,
  reorder,
  automation,
  alert,
  custom;

  static RuleKind parse(String raw) => RuleKind.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_RULE_KIND', 'Unknown RuleKind: $raw'),
      );
}

@immutable
final class Rule {
  final String id;
  final String name;
  final RuleKind kind;
  final bool enabled;
  final String? scopeNodeId;
  final String expression;
  final List<String> labels;
  final Map<String, Object?> metadata;
  final int version;

  const Rule._({
    required this.id,
    required this.name,
    required this.kind,
    required this.enabled,
    required this.scopeNodeId,
    required this.expression,
    required this.labels,
    required this.metadata,
    required this.version,
  });

  factory Rule.create({
    required String id,
    required String name,
    required RuleKind kind,
    bool enabled = true,
    String? scopeNodeId,
    required String expression,
    Iterable<String>? labels,
    Map<String, Object?>? metadata,
    int version = 1,
  }) =>
      Rule._(
        id: normalizeId(id, 'rule.id'),
        name: normalizeName(name, 'rule.name'),
        kind: kind,
        enabled: enabled,
        scopeNodeId: scopeNodeId,
        expression: normalizeName(expression, 'rule.expression'),
        labels: freezeLabels(labels),
        metadata: freezeMetadata(metadata),
        version: version,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'kind': kind.name,
        'enabled': enabled,
        'scopeNodeId': scopeNodeId,
        'expression': expression,
        'labels': labels,
        'metadata': metadata,
        'version': version,
      };

  static Rule fromJson(Map<String, Object?> json) => Rule._(
        id: json['id'] as String,
        name: json['name'] as String,
        kind: RuleKind.parse(json['kind'] as String),
        enabled: json['enabled'] as bool,
        scopeNodeId: json['scopeNodeId'] as String?,
        expression: json['expression'] as String,
        labels: List<String>.unmodifiable((json['labels'] as List<Object?>? ?? const <Object?>[]).cast<String>()),
        metadata: freezeMetadata((json['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>()),
        version: json['version'] as int,
      );
}
