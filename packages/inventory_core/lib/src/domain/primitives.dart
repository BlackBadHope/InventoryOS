import 'errors.dart';

typedef Metadata = Map<String, Object?>;

String normalizeName(String value, String fieldName) {
  final trimmed = value.trim();
  assertDomain(trimmed.isNotEmpty, 'INVALID_NAME', '$fieldName must be non-empty');
  return trimmed;
}

String normalizeId(String value, String fieldName) {
  final trimmed = value.trim();
  assertDomain(trimmed.isNotEmpty, 'INVALID_ID', '$fieldName must be a non-empty id');
  return trimmed;
}

Map<String, Object?> freezeMetadata([Map<String, Object?>? metadata]) {
  if (metadata == null || metadata.isEmpty) {
    return const <String, Object?>{};
  }
  for (final entry in metadata.entries) {
    final v = entry.value;
    assertDomain(
      v == null || v is String || v is num || v is bool || v is List<Object?> || v is Map<String, Object?>,
      'INVALID_METADATA',
      'Unsupported metadata value for key "${entry.key}"',
    );
  }
  return Map<String, Object?>.unmodifiable(Map<String, Object?>.from(metadata));
}

List<String> freezeLabels([Iterable<String>? labels]) {
  if (labels == null) return const <String>[];
  return List<String>.unmodifiable(labels.map((l) => normalizeName(l, 'label')));
}

void assertPositiveQuantity(double quantity) {
  assertDomain(quantity.isFinite, 'INVALID_QUANTITY', 'Quantity must be finite');
  assertDomain(quantity > 0, 'INVALID_QUANTITY', 'Quantity must be greater than zero');
}

void assertNonNegativeQuantity(double quantity) {
  assertDomain(quantity.isFinite, 'INVALID_QUANTITY', 'Quantity must be finite');
  assertDomain(quantity >= 0, 'INVALID_QUANTITY', 'Quantity must be zero or greater');
}

void assertIsoDateTime(String value, String fieldName) {
  final parsed = DateTime.tryParse(value);
  assertDomain(parsed != null, 'INVALID_TIME', '$fieldName must be an ISO-8601 datetime');
}

void assertCurrencyCode(String currency) {
  final valid = RegExp(r'^[A-Z]{3}$').hasMatch(currency);
  assertDomain(valid, 'INVALID_CURRENCY', 'Currency must be a 3-letter ISO-4217 uppercase code');
}

void assertNonNegativeMinor(int amountMinor, String fieldName) {
  assertDomain(amountMinor >= 0, 'INVALID_MONEY', '$fieldName must be >= 0 minor units');
}

void assertPositiveMinor(int amountMinor, String fieldName) {
  assertDomain(amountMinor > 0, 'INVALID_MONEY', '$fieldName must be > 0 minor units');
}
