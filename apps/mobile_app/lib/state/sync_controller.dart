import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_core/inventory_core.dart' hide DeviceIdentity;
import 'package:inventory_sync/inventory_sync.dart';

import '../core/platform/ble_platform_adapter.dart';
import '../core/platform/lan_discovery_adapter.dart';
import 'inventory_controller.dart';

/// Optional runtime configuration for Phase 2 Sync (overrideable in tests
/// for loopback binding or BLE GATT adapter injection).
@immutable
class SyncRuntimeConfig {
  const SyncRuntimeConfig({
    this.advertiseHost,
    this.bindAddress,
    this.bindPort = 0,
    this.bleAdapter,
    this.bleTransportFactory,
    this.localWifiSsid,
    this.enableUdpDiscovery = false,
    this.deviceDisplayName = 'InventoryOS Device',
  });

  final String? advertiseHost;
  final InternetAddress? bindAddress;
  final int bindPort;
  final BleGattAdapter? bleAdapter;
  final BleTransportFactory? bleTransportFactory;
  final String? localWifiSsid;
  final bool enableUdpDiscovery;
  final String deviceDisplayName;
}

final syncRuntimeConfigProvider = Provider<SyncRuntimeConfig>(
  (ref) => const SyncRuntimeConfig(),
);

@immutable
class PairedPeerUiEntry {
  const PairedPeerUiEntry({
    required this.deviceId,
    required this.displayName,
    required this.hasWifiLan,
    required this.hasBle,
    required this.isE2eeProtected,
    required this.isRevoked,
    required this.canSyncOutbound,
    this.upgradedFromBleToWifi = false,
    this.lastSyncedAt,
  });

  final String deviceId;
  final String displayName;
  final bool hasWifiLan;
  final bool hasBle;
  final bool isE2eeProtected;
  final bool isRevoked;
  final bool canSyncOutbound;
  final bool upgradedFromBleToWifi;
  final DateTime? lastSyncedAt;
}

@immutable
class SyncUiState {
  const SyncUiState({
    required this.localDeviceId,
    required this.localDisplayName,
    required this.isHostRunning,
    required this.isSyncing,
    required this.statusSnapshot,
    required this.pairedPeers,
    required this.nearbyPeers,
    required this.e2eeSpaceIds,
    required this.bleProfile,
    this.hostPort,
    this.lastError,
  });

  final String localDeviceId;
  final String localDisplayName;
  final bool isHostRunning;
  final bool isSyncing;
  final SyncStatusSnapshot statusSnapshot;
  final List<PairedPeerUiEntry> pairedPeers;
  final List<OrchestratedPeer> nearbyPeers;
  final Set<String> e2eeSpaceIds;
  final BleRuntimeProfile bleProfile;
  final int? hostPort;
  final String? lastError;

  int get activePairedCount =>
      pairedPeers.where((p) => !p.isRevoked).length;

  int get nearbyDeviceCount =>
      statusSnapshot.nearbyPeerCount > activePairedCount
          ? statusSnapshot.nearbyPeerCount
          : activePairedCount;

  bool get hasWifiActive =>
      isHostRunning ||
      statusSnapshot.wifiPeerCount > 0 ||
      pairedPeers.any(
        (p) => !p.isRevoked && (p.hasWifiLan || p.upgradedFromBleToWifi),
      );

  bool get hasBleActive =>
      statusSnapshot.blePeerCount > 0 ||
      pairedPeers.any((p) => !p.isRevoked && p.hasBle);

  SyncUiState copyWith({
    bool? isHostRunning,
    bool? isSyncing,
    SyncStatusSnapshot? statusSnapshot,
    List<PairedPeerUiEntry>? pairedPeers,
    List<OrchestratedPeer>? nearbyPeers,
    Set<String>? e2eeSpaceIds,
    int? hostPort,
    bool clearHostPort = false,
    String? lastError,
    bool clearError = false,
  }) {
    return SyncUiState(
      localDeviceId: localDeviceId,
      localDisplayName: localDisplayName,
      isHostRunning: isHostRunning ?? this.isHostRunning,
      isSyncing: isSyncing ?? this.isSyncing,
      statusSnapshot: statusSnapshot ?? this.statusSnapshot,
      pairedPeers: pairedPeers ?? this.pairedPeers,
      nearbyPeers: nearbyPeers ?? this.nearbyPeers,
      e2eeSpaceIds: e2eeSpaceIds ?? this.e2eeSpaceIds,
      bleProfile: bleProfile,
      hostPort: clearHostPort ? null : (hostPort ?? this.hostPort),
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

@immutable
class PairedHttpHostEndpoint {
  const PairedHttpHostEndpoint({
    required this.deviceId,
    required this.displayName,
    required this.baseUri,
    required this.authToken,
    required this.boundActorId,
  });

  final String deviceId;
  final String displayName;
  final Uri baseUri;
  final String authToken;
  final String boundActorId;
}

final class _OutboundPeerCredentials {
  _OutboundPeerCredentials({
    required this.peer,
    required this.pairingSession,
    required this.authToken,
    required this.boundActorId,
    required this.masterE2eeKeyBytes,
  });

  final LanPeerAdvertisement peer;
  final LanPairingSession pairingSession;
  final String authToken;
  final String boundActorId;
  final Uint8List masterE2eeKeyBytes;
  DateTime? lastSyncedAt;
  bool upgradedFromBleToWifi = false;
}

class SyncController extends AsyncNotifier<SyncUiState> {
  DeviceIdentity? _identity;
  PairedPeerRegistry? _peerRegistry;
  E2eeSpaceKeyRing? _e2eeKeyRing;
  CausalSyncEngine? _syncEngine;
  LanSyncServer? _lanServer;
  LanDiscoveryService? _discoveryService;
  SyncTransportOrchestrator? _orchestrator;

  StreamSubscription<SyncStatusSnapshot>? _statusSub;
  final Map<String, _OutboundPeerCredentials> _outboundPeers = {};
  final Map<String, WifiLanTransport> _wsTransports = {};
  final Map<String, LanSyncEventStream> _wsStreams = {};
  final Map<String, StreamSubscription<LanSyncStreamNotification>> _wsSubs = {};
  final Map<String, String> _bleAuthTokens = {};
  final Map<String, String> _bleActorIds = {};
  final Map<String, DateTime> _lastSyncedByPeer = {};
  final Set<String> _upgradedPeerIds = {};
  final Map<String, int> _activeOrQueuedSyncCount = <String, int>{};
  final Set<String> _wsResyncRequestedPeers = <String>{};
  String _advertisedHost = '127.0.0.1';
  bool _isSyncing = false;
  String? _lastError;

  PairedPeerRegistry get peerRegistry => _peerRegistry!;
  E2eeSpaceKeyRing get e2eeKeyRing => _e2eeKeyRing!;
  SyncTransportOrchestrator get orchestrator => _orchestrator!;
  LanSyncServer? get lanServer => _lanServer;
  CausalSyncEngine get syncEngine => _syncEngine!;
  DeviceIdentity get identity => _identity!;

  /// Internal read-only view of active (non-revoked) outbound Wi-Fi LAN peers
  /// for paired SMARTIS Local Host HTTP requests. Never render [baseUri] or
  /// [authToken] in primary user-facing UI.
  List<PairedHttpHostEndpoint> get activeHttpHostEndpoints {
    final out = <PairedHttpHostEndpoint>[];
    for (final cred in _outboundPeers.values) {
      if (_peerRegistry?.isRevoked(cred.peer.deviceId) ?? false) continue;
      out.add(
        PairedHttpHostEndpoint(
          deviceId: cred.peer.deviceId,
          displayName: cred.peer.serviceName,
          baseUri: Uri(
            scheme: 'http',
            host: cred.peer.host,
            port: cred.peer.port,
          ),
          authToken: cred.authToken,
          boundActorId: cred.boundActorId,
        ),
      );
    }
    return List<PairedHttpHostEndpoint>.unmodifiable(out);
  }

  @override
  Future<SyncUiState> build() async {
    // Wait once for InventoryController to initialize its real SQLite DB & Engine.
    // Use `ref.read` (not `ref.watch`) so normal inventory writes / sync reloads
    // do NOT tear down LanSyncServer, PairedPeerRegistry, E2EE keys, or
    // SyncTransportOrchestrator mid-session.
    await ref.read(inventoryControllerProvider.future);
    final invNotifier = ref.read(inventoryControllerProvider.notifier);
    final config = ref.watch(syncRuntimeConfigProvider);
    final lanAdapter = const LanDiscoveryPlatformAdapter();
    final bleAdapter = const BlePlatformAdapter();

    ref.listen<AsyncValue<InventorySnapshot>>(
      inventoryControllerProvider,
      (previous, next) {
        if (next.hasValue && !_isSyncing && _orchestrator != null) {
          unawaited(refreshStatus());
        }
      },
    );

    ref.onDispose(() {
      unawaited(close());
    });

    final lanInfo = await lanAdapter.probe(preferredHost: config.advertiseHost);
    final bleProfile = bleAdapter.detectProfile();

    final identity = await DeviceIdentity.generate(
      deviceId: invNotifier.deviceId,
      displayName: config.deviceDisplayName,
    );
    final peerRegistry = PairedPeerRegistry();
    final pairingManager = PairingManager(
      localIdentity: identity,
      peerRegistry: peerRegistry,
      clock: invNotifier.clock,
    );
    final e2eeKeyRing = E2eeSpaceKeyRing();

    final syncEngine = CausalSyncEngine(
      engine: invNotifier.engine,
      receiptStore: invNotifier.storage,
      authProvider: peerRegistry,
      deviceId: invNotifier.deviceId,
    );

    LanDiscoveryService? discoveryService;
    if (config.enableUdpDiscovery && lanInfo.supportsUdpMulticastDiscovery) {
      discoveryService = LanDiscoveryService(
        driver: UdpMulticastLanDiscoveryDriver(),
      );
    }

    final lanServer = LanSyncServer(
      syncEngine: syncEngine,
      peerRegistry: peerRegistry,
      pairingManager: pairingManager,
      e2eeKeyRing: e2eeKeyRing,
      discoveryService: discoveryService,
      advertiseHost: lanInfo.advertisedHost,
    );

    final orchestrator = SyncTransportOrchestrator(
      localSyncEngine: syncEngine,
      bleAdapter: config.bleAdapter,
      discoverWifiLanPeers: () async {
        final discovered = <String, LanPeerAdvertisement>{};
        for (final entry in _outboundPeers.values) {
          if (!peerRegistry.isRevoked(entry.peer.deviceId)) {
            discovered[entry.peer.deviceId] = entry.peer;
          }
        }
        if (discoveryService != null) {
          try {
            final found = await discoveryService.scan(
              timeout: const Duration(milliseconds: 600),
            );
            for (final adv in found) {
              if (adv.deviceId != identity.deviceId) {
                discovered[adv.deviceId] = adv;
              }
            }
          } catch (_) {
            // Multicast unavailable in constrained network/test sandbox.
          }
        }
        return discovered.values.toList(growable: false);
      },
      wifiTransportFactory: (
        OrchestratedPeer peer, {
        WifiUpgradeOffer? upgradeOffer,
      }) async {
        final cred = _outboundPeers[peer.deviceId];
        final adv = peer.wifiAdvertisement ??
            (upgradeOffer != null
                ? LanPeerAdvertisement(
                    serviceName: peer.displayName ?? peer.deviceId,
                    deviceId: peer.deviceId,
                    host: upgradeOffer.host,
                    port: upgradeOffer.port,
                    tlsFingerprintSha256: '',
                    useTls: false,
                  )
                : cred?.peer);
        if (adv == null) {
          throw DomainError(
            'WIFI_ENDPOINT_MISSING',
            'No Wi-Fi LAN endpoint available for peer ${peer.deviceId}',
          );
        }
        return WifiLanTransport(
          peer: adv,
          pairingSession: cred?.pairingSession,
        );
      },
      bleTransportFactory: config.bleTransportFactory,
      localWifiSsid: config.localWifiSsid,
      nowUtc: () => invNotifier.clock.nowUtc(),
    );

    _identity = identity;
    _peerRegistry = peerRegistry;
    _e2eeKeyRing = e2eeKeyRing;
    _syncEngine = syncEngine;
    _discoveryService = discoveryService;
    _lanServer = lanServer;
    _orchestrator = orchestrator;
    _advertisedHost = lanInfo.advertisedHost;

    _statusSub = orchestrator.statusStream.listen((_) {
      _publishState();
    });

    if (config.bleAdapter != null) {
      await orchestrator.startDiscovery();
    }

    return _composeState(bleProfile: bleProfile);
  }

  Future<void> close() async {
    Future<void> bounded(Future<void> future) async {
      try {
        await future.timeout(const Duration(seconds: 2));
      } catch (_) {
        // Best-effort teardown when remote peer/host is already offline.
      }
    }

    final statusSub = _statusSub;
    _statusSub = null;
    if (statusSub != null) {
      await bounded(statusSub.cancel());
    }
    for (final sub in _wsSubs.values.toList(growable: false)) {
      await bounded(sub.cancel());
    }
    _wsSubs.clear();
    for (final ws in _wsStreams.values.toList(growable: false)) {
      await bounded(ws.close());
    }
    _wsStreams.clear();
    for (final wt in _wsTransports.values.toList(growable: false)) {
      await bounded(wt.close());
    }
    _wsTransports.clear();
    final server = _lanServer;
    _lanServer = null;
    if (server != null && server.isRunning) {
      await bounded(server.close());
    }
    final disc = _discoveryService;
    _discoveryService = null;
    if (disc != null) {
      await bounded(disc.dispose());
    }
    final orch = _orchestrator;
    _orchestrator = null;
    if (orch != null) {
      await bounded(orch.dispose());
    }
  }

  Future<Uri> startLocalHost() async {
    final server = _lanServer;
    if (server == null) {
      throw StateError('SyncController is not initialized');
    }
    final config = ref.read(syncRuntimeConfigProvider);
    final effectiveBindAddress = config.bindAddress ??
        (_advertisedHost == '127.0.0.1'
            ? InternetAddress.loopbackIPv4
            : InternetAddress.anyIPv4);
    final uri = await server.start(
      bindAddress: effectiveBindAddress,
      bindPort: config.bindPort,
    );
    _lastError = null;
    _publishState();
    return uri;
  }

  Future<void> stopLocalHost() async {
    final server = _lanServer;
    if (server != null && server.isRunning) {
      await server.close();
    }
    _publishState();
  }

  Future<QrPairingOffer> createPairingOffer({
    Duration ttl = const Duration(minutes: 3),
  }) async {
    final server = _lanServer;
    if (server == null) {
      throw StateError('SyncController is not initialized');
    }
    if (!server.isRunning) {
      await startLocalHost();
    }
    final invNotifier = ref.read(inventoryControllerProvider.notifier);
    return server.createPairingOffer(
      boundActorId: invNotifier.activeActorId,
      ttl: ttl,
    );
  }

  /// Completes a REAL QR pairing handshake against a remote [LanSyncServer]
  /// over HTTP (`POST /v1/pair/complete` with Ed25519 + X25519 ECDH + HKDF-SHA256).
  Future<QrPairingClientResult> pairWithQrUri(String rawUri) async {
    final identity = _identity;
    final registry = _peerRegistry;
    final orch = _orchestrator;
    if (identity == null || registry == null || orch == null) {
      throw StateError('SyncController is not initialized');
    }
    final invNotifier = ref.read(inventoryControllerProvider.notifier);
    final offer = QrPairingOffer.decodeUri(rawUri.trim());
    final result = await WifiLanTransport.pairWithOffer(
      offer: offer,
      localIdentity: identity,
      clock: invNotifier.clock,
    );

    final cred = _OutboundPeerCredentials(
      peer: result.peer,
      pairingSession: result.pairingSession,
      authToken: result.authToken,
      boundActorId: result.boundActorId,
      masterE2eeKeyBytes: result.masterE2eeKeyBytes,
    );
    _outboundPeers[result.peer.deviceId] = cred;

    registry.registerPairedPeer(
      deviceId: result.peer.deviceId,
      actorId: result.boundActorId,
      displayName: result.peer.serviceName,
      identityPublicKeyBase64: offer.identityPubKey,
      authToken: result.authToken,
      sessionMacKeyHex: result.pairingSession.derivedSessionKeyHex,
      pairedAtUtc: invNotifier.clock.nowUtc(),
      host: result.peer.host,
      port: result.peer.port,
      allowRePairRevoked: true,
    );

    // Derive E2EE space keys for any already-protected spaces using the shared master key.
    final keyRing = _e2eeKeyRing;
    if (keyRing != null) {
      for (final spaceId in keyRing.encryptedSpaceIds) {
        await keyRing.deriveAndStoreSpaceKey(
          spaceId: spaceId,
          masterKeyBytes: result.masterE2eeKeyBytes,
        );
      }
    }

    orch.registerKnownPeer(
      deviceId: result.peer.deviceId,
      displayName: result.peer.serviceName,
      isPaired: true,
      isE2eeEnabled: (keyRing?.encryptedSpaceIds.isNotEmpty ?? false),
    );
    orch.updateWifiLanPeers(
      _outboundPeers.values.map((e) => e.peer).toList(growable: false),
    );

    // Attach real WebSocket commit listener (best-effort, non-fatal if closed later).
    await _attachLiveStream(cred);

    _lastError = null;
    _publishState();
    return result;
  }

  Future<void> _attachLiveStream(_OutboundPeerCredentials cred) async {
    final existingSub = _wsSubs.remove(cred.peer.deviceId);
    await existingSub?.cancel();
    final existingWs = _wsStreams.remove(cred.peer.deviceId);
    await existingWs?.close();
    final existingTransport = _wsTransports.remove(cred.peer.deviceId);
    await existingTransport?.close();

    final transport = WifiLanTransport(
      peer: cred.peer,
      pairingSession: cred.pairingSession,
    );
    try {
      final stream = await transport.connectEventStream(
        deviceId: _identity!.deviceId,
        authToken: cred.authToken,
      );
      _wsTransports[cred.peer.deviceId] = transport;
      _wsStreams[cred.peer.deviceId] = stream;
      _wsSubs[cred.peer.deviceId] = stream.notifications.listen((_) {
        _scheduleWsSync(cred.peer.deviceId);
      });
    } catch (_) {
      await transport.close();
      // Peer WS optional; HTTP pull/push remains primary.
    }
  }

  void _scheduleWsSync(String peerDeviceId) {
    if ((_activeOrQueuedSyncCount[peerDeviceId] ?? 0) > 0) {
      // Coalesce burst WS commit notifications while a sync for this peer is
      // already active or queued; run at most one follow-up sync when done.
      _wsResyncRequestedPeers.add(peerDeviceId);
      return;
    }
    unawaited(_runWsSync(peerDeviceId));
  }

  Future<void> _runWsSync(String peerDeviceId) async {
    try {
      await syncWithPeer(peerDeviceId);
    } catch (_) {
      // Best-effort background WS sync; error state is already captured.
    }
  }

  /// Registers a BLE-capable paired peer with credentials for routerless BLE sync
  /// and automatic BLE -> Wi-Fi LAN upgrade.
  void registerBlePeerCredentials({
    required String peerDeviceId,
    required String displayName,
    required String authToken,
    required String actorId,
    bool isE2eeEnabled = false,
  }) {
    _bleAuthTokens[peerDeviceId] = authToken;
    _bleActorIds[peerDeviceId] = actorId;
    _orchestrator?.registerKnownPeer(
      deviceId: peerDeviceId,
      displayName: displayName,
      isPaired: true,
      isE2eeEnabled: isE2eeEnabled,
    );
    _publishState();
  }

  void updateLocalWifiSsid(String? ssid) {
    _orchestrator?.updateLocalWifiSsid(ssid);
    _publishState();
  }

  void updateWifiLanPeers(List<LanPeerAdvertisement> peers) {
    _orchestrator?.updateWifiLanPeers(peers);
    _publishState();
  }

  Future<void> scanNearbyPeers() async {
    await _orchestrator?.refreshPeers();
    _publishState();
  }

  Future<OrchestratedSyncResult> syncWithPeer(
    String peerDeviceId, {
    List<SyncPushOperation> pendingOperations = const <SyncPushOperation>[],
    List<MediaChunk> pendingMediaChunks = const <MediaChunk>[],
  }) async {
    final orch = _orchestrator;
    if (orch == null) {
      throw StateError('SyncController is not initialized');
    }
    final invNotifier = ref.read(inventoryControllerProvider.notifier);
    final cred = _outboundPeers[peerDeviceId];
    final authToken = cred?.authToken ?? _bleAuthTokens[peerDeviceId];
    final actorId =
        cred?.boundActorId ?? _bleActorIds[peerDeviceId] ?? invNotifier.activeActorId;

    if (authToken == null || authToken.isEmpty) {
      throw DomainError(
        'PEER_NOT_PAIRED',
        'No active pairing credentials for device $peerDeviceId',
      );
    }

    _activeOrQueuedSyncCount[peerDeviceId] =
        (_activeOrQueuedSyncCount[peerDeviceId] ?? 0) + 1;
    try {
      return await invNotifier.runSerializedMutation(() async {
        if (_orchestrator == null) {
          throw StateError('SyncController is closed');
        }
        _isSyncing = true;
        _lastError = null;
        _publishState();
        try {
          final result = await orch.syncWithPeer(
            peerDeviceId,
            authToken: authToken,
            actorId: actorId,
            pendingOperations: pendingOperations,
            pendingMediaChunks: pendingMediaChunks,
          );
          final syncedAt = invNotifier.clock.nowUtc();
          _lastSyncedByPeer[peerDeviceId] = syncedAt;
          if (cred != null) {
            cred.lastSyncedAt = syncedAt;
            if (result.upgradedFromBleToWifi) {
              cred.upgradedFromBleToWifi = true;
            }
          }
          if (result.upgradedFromBleToWifi) {
            _upgradedPeerIds.add(peerDeviceId);
          }

          // Notify local LanSyncServer listeners if new events were pulled.
          if (result.peerResult.pulledEventsCount > 0 && (_lanServer?.isRunning ?? false)) {
            _lanServer!.notifyEventsCommitted(
              originDeviceId: peerDeviceId,
            );
          }

          // Keep _isSyncing = true across reloadFromStorageUnlocked() so neither
          // local writers nor listeners observe a stale InventoryEngine revision.
          await invNotifier.reloadFromStorageUnlocked();
          await orch.refreshStatus();
          _isSyncing = false;
          _publishState();
          return result;
        } catch (e) {
          _isSyncing = false;
          _lastError = e is DomainError ? e.message : e.toString();
          _publishState();
          rethrow;
        }
      });
    } finally {
      final remaining = (_activeOrQueuedSyncCount[peerDeviceId] ?? 1) - 1;
      if (remaining <= 0) {
        _activeOrQueuedSyncCount.remove(peerDeviceId);
        if (_wsResyncRequestedPeers.remove(peerDeviceId) &&
            _orchestrator != null &&
            !(_peerRegistry?.isRevoked(peerDeviceId) ?? false) &&
            (_outboundPeers.containsKey(peerDeviceId) ||
                _bleAuthTokens.containsKey(peerDeviceId))) {
          _scheduleWsSync(peerDeviceId);
        }
      } else {
        _activeOrQueuedSyncCount[peerDeviceId] = remaining;
      }
    }
  }

  Future<void> syncAllPeers() async {
    final ids = <String>{
      ..._outboundPeers.keys,
      ..._bleAuthTokens.keys,
    };
    for (final id in ids) {
      if (_peerRegistry?.isRevoked(id) ?? false) continue;
      await syncWithPeer(id);
    }
  }

  /// Immediately revokes [deviceId] on the local [LanSyncServer] and
  /// [PairedPeerRegistry], disconnects live WebSockets, and drops outbound access.
  Future<void> revokeDevice(String deviceId) async {
    final invNotifier = ref.read(inventoryControllerProvider.notifier);
    _lanServer?.revokeDevice(deviceId);
    _peerRegistry?.revokeDevice(deviceId, nowUtc: invNotifier.clock.nowUtc());

    _outboundPeers.remove(deviceId);
    _bleAuthTokens.remove(deviceId);
    _bleActorIds.remove(deviceId);
    _upgradedPeerIds.remove(deviceId);
    _wsResyncRequestedPeers.remove(deviceId);

    final sub = _wsSubs.remove(deviceId);
    await sub?.cancel();
    final ws = _wsStreams.remove(deviceId);
    await ws?.close();
    final wt = _wsTransports.remove(deviceId);
    await wt?.close();

    _orchestrator?.registerKnownPeer(
      deviceId: deviceId,
      isPaired: false,
      isE2eeEnabled: false,
    );
    _orchestrator?.updateWifiLanPeers(
      _outboundPeers.values.map((e) => e.peer).toList(growable: false),
    );
    await _orchestrator?.refreshStatus();
    _publishState();
  }

  /// Toggles real AES-256-GCM E2EE protection for a private storage node/space.
  Future<void> toggleSpaceE2ee(String spaceId, bool enabled) async {
    final keyRing = _e2eeKeyRing;
    if (keyRing == null) return;
    if (enabled) {
      if (_outboundPeers.isNotEmpty) {
        await keyRing.deriveAndStoreSpaceKey(
          spaceId: spaceId,
          masterKeyBytes: _outboundPeers.values.first.masterE2eeKeyBytes,
        );
      } else {
        keyRing.enableSpaceEncryption(spaceId);
      }
    } else {
      keyRing.disableSpaceEncryption(spaceId);
    }

    final anyE2ee = keyRing.encryptedSpaceIds.isNotEmpty;
    for (final peerId in _outboundPeers.keys) {
      _orchestrator?.registerKnownPeer(
        deviceId: peerId,
        displayName: _outboundPeers[peerId]?.peer.serviceName,
        isPaired: true,
        isE2eeEnabled: anyE2ee,
      );
    }
    _publishState();
  }

  Future<void> refreshStatus() async {
    await _orchestrator?.refreshStatus();
    _publishState();
  }

  void _publishState() {
    final current = state.valueOrNull;
    if (current == null || _orchestrator == null) return;
    state = AsyncData(_composeState(bleProfile: current.bleProfile));
  }

  SyncUiState _composeState({required BleRuntimeProfile bleProfile}) {
    final orchStatus = _orchestrator!.currentStatus;
    final registry = _peerRegistry!;
    final keyRing = _e2eeKeyRing!;
    final anyE2ee = keyRing.encryptedSpaceIds.isNotEmpty;

    final orchById = {
      for (final p in orchStatus.peers) p.deviceId: p,
    };

    final pairedMap = <String, PairedPeerUiEntry>{};

    // 1. Outbound paired peers (paired by scanning a host QR)
    for (final entry in _outboundPeers.entries) {
      final id = entry.key;
      final cred = entry.value;
      final orchPeer = orchById[id];
      final revoked = registry.isRevoked(id);
      pairedMap[id] = PairedPeerUiEntry(
        deviceId: id,
        displayName: cred.peer.serviceName,
        hasWifiLan: true,
        hasBle: orchPeer?.hasBle ?? false,
        isE2eeProtected: anyE2ee || (orchPeer?.isE2eeEnabled ?? false),
        isRevoked: revoked,
        canSyncOutbound: !revoked,
        upgradedFromBleToWifi: cred.upgradedFromBleToWifi ||
            _upgradedPeerIds.contains(id) ||
            (orchStatus.upgradedFromBleToWifi &&
                orchStatus.activePeerDeviceId == id),
        lastSyncedAt: cred.lastSyncedAt ?? _lastSyncedByPeer[id],
      );
    }

    // 2. Inbound paired peers (peers that scanned OUR QR)
    for (final rec in registry.listPeers(includeRevoked: true)) {
      if (pairedMap.containsKey(rec.deviceId)) continue;
      final orchPeer = orchById[rec.deviceId];
      pairedMap[rec.deviceId] = PairedPeerUiEntry(
        deviceId: rec.deviceId,
        displayName: rec.displayName,
        hasWifiLan: rec.lastKnownHost != null || (orchPeer?.hasWifiLan ?? true),
        hasBle: orchPeer?.hasBle ?? false,
        isE2eeProtected: anyE2ee || (orchPeer?.isE2eeEnabled ?? false),
        isRevoked: rec.revoked || registry.isRevoked(rec.deviceId),
        canSyncOutbound: _bleAuthTokens.containsKey(rec.deviceId) && !rec.revoked,
        upgradedFromBleToWifi: _upgradedPeerIds.contains(rec.deviceId),
        lastSyncedAt: _lastSyncedByPeer[rec.deviceId],
      );
    }

    // 3. BLE-registered paired peers not yet in registry
    for (final peerId in _bleAuthTokens.keys) {
      if (pairedMap.containsKey(peerId)) continue;
      final orchPeer = orchById[peerId];
      final revoked = registry.isRevoked(peerId);
      pairedMap[peerId] = PairedPeerUiEntry(
        deviceId: peerId,
        displayName: orchPeer?.displayName ?? peerId,
        hasWifiLan: orchPeer?.hasWifiLan ?? false,
        hasBle: orchPeer?.hasBle ?? true,
        isE2eeProtected: anyE2ee || (orchPeer?.isE2eeEnabled ?? false),
        isRevoked: revoked,
        canSyncOutbound: !revoked,
        upgradedFromBleToWifi: _upgradedPeerIds.contains(peerId) ||
            (orchStatus.upgradedFromBleToWifi &&
                orchStatus.activePeerDeviceId == peerId),
        lastSyncedAt: _lastSyncedByPeer[peerId],
      );
    }

    final nearbyUnpaired = orchStatus.peers
        .where((p) =>
            !pairedMap.containsKey(p.deviceId) &&
            !registry.isRevoked(p.deviceId))
        .toList(growable: false);

    return SyncUiState(
      localDeviceId: _identity!.deviceId,
      localDisplayName: _identity!.displayName,
      isHostRunning: _lanServer?.isRunning ?? false,
      isSyncing: _isSyncing || orchStatus.state == SyncConnectionState.syncing,
      statusSnapshot: orchStatus,
      pairedPeers: pairedMap.values.toList(growable: false),
      nearbyPeers: nearbyUnpaired,
      e2eeSpaceIds: Set<String>.unmodifiable(keyRing.encryptedSpaceIds),
      bleProfile: bleProfile,
      hostPort: (_lanServer?.isRunning ?? false) ? _lanServer!.port : null,
      lastError: _lastError ?? orchStatus.lastError,
    );
  }
}

final syncControllerProvider =
    AsyncNotifierProvider<SyncController, SyncUiState>(
  SyncController.new,
);
