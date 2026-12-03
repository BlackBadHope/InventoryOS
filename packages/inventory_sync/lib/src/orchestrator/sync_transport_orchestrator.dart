import 'dart:async';
import 'dart:convert';

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import '../ble/ble_gatt_adapter.dart';
import '../ble/ble_protocol.dart';
import '../causal_sync_engine.dart';
import '../sync_transport.dart';
import '../transports/ble_mesh_transport.dart';
import '../transports/http_sync_transport.dart';
import '../transports/wifi_lan_transport.dart';

/// Human-friendly local-first sync state exposed to mobile/desktop UI shells.
enum SyncConnectionState {
  offline('offline'),
  bleNearby('ble_nearby'),
  wifiLan('wifi_lan'),
  syncing('syncing'),
  synced('synced'),
  conflictAttention('conflict_attention');

  final String wireName;
  const SyncConnectionState(this.wireName);
}

/// Unified peer record merging simultaneous Wi-Fi LAN (mDNS) and BLE discovery.
@immutable
final class OrchestratedPeer {
  final String deviceId;
  final String? displayName;
  final LanPeerAdvertisement? wifiAdvertisement;
  final BleDiscoveredPeer? blePeer;
  final WifiUpgradeOffer? wifiUpgradeOffer;
  final bool isPaired;
  final bool isE2eeEnabled;
  final bool ssidMatches;
  final DateTime lastSeenAt;

  const OrchestratedPeer({
    required this.deviceId,
    this.displayName,
    this.wifiAdvertisement,
    this.blePeer,
    this.wifiUpgradeOffer,
    this.isPaired = false,
    this.isE2eeEnabled = false,
    this.ssidMatches = false,
    required this.lastSeenAt,
  });

  bool get hasWifiLan => wifiAdvertisement != null;
  bool get hasBle => blePeer != null;
  bool get canUpgradeBleToWifi =>
      wifiAdvertisement != null || (wifiUpgradeOffer != null && ssidMatches);

  String? get wifiHost => wifiAdvertisement?.host ?? wifiUpgradeOffer?.host;
  int? get wifiPort => wifiAdvertisement?.port ?? wifiUpgradeOffer?.port;
  String? get blePeerId => blePeer?.peerId;
  int? get bleRssi => blePeer?.rssi;
  int? get remoteHlcHint => blePeer?.beacon.hlcHint;

  OrchestratedPeer copyWith({
    String? displayName,
    LanPeerAdvertisement? wifiAdvertisement,
    bool clearWifiAdvertisement = false,
    BleDiscoveredPeer? blePeer,
    bool clearBlePeer = false,
    WifiUpgradeOffer? wifiUpgradeOffer,
    bool clearWifiUpgradeOffer = false,
    bool? isPaired,
    bool? isE2eeEnabled,
    bool? ssidMatches,
    DateTime? lastSeenAt,
  }) =>
      OrchestratedPeer(
        deviceId: deviceId,
        displayName: displayName ?? this.displayName,
        wifiAdvertisement: clearWifiAdvertisement
            ? null
            : (wifiAdvertisement ?? this.wifiAdvertisement),
        blePeer: clearBlePeer ? null : (blePeer ?? this.blePeer),
        wifiUpgradeOffer: clearWifiUpgradeOffer
            ? null
            : (wifiUpgradeOffer ?? this.wifiUpgradeOffer),
        isPaired: isPaired ?? this.isPaired,
        isE2eeEnabled: isE2eeEnabled ?? this.isE2eeEnabled,
        ssidMatches: ssidMatches ?? this.ssidMatches,
        lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      );
}

/// Snapshot of local-first multi-transport sync status for reactive UI banners.
@immutable
final class SyncStatusSnapshot {
  final SyncConnectionState state;
  final int nearbyPeerCount;
  final int wifiPeerCount;
  final int blePeerCount;
  final SyncTransportKind? activeTransport;
  final String? activePeerDeviceId;
  final DateTime? lastSyncedAt;
  final int pendingConflictCount;
  final bool upgradedFromBleToWifi;
  final String? lastError;
  final List<OrchestratedPeer> peers;

  SyncStatusSnapshot({
    required this.state,
    required this.nearbyPeerCount,
    required this.wifiPeerCount,
    required this.blePeerCount,
    this.activeTransport,
    this.activePeerDeviceId,
    this.lastSyncedAt,
    required this.pendingConflictCount,
    this.upgradedFromBleToWifi = false,
    this.lastError,
    List<OrchestratedPeer> peers = const <OrchestratedPeer>[],
  }) : peers = List<OrchestratedPeer>.unmodifiable(peers);
}

/// Result of an orchestrated peer sync (including BLE -> Wi-Fi LAN upgrade telemetry).
@immutable
final class OrchestratedSyncResult {
  final String peerDeviceId;
  final PeerSyncResult peerResult;
  final SyncTransportKind transportUsed;
  final bool upgradedFromBleToWifi;
  final int blePulledEventsCount;
  final int wifiPulledEventsCount;
  final List<MediaChunkAck> mediaAcks;
  final Hlc hlcBefore;
  final Hlc hlcAfter;
  final int revisionBefore;
  final int revisionAfter;
  final SyncStatusSnapshot status;

  OrchestratedSyncResult({
    required this.peerDeviceId,
    required this.peerResult,
    required this.transportUsed,
    required this.upgradedFromBleToWifi,
    required this.blePulledEventsCount,
    required this.wifiPulledEventsCount,
    List<MediaChunkAck> mediaAcks = const <MediaChunkAck>[],
    required this.hlcBefore,
    required this.hlcAfter,
    required this.revisionBefore,
    required this.revisionAfter,
    required this.status,
  }) : mediaAcks = List<MediaChunkAck>.unmodifiable(mediaAcks);
}

typedef WifiTransportFactory = Future<SyncTransport> Function(
  OrchestratedPeer peer, {
  WifiUpgradeOffer? upgradeOffer,
});

typedef BleTransportFactory = Future<BleMeshTransport> Function(
  OrchestratedPeer peer,
);

/// Unified Local-First Multi-Transport Orchestrator managing Wi-Fi LAN,
/// BLE Mesh (routerless blackout fallback), and optional HTTP Host transports
/// with simultaneous peer discovery and automatic BLE -> Wi-Fi LAN upgrade
/// preserving strict HLC cursor continuity and zero duplicate events.
final class SyncTransportOrchestrator {
  final CausalSyncEngine localSyncEngine;
  final BleGattAdapter? bleAdapter;
  final Stream<List<LanPeerAdvertisement>>? wifiLanPeersStream;
  final Future<List<LanPeerAdvertisement>> Function()? discoverWifiLanPeers;
  final WifiTransportFactory? wifiTransportFactory;
  final BleTransportFactory? bleTransportFactory;
  final HttpSyncTransport? httpTransport;
  final int bleUpgradeThresholdBytes;
  final bool preferWifiLanOverBle;
  final DateTime Function() _nowUtc;

  final Map<String, OrchestratedPeer> _peers = <String, OrchestratedPeer>{};
  final Map<String, String> _deviceHashToId = <String, String>{};
  final StreamController<SyncStatusSnapshot> _statusController =
      StreamController<SyncStatusSnapshot>.broadcast();

  StreamSubscription<BleDiscoveredPeer>? _bleSub;
  StreamSubscription<List<LanPeerAdvertisement>>? _wifiSub;

  String? _localWifiSsid;
  bool _isSyncing = false;
  SyncTransportKind? _activeTransport;
  String? _activePeerDeviceId;
  DateTime? _lastSyncedAt;
  bool _lastSyncUpgraded = false;
  String? _lastError;
  late SyncStatusSnapshot _currentStatus;
  bool _disposed = false;

  SyncTransportOrchestrator({
    required this.localSyncEngine,
    this.bleAdapter,
    this.wifiLanPeersStream,
    this.discoverWifiLanPeers,
    this.wifiTransportFactory,
    this.bleTransportFactory,
    this.httpTransport,
    String? localWifiSsid,
    this.bleUpgradeThresholdBytes = 8 * 1024,
    this.preferWifiLanOverBle = true,
    DateTime Function()? nowUtc,
  })  : _localWifiSsid = localWifiSsid,
        _nowUtc = nowUtc ?? (() => DateTime.now().toUtc()) {
    _currentStatus = _buildSnapshot();
  }

  Stream<SyncStatusSnapshot> get statusStream => _statusController.stream;
  SyncStatusSnapshot get currentStatus => _currentStatus;
  String? get localWifiSsid => _localWifiSsid;

  /// Registers a paired/known peer device so compact BLE advertisement beacons
  /// (which carry an 8-byte `deviceIdHash`) resolve to the canonical `deviceId`.
  void registerKnownPeer({
    required String deviceId,
    String? displayName,
    bool isPaired = true,
    bool isE2eeEnabled = false,
  }) {
    final trimmed = deviceId.trim();
    assertDomain(trimmed.isNotEmpty, 'INVALID_DEVICE_ID', 'deviceId must be non-empty');
    final hashHex = BleBeacon.fromDevice(
      deviceId: trimmed,
      hlc: Hlc.initial(trimmed),
    ).deviceIdHashHex;
    _deviceHashToId[hashHex] = trimmed;

    final existing = _peers[trimmed];
    if (existing != null) {
      _peers[trimmed] = existing.copyWith(
        displayName: displayName ?? existing.displayName,
        isPaired: isPaired,
        isE2eeEnabled: isE2eeEnabled,
      );
    } else {
      _peers[trimmed] = OrchestratedPeer(
        deviceId: trimmed,
        displayName: displayName,
        isPaired: isPaired,
        isE2eeEnabled: isE2eeEnabled,
        lastSeenAt: _nowUtc(),
      );
    }
    _emitStatus();
  }

  /// Updates the current local Wi-Fi SSID (or `null` during a router blackout)
  /// and recomputes SSID match hints for all discovered BLE peers.
  void updateLocalWifiSsid(String? ssid) {
    _localWifiSsid = (ssid == null || ssid.trim().isEmpty) ? null : ssid.trim();
    for (final entry in _peers.entries.toList(growable: false)) {
      final peer = entry.value;
      final matches = _doesPeerSsidMatch(peer.blePeer, peer.wifiUpgradeOffer);
      _peers[entry.key] = peer.copyWith(ssidMatches: matches);
    }
    _emitStatus();
  }

  /// Replaces the currently reachable Wi-Fi LAN peer advertisements (e.g. from
  /// mDNS/Bonjour discovery or when Wi-Fi drops/recovers).
  void updateWifiLanPeers(List<LanPeerAdvertisement> advertisements) {
    final now = _nowUtc();
    final seenIds = <String>{};
    for (final adv in advertisements) {
      seenIds.add(adv.deviceId);
      final existing = _peers[adv.deviceId];
      if (existing != null) {
        _peers[adv.deviceId] = existing.copyWith(
          displayName: existing.displayName ?? adv.serviceName,
          wifiAdvertisement: adv,
          lastSeenAt: now,
        );
      } else {
        _peers[adv.deviceId] = OrchestratedPeer(
          deviceId: adv.deviceId,
          displayName: adv.serviceName,
          wifiAdvertisement: adv,
          lastSeenAt: now,
        );
      }
    }

    for (final entry in _peers.entries.toList(growable: false)) {
      if (!seenIds.contains(entry.key) && entry.value.hasWifiLan) {
        final cleared = entry.value.copyWith(clearWifiAdvertisement: true);
        if (!cleared.hasBle && !cleared.isPaired) {
          _peers.remove(entry.key);
        } else {
          _peers[entry.key] = cleared;
        }
      }
    }
    _emitStatus();
  }

  /// Clears all Wi-Fi LAN peer advertisements (simulating or reacting to Wi-Fi
  /// disconnect / blackout while preserving BLE peers).
  void clearWifiLanPeers() => updateWifiLanPeers(const <LanPeerAdvertisement>[]);

  /// Starts simultaneous Wi-Fi LAN + BLE peer discovery.
  Future<void> startDiscovery({Duration? bleScanTimeout}) async {
    await _bleSub?.cancel();
    await _wifiSub?.cancel();

    if (bleAdapter != null) {
      _bleSub = bleAdapter!.discoveredPeers.listen(_ingestBlePeer);
      await bleAdapter!.startScanning(timeout: bleScanTimeout);
      final initialBle = await bleAdapter!.currentDiscoveredPeers();
      for (final p in initialBle) {
        _ingestBlePeer(p);
      }
    }

    if (wifiLanPeersStream != null) {
      _wifiSub = wifiLanPeersStream!.listen(updateWifiLanPeers);
    }

    if (discoverWifiLanPeers != null) {
      final initialWifi = await discoverWifiLanPeers!();
      updateWifiLanPeers(initialWifi);
    }

    _emitStatus();
  }

  Future<void> stopDiscovery() async {
    await _bleSub?.cancel();
    _bleSub = null;
    await _wifiSub?.cancel();
    _wifiSub = null;
    await bleAdapter?.stopScanning();
  }

  Future<List<OrchestratedPeer>> refreshPeers() async {
    if (bleAdapter != null) {
      final blePeers = await bleAdapter!.currentDiscoveredPeers();
      for (final p in blePeers) {
        _ingestBlePeer(p);
      }
    }
    if (discoverWifiLanPeers != null) {
      final wifiPeers = await discoverWifiLanPeers!();
      updateWifiLanPeers(wifiPeers);
    }
    _emitStatus();
    return _currentStatus.peers;
  }

  Future<SyncStatusSnapshot> refreshStatus() async {
    _emitStatus();
    return _currentStatus;
  }

  /// Synchronizes local SQLite state with [peerDeviceId] using the optimal
  /// local-first transport:
  /// - Uses Wi-Fi LAN directly when reachable and preferred.
  /// - Falls back to routerless BLE Mesh when Wi-Fi is unavailable (blackout).
  /// - Automatically upgrades BLE -> Wi-Fi LAN mid-session when the peer
  ///   advertises a reachable Wi-Fi endpoint on the same SSID hash or Wi-Fi
  ///   peer discovery arrives, preserving strict HLC cursor continuity and
  ///   ZERO duplicate events!
  Future<OrchestratedSyncResult> syncWithPeer(
    String peerDeviceId, {
    required String authToken,
    required String actorId,
    List<SyncPushOperation> pendingOperations = const <SyncPushOperation>[],
    List<MediaChunk> pendingMediaChunks = const <MediaChunk>[],
    int blePullBatchSize = 20,
    int wifiPullBatchSize = 200,
    bool strictActorMode = true,
  }) async {
    await refreshPeers();
    final peer = _peers[peerDeviceId];

    final hlcBefore = localSyncEngine.engine.currentHlc;
    final revBefore = localSyncEngine.engine.currentRevision;

    final canUseDirectWifi =
        preferWifiLanOverBle &&
        peer != null &&
        peer.hasWifiLan &&
        wifiTransportFactory != null;
    final canUseBle =
        peer != null && peer.hasBle && bleTransportFactory != null;
    final canUseHttp = httpTransport != null;

    if (!canUseDirectWifi && !canUseBle && !canUseHttp) {
      _isSyncing = false;
      _activeTransport = null;
      _activePeerDeviceId = null;
      _lastError = 'No reachable transport for peer $peerDeviceId';
      _emitStatus();
      throw DomainError(
        'NO_SYNC_TRANSPORT_AVAILABLE',
        'Peer "$peerDeviceId" is not reachable over Wi-Fi LAN, BLE, or HTTP',
      );
    }

    _isSyncing = true;
    _lastError = null;
    _lastSyncUpgraded = false;
    _activePeerDeviceId = peerDeviceId;

    var blePulled = 0;
    var wifiPulled = 0;
    var upgradedFromBleToWifi = false;
    final mediaAcks = <MediaChunkAck>[];
    late final SyncTransportKind finalTransportKind;
    late final PeerSyncResult peerResult;

    try {
      if (canUseDirectWifi) {
        finalTransportKind = SyncTransportKind.wifiLan;
        _activeTransport = SyncTransportKind.wifiLan;
        _emitStatus();
        final wifiTransport = await wifiTransportFactory!(peer);
        try {
          peerResult = await localSyncEngine.syncWithTransport(
            wifiTransport,
            authToken: authToken,
            actorId: actorId,
            pendingOperations: pendingOperations,
            pullBatchSize: wifiPullBatchSize,
            strictActorMode: strictActorMode,
          );
          wifiPulled = peerResult.pulledEventsCount;
          for (final chunk in pendingMediaChunks) {
            mediaAcks.add(
              await wifiTransport.transferMediaChunk(chunk, authToken: authToken),
            );
          }
        } finally {
          await wifiTransport.close();
        }
      } else if (canUseBle) {
        _activeTransport = SyncTransportKind.bleMesh;
        _emitStatus();
        final bleTransport = await bleTransportFactory!(peer);
        final upgradingTransport = _BleToWifiUpgradingTransport(
          orchestrator: this,
          peerDeviceId: peerDeviceId,
          bleTransport: bleTransport,
          authToken: authToken,
          bleUpgradeThresholdBytes: bleUpgradeThresholdBytes,
          onUpgraded: () {
            upgradedFromBleToWifi = true;
            _lastSyncUpgraded = true;
            _activeTransport = SyncTransportKind.wifiLan;
            _emitStatus();
          },
        );
        try {
          // Use compact pullBatchSize while on BLE so a mid-session Wi-Fi
          // upgrade can cleanly take over remaining bulk pages with strict
          // revision/HLC cursor continuity and ZERO duplicate events.
          peerResult = await localSyncEngine.syncWithTransport(
            upgradingTransport,
            authToken: authToken,
            actorId: actorId,
            pendingOperations: pendingOperations,
            pullBatchSize: blePullBatchSize,
            strictActorMode: strictActorMode,
          );
          for (final chunk in pendingMediaChunks) {
            mediaAcks.add(
              await upgradingTransport.transferMediaChunk(
                chunk,
                authToken: authToken,
              ),
            );
          }
          blePulled = upgradingTransport.blePulledEventsCount;
          wifiPulled = upgradingTransport.wifiPulledEventsCount;
          upgradedFromBleToWifi = upgradingTransport.isUpgraded;
          finalTransportKind = upgradingTransport.isUpgraded
              ? SyncTransportKind.wifiLan
              : SyncTransportKind.bleMesh;
        } finally {
          await upgradingTransport.close();
        }
      } else {
        finalTransportKind = SyncTransportKind.httpHost;
        _activeTransport = SyncTransportKind.httpHost;
        _emitStatus();
        peerResult = await localSyncEngine.syncWithTransport(
          httpTransport!,
          authToken: authToken,
          actorId: actorId,
          pendingOperations: pendingOperations,
          pullBatchSize: wifiPullBatchSize,
          strictActorMode: strictActorMode,
        );
        for (final chunk in pendingMediaChunks) {
          mediaAcks.add(
            await httpTransport!.transferMediaChunk(chunk, authToken: authToken),
          );
        }
      }

      _lastSyncedAt = _nowUtc();
      _isSyncing = false;
      _activeTransport = finalTransportKind;
      _lastSyncUpgraded = upgradedFromBleToWifi;
      _emitStatus();

      return OrchestratedSyncResult(
        peerDeviceId: peerDeviceId,
        peerResult: peerResult,
        transportUsed: finalTransportKind,
        upgradedFromBleToWifi: upgradedFromBleToWifi,
        blePulledEventsCount: blePulled,
        wifiPulledEventsCount: wifiPulled,
        mediaAcks: mediaAcks,
        hlcBefore: hlcBefore,
        hlcAfter: localSyncEngine.engine.currentHlc,
        revisionBefore: revBefore,
        revisionAfter: localSyncEngine.engine.currentRevision,
        status: _currentStatus,
      );
    } catch (err) {
      _isSyncing = false;
      _lastError = err.toString();
      _emitStatus();
      rethrow;
    }
  }

  /// Resolves a Wi-Fi LAN transport upgrade target for [peerDeviceId] if
  /// either (a) mDNS/LAN discovery sees the peer on Wi-Fi, OR (b) the peer's
  /// BLE beacon / GATT upgrade offer advertises a reachable endpoint on the
  /// same SSID hash as [_localWifiSsid].
  Future<SyncTransport?> _tryBuildUpgradedWifiTransport({
    required String peerDeviceId,
    required BleMeshTransport bleTransport,
    required String reason,
    required int estimatedBytes,
  }) async {
    if (wifiTransportFactory == null) return null;

    // 1. Check live Wi-Fi LAN discovery first (e.g., Wi-Fi recovered mid-session).
    if (discoverWifiLanPeers != null) {
      final latestWifi = await discoverWifiLanPeers!();
      updateWifiLanPeers(latestWifi);
    }
    final latestPeer = _peers[peerDeviceId];
    if (latestPeer != null && latestPeer.hasWifiLan) {
      return wifiTransportFactory!(latestPeer);
    }

    // 2. Probe BLE GATT upgrade characteristic / beacon offer and verify SSID hash match.
    final probedOffer = await bleTransport.probeWifiUpgradeOffer(
      reason: reason,
      estimatedBytes: estimatedBytes,
    );
    final effectiveOffer = probedOffer ?? latestPeer?.wifiUpgradeOffer;
    if (effectiveOffer == null || latestPeer == null) return null;

    final ssidMatches = _doesPeerSsidMatch(latestPeer.blePeer, effectiveOffer);
    if (!ssidMatches) {
      return null;
    }
    final updatedPeer = latestPeer.copyWith(
      wifiUpgradeOffer: effectiveOffer,
      ssidMatches: true,
    );
    _peers[peerDeviceId] = updatedPeer;
    return wifiTransportFactory!(updatedPeer, upgradeOffer: effectiveOffer);
  }

  void _ingestBlePeer(BleDiscoveredPeer discovered) {
    final resolvedDeviceId = discovered.deviceId ??
        _deviceHashToId[discovered.beacon.deviceIdHashHex] ??
        discovered.peerId;
    final ssidMatches =
        _doesPeerSsidMatch(discovered, discovered.wifiUpgradeOffer);
    final existing = _peers[resolvedDeviceId];
    if (existing != null) {
      _peers[resolvedDeviceId] = existing.copyWith(
        displayName: existing.displayName ?? discovered.displayName,
        blePeer: discovered,
        wifiUpgradeOffer: discovered.wifiUpgradeOffer ?? existing.wifiUpgradeOffer,
        ssidMatches: ssidMatches,
        lastSeenAt: discovered.discoveredAt,
      );
    } else {
      _peers[resolvedDeviceId] = OrchestratedPeer(
        deviceId: resolvedDeviceId,
        displayName: discovered.displayName,
        blePeer: discovered,
        wifiUpgradeOffer: discovered.wifiUpgradeOffer,
        ssidMatches: ssidMatches,
        lastSeenAt: discovered.discoveredAt,
      );
    }
    _emitStatus();
  }

  bool _doesPeerSsidMatch(
    BleDiscoveredPeer? blePeer,
    WifiUpgradeOffer? offer,
  ) {
    if (_localWifiSsid == null) return false;
    if (offer != null && offer.matchesLocalSsid(_localWifiSsid)) {
      return true;
    }
    if (blePeer != null && blePeer.beacon.matchesSsid(_localWifiSsid)) {
      return true;
    }
    return false;
  }

  int _countOpenSyncConflicts() {
    var count = 0;
    for (final task in localSyncEngine.engine.state.tasks.values) {
      if (task.kind == TaskKind.syncConflict && task.status == TaskStatus.open) {
        count += 1;
      }
    }
    return count;
  }

  SyncStatusSnapshot _buildSnapshot() {
    final activePeers = _peers.values
        .where((p) => p.hasWifiLan || p.hasBle)
        .toList(growable: false);
    final wifiCount = activePeers.where((p) => p.hasWifiLan).length;
    final bleCount = activePeers.where((p) => p.hasBle).length;
    final conflictCount = _countOpenSyncConflicts();

    final SyncConnectionState state;
    if (_isSyncing) {
      state = SyncConnectionState.syncing;
    } else if (conflictCount > 0) {
      state = SyncConnectionState.conflictAttention;
    } else if (_lastSyncedAt != null &&
        (wifiCount > 0 || bleCount > 0 || httpTransport != null)) {
      state = SyncConnectionState.synced;
    } else if (wifiCount > 0) {
      state = SyncConnectionState.wifiLan;
    } else if (bleCount > 0) {
      state = SyncConnectionState.bleNearby;
    } else if (httpTransport != null && _lastSyncedAt != null) {
      state = SyncConnectionState.synced;
    } else {
      state = SyncConnectionState.offline;
    }

    final effectiveTransport = _activeTransport ??
        (wifiCount > 0
            ? SyncTransportKind.wifiLan
            : (bleCount > 0
                ? SyncTransportKind.bleMesh
                : (httpTransport != null ? SyncTransportKind.httpHost : null)));

    return SyncStatusSnapshot(
      state: state,
      nearbyPeerCount: activePeers.length,
      wifiPeerCount: wifiCount,
      blePeerCount: bleCount,
      activeTransport: effectiveTransport,
      activePeerDeviceId: _activePeerDeviceId,
      lastSyncedAt: _lastSyncedAt,
      pendingConflictCount: conflictCount,
      upgradedFromBleToWifi: _lastSyncUpgraded,
      lastError: _lastError,
      peers: _peers.values.toList(growable: false),
    );
  }

  void _emitStatus() {
    _currentStatus = _buildSnapshot();
    if (!_disposed && !_statusController.isClosed) {
      _statusController.add(_currentStatus);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await stopDiscovery();
    await _statusController.close();
  }
}

/// Internal delegating [SyncTransport] used by [SyncTransportOrchestrator] to
/// start on BLE Mesh and transparently upgrade mid-session to Wi-Fi LAN while
/// preserving strict HLC cursor continuity and zero duplicate events.
final class _BleToWifiUpgradingTransport implements SyncTransport {
  final SyncTransportOrchestrator orchestrator;
  final String peerDeviceId;
  final BleMeshTransport bleTransport;
  final String authToken;
  final int bleUpgradeThresholdBytes;
  final void Function() onUpgraded;

  SyncTransport? _wifiTransport;
  SyncHandshakeRequest? _lastHandshakeRequest;
  int blePulledEventsCount = 0;
  int wifiPulledEventsCount = 0;
  int _blePullCalls = 0;

  _BleToWifiUpgradingTransport({
    required this.orchestrator,
    required this.peerDeviceId,
    required this.bleTransport,
    required this.authToken,
    required this.bleUpgradeThresholdBytes,
    required this.onUpgraded,
  });

  bool get isUpgraded => _wifiTransport != null;

  @override
  SyncTransportCapabilities get capabilities =>
      _wifiTransport?.capabilities ?? bleTransport.capabilities;

  Future<bool> _maybeUpgrade({
    required String reason,
    required int estimatedBytes,
  }) async {
    if (_wifiTransport != null) return true;
    final candidate = await orchestrator._tryBuildUpgradedWifiTransport(
      peerDeviceId: peerDeviceId,
      bleTransport: bleTransport,
      reason: reason,
      estimatedBytes: estimatedBytes,
    );
    if (candidate == null) return false;

    // Perform handshake over the upgraded Wi-Fi LAN transport so HLC & auth
    // session state stay synchronized across the transport boundary.
    final lastHs = _lastHandshakeRequest;
    if (lastHs != null) {
      final upgradedHs = await candidate.handshake(SyncHandshakeRequest(
        protocolVersion: lastHs.protocolVersion,
        deviceId: lastHs.deviceId,
        authToken: lastHs.authToken,
        clientHlc: orchestrator.localSyncEngine.engine.currentHlc,
        lastKnownRevision: orchestrator.localSyncEngine.engine.currentRevision,
        capabilities: lastHs.capabilities,
      ));
      orchestrator.localSyncEngine.engine.receiveRemoteHlc(upgradedHs.serverHlc);
    }

    _wifiTransport = candidate;
    onUpgraded();
    return true;
  }

  @override
  Future<SyncHandshakeResponse> handshake(SyncHandshakeRequest request) async {
    _lastHandshakeRequest = request;
    // Always start the BLE session with a real BLE handshake so routerless
    // fallback works and BLE upgrade signaling can be negotiated.
    return bleTransport.handshake(request);
  }

  @override
  Future<SyncPullResponse> pull(
    SyncPullRequest request, {
    required String authToken,
  }) async {
    if (_wifiTransport != null) {
      final resp = await _wifiTransport!.pull(request, authToken: authToken);
      wifiPulledEventsCount += resp.events.length;
      return resp;
    }

    // After the first BLE pull batch (or if Wi-Fi is already advertised on the
    // same SSID and more bulk pages remain), seamlessly upgrade to Wi-Fi LAN.
    if (_blePullCalls >= 1) {
      final upgraded = await _maybeUpgrade(
        reason: 'bulk_delta_pull_upgrade',
        estimatedBytes: bleUpgradeThresholdBytes + 1,
      );
      if (upgraded) {
        final resp = await _wifiTransport!.pull(request, authToken: authToken);
        wifiPulledEventsCount += resp.events.length;
        return resp;
      }
    }

    _blePullCalls += 1;
    final resp = await bleTransport.pull(request, authToken: authToken);
    blePulledEventsCount += resp.events.length;

    // If more events remain (`hasMore`), proactively upgrade for the next batch!
    if (resp.hasMore) {
      await _maybeUpgrade(
        reason: 'remaining_bulk_deltas_after_ble_slice',
        estimatedBytes: bleUpgradeThresholdBytes + 1,
      );
    }
    return resp;
  }

  @override
  Future<SyncPushResponse> push(
    SyncPushRequest request, {
    required String authToken,
  }) async {
    if (_wifiTransport != null) {
      return _wifiTransport!.push(request, authToken: authToken);
    }
    final estimatedBytes =
        utf8.encode(jsonEncode(SyncV1JsonCodec.encodePushRequest(request))).length;
    if (estimatedBytes > bleUpgradeThresholdBytes) {
      final upgraded = await _maybeUpgrade(
        reason: 'push_delta_exceeds_ble_budget',
        estimatedBytes: estimatedBytes,
      );
      if (upgraded) {
        return _wifiTransport!.push(request, authToken: authToken);
      }
    }
    return bleTransport.push(request, authToken: authToken);
  }

  @override
  Future<MediaChunkAck> transferMediaChunk(
    MediaChunk chunk, {
    required String authToken,
  }) async {
    final upgraded = await _maybeUpgrade(
      reason: 'media_chunk_requires_wifi_lan',
      estimatedBytes: chunk.totalBytes,
    );
    assertDomain(
      upgraded && _wifiTransport != null,
      'BLE_WIFI_UPGRADE_REQUIRED',
      'Media chunk transfer requires reachable Wi-Fi LAN upgrade on same SSID',
    );
    return _wifiTransport!.transferMediaChunk(chunk, authToken: authToken);
  }

  @override
  Future<void> close() async {
    await _wifiTransport?.close();
    await bleTransport.close();
  }
}
