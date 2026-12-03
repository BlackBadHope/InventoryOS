import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';

import '../transports/wifi_lan_transport.dart';

/// Compact UDP multicast discovery packet for `_inventoryos._tcp` LAN peers.
@immutable
final class LanDiscoveryPacket {
  static const String serviceType = WifiLanTransport.mdnsServiceType;
  static const String kindAnnounce = 'announce';
  static const String kindQuery = 'query';

  final String kind;
  final String serviceTypeTag;
  final LanPeerAdvertisement? advertisement;

  const LanDiscoveryPacket.announce(LanPeerAdvertisement ad)
      : kind = kindAnnounce,
        serviceTypeTag = serviceType,
        advertisement = ad;

  const LanDiscoveryPacket.query()
      : kind = kindQuery,
        serviceTypeTag = serviceType,
        advertisement = null;

  List<int> encodeBytes() {
    final map = <String, Object?>{
      'v': 1,
      'svc': serviceTypeTag,
      'kind': kind,
      if (advertisement != null)
        'ad': <String, Object?>{
          'serviceName': advertisement!.serviceName,
          'deviceId': advertisement!.deviceId,
          'host': advertisement!.host,
          'port': advertisement!.port,
          'protocolVersion': advertisement!.protocolVersion,
          'tlsFingerprintSha256': advertisement!.tlsFingerprintSha256,
          'useTls': advertisement!.useTls,
        },
    };
    return utf8.encode(jsonEncode(map));
  }

  static LanDiscoveryPacket? tryDecodeBytes(List<int> bytes) {
    if (bytes.isEmpty || bytes.length > 4096) return null;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<Object?, Object?>) return null;
      if (decoded['svc'] != serviceType) return null;
      final kind = decoded['kind'];
      if (kind == kindQuery) {
        return const LanDiscoveryPacket.query();
      }
      if (kind == kindAnnounce) {
        final rawAd = decoded['ad'];
        if (rawAd is! Map<Object?, Object?>) return null;
        final serviceName = rawAd['serviceName'] as String? ?? '';
        final deviceId = rawAd['deviceId'] as String? ?? '';
        final host = rawAd['host'] as String? ?? '';
        final port = rawAd['port'] as int?;
        final protocolVersion = rawAd['protocolVersion'] as String? ?? 'sync-v1';
        final fp = rawAd['tlsFingerprintSha256'] as String? ?? '';
        final useTls = rawAd['useTls'] as bool? ?? false;
        if (deviceId.trim().isEmpty || host.trim().isEmpty || port == null || port <= 0 || port > 65535) {
          return null;
        }
        return LanDiscoveryPacket.announce(
          LanPeerAdvertisement(
            serviceName: serviceName.isEmpty ? deviceId : serviceName,
            deviceId: deviceId,
            host: host,
            port: port,
            protocolVersion: protocolVersion,
            tlsFingerprintSha256: fp,
            useTls: useTls,
          ),
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}

/// Optional process-local fallback directory used strictly when OS UDP multicast
/// is unavailable (e.g., restricted sandbox or guest Wi-Fi with multicast blocked).
final class LocalLanDiscoveryFallbackBus {
  static final LocalLanDiscoveryFallbackBus instance = LocalLanDiscoveryFallbackBus._();

  LocalLanDiscoveryFallbackBus._();

  final Map<String, LanPeerAdvertisement> _advertisements = <String, LanPeerAdvertisement>{};

  void register(LanPeerAdvertisement ad) {
    _advertisements[ad.deviceId] = ad;
  }

  void unregister(String deviceId) {
    _advertisements.remove(deviceId);
  }

  List<LanPeerAdvertisement> snapshot({String? excludeDeviceId}) {
    return List<LanPeerAdvertisement>.unmodifiable(
      _advertisements.values.where((a) => excludeDeviceId == null || a.deviceId != excludeDeviceId),
    );
  }

  void clearForTesting() {
    _advertisements.clear();
  }
}

/// Real UDP multicast (`224.0.0.251`) announcer/browser for `_inventoryos._tcp`
/// LAN peers with graceful fallback when OS multicast sockets are unavailable.
final class UdpMulticastLanDiscoveryDriver implements LanDiscoveryDriver {
  static final InternetAddress mdnsMulticastGroup = InternetAddress('224.0.0.251');
  static const int defaultDiscoveryPort = 53318;

  final String? localDeviceId;
  final InternetAddress multicastGroup;
  final int discoveryPort;
  final Duration announceInterval;
  final bool enableLocalFallback;
  final LocalLanDiscoveryFallbackBus _fallbackBus;

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _sub;
  Timer? _announceTimer;
  LanPeerAdvertisement? _currentAd;
  final Map<String, LanPeerAdvertisement> _seenPeers = <String, LanPeerAdvertisement>{};
  bool _multicastFallbackActive = false;
  String? _lastSocketError;

  UdpMulticastLanDiscoveryDriver({
    this.localDeviceId,
    InternetAddress? multicastGroup,
    this.discoveryPort = defaultDiscoveryPort,
    this.announceInterval = const Duration(seconds: 2),
    this.enableLocalFallback = true,
    LocalLanDiscoveryFallbackBus? fallbackBus,
  })  : multicastGroup = multicastGroup ?? mdnsMulticastGroup,
        _fallbackBus = fallbackBus ?? LocalLanDiscoveryFallbackBus.instance;

  bool get isMulticastFallbackActive => _multicastFallbackActive;
  String? get lastSocketError => _lastSocketError;

  Future<bool> _ensureSocket() async {
    if (_socket != null) return true;
    try {
      final sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
      );
      sock.broadcastEnabled = true;
      sock.multicastHops = 1;
      sock.multicastLoopback = true;
      try {
        sock.joinMulticast(multicastGroup);
      } catch (e) {
        _lastSocketError = e.toString();
        _multicastFallbackActive = true;
      }
      _socket = sock;
      _sub = sock.listen(_onSocketEvent, onError: (Object err) {
        _lastSocketError = err.toString();
        _multicastFallbackActive = true;
      });
      return true;
    } catch (e) {
      _lastSocketError = e.toString();
      _multicastFallbackActive = true;
      return false;
    }
  }

  void _onSocketEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final sock = _socket;
    if (sock == null) return;
    final datagram = sock.receive();
    if (datagram == null) return;
    final packet = LanDiscoveryPacket.tryDecodeBytes(datagram.data);
    if (packet == null) return;

    if (packet.kind == LanDiscoveryPacket.kindQuery) {
      final ad = _currentAd;
      if (ad != null) {
        _sendPacket(LanDiscoveryPacket.announce(ad), target: datagram.address, port: datagram.port);
      }
      return;
    }

    final ad = packet.advertisement;
    if (ad == null) return;
    if (localDeviceId != null && ad.deviceId == localDeviceId) return;
    _seenPeers[ad.deviceId] = ad;
  }

  void _sendPacket(
    LanDiscoveryPacket packet, {
    InternetAddress? target,
    int? port,
  }) {
    final sock = _socket;
    if (sock == null) return;
    try {
      sock.send(
        packet.encodeBytes(),
        target ?? multicastGroup,
        port ?? discoveryPort,
      );
    } catch (e) {
      _lastSocketError = e.toString();
      _multicastFallbackActive = true;
    }
  }

  @override
  Future<void> advertiseSelf(LanPeerAdvertisement advertisement) async {
    _currentAd = advertisement;
    if (enableLocalFallback) {
      _fallbackBus.register(advertisement);
    }
    final bound = await _ensureSocket();
    if (bound) {
      _sendPacket(LanDiscoveryPacket.announce(advertisement));
      _announceTimer?.cancel();
      _announceTimer = Timer.periodic(announceInterval, (_) {
        final ad = _currentAd;
        if (ad != null) {
          _sendPacket(LanDiscoveryPacket.announce(ad));
        }
      });
    }
  }

  @override
  Future<List<LanPeerAdvertisement>> discoverPeers({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final bound = await _ensureSocket();
    if (bound) {
      _sendPacket(const LanDiscoveryPacket.query());
      await Future<void>.delayed(timeout);
    } else if (timeout > Duration.zero) {
      final shortWait = timeout < const Duration(milliseconds: 50)
          ? timeout
          : const Duration(milliseconds: 50);
      await Future<void>.delayed(shortWait);
    }

    final merged = <String, LanPeerAdvertisement>{..._seenPeers};
    if (enableLocalFallback) {
      for (final ad in _fallbackBus.snapshot(excludeDeviceId: localDeviceId)) {
        merged.putIfAbsent(ad.deviceId, () => ad);
      }
    }
    if (localDeviceId != null) {
      merged.remove(localDeviceId);
    }
    return List<LanPeerAdvertisement>.unmodifiable(merged.values);
  }

  @override
  Future<void> stopAdvertising() async {
    _announceTimer?.cancel();
    _announceTimer = null;
    final ad = _currentAd;
    _currentAd = null;
    if (enableLocalFallback && ad != null) {
      _fallbackBus.unregister(ad.deviceId);
    }
    await _sub?.cancel();
    _sub = null;
    _socket?.close();
    _socket = null;
  }
}

/// High-level mDNS / Bonjour LAN discovery service managing peer discovery,
/// self-advertisement, manually paired peers, and reactive peer list streams.
final class LanDiscoveryService {
  final LanDiscoveryDriver driver;
  final Map<String, LanPeerAdvertisement> _discovered = <String, LanPeerAdvertisement>{};
  final Map<String, LanPeerAdvertisement> _manualPeers = <String, LanPeerAdvertisement>{};
  final StreamController<List<LanPeerAdvertisement>> _controller =
      StreamController<List<LanPeerAdvertisement>>.broadcast();
  bool _disposed = false;

  LanDiscoveryService({
    LanDiscoveryDriver? driver,
    String? localDeviceId,
  }) : driver = driver ?? UdpMulticastLanDiscoveryDriver(localDeviceId: localDeviceId);

  Stream<List<LanPeerAdvertisement>> get peersStream => _controller.stream;

  List<LanPeerAdvertisement> get peers {
    final combined = <String, LanPeerAdvertisement>{
      ..._discovered,
      ..._manualPeers,
    };
    return List<LanPeerAdvertisement>.unmodifiable(combined.values);
  }

  Future<void> startAdvertising(LanPeerAdvertisement advertisement) =>
      driver.advertiseSelf(advertisement);

  Future<void> stopAdvertising() => driver.stopAdvertising();

  void registerKnownPeer(LanPeerAdvertisement peer) {
    _manualPeers[peer.deviceId] = peer;
    _emit();
  }

  void removePeer(String deviceId) {
    _discovered.remove(deviceId);
    _manualPeers.remove(deviceId);
    _emit();
  }

  Future<List<LanPeerAdvertisement>> scan({
    Duration timeout = const Duration(milliseconds: 300),
  }) async {
    final found = await driver.discoverPeers(timeout: timeout);
    _discovered
      ..clear()
      ..addEntries(found.map((p) => MapEntry(p.deviceId, p)));
    _emit();
    return peers;
  }

  void _emit() {
    if (!_disposed && !_controller.isClosed) {
      _controller.add(peers);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await stopAdvertising();
    await _controller.close();
  }
}
