/// Pure Dart enterprise access control, full Mobile POS & commerce engine,
/// Ukrainian ПРРО fiscalization, ESC/POS & ZPL/TSPL thermal printing,
/// tamper-evident audit export, ERP CSV/JSON connector, and signed IoT telemetry bridge.
library;

// 1. Contextual Access Control (Wi-Fi SSID + Grace Period + GPS Haversine Geofence)
export 'src/access/context_access_policy.dart';

// 2. Full Mobile POS & Commerce Engine + Pluggable Production Adapters
export 'src/adapters/acquiring_http_adapters.dart';
export 'src/adapters/checkbox_prro_http_adapter.dart';
export 'src/adapters/http_adapter_security.dart';
export 'src/pos/adapters.dart';
export 'src/pos/pos_commerce_service.dart';
export 'src/pos/pos_models.dart';

// 3. Enterprise Audit Export, ERP CSV/JSON Connector & IoT Telemetry Bridge
export 'src/enterprise/audit_exporter.dart';
export 'src/enterprise/erp_csv_connector.dart';
export 'src/enterprise/iot_bridge_service.dart';
