import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

enum ReservationStatus {
  active,
  released,
  fulfilled;

  static ReservationStatus parse(String raw) => ReservationStatus.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_RESERVATION_STATUS', 'Unknown ReservationStatus: $raw'),
      );
}

@immutable
final class Reservation {
  final String id;
  final String itemId;
  final String nodeId;
  final double quantity;
  final ReservationStatus status;
  final String reason;
  final String createdAt;
  final String? actorId;
  final String? releasedAt;
  final String? releasedBy;
  final String? releaseReason;
  final String? fulfilledAt;
  final String? fulfilledBy;
  final String? fulfillmentReason;
  final int version;

  const Reservation._({
    required this.id,
    required this.itemId,
    required this.nodeId,
    required this.quantity,
    required this.status,
    required this.reason,
    required this.createdAt,
    required this.actorId,
    required this.releasedAt,
    required this.releasedBy,
    required this.releaseReason,
    required this.fulfilledAt,
    required this.fulfilledBy,
    required this.fulfillmentReason,
    required this.version,
  });

  factory Reservation.create({
    required String id,
    required String itemId,
    required String nodeId,
    required double quantity,
    ReservationStatus status = ReservationStatus.active,
    required String reason,
    required String createdAt,
    String? actorId,
    String? releasedAt,
    String? releasedBy,
    String? releaseReason,
    String? fulfilledAt,
    String? fulfilledBy,
    String? fulfillmentReason,
    int version = 1,
  }) {
    assertPositiveQuantity(quantity);
    assertIsoDateTime(createdAt, 'reservation.createdAt');
    if (releasedAt != null) assertIsoDateTime(releasedAt, 'reservation.releasedAt');
    if (fulfilledAt != null) assertIsoDateTime(fulfilledAt, 'reservation.fulfilledAt');
    assertDomain(
      status != ReservationStatus.released || (releasedAt != null && releaseReason != null),
      'INVALID_RESERVATION_STATUS',
      'Released reservations require releasedAt and releaseReason',
    );
    assertDomain(
      status != ReservationStatus.fulfilled || (fulfilledAt != null && fulfillmentReason != null),
      'INVALID_RESERVATION_STATUS',
      'Fulfilled reservations require fulfilledAt and fulfillmentReason',
    );
    return Reservation._(
      id: normalizeId(id, 'reservation.id'),
      itemId: normalizeId(itemId, 'reservation.itemId'),
      nodeId: normalizeId(nodeId, 'reservation.nodeId'),
      quantity: quantity,
      status: status,
      reason: normalizeName(reason, 'reservation.reason'),
      createdAt: createdAt,
      actorId: actorId,
      releasedAt: releasedAt,
      releasedBy: releasedBy,
      releaseReason: releaseReason == null ? null : normalizeName(releaseReason, 'reservation.releaseReason'),
      fulfilledAt: fulfilledAt,
      fulfilledBy: fulfilledBy,
      fulfillmentReason:
          fulfillmentReason == null ? null : normalizeName(fulfillmentReason, 'reservation.fulfillmentReason'),
      version: version,
    );
  }

  Reservation release(String at, String reason, String? actorId) {
    assertDomain(status == ReservationStatus.active, 'RESERVATION_NOT_ACTIVE', 'Only active reservations can be released');
    return Reservation.create(
      id: id,
      itemId: itemId,
      nodeId: nodeId,
      quantity: quantity,
      status: ReservationStatus.released,
      reason: this.reason,
      createdAt: createdAt,
      actorId: this.actorId,
      releasedAt: at,
      releasedBy: actorId,
      releaseReason: reason,
      version: version + 1,
    );
  }

  Reservation fulfill(String at, String reason, String? actorId) {
    assertDomain(status == ReservationStatus.active, 'RESERVATION_NOT_ACTIVE', 'Only active reservations can be fulfilled');
    return Reservation.create(
      id: id,
      itemId: itemId,
      nodeId: nodeId,
      quantity: quantity,
      status: ReservationStatus.fulfilled,
      reason: this.reason,
      createdAt: createdAt,
      actorId: this.actorId,
      fulfilledAt: at,
      fulfilledBy: actorId,
      fulfillmentReason: reason,
      version: version + 1,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'itemId': itemId,
        'nodeId': nodeId,
        'quantity': quantity,
        'status': status.name,
        'reason': reason,
        'createdAt': createdAt,
        'actorId': actorId,
        'releasedAt': releasedAt,
        'releasedBy': releasedBy,
        'releaseReason': releaseReason,
        'fulfilledAt': fulfilledAt,
        'fulfilledBy': fulfilledBy,
        'fulfillmentReason': fulfillmentReason,
        'version': version,
      };

  static Reservation fromJson(Map<String, Object?> json) => Reservation._(
        id: json['id'] as String,
        itemId: json['itemId'] as String,
        nodeId: json['nodeId'] as String,
        quantity: (json['quantity'] as num).toDouble(),
        status: ReservationStatus.parse(json['status'] as String),
        reason: json['reason'] as String,
        createdAt: json['createdAt'] as String,
        actorId: json['actorId'] as String?,
        releasedAt: json['releasedAt'] as String?,
        releasedBy: json['releasedBy'] as String?,
        releaseReason: json['releaseReason'] as String?,
        fulfilledAt: json['fulfilledAt'] as String?,
        fulfilledBy: json['fulfilledBy'] as String?,
        fulfillmentReason: json['fulfillmentReason'] as String?,
        version: json['version'] as int,
      );
}
