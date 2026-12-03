import 'dart:io';

import 'package:flutter/foundation.dart';

/// Platform capabilities for Wi-Fi LAN discovery and local sync hosting.
@immutable
class LanPlatformInfo {
  const LanPlatformInfo({
    required this.platformName,
    required this.supportsLocalServer,
    required this.supportsUdpMulticastDiscovery,
    required this.advertisedHost,
  });

  final String platformName;
  final bool supportsLocalServer;
  final bool supportsUdpMulticastDiscovery;
  final String advertisedHost;
}

/// Platform adapter resolving real local network interfaces (`NetworkInterface.list`)
/// for advertising the local `LanSyncServer` in QR pairing offers and LAN discovery.
class LanDiscoveryPlatformAdapter {
  const LanDiscoveryPlatformAdapter();

  Future<LanPlatformInfo> probe({String? preferredHost}) async {
    if (kIsWeb) {
      return const LanPlatformInfo(
        platformName: 'web',
        supportsLocalServer: false,
        supportsUdpMulticastDiscovery: false,
        advertisedHost: '127.0.0.1',
      );
    }

    final host = preferredHost ?? await resolveBestLanIpv4();
    return LanPlatformInfo(
      platformName: Platform.operatingSystem,
      supportsLocalServer: true,
      supportsUdpMulticastDiscovery:
          Platform.isAndroid || Platform.isIOS || Platform.isWindows || Platform.isLinux || Platform.isMacOS,
      advertisedHost: host,
    );
  }

  /// Picks the best reachable local IPv4 address for LAN peers, falling back to
  /// `127.0.0.1` when offline or running in isolated test environments.
  Future<String> resolveBestLanIpv4() async {
    if (kIsWeb) return '127.0.0.1';
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      String? privateFallback;
      for (final iface in interfaces) {
        final lower = iface.name.toLowerCase();
        final isVirtual = lower.contains('vethernet') ||
            lower.contains('docker') ||
            lower.contains('wsl') ||
            lower.contains('loopback') ||
            lower.contains('virtualbox');
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.startsWith('169.254.')) continue; // link-local apipa
          if (!isVirtual && _isPrivateLanIp(ip)) {
            return ip;
          }
          privateFallback ??= ip;
        }
      }
      return privateFallback ?? '127.0.0.1';
    } catch (_) {
      return '127.0.0.1';
    }
  }

  static bool _isPrivateLanIp(String ip) {
    return ip.startsWith('192.168.') ||
        ip.startsWith('10.') ||
        ip.startsWith('172.16.') ||
        ip.startsWith('172.17.') ||
        ip.startsWith('172.18.') ||
        ip.startsWith('172.19.') ||
        ip.startsWith('172.2') ||
        ip.startsWith('172.30.') ||
        ip.startsWith('172.31.');
  }
}
