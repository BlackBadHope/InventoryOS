import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_enterprise/inventory_enterprise.dart';
import 'package:inventory_sync/inventory_sync.dart';

/// Channel names shared identically between Dart, Android Kotlin, and iOS Swift.
abstract final class HardwareBridgeChannels {
  static const String methodChannelName = 'com.inventoryos/hardware_bridge';
  static const String bleEventsChannelName = 'com.inventoryos/hardware_ble_events';
}

/// Snapshot of native hardware capabilities reported by the host OS.
@immutable
final class HardwareCapabilities {
  const HardwareCapabilities({
    required this.available,
    required this.platform,
    required this.sdkInt,
    required this.wifi,
    required this.gps,
    required this.bleCentral,
    required this.blePeripheral,
    required this.bluetoothClassicPrinter,
    this.bleGattPrinter = false,
    this.bluetoothEnabled = false,
    this.locationPermissionGranted = false,
    this.bluetoothScanPermissionGranted = false,
    this.bluetoothConnectPermissionGranted = false,
    this.bluetoothAdvertisePermissionGranted = false,
  });

  factory HardwareCapabilities.unavailable({String? platform}) {
    final resolvedPlatform = platform ??
        (kIsWeb ? 'web' : Platform.operatingSystem);
    return HardwareCapabilities(
      available: false,
      platform: resolvedPlatform,
      sdkInt: 0,
      wifi: false,
      gps: false,
      bleCentral: false,
      blePeripheral: false,
      bluetoothClassicPrinter: false,
    );
  }

  factory HardwareCapabilities.fromMap(Map<Object?, Object?> map) {
    final perms = map['permissions'] is Map
        ? Map<Object?, Object?>.from(map['permissions'] as Map)
        : const <Object?, Object?>{};
    return HardwareCapabilities(
      available: map['ok'] != false,
      platform: (map['platform'] as String?) ?? 'unknown',
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      wifi: map['wifi'] == true,
      gps: map['gps'] == true,
      bleCentral: map['bleCentral'] == true,
      blePeripheral: map['blePeripheral'] == true,
      bluetoothClassicPrinter: map['bluetoothClassicPrinter'] == true,
      bleGattPrinter: map['bleGattPrinter'] == true,
      bluetoothEnabled: map['bluetoothEnabled'] == true,
      locationPermissionGranted: perms['location'] == true,
      bluetoothScanPermissionGranted: perms['bluetoothScan'] == true,
      bluetoothConnectPermissionGranted: perms['bluetoothConnect'] == true,
      bluetoothAdvertisePermissionGranted: perms['bluetoothAdvertise'] == true,
    );
  }

  final bool available;
  final String platform;
  final int sdkInt;
  final bool wifi;
  final bool gps;
  final bool bleCentral;
  final bool blePeripheral;
  final bool bluetoothClassicPrinter;
  final bool bleGattPrinter;
  final bool bluetoothEnabled;
  final bool locationPermissionGranted;
  final bool bluetoothScanPermissionGranted;
  final bool bluetoothConnectPermissionGranted;
  final bool bluetoothAdvertisePermissionGranted;

  bool get supportsBluetoothPrinter => bluetoothClassicPrinter || bleGattPrinter;
}

/// Live Wi-Fi SSID/BSSID observation returned by the native bridge.
@immutable
final class WifiContextTelemetry {
  const WifiContextTelemetry({
    required this.ok,
    this.ssid,
    this.bssid,
    this.connected = false,
    this.permissionGranted = false,
    this.errorCode,
    this.errorMessage,
    required this.observedAt,
  });

  factory WifiContextTelemetry.unavailable({
    String errorCode = 'BRIDGE_UNAVAILABLE',
    String? errorMessage,
    DateTime? now,
  }) =>
      WifiContextTelemetry(
        ok: false,
        errorCode: errorCode,
        errorMessage: errorMessage,
        observedAt: (now ?? DateTime.now()).toUtc(),
      );

  factory WifiContextTelemetry.fromMap(Map<Object?, Object?> map) {
    final rawSsid = (map['ssid'] as String?)?.trim();
    final ssid = (rawSsid == null || rawSsid.isEmpty) ? null : rawSsid;
    final rawBssid = (map['bssid'] as String?)?.trim();
    final bssid = (rawBssid == null || rawBssid.isEmpty) ? null : rawBssid;
    return WifiContextTelemetry(
      ok: map['ok'] == true && ssid != null,
      ssid: ssid,
      bssid: bssid,
      connected: map['connected'] == true,
      permissionGranted: map['permissionGranted'] == true,
      errorCode: map['errorCode'] as String?,
      errorMessage: map['errorMessage'] as String?,
      observedAt: _parseIsoUtc(map['observedAtIso'] as String?),
    );
  }

  final bool ok;
  final String? ssid;
  final String? bssid;
  final bool connected;
  final bool permissionGranted;
  final String? errorCode;
  final String? errorMessage;
  final DateTime observedAt;
}

/// Live GPS / fused location fix returned by the native bridge.
@immutable
final class GpsLocationFix {
  const GpsLocationFix({
    required this.ok,
    this.latitude,
    this.longitude,
    this.accuracyMeters,
    this.provider,
    this.errorCode,
    this.errorMessage,
    required this.observedAt,
  });

  factory GpsLocationFix.unavailable({
    String errorCode = 'BRIDGE_UNAVAILABLE',
    String? errorMessage,
    DateTime? now,
  }) =>
      GpsLocationFix(
        ok: false,
        errorCode: errorCode,
        errorMessage: errorMessage,
        observedAt: (now ?? DateTime.now()).toUtc(),
      );

  factory GpsLocationFix.fromMap(Map<Object?, Object?> map) {
    final lat = (map['latitude'] as num?)?.toDouble();
    final lon = (map['longitude'] as num?)?.toDouble();
    final acc = (map['accuracyMeters'] as num?)?.toDouble();
    return GpsLocationFix(
      ok: map['ok'] == true && lat != null && lon != null,
      latitude: lat,
      longitude: lon,
      accuracyMeters: acc,
      provider: map['provider'] as String?,
      errorCode: map['errorCode'] as String?,
      errorMessage: map['errorMessage'] as String?,
      observedAt: _parseIsoUtc(map['observedAtIso'] as String?),
    );
  }

  final bool ok;
  final double? latitude;
  final double? longitude;
  final double? accuracyMeters;
  final String? provider;
  final String? errorCode;
  final String? errorMessage;
  final DateTime observedAt;
}

/// Combined live Wi-Fi & GPS telemetry observation.
@immutable
final class LivePerimeterTelemetry {
  const LivePerimeterTelemetry({
    required this.wifi,
    required this.gps,
    required this.snapshot,
  });

  final WifiContextTelemetry wifi;
  final GpsLocationFix gps;
  final DeviceContextSnapshot snapshot;

  bool get hasLiveWifi => wifi.ok && wifi.ssid != null;
  bool get hasLiveGps => gps.ok && gps.latitude != null && gps.longitude != null;
  bool get hasAnyLiveSignal => hasLiveWifi || hasLiveGps;
}

/// Bonded Bluetooth printer metadata from Android/iOS.
@immutable
final class BondedBluetoothPrinter {
  const BondedBluetoothPrinter({
    required this.name,
    required this.address,
    required this.type,
  });

  factory BondedBluetoothPrinter.fromMap(Map<Object?, Object?> map) {
    final address = (map['address'] as String?)?.trim() ?? '';
    final rawName = (map['name'] as String?)?.trim();
    return BondedBluetoothPrinter(
      name: (rawName != null && rawName.isNotEmpty) ? rawName : address,
      address: address,
      type: (map['type'] as String?)?.trim() ?? 'unknown',
    );
  }

  final String name;
  final String address;
  final String type;

  @override
  bool operator ==(Object other) =>
      other is BondedBluetoothPrinter &&
      other.address == address &&
      other.name == name &&
      other.type == type;

  @override
  int get hashCode => Object.hash(address, name, type);
}

/// Result of enumerating bonded Bluetooth printers.
@immutable
final class BondedPrintersResult {
  const BondedPrintersResult({
    required this.ok,
    required this.printers,
    this.errorCode,
    this.errorMessage,
  });

  final bool ok;
  final List<BondedBluetoothPrinter> printers;
  final String? errorCode;
  final String? errorMessage;

  bool get permissionDenied => errorCode == 'PERMISSION_DENIED';
}

/// Result of a native raw Bluetooth print transfer.
@immutable
final class NativePrintResult {
  const NativePrintResult({
    required this.ok,
    this.address,
    this.bytesWritten = 0,
    this.errorCode,
    this.errorMessage,
  });

  final bool ok;
  final String? address;
  final int bytesWritten;
  final String? errorCode;
  final String? errorMessage;

  bool get permissionDenied => errorCode == 'PERMISSION_DENIED';
}

/// Typed BLE event emitted by the native `com.inventoryos/hardware_ble_events` EventChannel.
@immutable
sealed class NativeBleEvent {
  const NativeBleEvent({required this.observedAt});
  final DateTime observedAt;

  static NativeBleEvent? tryFromDynamic(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<Object?, Object?>.from(raw);
    final type = map['type'] as String?;
    final ts = _parseIsoUtc(map['timestampIso'] as String?);
    switch (type) {
      case 'beacon':
        final peerId = (map['peerId'] as String?)?.trim();
        if (peerId == null || peerId.isEmpty) return null;
        return NativeBleBeaconEvent(
          peerId: peerId,
          displayName: map['displayName'] as String?,
          rssi: (map['rssi'] as num?)?.toInt() ?? -60,
          serviceUuid:
              (map['serviceUuid'] as String?) ?? BleBeacon.defaultServiceUuid,
          beaconBytes: _asUint8List(map['beaconBytes']),
          observedAt: ts,
        );
      case 'frame':
        final peerId = (map['peerId'] as String?)?.trim();
        final frameBytes = _asUint8List(map['frameBytes']);
        if (peerId == null || peerId.isEmpty || frameBytes.isEmpty) return null;
        return NativeBleFrameEvent(
          peerId: peerId,
          frameBytes: frameBytes,
          direction: (map['direction'] as String?) ?? 'incoming',
          observedAt: ts,
        );
      case 'connectionState':
        final peerId = (map['peerId'] as String?)?.trim();
        if (peerId == null || peerId.isEmpty) return null;
        return NativeBleConnectionStateEvent(
          peerId: peerId,
          connected: map['connected'] == true,
          role: (map['role'] as String?) ?? 'peripheral',
          observedAt: ts,
        );
      default:
        return null;
    }
  }
}

final class NativeBleBeaconEvent extends NativeBleEvent {
  const NativeBleBeaconEvent({
    required this.peerId,
    this.displayName,
    required this.rssi,
    required this.serviceUuid,
    required this.beaconBytes,
    required super.observedAt,
  });

  final String peerId;
  final String? displayName;
  final int rssi;
  final String serviceUuid;
  final Uint8List beaconBytes;
}

final class NativeBleFrameEvent extends NativeBleEvent {
  const NativeBleFrameEvent({
    required this.peerId,
    required this.frameBytes,
    required this.direction,
    required super.observedAt,
  });

  final String peerId;
  final Uint8List frameBytes;
  final String direction;
}

final class NativeBleConnectionStateEvent extends NativeBleEvent {
  const NativeBleConnectionStateEvent({
    required this.peerId,
    required this.connected,
    required this.role,
    required super.observedAt,
  });

  final String peerId;
  final bool connected;
  final String role;
}

/// Typed platform bridge wrapping `com.inventoryos/hardware_bridge` and
/// `com.inventoryos/hardware_ble_events`. Degrades gracefully on Windows,
/// Linux, macOS, and headless widget tests without throwing uncaught exceptions.
class NativeHardwareBridge {
  NativeHardwareBridge({
    MethodChannel? methodChannel,
    EventChannel? bleEventsChannel,
  })  : _methodChannel = methodChannel ??
            const MethodChannel(HardwareBridgeChannels.methodChannelName),
        _bleEventsChannel = bleEventsChannel ??
            const EventChannel(HardwareBridgeChannels.bleEventsChannelName);

  final MethodChannel _methodChannel;
  final EventChannel _bleEventsChannel;

  Stream<NativeBleEvent>? _bleEventsBroadcast;

  /// Broadcast stream of native BLE beacon/frame/connection events.
  /// Never throws on desktop/headless tests where no native stream handler exists.
  Stream<NativeBleEvent> get bleEvents {
    return _bleEventsBroadcast ??= _createSafeBleEventStream();
  }

  Stream<NativeBleEvent> _createSafeBleEventStream() {
    late StreamController<NativeBleEvent> controller;
    StreamSubscription<dynamic>? sub;

    controller = StreamController<NativeBleEvent>.broadcast(
      onListen: () {
        try {
          sub = _bleEventsChannel.receiveBroadcastStream().listen(
            (dynamic raw) {
              final event = NativeBleEvent.tryFromDynamic(raw);
              if (event != null && !controller.isClosed) {
                controller.add(event);
              }
            },
            onError: (Object error) {
              // Gracefully swallow MissingPluginException / unavailable stream on desktop.
              if (error is MissingPluginException || error is PlatformException) {
                return;
              }
            },
          );
        } on MissingPluginException {
          // Desktop / headless test environment without native event channel.
        } on PlatformException {
          // Unavailable on this host.
        }
      },
      onCancel: () async {
        await sub?.cancel();
        sub = null;
      },
    );
    return controller.stream;
  }

  Future<Map<Object?, Object?>?> _invokeMap(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      final dynamic raw = await _methodChannel.invokeMethod<dynamic>(
        method,
        arguments,
      );
      if (raw is Map) {
        return Map<Object?, Object?>.from(raw);
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      return <Object?, Object?>{
        'ok': false,
        'errorCode': e.code,
        'errorMessage': e.message ?? e.code,
      };
    }
  }

  Future<HardwareCapabilities> getHardwareCapabilities() async {
    final map = await _invokeMap('getHardwareCapabilities');
    if (map == null) {
      return HardwareCapabilities.unavailable();
    }
    return HardwareCapabilities.fromMap(map);
  }

  Future<WifiContextTelemetry> readWifiContext() async {
    final map = await _invokeMap('readWifiContext');
    if (map == null) {
      return WifiContextTelemetry.unavailable();
    }
    return WifiContextTelemetry.fromMap(map);
  }

  Future<GpsLocationFix> readGpsLocation({bool requestFresh = false}) async {
    final map = await _invokeMap(
      'readGpsLocation',
      <String, Object?>{'requestFresh': requestFresh},
    );
    if (map == null) {
      return GpsLocationFix.unavailable();
    }
    return GpsLocationFix.fromMap(map);
  }

  /// Reads live Wi-Fi SSID and GPS fix and assembles a [DeviceContextSnapshot]
  /// suitable for direct evaluation by [AccessPolicyEvaluator].
  Future<LivePerimeterTelemetry> readLivePerimeterTelemetry({
    required String deviceId,
    bool requestFreshGps = false,
    DateTime? fallbackNow,
  }) async {
    final results = await Future.wait<Object>(<Future<Object>>[
      readWifiContext(),
      readGpsLocation(requestFresh: requestFreshGps),
    ]);
    final wifi = results[0] as WifiContextTelemetry;
    final gps = results[1] as GpsLocationFix;
    final observedAt = gps.ok
        ? gps.observedAt
        : (wifi.ok ? wifi.observedAt : (fallbackNow ?? DateTime.now()).toUtc());

    final snapshot = DeviceContextSnapshot(
      deviceId: deviceId,
      wifiSsid: wifi.ssid,
      gpsLat: gps.latitude,
      gpsLon: gps.longitude,
      gpsAccuracyMeters: gps.accuracyMeters,
      observedAt: observedAt,
    );
    return LivePerimeterTelemetry(wifi: wifi, gps: gps, snapshot: snapshot);
  }

  Future<bool> bleStartAdvertising({
    required Uint8List beaconBytes,
    String serviceUuid = BleBeacon.defaultServiceUuid,
    String deltaCharacteristicUuid = BleMeshTransport.gattDeltaCharacteristicUuid,
    String upgradeCharacteristicUuid =
        BleMeshTransport.gattUpgradeCharacteristicUuid,
    String? deviceId,
    String? displayName,
    String? wifiUpgradeJson,
  }) async {
    final map = await _invokeMap('bleStartAdvertising', <String, Object?>{
      'serviceUuid': serviceUuid,
      'deltaCharacteristicUuid': deltaCharacteristicUuid,
      'upgradeCharacteristicUuid': upgradeCharacteristicUuid,
      'beaconBytes': beaconBytes,
      'deviceId': ?deviceId,
      'displayName': ?displayName,
      'wifiUpgradeJson': ?wifiUpgradeJson,
    });
    return map != null && map['ok'] == true;
  }

  Future<bool> bleStopAdvertising() async {
    final map = await _invokeMap('bleStopAdvertising');
    return map != null && map['ok'] == true;
  }

  Future<bool> bleStartScan({
    String serviceUuid = BleBeacon.defaultServiceUuid,
    Duration? timeout,
  }) async {
    final map = await _invokeMap('bleStartScan', <String, Object?>{
      'serviceUuid': serviceUuid,
      if (timeout != null) 'timeoutMs': timeout.inMilliseconds,
    });
    return map != null && map['ok'] == true;
  }

  Future<bool> bleStopScan() async {
    final map = await _invokeMap('bleStopScan');
    return map != null && map['ok'] == true;
  }

  Future<bool> bleSendFrame({
    required String peerId,
    required Uint8List frameBytes,
    String serviceUuid = BleBeacon.defaultServiceUuid,
    String characteristicUuid = BleMeshTransport.gattDeltaCharacteristicUuid,
  }) async {
    final map = await _invokeMap('bleSendFrame', <String, Object?>{
      'peerId': peerId,
      'frameBytes': frameBytes,
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
    });
    return map != null && map['ok'] == true;
  }

  Future<BondedPrintersResult> listBondedPrinters() async {
    final map = await _invokeMap('listBondedPrinters');
    if (map == null) {
      return const BondedPrintersResult(
        ok: false,
        printers: <BondedBluetoothPrinter>[],
        errorCode: 'BRIDGE_UNAVAILABLE',
        errorMessage: 'Native Bluetooth printer bridge is unavailable on this platform',
      );
    }
    final rawList = map['printers'] as List<dynamic>? ?? const <dynamic>[];
    final printers = rawList
        .whereType<Map>()
        .map((m) => BondedBluetoothPrinter.fromMap(Map<Object?, Object?>.from(m)))
        .where((p) => p.address.isNotEmpty)
        .toList(growable: false);
    return BondedPrintersResult(
      ok: map['ok'] == true,
      printers: printers,
      errorCode: map['errorCode'] as String?,
      errorMessage: map['errorMessage'] as String?,
    );
  }

  Future<NativePrintResult> printRawBytes({
    required String address,
    required Uint8List bytes,
  }) async {
    final map = await _invokeMap('printRawBytes', <String, Object?>{
      'address': address,
      'bytes': bytes,
    });
    if (map == null) {
      return const NativePrintResult(
        ok: false,
        errorCode: 'BRIDGE_UNAVAILABLE',
        errorMessage: 'Native Bluetooth printer bridge is unavailable on this platform',
      );
    }
    return NativePrintResult(
      ok: map['ok'] == true,
      address: (map['address'] as String?) ?? address,
      bytesWritten: (map['bytesWritten'] as num?)?.toInt() ?? 0,
      errorCode: map['errorCode'] as String?,
      errorMessage: map['errorMessage'] as String?,
    );
  }
}

/// Riverpod provider exposing [NativeHardwareBridge] (overrideable in tests).
final nativeHardwareBridgeProvider = Provider<NativeHardwareBridge>(
  (ref) => NativeHardwareBridge(),
);

// ---------------------------------------------------------------------------
// Native BLE GATT Radio Adapter (implements BleGattAdapter from inventory_sync)
// ---------------------------------------------------------------------------

final class _NativeBleGattConnection implements BleGattConnection {
  _NativeBleGattConnection({
    required this.peerId,
    required NativeHardwareBridge bridge,
    required int initialMtu,
    WifiUpgradeOffer? wifiUpgradeOffer,
    required VoidCallback onClosed,
  })  : _bridge = bridge,
        _negotiatedMtu = initialMtu,
        _wifiUpgradeOffer = wifiUpgradeOffer,
        _onClosed = onClosed;

  @override
  final String peerId;
  final NativeHardwareBridge _bridge;
  final WifiUpgradeOffer? _wifiUpgradeOffer;
  final VoidCallback _onClosed;
  final StreamController<Uint8List> _incomingController =
      StreamController<Uint8List>.broadcast();

  int _negotiatedMtu;
  bool _connected = true;

  @override
  int get negotiatedMtu => _negotiatedMtu;

  @override
  bool get isConnected => _connected;

  @override
  Stream<Uint8List> get incomingFrames => _incomingController.stream;

  void deliverIncomingFrame(Uint8List frame) {
    if (_connected && !_incomingController.isClosed) {
      _incomingController.add(frame);
    }
  }

  @override
  Future<void> writeFrame(Uint8List frame) async {
    if (!_connected) {
      throw DomainError('BLE_DISCONNECTED', 'BLE GATT connection to $peerId is closed');
    }
    final ok = await _bridge.bleSendFrame(peerId: peerId, frameBytes: frame);
    if (!ok) {
      throw DomainError(
        'BLE_SEND_FAILED',
        'Native BLE bridge failed to transmit frame to $peerId',
      );
    }
  }

  @override
  Future<int> requestMtu(int desiredMtu) async {
    _negotiatedMtu = desiredMtu.clamp(
      BleProtocolLimits.minMtu,
      BleProtocolLimits.maxMtu,
    );
    return _negotiatedMtu;
  }

  @override
  Future<WifiUpgradeOffer?> readWifiUpgradeOffer() async => _wifiUpgradeOffer;

  @override
  Future<void> close() async {
    if (!_connected) return;
    _connected = false;
    _onClosed();
    await _incomingController.close();
  }
}

/// Bridges [BleMeshTransport] & [SyncTransportOrchestrator] (`BleGattAdapter`)
/// over the native Android/iOS [NativeHardwareBridge].
class NativeBleRadioAdapter implements BleGattAdapter {
  NativeBleRadioAdapter({
    required NativeHardwareBridge bridge,
    BlePlatformCapabilities? capabilities,
  })  : _bridge = bridge,
        _capabilities = capabilities ??
            (!kIsWeb && Platform.isIOS
                ? const BlePlatformCapabilities.iosDefault()
                : const BlePlatformCapabilities.androidDefault()) {
    _eventSub = _bridge.bleEvents.listen(_handleNativeEvent);
  }

  final NativeHardwareBridge _bridge;
  final BlePlatformCapabilities _capabilities;

  final StreamController<BleDiscoveredPeer> _discoveredPeersController =
      StreamController<BleDiscoveredPeer>.broadcast();
  final Map<String, BleDiscoveredPeer> _discoveredPeers =
      <String, BleDiscoveredPeer>{};
  final Map<String, _NativeBleGattConnection> _connections =
      <String, _NativeBleGattConnection>{};

  StreamSubscription<NativeBleEvent>? _eventSub;
  BleIncomingConnectionHandler? _incomingHandler;
  Timer? _scanTimeoutTimer;
  bool _disposed = false;

  @override
  BlePlatformCapabilities get platformCapabilities => _capabilities;

  @override
  Stream<BleDiscoveredPeer> get discoveredPeers =>
      _discoveredPeersController.stream;

  void _handleNativeEvent(NativeBleEvent event) {
    if (_disposed) return;
    if (event is NativeBleBeaconEvent) {
      final beacon = _decodeOrFallbackBeacon(event);
      final peer = BleDiscoveredPeer(
        peerId: event.peerId,
        displayName: event.displayName,
        beacon: beacon,
        rssi: event.rssi,
        discoveredAt: event.observedAt,
      );
      _discoveredPeers[event.peerId] = peer;
      if (!_discoveredPeersController.isClosed) {
        _discoveredPeersController.add(peer);
      }
      return;
    }

    if (event is NativeBleFrameEvent) {
      var conn = _connections[event.peerId];
      if (conn == null && _incomingHandler != null) {
        conn = _openConnectionEntry(
          event.peerId,
          mtu: _capabilities.preferredMtu,
        );
        final handler = _incomingHandler!;
        unawaited(handler(conn));
      }
      conn?.deliverIncomingFrame(event.frameBytes);
      return;
    }

    if (event is NativeBleConnectionStateEvent && !event.connected) {
      final existing = _connections.remove(event.peerId);
      if (existing != null) {
        unawaited(existing.close());
      }
    }
  }

  BleBeacon _decodeOrFallbackBeacon(NativeBleBeaconEvent event) {
    if (event.beaconBytes.length == BleBeacon.compactByteLength) {
      try {
        return BleBeacon.decodeCompactBytes(
          event.beaconBytes,
          serviceUuid: event.serviceUuid,
        );
      } catch (_) {
        // Fallback if peer broadcast partial/custom service data
      }
    }
    return BleBeacon.fromDevice(
      serviceUuid: event.serviceUuid,
      deviceId: event.peerId,
      hlc: Hlc(
        physicalMs: event.observedAt.millisecondsSinceEpoch,
        logical: 0,
        nodeId: event.peerId,
      ),
      wifiCapable: false,
    );
  }

  _NativeBleGattConnection _openConnectionEntry(
    String peerId, {
    required int mtu,
  }) {
    final existing = _connections[peerId];
    if (existing != null && existing.isConnected) return existing;
    final discovered = _discoveredPeers[peerId];
    final conn = _NativeBleGattConnection(
      peerId: peerId,
      bridge: _bridge,
      initialMtu: _capabilities.negotiateMtu(_capabilities.maxMtu, mtu),
      wifiUpgradeOffer: discovered?.wifiUpgradeOffer,
      onClosed: () => _connections.remove(peerId),
    );
    _connections[peerId] = conn;
    return conn;
  }

  @override
  Future<void> startAdvertising(
    BleBeacon beacon, {
    String? deviceId,
    String? displayName,
    WifiUpgradeOffer? wifiUpgradeOffer,
  }) async {
    await _bridge.bleStartAdvertising(
      serviceUuid: beacon.serviceUuid,
      beaconBytes: beacon.encodeCompactBytes(),
      deviceId: deviceId,
      displayName: displayName,
      wifiUpgradeJson:
          wifiUpgradeOffer == null ? null : jsonEncode(wifiUpgradeOffer.toJson()),
    );
  }

  @override
  Future<void> stopAdvertising() async {
    await _bridge.bleStopAdvertising();
  }

  @override
  Future<void> startScanning({Duration? timeout}) async {
    _scanTimeoutTimer?.cancel();
    await _bridge.bleStartScan(timeout: timeout);
    if (timeout != null) {
      _scanTimeoutTimer = Timer(timeout, () {
        unawaited(stopScanning());
      });
    }
  }

  @override
  Future<void> stopScanning() async {
    _scanTimeoutTimer?.cancel();
    _scanTimeoutTimer = null;
    await _bridge.bleStopScan();
  }

  @override
  Future<List<BleDiscoveredPeer>> currentDiscoveredPeers() async =>
      List<BleDiscoveredPeer>.unmodifiable(_discoveredPeers.values);

  @override
  Future<BleGattConnection> connect(
    String peerId, {
    int desiredMtu = BleProtocolLimits.ble5PreferredMtu,
  }) async {
    return _openConnectionEntry(peerId, mtu: desiredMtu);
  }

  @override
  Future<void> startGattServer({
    required BleIncomingConnectionHandler onIncomingConnection,
  }) async {
    _incomingHandler = onIncomingConnection;
  }

  @override
  Future<void> stopGattServer() async {
    _incomingHandler = null;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _scanTimeoutTimer?.cancel();
    await _eventSub?.cancel();
    final active = _connections.values.toList(growable: false);
    _connections.clear();
    for (final c in active) {
      await c.close();
    }
    await stopScanning();
    await stopAdvertising();
    await _discoveredPeersController.close();
  }
}

// ---------------------------------------------------------------------------
// Native Bluetooth Thermal Printer Transport (implements BluetoothPrinterPort)
// ---------------------------------------------------------------------------

/// Connects [BluetoothThermalPrinterAdapter] ESC/POS and ZPL byte payloads to
/// bonded Bluetooth thermal printers via [NativeHardwareBridge].
class NativeBluetoothThermalPrinterTransport implements BluetoothPrinterPort {
  NativeBluetoothThermalPrinterTransport({
    required NativeHardwareBridge bridge,
    BondedBluetoothPrinter? selectedPrinter,
  })  : _bridge = bridge,
        _selectedPrinter = selectedPrinter;

  final NativeHardwareBridge _bridge;
  BondedBluetoothPrinter? _selectedPrinter;
  List<BondedBluetoothPrinter> _bondedPrinters = const <BondedBluetoothPrinter>[];
  NativePrintResult? _lastPrintResult;

  BondedBluetoothPrinter? get selectedPrinter => _selectedPrinter;
  List<BondedBluetoothPrinter> get bondedPrinters => _bondedPrinters;
  NativePrintResult? get lastPrintResult => _lastPrintResult;

  @override
  bool get isConnected => _selectedPrinter != null;

  void selectPrinter(BondedBluetoothPrinter? printer) {
    _selectedPrinter = printer;
  }

  Future<BondedPrintersResult> refreshBondedPrinters() async {
    final res = await _bridge.listBondedPrinters();
    if (res.ok) {
      _bondedPrinters = res.printers;
      if (_selectedPrinter != null &&
          !_bondedPrinters.any((p) => p.address == _selectedPrinter!.address)) {
        _selectedPrinter = null;
      }
    }
    return res;
  }

  @override
  Future<void> writeBytes(Uint8List data) async {
    final target = _selectedPrinter;
    if (target == null) {
      throw DomainError(
        'PRINTER_DISCONNECTED',
        'No bonded Bluetooth thermal printer selected',
      );
    }
    final res = await _bridge.printRawBytes(
      address: target.address,
      bytes: data,
    );
    _lastPrintResult = res;
    if (!res.ok) {
      throw DomainError(
        res.errorCode ?? 'PRINTER_IO_ERROR',
        res.errorMessage ?? 'Failed to print to ${target.name}',
      );
    }
  }
}

// ---------------------------------------------------------------------------
// Internal parsing helpers
// ---------------------------------------------------------------------------

DateTime _parseIsoUtc(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return DateTime.now().toUtc();
  }
  return DateTime.tryParse(raw.trim())?.toUtc() ?? DateTime.now().toUtc();
}

Uint8List _asUint8List(Object? raw) {
  if (raw is Uint8List) return raw;
  if (raw is List<int>) return Uint8List.fromList(raw);
  if (raw is List) {
    return Uint8List.fromList(
      raw.whereType<num>().map((n) => n.toInt() & 0xFF).toList(growable: false),
    );
  }
  return Uint8List(0);
}
