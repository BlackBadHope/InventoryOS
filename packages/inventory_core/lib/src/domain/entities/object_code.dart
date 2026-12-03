import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

enum ObjectCodeKind {
  qr,
  barcode,
  rfid,
  manual;

  static ObjectCodeKind parse(String raw) => ObjectCodeKind.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_CODE_KIND', 'Unknown ObjectCodeKind: $raw'),
      );
}

enum ObjectCodeStatus {
  active,
  revoked;

  static ObjectCodeStatus parse(String raw) => ObjectCodeStatus.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_CODE_STATUS', 'Unknown ObjectCodeStatus: $raw'),
      );
}

enum ObjectCodeTargetKind {
  node,
  itemType,
  item,
  reservation;

  static ObjectCodeTargetKind parse(String raw) => ObjectCodeTargetKind.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_CODE_TARGET', 'Unknown ObjectCodeTargetKind: $raw'),
      );
}

@immutable
final class ObjectCodeTarget {
  final ObjectCodeTargetKind kind;
  final String id;

  const ObjectCodeTarget({required this.kind, required this.id});

  Map<String, Object?> toJson() => <String, Object?>{'kind': kind.name, 'id': id};

  static ObjectCodeTarget fromJson(Map<String, Object?> json) => ObjectCodeTarget(
        kind: ObjectCodeTargetKind.parse(json['kind'] as String),
        id: normalizeId(json['id'] as String, 'objectCode.target.id'),
      );
}

@immutable
final class ObjectCode {
  final String id;
  final String value;
  final ObjectCodeKind kind;
  final ObjectCodeTarget target;
  final ObjectCodeStatus status;
  final String createdAt;
  final String? revokedAt;
  final String? revokeReason;
  final int version;

  const ObjectCode._({
    required this.id,
    required this.value,
    required this.kind,
    required this.target,
    required this.status,
    required this.createdAt,
    required this.revokedAt,
    required this.revokeReason,
    required this.version,
  });

  factory ObjectCode.create({
    required String id,
    required String value,
    required ObjectCodeKind kind,
    required ObjectCodeTarget target,
    ObjectCodeStatus status = ObjectCodeStatus.active,
    required String createdAt,
    String? revokedAt,
    String? revokeReason,
    int version = 1,
  }) {
    assertIsoDateTime(createdAt, 'objectCode.createdAt');
    if (revokedAt != null) assertIsoDateTime(revokedAt, 'objectCode.revokedAt');
    assertDomain(
      status != ObjectCodeStatus.revoked || (revokedAt != null && revokeReason != null),
      'INVALID_CODE_STATUS',
      'Revoked codes require revokedAt and revokeReason',
    );
    return ObjectCode._(
      id: normalizeId(id, 'objectCode.id'),
      value: normalizeName(value, 'objectCode.value'),
      kind: kind,
      target: target,
      status: status,
      createdAt: createdAt,
      revokedAt: revokedAt,
      revokeReason: revokeReason == null ? null : normalizeName(revokeReason, 'objectCode.revokeReason'),
      version: version,
    );
  }

  ObjectCode revoke(String at, String reason) {
    assertDomain(status == ObjectCodeStatus.active, 'CODE_NOT_ACTIVE', 'Only active codes can be revoked');
    return ObjectCode.create(
      id: id,
      value: value,
      kind: kind,
      target: target,
      status: ObjectCodeStatus.revoked,
      createdAt: createdAt,
      revokedAt: at,
      revokeReason: reason,
      version: version + 1,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'value': value,
        'kind': kind.name,
        'target': target.toJson(),
        'status': status.name,
        'createdAt': createdAt,
        'revokedAt': revokedAt,
        'revokeReason': revokeReason,
        'version': version,
      };

  static ObjectCode fromJson(Map<String, Object?> json) => ObjectCode._(
        id: json['id'] as String,
        value: json['value'] as String,
        kind: ObjectCodeKind.parse(json['kind'] as String),
        target: ObjectCodeTarget.fromJson((json['target'] as Map<Object?, Object?>).cast<String, Object?>()),
        status: ObjectCodeStatus.parse(json['status'] as String),
        createdAt: json['createdAt'] as String,
        revokedAt: json['revokedAt'] as String?,
        revokeReason: json['revokeReason'] as String?,
        version: json['version'] as int,
      );
}
