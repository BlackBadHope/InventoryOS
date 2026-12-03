import 'package:meta/meta.dart';

import '../primitives.dart';

@immutable
final class Tag {
  final String id;
  final String name;
  final String? colorHex;
  final String createdAt;

  const Tag._({
    required this.id,
    required this.name,
    required this.colorHex,
    required this.createdAt,
  });

  factory Tag.create({
    required String id,
    required String name,
    String? colorHex,
    required String createdAt,
  }) {
    assertIsoDateTime(createdAt, 'tag.createdAt');
    return Tag._(
      id: normalizeId(id, 'tag.id'),
      name: normalizeName(name, 'tag.name'),
      colorHex: colorHex,
      createdAt: createdAt,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'colorHex': colorHex,
        'createdAt': createdAt,
      };

  static Tag fromJson(Map<String, Object?> json) => Tag._(
        id: json['id'] as String,
        name: json['name'] as String,
        colorHex: json['colorHex'] as String?,
        createdAt: json['createdAt'] as String,
      );
}

@immutable
final class SavedView {
  final String id;
  final String name;
  final Map<String, Object?> query;
  final String createdBy;
  final String createdAt;

  const SavedView._({
    required this.id,
    required this.name,
    required this.query,
    required this.createdBy,
    required this.createdAt,
  });

  factory SavedView.create({
    required String id,
    required String name,
    required Map<String, Object?> query,
    required String createdBy,
    required String createdAt,
  }) {
    assertIsoDateTime(createdAt, 'savedView.createdAt');
    return SavedView._(
      id: normalizeId(id, 'savedView.id'),
      name: normalizeName(name, 'savedView.name'),
      query: freezeMetadata(query),
      createdBy: normalizeId(createdBy, 'savedView.createdBy'),
      createdAt: createdAt,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'query': query,
        'createdBy': createdBy,
        'createdAt': createdAt,
      };

  static SavedView fromJson(Map<String, Object?> json) => SavedView._(
        id: json['id'] as String,
        name: json['name'] as String,
        query: freezeMetadata((json['query'] as Map<Object?, Object?>?)?.cast<String, Object?>()),
        createdBy: json['createdBy'] as String,
        createdAt: json['createdAt'] as String,
      );
}

/// Bucket / Trash entry supporting recoverable soft-delete with reason and audit trail.
@immutable
final class TrashEntry {
  final String id;
  final String entityType;
  final String entityId;
  final String deletedBy;
  final String deletedAt;
  final String reason;
  final bool restored;
  final String? restoredAt;
  final String? restoredBy;
  final String? restoreReason;

  const TrashEntry({
    required this.id,
    required this.entityType,
    required this.entityId,
    required this.deletedBy,
    required this.deletedAt,
    required this.reason,
    this.restored = false,
    this.restoredAt,
    this.restoredBy,
    this.restoreReason,
  });

  TrashEntry markRestored({
    required String restoredAt,
    required String restoredBy,
    required String reason,
  }) =>
      TrashEntry(
        id: id,
        entityType: entityType,
        entityId: entityId,
        deletedBy: deletedBy,
        deletedAt: deletedAt,
        reason: this.reason,
        restored: true,
        restoredAt: restoredAt,
        restoredBy: restoredBy,
        restoreReason: reason,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'entityType': entityType,
        'entityId': entityId,
        'deletedBy': deletedBy,
        'deletedAt': deletedAt,
        'reason': reason,
        'restored': restored,
        'restoredAt': restoredAt,
        'restoredBy': restoredBy,
        'restoreReason': restoreReason,
      };
}

enum DeviceKind {
  mobilePos('mobile_pos'),
  scanner('scanner'),
  sensor('sensor'),
  gateway('gateway'),
  desktop('desktop');

  final String wireName;
  const DeviceKind(this.wireName);

  static DeviceKind parse(String raw) => DeviceKind.values.firstWhere(
        (v) => v.wireName == raw || v.name == raw,
        orElse: () => throw ArgumentError('Unknown DeviceKind: $raw'),
      );
}

enum DeviceStatus {
  active,
  revoked;

  static DeviceStatus parse(String raw) => DeviceStatus.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw ArgumentError('Unknown DeviceStatus: $raw'),
      );
}

/// Capability-bearing DeviceIdentity actor (closes Supervisor High-Risk Gap #5).
@immutable
final class DeviceIdentity {
  final String deviceId;
  final String name;
  final DeviceKind kind;
  final DeviceStatus status;
  final List<String> capabilities;
  final String publicKey;
  final String? boundUserId;
  final String? nodeId;
  final String registeredAt;
  final String? lastSeenAt;
  final Map<String, Object?> lastTelemetry;
  final int version;

  const DeviceIdentity._({
    required this.deviceId,
    required this.name,
    required this.kind,
    required this.status,
    required this.capabilities,
    required this.publicKey,
    required this.boundUserId,
    required this.nodeId,
    required this.registeredAt,
    required this.lastSeenAt,
    required this.lastTelemetry,
    required this.version,
  });

  factory DeviceIdentity.create({
    required String deviceId,
    required String name,
    required DeviceKind kind,
    DeviceStatus status = DeviceStatus.active,
    Iterable<String> capabilities = const <String>[],
    required String publicKey,
    String? boundUserId,
    String? nodeId,
    required String registeredAt,
    String? lastSeenAt,
    Map<String, Object?>? lastTelemetry,
    int version = 1,
  }) {
    assertIsoDateTime(registeredAt, 'device.registeredAt');
    return DeviceIdentity._(
      deviceId: normalizeId(deviceId, 'device.deviceId'),
      name: normalizeName(name, 'device.name'),
      kind: kind,
      status: status,
      capabilities: freezeLabels(capabilities),
      publicKey: normalizeName(publicKey, 'device.publicKey'),
      boundUserId: boundUserId,
      nodeId: nodeId,
      registeredAt: registeredAt,
      lastSeenAt: lastSeenAt,
      lastTelemetry: freezeMetadata(lastTelemetry),
      version: version,
    );
  }

  DeviceIdentity withTelemetry(String seenAt, Map<String, Object?> telemetry) => DeviceIdentity._(
        deviceId: deviceId,
        name: name,
        kind: kind,
        status: status,
        capabilities: capabilities,
        publicKey: publicKey,
        boundUserId: boundUserId,
        nodeId: nodeId,
        registeredAt: registeredAt,
        lastSeenAt: seenAt,
        lastTelemetry: freezeMetadata(telemetry),
        version: version + 1,
      );

  DeviceIdentity revoke() => DeviceIdentity._(
        deviceId: deviceId,
        name: name,
        kind: kind,
        status: DeviceStatus.revoked,
        capabilities: capabilities,
        publicKey: publicKey,
        boundUserId: boundUserId,
        nodeId: nodeId,
        registeredAt: registeredAt,
        lastSeenAt: lastSeenAt,
        lastTelemetry: lastTelemetry,
        version: version + 1,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'deviceId': deviceId,
        'name': name,
        'kind': kind.wireName,
        'status': status.name,
        'capabilities': capabilities,
        'publicKey': publicKey,
        'boundUserId': boundUserId,
        'nodeId': nodeId,
        'registeredAt': registeredAt,
        'lastSeenAt': lastSeenAt,
        'lastTelemetry': lastTelemetry,
        'version': version,
      };

  static DeviceIdentity fromJson(Map<String, Object?> json) => DeviceIdentity._(
        deviceId: json['deviceId'] as String,
        name: json['name'] as String,
        kind: DeviceKind.parse(json['kind'] as String),
        status: DeviceStatus.parse(json['status'] as String),
        capabilities: List<String>.unmodifiable((json['capabilities'] as List<Object?>? ?? const <Object?>[]).cast<String>()),
        publicKey: json['publicKey'] as String,
        boundUserId: json['boundUserId'] as String?,
        nodeId: json['nodeId'] as String?,
        registeredAt: json['registeredAt'] as String,
        lastSeenAt: json['lastSeenAt'] as String?,
        lastTelemetry: freezeMetadata((json['lastTelemetry'] as Map<Object?, Object?>?)?.cast<String, Object?>()),
        version: json['version'] as int,
      );
}
