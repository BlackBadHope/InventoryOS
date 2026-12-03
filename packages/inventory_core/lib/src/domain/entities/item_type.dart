import 'package:meta/meta.dart';

import '../errors.dart';
import '../primitives.dart';

enum TrackingMode {
  instance,
  batch,
  bulk;

  static TrackingMode parse(String raw) => TrackingMode.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => throw DomainError('INVALID_TRACKING_MODE', 'Unknown TrackingMode: $raw'),
      );
}

@immutable
final class ItemType {
  final String id;
  final String sku;
  final String name;
  final TrackingMode trackingMode;
  final String unit;
  final int? defaultPriceMinor;
  final String? currency;
  final List<String> labels;
  final Map<String, Object?> metadata;
  final int version;

  const ItemType._({
    required this.id,
    required this.sku,
    required this.name,
    required this.trackingMode,
    required this.unit,
    required this.defaultPriceMinor,
    required this.currency,
    required this.labels,
    required this.metadata,
    required this.version,
  });

  factory ItemType.create({
    required String id,
    required String sku,
    required String name,
    required TrackingMode trackingMode,
    String unit = 'each',
    int? defaultPriceMinor,
    String? currency,
    Iterable<String>? labels,
    Map<String, Object?>? metadata,
    int version = 1,
  }) {
    if (defaultPriceMinor != null) {
      assertNonNegativeMinor(defaultPriceMinor, 'itemType.defaultPriceMinor');
    }
    if (currency != null) {
      assertCurrencyCode(currency);
    }
    return ItemType._(
      id: normalizeId(id, 'itemType.id'),
      sku: normalizeName(sku, 'itemType.sku'),
      name: normalizeName(name, 'itemType.name'),
      trackingMode: trackingMode,
      unit: normalizeName(unit, 'itemType.unit'),
      defaultPriceMinor: defaultPriceMinor,
      currency: currency,
      labels: freezeLabels(labels),
      metadata: freezeMetadata(metadata),
      version: version,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'sku': sku,
        'name': name,
        'trackingMode': trackingMode.name,
        'unit': unit,
        'defaultPriceMinor': defaultPriceMinor,
        'currency': currency,
        'labels': labels,
        'metadata': metadata,
        'version': version,
      };

  static ItemType fromJson(Map<String, Object?> json) => ItemType._(
        id: json['id'] as String,
        sku: json['sku'] as String,
        name: json['name'] as String,
        trackingMode: TrackingMode.parse(json['trackingMode'] as String),
        unit: json['unit'] as String,
        defaultPriceMinor: json['defaultPriceMinor'] as int?,
        currency: json['currency'] as String?,
        labels: List<String>.unmodifiable((json['labels'] as List<Object?>? ?? const <Object?>[]).cast<String>()),
        metadata: freezeMetadata((json['metadata'] as Map<Object?, Object?>?)?.cast<String, Object?>()),
        version: json['version'] as int,
      );
}
