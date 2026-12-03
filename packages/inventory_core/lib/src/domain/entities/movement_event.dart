import 'package:meta/meta.dart';

/// Projected movement history entry derived directly from authoritative EventEnvelopes.
@immutable
final class MovementEvent {
  final String id;
  final String type;
  final String itemId;
  final String? placementId;
  final String? fromNodeId;
  final String? toNodeId;
  final double quantity;
  final String occurredAt;
  final String? actorId;
  final String? reason;
  final Map<String, Object?> metadata;

  MovementEvent({
    required this.id,
    required this.type,
    required this.itemId,
    this.placementId,
    this.fromNodeId,
    this.toNodeId,
    required this.quantity,
    required this.occurredAt,
    this.actorId,
    this.reason,
    Map<String, Object?> metadata = const <String, Object?>{},
  }) : metadata = Map<String, Object?>.unmodifiable(metadata);

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'type': type,
        'itemId': itemId,
        'placementId': placementId,
        'fromNodeId': fromNodeId,
        'toNodeId': toNodeId,
        'quantity': quantity,
        'occurredAt': occurredAt,
        'actorId': actorId,
        'reason': reason,
        'metadata': metadata,
      };

  factory MovementEvent.fromJson(Map<String, Object?> json) => MovementEvent(
        id: json['id'] as String,
        type: json['type'] as String,
        itemId: json['itemId'] as String,
        placementId: json['placementId'] as String?,
        fromNodeId: json['fromNodeId'] as String?,
        toNodeId: json['toNodeId'] as String?,
        quantity: (json['quantity'] as num).toDouble(),
        occurredAt: json['occurredAt'] as String,
        actorId: json['actorId'] as String?,
        reason: json['reason'] as String?,
        metadata: (json['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>() ??
            const <String, Object?>{},
      );
}
