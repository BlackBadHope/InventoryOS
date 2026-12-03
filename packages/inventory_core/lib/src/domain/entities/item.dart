import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

enum ItemStatus {
  active,
  consumed,
  lost;

  static ItemStatus parse(String raw) => ItemStatus.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_ITEM_STATUS', 'Unknown ItemStatus: $raw'),
      );
}

@immutable
final class Item {
  final String id;
  final String typeId;
  final double quantity;
  final ItemStatus status;
  final String? label;
  final Map<String, Object?> metadata;
  final int version;
  final bool deleted;
  final String? deletedAt;

  const Item._({
    required this.id,
    required this.typeId,
    required this.quantity,
    required this.status,
    required this.label,
    required this.metadata,
    required this.version,
    required this.deleted,
    required this.deletedAt,
  });

  factory Item.create({
    required String id,
    required String typeId,
    required double quantity,
    ItemStatus status = ItemStatus.active,
    String? label,
    Map<String, Object?>? metadata,
    int version = 1,
    bool deleted = false,
    String? deletedAt,
  }) {
    if (status == ItemStatus.active && !deleted) {
      assertPositiveQuantity(quantity);
    } else {
      assertNonNegativeQuantity(quantity);
    }
    return Item._(
      id: normalizeId(id, 'item.id'),
      typeId: normalizeId(typeId, 'item.typeId'),
      quantity: quantity,
      status: status,
      label: label == null ? null : normalizeName(label, 'item.label'),
      metadata: freezeMetadata(metadata),
      version: version,
      deleted: deleted,
      deletedAt: deletedAt,
    );
  }

  Item withQuantity(double nextQuantity, {ItemStatus? status, int? version}) => Item.create(
        id: id,
        typeId: typeId,
        quantity: nextQuantity,
        status: status ?? this.status,
        label: label,
        metadata: metadata,
        version: version ?? this.version + 1,
        deleted: deleted,
        deletedAt: deletedAt,
      );

  Item withDeleted({required bool deleted, String? deletedAt, int? version}) => Item._(
        id: id,
        typeId: typeId,
        quantity: quantity,
        status: status,
        label: label,
        metadata: metadata,
        version: version ?? this.version + 1,
        deleted: deleted,
        deletedAt: deleted ? deletedAt : null,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'typeId': typeId,
        'quantity': quantity,
        'status': status.name,
        'label': label,
        'metadata': metadata,
        'version': version,
        'deleted': deleted,
        'deletedAt': deletedAt,
      };

  static Item fromJson(Map<String, Object?> json) => Item._(
        id: json['id'] as String,
        typeId: json['typeId'] as String,
        quantity: (json['quantity'] as num).toDouble(),
        status: ItemStatus.parse(json['status'] as String),
        label: json['label'] as String?,
        metadata: freezeMetadata((json['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>()),
        version: json['version'] as int,
        deleted: json['deleted'] as bool? ?? false,
        deletedAt: json['deletedAt'] as String?,
      );
}
