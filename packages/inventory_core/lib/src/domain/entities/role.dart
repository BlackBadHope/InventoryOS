import 'package:meta/meta.dart';

import '../errors.dart';
import '../permissions.dart';
import '../primitives.dart';

@immutable
final class Role {
  final String id;
  final String name;
  final List<String> permissions;
  final String createdAt;
  final Map<String, Object?> metadata;
  final int version;

  const Role._({
    required this.id,
    required this.name,
    required this.permissions,
    required this.createdAt,
    required this.metadata,
    required this.version,
  });

  factory Role.create({
    required String id,
    required String name,
    required Iterable<String> permissions,
    required String createdAt,
    Map<String, Object?>? metadata,
    int version = 1,
  }) {
    assertIsoDateTime(createdAt, 'role.createdAt');
    final normalized = Permissions.normalize(permissions);
    assertDomain(normalized.isNotEmpty, 'ROLE_PERMISSIONS_REQUIRED', 'Role must contain at least one permission');
    return Role._(
      id: normalizeId(id, 'role.id'),
      name: normalizeName(name, 'role.name'),
      permissions: normalized,
      createdAt: createdAt,
      metadata: freezeMetadata(metadata),
      version: version,
    );
  }

  bool hasPermission(String permission) => permissions.contains(permission);

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'permissions': permissions,
        'createdAt': createdAt,
        'metadata': metadata,
        'version': version,
      };

  static Role fromJson(Map<String, Object?> json) => Role._(
        id: json['id'] as String,
        name: json['name'] as String,
        permissions: List<String>.unmodifiable((json['permissions'] as List<Object?>).cast<String>()),
        createdAt: json['createdAt'] as String,
        metadata: freezeMetadata((json['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>()),
        version: json['version'] as int,
      );
}
