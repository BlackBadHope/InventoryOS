import 'dart:math' as math;

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

/// Error codes emitted by [AccessPolicyEvaluator].
abstract final class AccessPolicyErrorCodes {
  static const String wifiSsidDenied = 'WIFI_SSID_DENIED';
  static const String wifiGraceExpired = 'WIFI_GRACE_EXPIRED';
  static const String geofenceViolation = 'GEOFENCE_VIOLATION';
  static const String staleContextSnapshot = 'STALE_CONTEXT_SNAPSHOT';
}

/// Geographic circular perimeter with mandatory GPS accuracy ceiling.
@immutable
final class GeofenceZone {
  final String id;
  final String name;
  final double lat;
  final double lon;
  final double radiusMeters;
  final double maxAccuracyMeters;

  GeofenceZone({
    this.id = 'primary',
    this.name = 'Primary Zone',
    required this.lat,
    required this.lon,
    required this.radiusMeters,
    this.maxAccuracyMeters = 50.0,
  }) {
    assertDomain(id.trim().isNotEmpty, 'INVALID_GEOFENCE', 'Geofence zone id must be non-empty');
    assertDomain(lat.isFinite && lat >= -90.0 && lat <= 90.0, 'INVALID_GEOFENCE', 'Latitude must be in [-90, 90]');
    assertDomain(lon.isFinite && lon >= -180.0 && lon <= 180.0, 'INVALID_GEOFENCE', 'Longitude must be in [-180, 180]');
    assertDomain(radiusMeters.isFinite && radiusMeters > 0.0, 'INVALID_GEOFENCE', 'radiusMeters must be > 0');
    assertDomain(
      maxAccuracyMeters.isFinite && maxAccuracyMeters > 0.0,
      'INVALID_GEOFENCE',
      'maxAccuracyMeters must be > 0',
    );
  }

  /// Exact WGS-84 spherical Haversine distance in meters.
  static double haversineDistanceMeters({
    required double lat1,
    required double lon1,
    required double lat2,
    required double lon2,
  }) {
    const earthRadiusMeters = 6371000.0;
    final dLat = _toRadians(lat2 - lat1);
    final dLon = _toRadians(lon2 - lon1);
    final radLat1 = _toRadians(lat1);
    final radLat2 = _toRadians(lat2);

    final sinDLat = math.sin(dLat / 2.0);
    final sinDLon = math.sin(dLon / 2.0);
    final a = (sinDLat * sinDLat) + math.cos(radLat1) * math.cos(radLat2) * (sinDLon * sinDLon);
    final clampedA = a.clamp(0.0, 1.0);
    final c = 2.0 * math.atan2(math.sqrt(clampedA), math.sqrt(1.0 - clampedA));
    return earthRadiusMeters * c;
  }

  double distanceToMeters({required double lat, required double lon}) => haversineDistanceMeters(
        lat1: this.lat,
        lon1: this.lon,
        lat2: lat,
        lon2: lon,
      );

  static double _toRadians(double deg) => deg * (math.pi / 180.0);

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'lat': lat,
        'lon': lon,
        'radiusMeters': radiusMeters,
        'maxAccuracyMeters': maxAccuracyMeters,
      };
}

/// Observed Wi-Fi & GPS telemetry from a client device at evaluation time.
@immutable
final class DeviceContextSnapshot {
  final String deviceId;
  final String? wifiSsid;
  final double? gpsLat;
  final double? gpsLon;
  final double? gpsAccuracyMeters;
  final DateTime observedAt;

  DeviceContextSnapshot({
    required String deviceId,
    this.wifiSsid,
    this.gpsLat,
    this.gpsLon,
    this.gpsAccuracyMeters,
    required DateTime observedAt,
  })  : deviceId = normalizeId(deviceId, 'snapshot.deviceId'),
        observedAt = observedAt.toUtc();

  Map<String, Object?> toJson() => <String, Object?>{
        'deviceId': deviceId,
        'wifiSsid': wifiSsid,
        'gpsLat': gpsLat,
        'gpsLon': gpsLon,
        'gpsAccuracyMeters': gpsAccuracyMeters,
        'observedAt': observedAt.toIso8601String(),
      };
}

/// Declarative contextual access control policy (Wi-Fi SSID + Grace Period + GPS Geofence + Role Exemptions).
@immutable
final class ContextAccessPolicy {
  final Set<String> allowedSsids;
  final int gracePeriodSeconds;
  final List<GeofenceZone> geofenceZones;
  final Set<String> exemptRoles;
  final int maxSnapshotAgeSeconds;
  final int maxFutureSkewSeconds;

  ContextAccessPolicy({
    Iterable<String> allowedSsids = const <String>[],
    this.gracePeriodSeconds = 120,
    List<GeofenceZone> geofenceZones = const <GeofenceZone>[],
    GeofenceZone? geofenceZone,
    Iterable<String> exemptRoles = const <String>['Owner', 'Admin'],
    this.maxSnapshotAgeSeconds = 300,
    this.maxFutureSkewSeconds = 60,
  })  : allowedSsids = Set<String>.unmodifiable(
          allowedSsids.map((s) => s.trim()).where((s) => s.isNotEmpty),
        ),
        geofenceZones = List<GeofenceZone>.unmodifiable(<GeofenceZone>[
          ...geofenceZones,
          if (geofenceZone != null) geofenceZone,
        ]),
        exemptRoles = Set<String>.unmodifiable(
          exemptRoles.map((r) => r.trim().toLowerCase()).where((r) => r.isNotEmpty),
        ) {
    assertDomain(gracePeriodSeconds >= 0, 'INVALID_POLICY', 'gracePeriodSeconds must be >= 0');
    assertDomain(maxSnapshotAgeSeconds > 0, 'INVALID_POLICY', 'maxSnapshotAgeSeconds must be > 0');
    assertDomain(maxFutureSkewSeconds >= 0, 'INVALID_POLICY', 'maxFutureSkewSeconds must be >= 0');
  }

  bool get enforcesWifi => allowedSsids.isNotEmpty;
  bool get enforcesGeofence => geofenceZones.isNotEmpty;
}

/// Deterministic decision with mandatory audit metadata for every access evaluation.
@immutable
final class AccessPolicyDecision {
  final bool allowed;
  final String? errorCode;
  final String reason;
  final bool exempted;
  final String? exemptRole;
  final bool wifiWithinGrace;
  final String? matchedZoneId;
  final double? distanceMeters;
  final Map<String, Object?> auditMetadata;

  AccessPolicyDecision({
    required this.allowed,
    this.errorCode,
    required this.reason,
    this.exempted = false,
    this.exemptRole,
    this.wifiWithinGrace = false,
    this.matchedZoneId,
    this.distanceMeters,
    required Map<String, Object?> auditMetadata,
  }) : auditMetadata = Map<String, Object?>.unmodifiable(auditMetadata);

  Map<String, Object?> toJson() => <String, Object?>{
        'allowed': allowed,
        'errorCode': errorCode,
        'reason': reason,
        'exempted': exempted,
        'exemptRole': exemptRole,
        'wifiWithinGrace': wifiWithinGrace,
        'matchedZoneId': matchedZoneId,
        'distanceMeters': distanceMeters,
        'auditMetadata': auditMetadata,
      };
}

final class _TrustedWifiRecord {
  final String ssid;
  final DateTime verifiedAt;

  const _TrustedWifiRecord({required this.ssid, required this.verifiedAt});
}

/// Evaluates contextual Wi-Fi SSID (with grace window) and GPS geofence policies
/// with strict role exemption audit trails.
final class AccessPolicyEvaluator {
  final ContextAccessPolicy policy;
  final Clock clock;
  final Map<String, _TrustedWifiRecord> _lastTrustedWifiByDevice = <String, _TrustedWifiRecord>{};

  AccessPolicyEvaluator({
    required this.policy,
    this.clock = const SystemClock(),
  });

  DateTime? lastTrustedWifiAt(String deviceId) => _lastTrustedWifiByDevice[deviceId]?.verifiedAt;

  void clearDeviceWifiCache([String? deviceId]) {
    if (deviceId == null) {
      _lastTrustedWifiByDevice.clear();
    } else {
      _lastTrustedWifiByDevice.remove(deviceId);
    }
  }

  /// Evaluates [snapshot] for an actor identified by [actorId] and their active [actorRoles]
  /// (role names or role IDs). When [engine] is provided, active roles are resolved directly
  /// from [engine.state] to prevent caller-spoofed role lists.
  AccessPolicyDecision evaluate({
    required DeviceContextSnapshot snapshot,
    String? actorId,
    Iterable<String> actorRoles = const <String>[],
    InventoryEngine? engine,
  }) {
    final now = clock.nowUtc();
    final resolvedRoles = _resolveVerifiedRoles(
      actorId: actorId,
      fallbackRoles: actorRoles,
      engine: engine,
    );

    final baseAudit = <String, Object?>{
      'actorId': actorId,
      'deviceId': snapshot.deviceId,
      'observedAt': snapshot.observedAt.toIso8601String(),
      'evaluatedAt': now.toIso8601String(),
      'wifiSsid': snapshot.wifiSsid,
      'gpsLat': snapshot.gpsLat,
      'gpsLon': snapshot.gpsLon,
      'gpsAccuracyMeters': snapshot.gpsAccuracyMeters,
      'resolvedRoles': resolvedRoles,
    };

    // Check role exemption first (only for verified active roles) with mandatory audit metadata.
    for (final role in resolvedRoles) {
      if (policy.exemptRoles.contains(role.toLowerCase())) {
        return AccessPolicyDecision(
          allowed: true,
          reason: 'Access granted via exempt role "$role" (audit recorded)',
          exempted: true,
          exemptRole: role,
          auditMetadata: <String, Object?>{
            ...baseAudit,
            'exempted': true,
            'exemptRole': role,
            'policyWifiEnforced': policy.enforcesWifi,
            'policyGeofenceEnforced': policy.enforcesGeofence,
          },
        );
      }
    }

    // Snapshot freshness check (prevents replay of old cached location/Wi-Fi telemetry).
    final ageSeconds = now.difference(snapshot.observedAt).inSeconds;
    if (ageSeconds > policy.maxSnapshotAgeSeconds || ageSeconds < -policy.maxFutureSkewSeconds) {
      return AccessPolicyDecision(
        allowed: false,
        errorCode: AccessPolicyErrorCodes.staleContextSnapshot,
        reason: 'Device context snapshot timestamp is outside allowed freshness window (${ageSeconds}s)',
        auditMetadata: <String, Object?>{
          ...baseAudit,
          'exempted': false,
          'ageSeconds': ageSeconds,
          'deniedCode': AccessPolicyErrorCodes.staleContextSnapshot,
        },
      );
    }

    // 1. Wi-Fi SSID Access Control + Grace Period
    var wifiWithinGrace = false;
    if (policy.enforcesWifi) {
      final ssid = snapshot.wifiSsid?.trim();
      if (ssid != null && ssid.isNotEmpty) {
        if (policy.allowedSsids.contains(ssid)) {
          final existing = _lastTrustedWifiByDevice[snapshot.deviceId];
          if (existing == null || !snapshot.observedAt.isBefore(existing.verifiedAt)) {
            _lastTrustedWifiByDevice[snapshot.deviceId] = _TrustedWifiRecord(
              ssid: ssid,
              verifiedAt: snapshot.observedAt,
            );
          }
        } else {
          // Actively connected to an untrusted Wi-Fi network -> clear cached trust and hard deny immediately.
          _lastTrustedWifiByDevice.remove(snapshot.deviceId);
          return AccessPolicyDecision(
            allowed: false,
            errorCode: AccessPolicyErrorCodes.wifiSsidDenied,
            reason: 'Connected Wi-Fi SSID "$ssid" is not in allowed enterprise SSIDs',
            auditMetadata: <String, Object?>{
              ...baseAudit,
              'exempted': false,
              'deniedCode': AccessPolicyErrorCodes.wifiSsidDenied,
            },
          );
        }
      } else {
        // Wi-Fi dropped / absent: evaluate grace window against last verified trusted SSID.
        final cached = _lastTrustedWifiByDevice[snapshot.deviceId];
        if (cached == null) {
          return AccessPolicyDecision(
            allowed: false,
            errorCode: AccessPolicyErrorCodes.wifiSsidDenied,
            reason: 'No trusted Wi-Fi SSID detected for device "${snapshot.deviceId}"',
            auditMetadata: <String, Object?>{
              ...baseAudit,
              'exempted': false,
              'deniedCode': AccessPolicyErrorCodes.wifiSsidDenied,
            },
          );
        }
        final elapsedSeconds = now.difference(cached.verifiedAt).inSeconds;
        if (elapsedSeconds < 0 || elapsedSeconds > policy.gracePeriodSeconds) {
          return AccessPolicyDecision(
            allowed: false,
            errorCode: AccessPolicyErrorCodes.wifiGraceExpired,
            reason: 'Wi-Fi grace period expired (${elapsedSeconds}s > ${policy.gracePeriodSeconds}s) '
                'since last trusted SSID "${cached.ssid}"',
            auditMetadata: <String, Object?>{
              ...baseAudit,
              'exempted': false,
              'lastTrustedSsid': cached.ssid,
              'lastTrustedAt': cached.verifiedAt.toIso8601String(),
              'elapsedSeconds': elapsedSeconds,
              'gracePeriodSeconds': policy.gracePeriodSeconds,
              'deniedCode': AccessPolicyErrorCodes.wifiGraceExpired,
            },
          );
        }
        wifiWithinGrace = true;
      }
    }

    // 2. GPS Geofencing (Haversine distance + accuracy gate)
    String? matchedZoneId;
    double? bestDistanceMeters;
    if (policy.enforcesGeofence) {
      final lat = snapshot.gpsLat;
      final lon = snapshot.gpsLon;
      final acc = snapshot.gpsAccuracyMeters;

      if (lat == null ||
          lon == null ||
          !lat.isFinite ||
          !lon.isFinite ||
          lat < -90.0 ||
          lat > 90.0 ||
          lon < -180.0 ||
          lon > 180.0) {
        return AccessPolicyDecision(
          allowed: false,
          errorCode: AccessPolicyErrorCodes.geofenceViolation,
          reason: 'Valid GPS coordinates are required by geofence policy',
          wifiWithinGrace: wifiWithinGrace,
          auditMetadata: <String, Object?>{
            ...baseAudit,
            'exempted': false,
            'deniedCode': AccessPolicyErrorCodes.geofenceViolation,
            'geofenceFailure': 'missing_or_invalid_coordinates',
          },
        );
      }

      if (acc == null || !acc.isFinite || acc <= 0.0) {
        return AccessPolicyDecision(
          allowed: false,
          errorCode: AccessPolicyErrorCodes.geofenceViolation,
          reason: 'Valid positive GPS accuracy is required by geofence policy',
          wifiWithinGrace: wifiWithinGrace,
          auditMetadata: <String, Object?>{
            ...baseAudit,
            'exempted': false,
            'deniedCode': AccessPolicyErrorCodes.geofenceViolation,
            'geofenceFailure': 'missing_or_invalid_accuracy',
          },
        );
      }

      var accuracyAcceptedByAnyZone = false;
      for (final zone in policy.geofenceZones) {
        final dist = zone.distanceToMeters(lat: lat, lon: lon);
        if (bestDistanceMeters == null || dist < bestDistanceMeters) {
          bestDistanceMeters = dist;
        }
        if (acc <= zone.maxAccuracyMeters) {
          accuracyAcceptedByAnyZone = true;
          if (dist <= zone.radiusMeters) {
            matchedZoneId = zone.id;
            bestDistanceMeters = dist;
            break;
          }
        }
      }

      if (matchedZoneId == null) {
        final failureKind = accuracyAcceptedByAnyZone ? 'out_of_perimeter' : 'poor_gps_accuracy';
        return AccessPolicyDecision(
          allowed: false,
          errorCode: AccessPolicyErrorCodes.geofenceViolation,
          reason: accuracyAcceptedByAnyZone
              ? 'Device is outside all allowed geofence zones (nearest distance: '
                  '${bestDistanceMeters?.toStringAsFixed(1)}m)'
              : 'GPS accuracy (${acc.toStringAsFixed(1)}m) exceeds zone accuracy ceiling',
          wifiWithinGrace: wifiWithinGrace,
          distanceMeters: bestDistanceMeters,
          auditMetadata: <String, Object?>{
            ...baseAudit,
            'exempted': false,
            'deniedCode': AccessPolicyErrorCodes.geofenceViolation,
            'geofenceFailure': failureKind,
            'nearestDistanceMeters': bestDistanceMeters,
          },
        );
      }
    }

    return AccessPolicyDecision(
      allowed: true,
      reason: wifiWithinGrace
          ? 'Access granted within Wi-Fi grace window and geofence policy'
          : 'Access granted by contextual Wi-Fi/geofence policy',
      wifiWithinGrace: wifiWithinGrace,
      matchedZoneId: matchedZoneId,
      distanceMeters: bestDistanceMeters,
      auditMetadata: <String, Object?>{
        ...baseAudit,
        'exempted': false,
        'wifiWithinGrace': wifiWithinGrace,
        'matchedZoneId': matchedZoneId,
        'distanceMeters': bestDistanceMeters,
      },
    );
  }

  /// Evaluates [snapshot] and throws a [DomainError] with the exact denial code if rejected.
  AccessPolicyDecision enforce({
    required DeviceContextSnapshot snapshot,
    String? actorId,
    Iterable<String> actorRoles = const <String>[],
    InventoryEngine? engine,
  }) {
    final decision = evaluate(
      snapshot: snapshot,
      actorId: actorId,
      actorRoles: actorRoles,
      engine: engine,
    );
    if (!decision.allowed) {
      throw DomainError(decision.errorCode ?? 'ACCESS_DENIED', decision.reason);
    }
    return decision;
  }

  List<String> _resolveVerifiedRoles({
    required String? actorId,
    required Iterable<String> fallbackRoles,
    required InventoryEngine? engine,
  }) {
    if (engine != null) {
      final cleanActor = actorId?.trim();
      if (cleanActor == null || cleanActor.isEmpty) return const <String>[];
      final user = engine.state.users[cleanActor];
      if (user == null || user.status != UserStatus.active) return const <String>[];
      final names = <String>[];
      for (final roleId in user.roleIds) {
        final role = engine.state.roles[roleId];
        if (role != null) {
          names.add(role.name);
          names.add(role.id);
        }
      }
      return List<String>.unmodifiable(names);
    }
    return List<String>.unmodifiable(fallbackRoles.map((r) => r.trim()).where((r) => r.isNotEmpty));
  }
}
