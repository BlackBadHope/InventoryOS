import CoreBluetooth
import CoreLocation
import Flutter
import Foundation
import NetworkExtension
import SystemConfiguration.CaptiveNetwork
import UIKit

/// Native iOS Hardware Bridge for InventoryOS.
///
/// Mirrors the Android `com.inventoryos/hardware_bridge` and
/// `com.inventoryos/hardware_ble_events` channel contract using:
/// - `NEHotspotNetwork` / `CNCopyCurrentNetworkInfo` for Wi-Fi SSID/BSSID
/// - `CLLocationManager` for GPS geofencing fixes
/// - `CoreBluetooth` (`CBCentralManager` + `CBPeripheralManager`) for BLE GATT Mesh
/// - BLE GATT thermal printer characteristic write for ESC/POS & ZPL payloads
@objc final class HardwareBridgePlugin: NSObject,
  FlutterPlugin,
  FlutterStreamHandler,
  CLLocationManagerDelegate,
  CBCentralManagerDelegate,
  CBPeripheralManagerDelegate,
  CBPeripheralDelegate
{
  static let methodChannelName = "com.inventoryos/hardware_bridge"
  static let bleEventsChannelName = "com.inventoryos/hardware_ble_events"

  static let defaultGattServiceUuid = CBUUID(string: "7A9E0001-494F-5359-4E43-000000000001")
  static let defaultGattDeltaCharUuid = CBUUID(string: "7A9E0002-494F-5359-4E43-000000000001")
  static let defaultGattUpgradeCharUuid = CBUUID(string: "7A9E0003-494F-5359-4E43-000000000001")
  /// Common BLE thermal printer GATT service UUIDs (18F0 / E7810A71-...)
  static let blePrinterServiceUuids: [CBUUID] = [
    CBUUID(string: "18F0"),
    CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"),
    CBUUID(string: "49535343-FE7D-4AE5-8FA9-9FAFD205E455"),
  ]

  private var bleEventSink: FlutterEventSink?
  private lazy var locationManager: CLLocationManager = {
    let mgr = CLLocationManager()
    mgr.delegate = self
    mgr.desiredAccuracy = kCLLocationAccuracyBest
    return mgr
  }()

  private var centralManager: CBCentralManager?
  private var peripheralManager: CBPeripheralManager?

  private var activeScanServiceUuid: CBUUID = defaultGattServiceUuid
  private var pendingScanStart = false
  private var pendingAdvertiseConfig: [String: Any]?
  private var pendingLocationResults: [FlutterResult] = []

  private var discoveredPeripherals: [String: CBPeripheral] = [:]
  private var connectedPeripherals: [String: CBPeripheral] = [:]
  private var deltaCharacteristicsByPeer: [String: CBCharacteristic] = [:]
  private var printerCharacteristicsByPeer: [String: CBCharacteristic] = [:]
  private var pendingFrameWrites: [String: [(Data, FlutterResult)]] = [:]
  private var pendingPrintWrites: [String: [(Data, FlutterResult)]] = [:]

  private var serverDeltaChar: CBMutableCharacteristic?
  private var serverUpgradeChar: CBMutableCharacteristic?
  private var subscribedCentrals: [String: CBCentral] = [:]
  private var wifiUpgradePayload: Data = Data()

  private let isoFormatter: ISO8601DateFormatter = {
    let fmt = ISO8601DateFormatter()
    fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fmt
  }()

  @objc static func register(with registrar: FlutterPluginRegistrar) {
    let instance = HardwareBridgePlugin()
    let methodChannel = FlutterMethodChannel(
      name: methodChannelName,
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(instance, channel: methodChannel)

    let eventChannel = FlutterEventChannel(
      name: bleEventsChannelName,
      binaryMessenger: registrar.messenger()
    )
    eventChannel.setStreamHandler(instance)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    bleEventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    bleEventSink = nil
    return nil
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "getHardwareCapabilities":
      handleGetHardwareCapabilities(result: result)
    case "readWifiContext":
      handleReadWifiContext(result: result)
    case "readGpsLocation":
      handleReadGpsLocation(args: args, result: result)
    case "bleStartAdvertising":
      handleBleStartAdvertising(args: args, result: result)
    case "bleStopAdvertising":
      handleBleStopAdvertising(result: result)
    case "bleStartScan":
      handleBleStartScan(args: args, result: result)
    case "bleStopScan":
      handleBleStopScan(result: result)
    case "bleSendFrame":
      handleBleSendFrame(args: args, result: result)
    case "listBondedPrinters":
      handleListBondedPrinters(result: result)
    case "printRawBytes":
      handlePrintRawBytes(args: args, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - 1. Hardware Capabilities

  private func handleGetHardwareCapabilities(result: @escaping FlutterResult) {
    let btAuthorized: Bool
    if #available(iOS 13.1, *) {
      btAuthorized = CBCentralManager.authorization == .allowedAlways
    } else {
      btAuthorized = true
    }

    let locAuth = currentLocationAuthStatus()
    let locGranted = locAuth == .authorizedWhenInUse || locAuth == .authorizedAlways
    let btPoweredOn = centralManager?.state == .poweredOn

    let payload: [String: Any] = [
      "ok": true,
      "platform": "ios",
      "sdkInt": Int(UIDevice.current.systemVersion.split(separator: ".").first ?? "16") ?? 16,
      "wifi": true,
      "gps": CLLocationManager.locationServicesEnabled(),
      "bleCentral": true,
      "blePeripheral": true,
      "bluetoothClassicPrinter": false,
      "bleGattPrinter": true,
      "bluetoothEnabled": btPoweredOn,
      "permissions": [
        "location": locGranted,
        "bluetoothScan": btAuthorized,
        "bluetoothConnect": btAuthorized,
        "bluetoothAdvertise": btAuthorized,
      ],
    ]
    result(payload)
  }

  // MARK: - 2. Wi-Fi SSID / BSSID Telemetry

  private func handleReadWifiContext(result: @escaping FlutterResult) {
    let nowIso = utcNowIso()
    let locAuth = currentLocationAuthStatus()
    let locGranted = locAuth == .authorizedWhenInUse || locAuth == .authorizedAlways

    if #available(iOS 14.0, *) {
      NEHotspotNetwork.fetchCurrent { [weak self] network in
        guard let self = self else { return }
        if let network = network, !network.ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          DispatchQueue.main.async {
            result([
              "ok": true,
              "ssid": network.ssid,
              "bssid": network.bssid,
              "connected": true,
              "permissionGranted": locGranted,
              "errorCode": NSNull(),
              "errorMessage": NSNull(),
              "observedAtIso": nowIso,
            ])
          }
          return
        }
        let legacy = self.readLegacyCaptiveNetwork()
        DispatchQueue.main.async {
          if let ssid = legacy.ssid {
            result([
              "ok": true,
              "ssid": ssid,
              "bssid": legacy.bssid ?? NSNull(),
              "connected": true,
              "permissionGranted": locGranted,
              "errorCode": NSNull(),
              "errorMessage": NSNull(),
              "observedAtIso": nowIso,
            ])
          } else {
            let errCode = locGranted ? "SSID_UNAVAILABLE" : "PERMISSION_DENIED"
            result([
              "ok": false,
              "ssid": NSNull(),
              "bssid": NSNull(),
              "connected": false,
              "permissionGranted": locGranted,
              "errorCode": errCode,
              "errorMessage": locGranted
                ? "Wi-Fi SSID unavailable (entitlement or disconnected)"
                : "Location permission is required to read Wi-Fi SSID on iOS",
              "observedAtIso": nowIso,
            ])
          }
        }
      }
      return
    }

    let legacy = readLegacyCaptiveNetwork()
    if let ssid = legacy.ssid {
      result([
        "ok": true,
        "ssid": ssid,
        "bssid": legacy.bssid ?? NSNull(),
        "connected": true,
        "permissionGranted": locGranted,
        "errorCode": NSNull(),
        "errorMessage": NSNull(),
        "observedAtIso": nowIso,
      ])
    } else {
      result([
        "ok": false,
        "ssid": NSNull(),
        "bssid": NSNull(),
        "connected": false,
        "permissionGranted": locGranted,
        "errorCode": locGranted ? "SSID_UNAVAILABLE" : "PERMISSION_DENIED",
        "errorMessage": "Wi-Fi SSID unavailable on iOS",
        "observedAtIso": nowIso,
      ])
    }
  }

  private func readLegacyCaptiveNetwork() -> (ssid: String?, bssid: String?) {
    guard let interfaces = CNCopySupportedInterfaces() as? [String] else {
      return (nil, nil)
    }
    for iface in interfaces {
      if let info = CNCopyCurrentNetworkInfo(iface as CFString) as? [String: Any] {
        let ssid = (info[kCNNetworkInfoKeySSID as String] as? String)?
          .trimmingCharacters(in: .whitespacesAndNewlines)
        let bssid = info[kCNNetworkInfoKeyBSSID as String] as? String
        if let ssid = ssid, !ssid.isEmpty {
          return (ssid, bssid)
        }
      }
    }
    return (nil, nil)
  }

  // MARK: - 3. GPS Location

  private func handleReadGpsLocation(args: [String: Any], result: @escaping FlutterResult) {
    let nowIso = utcNowIso()
    let auth = currentLocationAuthStatus()
    guard auth == .authorizedWhenInUse || auth == .authorizedAlways else {
      result([
        "ok": false,
        "errorCode": "PERMISSION_DENIED",
        "errorMessage": "Location permission is not granted on iOS",
        "observedAtIso": nowIso,
      ])
      return
    }

    let requestFresh = (args["requestFresh"] as? Bool) ?? false
    if let loc = locationManager.location, !requestFresh || abs(loc.timestamp.timeIntervalSinceNow) <= 60 {
      result(locationToMap(loc))
      return
    }

    if requestFresh {
      pendingLocationResults.append(result)
      locationManager.requestLocation()
      DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
        guard let self = self, !self.pendingLocationResults.isEmpty else { return }
        let pending = self.pendingLocationResults
        self.pendingLocationResults.removeAll()
        let fallback = self.locationManager.location
        for cb in pending {
          if let loc = fallback {
            cb(self.locationToMap(loc))
          } else {
            cb([
              "ok": false,
              "errorCode": "LOCATION_TIMEOUT",
              "errorMessage": "Timed out waiting for iOS location fix",
              "observedAtIso": self.utcNowIso(),
            ])
          }
        }
      }
      return
    }

    result([
      "ok": false,
      "errorCode": "LOCATION_UNAVAILABLE",
      "errorMessage": "No cached iOS location fix available",
      "observedAtIso": nowIso,
    ])
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard !pendingLocationResults.isEmpty else { return }
    let pending = pendingLocationResults
    pendingLocationResults.removeAll()
    if let best = locations.last {
      let payload = locationToMap(best)
      pending.forEach { $0(payload) }
    } else {
      pending.forEach {
        $0([
          "ok": false,
          "errorCode": "LOCATION_UNAVAILABLE",
          "errorMessage": "No location returned",
          "observedAtIso": utcNowIso(),
        ])
      }
    }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    guard !pendingLocationResults.isEmpty else { return }
    let pending = pendingLocationResults
    pendingLocationResults.removeAll()
    pending.forEach {
      $0([
        "ok": false,
        "errorCode": "LOCATION_ERROR",
        "errorMessage": error.localizedDescription,
        "observedAtIso": utcNowIso(),
      ])
    }
  }

  private func currentLocationAuthStatus() -> CLAuthorizationStatus {
    if #available(iOS 14.0, *) {
      return locationManager.authorizationStatus
    }
    return CLLocationManager.authorizationStatus()
  }

  private func locationToMap(_ loc: CLLocation) -> [String: Any] {
    return [
      "ok": true,
      "latitude": loc.coordinate.latitude,
      "longitude": loc.coordinate.longitude,
      "accuracyMeters": max(0.0, loc.horizontalAccuracy),
      "provider": "corelocation",
      "observedAtIso": isoFormatter.string(from: loc.timestamp),
    ]
  }

  // MARK: - 4. BLE GATT Mesh (CoreBluetooth)

  private func ensureCentralManager() -> CBCentralManager {
    if let existing = centralManager { return existing }
    let mgr = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    centralManager = mgr
    return mgr
  }

  private func ensurePeripheralManager() -> CBPeripheralManager {
    if let existing = peripheralManager { return existing }
    let mgr = CBPeripheralManager(delegate: self, queue: .main, options: [CBPeripheralManagerOptionShowPowerAlertKey: false])
    peripheralManager = mgr
    return mgr
  }

  private func handleBleStartAdvertising(args: [String: Any], result: @escaping FlutterResult) {
    if let upgradeJson = args["wifiUpgradeJson"] as? String {
      wifiUpgradePayload = upgradeJson.data(using: .utf8) ?? Data()
    } else {
      wifiUpgradePayload = Data()
    }

    let pm = ensurePeripheralManager()
    pendingAdvertiseConfig = args
    if pm.state == .poweredOn {
      startPeripheralAdvertisingNow(pm: pm, args: args)
      result([
        "ok": true,
        "advertising": true,
        "gattServerRunning": true,
      ])
    } else if pm.state == .unauthorized {
      result(errorMap("PERMISSION_DENIED", "Bluetooth permission denied on iOS"))
    } else if pm.state == .poweredOff || pm.state == .unsupported {
      result(errorMap("BLUETOOTH_DISABLED", "Bluetooth is powered off or unsupported on iOS"))
    } else {
      // Powered-on transition will trigger startPeripheralAdvertisingNow in delegate
      result([
        "ok": true,
        "advertising": true,
        "gattServerRunning": true,
        "pendingRadioStart": true,
      ])
    }
  }

  private func startPeripheralAdvertisingNow(pm: CBPeripheralManager, args: [String: Any]) {
    let serviceUuid = parseUuid(args["serviceUuid"] as? String, fallback: Self.defaultGattServiceUuid)
    let deltaUuid = parseUuid(args["deltaCharacteristicUuid"] as? String, fallback: Self.defaultGattDeltaCharUuid)
    let upgradeUuid = parseUuid(args["upgradeCharacteristicUuid"] as? String, fallback: Self.defaultGattUpgradeCharUuid)
    let localName = (args["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

    pm.stopAdvertising()
    pm.removeAllServices()

    let deltaChar = CBMutableCharacteristic(
      type: deltaUuid,
      properties: [.read, .write, .writeWithoutResponse, .notify],
      value: nil,
      permissions: [.readable, .writeable]
    )
    let upgradeChar = CBMutableCharacteristic(
      type: upgradeUuid,
      properties: [.read],
      value: nil,
      permissions: [.readable]
    )
    serverDeltaChar = deltaChar
    serverUpgradeChar = upgradeChar

    let service = CBMutableService(type: serviceUuid, primary: true)
    service.characteristics = [deltaChar, upgradeChar]
    pm.add(service)

    var advData: [String: Any] = [
      CBAdvertisementDataServiceUUIDsKey: [serviceUuid],
    ]
    if let name = localName, !name.isEmpty {
      advData[CBAdvertisementDataLocalNameKey] = name
    }
    pm.startAdvertising(advData)
  }

  private func handleBleStopAdvertising(result: @escaping FlutterResult) {
    pendingAdvertiseConfig = nil
    peripheralManager?.stopAdvertising()
    peripheralManager?.removeAllServices()
    subscribedCentrals.removeAll()
    result(["ok": true, "advertising": false])
  }

  private func handleBleStartScan(args: [String: Any], result: @escaping FlutterResult) {
    let serviceUuid = parseUuid(args["serviceUuid"] as? String, fallback: Self.defaultGattServiceUuid)
    activeScanServiceUuid = serviceUuid
    let cm = ensureCentralManager()

    if cm.state == .unauthorized {
      result(errorMap("PERMISSION_DENIED", "Bluetooth permission denied on iOS"))
      return
    }
    if cm.state == .poweredOff || cm.state == .unsupported {
      result(errorMap("BLUETOOTH_DISABLED", "Bluetooth is powered off or unsupported on iOS"))
      return
    }
    if cm.state == .poweredOn {
      cm.scanForPeripherals(
        withServices: [serviceUuid],
        options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
      )
      pendingScanStart = false
    } else {
      pendingScanStart = true
    }

    result([
      "ok": true,
      "scanning": true,
      "serviceUuid": serviceUuid.uuidString.lowercased(),
    ])
  }

  private func handleBleStopScan(result: @escaping FlutterResult) {
    pendingScanStart = false
    centralManager?.stopScan()
    result(["ok": true, "scanning": false])
  }

  private func handleBleSendFrame(args: [String: Any], result: @escaping FlutterResult) {
    guard let peerId = (args["peerId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !peerId.isEmpty,
      let typed = args["frameBytes"] as? FlutterStandardTypedData,
      !typed.data.isEmpty
    else {
      result(errorMap("INVALID_ARGUMENT", "peerId and non-empty frameBytes are required"))
      return
    }

    let data = typed.data
    // Path 1: notify subscribed peripheral central
    if let pm = peripheralManager,
      let deltaChar = serverDeltaChar,
      let central = subscribedCentrals[peerId]
    {
      let ok = pm.updateValue(data, for: deltaChar, onSubscribedCentrals: [central])
      result([
        "ok": ok,
        "peerId": peerId,
        "bytesSent": ok ? data.count : 0,
        "path": "cb_peripheral_notify",
        "errorCode": ok ? NSNull() : "BLE_NOTIFY_QUEUE_FULL",
      ])
      return
    }

    // Path 2: write via central GATT connection
    if let peripheral = connectedPeripherals[peerId],
      let deltaChar = deltaCharacteristicsByPeer[peerId]
    {
      peripheral.writeValue(data, for: deltaChar, type: .withResponse)
      result([
        "ok": true,
        "peerId": peerId,
        "bytesSent": data.count,
        "path": "cb_central_write",
        "errorCode": NSNull(),
      ])
      return
    }

    guard let peripheral = discoveredPeripherals[peerId] else {
      result(errorMap("BLE_PEER_NOT_FOUND", "Peer \(peerId) has not been discovered via BLE scan"))
      return
    }

    var queue = pendingFrameWrites[peerId] ?? []
    queue.append((data, result))
    pendingFrameWrites[peerId] = queue
    peripheral.delegate = self
    ensureCentralManager().connect(peripheral, options: nil)
  }

  // MARK: - 5. BLE GATT Thermal Printers

  private func handleListBondedPrinters(result: @escaping FlutterResult) {
    let cm = ensureCentralManager()
    if cm.state == .unauthorized {
      result([
        "ok": false,
        "errorCode": "PERMISSION_DENIED",
        "errorMessage": "Bluetooth permission denied on iOS",
        "printers": [],
      ])
      return
    }
    var seen: [String: [String: Any]] = [:]
    let connected = cm.retrieveConnectedPeripherals(withServices: Self.blePrinterServiceUuids)
    for peripheral in connected {
      let id = peripheral.identifier.uuidString
      discoveredPeripherals[id] = peripheral
      seen[id] = [
        "name": peripheral.name ?? id,
        "address": id,
        "type": "le",
      ]
    }
    for (id, peripheral) in discoveredPeripherals {
      if seen[id] == nil, let name = peripheral.name, !name.isEmpty {
        seen[id] = [
          "name": name,
          "address": id,
          "type": "le",
        ]
      }
    }
    result([
      "ok": true,
      "printers": Array(seen.values),
    ])
  }

  private func handlePrintRawBytes(args: [String: Any], result: @escaping FlutterResult) {
    guard let address = (args["address"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !address.isEmpty,
      let typed = args["bytes"] as? FlutterStandardTypedData,
      !typed.data.isEmpty
    else {
      result(errorMap("INVALID_ARGUMENT", "Valid peripheral address and non-empty bytes are required"))
      return
    }

    let payload = typed.data
    if let peripheral = connectedPeripherals[address],
      let char = printerCharacteristicsByPeer[address]
    {
      writeChunkedToBlePrinter(peripheral: peripheral, characteristic: char, data: payload)
      result([
        "ok": true,
        "address": address,
        "bytesWritten": payload.count,
      ])
      return
    }

    let cm = ensureCentralManager()
    let target: CBPeripheral?
    if let existing = discoveredPeripherals[address] {
      target = existing
    } else if let uuid = UUID(uuidString: address) {
      target = cm.retrievePeripherals(withIdentifiers: [uuid]).first
    } else {
      target = nil
    }

    guard let peripheral = target else {
      result(errorMap("PRINTER_NOT_FOUND", "BLE thermal printer \(address) not found"))
      return
    }

    discoveredPeripherals[address] = peripheral
    var queue = pendingPrintWrites[address] ?? []
    queue.append((payload, result))
    pendingPrintWrites[address] = queue
    peripheral.delegate = self
    cm.connect(peripheral, options: nil)
  }

  private func writeChunkedToBlePrinter(
    peripheral: CBPeripheral,
    characteristic: CBCharacteristic,
    data: Data
  ) {
    let writeType: CBCharacteristicWriteType =
      characteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
    let maxLen = max(20, peripheral.maximumWriteValueLength(for: writeType))
    var offset = 0
    while offset < data.count {
      let end = min(offset + maxLen, data.count)
      let chunk = data.subdata(in: offset..<end)
      peripheral.writeValue(chunk, for: characteristic, type: writeType)
      offset = end
    }
  }

  // MARK: - CoreBluetooth Delegates

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    if central.state == .poweredOn && pendingScanStart {
      pendingScanStart = false
      central.scanForPeripherals(
        withServices: [activeScanServiceUuid],
        options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
      )
    }
  }

  func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber
  ) {
    let peerId = peripheral.identifier.uuidString
    discoveredPeripherals[peerId] = peripheral
    let serviceDataMap = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]
    let beaconData = serviceDataMap?[activeScanServiceUuid] ?? Data()
    let displayName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name

    emitBleEvent([
      "type": "beacon",
      "peerId": peerId,
      "displayName": displayName ?? NSNull(),
      "rssi": RSSI.intValue,
      "serviceUuid": activeScanServiceUuid.uuidString.lowercased(),
      "beaconBytes": FlutterStandardTypedData(bytes: beaconData),
      "timestampIso": utcNowIso(),
    ])
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    let peerId = peripheral.identifier.uuidString
    connectedPeripherals[peerId] = peripheral
    peripheral.delegate = self
    peripheral.discoverServices([activeScanServiceUuid] + Self.blePrinterServiceUuids)
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    let peerId = peripheral.identifier.uuidString
    let msg = error?.localizedDescription ?? "Failed to connect to BLE peripheral \(peerId)"
    if let framePending = pendingFrameWrites.removeValue(forKey: peerId) {
      framePending.forEach { $0.1(self.errorMap("BLE_CONNECT_FAILED", msg)) }
    }
    if let printPending = pendingPrintWrites.removeValue(forKey: peerId) {
      printPending.forEach { $0.1(self.errorMap("PRINTER_IO_ERROR", msg)) }
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    guard let services = peripheral.services else { return }
    for service in services {
      peripheral.discoverCharacteristics(nil, for: service)
    }
  }

  func peripheral(
    _ peripheral: CBPeripheral,
    didDiscoverCharacteristicsFor service: CBService,
    error: Error?
  ) {
    let peerId = peripheral.identifier.uuidString
    guard let characteristics = service.characteristics else { return }
    for char in characteristics {
      if char.uuid == Self.defaultGattDeltaCharUuid {
        deltaCharacteristicsByPeer[peerId] = char
        peripheral.setNotifyValue(true, for: char)
        if let pending = pendingFrameWrites.removeValue(forKey: peerId) {
          for (data, cb) in pending {
            peripheral.writeValue(data, for: char, type: .withResponse)
            cb([
              "ok": true,
              "peerId": peerId,
              "bytesSent": data.count,
              "path": "cb_central_write",
              "errorCode": NSNull(),
            ])
          }
        }
      } else if char.properties.contains(.write) || char.properties.contains(.writeWithoutResponse) {
        printerCharacteristicsByPeer[peerId] = char
        if let pending = pendingPrintWrites.removeValue(forKey: peerId) {
          for (data, cb) in pending {
            writeChunkedToBlePrinter(peripheral: peripheral, characteristic: char, data: data)
            cb([
              "ok": true,
              "address": peerId,
              "bytesWritten": data.count,
            ])
          }
        }
      }
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    guard error == nil, let value = characteristic.value, !value.isEmpty else { return }
    emitBleEvent([
      "type": "frame",
      "peerId": peripheral.identifier.uuidString,
      "frameBytes": FlutterStandardTypedData(bytes: value),
      "direction": "incoming",
      "timestampIso": utcNowIso(),
    ])
  }

  func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
    if peripheral.state == .poweredOn, let cfg = pendingAdvertiseConfig {
      pendingAdvertiseConfig = nil
      startPeripheralAdvertisingNow(pm: peripheral, args: cfg)
    }
  }

  func peripheralManager(
    _ peripheral: CBPeripheralManager,
    central: CBCentral,
    didSubscribeTo characteristic: CBCharacteristic
  ) {
    subscribedCentrals[central.identifier.uuidString] = central
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
    if request.characteristic.uuid == serverUpgradeChar?.uuid {
      if request.offset <= wifiUpgradePayload.count {
        request.value = wifiUpgradePayload.subdata(in: request.offset..<wifiUpgradePayload.count)
        peripheral.respond(to: request, withResult: .success)
      } else {
        peripheral.respond(to: request, withResult: .invalidOffset)
      }
    } else {
      peripheral.respond(to: request, withResult: .success)
    }
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
    for req in requests {
      let peerId = req.central.identifier.uuidString
      subscribedCentrals[peerId] = req.central
      if let value = req.value, !value.isEmpty {
        emitBleEvent([
          "type": "frame",
          "peerId": peerId,
          "frameBytes": FlutterStandardTypedData(bytes: value),
          "direction": "incoming",
          "timestampIso": utcNowIso(),
        ])
      }
      peripheral.respond(to: req, withResult: .success)
    }
  }

  // MARK: - Helpers

  private func parseUuid(_ raw: String?, fallback: CBUUID) -> CBUUID {
    guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
      return fallback
    }
    return CBUUID(string: s)
  }

  private func emitBleEvent(_ payload: [String: Any]) {
    guard let sink = bleEventSink else { return }
    DispatchQueue.main.async {
      sink(payload)
    }
  }

  private func errorMap(_ code: String, _ message: String) -> [String: Any] {
    return [
      "ok": false,
      "errorCode": code,
      "errorMessage": message,
    ]
  }

  private func utcNowIso() -> String {
    return isoFormatter.string(from: Date())
  }
}
