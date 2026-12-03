import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart' as ed;
import 'package:meta/meta.dart';

import '../domain/errors.dart';

/// Deterministic canonical JSON encoder (lexicographically sorted map keys).
abstract final class CanonicalJson {
  static String encode(Object? value) => jsonEncode(_normalize(value));

  static Object? _normalize(Object? value) {
    if (value == null || value is bool || value is num || value is String) {
      return value;
    }
    if (value is List<Object?>) {
      return value.map(_normalize).toList(growable: false);
    }
    if (value is Iterable<Object?>) {
      return value.map(_normalize).toList(growable: false);
    }
    if (value is Map<Object?, Object?>) {
      final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
      final result = <String, Object?>{};
      for (final key in sortedKeys) {
        result[key] = _normalize(value[key]);
      }
      return result;
    }
    throw DomainError('CANONICAL_JSON_UNSUPPORTED', 'Unsupported value type: ${value.runtimeType}');
  }

  static String sha256Hex(Object? value) =>
      crypto.sha256.convert(utf8.encode(encode(value))).toString();

  static String sha256StringHex(String text) =>
      crypto.sha256.convert(utf8.encode(text)).toString();
}

/// Collision-resistant composite keys (fixes weak plain string joins).
abstract final class CollisionResistantKey {
  static String receiptKey({
    required String deviceId,
    required String idempotencyKey,
  }) {
    final d = deviceId.trim();
    final k = idempotencyKey.trim();
    assertDomain(d.isNotEmpty, 'INVALID_DEVICE_ID', 'Authenticated deviceId is required');
    assertDomain(k.isNotEmpty, 'INVALID_IDEMPOTENCY_KEY', 'idempotencyKey is required');
    final dBytes = utf8.encode(d);
    final kBytes = utf8.encode(k);
    final encoded = 'v1|d:${dBytes.length}:$d|k:${kBytes.length}:$k';
    return crypto.sha256.convert(utf8.encode(encoded)).toString();
  }
}

@immutable
final class EnvelopeSignature {
  final String algorithm;
  final String keyId;
  final String value;

  const EnvelopeSignature({
    required this.algorithm,
    required this.keyId,
    required this.value,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'algorithm': algorithm,
        'keyId': keyId,
        'value': value,
      };

  static EnvelopeSignature fromJson(Map<String, Object?> json) {
    final alg = json['algorithm'];
    final kid = json['keyId'];
    final val = json['value'];
    assertDomain(
      alg is String && kid is String && val is String && alg.isNotEmpty && kid.isNotEmpty && val.isNotEmpty,
      'INVALID_SIGNATURE',
      'Malformed EnvelopeSignature JSON',
    );
    return EnvelopeSignature(algorithm: alg as String, keyId: kid as String, value: val as String);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EnvelopeSignature &&
          algorithm == other.algorithm &&
          keyId == other.keyId &&
          value == other.value;

  @override
  int get hashCode => Object.hash(algorithm, keyId, value);
}

abstract interface class EnvelopeSigner {
  String get algorithm;
  String get keyId;
  Future<EnvelopeSignature> sign(String message);
  Future<bool> verify(String message, EnvelopeSignature signature);
}

final class HmacSha256Signer implements EnvelopeSigner {
  @override
  final String keyId;
  final List<int> _secretBytes;

  HmacSha256Signer({required this.keyId, required String secret})
      : _secretBytes = utf8.encode(secret) {
    assertDomain(keyId.trim().isNotEmpty, 'INVALID_KEY_ID', 'keyId must be non-empty');
    assertDomain(_secretBytes.length >= 16, 'WEAK_SIGNING_SECRET', 'HMAC secret must be at least 16 bytes');
  }

  @override
  String get algorithm => 'hmac-sha256';

  String signSync(String message) {
    final hmac = crypto.Hmac(crypto.sha256, _secretBytes);
    return hmac.convert(utf8.encode(message)).toString();
  }

  bool verifySync(String message, EnvelopeSignature signature) {
    if (signature.algorithm != algorithm || signature.keyId != keyId) {
      return false;
    }
    return _constantTimeEquals(signSync(message), signature.value);
  }

  @override
  Future<EnvelopeSignature> sign(String message) async => EnvelopeSignature(
        algorithm: algorithm,
        keyId: keyId,
        value: signSync(message),
      );

  @override
  Future<bool> verify(String message, EnvelopeSignature signature) async =>
      verifySync(message, signature);
}

final class Ed25519EnvelopeSigner implements EnvelopeSigner {
  @override
  final String keyId;
  final ed.SimpleKeyPair _keyPair;
  final ed.SimplePublicKey _publicKey;
  static final ed.Ed25519 _ed25519 = ed.Ed25519();

  Ed25519EnvelopeSigner._({
    required this.keyId,
    required ed.SimpleKeyPair keyPair,
    required ed.SimplePublicKey publicKey,
  })  : _keyPair = keyPair,
        _publicKey = publicKey;

  static Future<Ed25519EnvelopeSigner> generate({required String keyId}) async {
    assertDomain(keyId.trim().isNotEmpty, 'INVALID_KEY_ID', 'keyId must be non-empty');
    final kp = await _ed25519.newKeyPair();
    final pub = await kp.extractPublicKey();
    return Ed25519EnvelopeSigner._(keyId: keyId, keyPair: kp, publicKey: pub);
  }

  static Future<Ed25519EnvelopeSigner> fromSeed({
    required String keyId,
    required List<int> seed32Bytes,
  }) async {
    assertDomain(keyId.trim().isNotEmpty, 'INVALID_KEY_ID', 'keyId must be non-empty');
    assertDomain(seed32Bytes.length == 32, 'INVALID_KEY_SEED', 'Ed25519 seed must be exactly 32 bytes');
    final kp = await _ed25519.newKeyPairFromSeed(seed32Bytes);
    final pub = await kp.extractPublicKey();
    return Ed25519EnvelopeSigner._(keyId: keyId, keyPair: kp, publicKey: pub);
  }

  String get publicKeyBase64 => base64Encode(_publicKey.bytes);

  @override
  String get algorithm => 'ed25519';

  @override
  Future<EnvelopeSignature> sign(String message) async {
    final sig = await _ed25519.sign(utf8.encode(message), keyPair: _keyPair);
    return EnvelopeSignature(
      algorithm: algorithm,
      keyId: keyId,
      value: base64Encode(sig.bytes),
    );
  }

  @override
  Future<bool> verify(String message, EnvelopeSignature signature) async {
    if (signature.algorithm != algorithm || signature.keyId != keyId) {
      return false;
    }
    try {
      final rawBytes = base64Decode(signature.value);
      final sig = ed.Signature(rawBytes, publicKey: _publicKey);
      return await _ed25519.verify(utf8.encode(message), signature: sig);
    } on FormatException {
      return false;
    }
  }
}

bool _constantTimeEquals(String a, String b) {
  final aBytes = utf8.encode(a);
  final bBytes = utf8.encode(b);
  if (aBytes.length != bBytes.length) return false;
  var diff = 0;
  for (var i = 0; i < aBytes.length; i++) {
    diff |= aBytes[i] ^ bBytes[i];
  }
  return diff == 0;
}

abstract final class HashChainConstants {
  static const String genesisHash =
      '0000000000000000000000000000000000000000000000000000000000000000';
}
