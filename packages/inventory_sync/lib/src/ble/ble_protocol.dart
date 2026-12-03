import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

/// Hardened protocol bounds protecting BLE endpoints against oversized frames,
/// memory exhaustion, gzip bombs, and half-open session DoS attacks.
@immutable
final class BleProtocolLimits {
  static const int minMtu = 20;
  static const int ble42DefaultMtu = 23;
  static const int ble5PreferredMtu = 185;
  static const int maxMtu = 512;

  final int maxFrameBytes;
  final int maxFramesPerMessage;
  final int maxPayloadBytes;
  final int maxDecompressedBytes;
  final int maxConcurrentSessions;
  final int maxRetransmitRounds;
  final Duration sessionTimeout;
  final Duration ackWaitInterval;

  const BleProtocolLimits({
    this.maxFrameBytes = maxMtu,
    this.maxFramesPerMessage = 4096,
    this.maxPayloadBytes = 256 * 1024,
    this.maxDecompressedBytes = 512 * 1024,
    this.maxConcurrentSessions = 16,
    this.maxRetransmitRounds = 8,
    this.sessionTimeout = const Duration(seconds: 15),
    this.ackWaitInterval = const Duration(milliseconds: 80),
  })  : assert(maxFrameBytes >= minMtu && maxFrameBytes <= maxMtu),
        assert(maxFramesPerMessage >= 1 && maxFramesPerMessage <= 0xFFFF),
        assert(maxPayloadBytes >= 64),
        assert(maxDecompressedBytes >= maxPayloadBytes),
        assert(maxConcurrentSessions >= 1),
        assert(maxRetransmitRounds >= 1);
}

/// Binary frame types carried inside the 14-byte BLE session header.
enum BleFrameType {
  data(0),
  ack(1),
  nack(2),
  poll(3),
  upgradeOffer(4),
  error(5);

  final int code;
  const BleFrameType(this.code);

  static BleFrameType fromCode(int code) {
    for (final value in BleFrameType.values) {
      if (value.code == code) return value;
    }
    throw DomainError('INVALID_BLE_FRAME_TYPE', 'Unknown BLE frame type code: $code');
  }
}

/// Bitmask flags embedded in the BLE session frame header.
abstract final class BleFrameFlags {
  static const int none = 0x0000;
  static const int compressedGzip = 0x0001;
  static const int encryptedAead = 0x0002;
  static const int wifiCapable = 0x0004;
  static const int endOfBurst = 0x0008;
  static const int responseDirection = 0x0010;
}

/// Direction tag cryptographically bound into BLE AEAD subkeys and MACs
/// to prevent reflection attacks.
enum BleCipherDirection {
  initiatorToResponder(0x01),
  responderToInitiator(0x02);

  final int byteValue;
  const BleCipherDirection(this.byteValue);
}

/// Compact 24-byte BLE advertisement beacon fitting inside BLE 4.2 legacy
/// 31-byte advertising packets while advertising causal HLC state and Wi-Fi
/// LAN upgrade hints.
///
/// Binary layout (24 bytes, big-endian):
/// - `[0..1]`   magic `0x49 0x4F` ("IO")
/// - `[2]`      `protocolVersion` (uint8)
/// - `[3]`      flags (`bit0 = wifiCapable`, `bit1 = hasSsidHash`)
/// - `[4..11]`  `deviceIdHash` (first 8 bytes of SHA-256(deviceId))
/// - `[12..17]` `hlcPhysicalMs` (48-bit unsigned big-endian)
/// - `[18..19]` `hlcLogical` (16-bit unsigned big-endian)
/// - `[20..23]` `ssidHashHint` (first 4 bytes of SHA-256(normalizedSsid))
@immutable
final class BleBeacon {
  static const int compactByteLength = 24;
  static const int currentProtocolVersion = 1;
  static const String defaultServiceUuid = '7a9e0001-494f-5359-4e43-000000000001';
  static const int _magic0 = 0x49;
  static const int _magic1 = 0x4F;
  static const int _flagWifiCapable = 0x01;
  static const int _flagHasSsidHash = 0x02;

  final String serviceUuid;
  final Uint8List deviceIdHash;
  final int hlcPhysicalMsHint;
  final int hlcLogicalHint;
  final bool wifiCapable;
  final Uint8List ssidHashHint;
  final int protocolVersion;

  BleBeacon({
    this.serviceUuid = defaultServiceUuid,
    required Uint8List deviceIdHash,
    required this.hlcPhysicalMsHint,
    this.hlcLogicalHint = 0,
    required this.wifiCapable,
    Uint8List? ssidHashHint,
    this.protocolVersion = currentProtocolVersion,
  })  : deviceIdHash = Uint8List.fromList(deviceIdHash),
        ssidHashHint = Uint8List.fromList(ssidHashHint ?? Uint8List(4)) {
    assertDomain(
      this.deviceIdHash.length == 8,
      'INVALID_BLE_BEACON',
      'BLE beacon deviceIdHash must be 8 bytes (got ${this.deviceIdHash.length})',
    );
    assertDomain(
      this.ssidHashHint.length == 4,
      'INVALID_BLE_BEACON',
      'BLE beacon ssidHashHint must be 4 bytes (got ${this.ssidHashHint.length})',
    );
    assertDomain(
      hlcPhysicalMsHint >= 0 && hlcPhysicalMsHint <= 0xFFFFFFFFFFFF,
      'INVALID_BLE_BEACON',
      'BLE beacon hlcPhysicalMsHint out of 48-bit range',
    );
    assertDomain(
      hlcLogicalHint >= 0 && hlcLogicalHint <= 0xFFFF,
      'INVALID_BLE_BEACON',
      'BLE beacon hlcLogicalHint out of 16-bit range',
    );
    assertDomain(
      protocolVersion >= 1 && protocolVersion <= 255,
      'INVALID_BLE_BEACON',
      'BLE beacon protocolVersion out of uint8 range',
    );
  }

  /// Packs `(hlcPhysicalMsHint, hlcLogicalHint)` into a comparable 64-bit hint.
  int get hlcHint => (hlcPhysicalMsHint << 16) | (hlcLogicalHint & 0xFFFF);

  String get deviceIdHashHex => _bytesToHex(deviceIdHash);

  String get ssidHashHintHex => _bytesToHex(ssidHashHint);

  bool get hasSsidHash => ssidHashHint.any((b) => b != 0);

  factory BleBeacon.fromDevice({
    String serviceUuid = defaultServiceUuid,
    required String deviceId,
    required Hlc hlc,
    bool wifiCapable = false,
    String? wifiSsid,
    int protocolVersion = currentProtocolVersion,
  }) {
    return BleBeacon(
      serviceUuid: serviceUuid,
      deviceIdHash: hashDeviceId(deviceId),
      hlcPhysicalMsHint: hlc.physicalMs & 0xFFFFFFFFFFFF,
      hlcLogicalHint: hlc.logical & 0xFFFF,
      wifiCapable: wifiCapable,
      ssidHashHint: wifiSsid == null || wifiSsid.trim().isEmpty
          ? Uint8List(4)
          : hashSsid(wifiSsid),
      protocolVersion: protocolVersion,
    );
  }

  static Uint8List hashDeviceId(String deviceId) {
    final trimmed = deviceId.trim();
    assertDomain(trimmed.isNotEmpty, 'INVALID_DEVICE_ID', 'deviceId must be non-empty');
    final digest = crypto.sha256.convert(utf8.encode('io-ble-dev-v1:$trimmed')).bytes;
    return Uint8List.fromList(digest.sublist(0, 8));
  }

  static Uint8List hashSsid(String ssid) {
    final normalized = ssid.trim();
    if (normalized.isEmpty) return Uint8List(4);
    final digest = crypto.sha256.convert(utf8.encode('io-ble-ssid-v1:$normalized')).bytes;
    return Uint8List.fromList(digest.sublist(0, 4));
  }

  static String hashSsidHex(String ssid) => _bytesToHex(hashSsid(ssid));

  bool matchesDeviceId(String deviceId) =>
      _constantTimeEquals(deviceIdHash, hashDeviceId(deviceId));

  bool matchesSsid(String? localWifiSsid) {
    if (!wifiCapable || !hasSsidHash) return false;
    if (localWifiSsid == null || localWifiSsid.trim().isEmpty) return false;
    return _constantTimeEquals(ssidHashHint, hashSsid(localWifiSsid));
  }

  Uint8List encodeCompactBytes() {
    final out = Uint8List(compactByteLength);
    final bd = ByteData.sublistView(out);
    out[0] = _magic0;
    out[1] = _magic1;
    out[2] = protocolVersion & 0xFF;
    var flags = 0;
    if (wifiCapable) flags |= _flagWifiCapable;
    if (hasSsidHash) flags |= _flagHasSsidHash;
    out[3] = flags;
    out.setRange(4, 12, deviceIdHash);
    // 48-bit big-endian physicalMs
    out[12] = (hlcPhysicalMsHint >> 40) & 0xFF;
    out[13] = (hlcPhysicalMsHint >> 32) & 0xFF;
    out[14] = (hlcPhysicalMsHint >> 24) & 0xFF;
    out[15] = (hlcPhysicalMsHint >> 16) & 0xFF;
    out[16] = (hlcPhysicalMsHint >> 8) & 0xFF;
    out[17] = hlcPhysicalMsHint & 0xFF;
    bd.setUint16(18, hlcLogicalHint & 0xFFFF, Endian.big);
    out.setRange(20, 24, ssidHashHint);
    return out;
  }

  static BleBeacon decodeCompactBytes(
    Uint8List bytes, {
    String serviceUuid = defaultServiceUuid,
  }) {
    assertDomain(
      bytes.length == compactByteLength,
      'INVALID_BLE_BEACON',
      'Expected $compactByteLength-byte BLE beacon, got ${bytes.length}',
    );
    assertDomain(
      bytes[0] == _magic0 && bytes[1] == _magic1,
      'INVALID_BLE_BEACON',
      'Invalid BLE beacon magic',
    );
    final version = bytes[2];
    assertDomain(
      version == currentProtocolVersion,
      'UNSUPPORTED_BLE_VERSION',
      'Unsupported BLE beacon protocolVersion: $version',
    );
    final flags = bytes[3];
    final wifiCapable = (flags & _flagWifiCapable) != 0;
    final hasSsid = (flags & _flagHasSsidHash) != 0;
    final deviceHash = Uint8List.fromList(bytes.sublist(4, 12));
    final physMs = (bytes[12] << 40) |
        (bytes[13] << 32) |
        (bytes[14] << 24) |
        (bytes[15] << 16) |
        (bytes[16] << 8) |
        bytes[17];
    final bd = ByteData.sublistView(bytes);
    final logical = bd.getUint16(18, Endian.big);
    final ssidHash = hasSsid ? Uint8List.fromList(bytes.sublist(20, 24)) : Uint8List(4);
    return BleBeacon(
      serviceUuid: serviceUuid,
      deviceIdHash: deviceHash,
      hlcPhysicalMsHint: physMs,
      hlcLogicalHint: logical,
      wifiCapable: wifiCapable,
      ssidHashHint: ssidHash,
      protocolVersion: version,
    );
  }
}

/// Decoded single BLE GATT frame from [BleSessionCodec].
@immutable
final class BleDecodedFrame {
  final int version;
  final BleFrameType type;
  final int sessionId;
  final int seq;
  final int totalFrames;
  final int flags;
  final Uint8List payload;
  final int crc16;

  const BleDecodedFrame({
    required this.version,
    required this.type,
    required this.sessionId,
    required this.seq,
    required this.totalFrames,
    required this.flags,
    required this.payload,
    required this.crc16,
  });

  bool get isEndOfBurst => (flags & BleFrameFlags.endOfBurst) != 0;
  bool get isCompressed => (flags & BleFrameFlags.compressedGzip) != 0;
  bool get isEncrypted => (flags & BleFrameFlags.encryptedAead) != 0;
  bool get isResponse => (flags & BleFrameFlags.responseDirection) != 0;
}

/// Hardened MTU-negotiated (20..512 bytes) binary frame codec with CRC-16-CCITT,
/// selective NACK/ACK/POLL control frames, and strict DoS size caps.
///
/// 14-byte header (big-endian):
/// - `[0]`      magic `0x49` ("I")
/// - `[1]`      `(version << 4) | (frameType & 0x0F)`
/// - `[2..3]`   `sessionId` (uint16)
/// - `[4..5]`   `seq` (uint16)
/// - `[6..7]`   `totalFrames` (uint16)
/// - `[8..9]`   `flags` (uint16)
/// - `[10..11]` `payloadLen` (uint16)
/// - `[12..13]` `crc16-ccitt` (uint16 over `header[0..11]` + `payload`)
final class BleSessionCodec {
  static const int headerBytes = 14;
  static const int protocolVersion = 1;
  static const int _magic = 0x49;

  final int mtu;
  final BleProtocolLimits limits;

  BleSessionCodec({
    this.mtu = BleProtocolLimits.ble5PreferredMtu,
    this.limits = const BleProtocolLimits(),
  }) {
    assertDomain(
      mtu >= BleProtocolLimits.minMtu && mtu <= limits.maxFrameBytes,
      'INVALID_BLE_MTU',
      'BLE MTU must be between ${BleProtocolLimits.minMtu} and ${limits.maxFrameBytes} (got $mtu)',
    );
  }

  int get maxChunkPayloadBytes => mtu - headerBytes;

  /// Encodes a payload into MTU-sized DATA frames. Marks the final frame with
  /// [BleFrameFlags.endOfBurst].
  List<Uint8List> encodeDataFrames({
    required int sessionId,
    required Uint8List payload,
    int flags = BleFrameFlags.none,
  }) {
    assertDomain(
      payload.length <= limits.maxPayloadBytes,
      'BLE_PAYLOAD_LIMIT_EXCEEDED',
      'Payload (${payload.length} bytes) exceeds maxPayloadBytes (${limits.maxPayloadBytes})',
    );
    final chunkSize = maxChunkPayloadBytes;
    final totalFrames =
        payload.isEmpty ? 1 : (payload.length + chunkSize - 1) ~/ chunkSize;
    assertDomain(
      totalFrames <= limits.maxFramesPerMessage,
      'BLE_FRAME_LIMIT_EXCEEDED',
      'Frame count ($totalFrames) exceeds maxFramesPerMessage (${limits.maxFramesPerMessage})',
    );

    final out = <Uint8List>[];
    for (var seq = 0; seq < totalFrames; seq++) {
      final start = seq * chunkSize;
      final end = math.min(start + chunkSize, payload.length);
      final slice = payload.sublist(start, end);
      final frameFlags = seq == totalFrames - 1
          ? (flags | BleFrameFlags.endOfBurst)
          : (flags & ~BleFrameFlags.endOfBurst);
      out.add(_encodeSingleFrame(
        type: BleFrameType.data,
        sessionId: sessionId,
        seq: seq,
        totalFrames: totalFrames,
        flags: frameFlags,
        payload: slice,
      ));
    }
    return List<Uint8List>.unmodifiable(out);
  }

  /// Marks an already-encoded DATA frame with [BleFrameFlags.endOfBurst] and
  /// recomputes its CRC-16 (used when retransmitting selective NACK slices).
  Uint8List withEndOfBurst(Uint8List frame, {required bool endOfBurst}) {
    final decoded = decodeFrame(frame);
    final nextFlags = endOfBurst
        ? (decoded.flags | BleFrameFlags.endOfBurst)
        : (decoded.flags & ~BleFrameFlags.endOfBurst);
    return _encodeSingleFrame(
      type: decoded.type,
      sessionId: decoded.sessionId,
      seq: decoded.seq,
      totalFrames: decoded.totalFrames,
      flags: nextFlags,
      payload: decoded.payload,
    );
  }

  Uint8List encodeAck({
    required int sessionId,
    required int totalFrames,
    int flags = BleFrameFlags.none,
  }) {
    final payload = Uint8List(2);
    ByteData.sublistView(payload).setUint16(0, totalFrames & 0xFFFF, Endian.big);
    return _encodeSingleFrame(
      type: BleFrameType.ack,
      sessionId: sessionId,
      seq: 0,
      totalFrames: totalFrames,
      flags: flags,
      payload: payload,
    );
  }

  /// Encodes a selective NACK requesting retransmission of [missingSeqs],
  /// automatically chunked so every NACK frame respects [mtu].
  List<Uint8List> encodeNack({
    required int sessionId,
    required List<int> missingSeqs,
    int flags = BleFrameFlags.none,
  }) {
    assertDomain(missingSeqs.isNotEmpty, 'EMPTY_BLE_NACK', 'NACK requires >= 1 missing seq');
    final perFrame = math.max(1, maxChunkPayloadBytes ~/ 2);
    final nackFrames = <Uint8List>[];
    final totalNacks = (missingSeqs.length + perFrame - 1) ~/ perFrame;
    for (var idx = 0; idx < totalNacks; idx++) {
      final start = idx * perFrame;
      final end = math.min(start + perFrame, missingSeqs.length);
      final slice = missingSeqs.sublist(start, end);
      final payload = Uint8List(slice.length * 2);
      final bd = ByteData.sublistView(payload);
      for (var i = 0; i < slice.length; i++) {
        bd.setUint16(i * 2, slice[i] & 0xFFFF, Endian.big);
      }
      nackFrames.add(_encodeSingleFrame(
        type: BleFrameType.nack,
        sessionId: sessionId,
        seq: idx,
        totalFrames: totalNacks,
        flags: flags,
        payload: payload,
      ));
    }
    return List<Uint8List>.unmodifiable(nackFrames);
  }

  Uint8List encodePoll({
    required int sessionId,
    required int totalFrames,
    int flags = BleFrameFlags.none,
  }) {
    return _encodeSingleFrame(
      type: BleFrameType.poll,
      sessionId: sessionId,
      seq: 0,
      totalFrames: totalFrames,
      flags: flags,
      payload: Uint8List(0),
    );
  }

  static List<int> parseNackSequences(BleDecodedFrame frame) {
    assertDomain(
      frame.type == BleFrameType.nack,
      'INVALID_BLE_FRAME_TYPE',
      'Expected NACK frame',
    );
    assertDomain(
      frame.payload.isNotEmpty && frame.payload.length.isEven,
      'INVALID_BLE_NACK',
      'Malformed NACK payload length (${frame.payload.length})',
    );
    final bd = ByteData.sublistView(frame.payload);
    final count = frame.payload.length ~/ 2;
    return List<int>.generate(count, (i) => bd.getUint16(i * 2, Endian.big), growable: false);
  }

  BleDecodedFrame decodeFrame(Uint8List raw, {int? maxAllowedFrameBytes}) {
    final cap = math.min(maxAllowedFrameBytes ?? mtu, limits.maxFrameBytes);
    assertDomain(
      raw.length <= cap,
      'BLE_FRAME_OVERSIZED',
      'BLE frame (${raw.length} bytes) exceeds allowed MTU/maxFrameBytes ($cap)',
    );
    assertDomain(
      raw.length >= headerBytes,
      'TRUNCATED_BLE_FRAME',
      'BLE frame shorter than $headerBytes-byte header (got ${raw.length})',
    );
    assertDomain(raw[0] == _magic, 'INVALID_BLE_MAGIC', 'Invalid BLE session magic');
    final version = (raw[1] >> 4) & 0x0F;
    assertDomain(
      version == protocolVersion,
      'UNSUPPORTED_BLE_VERSION',
      'Unsupported BLE session version: $version',
    );
    final type = BleFrameType.fromCode(raw[1] & 0x0F);
    final bd = ByteData.sublistView(raw);
    final sessionId = bd.getUint16(2, Endian.big);
    final seq = bd.getUint16(4, Endian.big);
    final totalFrames = bd.getUint16(6, Endian.big);
    final flags = bd.getUint16(8, Endian.big);
    final payloadLen = bd.getUint16(10, Endian.big);
    final crc16 = bd.getUint16(12, Endian.big);

    assertDomain(
      raw.length == headerBytes + payloadLen,
      'BLE_LENGTH_MISMATCH',
      'BLE frame length mismatch: expected ${headerBytes + payloadLen}, got ${raw.length}',
    );

    final payload = raw.sublist(headerBytes);
    final computedCrc = crc16Ccitt(raw.sublist(0, 12), payload);
    assertDomain(
      crc16 == computedCrc,
      'BLE_CRC_MISMATCH',
      'BLE frame CRC-16 verification failed (session=$sessionId seq=$seq)',
    );

    if (type == BleFrameType.data) {
      assertDomain(
        totalFrames >= 1 && totalFrames <= limits.maxFramesPerMessage,
        'BLE_FRAME_LIMIT_EXCEEDED',
        'BLE totalFrames ($totalFrames) exceeds allowed limit (${limits.maxFramesPerMessage})',
      );
      assertDomain(
        seq < totalFrames,
        'BLE_INVALID_SEQUENCE',
        'BLE seq ($seq) >= totalFrames ($totalFrames)',
      );
    }

    return BleDecodedFrame(
      version: version,
      type: type,
      sessionId: sessionId,
      seq: seq,
      totalFrames: totalFrames,
      flags: flags,
      payload: payload,
      crc16: crc16,
    );
  }

  Uint8List _encodeSingleFrame({
    required BleFrameType type,
    required int sessionId,
    required int seq,
    required int totalFrames,
    required int flags,
    required Uint8List payload,
  }) {
    final totalLen = headerBytes + payload.length;
    assertDomain(
      totalLen <= mtu && totalLen <= limits.maxFrameBytes,
      'BLE_FRAME_OVERSIZED',
      'Encoded BLE frame ($totalLen bytes) exceeds MTU ($mtu)',
    );
    final out = Uint8List(totalLen);
    final bd = ByteData.sublistView(out);
    out[0] = _magic;
    out[1] = ((protocolVersion & 0x0F) << 4) | (type.code & 0x0F);
    bd.setUint16(2, sessionId & 0xFFFF, Endian.big);
    bd.setUint16(4, seq & 0xFFFF, Endian.big);
    bd.setUint16(6, totalFrames & 0xFFFF, Endian.big);
    bd.setUint16(8, flags & 0xFFFF, Endian.big);
    bd.setUint16(10, payload.length & 0xFFFF, Endian.big);
    if (payload.isNotEmpty) {
      out.setRange(headerBytes, totalLen, payload);
    }
    final crc = crc16Ccitt(out.sublist(0, 12), payload);
    bd.setUint16(12, crc, Endian.big);
    return out;
  }

  /// Standard CRC-16-CCITT (polynomial 0x1021, initial value 0xFFFF).
  static int crc16Ccitt(Uint8List headerPrefix, Uint8List payload) {
    var crc = 0xFFFF;
    void feed(Uint8List bytes) {
      for (final b in bytes) {
        crc ^= (b << 8);
        for (var i = 0; i < 8; i++) {
          if ((crc & 0x8000) != 0) {
            crc = ((crc << 1) ^ 0x1021) & 0xFFFF;
          } else {
            crc = (crc << 1) & 0xFFFF;
          }
        }
      }
    }

    feed(headerPrefix);
    feed(payload);
    return crc;
  }
}

/// Gzip compression helper for compact BLE delta batches with strict
/// decompression bomb protection.
abstract final class BleCompression {
  static ({Uint8List bytes, bool compressed}) compress(Uint8List raw) {
    if (raw.isEmpty) {
      return (bytes: raw, compressed: false);
    }
    final encoded = Uint8List.fromList(gzip.encode(raw));
    if (encoded.length < raw.length) {
      return (bytes: encoded, compressed: true);
    }
    return (bytes: raw, compressed: false);
  }

  static Uint8List decompress(
    Uint8List compressed, {
    required int maxDecompressedBytes,
  }) {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    final outSink = _BoundedByteSink(
      maxBytes: maxDecompressedBytes,
      onChunk: (chunk) {
        total += chunk.length;
        if (total > maxDecompressedBytes) {
          throw DomainError(
            'BLE_DECOMPRESSED_LIMIT_EXCEEDED',
            'Decompressed BLE payload exceeds limit ($maxDecompressedBytes bytes)',
          );
        }
        builder.add(chunk);
      },
    );
    try {
      final inputSink = gzip.decoder.startChunkedConversion(outSink);
      const step = 4096;
      for (var i = 0; i < compressed.length; i += step) {
        final end = math.min(i + step, compressed.length);
        inputSink.add(compressed.sublist(i, end));
      }
      inputSink.close();
      return builder.takeBytes();
    } on DomainError {
      rethrow;
    } catch (err) {
      throw DomainError(
        'BLE_DECOMPRESS_FAILED',
        'Invalid gzip BLE payload: $err',
      );
    }
  }
}

final class _BoundedByteSink implements Sink<List<int>> {
  final int maxBytes;
  final void Function(List<int> chunk) onChunk;

  _BoundedByteSink({required this.maxBytes, required this.onChunk});

  @override
  void add(List<int> data) => onChunk(data);

  @override
  void close() {}
}

/// Completed payload reassembled from a BLE session.
@immutable
final class BleReassembledMessage {
  final int sessionId;
  final int totalFrames;
  final int flags;
  final Uint8List payload;

  const BleReassembledMessage({
    required this.sessionId,
    required this.totalFrames,
    required this.flags,
    required this.payload,
  });

  bool get isCompressed => (flags & BleFrameFlags.compressedGzip) != 0;
  bool get isEncrypted => (flags & BleFrameFlags.encryptedAead) != 0;
}

final class _InboundSessionBuffer {
  final int sessionId;
  final int totalFrames;
  final int baseFlags;
  final DateTime createdAt;
  DateTime lastActivityAt;
  final Map<int, Uint8List> chunks = <int, Uint8List>{};
  int accumulatedBytes = 0;

  _InboundSessionBuffer({
    required this.sessionId,
    required this.totalFrames,
    required this.baseFlags,
    required this.createdAt,
  }) : lastActivityAt = createdAt;

  bool get isComplete => chunks.length == totalFrames;
}

/// Stateful out-of-order, duplicate-tolerant BLE frame reassembler with
/// DoS caps and session timeout eviction.
final class BleSessionReassembler {
  final BleProtocolLimits limits;
  final DateTime Function() _nowUtc;
  final Map<int, _InboundSessionBuffer> _sessions = <int, _InboundSessionBuffer>{};

  BleSessionReassembler({
    this.limits = const BleProtocolLimits(),
    DateTime Function()? nowUtc,
  }) : _nowUtc = nowUtc ?? (() => DateTime.now().toUtc());

  int get activeSessionCount {
    pruneExpired();
    return _sessions.length;
  }

  /// Evicts sessions that have been idle longer than [BleProtocolLimits.sessionTimeout].
  List<int> pruneExpired() {
    final now = _nowUtc();
    final expired = <int>[];
    for (final entry in _sessions.entries) {
      if (now.difference(entry.value.lastActivityAt) > limits.sessionTimeout) {
        expired.add(entry.key);
      }
    }
    for (final id in expired) {
      _sessions.remove(id);
    }
    return expired;
  }

  /// Ingests one validated DATA frame. Returns `true` if the session is now complete.
  bool ingest(BleDecodedFrame frame) {
    assertDomain(
      frame.type == BleFrameType.data,
      'INVALID_BLE_FRAME_TYPE',
      'BleSessionReassembler only ingests DATA frames',
    );
    pruneExpired();
    final now = _nowUtc();

    final existing = _sessions[frame.sessionId];
    if (existing == null) {
      assertDomain(
        _sessions.length < limits.maxConcurrentSessions,
        'BLE_SESSION_LIMIT_EXCEEDED',
        'Active BLE reassembly sessions reached limit (${limits.maxConcurrentSessions})',
      );
      final maskedFlags = frame.flags & ~BleFrameFlags.endOfBurst;
      final buf = _InboundSessionBuffer(
        sessionId: frame.sessionId,
        totalFrames: frame.totalFrames,
        baseFlags: maskedFlags,
        createdAt: now,
      );
      assertDomain(
        frame.payload.length <= limits.maxPayloadBytes,
        'BLE_PAYLOAD_LIMIT_EXCEEDED',
        'BLE payload exceeds maxPayloadBytes (${limits.maxPayloadBytes})',
      );
      buf.chunks[frame.seq] = frame.payload;
      buf.accumulatedBytes = frame.payload.length;
      _sessions[frame.sessionId] = buf;
      return buf.isComplete;
    }

    assertDomain(
      existing.totalFrames == frame.totalFrames,
      'BLE_TOTAL_MISMATCH',
      'Inconsistent totalFrames for session ${frame.sessionId}: '
          'expected ${existing.totalFrames}, got ${frame.totalFrames}',
    );
    final maskedFlags = frame.flags & ~BleFrameFlags.endOfBurst;
    assertDomain(
      existing.baseFlags == maskedFlags,
      'BLE_FLAGS_MISMATCH',
      'Inconsistent frame flags for session ${frame.sessionId}: '
          'expected 0x${existing.baseFlags.toRadixString(16)}, '
          'got 0x${maskedFlags.toRadixString(16)}',
    );
    existing.lastActivityAt = now;

    // Idempotently ignore duplicate frames already stored.
    if (existing.chunks.containsKey(frame.seq)) {
      return existing.isComplete;
    }

    final projected = existing.accumulatedBytes + frame.payload.length;
    assertDomain(
      projected <= limits.maxPayloadBytes,
      'BLE_PAYLOAD_LIMIT_EXCEEDED',
      'Accumulated BLE payload ($projected bytes) exceeds maxPayloadBytes (${limits.maxPayloadBytes})',
    );
    existing.chunks[frame.seq] = frame.payload;
    existing.accumulatedBytes = projected;
    return existing.isComplete;
  }

  bool hasSession(int sessionId) {
    pruneExpired();
    return _sessions.containsKey(sessionId);
  }

  bool isComplete(int sessionId) {
    pruneExpired();
    return _sessions[sessionId]?.isComplete ?? false;
  }

  /// Returns missing `seq` indices in ascending order for selective NACK.
  List<int> missingSequences(int sessionId, {int? expectedTotalFrames}) {
    pruneExpired();
    final buf = _sessions[sessionId];
    if (buf == null) {
      if (expectedTotalFrames == null || expectedTotalFrames <= 0) {
        return const <int>[];
      }
      final capped = math.min(expectedTotalFrames, limits.maxFramesPerMessage);
      return List<int>.generate(capped, (i) => i, growable: false);
    }
    final missing = <int>[];
    for (var seq = 0; seq < buf.totalFrames; seq++) {
      if (!buf.chunks.containsKey(seq)) {
        missing.add(seq);
      }
    }
    return List<int>.unmodifiable(missing);
  }

  BleReassembledMessage takeCompleteMessage(int sessionId) {
    pruneExpired();
    final buf = _sessions[sessionId];
    assertDomain(
      buf != null && buf.isComplete,
      'INCOMPLETE_BLE_MESSAGE',
      'BLE session $sessionId is incomplete or expired',
    );
    _sessions.remove(sessionId);
    final builder = BytesBuilder(copy: false);
    for (var seq = 0; seq < buf!.totalFrames; seq++) {
      builder.add(buf.chunks[seq]!);
    }
    return BleReassembledMessage(
      sessionId: buf.sessionId,
      totalFrames: buf.totalFrames,
      flags: buf.baseFlags,
      payload: builder.takeBytes(),
    );
  }

  void discardSession(int sessionId) {
    _sessions.remove(sessionId);
  }
}

final class _ReplaySessionState {
  int highestCounter;
  bool retired;
  DateTime lastSeenAt;

  _ReplaySessionState({
    required this.highestCounter,
    required this.retired,
    required this.lastSeenAt,
  });
}

/// Cross-session and intra-session BLE replay guard tracking `(peer, direction,
/// sessionNonce)` monotonic counters and retired session nonces.
final class BleReplayGuard {
  final int maxTrackedSessions;
  final DateTime Function() _nowUtc;
  final Map<String, _ReplaySessionState> _states = <String, _ReplaySessionState>{};

  BleReplayGuard({
    this.maxTrackedSessions = 4096,
    DateTime Function()? nowUtc,
  }) : _nowUtc = nowUtc ?? (() => DateTime.now().toUtc());

  String _key(String peerDeviceId, BleCipherDirection direction, Uint8List sessionNonce) =>
      '$peerDeviceId|${direction.byteValue}|${_bytesToHex(sessionNonce)}';

  /// Verifies that `(peerDeviceId, direction, sessionNonce, counter)` has never
  /// been accepted before and that `sessionNonce` has not been retired.
  void checkAndRecord({
    required String peerDeviceId,
    required BleCipherDirection direction,
    required Uint8List sessionNonce,
    required int counter,
  }) {
    assertDomain(counter >= 1, 'BLE_REPLAY_DETECTED', 'BLE counter must be >= 1');
    final key = _key(peerDeviceId, direction, sessionNonce);
    final existing = _states[key];
    if (existing != null) {
      if (existing.retired) {
        throw const DomainError(
          'BLE_SESSION_REPLAY_DETECTED',
          'Replayed BLE message from a retired session nonce',
        );
      }
      if (counter <= existing.highestCounter) {
        throw DomainError(
          'BLE_REPLAY_DETECTED',
          'Replayed or out-of-order BLE counter ($counter <= ${existing.highestCounter})',
        );
      }
      existing.highestCounter = counter;
      existing.lastSeenAt = _nowUtc();
      return;
    }

    if (_states.length >= maxTrackedSessions) {
      // Evict oldest entry (keeping map bounded).
      String? oldestKey;
      DateTime? oldestTime;
      for (final entry in _states.entries) {
        if (oldestTime == null || entry.value.lastSeenAt.isBefore(oldestTime)) {
          oldestTime = entry.value.lastSeenAt;
          oldestKey = entry.key;
        }
      }
      if (oldestKey != null) {
        _states.remove(oldestKey);
      }
    }

    _states[key] = _ReplaySessionState(
      highestCounter: counter,
      retired: false,
      lastSeenAt: _nowUtc(),
    );
  }

  /// Marks a session nonce as retired so future frames reusing it are rejected
  /// even with higher counter values.
  void retireSession({
    required String peerDeviceId,
    required BleCipherDirection direction,
    required Uint8List sessionNonce,
  }) {
    final key = _key(peerDeviceId, direction, sessionNonce);
    final existing = _states[key];
    if (existing != null) {
      existing.retired = true;
      existing.lastSeenAt = _nowUtc();
    } else {
      _states[key] = _ReplaySessionState(
        highestCounter: 0,
        retired: true,
        lastSeenAt: _nowUtc(),
      );
    }
  }
}

/// Authenticated Encrypt-then-MAC cipher for BLE payloads bound to a 32-byte
/// paired shared key, random 16-byte session nonce, random 12-byte message
/// nonce, direction byte, AAD, and strictly monotonic 64-bit counter.
///
/// Ciphertext wire layout (72-byte envelope + ciphertext):
/// - `[0]`      version (`1`)
/// - `[1]`      direction (`0x01` initiator->responder, `0x02` responder->initiator)
/// - `[2..3]`   `sessionId` (uint16 BE)
/// - `[4..19]`  `sessionNonce` (16 bytes)
/// - `[20..27]` `counter` (uint64 BE)
/// - `[28..39]` `msgNonce` (12 bytes)
/// - `[40..71]` `macTag` (32-byte HMAC-SHA256)
/// - `[72..]`   `ciphertext` (HMAC-SHA256-CTR keystream XOR plaintext)
final class BleSecureChannel {
  static const int envelopeHeaderBytes = 72;
  static const int sharedKeyBytes = 32;
  static const int sessionNonceBytes = 16;
  static const int msgNonceBytes = 12;
  static const int macTagBytes = 32;
  static const int cipherVersion = 1;

  final Uint8List _sharedKey;
  final String localDeviceId;
  final String remoteDeviceId;
  final BleCipherDirection outboundDirection;
  final BleCipherDirection inboundDirection;
  final Uint8List outboundSessionNonce;
  final BleReplayGuard replayGuard;
  final math.Random _random;

  int _outboundCounter = 0;
  Uint8List? _lastInboundSessionNonce;

  BleSecureChannel({
    required Uint8List sharedKey,
    required this.localDeviceId,
    required this.remoteDeviceId,
    required bool isInitiator,
    Uint8List? outboundSessionNonce,
    BleReplayGuard? replayGuard,
    math.Random? random,
  })  : _sharedKey = Uint8List.fromList(sharedKey),
        outboundDirection = isInitiator
            ? BleCipherDirection.initiatorToResponder
            : BleCipherDirection.responderToInitiator,
        inboundDirection = isInitiator
            ? BleCipherDirection.responderToInitiator
            : BleCipherDirection.initiatorToResponder,
        replayGuard = replayGuard ?? BleReplayGuard(),
        _random = random ?? math.Random.secure(),
        outboundSessionNonce = Uint8List.fromList(
          outboundSessionNonce ?? _randomBytes(random ?? math.Random.secure(), sessionNonceBytes),
        ) {
    assertDomain(
      _sharedKey.length == sharedKeyBytes,
      'INVALID_BLE_KEY',
      'BLE sharedKey must be $sharedKeyBytes bytes (got ${_sharedKey.length})',
    );
    assertDomain(
      this.outboundSessionNonce.length == sessionNonceBytes,
      'INVALID_BLE_NONCE',
      'BLE sessionNonce must be $sessionNonceBytes bytes',
    );
    assertDomain(
      localDeviceId.trim().isNotEmpty && remoteDeviceId.trim().isNotEmpty,
      'INVALID_DEVICE_ID',
      'localDeviceId and remoteDeviceId are required',
    );
  }

  /// Convenience key derivation helper for deriving a 32-byte paired BLE key
  /// from a shared secret string (e.g., QR ECDH derived key hex).
  static Uint8List deriveSharedKey(String sharedSecret, {String context = 'inventoryos-ble-v1'}) {
    final hmac = crypto.Hmac(crypto.sha256, utf8.encode(context));
    return Uint8List.fromList(hmac.convert(utf8.encode(sharedSecret)).bytes);
  }

  int get outboundCounter => _outboundCounter;

  /// Seals [plaintext] under Encrypt-then-MAC bound to [sessionId], [aad],
  /// [outboundDirection], [outboundSessionNonce], and an incremented monotonic counter.
  Uint8List seal({
    required int sessionId,
    required Uint8List plaintext,
    Uint8List? aad,
  }) {
    _outboundCounter += 1;
    final counter = _outboundCounter;
    final msgNonce = _randomBytes(_random, msgNonceBytes);
    final effectiveAad = aad ?? Uint8List(0);

    final keys = _deriveSubkeys(outboundSessionNonce, outboundDirection);
    final ciphertext = _xorKeystream(
      encKey: keys.encKey,
      msgNonce: msgNonce,
      counter: counter,
      input: plaintext,
    );
    final macTag = _computeMac(
      macKey: keys.macKey,
      direction: outboundDirection,
      sessionId: sessionId,
      sessionNonce: outboundSessionNonce,
      counter: counter,
      msgNonce: msgNonce,
      aad: effectiveAad,
      ciphertext: ciphertext,
    );

    final out = Uint8List(envelopeHeaderBytes + ciphertext.length);
    final bd = ByteData.sublistView(out);
    out[0] = cipherVersion;
    out[1] = outboundDirection.byteValue;
    bd.setUint16(2, sessionId & 0xFFFF, Endian.big);
    out.setRange(4, 20, outboundSessionNonce);
    _writeUint64Be(out, 20, counter);
    out.setRange(28, 40, msgNonce);
    out.setRange(40, 72, macTag);
    if (ciphertext.isNotEmpty) {
      out.setRange(72, out.length, ciphertext);
    }
    return out;
  }

  /// Verifies MAC, direction, sessionId, AAD, and monotonic replay state before
  /// decrypting and returning plaintext.
  Uint8List open({
    required int expectedSessionId,
    required Uint8List sealed,
    Uint8List? aad,
  }) {
    assertDomain(
      sealed.length >= envelopeHeaderBytes,
      'BLE_AUTH_FAILED',
      'Sealed BLE payload shorter than envelope header (${sealed.length})',
    );
    assertDomain(
      sealed[0] == cipherVersion,
      'BLE_AUTH_FAILED',
      'Unsupported BLE cipher version: ${sealed[0]}',
    );
    assertDomain(
      sealed[1] == inboundDirection.byteValue,
      'BLE_DIRECTION_MISMATCH',
      'BLE ciphertext direction mismatch (possible reflection attack)',
    );
    final bd = ByteData.sublistView(sealed);
    final sessionId = bd.getUint16(2, Endian.big);
    assertDomain(
      sessionId == (expectedSessionId & 0xFFFF),
      'BLE_AUTH_FAILED',
      'BLE ciphertext sessionId mismatch (expected $expectedSessionId, got $sessionId)',
    );

    final sessionNonce = Uint8List.fromList(sealed.sublist(4, 20));
    final counter = _readUint64Be(sealed, 20);
    final msgNonce = Uint8List.fromList(sealed.sublist(28, 40));
    final receivedTag = sealed.sublist(40, 72);
    final ciphertext = sealed.sublist(72);
    final effectiveAad = aad ?? Uint8List(0);

    final keys = _deriveSubkeys(sessionNonce, inboundDirection);
    final expectedTag = _computeMac(
      macKey: keys.macKey,
      direction: inboundDirection,
      sessionId: sessionId,
      sessionNonce: sessionNonce,
      counter: counter,
      msgNonce: msgNonce,
      aad: effectiveAad,
      ciphertext: ciphertext,
    );

    if (!_constantTimeEquals(receivedTag, expectedTag)) {
      throw const DomainError(
        'BLE_AUTH_FAILED',
        'BLE authenticated encryption MAC verification failed (tampered or wrong key)',
      );
    }

    // Check monotonic counter & cross-session replay AFTER verifying MAC so
    // unauthenticated garbage cannot poison replay state.
    replayGuard.checkAndRecord(
      peerDeviceId: remoteDeviceId,
      direction: inboundDirection,
      sessionNonce: sessionNonce,
      counter: counter,
    );
    _lastInboundSessionNonce = sessionNonce;

    return _xorKeystream(
      encKey: keys.encKey,
      msgNonce: msgNonce,
      counter: counter,
      input: ciphertext,
    );
  }

  /// Retires the last observed inbound session nonce so it can never be replayed
  /// on a subsequent connection.
  void close() {
    final inboundNonce = _lastInboundSessionNonce;
    if (inboundNonce != null) {
      replayGuard.retireSession(
        peerDeviceId: remoteDeviceId,
        direction: inboundDirection,
        sessionNonce: inboundNonce,
      );
    }
  }

  ({Uint8List encKey, Uint8List macKey}) _deriveSubkeys(
    Uint8List sessionNonce,
    BleCipherDirection direction,
  ) {
    final hmac = crypto.Hmac(crypto.sha256, _sharedKey);
    final encInfo = BytesBuilder(copy: false)
      ..add(utf8.encode('IO-BLE-ENC-v1|'))
      ..add(sessionNonce)
      ..addByte(direction.byteValue);
    final macInfo = BytesBuilder(copy: false)
      ..add(utf8.encode('IO-BLE-MAC-v1|'))
      ..add(sessionNonce)
      ..addByte(direction.byteValue);
    return (
      encKey: Uint8List.fromList(hmac.convert(encInfo.takeBytes()).bytes),
      macKey: Uint8List.fromList(hmac.convert(macInfo.takeBytes()).bytes),
    );
  }

  Uint8List _xorKeystream({
    required Uint8List encKey,
    required Uint8List msgNonce,
    required int counter,
    required Uint8List input,
  }) {
    if (input.isEmpty) return Uint8List(0);
    final out = Uint8List(input.length);
    final hmac = crypto.Hmac(crypto.sha256, encKey);
    final blockInput = Uint8List(msgNonceBytes + 8 + 4);
    blockInput.setRange(0, msgNonceBytes, msgNonce);
    _writeUint64Be(blockInput, msgNonceBytes, counter);
    final blockBd = ByteData.sublistView(blockInput);

    var offset = 0;
    var blockIndex = 0;
    while (offset < input.length) {
      blockBd.setUint32(msgNonceBytes + 8, blockIndex, Endian.big);
      final ks = hmac.convert(blockInput).bytes;
      final remaining = input.length - offset;
      final n = remaining < ks.length ? remaining : ks.length;
      for (var i = 0; i < n; i++) {
        out[offset + i] = input[offset + i] ^ ks[i];
      }
      offset += n;
      blockIndex += 1;
    }
    return out;
  }

  Uint8List _computeMac({
    required Uint8List macKey,
    required BleCipherDirection direction,
    required int sessionId,
    required Uint8List sessionNonce,
    required int counter,
    required Uint8List msgNonce,
    required Uint8List aad,
    required Uint8List ciphertext,
  }) {
    final macData = BytesBuilder(copy: false);
    macData.add(utf8.encode('IO-BLE-AEAD-v1'));
    macData.addByte(cipherVersion);
    macData.addByte(direction.byteValue);
    final meta = Uint8List(2 + 8 + 4 + 4);
    final bd = ByteData.sublistView(meta);
    bd.setUint16(0, sessionId & 0xFFFF, Endian.big);
    _writeUint64Be(meta, 2, counter);
    bd.setUint32(10, aad.length, Endian.big);
    bd.setUint32(14, ciphertext.length, Endian.big);
    macData.add(meta);
    macData.add(sessionNonce);
    macData.add(msgNonce);
    macData.add(aad);
    macData.add(ciphertext);

    final hmac = crypto.Hmac(crypto.sha256, macKey);
    return Uint8List.fromList(hmac.convert(macData.takeBytes()).bytes);
  }

  static Uint8List _randomBytes(math.Random rng, int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = rng.nextInt(256);
    }
    return out;
  }
}

void _writeUint64Be(Uint8List target, int offset, int value) {
  final hi = (value ~/ 0x100000000) & 0xFFFFFFFF;
  final lo = value & 0xFFFFFFFF;
  final bd = ByteData.sublistView(target);
  bd.setUint32(offset, hi, Endian.big);
  bd.setUint32(offset + 4, lo, Endian.big);
}

int _readUint64Be(Uint8List source, int offset) {
  final bd = ByteData.sublistView(source);
  final hi = bd.getUint32(offset, Endian.big);
  final lo = bd.getUint32(offset + 4, Endian.big);
  return (hi * 0x100000000) + lo;
}

bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

String _bytesToHex(Uint8List bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}
