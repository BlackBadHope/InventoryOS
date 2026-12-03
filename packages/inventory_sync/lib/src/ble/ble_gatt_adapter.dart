import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import 'ble_protocol.dart';

/// Platform capability flags modeling real Android GATT Server/Client,
/// iOS CoreBluetooth Peripheral/Central, and iOS Multipeer Connectivity
/// fallback capabilities (pure Dart port — zero Flutter imports).
@immutable
final class BlePlatformCapabilities {
  final bool supportsAndroidGattServer;
  final bool supportsAndroidGattClient;
  final bool supportsIosCoreBluetoothPeripheral;
  final bool supportsIosCoreBluetoothCentral;
  final bool supportsIosMultipeerConnectivity;
  final bool supportsBle5ExtendedAdvertising;
  final int minMtu;
  final int maxMtu;
  final int preferredMtu;

  const BlePlatformCapabilities({
    this.supportsAndroidGattServer = true,
    this.supportsAndroidGattClient = true,
    this.supportsIosCoreBluetoothPeripheral = true,
    this.supportsIosCoreBluetoothCentral = true,
    this.supportsIosMultipeerConnectivity = true,
    this.supportsBle5ExtendedAdvertising = true,
    this.minMtu = BleProtocolLimits.ble42DefaultMtu,
    this.maxMtu = BleProtocolLimits.maxMtu,
    this.preferredMtu = BleProtocolLimits.ble5PreferredMtu,
  });

  const BlePlatformCapabilities.androidDefault()
      : supportsAndroidGattServer = true,
        supportsAndroidGattClient = true,
        supportsIosCoreBluetoothPeripheral = false,
        supportsIosCoreBluetoothCentral = false,
        supportsIosMultipeerConnectivity = false,
        supportsBle5ExtendedAdvertising = true,
        minMtu = BleProtocolLimits.ble42DefaultMtu,
        maxMtu = BleProtocolLimits.maxMtu,
        preferredMtu = BleProtocolLimits.ble5PreferredMtu;

  const BlePlatformCapabilities.iosDefault()
      : supportsAndroidGattServer = false,
        supportsAndroidGattClient = false,
        supportsIosCoreBluetoothPeripheral = true,
        supportsIosCoreBluetoothCentral = true,
        supportsIosMultipeerConnectivity = true,
        supportsBle5ExtendedAdvertising = true,
        minMtu = BleProtocolLimits.ble42DefaultMtu,
        maxMtu = 185,
        preferredMtu = 185;

  const BlePlatformCapabilities.ble42Minimum()
      : supportsAndroidGattServer = true,
        supportsAndroidGattClient = true,
        supportsIosCoreBluetoothPeripheral = true,
        supportsIosCoreBluetoothCentral = true,
        supportsIosMultipeerConnectivity = false,
        supportsBle5ExtendedAdvertising = false,
        minMtu = BleProtocolLimits.minMtu,
        maxMtu = BleProtocolLimits.ble42DefaultMtu,
        preferredMtu = BleProtocolLimits.ble42DefaultMtu;

  bool get canActAsPeripheral =>
      supportsAndroidGattServer || supportsIosCoreBluetoothPeripheral;

  bool get canActAsCentral =>
      supportsAndroidGattClient || supportsIosCoreBluetoothCentral;

  int negotiateMtu(int peerMaxMtu, int desiredMtu) {
    final boundedDesired = math.min(desiredMtu, math.min(maxMtu, peerMaxMtu));
    return math.max(minMtu, boundedDesired);
  }
}

/// Automatic Wi-Fi Direct / LAN upgrade signaling payload carried over BLE
/// when an event delta exceeds BLE MTU budget, bulk pull is needed, or media
/// chunks are requested.
@immutable
final class WifiUpgradeOffer {
  final String sessionId;
  final String host;
  final int port;
  final String? wifiDirectSsid;
  final String ephemeralPublicKeyBase64;
  final String reason;
  final String? ssidHashHex;
  final String protocolVersion;

  const WifiUpgradeOffer({
    required this.sessionId,
    required this.host,
    required this.port,
    this.wifiDirectSsid,
    required this.ephemeralPublicKeyBase64,
    required this.reason,
    this.ssidHashHex,
    this.protocolVersion = 'sync-v1',
  });

  bool matchesLocalSsid(String? localWifiSsid) {
    if (localWifiSsid == null || localWifiSsid.trim().isEmpty) return false;
    if (ssidHashHex != null && ssidHashHex!.isNotEmpty) {
      return ssidHashHex!.toLowerCase() ==
          BleBeacon.hashSsidHex(localWifiSsid).toLowerCase();
    }
    if (wifiDirectSsid != null && wifiDirectSsid!.trim().isNotEmpty) {
      return wifiDirectSsid!.trim() == localWifiSsid.trim();
    }
    return false;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'sessionId': sessionId,
        'host': host,
        'port': port,
        'wifiDirectSsid': wifiDirectSsid,
        'ephemeralPublicKeyBase64': ephemeralPublicKeyBase64,
        'reason': reason,
        if (ssidHashHex != null) 'ssidHashHex': ssidHashHex,
        'protocolVersion': protocolVersion,
      };

  static WifiUpgradeOffer fromJson(Map<String, Object?> j) => WifiUpgradeOffer(
        sessionId: j['sessionId'] as String,
        host: j['host'] as String,
        port: j['port'] as int,
        wifiDirectSsid: j['wifiDirectSsid'] as String?,
        ephemeralPublicKeyBase64: j['ephemeralPublicKeyBase64'] as String,
        reason: j['reason'] as String,
        ssidHashHex: j['ssidHashHex'] as String?,
        protocolVersion: j['protocolVersion'] as String? ?? 'sync-v1',
      );
}

/// A nearby InventoryOS peer discovered via BLE advertising beacon.
@immutable
final class BleDiscoveredPeer {
  final String peerId;
  final String? deviceId;
  final String? displayName;
  final BleBeacon beacon;
  final int rssi;
  final DateTime discoveredAt;
  final WifiUpgradeOffer? wifiUpgradeOffer;

  const BleDiscoveredPeer({
    required this.peerId,
    this.deviceId,
    this.displayName,
    required this.beacon,
    required this.rssi,
    required this.discoveredAt,
    this.wifiUpgradeOffer,
  });
}

/// Active bidirectional GATT characteristic frame connection with a remote BLE peer.
abstract interface class BleGattConnection {
  String get peerId;
  int get negotiatedMtu;
  bool get isConnected;

  /// Stream of raw incoming GATT frames written/notified by the remote peer.
  Stream<Uint8List> get incomingFrames;

  /// Writes a single raw GATT frame (length <= [negotiatedMtu]) to the peer.
  Future<void> writeFrame(Uint8List frame);

  /// Requests MTU renegotiation with the peer and returns the effective MTU.
  Future<int> requestMtu(int desiredMtu);

  /// Reads the peer's optional Wi-Fi LAN / Direct upgrade characteristic.
  Future<WifiUpgradeOffer?> readWifiUpgradeOffer();

  Future<void> close();
}

typedef BleIncomingConnectionHandler = Future<void> Function(
  BleGattConnection connection,
);

/// Platform-clean BLE GATT Central/Peripheral port (Android GATT Server/Client,
/// iOS CoreBluetooth Peripheral/Central, iOS Multipeer Connectivity fallback).
abstract interface class BleGattAdapter {
  BlePlatformCapabilities get platformCapabilities;

  Stream<BleDiscoveredPeer> get discoveredPeers;

  Future<void> startAdvertising(
    BleBeacon beacon, {
    String? deviceId,
    String? displayName,
    WifiUpgradeOffer? wifiUpgradeOffer,
  });

  Future<void> stopAdvertising();

  Future<void> startScanning({Duration? timeout});

  Future<void> stopScanning();

  Future<List<BleDiscoveredPeer>> currentDiscoveredPeers();

  Future<BleGattConnection> connect(
    String peerId, {
    int desiredMtu = BleProtocolLimits.ble5PreferredMtu,
  });

  Future<void> startGattServer({
    required BleIncomingConnectionHandler onIncomingConnection,
  });

  Future<void> stopGattServer();

  Future<void> dispose();
}

/// Radio-link fault injection profile for testing the REAL [BleSessionCodec],
/// CRC-16 checks, out-of-order reassembly, and selective NACK retransmission
/// over lossy BLE GATT channels.
final class BleRadioFaultProfile {
  /// Drop specific 0-based transmission indices on their FIRST attempt
  /// (so retransmitted frames can succeed and verify selective NACK recovery).
  final Set<int> dropFirstAttemptIndices;

  /// Corrupt a payload byte (flipping `^= 0xFF`) on specific 0-based
  /// transmission indices on their FIRST attempt (verifying CRC-16 rejection
  /// + selective NACK recovery).
  final Set<int> corruptFirstAttemptIndices;

  /// When true, buffers bursts of [reorderWindow] frames and reverses their
  /// delivery order to exercise out-of-order reassembly.
  final bool reverseBurstOrder;

  /// Optional artificial link delay per frame.
  final Duration frameDelay;

  /// Optional observer invoked for every raw wire frame sent across the link.
  final void Function(String fromPeerId, String toPeerId, Uint8List wireFrame)?
      onWireFrame;

  int _txCounter = 0;
  final Set<int> _droppedOnce = <int>{};
  final Set<int> _corruptedOnce = <int>{};

  int droppedFramesCount = 0;
  int corruptedFramesCount = 0;
  int deliveredFramesCount = 0;
  int reorderedBurstsCount = 0;

  BleRadioFaultProfile({
    Set<int> dropFirstAttemptIndices = const <int>{},
    Set<int> corruptFirstAttemptIndices = const <int>{},
    this.reverseBurstOrder = false,
    this.frameDelay = Duration.zero,
    this.onWireFrame,
  })  : dropFirstAttemptIndices = Set<int>.unmodifiable(dropFirstAttemptIndices),
        corruptFirstAttemptIndices =
            Set<int>.unmodifiable(corruptFirstAttemptIndices);

  /// Processes one outbound wire frame according to the fault profile.
  /// Returns `null` if dropped, a mutated copy if corrupted, or an unmodified
  /// copy otherwise.
  Uint8List? apply(String fromPeerId, String toPeerId, Uint8List frame) {
    final idx = _txCounter++;
    final copy = Uint8List.fromList(frame);
    onWireFrame?.call(fromPeerId, toPeerId, Uint8List.fromList(copy));

    if (dropFirstAttemptIndices.contains(idx) && _droppedOnce.add(idx)) {
      droppedFramesCount += 1;
      return null;
    }

    if (corruptFirstAttemptIndices.contains(idx) && _corruptedOnce.add(idx)) {
      corruptedFramesCount += 1;
      if (copy.isNotEmpty) {
        // Flip a byte in the payload (or header if tiny) so CRC-16 fails.
        final targetOffset = copy.length > 14 ? copy.length - 1 : copy.length ~/ 2;
        copy[targetOffset] ^= 0xFF;
      }
      deliveredFramesCount += 1;
      return copy;
    }

    deliveredFramesCount += 1;
    return copy;
  }
}

final class _AdvertisingRecord {
  final String peerId;
  final String? deviceId;
  final String? displayName;
  final BleBeacon beacon;
  final int rssi;
  final DateTime advertisedAt;
  WifiUpgradeOffer? wifiUpgradeOffer;

  _AdvertisingRecord({
    required this.peerId,
    required this.deviceId,
    required this.displayName,
    required this.beacon,
    required this.rssi,
    required this.advertisedAt,
    required this.wifiUpgradeOffer,
  });

  BleDiscoveredPeer toDiscoveredPeer() => BleDiscoveredPeer(
        peerId: peerId,
        deviceId: deviceId,
        displayName: displayName,
        beacon: beacon,
        rssi: rssi,
        discoveredAt: advertisedAt,
        wifiUpgradeOffer: wifiUpgradeOffer,
      );
}

/// In-process physical-layer BLE radio fabric connecting multiple
/// [SimulatedBleGattAdapter] instances. Passes ONLY raw bytes and GATT
/// connection lifecycles — all framing, CRC-16, compression, AEAD encryption,
/// NACK retransmission, and replay protection run for real above this layer.
final class SimulatedBleGattNetwork {
  final Map<String, SimulatedBleGattAdapter> _adapters =
      <String, SimulatedBleGattAdapter>{};
  final Map<String, _AdvertisingRecord> _advertisements =
      <String, _AdvertisingRecord>{};

  BleRadioFaultProfile? _faultProfile;

  SimulatedBleGattNetwork({BleRadioFaultProfile? faultProfile})
      : _faultProfile = faultProfile;

  BleRadioFaultProfile? get faultProfile => _faultProfile;

  void setFaultProfile(BleRadioFaultProfile? profile) {
    _faultProfile = profile;
  }

  SimulatedBleGattAdapter createAdapter({
    required String peerId,
    BlePlatformCapabilities capabilities = const BlePlatformCapabilities(),
    int rssi = -58,
  }) {
    final adapter = SimulatedBleGattAdapter._(
      network: this,
      peerId: peerId,
      platformCapabilities: capabilities,
      rssi: rssi,
    );
    _adapters[peerId] = adapter;
    return adapter;
  }

  void _publishAdvertisement(_AdvertisingRecord record) {
    _advertisements[record.peerId] = record;
    for (final adapter in _adapters.values) {
      if (adapter.peerId != record.peerId && adapter._isScanning) {
        adapter._emitDiscovered(record.toDiscoveredPeer());
      }
    }
  }

  void _removeAdvertisement(String peerId) {
    _advertisements.remove(peerId);
  }

  void _updateWifiUpgradeOffer(String peerId, WifiUpgradeOffer? offer) {
    final rec = _advertisements[peerId];
    if (rec != null) {
      rec.wifiUpgradeOffer = offer;
      for (final adapter in _adapters.values) {
        if (adapter.peerId != peerId && adapter._isScanning) {
          adapter._emitDiscovered(rec.toDiscoveredPeer());
        }
      }
    }
  }

  List<BleDiscoveredPeer> _discoverFor(String requesterPeerId) {
    return _advertisements.values
        .where((rec) => rec.peerId != requesterPeerId)
        .map((rec) => rec.toDiscoveredPeer())
        .toList(growable: false);
  }

  Future<BleGattConnection> _connect({
    required SimulatedBleGattAdapter initiator,
    required String targetPeerId,
    required int desiredMtu,
  }) async {
    final target = _adapters[targetPeerId];
    assertDomain(
      target != null,
      'BLE_PEER_UNREACHABLE',
      'BLE peer "$targetPeerId" not found on radio fabric',
    );
    final serverHandler = target!._serverHandler;
    assertDomain(
      serverHandler != null,
      'BLE_GATT_SERVER_OFFLINE',
      'BLE peer "$targetPeerId" GATT server is not running',
    );

    final negotiatedMtu = initiator.platformCapabilities.negotiateMtu(
      target.platformCapabilities.maxMtu,
      desiredMtu,
    );

    late final _SimulatedBleGattConnection clientConn;
    late final _SimulatedBleGattConnection serverConn;

    clientConn = _SimulatedBleGattConnection(
      localPeerId: initiator.peerId,
      peerId: target.peerId,
      initialMtu: negotiatedMtu,
      network: this,
      readUpgradeOffer: () async => _advertisements[target.peerId]?.wifiUpgradeOffer,
    );
    serverConn = _SimulatedBleGattConnection(
      localPeerId: target.peerId,
      peerId: initiator.peerId,
      initialMtu: negotiatedMtu,
      network: this,
      readUpgradeOffer: () async => _advertisements[initiator.peerId]?.wifiUpgradeOffer,
    );

    clientConn._attachPeer(serverConn);
    serverConn._attachPeer(clientConn);

    await serverHandler!(serverConn);
    return clientConn;
  }
}

/// Real byte-pipe [BleGattAdapter] implementation attached to a
/// [SimulatedBleGattNetwork] for offline peer testing and local loopback.
final class SimulatedBleGattAdapter implements BleGattAdapter {
  final SimulatedBleGattNetwork _network;
  final String peerId;
  final int rssi;

  @override
  final BlePlatformCapabilities platformCapabilities;

  final StreamController<BleDiscoveredPeer> _discoveredController =
      StreamController<BleDiscoveredPeer>.broadcast();

  bool _isScanning = false;
  BleIncomingConnectionHandler? _serverHandler;
  Timer? _scanTimer;

  SimulatedBleGattAdapter._({
    required SimulatedBleGattNetwork network,
    required this.peerId,
    required this.platformCapabilities,
    required this.rssi,
  }) : _network = network;

  @override
  Stream<BleDiscoveredPeer> get discoveredPeers => _discoveredController.stream;

  void _emitDiscovered(BleDiscoveredPeer peer) {
    if (!_discoveredController.isClosed) {
      _discoveredController.add(peer);
    }
  }

  /// Dynamically updates the advertised Wi-Fi upgrade offer (e.g., when a
  /// blackout ends and Wi-Fi LAN comes online mid-session).
  void updateWifiUpgradeOffer(WifiUpgradeOffer? offer) {
    _network._updateWifiUpgradeOffer(peerId, offer);
  }

  @override
  Future<void> startAdvertising(
    BleBeacon beacon, {
    String? deviceId,
    String? displayName,
    WifiUpgradeOffer? wifiUpgradeOffer,
  }) async {
    _network._publishAdvertisement(_AdvertisingRecord(
      peerId: peerId,
      deviceId: deviceId,
      displayName: displayName,
      beacon: beacon,
      rssi: rssi,
      advertisedAt: DateTime.now().toUtc(),
      wifiUpgradeOffer: wifiUpgradeOffer,
    ));
  }

  @override
  Future<void> stopAdvertising() async {
    _network._removeAdvertisement(peerId);
  }

  @override
  Future<void> startScanning({Duration? timeout}) async {
    _isScanning = true;
    _scanTimer?.cancel();
    for (final peer in _network._discoverFor(peerId)) {
      _emitDiscovered(peer);
    }
    if (timeout != null) {
      _scanTimer = Timer(timeout, () {
        _isScanning = false;
      });
    }
  }

  @override
  Future<void> stopScanning() async {
    _scanTimer?.cancel();
    _isScanning = false;
  }

  @override
  Future<List<BleDiscoveredPeer>> currentDiscoveredPeers() async =>
      _network._discoverFor(peerId);

  @override
  Future<BleGattConnection> connect(
    String peerId, {
    int desiredMtu = BleProtocolLimits.ble5PreferredMtu,
  }) =>
      _network._connect(
        initiator: this,
        targetPeerId: peerId,
        desiredMtu: desiredMtu,
      );

  @override
  Future<void> startGattServer({
    required BleIncomingConnectionHandler onIncomingConnection,
  }) async {
    _serverHandler = onIncomingConnection;
  }

  @override
  Future<void> stopGattServer() async {
    _serverHandler = null;
  }

  @override
  Future<void> dispose() async {
    _scanTimer?.cancel();
    _isScanning = false;
    _serverHandler = null;
    _network._removeAdvertisement(peerId);
    _network._adapters.remove(peerId);
    await _discoveredController.close();
  }
}

final class _SimulatedBleGattConnection implements BleGattConnection {
  final String localPeerId;
  @override
  final String peerId;
  final SimulatedBleGattNetwork network;
  final Future<WifiUpgradeOffer?> Function() readUpgradeOffer;

  int _negotiatedMtu;
  bool _connected = true;
  _SimulatedBleGattConnection? _remote;

  final StreamController<Uint8List> _incoming =
      StreamController<Uint8List>.broadcast();
  final List<Uint8List> _reorderBuffer = <Uint8List>[];

  _SimulatedBleGattConnection({
    required this.localPeerId,
    required this.peerId,
    required int initialMtu,
    required this.network,
    required this.readUpgradeOffer,
  }) : _negotiatedMtu = initialMtu;

  void _attachPeer(_SimulatedBleGattConnection remote) {
    _remote = remote;
  }

  @override
  int get negotiatedMtu => _negotiatedMtu;

  @override
  bool get isConnected => _connected && (_remote?._connected ?? false);

  @override
  Stream<Uint8List> get incomingFrames => _incoming.stream;

  @override
  Future<int> requestMtu(int desiredMtu) async {
    assertDomain(
      desiredMtu >= BleProtocolLimits.minMtu &&
          desiredMtu <= BleProtocolLimits.maxMtu,
      'INVALID_BLE_MTU',
      'Requested MTU out of range: $desiredMtu',
    );
    _negotiatedMtu = desiredMtu;
    if (_remote != null) {
      _remote!._negotiatedMtu = desiredMtu;
    }
    return _negotiatedMtu;
  }

  @override
  Future<WifiUpgradeOffer?> readWifiUpgradeOffer() => readUpgradeOffer();

  @override
  Future<void> writeFrame(Uint8List frame) async {
    assertDomain(_connected, 'BLE_DISCONNECTED', 'BLE GATT connection is closed');
    final remote = _remote;
    if (remote == null || !remote._connected) {
      throw const DomainError('BLE_DISCONNECTED', 'Remote BLE peer disconnected');
    }

    final profile = network.faultProfile;
    if (profile != null && profile.frameDelay > Duration.zero) {
      await Future<void>.delayed(profile.frameDelay);
    }

    final processed = profile == null
        ? Uint8List.fromList(frame)
        : profile.apply(localPeerId, peerId, frame);
    if (processed == null) {
      // Simulated radio frame drop.
      return;
    }

    // Exercise out-of-order delivery when reverseBurstOrder is enabled:
    // buffer DATA frames until an endOfBurst frame or non-DATA control frame arrives,
    // then deliver the buffered DATA frames in reversed order!
    if (profile != null && profile.reverseBurstOrder && processed.length >= 10) {
      final typeCode = processed[1] & 0x0F;
      final flags = (processed[8] << 8) | processed[9];
      final isData = typeCode == BleFrameType.data.code;
      final isEndOfBurst = (flags & BleFrameFlags.endOfBurst) != 0;
      if (isData && !isEndOfBurst) {
        _reorderBuffer.add(processed);
        return;
      }
      if (isData && isEndOfBurst && _reorderBuffer.isNotEmpty) {
        // Put the buffered non-final frames in reverse order, then emit endOfBurst last
        // (or include it in reverse so endOfBurst arrives early and middle frames arrive late!).
        final batch = <Uint8List>[..._reorderBuffer.reversed, processed];
        _reorderBuffer.clear();
        profile.reorderedBurstsCount += 1;
        for (final f in batch) {
          remote._deliverRaw(f);
        }
        return;
      }
      if (_reorderBuffer.isNotEmpty) {
        final flushed = _reorderBuffer.reversed.toList(growable: false);
        _reorderBuffer.clear();
        for (final f in flushed) {
          remote._deliverRaw(f);
        }
      }
    }

    remote._deliverRaw(processed);
  }

  void _deliverRaw(Uint8List frame) {
    if (!_connected || _incoming.isClosed) return;
    scheduleMicrotask(() {
      if (_connected && !_incoming.isClosed) {
        _incoming.add(frame);
      }
    });
  }

  @override
  Future<void> close() async {
    if (!_connected) return;
    _connected = false;
    _reorderBuffer.clear();
    await _incoming.close();
    final remote = _remote;
    if (remote != null && remote._connected) {
      remote._connected = false;
      await remote._incoming.close();
    }
  }
}
