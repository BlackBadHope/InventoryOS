/// Offline-first causal sync engine and pluggable transports (Wi-Fi LAN,
/// BLE mesh, HTTP relay, and in-memory peer testing) for InventoryOS.
library;

export 'ble_sync.dart';
export 'src/causal_sync_engine.dart';
export 'src/security/pairing_and_e2ee.dart';
export 'src/sync_transport.dart';
export 'src/transports/http_sync_transport.dart';
export 'src/transports/in_memory_peer_transport.dart';
export 'src/transports/wifi_lan_transport.dart';
export 'src/wifi/lan_sync_server.dart';
export 'src/wifi/mdns_discovery.dart';
