import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import '../ble/ble_gatt_adapter.dart';
import '../ble/ble_protocol.dart';
import '../causal_sync_engine.dart';
import '../sync_transport.dart';

export '../ble/ble_gatt_adapter.dart' show WifiUpgradeOffer;

/// Platform capability metadata for BLE Mesh transport (preserved for Phase 1
/// callers; see [BlePlatformCapabilities] for full Android/iOS GATT flags).
@immutable
final class BlePlatformProfile {
  final bool supportsAndroidGattServer;
  final bool supportsIosCoreBluetooth;
  final bool supportsIosMultipeerFallback;
  final int negotiatedMtu;

  const BlePlatformProfile({
    this.supportsAndroidGattServer = true,
    this.supportsIosCoreBluetooth = true,
    this.supportsIosMultipeerFallback = true,
    this.negotiatedMtu = 185,
  });

  BlePlatformCapabilities toCapabilities() => BlePlatformCapabilities(
        supportsAndroidGattServer: supportsAndroidGattServer,
        supportsAndroidGattClient: supportsAndroidGattServer,
        supportsIosCoreBluetoothPeripheral: supportsIosCoreBluetooth,
        supportsIosCoreBluetoothCentral: supportsIosCoreBluetooth,
        supportsIosMultipeerConnectivity: supportsIosMultipeerFallback,
        preferredMtu: negotiatedMtu,
      );
}

/// Binary GATT MTU-chunked delta frame codec (12-byte header + payload slice).
/// Preserved for backwards compatibility with Phase 1 [BleLinkDriver] callers;
/// Phase 2 GATT sessions use [BleSessionCodec] with selective NACK + AEAD.
///
/// Header layout (big-endian):
/// `[0..1]` magic `0x49 0x4F` ("IO")
/// `[2..3]` messageId (uint16)
/// `[4..5]` chunkIndex (uint16)
/// `[6..7]` totalChunks (uint16)
/// `[8..9]` payloadLen (uint16)
/// `[10..11]` crc16-ccitt (uint16 over `header[0..9]` + payload)
final class BleFrameCodec {
  static const int headerBytes = 12;
  static const int minMtu = 20;
  static const int maxMtu = 512;
  static const int defaultMaxPayloadBytes = 256 * 1024;
  static const int _magic0 = 0x49;
  static const int _magic1 = 0x4F;

  final int mtu;
  final int maxPayloadBytes;

  BleFrameCodec({
    this.mtu = 185,
    this.maxPayloadBytes = defaultMaxPayloadBytes,
  }) {
    assertDomain(
      mtu >= minMtu && mtu <= maxMtu,
      'INVALID_BLE_MTU',
      'BLE MTU must be between $minMtu and $maxMtu bytes (got $mtu)',
    );
  }

  int get maxChunkPayloadBytes => mtu - headerBytes;

  List<Uint8List> encode({
    required int messageId,
    required Uint8List payload,
  }) {
    assertDomain(
      payload.length <= maxPayloadBytes,
      'BLE_PAYLOAD_LIMIT_EXCEEDED',
      'Payload (${payload.length} bytes) exceeds maxPayloadBytes ($maxPayloadBytes)',
    );
    final chunkSize = maxChunkPayloadBytes;
    final totalChunks =
        payload.isEmpty ? 1 : (payload.length + chunkSize - 1) ~/ chunkSize;
    assertDomain(
      totalChunks <= 0xFFFF,
      'BLE_PAYLOAD_TOO_LARGE',
      'Payload exceeds BLE frame count limit',
    );

    final frames = <Uint8List>[];
    for (var i = 0; i < totalChunks; i++) {
      final start = i * chunkSize;
      final end =
          (start + chunkSize > payload.length) ? payload.length : start + chunkSize;
      final slice = payload.sublist(start, end);
      final frame = Uint8List(headerBytes + slice.length);
      final bd = ByteData.sublistView(frame);
      frame[0] = _magic0;
      frame[1] = _magic1;
      bd.setUint16(2, messageId & 0xFFFF, Endian.big);
      bd.setUint16(4, i, Endian.big);
      bd.setUint16(6, totalChunks, Endian.big);
      bd.setUint16(8, slice.length, Endian.big);
      frame.setRange(headerBytes, headerBytes + slice.length, slice);
      final crc = BleSessionCodec.crc16Ccitt(frame.sublist(0, 10), slice);
      bd.setUint16(10, crc, Endian.big);
      frames.add(frame);
    }
    return List<Uint8List>.unmodifiable(frames);
  }

  Uint8List decode(List<Uint8List> frames) {
    assertDomain(
      frames.isNotEmpty,
      'EMPTY_BLE_FRAMES',
      'Cannot reassemble empty BLE frame list',
    );
    int? expectedMessageId;
    int? expectedTotal;
    final byIndex = <int, Uint8List>{};
    var accumulated = 0;

    for (final frame in frames) {
      assertDomain(
        frame.length <= mtu && frame.length <= maxMtu,
        'BLE_FRAME_OVERSIZED',
        'BLE frame (${frame.length} bytes) exceeds MTU ($mtu)',
      );
      assertDomain(
        frame.length >= headerBytes,
        'TRUNCATED_BLE_FRAME',
        'BLE frame shorter than header',
      );
      assertDomain(
        frame[0] == _magic0 && frame[1] == _magic1,
        'INVALID_BLE_MAGIC',
        'Invalid BLE frame magic',
      );
      final bd = ByteData.sublistView(frame);
      final msgId = bd.getUint16(2, Endian.big);
      final index = bd.getUint16(4, Endian.big);
      final total = bd.getUint16(6, Endian.big);
      final payloadLen = bd.getUint16(8, Endian.big);
      final crc = bd.getUint16(10, Endian.big);
      assertDomain(
        frame.length == headerBytes + payloadLen,
        'BLE_LENGTH_MISMATCH',
        'BLE frame length mismatch at chunk $index',
      );
      final slice = frame.sublist(headerBytes);
      final computedCrc = BleSessionCodec.crc16Ccitt(frame.sublist(0, 10), slice);
      assertDomain(
        crc == computedCrc,
        'BLE_CRC_MISMATCH',
        'BLE frame CRC16 verification failed at chunk $index',
      );

      expectedMessageId ??= msgId;
      expectedTotal ??= total;
      assertDomain(
        msgId == expectedMessageId,
        'BLE_MIXED_MESSAGE_ID',
        'Mixed BLE message IDs in reassembly',
      );
      assertDomain(
        total == expectedTotal,
        'BLE_TOTAL_MISMATCH',
        'Inconsistent BLE totalChunks',
      );
      if (!byIndex.containsKey(index)) {
        accumulated += slice.length;
        assertDomain(
          accumulated <= maxPayloadBytes,
          'BLE_PAYLOAD_LIMIT_EXCEEDED',
          'Reassembled BLE payload exceeds maxPayloadBytes ($maxPayloadBytes)',
        );
        byIndex[index] = slice;
      }
    }

    assertDomain(
      byIndex.length == expectedTotal,
      'INCOMPLETE_BLE_MESSAGE',
      'Expected $expectedTotal BLE chunks but received ${byIndex.length}',
    );
    final builder = BytesBuilder(copy: false);
    for (var i = 0; i < expectedTotal!; i++) {
      final chunk = byIndex[i];
      assertDomain(
        chunk != null,
        'MISSING_BLE_CHUNK',
        'Missing BLE chunk index $i',
      );
      builder.add(chunk!);
    }
    return builder.takeBytes();
  }
}

/// Hardware BLE GATT / CoreBluetooth / Multipeer link driver contract
/// (legacy Phase 1 single-exchange adapter).
abstract interface class BleLinkDriver {
  Future<List<Uint8List>> exchangeFrames(List<Uint8List> outboundFrames);
  Future<WifiUpgradeOffer?> requestWifiUpgrade({
    required String reason,
    required int estimatedBytes,
  });
  Future<void> close();
}

/// Live protocol telemetry collected by [BleReliableSessionEndpoint],
/// [BleMeshTransport], and [BleGattRpcServer].
final class BleTransportMetrics {
  int framesSent = 0;
  int framesReceived = 0;
  int nacksSent = 0;
  int nacksReceived = 0;
  int retransmittedFrames = 0;
  int crcErrorsDetected = 0;
  int oversizedFramesRejected = 0;
  int replaysRejected = 0;
  int authFailures = 0;
  int bytesRaw = 0;
  int bytesCompressed = 0;
  int sessionsCompleted = 0;
}

final class _PendingOutboundSession {
  final int sessionId;
  final List<Uint8List> frames;
  final int flags;
  final Completer<void> ackCompleter;
  int retransmitRounds = 0;
  int pollRounds = 0;
  Timer? ackTimer;
  Timer? timeoutTimer;

  _PendingOutboundSession({
    required this.sessionId,
    required this.frames,
    required this.flags,
    required this.ackCompleter,
  });

  void cancelTimers() {
    ackTimer?.cancel();
    ackTimer = null;
    timeoutTimer?.cancel();
    timeoutTimer = null;
  }
}

/// Real bidirectional reliable BLE GATT session endpoint implementing MTU
/// chunking, CRC-16 verification, duplicate/out-of-order reassembly, selective
/// NACK retransmission, ACK recovery via POLL, and strict DoS caps.
final class BleReliableSessionEndpoint {
  static const int _maxRecentAckedSessions = 64;

  final BleGattConnection connection;
  final BleProtocolLimits limits;
  final BleSessionCodec codec;
  final BleSessionReassembler reassembler;
  final BleTransportMetrics metrics;
  final bool autoAckInbound;
  final void Function(BleReassembledMessage message)? onInboundMessage;
  final void Function(DomainError error)? onProtocolError;
  final void Function()? onClosed;

  final Map<int, _PendingOutboundSession> _outbound =
      <int, _PendingOutboundSession>{};
  final Map<int, Completer<BleReassembledMessage>> _inboundWaiters =
      <int, Completer<BleReassembledMessage>>{};
  final Map<int, BleReassembledMessage> _bufferedInbound =
      <int, BleReassembledMessage>{};
  final LinkedHashMap<int, int> _recentlyAcked = LinkedHashMap<int, int>();

  StreamSubscription<Uint8List>? _sub;
  bool _closed = false;

  BleReliableSessionEndpoint({
    required this.connection,
    this.limits = const BleProtocolLimits(),
    BleTransportMetrics? metrics,
    this.autoAckInbound = true,
    this.onInboundMessage,
    this.onProtocolError,
    this.onClosed,
    DateTime Function()? nowUtc,
  })  : metrics = metrics ?? BleTransportMetrics(),
        codec = BleSessionCodec(mtu: connection.negotiatedMtu, limits: limits),
        reassembler = BleSessionReassembler(limits: limits, nowUtc: nowUtc) {
    _sub = connection.incomingFrames.listen(
      _handleIncomingRawFrame,
      onDone: _handleConnectionClosed,
      onError: (_) => _handleConnectionClosed(),
    );
  }

  /// Explicitly marks [sessionId] as authenticated & accepted, persisting it
  /// in `_recentlyAcked` (for POLL/duplicate ACK recovery) and transmitting the
  /// ACK frame. Callers using `autoAckInbound: false` MUST invoke this only
  /// after AEAD authentication succeeds to prevent pre-auth sessionId poisoning.
  Future<void> acknowledgeSession(int sessionId, int totalFrames) async {
    if (_closed) return;
    _recordAckedSession(sessionId, totalFrames);
    await _sendAck(sessionId, totalFrames);
  }

  /// Sends [payload] reliably on [sessionId] with selective NACK retransmission
  /// until the remote endpoint confirms receipt with an ACK frame.
  Future<void> sendReliable({
    required int sessionId,
    required Uint8List payload,
    int flags = BleFrameFlags.none,
  }) async {
    assertDomain(!_closed && connection.isConnected, 'BLE_DISCONNECTED',
        'Cannot send over closed BLE GATT connection');
    final frames = codec.encodeDataFrames(
      sessionId: sessionId,
      payload: payload,
      flags: flags,
    );
    final completer = Completer<void>();
    final pending = _PendingOutboundSession(
      sessionId: sessionId,
      frames: frames,
      flags: flags,
      ackCompleter: completer,
    );
    _outbound[sessionId] = pending;

    pending.timeoutTimer = Timer(limits.sessionTimeout, () {
      _failOutbound(
        sessionId,
        DomainError(
          'BLE_SESSION_TIMEOUT',
          'BLE session $sessionId timed out after ${limits.sessionTimeout.inMilliseconds}ms',
        ),
      );
    });

    try {
      for (final frame in frames) {
        if (completer.isCompleted || _closed) break;
        metrics.framesSent += 1;
        await connection.writeFrame(frame);
      }
      if (!completer.isCompleted && !_closed) {
        _armAckWaitTimer(pending);
      }
      await completer.future;
      metrics.sessionsCompleted += 1;
    } finally {
      pending.cancelTimers();
      _outbound.remove(sessionId);
    }
  }

  /// Awaits a complete reassembled inbound message on [sessionId] within
  /// [BleProtocolLimits.sessionTimeout].
  Future<BleReassembledMessage> receiveMessage(int sessionId) async {
    final buffered = _bufferedInbound.remove(sessionId);
    if (buffered != null) return buffered;
    assertDomain(!_closed && connection.isConnected, 'BLE_DISCONNECTED',
        'BLE GATT connection closed while waiting for session $sessionId');
    final completer = Completer<BleReassembledMessage>();
    _inboundWaiters[sessionId] = completer;
    try {
      return await completer.future.timeout(
        limits.sessionTimeout,
        onTimeout: () {
          _inboundWaiters.remove(sessionId);
          reassembler.discardSession(sessionId);
          throw DomainError(
            'BLE_SESSION_TIMEOUT',
            'Timed out waiting for BLE response on session $sessionId',
          );
        },
      );
    } finally {
      _inboundWaiters.remove(sessionId);
    }
  }

  /// Sends a compact protocol/security error control frame for [sessionId].
  Future<void> sendErrorFrame({
    required int sessionId,
    required String errorCode,
  }) async {
    if (_closed || !connection.isConnected) return;
    final codeBytes = Uint8List.fromList(utf8.encode(errorCode));
    final maxLen = codec.maxChunkPayloadBytes;
    final slice = codeBytes.length <= maxLen
        ? codeBytes
        : codeBytes.sublist(0, maxLen);
    // Construct error frame via BleSessionCodec's MTU bounds.
    final frame = Uint8List(BleSessionCodec.headerBytes + slice.length);
    final bd = ByteData.sublistView(frame);
    frame[0] = 0x49;
    frame[1] =
        ((BleSessionCodec.protocolVersion & 0x0F) << 4) | (BleFrameType.error.code & 0x0F);
    bd.setUint16(2, sessionId & 0xFFFF, Endian.big);
    bd.setUint16(4, 0, Endian.big);
    bd.setUint16(6, 1, Endian.big);
    bd.setUint16(8, BleFrameFlags.none, Endian.big);
    bd.setUint16(10, slice.length, Endian.big);
    frame.setRange(BleSessionCodec.headerBytes, frame.length, slice);
    final crc = BleSessionCodec.crc16Ccitt(frame.sublist(0, 12), slice);
    bd.setUint16(12, crc, Endian.big);
    metrics.framesSent += 1;
    await connection.writeFrame(frame);
  }

  void _armAckWaitTimer(_PendingOutboundSession pending) {
    pending.ackTimer?.cancel();
    pending.ackTimer = Timer(limits.ackWaitInterval, () async {
      if (_closed || pending.ackCompleter.isCompleted) return;
      pending.pollRounds += 1;
      if (pending.pollRounds > limits.maxRetransmitRounds * 2) {
        _failOutbound(
          pending.sessionId,
          DomainError(
            'BLE_SESSION_TIMEOUT',
            'No ACK/NACK received for BLE session ${pending.sessionId}',
          ),
        );
        return;
      }
      try {
        final poll = codec.encodePoll(
          sessionId: pending.sessionId,
          totalFrames: pending.frames.length,
          flags: pending.flags,
        );
        metrics.framesSent += 1;
        await connection.writeFrame(poll);
        if (!pending.ackCompleter.isCompleted && !_closed) {
          _armAckWaitTimer(pending);
        }
      } catch (err) {
        _failOutbound(pending.sessionId, err);
      }
    });
  }

  void _handleIncomingRawFrame(Uint8List raw) {
    if (_closed) return;
    metrics.framesReceived += 1;

    final BleDecodedFrame frame;
    try {
      frame = codec.decodeFrame(raw, maxAllowedFrameBytes: connection.negotiatedMtu);
    } on DomainError catch (err) {
      if (err.code == 'BLE_CRC_MISMATCH') {
        metrics.crcErrorsDetected += 1;
      } else if (err.code == 'BLE_FRAME_OVERSIZED') {
        metrics.oversizedFramesRejected += 1;
      }
      onProtocolError?.call(err);
      return;
    }

    switch (frame.type) {
      case BleFrameType.data:
        _handleDataFrame(frame);
      case BleFrameType.ack:
        final pending = _outbound[frame.sessionId];
        if (pending != null && !pending.ackCompleter.isCompleted) {
          pending.cancelTimers();
          pending.ackCompleter.complete();
        }
      case BleFrameType.nack:
        unawaited(_handleNackFrame(frame));
      case BleFrameType.poll:
        unawaited(_handlePollFrame(frame));
      case BleFrameType.error:
        final code = utf8.decode(frame.payload, allowMalformed: true).trim();
        final err = DomainError(
          code.isEmpty ? 'BLE_REMOTE_ERROR' : code,
          'Remote BLE peer rejected session ${frame.sessionId}: $code',
        );
        final waiter = _inboundWaiters.remove(frame.sessionId);
        if (waiter != null && !waiter.isCompleted) {
          waiter.completeError(err);
        }
        _failOutbound(frame.sessionId, err);
        onProtocolError?.call(err);
      case BleFrameType.upgradeOffer:
        break;
    }
  }

  void _handleDataFrame(BleDecodedFrame frame) {
    final alreadyAckedTotal = _recentlyAcked[frame.sessionId];
    if (alreadyAckedTotal != null) {
      // Peer did not receive our previous ACK; resend ACK idempotently.
      unawaited(_sendAck(frame.sessionId, alreadyAckedTotal));
      return;
    }

    final bool complete;
    try {
      complete = reassembler.ingest(frame);
    } on DomainError catch (err) {
      onProtocolError?.call(err);
      unawaited(sendErrorFrame(sessionId: frame.sessionId, errorCode: err.code));
      return;
    }

    if (complete) {
      final message = reassembler.takeCompleteMessage(frame.sessionId);
      if (autoAckInbound) {
        _recordAckedSession(frame.sessionId, message.totalFrames);
        unawaited(_sendAck(frame.sessionId, message.totalFrames));
      }
      final waiter = _inboundWaiters.remove(frame.sessionId);
      if (waiter != null && !waiter.isCompleted) {
        waiter.complete(message);
      } else if (onInboundMessage != null) {
        onInboundMessage!(message);
      } else {
        _bufferedInbound[frame.sessionId] = message;
      }
      return;
    }

    if (frame.isEndOfBurst) {
      final missing = reassembler.missingSequences(frame.sessionId);
      if (missing.isNotEmpty) {
        unawaited(_sendNacks(frame.sessionId, missing));
      }
    }
  }

  Future<void> _handlePollFrame(BleDecodedFrame frame) async {
    final alreadyAckedTotal = _recentlyAcked[frame.sessionId];
    if (alreadyAckedTotal != null) {
      await _sendAck(frame.sessionId, alreadyAckedTotal);
      return;
    }
    final missing = reassembler.missingSequences(
      frame.sessionId,
      expectedTotalFrames: frame.totalFrames,
    );
    if (missing.isNotEmpty) {
      await _sendNacks(frame.sessionId, missing);
    }
  }

  Future<void> _handleNackFrame(BleDecodedFrame frame) async {
    final pending = _outbound[frame.sessionId];
    if (pending == null || pending.ackCompleter.isCompleted) return;
    final List<int> missingSeqs;
    try {
      missingSeqs = BleSessionCodec.parseNackSequences(frame);
    } on DomainError catch (err) {
      onProtocolError?.call(err);
      return;
    }
    if (missingSeqs.isEmpty) return;

    metrics.nacksReceived += 1;
    pending.retransmitRounds += 1;
    if (pending.retransmitRounds > limits.maxRetransmitRounds) {
      _failOutbound(
        frame.sessionId,
        DomainError(
          'BLE_RETRANSMIT_EXHAUSTED',
          'Exceeded maxRetransmitRounds (${limits.maxRetransmitRounds}) on BLE session ${frame.sessionId}',
        ),
      );
      return;
    }

    final validSeqs = missingSeqs
        .where((s) => s >= 0 && s < pending.frames.length)
        .toList(growable: false);
    if (validSeqs.isEmpty) return;

    pending.ackTimer?.cancel();
    try {
      for (var i = 0; i < validSeqs.length; i++) {
        if (pending.ackCompleter.isCompleted || _closed) break;
        final seq = validSeqs[i];
        final isLastInBatch = i == validSeqs.length - 1;
        final retransmitFrame = codec.withEndOfBurst(
          pending.frames[seq],
          endOfBurst: isLastInBatch,
        );
        metrics.framesSent += 1;
        metrics.retransmittedFrames += 1;
        await connection.writeFrame(retransmitFrame);
      }
      if (!pending.ackCompleter.isCompleted && !_closed) {
        _armAckWaitTimer(pending);
      }
    } catch (err) {
      _failOutbound(frame.sessionId, err);
    }
  }

  Future<void> _sendAck(int sessionId, int totalFrames) async {
    if (_closed || !connection.isConnected) return;
    final ack = codec.encodeAck(sessionId: sessionId, totalFrames: totalFrames);
    metrics.framesSent += 1;
    await connection.writeFrame(ack);
  }

  Future<void> _sendNacks(int sessionId, List<int> missingSeqs) async {
    if (_closed || !connection.isConnected || missingSeqs.isEmpty) return;
    final nacks = codec.encodeNack(sessionId: sessionId, missingSeqs: missingSeqs);
    for (final nack in nacks) {
      if (_closed || !connection.isConnected) break;
      metrics.framesSent += 1;
      metrics.nacksSent += 1;
      await connection.writeFrame(nack);
    }
  }

  void _recordAckedSession(int sessionId, int totalFrames) {
    _recentlyAcked.remove(sessionId);
    _recentlyAcked[sessionId] = totalFrames;
    while (_recentlyAcked.length > _maxRecentAckedSessions) {
      _recentlyAcked.remove(_recentlyAcked.keys.first);
    }
  }

  void _failOutbound(int sessionId, Object error) {
    final pending = _outbound.remove(sessionId);
    if (pending != null) {
      pending.cancelTimers();
      if (!pending.ackCompleter.isCompleted) {
        pending.ackCompleter.completeError(error);
      }
    }
  }

  void _handleConnectionClosed() {
    if (_closed) return;
    _closed = true;
    const err = DomainError('BLE_DISCONNECTED', 'BLE GATT connection closed');
    for (final pending in _outbound.values.toList(growable: false)) {
      pending.cancelTimers();
      if (!pending.ackCompleter.isCompleted) {
        pending.ackCompleter.completeError(err);
      }
    }
    _outbound.clear();
    for (final waiter in _inboundWaiters.values.toList(growable: false)) {
      if (!waiter.isCompleted) {
        waiter.completeError(err);
      }
    }
    _inboundWaiters.clear();
    onClosed?.call();
  }

  Future<void> close() async {
    if (_closed) return;
    _handleConnectionClosed();
    await _sub?.cancel();
    _sub = null;
  }
}

/// Real BLE GATT Server RPC host backed by a real [CausalSyncEngine],
/// authenticating every inbound BLE delta request with [BleSecureChannel]
/// (Encrypt-then-MAC + monotonic counter + cross-session replay guard),
/// gzip decompression bomb protection, and selective NACK retransmission.
final class BleGattRpcServer {
  final CausalSyncEngine syncEngine;
  final Uint8List sharedKey;
  final String localDeviceId;
  final String expectedRemoteDeviceId;
  final BleProtocolLimits limits;
  final BleReplayGuard replayGuard;
  final BleTransportMetrics metrics;
  final void Function(DomainError error)? onSecurityError;
  final DateTime Function()? _nowUtc;

  final List<_ServerConnectionContext> _activeConnections =
      <_ServerConnectionContext>[];

  BleGattRpcServer({
    required this.syncEngine,
    required Uint8List sharedKey,
    required this.localDeviceId,
    required this.expectedRemoteDeviceId,
    this.limits = const BleProtocolLimits(),
    BleReplayGuard? replayGuard,
    BleTransportMetrics? metrics,
    this.onSecurityError,
    DateTime Function()? nowUtc,
  })  : sharedKey = Uint8List.fromList(sharedKey),
        replayGuard = replayGuard ?? BleReplayGuard(nowUtc: nowUtc),
        metrics = metrics ?? BleTransportMetrics(),
        _nowUtc = nowUtc;

  int get activeConnectionCount => _activeConnections.length;

  /// Binds this RPC server onto [adapter] via `startGattServer`.
  Future<void> bindToAdapter(BleGattAdapter adapter) {
    return adapter.startGattServer(onIncomingConnection: handleConnection);
  }

  /// Handles one accepted [BleGattConnection] from a remote Central peer.
  Future<void> handleConnection(BleGattConnection connection) async {
    final secureChannel = BleSecureChannel(
      sharedKey: sharedKey,
      localDeviceId: localDeviceId,
      remoteDeviceId: expectedRemoteDeviceId,
      isInitiator: false,
      replayGuard: replayGuard,
    );
    late final BleReliableSessionEndpoint endpoint;
    var closedBeforeRegister = false;
    endpoint = BleReliableSessionEndpoint(
      connection: connection,
      limits: limits,
      metrics: metrics,
      nowUtc: _nowUtc,
      autoAckInbound: false,
      onProtocolError: (err) {
        onSecurityError?.call(err);
      },
      onInboundMessage: (msg) {
        unawaited(_processRequest(endpoint, secureChannel, msg));
      },
      onClosed: () {
        closedBeforeRegister = true;
        secureChannel.close();
        _activeConnections.removeWhere((c) => identical(c.endpoint, endpoint));
      },
    );
    if (!closedBeforeRegister && connection.isConnected) {
      _activeConnections.add(_ServerConnectionContext(
        connection: connection,
        endpoint: endpoint,
        secureChannel: secureChannel,
      ));
    } else {
      secureChannel.close();
    }
  }

  Uint8List _aadForPair(int flags) {
    final maskedFlags = flags & ~BleFrameFlags.endOfBurst;
    return Uint8List.fromList(
      utf8.encode(
        'io-ble-rpc-v1|$expectedRemoteDeviceId->$localDeviceId|flags=$maskedFlags',
      ),
    );
  }

  Future<void> _processRequest(
    BleReliableSessionEndpoint endpoint,
    BleSecureChannel secureChannel,
    BleReassembledMessage message,
  ) async {
    final respSessionId = (message.sessionId + 1) & 0xFFFF;
    try {
      assertDomain(
        message.isEncrypted,
        'BLE_ENCRYPTION_REQUIRED',
        'Unencrypted BLE sync payloads are rejected',
      );
      final decrypted = secureChannel.open(
        expectedSessionId: message.sessionId,
        sealed: message.payload,
        aad: _aadForPair(message.flags),
      );
      // Persist `_recentlyAcked` and transmit ACK ONLY after AEAD auth succeeds
      // so spoofed/unauthenticated frames can never poison a sessionId.
      unawaited(endpoint.acknowledgeSession(message.sessionId, message.totalFrames));

      final rawJsonBytes = message.isCompressed
          ? BleCompression.decompress(
              decrypted,
              maxDecompressedBytes: limits.maxDecompressedBytes,
            )
          : decrypted;

      final Object? parsed;
      try {
        parsed = jsonDecode(utf8.decode(rawJsonBytes));
      } on FormatException catch (err) {
        throw DomainError(
          'INVALID_BLE_REQUEST',
          'Malformed BLE RPC JSON payload: ${err.message}',
        );
      }
      if (parsed is! Map<Object?, Object?>) {
        throw const DomainError('INVALID_BLE_REQUEST', 'BLE RPC request is not a JSON object');
      }
      final req = parsed.map((k, v) => MapEntry(k.toString(), v));
      final op = req['op'] as String?;
      final bodyRaw = req['body'];
      if (op == null || bodyRaw is! Map<Object?, Object?>) {
        throw const DomainError('INVALID_BLE_REQUEST', 'BLE RPC missing op or body');
      }
      final body = bodyRaw.map((k, v) => MapEntry(k.toString(), v));

      Map<String, Object?> responseEnvelope;
      try {
        final result = await _dispatchSyncOp(op, body);
        responseEnvelope = <String, Object?>{'result': result};
      } on DomainError catch (domainErr) {
        responseEnvelope = <String, Object?>{
          'error': <String, Object?>{
            'code': domainErr.code,
            'message': domainErr.message,
          },
        };
      }

      final rawRespBytes = Uint8List.fromList(utf8.encode(jsonEncode(responseEnvelope)));
      metrics.bytesRaw += rawRespBytes.length;
      final compressed = BleCompression.compress(rawRespBytes);
      metrics.bytesCompressed += compressed.bytes.length;

      var respFlags = BleFrameFlags.encryptedAead | BleFrameFlags.responseDirection;
      if (compressed.compressed) {
        respFlags |= BleFrameFlags.compressedGzip;
      }
      final sealedResp = secureChannel.seal(
        sessionId: respSessionId,
        plaintext: compressed.bytes,
        aad: _aadForPair(respFlags),
      );
      await endpoint.sendReliable(
        sessionId: respSessionId,
        payload: sealedResp,
        flags: respFlags,
      );
    } on DomainError catch (err) {
      if (err.code == 'BLE_REPLAY_DETECTED' ||
          err.code == 'BLE_SESSION_REPLAY_DETECTED') {
        metrics.replaysRejected += 1;
      } else if (err.code == 'BLE_AUTH_FAILED' ||
          err.code == 'BLE_DIRECTION_MISMATCH' ||
          err.code == 'BLE_ENCRYPTION_REQUIRED') {
        metrics.authFailures += 1;
      }
      onSecurityError?.call(err);
      await endpoint.sendErrorFrame(sessionId: respSessionId, errorCode: err.code);
    } catch (err) {
      final wrapped = DomainError(
        'BLE_INTERNAL_DECODE_ERROR',
        'Unexpected BLE request processing error: $err',
      );
      onSecurityError?.call(wrapped);
      await endpoint.sendErrorFrame(sessionId: respSessionId, errorCode: wrapped.code);
    }
  }

  Future<Map<String, Object?>> _dispatchSyncOp(
    String op,
    Map<String, Object?> body,
  ) async {
    switch (op) {
      case 'handshake':
        final hs = await syncEngine.handleHandshake(
          SyncV1JsonCodec.decodeHandshakeRequest(body),
        );
        return SyncV1JsonCodec.encodeHandshakeResponse(hs);
      case 'pull':
        final token = body['authToken'] as String;
        final pullReq = SyncV1JsonCodec.decodePullRequest(
          (body['request'] as Map<Object?, Object?>)
              .map((k, v) => MapEntry(k.toString(), v)),
        );
        final resp = await syncEngine.handlePull(pullReq, authToken: token);
        return SyncV1JsonCodec.encodePullResponse(resp);
      case 'push':
        final token = body['authToken'] as String;
        final pushReq = SyncV1JsonCodec.decodePushRequest(
          (body['request'] as Map<Object?, Object?>)
              .map((k, v) => MapEntry(k.toString(), v)),
        );
        final resp = await syncEngine.handlePush(pushReq, authToken: token);
        return SyncV1JsonCodec.encodePushResponse(resp);
      default:
        throw DomainError('UNKNOWN_BLE_OP', 'Unsupported BLE sync op: $op');
    }
  }

  Future<void> close() async {
    for (final ctx in _activeConnections.toList(growable: false)) {
      ctx.secureChannel.close();
      await ctx.endpoint.close();
      await ctx.connection.close();
    }
    _activeConnections.clear();
  }
}

final class _ServerConnectionContext {
  final BleGattConnection connection;
  final BleReliableSessionEndpoint endpoint;
  final BleSecureChannel secureChannel;

  _ServerConnectionContext({
    required this.connection,
    required this.endpoint,
    required this.secureChannel,
  });
}

/// BLE Mesh [SyncTransport]:
/// - Legacy Phase 1 constructor (`BleMeshTransport(linkDriver: ...)`) for
///   [BleLinkDriver] compatibility.
/// - Phase 2 hardened GATT session constructor (`BleMeshTransport.overGattSession`)
///   running real MTU-chunked binary framing (20..512), CRC-16 + selective NACK
///   retransmission, gzip delta compression with bomb cap, HMAC-SHA256 AEAD +
///   monotonic replay protection, and automatic BLE -> Wi-Fi LAN upgrade.
final class BleMeshTransport implements SyncTransport {
  static const String gattServiceUuid = BleBeacon.defaultServiceUuid;
  static const String gattDeltaCharacteristicUuid =
      '7a9e0002-494f-5359-4e43-000000000001';
  static const String gattUpgradeCharacteristicUuid =
      '7a9e0003-494f-5359-4e43-000000000001';

  final BleLinkDriver? linkDriver;
  final BleFrameCodec frameCodec;
  final BlePlatformProfile platformProfile;
  final BlePlatformCapabilities platformCapabilities;
  final int wifiUpgradeThresholdBytes;
  final Future<SyncTransport> Function(WifiUpgradeOffer offer)? wifiUpgradeFactory;

  // Phase 2 GATT session components (null when using legacy BleLinkDriver mode).
  final BleGattConnection? _gattConnection;
  final BleReliableSessionEndpoint? _sessionEndpoint;
  final BleSecureChannel? _secureChannel;
  final BleProtocolLimits limits;
  final BleTransportMetrics metrics;
  final String? localDeviceId;
  final String? remoteDeviceId;

  int _nextMessageId = 1;
  int _nextRequestSessionId = 2; // Even IDs for client requests; odd (+1) for server responses.
  SyncTransport? _upgradedWifiTransport;

  BleMeshTransport({
    required BleLinkDriver this.linkDriver,
    BleFrameCodec? frameCodec,
    this.platformProfile = const BlePlatformProfile(),
    this.wifiUpgradeThresholdBytes = 16 * 1024,
    this.wifiUpgradeFactory,
    this.limits = const BleProtocolLimits(),
    BleTransportMetrics? metrics,
  })  : frameCodec =
            frameCodec ?? BleFrameCodec(mtu: platformProfile.negotiatedMtu),
        platformCapabilities = platformProfile.toCapabilities(),
        _gattConnection = null,
        _sessionEndpoint = null,
        _secureChannel = null,
        localDeviceId = null,
        remoteDeviceId = null,
        metrics = metrics ?? BleTransportMetrics();

  factory BleMeshTransport.overGattSession({
    required BleGattConnection connection,
    required Uint8List sharedKey,
    required String localDeviceId,
    required String remoteDeviceId,
    BlePlatformCapabilities? platformCapabilities,
    BleProtocolLimits limits = const BleProtocolLimits(),
    int wifiUpgradeThresholdBytes = 16 * 1024,
    Future<SyncTransport> Function(WifiUpgradeOffer offer)? wifiUpgradeFactory,
    BleReplayGuard? replayGuard,
    BleTransportMetrics? metrics,
    DateTime Function()? nowUtc,
  }) {
    final resolvedMetrics = metrics ?? BleTransportMetrics();
    final resolvedCaps = platformCapabilities ??
        BlePlatformCapabilities(preferredMtu: connection.negotiatedMtu);
    return BleMeshTransport._overGattSession(
      connection: connection,
      sharedKey: sharedKey,
      localDeviceId: localDeviceId,
      remoteDeviceId: remoteDeviceId,
      platformCapabilities: resolvedCaps,
      limits: limits,
      wifiUpgradeThresholdBytes: wifiUpgradeThresholdBytes,
      wifiUpgradeFactory: wifiUpgradeFactory,
      replayGuard: replayGuard,
      metrics: resolvedMetrics,
      nowUtc: nowUtc,
    );
  }

  BleMeshTransport._overGattSession({
    required BleGattConnection connection,
    required Uint8List sharedKey,
    required String this.localDeviceId,
    required String this.remoteDeviceId,
    required this.platformCapabilities,
    required this.limits,
    required this.wifiUpgradeThresholdBytes,
    required this.wifiUpgradeFactory,
    required BleReplayGuard? replayGuard,
    required this.metrics,
    required DateTime Function()? nowUtc,
  })  : linkDriver = null,
        platformProfile = BlePlatformProfile(
          supportsAndroidGattServer: platformCapabilities.supportsAndroidGattServer,
          supportsIosCoreBluetooth: platformCapabilities.supportsIosCoreBluetoothCentral,
          supportsIosMultipeerFallback: platformCapabilities.supportsIosMultipeerConnectivity,
          negotiatedMtu: connection.negotiatedMtu,
        ),
        frameCodec = BleFrameCodec(mtu: connection.negotiatedMtu),
        _gattConnection = connection,
        _secureChannel = BleSecureChannel(
          sharedKey: sharedKey,
          localDeviceId: localDeviceId,
          remoteDeviceId: remoteDeviceId,
          isInitiator: true,
          replayGuard: replayGuard,
        ),
        _sessionEndpoint = BleReliableSessionEndpoint(
          connection: connection,
          limits: limits,
          metrics: metrics,
          autoAckInbound: false,
          nowUtc: nowUtc,
        );

  bool get isGattSessionMode => _sessionEndpoint != null;
  bool get isUpgradedToWifi => _upgradedWifiTransport != null;
  int get negotiatedMtu => _gattConnection?.negotiatedMtu ?? frameCodec.mtu;

  @override
  SyncTransportCapabilities get capabilities => SyncTransportCapabilities(
        kind: SyncTransportKind.bleMesh,
        maxPayloadBytes: wifiUpgradeThresholdBytes,
        supportsStreaming: false,
        supportsMediaChunks: wifiUpgradeFactory != null,
        supportsWifiUpgrade: true,
        platformNotes: <String>[
          'gattService=$gattServiceUuid',
          'mtu=$negotiatedMtu',
          'mode=${isGattSessionMode ? 'gatt_session_aead_nack' : 'legacy_driver'}',
          'androidGattServer=${platformCapabilities.supportsAndroidGattServer}',
          'iosCoreBluetooth=${platformCapabilities.supportsIosCoreBluetoothCentral}',
          'iosMultipeer=${platformCapabilities.supportsIosMultipeerConnectivity}',
        ],
      );

  /// Reads the remote peer's Wi-Fi upgrade offer (if advertised over BLE GATT
  /// or link driver) without committing to an upgrade yet.
  Future<WifiUpgradeOffer?> probeWifiUpgradeOffer({
    String reason = 'probe_wifi_upgrade',
    int estimatedBytes = 0,
  }) async {
    if (_gattConnection != null) {
      return _gattConnection.readWifiUpgradeOffer();
    }
    return linkDriver?.requestWifiUpgrade(
      reason: reason,
      estimatedBytes: estimatedBytes,
    );
  }

  Future<SyncTransport?> tryUpgradeToWifi({
    required String reason,
    required int estimatedBytes,
  }) async {
    if (_upgradedWifiTransport != null) return _upgradedWifiTransport;
    if (wifiUpgradeFactory == null) return null;
    final offer = await probeWifiUpgradeOffer(
      reason: reason,
      estimatedBytes: estimatedBytes,
    );
    if (offer == null) return null;
    _upgradedWifiTransport = await wifiUpgradeFactory!(offer);
    return _upgradedWifiTransport;
  }

  @override
  Future<SyncHandshakeResponse> handshake(SyncHandshakeRequest request) async {
    final resp = await _rpc(
      'handshake',
      SyncV1JsonCodec.encodeHandshakeRequest(request),
    );
    return SyncV1JsonCodec.decodeHandshakeResponse(resp);
  }

  @override
  Future<SyncPullResponse> pull(
    SyncPullRequest request, {
    required String authToken,
  }) async {
    if (_upgradedWifiTransport != null) {
      return _upgradedWifiTransport!.pull(request, authToken: authToken);
    }
    final resp = await _rpc('pull', <String, Object?>{
      'authToken': authToken,
      'request': SyncV1JsonCodec.encodePullRequest(request),
    });
    return SyncV1JsonCodec.decodePullResponse(resp);
  }

  @override
  Future<SyncPushResponse> push(
    SyncPushRequest request, {
    required String authToken,
  }) async {
    final payload = <String, Object?>{
      'authToken': authToken,
      'request': SyncV1JsonCodec.encodePushRequest(request),
    };
    final encoded = utf8.encode(jsonEncode(payload));
    if (encoded.length > wifiUpgradeThresholdBytes) {
      final upgraded = await tryUpgradeToWifi(
        reason: 'push_delta_exceeds_ble_budget',
        estimatedBytes: encoded.length,
      );
      if (upgraded != null) {
        return upgraded.push(request, authToken: authToken);
      }
    }
    final resp = await _rpc('push', payload);
    return SyncV1JsonCodec.decodePushResponse(resp);
  }

  @override
  Future<MediaChunkAck> transferMediaChunk(
    MediaChunk chunk, {
    required String authToken,
  }) async {
    final upgraded = await tryUpgradeToWifi(
      reason: 'media_chunk_requires_high_bandwidth',
      estimatedBytes: chunk.totalBytes,
    );
    assertDomain(
      upgraded != null,
      'BLE_WIFI_UPGRADE_REQUIRED',
      'Media chunk transfer over BLE requires Wi-Fi LAN/Direct upgrade',
    );
    return upgraded!.transferMediaChunk(chunk, authToken: authToken);
  }

  Uint8List _aadForPair(int flags) {
    final maskedFlags = flags & ~BleFrameFlags.endOfBurst;
    return Uint8List.fromList(
      utf8.encode('io-ble-rpc-v1|$localDeviceId->$remoteDeviceId|flags=$maskedFlags'),
    );
  }

  int _allocateRequestSessionId() {
    final id = _nextRequestSessionId;
    _nextRequestSessionId += 2;
    if (_nextRequestSessionId >= 0xFFFE) {
      _nextRequestSessionId = 2;
    }
    return id;
  }

  Future<Map<String, Object?>> _rpc(String op, Map<String, Object?> body) async {
    if (_sessionEndpoint != null && _secureChannel != null) {
      return _rpcOverGattSession(op, body);
    }
    return _rpcLegacyDriver(op, body);
  }

  Future<Map<String, Object?>> _rpcOverGattSession(
    String op,
    Map<String, Object?> body,
  ) async {
    final endpoint = _sessionEndpoint!;
    final secureChannel = _secureChannel!;
    final reqSessionId = _allocateRequestSessionId();
    final respSessionId = (reqSessionId + 1) & 0xFFFF;

    final rawBytes = Uint8List.fromList(utf8.encode(jsonEncode(<String, Object?>{
      'op': op,
      'body': body,
      'digest': crypto.sha256.convert(utf8.encode(CanonicalJson.encode(body))).toString(),
    })));
    metrics.bytesRaw += rawBytes.length;

    final compressed = BleCompression.compress(rawBytes);
    metrics.bytesCompressed += compressed.bytes.length;

    var flags = BleFrameFlags.encryptedAead;
    if (compressed.compressed) {
      flags |= BleFrameFlags.compressedGzip;
    }
    final sealed = secureChannel.seal(
      sessionId: reqSessionId,
      plaintext: compressed.bytes,
      aad: _aadForPair(flags),
    );

    // Register response waiter BEFORE sending so ultra-fast responses cannot race.
    final responseFuture = endpoint.receiveMessage(respSessionId);
    try {
      await endpoint.sendReliable(
        sessionId: reqSessionId,
        payload: sealed,
        flags: flags,
      );
    } catch (err) {
      // Avoid unhandled error on responseFuture if send fails early.
      unawaited(responseFuture.then<void>((_) {}, onError: (_) {}));
      rethrow;
    }

    final responseMsg = await responseFuture;
    assertDomain(
      responseMsg.isEncrypted,
      'BLE_ENCRYPTION_REQUIRED',
      'Received unencrypted BLE response',
    );
    final decrypted = secureChannel.open(
      expectedSessionId: respSessionId,
      sealed: responseMsg.payload,
      aad: _aadForPair(responseMsg.flags),
    );
    unawaited(endpoint.acknowledgeSession(responseMsg.sessionId, responseMsg.totalFrames));
    final decodedBytes = responseMsg.isCompressed
        ? BleCompression.decompress(
            decrypted,
            maxDecompressedBytes: limits.maxDecompressedBytes,
          )
        : decrypted;
    return _decodeRpcResponseEnvelope(decodedBytes);
  }

  Future<Map<String, Object?>> _rpcLegacyDriver(
    String op,
    Map<String, Object?> body,
  ) async {
    final envelopeBytes = Uint8List.fromList(utf8.encode(jsonEncode(<String, Object?>{
      'op': op,
      'body': body,
      'digest': crypto.sha256.convert(utf8.encode(CanonicalJson.encode(body))).toString(),
    })));
    final msgId = _nextMessageId++;
    final outboundFrames = frameCodec.encode(messageId: msgId, payload: envelopeBytes);
    final inboundFrames = await linkDriver!.exchangeFrames(outboundFrames);
    final decodedBytes = frameCodec.decode(inboundFrames);
    return _decodeRpcResponseEnvelope(decodedBytes);
  }

  Map<String, Object?> _decodeRpcResponseEnvelope(Uint8List decodedBytes) {
    final Object? parsed;
    try {
      parsed = jsonDecode(utf8.decode(decodedBytes));
    } on FormatException catch (err) {
      throw DomainError(
        'INVALID_BLE_RESPONSE',
        'Malformed BLE RPC JSON response: ${err.message}',
      );
    }
    if (parsed is! Map<Object?, Object?>) {
      throw const DomainError(
        'INVALID_BLE_RESPONSE',
        'BLE RPC response is not a JSON object',
      );
    }
    final map = parsed.map((k, v) => MapEntry(k.toString(), v));
    if (map['error'] is Map<Object?, Object?>) {
      final err = (map['error'] as Map<Object?, Object?>)
          .map((k, v) => MapEntry(k.toString(), v));
      throw DomainError(
        err['code'] as String? ?? 'BLE_RPC_ERROR',
        err['message'] as String? ?? 'BLE RPC failed',
      );
    }
    final result = map['result'];
    if (result is! Map<Object?, Object?>) {
      throw const DomainError(
        'INVALID_BLE_RESPONSE',
        'BLE RPC missing result object',
      );
    }
    return result.map((k, v) => MapEntry(k.toString(), v));
  }

  @override
  Future<void> close() async {
    _secureChannel?.close();
    await _sessionEndpoint?.close();
    await _gattConnection?.close();
    await _upgradedWifiTransport?.close();
    await linkDriver?.close();
  }
}
