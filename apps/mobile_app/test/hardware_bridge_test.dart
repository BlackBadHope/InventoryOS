import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_enterprise/inventory_enterprise.dart';
import 'package:inventory_mobile_app/platform/native_hardware_bridge.dart';
import 'package:inventory_sync/inventory_sync.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel(HardwareBridgeChannels.methodChannelName);
  const eventChannelName = HardwareBridgeChannels.bleEventsChannelName;
  const eventMethodChannel = MethodChannel(eventChannelName);
  const standardCodec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(methodChannel, null);
    messenger.setMockMethodCallHandler(eventMethodChannel, null);
  });

  Future<void> emitMockBleEvent(Map<String, Object?> payload) async {
    final ByteData encoded = standardCodec.encodeSuccessEnvelope(payload);
    await messenger.handlePlatformMessage(
      eventChannelName,
      encoded,
      (ByteData? _) {},
    );
  }

  group('NativeHardwareBridge capabilities & desktop fallback', () {
    test('parses native getHardwareCapabilities payload', () async {
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        expect(call.method, 'getHardwareCapabilities');
        return <String, Object?>{
          'ok': true,
          'platform': 'android',
          'sdkInt': 35,
          'wifi': true,
          'gps': true,
          'bleCentral': true,
          'blePeripheral': true,
          'bluetoothClassicPrinter': true,
          'bleGattPrinter': true,
          'bluetoothEnabled': true,
          'permissions': <String, Object?>{
            'location': true,
            'bluetoothScan': true,
            'bluetoothConnect': true,
            'bluetoothAdvertise': true,
          },
        };
      });

      final bridge = NativeHardwareBridge();
      final caps = await bridge.getHardwareCapabilities();

      expect(caps.available, isTrue);
      expect(caps.platform, 'android');
      expect(caps.sdkInt, 35);
      expect(caps.wifi, isTrue);
      expect(caps.gps, isTrue);
      expect(caps.bleCentral, isTrue);
      expect(caps.blePeripheral, isTrue);
      expect(caps.bluetoothClassicPrinter, isTrue);
      expect(caps.supportsBluetoothPrinter, isTrue);
      expect(caps.bluetoothEnabled, isTrue);
      expect(caps.locationPermissionGranted, isTrue);
      expect(caps.bluetoothScanPermissionGranted, isTrue);
      expect(caps.bluetoothConnectPermissionGranted, isTrue);
      expect(caps.bluetoothAdvertisePermissionGranted, isTrue);
    });

    test(
      'degrades gracefully on MissingPluginException (desktop/headless fallback)',
      () async {
        messenger.setMockMethodCallHandler(methodChannel, (call) async {
          throw MissingPluginException('No implementation on desktop');
        });
        messenger.setMockMethodCallHandler(eventMethodChannel, (call) async {
          throw MissingPluginException('No event stream on desktop');
        });

        final bridge = NativeHardwareBridge();
        final caps = await bridge.getHardwareCapabilities();
        expect(caps.available, isFalse);
        expect(caps.wifi, isFalse);
        expect(caps.gps, isFalse);
        expect(caps.bleCentral, isFalse);
        expect(caps.blePeripheral, isFalse);
        expect(caps.bluetoothClassicPrinter, isFalse);
        expect(caps.supportsBluetoothPrinter, isFalse);

        final telemetry = await bridge.readLivePerimeterTelemetry(
          deviceId: 'desktop-pos-1',
        );
        expect(telemetry.hasAnyLiveSignal, isFalse);
        expect(telemetry.wifi.ok, isFalse);
        expect(telemetry.wifi.errorCode, 'BRIDGE_UNAVAILABLE');
        expect(telemetry.gps.ok, isFalse);
        expect(telemetry.gps.errorCode, 'BRIDGE_UNAVAILABLE');

        final printers = await bridge.listBondedPrinters();
        expect(printers.ok, isFalse);
        expect(printers.printers, isEmpty);
        expect(printers.errorCode, 'BRIDGE_UNAVAILABLE');

        // Subscribing to bleEvents must not throw uncaught exceptions.
        final sub = bridge.bleEvents.listen((_) {});
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await sub.cancel();
      },
    );
  });

  group('Live Wi-Fi & GPS telemetry -> AccessPolicyEvaluator', () {
    test(
      'allows inside store perimeter and denies outside geofence / wrong SSID',
      () async {
        var currentSsid = 'InventoryOS-Store-WiFi';
        var currentLat = 50.4501;
        var currentLon = 30.5234;
        var currentAccuracy = 8.0;
        final fixedNow = DateTime.utc(2026, 12, 3, 10, 0, 0);

        messenger.setMockMethodCallHandler(methodChannel, (call) async {
          switch (call.method) {
            case 'readWifiContext':
              return <String, Object?>{
                'ok': true,
                'ssid': currentSsid,
                'bssid': 'aa:bb:cc:dd:ee:01',
                'connected': true,
                'permissionGranted': true,
                'observedAtIso': fixedNow.toIso8601String(),
              };
            case 'readGpsLocation':
              return <String, Object?>{
                'ok': true,
                'latitude': currentLat,
                'longitude': currentLon,
                'accuracyMeters': currentAccuracy,
                'provider': 'fused',
                'observedAtIso': fixedNow.toIso8601String(),
              };
            default:
              return <String, Object?>{'ok': true};
          }
        });

        final policy = ContextAccessPolicy(
          allowedSsids: const <String>['InventoryOS-Store-WiFi'],
          gracePeriodSeconds: 60,
          geofenceZone: GeofenceZone(
            id: 'kyiv-hq',
            name: 'Kyiv Store',
            lat: 50.4501,
            lon: 30.5234,
            radiusMeters: 120.0,
            maxAccuracyMeters: 50.0,
          ),
          exemptRoles: const <String>['Owner', 'Admin'],
        );
        final evaluator = AccessPolicyEvaluator(
          policy: policy,
          clock: FixedClock(fixedNow),
        );

        final bridge = NativeHardwareBridge();

        // 1. Inside perimeter with trusted Wi-Fi SSID -> ALLOWED.
        final insideTelemetry = await bridge.readLivePerimeterTelemetry(
          deviceId: 'cph2573-pos-1',
          requestFreshGps: true,
        );
        expect(insideTelemetry.hasLiveWifi, isTrue);
        expect(insideTelemetry.hasLiveGps, isTrue);

        final insideDecision = evaluator.evaluate(
          snapshot: insideTelemetry.snapshot,
          actorId: 'cashier-1',
          actorRoles: const <String>['Operator'],
        );
        expect(insideDecision.allowed, isTrue);

        // 2. Outside perimeter + untrusted Wi-Fi SSID (fresh device/no grace cache) -> DENIED.
        evaluator.clearDeviceWifiCache('cph2573-pos-1');
        currentSsid = 'Public-Cafe-Guest';
        currentLat = 50.4700; // >2 km away
        currentLon = 30.5500;
        currentAccuracy = 10.0;

        final outsideTelemetry = await bridge.readLivePerimeterTelemetry(
          deviceId: 'cph2573-pos-1',
          requestFreshGps: true,
        );
        expect(outsideTelemetry.wifi.ssid, 'Public-Cafe-Guest');

        final outsideDecision = evaluator.evaluate(
          snapshot: outsideTelemetry.snapshot,
          actorId: 'cashier-1',
          actorRoles: const <String>['Operator'],
        );
        expect(outsideDecision.allowed, isFalse);
        expect(outsideDecision.errorCode, isNotNull);
      },
    );
  });

  group('NativeBleRadioAdapter (BleGattAdapter)', () {
    test('discovers BLE beacon and completes frame send/receive round-trip', () async {
      final recordedCalls = <MethodCall>[];
      final sentFrames = <Uint8List>[];

      messenger.setMockMethodCallHandler(eventMethodChannel, (call) async {
        if (call.method == 'listen' || call.method == 'cancel') {
          return null;
        }
        return null;
      });

      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        recordedCalls.add(call);
        if (call.method == 'bleSendFrame') {
          final args = Map<Object?, Object?>.from(call.arguments as Map);
          final bytes = args['frameBytes'] as Uint8List;
          sentFrames.add(Uint8List.fromList(bytes));
          return <String, Object?>{'ok': true};
        }
        return <String, Object?>{'ok': true};
      });

      final bridge = NativeHardwareBridge();
      final adapter = NativeBleRadioAdapter(bridge: bridge);

      final discoveredCompleter = Completer<BleDiscoveredPeer>();
      final peerSub = adapter.discoveredPeers.listen((peer) {
        if (!discoveredCompleter.isCompleted) {
          discoveredCompleter.complete(peer);
        }
      });

      await adapter.startScanning();

      final sourceBeacon = BleBeacon.fromDevice(
        serviceUuid: BleBeacon.defaultServiceUuid,
        deviceId: 'peer-warehouse-7',
        hlc: Hlc(
          physicalMs: 1764720000000,
          logical: 3,
          nodeId: 'peer-warehouse-7',
        ),
        wifiCapable: true,
      );

      await emitMockBleEvent(<String, Object?>{
        'type': 'beacon',
        'peerId': 'peer-warehouse-7',
        'displayName': 'Warehouse Handheld #7',
        'rssi': -54,
        'serviceUuid': BleBeacon.defaultServiceUuid,
        'beaconBytes': sourceBeacon.encodeCompactBytes(),
        'timestampIso': DateTime.utc(2026, 12, 3, 10, 5, 0).toIso8601String(),
      });

      final discovered = await discoveredCompleter.future.timeout(
        const Duration(seconds: 2),
      );
      expect(discovered.peerId, 'peer-warehouse-7');
      expect(discovered.displayName, 'Warehouse Handheld #7');
      expect(discovered.rssi, -54);
      expect(discovered.beacon.wifiCapable, isTrue);

      final peersList = await adapter.currentDiscoveredPeers();
      expect(peersList.map((p) => p.peerId), contains('peer-warehouse-7'));

      // Connect and round-trip outgoing + incoming GATT frames.
      final conn = await adapter.connect('peer-warehouse-7');
      final incomingCompleter = Completer<Uint8List>();
      final frameSub = conn.incomingFrames.listen((frame) {
        if (!incomingCompleter.isCompleted) {
          incomingCompleter.complete(frame);
        }
      });

      final outboundPayload = Uint8List.fromList(<int>[0x01, 0x02, 0x03, 0x04]);
      await conn.writeFrame(outboundPayload);
      expect(sentFrames.length, 1);
      expect(sentFrames.first, equals(outboundPayload));

      final inboundPayload = Uint8List.fromList(<int>[0xAA, 0xBB, 0xCC]);
      await emitMockBleEvent(<String, Object?>{
        'type': 'frame',
        'peerId': 'peer-warehouse-7',
        'frameBytes': inboundPayload,
        'direction': 'incoming',
        'timestampIso': DateTime.utc(2026, 12, 3, 10, 5, 1).toIso8601String(),
      });

      final received = await incomingCompleter.future.timeout(
        const Duration(seconds: 2),
      );
      expect(received, equals(inboundPayload));

      expect(
        recordedCalls.map((c) => c.method),
        containsAll(<String>['bleStartScan', 'bleSendFrame']),
      );

      await frameSub.cancel();
      await peerSub.cancel();
      await adapter.dispose();
    });
  });

  group('Bonded Bluetooth Printers & ESC/POS delivery', () {
    SaleOrder buildSampleSale() {
      return SaleOrder(
        id: 'sale-hw-001',
        shiftId: 'shift-hw-001',
        status: SaleStatus.completed,
        currency: 'UAH',
        cashierId: 'cashier-1',
        lines: const <SaleLineItem>[
          SaleLineItem(
            lineId: 'line-1',
            itemId: 'item-coffee',
            itemTypeId: 'type-coffee',
            nodeId: 'store-1',
            quantity: 2.0,
            unitPriceMinor: 25000,
            taxMinor: 0,
            lineTotalMinor: 50000,
            label: 'Arabica Beans 1kg',
          ),
        ],
        paymentIds: const <String>['pay-1'],
        stockConsumptionEventIds: const <String>['ev-1'],
        createdAt: '2026-12-03T10:00:00Z',
        completedAt: '2026-12-03T10:00:02Z',
        version: 1,
      );
    }

    test(
      'lists bonded printers and delivers ESC/POS printRawBytes via NativeBluetoothThermalPrinterTransport',
      () async {
        String? printedAddress;
        Uint8List? printedBytes;

        messenger.setMockMethodCallHandler(methodChannel, (call) async {
          switch (call.method) {
            case 'listBondedPrinters':
              return <String, Object?>{
                'ok': true,
                'printers': <Map<String, Object?>>[
                  <String, Object?>{
                    'name': 'Xprinter XP-58IIH',
                    'address': '66:22:11:AA:BB:CC',
                    'type': 'classic',
                  },
                ],
              };
            case 'printRawBytes':
              final args = Map<Object?, Object?>.from(call.arguments as Map);
              printedAddress = args['address'] as String?;
              printedBytes = Uint8List.fromList(args['bytes'] as Uint8List);
              return <String, Object?>{
                'ok': true,
                'address': printedAddress,
                'bytesWritten': printedBytes!.length,
              };
            default:
              return <String, Object?>{'ok': true};
          }
        });

        final bridge = NativeHardwareBridge();
        final transport = NativeBluetoothThermalPrinterTransport(bridge: bridge);

        final listed = await transport.refreshBondedPrinters();
        expect(listed.ok, isTrue);
        expect(listed.printers.length, 1);
        expect(listed.printers.first.name, 'Xprinter XP-58IIH');
        expect(listed.printers.first.address, '66:22:11:AA:BB:CC');

        transport.selectPrinter(listed.printers.first);
        expect(transport.isConnected, isTrue);

        final adapter = BluetoothThermalPrinterAdapter(
          port: transport,
          storeName: 'InventoryOS Store',
          paperWidth: ThermalPaperWidth.mm58,
        );

        final printRes = await adapter.printPosReceipt(
          sale: buildSampleSale(),
          fiscalNumber: 'FN-2026-0001',
          qrPayload: 'https://cabinet.tax.gov.ua/cashregs/check?id=FN-2026-0001',
        );

        expect(printRes.printed, isTrue);
        expect(printedAddress, '66:22:11:AA:BB:CC');
        expect(printedBytes, isNotNull);
        expect(printedBytes!.length, greaterThan(20));
        expect(transport.lastPrintResult?.ok, isTrue);
        expect(transport.lastPrintResult?.bytesWritten, printedBytes!.length);
      },
    );

    test(
      'surfaces PERMISSION_DENIED cleanly on listBondedPrinters and printRawBytes',
      () async {
        messenger.setMockMethodCallHandler(methodChannel, (call) async {
          switch (call.method) {
            case 'listBondedPrinters':
              return <String, Object?>{
                'ok': false,
                'printers': const <Object?>[],
                'errorCode': 'PERMISSION_DENIED',
                'errorMessage': 'BLUETOOTH_CONNECT permission is required',
              };
            case 'printRawBytes':
              return <String, Object?>{
                'ok': false,
                'errorCode': 'PERMISSION_DENIED',
                'errorMessage': 'BLUETOOTH_CONNECT permission is required',
              };
            default:
              return <String, Object?>{'ok': false};
          }
        });

        final bridge = NativeHardwareBridge();
        final transport = NativeBluetoothThermalPrinterTransport(bridge: bridge);

        final listed = await transport.refreshBondedPrinters();
        expect(listed.ok, isFalse);
        expect(listed.permissionDenied, isTrue);
        expect(listed.errorCode, 'PERMISSION_DENIED');

        transport.selectPrinter(
          const BondedBluetoothPrinter(
            name: 'Xprinter XP-58IIH',
            address: '66:22:11:AA:BB:CC',
            type: 'classic',
          ),
        );

        await expectLater(
          transport.writeBytes(Uint8List.fromList(<int>[0x1B, 0x40])),
          throwsA(
            isA<DomainError>()
                .having((e) => e.code, 'code', 'PERMISSION_DENIED'),
          ),
        );
      },
    );
  });
}
