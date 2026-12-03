import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

enum UserStatus {
  active,
  suspended;

  static UserStatus parse(String raw) => UserStatus.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_USER_STATUS', 'Unknown UserStatus: $raw'),
      );
}

@immutable
final class User {
  final String id;
  final String displayName;
  final List<String> roleIds;
  final UserStatus status;
  final String createdAt;
  final Map<String, Object?> metadata;
  final int version;

  const User._({
    required this.id,
    required this.displayName,
    required this.roleIds,
    required this.status,
    required this.createdAt,
    required this.metadata,
    required this.version,
  });

  factory User.create({
    required String id,
    required String displayName,
    Iterable<String> roleIds = const <String>[],
    UserStatus status = UserStatus.active,
    required String createdAt,
    Map<String, Object?>? metadata,
    int version = 1,
  }) {
    assertIsoDateTime(createdAt, 'user.createdAt');
    final uniqueRoles = List<String>.unmodifiable(<String>{...roleIds});
    return User._(
      id: normalizeId(id, 'user.id'),
      displayName: normalizeName(displayName, 'user.displayName'),
      roleIds: uniqueRoles,
      status: status,
      createdAt: createdAt,
      metadata: freezeMetadata(metadata),
      version: version,
    );
  }

  User assignRole(String roleId) {
    assertDomain(status == UserStatus.active, 'USER_NOT_ACTIVE', 'Only active users can receive roles');
    return User.create(
      id: id,
      displayName: displayName,
      roleIds: <String>[...roleIds, roleId],
      status: status,
      createdAt: createdAt,
      metadata: metadata,
      version: version + 1,
    );
  }

  User suspend() {
    assertDomain(status == UserStatus.active, 'USER_NOT_ACTIVE', 'Only active users can be suspended');
    return User.create(
      id: id,
      displayName: displayName,
      roleIds: roleIds,
      status: UserStatus.suspended,
      createdAt: createdAt,
      metadata: metadata,
      version: version + 1,
    );
  }

  User activate() {
    assertDomain(status == UserStatus.suspended, 'USER_NOT_SUSPENDED', 'Only suspended users can be activated');
    return User.create(
      id: id,
      displayName: displayName,
      roleIds: roleIds,
      status: UserStatus.active,
      createdAt: createdAt,
      metadata: metadata,
      version: version + 1,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'displayName': displayName,
        'roleIds': roleIds,
        'status': status.name,
        'createdAt': createdAt,
        'metadata': metadata,
        'version': version,
      };

  static User fromJson(Map<String, Object?> json) => User._(
        id: json['id'] as String,
        displayName: json['displayName'] as String,
        roleIds: List<String>.unmodifiable((json['roleIds'] as List<Object?>).cast<String>()),
        status: UserStatus.parse(json['status'] as String),
        createdAt: json['createdAt'] as String,
        metadata: freezeMetadata((json['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>()),
        version: json['version'] as int,
      );
}
