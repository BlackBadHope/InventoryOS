import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart' as crypt;
import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

/// Constant-time string comparison to avoid timing side-channels on MACs/tokens.
bool constantTimeEquals(String a, String b) {
  final aBytes = utf8.encode(a);
  final bBytes = utf8.encode(b);
  return constantTimeBytesEquals(aBytes, bBytes);
}

/// Constant-time byte-slice comparison.
bool constantTimeBytesEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

Uint8List _secureRandomBytes(int length) {
  final rng = math.Random.secure();
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = rng.nextInt(256);
  }
  return out;
}

String _bytesToHex(List<int> bytes) {
  final buf = StringBuffer();
  for (final b in bytes) {
    buf.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// Long-term Ed25519 device identity used to sign QR pairing offers and
/// authenticate pairing handshakes.
final class DeviceIdentity {
  final String deviceId;
  final String displayName;
  final crypt.SimpleKeyPair _ed25519KeyPair;
  final crypt.SimplePublicKey _ed25519PublicKey;

  static final crypt.Ed25519 _ed25519 = crypt.Ed25519();

  DeviceIdentity._({
    required this.deviceId,
    required this.displayName,
    required crypt.SimpleKeyPair keyPair,
    required crypt.SimplePublicKey publicKey,
  })  : _ed25519KeyPair = keyPair,
        _ed25519PublicKey = publicKey;

  static Future<DeviceIdentity> generate({
    required String deviceId,
    String displayName = '',
  }) async {
    final trimmedId = deviceId.trim();
    assertDomain(trimmedId.isNotEmpty, 'INVALID_DEVICE_ID', 'deviceId must be non-empty');
    final kp = await _ed25519.newKeyPair();
    final pub = await kp.extractPublicKey();
    return DeviceIdentity._(
      deviceId: trimmedId,
      displayName: displayName.trim().isEmpty ? trimmedId : displayName.trim(),
      keyPair: kp,
      publicKey: pub,
    );
  }

  static Future<DeviceIdentity> fromSeed({
    required String deviceId,
    required List<int> seed32Bytes,
    String displayName = '',
  }) async {
    final trimmedId = deviceId.trim();
    assertDomain(trimmedId.isNotEmpty, 'INVALID_DEVICE_ID', 'deviceId must be non-empty');
    assertDomain(seed32Bytes.length == 32, 'INVALID_KEY_SEED', 'Ed25519 seed must be 32 bytes');
    final kp = await _ed25519.newKeyPairFromSeed(seed32Bytes);
    final pub = await kp.extractPublicKey();
    return DeviceIdentity._(
      deviceId: trimmedId,
      displayName: displayName.trim().isEmpty ? trimmedId : displayName.trim(),
      keyPair: kp,
      publicKey: pub,
    );
  }

  String get publicKeyBase64 => base64Encode(_ed25519PublicKey.bytes);

  String get fingerprintSha256 => crypto.sha256.convert(_ed25519PublicKey.bytes).toString();

  Future<String> signBase64(List<int> message) async {
    final sig = await _ed25519.sign(message, keyPair: _ed25519KeyPair);
    return base64Encode(sig.bytes);
  }

  static Future<bool> verifyBase64({
    required List<int> message,
    required String signatureBase64,
    required String publicKeyBase64,
  }) async {
    try {
      final sigBytes = base64Decode(signatureBase64);
      final pubBytes = base64Decode(publicKeyBase64);
      if (sigBytes.length != 64 || pubBytes.length != 32) {
        return false;
      }
      final pub = crypt.SimplePublicKey(pubBytes, type: crypt.KeyPairType.ed25519);
      final sig = crypt.Signature(sigBytes, publicKey: pub);
      return await _ed25519.verify(message, signature: sig);
    } catch (_) {
      return false;
    }
  }
}

/// Signed, short-lived QR pairing offer (`inventoryos://pair?...`) carrying
/// host endpoint, ephemeral X25519 public key, replay nonce, expiry, and
/// Ed25519 device signature.
@immutable
final class QrPairingOffer {
  final String host;
  final int port;
  final String deviceId;
  final String displayName;
  final String ephemeralPubKey;
  final String identityPubKey;
  final String nonce;
  final DateTime expiresAt;
  final String signature;
  final bool useTls;

  QrPairingOffer({
    required this.host,
    required this.port,
    required this.deviceId,
    this.displayName = '',
    required this.ephemeralPubKey,
    required this.identityPubKey,
    required this.nonce,
    required DateTime expiresAt,
    required this.signature,
    this.useTls = false,
  }) : expiresAt = expiresAt.toUtc();

  Uri get baseUri => Uri(
        scheme: useTls ? 'https' : 'http',
        host: host,
        port: port,
      );

  bool isExpired(DateTime nowUtc) => !nowUtc.toUtc().isBefore(expiresAt);

  static String canonicalSigningString({
    required String host,
    required int port,
    required String deviceId,
    required String ephemeralPubKey,
    required String identityPubKey,
    required String nonce,
    required DateTime expiresAt,
    required bool useTls,
  }) {
    return CanonicalJson.encode(<String, Object?>{
      'v': 2,
      'deviceId': deviceId,
      'host': host,
      'port': port,
      'ephemeralPubKey': ephemeralPubKey,
      'identityPubKey': identityPubKey,
      'nonce': nonce,
      'expiresAt': expiresAt.toUtc().toIso8601String(),
      'useTls': useTls,
    });
  }

  Future<bool> verifySignature() {
    final msg = utf8.encode(
      canonicalSigningString(
        host: host,
        port: port,
        deviceId: deviceId,
        ephemeralPubKey: ephemeralPubKey,
        identityPubKey: identityPubKey,
        nonce: nonce,
        expiresAt: expiresAt,
        useTls: useTls,
      ),
    );
    return DeviceIdentity.verifyBase64(
      message: msg,
      signatureBase64: signature,
      publicKeyBase64: identityPubKey,
    );
  }

  String encodeUri() {
    final params = <String, String>{
      'v': '2',
      'd': deviceId,
      'h': host,
      'p': '$port',
      'pk': ephemeralPubKey,
      'ik': identityPubKey,
      'n': nonce,
      'exp': expiresAt.toUtc().toIso8601String(),
      'sig': signature,
      'tls': useTls ? '1' : '0',
      if (displayName.trim().isNotEmpty) 'name': displayName.trim(),
    };
    return Uri(
      scheme: 'inventoryos',
      host: 'pair',
      queryParameters: params,
    ).toString();
  }

  static QrPairingOffer decodeUri(String rawUri) {
    final Uri uri;
    try {
      uri = Uri.parse(rawUri.trim());
    } catch (_) {
      throw const DomainError('INVALID_PAIRING_QR', 'Malformed pairing URI');
    }
    assertDomain(
      uri.scheme == 'inventoryos' && uri.host == 'pair',
      'INVALID_PAIRING_QR',
      'Invalid InventoryOS pairing QR URI scheme/host',
    );
    final q = uri.queryParameters;
    final deviceId = (q['d'] ?? '').trim();
    final host = (q['h'] ?? '').trim();
    final port = int.tryParse(q['p'] ?? '');
    final ephemeralPubKey = (q['pk'] ?? '').trim();
    final identityPubKey = (q['ik'] ?? '').trim();
    final nonce = (q['n'] ?? '').trim();
    final expRaw = (q['exp'] ?? '').trim();
    final sig = (q['sig'] ?? '').trim();
    final useTls = q['tls'] == '1' || q['tls'] == 'true';
    final displayName = (q['name'] ?? '').trim();

    assertDomain(
      deviceId.isNotEmpty &&
          host.isNotEmpty &&
          port != null &&
          port > 0 &&
          port <= 65535 &&
          ephemeralPubKey.isNotEmpty &&
          identityPubKey.isNotEmpty &&
          nonce.length >= 16 &&
          expRaw.isNotEmpty &&
          sig.isNotEmpty,
      'INVALID_PAIRING_QR',
      'Missing or invalid required fields in signed pairing QR URI',
    );

    final DateTime expiresAt;
    try {
      expiresAt = DateTime.parse(expRaw).toUtc();
    } catch (_) {
      throw const DomainError('INVALID_PAIRING_QR', 'Invalid expiresAt timestamp in pairing QR');
    }

    try {
      final epkBytes = base64Decode(ephemeralPubKey);
      final ikBytes = base64Decode(identityPubKey);
      final sigBytes = base64Decode(sig);
      assertDomain(epkBytes.length == 32, 'INVALID_PAIRING_QR', 'Invalid X25519 public key length');
      assertDomain(ikBytes.length == 32, 'INVALID_PAIRING_QR', 'Invalid Ed25519 public key length');
      assertDomain(sigBytes.length == 64, 'INVALID_PAIRING_QR', 'Invalid Ed25519 signature length');
    } on DomainError {
      rethrow;
    } catch (_) {
      throw const DomainError('INVALID_PAIRING_QR', 'Invalid base64 key/signature encoding in pairing QR');
    }

    return QrPairingOffer(
      host: host,
      port: port!,
      deviceId: deviceId,
      displayName: displayName,
      ephemeralPubKey: ephemeralPubKey,
      identityPubKey: identityPubKey,
      nonce: nonce,
      expiresAt: expiresAt,
      signature: sig,
      useTls: useTls,
    );
  }
}

/// Wire request sent to `POST /v1/pair/complete` by the scanning peer.
@immutable
final class QrPairingCompletionRequest {
  final String nonce;
  final String clientDeviceId;
  final String clientDisplayName;
  final String clientEphemeralPubKey;
  final String clientIdentityPubKey;
  final String signature;

  const QrPairingCompletionRequest({
    required this.nonce,
    required this.clientDeviceId,
    required this.clientDisplayName,
    required this.clientEphemeralPubKey,
    required this.clientIdentityPubKey,
    required this.signature,
  });

  static String canonicalSigningString({
    required String nonce,
    required String hostDeviceId,
    required String hostEphemeralPubKey,
    required String clientDeviceId,
    required String clientEphemeralPubKey,
    required String clientIdentityPubKey,
  }) {
    return CanonicalJson.encode(<String, Object?>{
      'v': 2,
      'kind': 'pair_complete_req',
      'nonce': nonce,
      'hostDeviceId': hostDeviceId,
      'hostEphemeralPubKey': hostEphemeralPubKey,
      'clientDeviceId': clientDeviceId,
      'clientEphemeralPubKey': clientEphemeralPubKey,
      'clientIdentityPubKey': clientIdentityPubKey,
    });
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'nonce': nonce,
        'clientDeviceId': clientDeviceId,
        'clientDisplayName': clientDisplayName,
        'clientEphemeralPubKey': clientEphemeralPubKey,
        'clientIdentityPubKey': clientIdentityPubKey,
        'signature': signature,
      };

  static QrPairingCompletionRequest fromJson(Map<String, Object?> json) {
    final nonce = (json['nonce'] as String? ?? '').trim();
    final clientDeviceId = (json['clientDeviceId'] as String? ?? '').trim();
    final clientDisplayName = (json['clientDisplayName'] as String? ?? '').trim();
    final clientEphemeralPubKey = (json['clientEphemeralPubKey'] as String? ?? '').trim();
    final clientIdentityPubKey = (json['clientIdentityPubKey'] as String? ?? '').trim();
    final signature = (json['signature'] as String? ?? '').trim();
    assertDomain(
      nonce.isNotEmpty &&
          clientDeviceId.isNotEmpty &&
          clientEphemeralPubKey.isNotEmpty &&
          clientIdentityPubKey.isNotEmpty &&
          signature.isNotEmpty,
      'INVALID_PAIRING_REQUEST',
      'Missing required fields in pairing completion request',
    );
    return QrPairingCompletionRequest(
      nonce: nonce,
      clientDeviceId: clientDeviceId,
      clientDisplayName: clientDisplayName.isEmpty ? clientDeviceId : clientDisplayName,
      clientEphemeralPubKey: clientEphemeralPubKey,
      clientIdentityPubKey: clientIdentityPubKey,
      signature: signature,
    );
  }
}

/// Wire response from `POST /v1/pair/complete` containing the AES-256-GCM sealed
/// session grant (decryptable only by the client that holds the matching X25519
/// private key) and HMAC confirmation proof.
@immutable
final class QrPairingCompletionResponse {
  final String hostDeviceId;
  final String hostDisplayName;
  final String hostIdentityPubKey;
  final String confirmationMacHex;
  final EncryptedSpacePayload encryptedSessionGrant;
  final int serverRevision;
  final List<String> capabilities;

  QrPairingCompletionResponse({
    required this.hostDeviceId,
    required this.hostDisplayName,
    required this.hostIdentityPubKey,
    required this.confirmationMacHex,
    required this.encryptedSessionGrant,
    required this.serverRevision,
    List<String> capabilities = const <String>[],
  }) : capabilities = List<String>.unmodifiable(capabilities);

  Map<String, Object?> toJson() => <String, Object?>{
        'hostDeviceId': hostDeviceId,
        'hostDisplayName': hostDisplayName,
        'hostIdentityPubKey': hostIdentityPubKey,
        'confirmationMacHex': confirmationMacHex,
        'encryptedSessionGrant': encryptedSessionGrant.toJson(),
        'serverRevision': serverRevision,
        'capabilities': capabilities,
      };

  static QrPairingCompletionResponse fromJson(Map<String, Object?> json) {
    final grantRaw = json['encryptedSessionGrant'];
    assertDomain(
      grantRaw is Map<Object?, Object?>,
      'INVALID_PAIRING_RESPONSE',
      'Missing encryptedSessionGrant in pairing response',
    );
    final grantMap = (grantRaw as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v));
    return QrPairingCompletionResponse(
      hostDeviceId: json['hostDeviceId'] as String,
      hostDisplayName: json['hostDisplayName'] as String? ?? json['hostDeviceId'] as String,
      hostIdentityPubKey: json['hostIdentityPubKey'] as String,
      confirmationMacHex: json['confirmationMacHex'] as String,
      encryptedSessionGrant: EncryptedSpacePayload.fromJson(grantMap),
      serverRevision: json['serverRevision'] as int,
      capabilities: (json['capabilities'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
    );
  }
}

/// Derived X25519 ECDH + HKDF-SHA256 key bundle for a mutually authenticated
/// paired LAN session.
@immutable
final class DerivedPairingKeys {
  /// Authenticated Bearer session token mutually bound to the ECDH transcript.
  final String authToken;

  /// 64-char hex HMAC-SHA256 key for `x-lan-session-mac` request integrity.
  final String sessionMacKeyHex;

  /// 32-byte AES-256-GCM key used to seal/unseal the pairing completion grant.
  final Uint8List grantKeyBytes;

  /// 32-byte master key for deriving per-space E2EE AES-256-GCM keys via HKDF.
  final Uint8List masterE2eeKeyBytes;

  /// Hex HMAC confirmation tag proving both peers derived the exact same secret.
  final String confirmationMacHex;

  const DerivedPairingKeys({
    required this.authToken,
    required this.sessionMacKeyHex,
    required this.grantKeyBytes,
    required this.masterE2eeKeyBytes,
    required this.confirmationMacHex,
  });
}

/// Performs real X25519 ECDH + HKDF-SHA256 key agreement.
abstract final class EcdhKeyAgreement {
  static final crypt.X25519 _x25519 = crypt.X25519();
  static final crypt.Hkdf _hkdfSha256 = crypt.Hkdf(
    hmac: crypt.Hmac.sha256(),
    outputLength: 32,
  );

  static Future<crypt.SimpleKeyPair> generateEphemeralKeyPair() => _x25519.newKeyPair();

  static Future<String> extractPublicKeyBase64(crypt.SimpleKeyPair keyPair) async {
    final pub = await keyPair.extractPublicKey();
    return base64Encode(pub.bytes);
  }

  static Future<DerivedPairingKeys> deriveKeys({
    required crypt.SimpleKeyPair localEphemeralKeyPair,
    required String remoteEphemeralPubKeyBase64,
    required String nonce,
    required String hostDeviceId,
    required String clientDeviceId,
    required String hostEphemeralPubKeyBase64,
    required String clientEphemeralPubKeyBase64,
    required String hostIdentityPubKeyBase64,
    required String clientIdentityPubKeyBase64,
  }) async {
    final remotePubBytes = base64Decode(remoteEphemeralPubKeyBase64);
    assertDomain(
      remotePubBytes.length == 32,
      'INVALID_ECDH_KEY',
      'Remote X25519 public key must be 32 bytes',
    );
    final remotePub = crypt.SimplePublicKey(remotePubBytes, type: crypt.KeyPairType.x25519);
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: localEphemeralKeyPair,
      remotePublicKey: remotePub,
    );

    final transcript = CanonicalJson.encode(<String, Object?>{
      'v': 2,
      'proto': 'inventoryos-lan-ecdh-v2',
      'nonce': nonce,
      'hostDeviceId': hostDeviceId,
      'clientDeviceId': clientDeviceId,
      'hostEphemeralPubKey': hostEphemeralPubKeyBase64,
      'clientEphemeralPubKey': clientEphemeralPubKeyBase64,
      'hostIdentityPubKey': hostIdentityPubKeyBase64,
      'clientIdentityPubKey': clientIdentityPubKeyBase64,
    });
    final salt = crypto.sha256.convert(utf8.encode(transcript)).bytes;

    final macKey = await _hkdfSha256.deriveKey(
      secretKey: sharedSecret,
      nonce: salt,
      info: utf8.encode('inventoryos-lan-session-mac-v2'),
    );
    final authTokenKey = await _hkdfSha256.deriveKey(
      secretKey: sharedSecret,
      nonce: salt,
      info: utf8.encode('inventoryos-lan-bearer-token-v2'),
    );
    final grantKey = await _hkdfSha256.deriveKey(
      secretKey: sharedSecret,
      nonce: salt,
      info: utf8.encode('inventoryos-lan-pairing-grant-v2'),
    );
    final masterE2eeKey = await _hkdfSha256.deriveKey(
      secretKey: sharedSecret,
      nonce: salt,
      info: utf8.encode('inventoryos-e2ee-master-v2'),
    );

    final macKeyBytes = await macKey.extractBytes();
    final authTokenBytes = await authTokenKey.extractBytes();
    final grantKeyBytes = Uint8List.fromList(await grantKey.extractBytes());
    final masterE2eeKeyBytes = Uint8List.fromList(await masterE2eeKey.extractBytes());

    final confirmationMacHex = crypto.Hmac(crypto.sha256, macKeyBytes)
        .convert(utf8.encode('confirm|$transcript'))
        .toString();

    return DerivedPairingKeys(
      authToken: base64UrlEncode(authTokenBytes),
      sessionMacKeyHex: _bytesToHex(macKeyBytes),
      grantKeyBytes: grantKeyBytes,
      masterE2eeKeyBytes: masterE2eeKeyBytes,
      confirmationMacHex: confirmationMacHex,
    );
  }
}

/// Encrypted envelope for private storage nodes/spaces using AES-256-GCM
/// with a random 96-bit nonce and AAD bound to `spaceId + eventId`.
@immutable
final class EncryptedSpacePayload {
  static const String currentVersion = 'e2ee-aes256gcm-v1';

  final String version;
  final String spaceId;
  final String eventId;
  final String nonceBase64;
  final String ciphertextBase64;
  final String macBase64;

  const EncryptedSpacePayload({
    this.version = currentVersion,
    required this.spaceId,
    required this.eventId,
    required this.nonceBase64,
    required this.ciphertextBase64,
    required this.macBase64,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'version': version,
        'spaceId': spaceId,
        'eventId': eventId,
        'nonceBase64': nonceBase64,
        'ciphertextBase64': ciphertextBase64,
        'macBase64': macBase64,
      };

  static EncryptedSpacePayload fromJson(Map<String, Object?> json) {
    final version = json['version'] as String? ?? '';
    final spaceId = json['spaceId'] as String? ?? '';
    final eventId = json['eventId'] as String? ?? '';
    final nonceBase64 = json['nonceBase64'] as String? ?? '';
    final ciphertextBase64 = json['ciphertextBase64'] as String? ?? '';
    final macBase64 = json['macBase64'] as String? ?? '';
    assertDomain(
      version == currentVersion &&
          spaceId.trim().isNotEmpty &&
          eventId.trim().isNotEmpty &&
          nonceBase64.isNotEmpty &&
          macBase64.isNotEmpty,
      'INVALID_E2EE_PAYLOAD',
      'Malformed EncryptedSpacePayload JSON',
    );
    return EncryptedSpacePayload(
      version: version,
      spaceId: spaceId,
      eventId: eventId,
      nonceBase64: nonceBase64,
      ciphertextBase64: ciphertextBase64,
      macBase64: macBase64,
    );
  }
}

/// Per-space AES-256-GCM End-to-End Encryption cipher:
/// - Random 96-bit (12-byte) nonce per encryption via `Random.secure()`
/// - Length-prefixed AAD binding `spaceId` and `eventId`
/// - Strict 128-bit GCM authentication tag verification (rejects any tamper)
abstract final class E2eeSpaceCipher {
  static final crypt.AesGcm _aes256Gcm = crypt.AesGcm.with256bits();
  static final crypt.Hkdf _hkdfSha256 = crypt.Hkdf(
    hmac: crypt.Hmac.sha256(),
    outputLength: 32,
  );

  /// Generates a fresh cryptographically random 256-bit space key.
  static Uint8List generateSpaceKey() => _secureRandomBytes(32);

  /// Derives a deterministic 256-bit key for [spaceId] from a 32-byte master key
  /// using HKDF-SHA256.
  static Future<Uint8List> deriveSpaceKey({
    required Uint8List masterKeyBytes,
    required String spaceId,
  }) async {
    assertDomain(masterKeyBytes.length == 32, 'INVALID_E2EE_KEY', 'Master key must be 32 bytes');
    final trimmedSpace = spaceId.trim();
    assertDomain(trimmedSpace.isNotEmpty, 'INVALID_SPACE_ID', 'spaceId must be non-empty');
    final derived = await _hkdfSha256.deriveKey(
      secretKey: crypt.SecretKey(masterKeyBytes),
      nonce: crypto.sha256.convert(utf8.encode('inventoryos-space-salt-v1|$trimmedSpace')).bytes,
      info: utf8.encode('inventoryos-space-aes256gcm-v1|$trimmedSpace'),
    );
    return Uint8List.fromList(await derived.extractBytes());
  }

  static List<int> _buildAad({
    required String spaceId,
    required String eventId,
  }) {
    final sBytes = utf8.encode(spaceId);
    final eBytes = utf8.encode(eventId);
    return utf8.encode('inventoryos-e2ee-v1|space:${sBytes.length}:$spaceId|event:${eBytes.length}:$eventId');
  }

  static Future<EncryptedSpacePayload> encryptBytes({
    required String spaceId,
    required String eventId,
    required Uint8List plaintext,
    required Uint8List keyBytes,
  }) async {
    assertDomain(keyBytes.length == 32, 'INVALID_E2EE_KEY', 'AES-256-GCM key must be 32 bytes');
    assertDomain(spaceId.trim().isNotEmpty, 'INVALID_SPACE_ID', 'spaceId is required for AAD');
    assertDomain(eventId.trim().isNotEmpty, 'INVALID_EVENT_ID', 'eventId is required for AAD');

    final nonce = _secureRandomBytes(12);
    final aad = _buildAad(spaceId: spaceId, eventId: eventId);
    final secretBox = await _aes256Gcm.encrypt(
      plaintext,
      secretKey: crypt.SecretKey(keyBytes),
      nonce: nonce,
      aad: aad,
    );
    return EncryptedSpacePayload(
      spaceId: spaceId,
      eventId: eventId,
      nonceBase64: base64Encode(secretBox.nonce),
      ciphertextBase64: base64Encode(secretBox.cipherText),
      macBase64: base64Encode(secretBox.mac.bytes),
    );
  }

  static Future<Uint8List> decryptBytes({
    required EncryptedSpacePayload encrypted,
    required String expectedSpaceId,
    required String expectedEventId,
    required Uint8List keyBytes,
  }) async {
    assertDomain(keyBytes.length == 32, 'INVALID_E2EE_KEY', 'AES-256-GCM key must be 32 bytes');
    assertDomain(
      encrypted.version == EncryptedSpacePayload.currentVersion,
      'E2EE_DECRYPTION_FAILED',
      'Unsupported E2EE payload version: ${encrypted.version}',
    );
    assertDomain(
      encrypted.spaceId == expectedSpaceId && encrypted.eventId == expectedEventId,
      'E2EE_AAD_MISMATCH',
      'Encrypted payload spaceId/eventId binding mismatch',
    );

    final List<int> nonce;
    final List<int> cipherText;
    final List<int> macBytes;
    try {
      nonce = base64Decode(encrypted.nonceBase64);
      cipherText = base64Decode(encrypted.ciphertextBase64);
      macBytes = base64Decode(encrypted.macBase64);
    } catch (_) {
      throw const DomainError('E2EE_DECRYPTION_FAILED', 'Malformed base64 in E2EE envelope');
    }

    assertDomain(nonce.length == 12, 'E2EE_DECRYPTION_FAILED', 'AES-256-GCM nonce must be 12 bytes');
    assertDomain(macBytes.length == 16, 'E2EE_DECRYPTION_FAILED', 'AES-256-GCM MAC must be 16 bytes');

    final aad = _buildAad(spaceId: expectedSpaceId, eventId: expectedEventId);
    final secretBox = crypt.SecretBox(
      cipherText,
      nonce: nonce,
      mac: crypt.Mac(macBytes),
    );
    try {
      final clear = await _aes256Gcm.decrypt(
        secretBox,
        secretKey: crypt.SecretKey(keyBytes),
        aad: aad,
      );
      return Uint8List.fromList(clear);
    } on crypt.SecretBoxAuthenticationError {
      throw const DomainError(
        'E2EE_DECRYPTION_FAILED',
        'AES-256-GCM authentication failed (tampered ciphertext, nonce, MAC, or AAD)',
      );
    } catch (e) {
      throw DomainError('E2EE_DECRYPTION_FAILED', 'AES-256-GCM decryption failed: $e');
    }
  }

  static Future<EncryptedSpacePayload> encryptJson({
    required String spaceId,
    required String eventId,
    required Map<String, Object?> plaintextJson,
    required Uint8List keyBytes,
  }) {
    final encoded = Uint8List.fromList(utf8.encode(CanonicalJson.encode(plaintextJson)));
    return encryptBytes(
      spaceId: spaceId,
      eventId: eventId,
      plaintext: encoded,
      keyBytes: keyBytes,
    );
  }

  static Future<Map<String, Object?>> decryptJson({
    required EncryptedSpacePayload encrypted,
    required String expectedSpaceId,
    required String expectedEventId,
    required Uint8List keyBytes,
  }) async {
    final bytes = await decryptBytes(
      encrypted: encrypted,
      expectedSpaceId: expectedSpaceId,
      expectedEventId: expectedEventId,
      keyBytes: keyBytes,
    );
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<Object?, Object?>) {
        throw const DomainError('E2EE_DECRYPTION_FAILED', 'Decrypted payload is not a JSON object');
      }
      return decoded.map((k, v) => MapEntry(k.toString(), v));
    } on DomainError {
      rethrow;
    } catch (e) {
      throw DomainError('E2EE_DECRYPTION_FAILED', 'Decrypted payload is not valid JSON: $e');
    }
  }
}

/// Manages per-space E2EE AES-256-GCM keys for private storage nodes/spaces.
final class E2eeSpaceKeyRing {
  final Map<String, Uint8List> _keysBySpace = <String, Uint8List>{};

  bool isSpaceEncrypted(String spaceId) => _keysBySpace.containsKey(spaceId);

  List<String> get encryptedSpaceIds => List<String>.unmodifiable(_keysBySpace.keys);

  Uint8List enableSpaceEncryption(String spaceId, {Uint8List? keyBytes}) {
    final trimmed = spaceId.trim();
    assertDomain(trimmed.isNotEmpty, 'INVALID_SPACE_ID', 'spaceId must be non-empty');
    final key = keyBytes ?? E2eeSpaceCipher.generateSpaceKey();
    assertDomain(key.length == 32, 'INVALID_E2EE_KEY', 'AES-256-GCM space key must be 32 bytes');
    final copy = Uint8List.fromList(key);
    _keysBySpace[trimmed] = copy;
    return Uint8List.fromList(copy);
  }

  Future<Uint8List> deriveAndStoreSpaceKey({
    required String spaceId,
    required Uint8List masterKeyBytes,
  }) async {
    final key = await E2eeSpaceCipher.deriveSpaceKey(
      masterKeyBytes: masterKeyBytes,
      spaceId: spaceId,
    );
    return enableSpaceEncryption(spaceId, keyBytes: key);
  }

  void disableSpaceEncryption(String spaceId) {
    _keysBySpace.remove(spaceId.trim());
  }

  Uint8List? getSpaceKey(String spaceId) {
    final key = _keysBySpace[spaceId.trim()];
    return key == null ? null : Uint8List.fromList(key);
  }

  Future<EncryptedSpacePayload> encryptForSpace({
    required String spaceId,
    required String eventId,
    required Map<String, Object?> plaintextJson,
  }) {
    final key = _keysBySpace[spaceId.trim()];
    assertDomain(key != null, 'SPACE_KEY_NOT_FOUND', 'No E2EE key configured for space $spaceId');
    return E2eeSpaceCipher.encryptJson(
      spaceId: spaceId.trim(),
      eventId: eventId,
      plaintextJson: plaintextJson,
      keyBytes: key!,
    );
  }

  Future<Map<String, Object?>> decryptForSpace({
    required EncryptedSpacePayload encrypted,
    required String expectedSpaceId,
    required String expectedEventId,
  }) {
    final key = _keysBySpace[expectedSpaceId.trim()];
    assertDomain(
      key != null,
      'SPACE_KEY_NOT_FOUND',
      'No E2EE key configured for space $expectedSpaceId',
    );
    return E2eeSpaceCipher.decryptJson(
      encrypted: encrypted,
      expectedSpaceId: expectedSpaceId.trim(),
      expectedEventId: expectedEventId,
      keyBytes: key!,
    );
  }
}

/// Record for a paired LAN peer device stored in [PairedPeerRegistry].
@immutable
final class PairedPeerRecord {
  final String deviceId;
  final String actorId;
  final String displayName;
  final String identityPublicKeyBase64;
  final String sessionTokenSha256;
  final String sessionMacKeyHex;
  final DateTime pairedAtUtc;
  final bool revoked;
  final DateTime? revokedAtUtc;
  final List<String> capabilities;
  final String? lastKnownHost;
  final int? lastKnownPort;

  PairedPeerRecord({
    required this.deviceId,
    required this.actorId,
    required this.displayName,
    required this.identityPublicKeyBase64,
    required this.sessionTokenSha256,
    required this.sessionMacKeyHex,
    required DateTime pairedAtUtc,
    this.revoked = false,
    DateTime? revokedAtUtc,
    List<String> capabilities = const <String>[],
    this.lastKnownHost,
    this.lastKnownPort,
  })  : pairedAtUtc = pairedAtUtc.toUtc(),
        revokedAtUtc = revokedAtUtc?.toUtc(),
        capabilities = List<String>.unmodifiable(capabilities);

  PairedPeerRecord copyWith({
    bool? revoked,
    DateTime? revokedAtUtc,
    String? lastKnownHost,
    int? lastKnownPort,
  }) {
    return PairedPeerRecord(
      deviceId: deviceId,
      actorId: actorId,
      displayName: displayName,
      identityPublicKeyBase64: identityPublicKeyBase64,
      sessionTokenSha256: sessionTokenSha256,
      sessionMacKeyHex: sessionMacKeyHex,
      pairedAtUtc: pairedAtUtc,
      revoked: revoked ?? this.revoked,
      revokedAtUtc: revokedAtUtc ?? this.revokedAtUtc,
      capabilities: capabilities,
      lastKnownHost: lastKnownHost ?? this.lastKnownHost,
      lastKnownPort: lastKnownPort ?? this.lastKnownPort,
    );
  }
}

typedef PeerRevocationListener = void Function(String deviceId);

/// Registry of paired peer devices implementing [DeviceAuthProvider] with
/// immediate revocation enforcement and constant-time session token/MAC checks.
final class PairedPeerRegistry implements DeviceAuthProvider {
  final DeviceAuthProvider? fallbackAuthProvider;
  final Map<String, PairedPeerRecord> _peers = <String, PairedPeerRecord>{};
  final Set<String> _revokedDeviceIds = <String>{};
  final List<PeerRevocationListener> _revocationListeners = <PeerRevocationListener>[];

  PairedPeerRegistry({this.fallbackAuthProvider});

  void addRevocationListener(PeerRevocationListener listener) {
    _revocationListeners.add(listener);
  }

  void removeRevocationListener(PeerRevocationListener listener) {
    _revocationListeners.remove(listener);
  }

  /// Registers or updates a paired peer device. If the device was previously
  /// revoked, re-pairing requires explicit [allowRePairRevoked] = true (default false).
  PairedPeerRecord registerPairedPeer({
    required String deviceId,
    required String actorId,
    required String displayName,
    required String identityPublicKeyBase64,
    required String authToken,
    required String sessionMacKeyHex,
    required DateTime pairedAtUtc,
    List<String> capabilities = const <String>['sync-v1', 'hlc', 'hash-chain', 'media-chunk'],
    String? host,
    int? port,
    bool allowRePairRevoked = false,
  }) {
    final trimmedDev = deviceId.trim();
    final trimmedActor = actorId.trim();
    assertDomain(trimmedDev.isNotEmpty, 'INVALID_DEVICE_ID', 'deviceId is required');
    assertDomain(trimmedActor.isNotEmpty, 'INVALID_ACTOR_ID', 'actorId is required');
    assertDomain(authToken.trim().isNotEmpty, 'INVALID_AUTH_TOKEN', 'authToken is required');
    if (_revokedDeviceIds.contains(trimmedDev) && !allowRePairRevoked) {
      throw DomainError('DEVICE_REVOKED', 'Device $trimmedDev is revoked and cannot pair');
    }
    _revokedDeviceIds.remove(trimmedDev);
    final tokenHash = crypto.sha256.convert(utf8.encode(authToken)).toString();
    final record = PairedPeerRecord(
      deviceId: trimmedDev,
      actorId: trimmedActor,
      displayName: displayName.trim().isEmpty ? trimmedDev : displayName.trim(),
      identityPublicKeyBase64: identityPublicKeyBase64,
      sessionTokenSha256: tokenHash,
      sessionMacKeyHex: sessionMacKeyHex,
      pairedAtUtc: pairedAtUtc,
      revoked: false,
      capabilities: capabilities,
      lastKnownHost: host,
      lastKnownPort: port,
    );
    _peers[trimmedDev] = record;
    return record;
  }

  /// Immediately revokes [deviceId]. Any subsequent HTTP or WebSocket request
  /// from [deviceId] is rejected with `401`/`403`.
  void revokeDevice(String deviceId, {DateTime? nowUtc}) {
    final trimmed = deviceId.trim();
    if (trimmed.isEmpty) return;
    _revokedDeviceIds.add(trimmed);
    final existing = _peers[trimmed];
    if (existing != null) {
      _peers[trimmed] = existing.copyWith(
        revoked: true,
        revokedAtUtc: (nowUtc ?? DateTime.now()).toUtc(),
      );
    }
    for (final listener in List<PeerRevocationListener>.of(_revocationListeners)) {
      listener(trimmed);
    }
  }

  bool isRevoked(String deviceId) => _revokedDeviceIds.contains(deviceId.trim());

  PairedPeerRecord? getPeer(String deviceId) => _peers[deviceId.trim()];

  List<PairedPeerRecord> listPeers({bool includeRevoked = true}) {
    final values = includeRevoked
        ? _peers.values
        : _peers.values.where((p) => !p.revoked && !_revokedDeviceIds.contains(p.deviceId));
    return List<PairedPeerRecord>.unmodifiable(values);
  }

  List<PairedPeerRecord> listActivePeers() => listPeers(includeRevoked: false);

  /// Verifies the `x-lan-session-mac` HMAC-SHA256 header for a paired peer.
  /// Returns `true` if the peer has no MAC key (e.g. non-paired fallback token),
  /// or if [providedMacHex] matches in constant time.
  bool verifyRequestMac({
    required String deviceId,
    required String signedPayload,
    required String? providedMacHex,
  }) {
    final trimmed = deviceId.trim();
    if (isRevoked(trimmed)) return false;
    final peer = _peers[trimmed];
    if (peer == null) return true;
    if (peer.revoked) return false;
    if (providedMacHex == null || providedMacHex.isEmpty) return false;
    final expected = crypto.Hmac(crypto.sha256, utf8.encode(peer.sessionMacKeyHex))
        .convert(utf8.encode(signedPayload))
        .toString();
    return constantTimeEquals(expected, providedMacHex.toLowerCase());
  }

  @override
  Future<AuthenticatedDeviceSession?> authenticate({
    required String deviceId,
    required String authToken,
  }) async {
    final trimmed = deviceId.trim();
    if (trimmed.isEmpty || authToken.isEmpty) return null;
    // Revocation ALWAYS takes precedence over everything, including fallback providers.
    if (_revokedDeviceIds.contains(trimmed)) return null;

    final peer = _peers[trimmed];
    if (peer != null) {
      if (peer.revoked) return null;
      final tokenHash = crypto.sha256.convert(utf8.encode(authToken)).toString();
      if (!constantTimeEquals(peer.sessionTokenSha256, tokenHash)) {
        return null;
      }
      return AuthenticatedDeviceSession(
        deviceId: peer.deviceId,
        actorId: peer.actorId,
        capabilities: peer.capabilities,
      );
    }

    if (fallbackAuthProvider != null) {
      return fallbackAuthProvider!.authenticate(deviceId: trimmed, authToken: authToken);
    }
    return null;
  }
}

final class _PendingPairingOffer {
  final QrPairingOffer offer;
  final crypt.SimpleKeyPair hostEphemeralKeyPair;
  final String boundActorId;
  final List<String> capabilities;

  _PendingPairingOffer({
    required this.offer,
    required this.hostEphemeralKeyPair,
    required this.boundActorId,
    required this.capabilities,
  });
}

/// Replay-protected nonce cache tracking pending and consumed QR pairing offers.
final class PairingNonceCache {
  final Map<String, _PendingPairingOffer> _pending = <String, _PendingPairingOffer>{};
  final Map<String, DateTime> _consumedExpiry = <String, DateTime>{};
  final int maxEntries;

  PairingNonceCache({this.maxEntries = 1024});

  void _prune(DateTime nowUtc) {
    final now = nowUtc.toUtc();
    _pending.removeWhere((_, entry) => entry.offer.isExpired(now));
    // Keep consumed nonces at least until 10 minutes after their offer expiry
    // to strictly block replays even near clock edges.
    _consumedExpiry.removeWhere(
      (_, exp) => now.isAfter(exp.add(const Duration(minutes: 10))),
    );
  }

  void _registerPending(_PendingPairingOffer pending, {required DateTime nowUtc}) {
    _prune(nowUtc);
    if (_pending.length >= maxEntries) {
      final oldestKey = _pending.keys.first;
      _pending.remove(oldestKey);
    }
    _pending[pending.offer.nonce] = pending;
  }

  /// Atomically consumes a pending offer by [nonce].
  /// Throws:
  /// - `PAIRING_NONCE_REPLAYED` if nonce was already used
  /// - `PAIRING_QR_EXPIRED` if offer has expired
  /// - `PAIRING_NONCE_UNKNOWN` if nonce was never issued by this host
  _PendingPairingOffer _consume({
    required String nonce,
    required DateTime nowUtc,
  }) {
    final now = nowUtc.toUtc();
    if (_consumedExpiry.containsKey(nonce)) {
      throw const DomainError(
        'PAIRING_NONCE_REPLAYED',
        'Pairing QR nonce has already been consumed (replay blocked)',
      );
    }
    final pending = _pending.remove(nonce);
    if (pending == null) {
      throw const DomainError(
        'PAIRING_NONCE_UNKNOWN',
        'Pairing QR nonce is unknown or already expired',
      );
    }
    if (pending.offer.isExpired(now)) {
      _consumedExpiry[nonce] = pending.offer.expiresAt;
      throw const DomainError(
        'PAIRING_QR_EXPIRED',
        'Pairing QR offer has expired',
      );
    }
    _consumedExpiry[nonce] = pending.offer.expiresAt;
    return pending;
  }

  bool isConsumed(String nonce) => _consumedExpiry.containsKey(nonce);

  int get pendingCount => _pending.length;
}

/// Host-side result of completing a QR pairing handshake.
@immutable
final class HostPairingCompletion {
  final PairedPeerRecord peerRecord;
  final DerivedPairingKeys keys;
  final QrPairingCompletionResponse response;

  const HostPairingCompletion({
    required this.peerRecord,
    required this.keys,
    required this.response,
  });
}

/// Host-side QR pairing coordinator managing Ed25519 signing, ephemeral X25519
/// key generation, replay-protected nonce cache, and peer registration.
final class PairingManager {
  final DeviceIdentity localIdentity;
  final PairedPeerRegistry peerRegistry;
  final Clock clock;
  final PairingNonceCache nonceCache;

  PairingManager({
    required this.localIdentity,
    required this.peerRegistry,
    Clock? clock,
    PairingNonceCache? nonceCache,
  })  : clock = clock ?? const SystemClock(),
        nonceCache = nonceCache ?? PairingNonceCache();

  /// Generates a short-lived signed QR pairing offer bound to [boundActorId]
  /// (chosen by the host user — never mutable by the joining client!).
  Future<QrPairingOffer> createOffer({
    required String host,
    required int port,
    required String boundActorId,
    Duration ttl = const Duration(minutes: 3),
    bool useTls = false,
    List<String> capabilities = const <String>['sync-v1', 'hlc', 'hash-chain', 'media-chunk'],
  }) async {
    assertDomain(host.trim().isNotEmpty, 'INVALID_HOST', 'host is required');
    assertDomain(port > 0 && port <= 65535, 'INVALID_PORT', 'port must be 1..65535');
    assertDomain(boundActorId.trim().isNotEmpty, 'INVALID_ACTOR_ID', 'boundActorId is required');
    assertDomain(
      ttl > Duration.zero && ttl <= const Duration(minutes: 30),
      'INVALID_PAIRING_TTL',
      'Pairing offer TTL must be between 1s and 30m',
    );

    final now = clock.nowUtc();
    final expiresAt = now.add(ttl);
    final ephemeralKp = await EcdhKeyAgreement.generateEphemeralKeyPair();
    final ephemeralPubB64 = await EcdhKeyAgreement.extractPublicKeyBase64(ephemeralKp);
    final nonce = base64UrlEncode(_secureRandomBytes(18));

    final signable = QrPairingOffer.canonicalSigningString(
      host: host.trim(),
      port: port,
      deviceId: localIdentity.deviceId,
      ephemeralPubKey: ephemeralPubB64,
      identityPubKey: localIdentity.publicKeyBase64,
      nonce: nonce,
      expiresAt: expiresAt,
      useTls: useTls,
    );
    final signature = await localIdentity.signBase64(utf8.encode(signable));

    final offer = QrPairingOffer(
      host: host.trim(),
      port: port,
      deviceId: localIdentity.deviceId,
      displayName: localIdentity.displayName,
      ephemeralPubKey: ephemeralPubB64,
      identityPubKey: localIdentity.publicKeyBase64,
      nonce: nonce,
      expiresAt: expiresAt,
      signature: signature,
      useTls: useTls,
    );

    nonceCache._registerPending(
      _PendingPairingOffer(
        offer: offer,
        hostEphemeralKeyPair: ephemeralKp,
        boundActorId: boundActorId.trim(),
        capabilities: List<String>.unmodifiable(capabilities),
      ),
      nowUtc: now,
    );

    return offer;
  }

  /// Validates and completes a pairing request on the host side:
  /// 1. Checks revocation
  /// 2. Atomically consumes nonce (rejects unknown, expired, replayed)
  /// 3. Verifies client's Ed25519 signature over the pairing transcript
  /// 4. Performs X25519 ECDH + HKDF-SHA256 key agreement
  /// 5. Registers peer in [peerRegistry] bound to host-chosen `boundActorId`
  /// 6. Returns AES-256-GCM sealed session grant + confirmation MAC
  Future<HostPairingCompletion> completeOffer({
    required QrPairingCompletionRequest request,
    required int serverRevision,
    String? remoteHost,
    int? remotePort,
  }) async {
    assertDomain(
      request.clientDeviceId != localIdentity.deviceId,
      'SELF_PAIRING_REJECTED',
      'A device cannot pair with itself',
    );
    if (peerRegistry.isRevoked(request.clientDeviceId)) {
      throw DomainError(
        'DEVICE_REVOKED',
        'Device ${request.clientDeviceId} is revoked and cannot pair',
      );
    }

    final now = clock.nowUtc();
    final pending = nonceCache._consume(nonce: request.nonce, nowUtc: now);

    // Verify client's Ed25519 signature over the exact offer nonce + ephemeral keys
    final clientSignable = QrPairingCompletionRequest.canonicalSigningString(
      nonce: request.nonce,
      hostDeviceId: localIdentity.deviceId,
      hostEphemeralPubKey: pending.offer.ephemeralPubKey,
      clientDeviceId: request.clientDeviceId,
      clientEphemeralPubKey: request.clientEphemeralPubKey,
      clientIdentityPubKey: request.clientIdentityPubKey,
    );
    final sigValid = await DeviceIdentity.verifyBase64(
      message: utf8.encode(clientSignable),
      signatureBase64: request.signature,
      publicKeyBase64: request.clientIdentityPubKey,
    );
    assertDomain(
      sigValid,
      'INVALID_PAIRING_SIGNATURE',
      'Client Ed25519 pairing signature verification failed',
    );

    final keys = await EcdhKeyAgreement.deriveKeys(
      localEphemeralKeyPair: pending.hostEphemeralKeyPair,
      remoteEphemeralPubKeyBase64: request.clientEphemeralPubKey,
      nonce: request.nonce,
      hostDeviceId: localIdentity.deviceId,
      clientDeviceId: request.clientDeviceId,
      hostEphemeralPubKeyBase64: pending.offer.ephemeralPubKey,
      clientEphemeralPubKeyBase64: request.clientEphemeralPubKey,
      hostIdentityPubKeyBase64: localIdentity.publicKeyBase64,
      clientIdentityPubKeyBase64: request.clientIdentityPubKey,
    );

    final peerRecord = peerRegistry.registerPairedPeer(
      deviceId: request.clientDeviceId,
      actorId: pending.boundActorId,
      displayName: request.clientDisplayName,
      identityPublicKeyBase64: request.clientIdentityPubKey,
      authToken: keys.authToken,
      sessionMacKeyHex: keys.sessionMacKeyHex,
      pairedAtUtc: now,
      capabilities: pending.capabilities,
      host: remoteHost,
      port: remotePort,
    );

    final encryptedGrant = await E2eeSpaceCipher.encryptJson(
      spaceId: 'pair-grant:${localIdentity.deviceId}',
      eventId: request.nonce,
      plaintextJson: <String, Object?>{
        'sessionToken': keys.authToken,
        'boundActorId': pending.boundActorId,
        'hostDeviceId': localIdentity.deviceId,
        'clientDeviceId': request.clientDeviceId,
        'pairedAtIso': now.toIso8601String(),
      },
      keyBytes: keys.grantKeyBytes,
    );

    final response = QrPairingCompletionResponse(
      hostDeviceId: localIdentity.deviceId,
      hostDisplayName: localIdentity.displayName,
      hostIdentityPubKey: localIdentity.publicKeyBase64,
      confirmationMacHex: keys.confirmationMacHex,
      encryptedSessionGrant: encryptedGrant,
      serverRevision: serverRevision,
      capabilities: pending.capabilities,
    );

    return HostPairingCompletion(
      peerRecord: peerRecord,
      keys: keys,
      response: response,
    );
  }
}
