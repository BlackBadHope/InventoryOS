import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

/// Supported enterprise IoT hardware device classes.
enum IoTDeviceCategory {
  smartScale('smart_scale'),
  smartShelf('smart_shelf'),
  rfidReader('rfid_reader');

  final String wireName;
  const IoTDeviceCategory(this.wireName);

  String get requiredCapability => 'iot:$wireName';

  static IoTDeviceCategory parse(String raw) => IoTDeviceCategory.values.firstWhere(
        (v) => v.wireName == raw || v.name == raw,
        orElse: () => throw DomainError('INVALID_IOT_CATEGORY', 'Unknown IoTDeviceCategory: $raw'),
      );
}

/// Typed reading from a smart scale (weight -> unit count derivation).
@immutable
final class SmartScaleReading {
  final String? itemId;
  final String? sku;
  final String nodeId;
  final double measuredWeightGrams;
  final double unitWeightGrams;
  final bool stable;

  SmartScaleReading({
    this.itemId,
    this.sku,
    required this.nodeId,
    required this.measuredWeightGrams,
    required this.unitWeightGrams,
    this.stable = true,
  }) {
    assertDomain(measuredWeightGrams.isFinite && measuredWeightGrams >= 0, 'INVALID_TELEMETRY', 'Weight must be >= 0');
    assertDomain(unitWeightGrams.isFinite && unitWeightGrams > 0, 'INVALID_TELEMETRY', 'unitWeightGrams must be > 0');
  }

  int get estimatedUnits => (measuredWeightGrams / unitWeightGrams).round();

  Map<String, Object?> toPayload() => <String, Object?>{
        'category': IoTDeviceCategory.smartScale.wireName,
        'itemId': itemId,
        'sku': sku,
        'nodeId': nodeId,
        'measuredWeightGrams': measuredWeightGrams,
        'unitWeightGrams': unitWeightGrams,
        'estimatedUnits': estimatedUnits,
        'stable': stable,
      };
}

/// Typed reading from a smart shelf load-cell / optical bay.
@immutable
final class SmartShelfReading {
  final String nodeId;
  final String slotId;
  final String? itemId;
  final int detectedCount;
  final int? expectedCount;
  final int? lowStockThreshold;

  SmartShelfReading({
    required this.nodeId,
    required this.slotId,
    this.itemId,
    required this.detectedCount,
    this.expectedCount,
    this.lowStockThreshold,
  }) {
    assertDomain(slotId.trim().isNotEmpty, 'INVALID_TELEMETRY', 'slotId is required');
    assertDomain(detectedCount >= 0, 'INVALID_TELEMETRY', 'detectedCount must be >= 0');
  }

  bool get isLowStock => lowStockThreshold != null && detectedCount <= lowStockThreshold!;
  bool get hasDiscrepancy => expectedCount != null && detectedCount != expectedCount!;

  Map<String, Object?> toPayload() => <String, Object?>{
        'category': IoTDeviceCategory.smartShelf.wireName,
        'nodeId': nodeId,
        'slotId': slotId,
        'itemId': itemId,
        'detectedCount': detectedCount,
        'expectedCount': expectedCount,
        'lowStockThreshold': lowStockThreshold,
      };
}

/// Typed reading from a UHF/NFC RFID gate or handheld reader.
@immutable
final class RfidReaderReading {
  final String nodeId;
  final List<String> epcTags;
  final double? rssiDbm;
  final String? antennaId;

  RfidReaderReading({
    required this.nodeId,
    required List<String> epcTags,
    this.rssiDbm,
    this.antennaId,
  }) : epcTags = List<String>.unmodifiable(epcTags.map((t) => t.trim()).where((t) => t.isNotEmpty)) {
    assertDomain(this.epcTags.isNotEmpty, 'INVALID_TELEMETRY', 'At least one EPC tag is required');
  }

  Map<String, Object?> toPayload() => <String, Object?>{
        'category': IoTDeviceCategory.rfidReader.wireName,
        'nodeId': nodeId,
        'epcTags': epcTags,
        'tagCount': epcTags.length,
        'rssiDbm': rssiDbm,
        'antennaId': antennaId,
      };
}

/// Cryptographically signed hardware telemetry envelope submitted to [IoTBridgeService].
@immutable
final class DeviceTelemetryEvent {
  final String eventId;
  final String deviceId;
  final IoTDeviceCategory category;
  final String occurredAt;
  final String nonce;
  final Map<String, Object?> payload;
  final String? scannedCodeValue;
  final EnvelopeSignature signature;

  DeviceTelemetryEvent({
    required this.eventId,
    required this.deviceId,
    required this.category,
    required this.occurredAt,
    required this.nonce,
    required Map<String, Object?> payload,
    this.scannedCodeValue,
    required this.signature,
  }) : payload = Map<String, Object?>.unmodifiable(payload);

  String signingMessage() => CanonicalJson.encode(<String, Object?>{
        'type': 'iot_telemetry_v1',
        'eventId': eventId,
        'deviceId': deviceId,
        'category': category.wireName,
        'occurredAt': occurredAt,
        'nonce': nonce,
        'payload': payload,
        'scannedCodeValue': scannedCodeValue,
      });

  static Future<DeviceTelemetryEvent> sign({
    required String eventId,
    required String deviceId,
    required IoTDeviceCategory category,
    required DateTime occurredAt,
    required String nonce,
    required Map<String, Object?> payload,
    String? scannedCodeValue,
    required EnvelopeSigner deviceSigner,
  }) async {
    final cleanEventId = normalizeId(eventId, 'telemetry.eventId');
    final cleanDeviceId = normalizeId(deviceId, 'telemetry.deviceId');
    final cleanNonce = normalizeName(nonce, 'telemetry.nonce');
    final ts = occurredAt.toUtc().toIso8601String();
    final frozen = freezeMetadata(payload);
    final msg = CanonicalJson.encode(<String, Object?>{
      'type': 'iot_telemetry_v1',
      'eventId': cleanEventId,
      'deviceId': cleanDeviceId,
      'category': category.wireName,
      'occurredAt': ts,
      'nonce': cleanNonce,
      'payload': frozen,
      'scannedCodeValue': scannedCodeValue,
    });
    final sig = await deviceSigner.sign(msg);
    return DeviceTelemetryEvent(
      eventId: cleanEventId,
      deviceId: cleanDeviceId,
      category: category,
      occurredAt: ts,
      nonce: cleanNonce,
      payload: frozen,
      scannedCodeValue: scannedCodeValue,
      signature: sig,
    );
  }
}

/// Bridge ingesting cryptographically signed Smart Scale, Smart Shelf, and RFID telemetry
/// into [InventoryEngine] while rejecting unknown, revoked, unauthorized, spoofed, or replayed devices.
final class IoTBridgeService {
  final InventoryEngine engine;
  final int maxTelemetryAgeSeconds;
  final int maxFutureSkewSeconds;
  final Set<String> _seenNonces = <String>{};

  IoTBridgeService({
    required this.engine,
    this.maxTelemetryAgeSeconds = 300,
    this.maxFutureSkewSeconds = 60,
  });

  /// Registers an enterprise IoT device with its cryptographic public key / verifier binding
  /// and explicit category capability.
  Future<DeviceIdentity> registerIoTDevice({
    required RequestContext ctx,
    required String deviceId,
    required String name,
    required IoTDeviceCategory category,
    required String publicKey,
    String? boundUserId,
    String? nodeId,
  }) =>
      engine.registerDevice(
        ctx: ctx,
        deviceId: deviceId,
        name: name,
        kind: category == IoTDeviceCategory.rfidReader ? DeviceKind.scanner : DeviceKind.sensor,
        publicKey: publicKey,
        capabilities: <String>[category.requiredCapability, 'telemetry:ingest'],
        boundUserId: boundUserId,
        nodeId: nodeId,
      );

  /// Verifies device registration, active status, category capability, registered key binding,
  /// cryptographic signature, freshness, and nonce replay before ingesting into [InventoryEngine].
  Future<DeviceIngestionResult> ingestSignedTelemetry({
    required RequestContext ctx,
    required DeviceTelemetryEvent event,
    required EnvelopeSigner deviceVerifier,
    bool createAlertOnAnomaly = true,
  }) async {
    final device = engine.state.devices[event.deviceId];
    assertDomain(device != null, 'IOT_UNAUTHORIZED_DEVICE', 'Unregistered IoT device: ${event.deviceId}');
    assertDomain(device!.status == DeviceStatus.active, 'DEVICE_REVOKED', 'IoT device "${event.deviceId}" is revoked');
    assertDomain(
      device.capabilities.contains(event.category.requiredCapability),
      'IOT_CAPABILITY_DENIED',
      'Device "${event.deviceId}" lacks capability "${event.category.requiredCapability}"',
    );

    // Verify that the supplied verifier matches the device's registered cryptographic identity!
    final expectedRegisteredKey = device.publicKey.trim();
    if (deviceVerifier is Ed25519EnvelopeSigner) {
      assertDomain(
        deviceVerifier.publicKeyBase64 == expectedRegisteredKey,
        'IOT_KEY_MISMATCH',
        'Ed25519 verifier public key does not match registered key for "${event.deviceId}"',
      );
    } else {
      // For HMAC or custom signers, registered publicKey must match `keyId` or `algorithm:keyId`
      final matchesKeyId = expectedRegisteredKey == deviceVerifier.keyId ||
          expectedRegisteredKey == '${deviceVerifier.algorithm}:${deviceVerifier.keyId}';
      assertDomain(
        matchesKeyId,
        'IOT_KEY_MISMATCH',
        'Device verifier keyId "${deviceVerifier.keyId}" does not match registered identity for "${event.deviceId}"',
      );
    }

    // Verify cryptographic signature
    final sigValid = await deviceVerifier.verify(event.signingMessage(), event.signature);
    assertDomain(
      sigValid,
      'IOT_SIGNATURE_INVALID',
      'Cryptographic signature verification failed for IoT event "${event.eventId}"',
    );

    // Freshness check
    final now = engine.clock.nowUtc();
    final ts = DateTime.parse(event.occurredAt).toUtc();
    final ageSec = now.difference(ts).inSeconds;
    assertDomain(
      ageSec <= maxTelemetryAgeSeconds && ageSec >= -maxFutureSkewSeconds,
      'IOT_TELEMETRY_STALE',
      'IoT telemetry timestamp is outside allowed freshness window (${ageSec}s)',
    );

    // Nonce replay protection (persisted via authoritative Event Log to survive SQLite restarts)
    final replayKey = '${event.deviceId}::${event.nonce}';
    var seenInStore = _seenNonces.contains(replayKey);
    if (!seenInStore) {
      final allEvents = await engine.eventStore.readAll();
      for (final env in allEvents) {
        if (env.eventType != DomainEventType.deviceTelemetryRecorded) continue;
        if (env.aggregateId != event.deviceId) continue;
        final tel = env.payload['telemetry'] as Map<Object?, Object?>?;
        if (tel?['iotNonce'] == event.nonce) {
          seenInStore = true;
          _seenNonces.add(replayKey);
          break;
        }
      }
    }
    assertDomain(
      !seenInStore,
      'IOT_REPLAY_DETECTED',
      'Duplicate telemetry nonce "${event.nonce}" for device "${event.deviceId}"',
    );

    String? alertTitle;
    String? alertDescription;
    var alertSeverity = TaskSeverity.warning;
    if (createAlertOnAnomaly) {
      if (event.category == IoTDeviceCategory.smartShelf) {
        final detected = event.payload['detectedCount'] as int?;
        final threshold = event.payload['lowStockThreshold'] as int?;
        final expected = event.payload['expectedCount'] as int?;
        if (detected != null && threshold != null && detected <= threshold) {
          alertTitle = 'Smart shelf low stock (${event.payload['slotId'] ?? event.deviceId})';
          alertDescription = 'Detected $detected units (threshold <= $threshold)';
          alertSeverity = detected == 0 ? TaskSeverity.critical : TaskSeverity.warning;
        } else if (detected != null && expected != null && detected != expected) {
          alertTitle = 'Smart shelf count discrepancy (${event.payload['slotId'] ?? event.deviceId})';
          alertDescription = 'Detected $detected units vs expected $expected';
        }
      } else if (event.category == IoTDeviceCategory.smartScale && event.payload['stable'] == false) {
        alertTitle = 'Smart scale unstable reading (${event.deviceId})';
        alertDescription = 'Scale reported unstable measurement at ${event.payload['nodeId']}';
        alertSeverity = TaskSeverity.info;
      }
    }

    final enrichedTelemetry = <String, Object?>{
      ...event.payload,
      'iotEventId': event.eventId,
      'iotCategory': event.category.wireName,
      'iotNonce': event.nonce,
      'iotSignatureKeyId': event.signature.keyId,
      'iotSignatureAlg': event.signature.algorithm,
    };

    final result = await engine.ingestDeviceEvent(
      ctx: ctx,
      deviceId: event.deviceId,
      telemetry: enrichedTelemetry,
      scannedCodeValue: event.scannedCodeValue,
      alertTitle: alertTitle,
      alertDescription: alertDescription,
      alertSeverity: alertSeverity,
    );
    _seenNonces.add(replayKey);
    return result;
  }
}
