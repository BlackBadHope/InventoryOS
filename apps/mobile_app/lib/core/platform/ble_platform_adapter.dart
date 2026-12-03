import 'dart:io';

import 'package:flutter/foundation.dart';

/// Runtime Bluetooth / BLE platform capability profile for the UI and sync
/// orchestrator. Reflects real OS capabilities on Android, iOS, and desktop.
@immutable
class BleRuntimeProfile {
  const BleRuntimeProfile({
    required this.platformName,
    required this.supportsCentralScan,
    required this.supportsPeripheralAdvertise,
    required this.supportsMultipeerWifiUpgrade,
    required this.maxNegotiableMtu,
  });

  final String platformName;
  final bool supportsCentralScan;
  final bool supportsPeripheralAdvertise;
  final bool supportsMultipeerWifiUpgrade;
  final int maxNegotiableMtu;

  bool get isBleCapable => supportsCentralScan || supportsPeripheralAdvertise;
}

/// Inspects the current host platform's BLE / Multipeer capabilities so the
/// Sync screen and `SyncTransportOrchestrator` configure real MTU/radio hints
/// without leaking Flutter imports into `packages/inventory_sync`.
class BlePlatformAdapter {
  const BlePlatformAdapter();

  BleRuntimeProfile detectProfile() {
    if (kIsWeb) {
      return const BleRuntimeProfile(
        platformName: 'web',
        supportsCentralScan: false,
        supportsPeripheralAdvertise: false,
        supportsMultipeerWifiUpgrade: false,
        maxNegotiableMtu: 23,
      );
    }
    if (Platform.isAndroid) {
      return const BleRuntimeProfile(
        platformName: 'android',
        supportsCentralScan: true,
        supportsPeripheralAdvertise: true,
        supportsMultipeerWifiUpgrade: true,
        maxNegotiableMtu: 512,
      );
    }
    if (Platform.isIOS) {
      return const BleRuntimeProfile(
        platformName: 'ios',
        supportsCentralScan: true,
        supportsPeripheralAdvertise: true,
        supportsMultipeerWifiUpgrade: true,
        maxNegotiableMtu: 185,
      );
    }
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      return BleRuntimeProfile(
        platformName: Platform.operatingSystem,
        supportsCentralScan: true,
        supportsPeripheralAdvertise: false,
        supportsMultipeerWifiUpgrade: true,
        maxNegotiableMtu: 247,
      );
    }
    return const BleRuntimeProfile(
      platformName: 'unknown',
      supportsCentralScan: false,
      supportsPeripheralAdvertise: false,
      supportsMultipeerWifiUpgrade: false,
      maxNegotiableMtu: 23,
    );
  }
}
