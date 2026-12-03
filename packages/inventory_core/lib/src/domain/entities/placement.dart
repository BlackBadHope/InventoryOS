import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

@immutable
final class Placement {
  final String id;
  final String itemId;
  final String nodeId;
  final double quantity;
  final String startedAt;
  final String? endedAt;
  final int version;

  const Placement._({
    required this.id,
    required this.itemId,
    required this.nodeId,
    required this.quantity,
    required this.startedAt,
    required this.endedAt,
    required this.version,
  });

  factory Placement.create({
    required String id,
    required String itemId,
    required String nodeId,
    required double quantity,
    required String startedAt,
    String? endedAt,
    int version = 1,
  }) {
    assertPositiveQuantity(quantity);
    assertIsoDateTime(startedAt, 'placement.startedAt');
    if (endedAt != null) {
      assertIsoDateTime(endedAt, 'placement.endedAt');
      assertDomain(
        !DateTime.parse(endedAt).isBefore(DateTime.parse(startedAt)),
        'INVALID_PLACEMENT_TIME',
        'Placement end time cannot be before start time',
      );
    }
    return Placement._(
      id: normalizeId(id, 'placement.id'),
      itemId: normalizeId(itemId, 'placement.itemId'),
      nodeId: normalizeId(nodeId, 'placement.nodeId'),
      quantity: quantity,
      startedAt: startedAt,
      endedAt: endedAt,
      version: version,
    );
  }

  bool get isActive => endedAt == null;

  Placement close(String endedAt) {
    assertDomain(isActive, 'PLACEMENT_ALREADY_CLOSED', 'Placement is already closed');
    return Placement.create(
      id: id,
      itemId: itemId,
      nodeId: nodeId,
      quantity: quantity,
      startedAt: startedAt,
      endedAt: endedAt,
      version: version + 1,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'itemId': itemId,
        'nodeId': nodeId,
        'quantity': quantity,
        'startedAt': startedAt,
        'endedAt': endedAt,
        'version': version,
      };

  static Placement fromJson(Map<String, Object?> json) => Placement._(
        id: json['id'] as String,
        itemId: json['itemId'] as String,
        nodeId: json['nodeId'] as String,
        quantity: (json['quantity'] as num).toDouble(),
        startedAt: json['startedAt'] as String,
        endedAt: json['endedAt'] as String?,
        version: json['version'] as int,
      );
}
