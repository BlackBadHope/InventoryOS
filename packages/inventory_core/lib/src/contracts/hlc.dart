import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../domain/errors.dart';

/// Hybrid Logical Clock (HLC) providing causal ordering across offline devices.
@immutable
final class Hlc implements Comparable<Hlc> {
  static const int maxLogical = 0xFFFF;
  static const int maxDriftMs = 60 * 1000;

  final int physicalMs;
  final int logical;
  final String nodeId;

  const Hlc._({
    required this.physicalMs,
    required this.logical,
    required this.nodeId,
  });

  factory Hlc({
    required int physicalMs,
    required int logical,
    required String nodeId,
  }) {
    final trimmedNode = nodeId.trim();
    assertDomain(physicalMs >= 0, 'INVALID_HLC', 'HLC physicalMs must be >= 0');
    assertDomain(
      logical >= 0 && logical <= maxLogical,
      'INVALID_HLC',
      'HLC logical counter out of range',
    );
    assertDomain(trimmedNode.isNotEmpty, 'INVALID_HLC', 'HLC nodeId must be non-empty');
    return Hlc._(physicalMs: physicalMs, logical: logical, nodeId: trimmedNode);
  }

  factory Hlc.initial(String nodeId, [int physicalMs = 0]) =>
      Hlc(physicalMs: physicalMs, logical: 0, nodeId: nodeId);

  Hlc tick(int nowMs) {
    assertDomain(nowMs >= 0, 'INVALID_HLC', 'Wall clock ms must be >= 0');
    if (nowMs > physicalMs) {
      return Hlc(physicalMs: nowMs, logical: 0, nodeId: nodeId);
    }
    assertDomain(logical < maxLogical, 'HLC_OVERFLOW', 'HLC logical counter overflow');
    return Hlc(physicalMs: physicalMs, logical: logical + 1, nodeId: nodeId);
  }

  Hlc receive(Hlc remote, int nowMs, {int? driftGuardMs = maxDriftMs}) {
    assertDomain(nowMs >= 0, 'INVALID_HLC', 'Wall clock ms must be >= 0');
    if (driftGuardMs != null && remote.physicalMs - nowMs > driftGuardMs) {
      throw DomainError(
        'HLC_DRIFT_EXCEEDED',
        'Remote HLC physical time exceeds allowed drift ($driftGuardMs ms)',
      );
    }
    final nextPhysical = math.max(math.max(physicalMs, remote.physicalMs), nowMs);
    final int nextLogical;
    if (nextPhysical == physicalMs && nextPhysical == remote.physicalMs) {
      nextLogical = math.max(logical, remote.logical) + 1;
    } else if (nextPhysical == physicalMs) {
      nextLogical = logical + 1;
    } else if (nextPhysical == remote.physicalMs) {
      nextLogical = remote.logical + 1;
    } else {
      nextLogical = 0;
    }
    assertDomain(nextLogical <= maxLogical, 'HLC_OVERFLOW', 'HLC logical counter overflow');
    return Hlc(physicalMs: nextPhysical, logical: nextLogical, nodeId: nodeId);
  }

  String toCanonicalString() =>
      '${physicalMs.toString().padLeft(15, '0')}:${logical.toString().padLeft(5, '0')}:$nodeId';

  static Hlc parse(String raw) {
    final parts = raw.split(':');
    assertDomain(parts.length >= 3, 'INVALID_HLC', 'Invalid canonical HLC string: $raw');
    final phys = int.tryParse(parts[0]);
    final log = int.tryParse(parts[1]);
    final node = parts.sublist(2).join(':');
    assertDomain(phys != null && log != null, 'INVALID_HLC', 'Invalid numeric HLC fields: $raw');
    return Hlc(physicalMs: phys!, logical: log!, nodeId: node);
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'physicalMs': physicalMs,
        'logical': logical,
        'nodeId': nodeId,
      };

  static Hlc fromJson(Map<String, Object?> json) {
    final phys = json['physicalMs'];
    final log = json['logical'];
    final node = json['nodeId'];
    assertDomain(phys is int && log is int && node is String, 'INVALID_HLC', 'Malformed HLC JSON');
    return Hlc(physicalMs: phys as int, logical: log as int, nodeId: node as String);
  }

  @override
  int compareTo(Hlc other) {
    final p = physicalMs.compareTo(other.physicalMs);
    if (p != 0) return p;
    final l = logical.compareTo(other.logical);
    if (l != 0) return l;
    return nodeId.compareTo(other.nodeId);
  }

  bool operator >(Hlc other) => compareTo(other) > 0;
  bool operator >=(Hlc other) => compareTo(other) >= 0;
  bool operator <(Hlc other) => compareTo(other) < 0;
  bool operator <=(Hlc other) => compareTo(other) <= 0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Hlc &&
          physicalMs == other.physicalMs &&
          logical == other.logical &&
          nodeId == other.nodeId;

  @override
  int get hashCode => Object.hash(physicalMs, logical, nodeId);

  @override
  String toString() => toCanonicalString();
}
