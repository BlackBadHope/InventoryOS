import 'package:meta/meta.dart';

import '../contracts/event_envelope.dart';

@immutable
final class ActorAuditEntry {
  final String eventId;
  final int revision;
  final String eventType;
  final String aggregateType;
  final String aggregateId;
  final String actorId;
  final String deviceId;
  final String occurredAt;
  final Map<String, Object?> payload;

  ActorAuditEntry({
    required this.eventId,
    required this.revision,
    required this.eventType,
    required this.aggregateType,
    required this.aggregateId,
    required this.actorId,
    required this.deviceId,
    required this.occurredAt,
    required Map<String, Object?> payload,
  }) : payload = Map<String, Object?>.unmodifiable(payload);

  Map<String, Object?> toJson() => <String, Object?>{
        'eventId': eventId,
        'revision': revision,
        'eventType': eventType,
        'aggregateType': aggregateType,
        'aggregateId': aggregateId,
        'actorId': actorId,
        'deviceId': deviceId,
        'occurredAt': occurredAt,
        'payload': payload,
      };
}

abstract final class ActorAuditService {
  static List<ActorAuditEntry> buildForActor(
    Iterable<EventEnvelope> eventLog,
    String actorId,
  ) {
    final entries = <ActorAuditEntry>[];
    for (final env in eventLog) {
      if (env.actorId != actorId) continue;
      entries.add(ActorAuditEntry(
        eventId: env.eventId,
        revision: env.revision,
        eventType: env.eventType.wireName,
        aggregateType: env.aggregateType.wireName,
        aggregateId: env.aggregateId,
        actorId: actorId,
        deviceId: env.originDeviceId,
        occurredAt: env.occurredAt,
        payload: env.payload,
      ));
    }
    return List<ActorAuditEntry>.unmodifiable(entries);
  }
}
