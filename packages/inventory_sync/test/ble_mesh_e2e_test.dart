import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_storage/inventory_storage.dart';
import 'package:inventory_sync/inventory_sync.dart';
import 'package:test/test.dart';

Future<({
  SqliteInventoryStorage storage,
  InventoryEngine engine,
  InMemoryDeviceAuthProvider auth,
  CausalSyncEngine sync,
  String adminId,
  String itemId,
  String nodeId,
})> _createRealSqlitePeer({
  required String deviceId,
  bool seedCatalog = false,
}) async {
  final signer = HmacSha256Signer(
    keyId: 'k-ble-shared',
    secret: 'inventoryos-phase2-ble-hmac-secret',
  );
  final storage = await SqliteInventoryStorage.openInMemory(verifier: signer);
  final auth = InMemoryDeviceAuthProvider();

  String adminId = '';
  String itemId = '';
  String nodeId = '';

  if (seedCatalog) {
    final boot = InventoryEngine(
      eventStore: storage.eventStore,
      localDeviceId: deviceId,
      signer: signer,
      securityMode: SecurityMode.bootstrap,
    );
    final bootstrapCtx = RequestContext(deviceId: deviceId);
    final role = await boot.createRole(
      ctx: bootstrapCtx,
      name: 'Admin',
      permissions: Permissions.all,
    );
    final admin = await boot.createUser(
      ctx: bootstrapCtx,
      displayName: 'Owner',
      roleIds: <String>[role.id],
    );
    adminId = admin.id;
  }

  final engine = InventoryEngine(
    eventStore: storage.eventStore,
    localDeviceId: deviceId,
    signer: signer,
    securityMode: SecurityMode.secured,
  );
  if (seedCatalog) {
    await engine.rebuildFromStore();
    final adminCtx = RequestContext(actorId: adminId, deviceId: deviceId);

    final node = await engine.createNode(
      ctx: adminCtx,
      name: 'Basement Shelf A1',
      kind: NodeKind.shelf,
    );
    nodeId = node.id;

    final type = await engine.createItemType(
      ctx: adminCtx,
      sku: 'BOLT-M8-SS',
      name: 'M8 Stainless Bolt',
      trackingMode: TrackingMode.bulk,
      unit: 'pcs',
    );
    final item = await engine.createItem(
      ctx: adminCtx,
      typeId: type.id,
      quantity: 50,
    );
    itemId = item.id;

    await engine.placeItem(
      ctx: adminCtx,
      itemId: itemId,
      nodeId: nodeId,
      quantity: 50,
    );
  }

  final sync = CausalSyncEngine(
    engine: engine,
    receiptStore: storage.receiptStore,
    authProvider: auth,
    deviceId: deviceId,
  );

  return (
    storage: storage,
    engine: engine,
    auth: auth,
    sync: sync,
    adminId: adminId,
    itemId: itemId,
    nodeId: nodeId,
  );
}

void main() {
  group('BLE Beacon & Platform Capabilities', () {
    test('compact 24-byte BleBeacon encodes/decodes cleanly and matches SSID hash', () {
      final hlc = Hlc(physicalMs: 1733165000123, logical: 7, nodeId: 'dev-host');
      final beacon = BleBeacon.fromDevice(
        deviceId: 'dev-host',
        hlc: hlc,
        wifiCapable: true,
        wifiSsid: 'Workshop-5G',
      );
      final encoded = beacon.encodeCompactBytes();
      expect(encoded.length, equals(BleBeacon.compactByteLength));
      expect(encoded.length, lessThanOrEqualTo(31)); // Fits BLE 4.2 legacy AD packet

      final decoded = BleBeacon.decodeCompactBytes(encoded);
      expect(decoded.protocolVersion, equals(1));
      expect(decoded.wifiCapable, isTrue);
      expect(decoded.matchesDeviceId('dev-host'), isTrue);
      expect(decoded.matchesDeviceId('dev-other'), isFalse);
      expect(decoded.matchesSsid('Workshop-5G'), isTrue);
      expect(decoded.matchesSsid('Other-WiFi'), isFalse);
      expect(decoded.hlcPhysicalMsHint, equals(hlc.physicalMs));
      expect(decoded.hlcLogicalHint, equals(hlc.logical));

      const androidCaps = BlePlatformCapabilities.androidDefault();
      const iosCaps = BlePlatformCapabilities.iosDefault();
      expect(androidCaps.supportsAndroidGattServer, isTrue);
      expect(iosCaps.supportsIosCoreBluetoothPeripheral, isTrue);
      expect(iosCaps.supportsIosMultipeerConnectivity, isTrue);
      expect(androidCaps.negotiateMtu(iosCaps.maxMtu, 512), equals(185));
    });
  });

  group('Real 2-SQLite-DB Lossy BLE GATT Sync (MTU=23 & MTU=185)', () {
    for (final mtu in <int>[23, 185]) {
      test('converges 2 real SQLite DBs over lossy BLE link (MTU=$mtu, drops + out-of-order + CRC-16 byte flips)', () async {
        final host = await _createRealSqlitePeer(deviceId: 'dev-host', seedCatalog: true);
        final mobile = await _createRealSqlitePeer(deviceId: 'dev-mobile', seedCatalog: false);
        addTearDown(() async {
          await host.storage.close();
          await mobile.storage.close();
        });

        // Register authenticated paired mobile token on host.
        host.auth.registerToken(
          deviceId: 'dev-mobile',
          authToken: 'tok-mobile-1',
          actorId: host.adminId,
        );

        final sharedKey = BleSecureChannel.deriveSharedKey('paired-ecdh-secret-mtu-$mtu');
        final faultProfile = BleRadioFaultProfile(
          // Drop early and mid frames on first attempt to force real selective NACK retransmit!
          dropFirstAttemptIndices: <int>{1, 4, 9},
          // Flip a byte in frames to trigger CRC-16 failure + selective NACK retransmit!
          corruptFirstAttemptIndices: <int>{2, 6, 11},
          reverseBurstOrder: true,
        );
        final network = SimulatedBleGattNetwork(faultProfile: faultProfile);

        final caps = BlePlatformCapabilities(
          minMtu: 20,
          maxMtu: mtu,
          preferredMtu: mtu,
        );
        final hostAdapter = network.createAdapter(peerId: 'ble-host', capabilities: caps);
        final mobileAdapter = network.createAdapter(peerId: 'ble-mobile', capabilities: caps);
        addTearDown(() async {
          await hostAdapter.dispose();
          await mobileAdapter.dispose();
        });

        final limits = const BleProtocolLimits(
          ackWaitInterval: Duration(milliseconds: 25),
          sessionTimeout: Duration(seconds: 10),
          maxRetransmitRounds: 12,
        );
        final serverMetrics = BleTransportMetrics();
        final clientMetrics = BleTransportMetrics();

        final rpcServer = BleGattRpcServer(
          syncEngine: host.sync,
          sharedKey: sharedKey,
          localDeviceId: 'dev-host',
          expectedRemoteDeviceId: 'dev-mobile',
          limits: limits,
          metrics: serverMetrics,
        );
        await rpcServer.bindToAdapter(hostAdapter);
        addTearDown(rpcServer.close);

        final conn = await mobileAdapter.connect('ble-host', desiredMtu: mtu);
        expect(conn.negotiatedMtu, equals(mtu));

        final transport = BleMeshTransport.overGattSession(
          connection: conn,
          sharedKey: sharedKey,
          localDeviceId: 'dev-mobile',
          remoteDeviceId: 'dev-host',
          platformCapabilities: caps,
          limits: limits,
          metrics: clientMetrics,
        );
        addTearDown(transport.close);

        // Execute real pull sync from host SQLite DB -> mobile SQLite DB over lossy BLE GATT.
        final pullResult = await mobile.sync.syncWithTransport(
          transport,
          authToken: 'tok-mobile-1',
          actorId: host.adminId,
        );
        expect(pullResult.pulledEventsCount, greaterThan(0));
        expect(mobile.engine.currentRevision, equals(host.engine.currentRevision));
        expect(mobile.engine.headHash, equals(host.engine.headHash));

        // Now push a real inventory mutation from mobile -> host over the same lossy BLE link!
        final pushOp = SyncPushOperation(
          idempotencyKey: 'ble-recv-mtu-$mtu',
          type: 'receive_item',
          originDeviceId: 'dev-mobile',
          actorId: host.adminId,
          baseRevision: mobile.engine.currentRevision,
          targetEntityId: host.itemId,
          clientHlc: mobile.engine.currentHlc.tick(DateTime.now().toUtc().millisecondsSinceEpoch),
          payload: <String, Object?>{
            'itemId': host.itemId,
            'nodeId': host.nodeId,
            'quantity': 15,
          },
        );
        final pushResult = await mobile.sync.syncWithTransport(
          transport,
          authToken: 'tok-mobile-1',
          actorId: host.adminId,
          pendingOperations: <SyncPushOperation>[pushOp],
        );
        expect(pushResult.pushOutcomes.single.status, equals(SyncOutcomeStatus.applied));

        // Verify both real SQLite DBs converged identically with 50 + 15 = 65 qty!
        expect(mobile.engine.currentRevision, equals(host.engine.currentRevision));
        expect(mobile.engine.headHash, equals(host.engine.headHash));
        final hostEvents = await host.storage.eventStore.readAll();
        final mobileEvents = await mobile.storage.eventStore.readAll();
        expect(mobileEvents.length, equals(hostEvents.length));
        expect(mobileEvents.map((e) => e.eventId).toList(), equals(hostEvents.map((e) => e.eventId).toList()));

        final hostQty = host.engine.state.placements.values
            .where((p) => p.isActive)
            .fold<double>(0, (s, p) => s + p.quantity);
        final mobileQty = mobile.engine.state.placements.values
            .where((p) => p.isActive)
            .fold<double>(0, (s, p) => s + p.quantity);
        expect(hostQty, equals(65));
        expect(mobileQty, equals(65));

        // Verify lossy radio faults actually occurred AND selective NACK recovered them!
        expect(faultProfile.droppedFramesCount, greaterThan(0));
        expect(faultProfile.corruptedFramesCount, greaterThan(0));
        expect(faultProfile.reorderedBurstsCount, greaterThan(0));
        expect(serverMetrics.crcErrorsDetected + clientMetrics.crcErrorsDetected, greaterThan(0));
        expect(serverMetrics.nacksSent + clientMetrics.nacksSent, greaterThan(0));
        expect(serverMetrics.retransmittedFrames + clientMetrics.retransmittedFrames, greaterThan(0));
        expect(serverMetrics.bytesCompressed + clientMetrics.bytesCompressed,
            lessThan(serverMetrics.bytesRaw + clientMetrics.bytesRaw));
      });
    }
  });

  group('Adversarial BLE Security & DoS Protection', () {
    test('rejects oversized frame DoS, max-frame/max-payload DoS, gzip bombs, and session timeouts', () {
      const limits = BleProtocolLimits(
        maxFrameBytes: 185,
        maxFramesPerMessage: 4,
        maxPayloadBytes: 256,
        maxDecompressedBytes: 512,
        sessionTimeout: Duration(seconds: 5),
      );
      final codec = BleSessionCodec(mtu: 64, limits: limits);

      // 1. Oversized frame (> negotiated MTU) rejected
      final oversized = Uint8List(65);
      expect(
        () => codec.decodeFrame(oversized),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_FRAME_OVERSIZED')),
      );

      // 2. Oversized payload (> maxPayloadBytes) rejected
      expect(
        () => codec.encodeDataFrames(sessionId: 2, payload: Uint8List(300)),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_PAYLOAD_LIMIT_EXCEEDED')),
      );

      // 3. Max frames per message exceeded (> maxFramesPerMessage=4)
      expect(
        () => codec.encodeDataFrames(sessionId: 2, payload: Uint8List(250)),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_FRAME_LIMIT_EXCEEDED')),
      );

      // 4. Gzip decompression bomb rejected immediately
      final hugeZeros = Uint8List(4096);
      final tinyBomb = Uint8List.fromList(gzip.encode(hugeZeros));
      expect(tinyBomb.length, lessThan(128));
      expect(
        () => BleCompression.decompress(tinyBomb, maxDecompressedBytes: 512),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_DECOMPRESSED_LIMIT_EXCEEDED')),
      );

      // 5. Half-open session timeout eviction
      var clock = DateTime.utc(2026, 12, 2, 12, 0, 0);
      final reassembler = BleSessionReassembler(limits: limits, nowUtc: () => clock);
      final frames = codec.encodeDataFrames(sessionId: 10, payload: Uint8List(90));
      expect(frames.length, greaterThan(1));
      reassembler.ingest(codec.decodeFrame(frames.first));
      expect(reassembler.activeSessionCount, equals(1));
      clock = clock.add(const Duration(seconds: 6));
      expect(reassembler.activeSessionCount, equals(0));
    });

    test('rejects tampered ciphertext/MAC, wrong key, reflection, and live replayed BLE frames/sessions', () async {
      final keyA = BleSecureChannel.deriveSharedKey('paired-key-a');
      final keyWrong = BleSecureChannel.deriveSharedKey('attacker-wrong-key');
      final guard = BleReplayGuard();

      final sender = BleSecureChannel(
        sharedKey: keyA,
        localDeviceId: 'dev-mobile',
        remoteDeviceId: 'dev-host',
        isInitiator: true,
        replayGuard: guard,
      );
      final receiver = BleSecureChannel(
        sharedKey: keyA,
        localDeviceId: 'dev-host',
        remoteDeviceId: 'dev-mobile',
        isInitiator: false,
        replayGuard: guard,
      );
      final aad = Uint8List.fromList(utf8.encode('io-ble-rpc-v1|dev-mobile->dev-host'));
      final plain = Uint8List.fromList(utf8.encode('{"op":"handshake"}'));

      final sealed = sender.seal(sessionId: 2, plaintext: plain, aad: aad);

      // 1. Tampered ciphertext byte -> BLE_AUTH_FAILED
      final tamperedCt = Uint8List.fromList(sealed)..[sealed.length - 1] ^= 0x01;
      expect(
        () => receiver.open(expectedSessionId: 2, sealed: tamperedCt, aad: aad),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_AUTH_FAILED')),
      );

      // 2. Tampered MAC tag -> BLE_AUTH_FAILED
      final tamperedMac = Uint8List.fromList(sealed)..[42] ^= 0x80;
      expect(
        () => receiver.open(expectedSessionId: 2, sealed: tamperedMac, aad: aad),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_AUTH_FAILED')),
      );

      // 3. Wrong key -> BLE_AUTH_FAILED
      final wrongReceiver = BleSecureChannel(
        sharedKey: keyWrong,
        localDeviceId: 'dev-host',
        remoteDeviceId: 'dev-mobile',
        isInitiator: false,
      );
      expect(
        () => wrongReceiver.open(expectedSessionId: 2, sealed: sealed, aad: aad),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_AUTH_FAILED')),
      );

      // 4. Reflection attack (sender receives own outbound direction) -> BLE_DIRECTION_MISMATCH
      expect(
        () => sender.open(expectedSessionId: 2, sealed: sealed, aad: aad),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_DIRECTION_MISMATCH')),
      );

      // 5. Valid open succeeds, then immediate replay -> BLE_REPLAY_DETECTED
      expect(receiver.open(expectedSessionId: 2, sealed: sealed, aad: aad), equals(plain));
      expect(
        () => receiver.open(expectedSessionId: 2, sealed: sealed, aad: aad),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_REPLAY_DETECTED')),
      );

      // 6. Retire session on close, then replay on a brand-new BleSecureChannel sharing replayGuard -> BLE_SESSION_REPLAY_DETECTED
      receiver.close();
      final nextReceiver = BleSecureChannel(
        sharedKey: keyA,
        localDeviceId: 'dev-host',
        remoteDeviceId: 'dev-mobile',
        isInitiator: false,
        replayGuard: guard,
      );
      final sealedNextCounter = sender.seal(sessionId: 4, plaintext: plain, aad: aad);
      expect(
        () => nextReceiver.open(expectedSessionId: 4, sealed: sealedNextCounter, aad: aad),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_SESSION_REPLAY_DETECTED')),
      );

      // 7. Live GATT wire replay & oversized frame injection against real BleGattRpcServer!
      final host = await _createRealSqlitePeer(deviceId: 'dev-host', seedCatalog: true);
      addTearDown(host.storage.close);
      host.auth.registerToken(
        deviceId: 'dev-mobile',
        authToken: 'tok-m',
        actorId: host.adminId,
      );

      final capturedClientDataFrames = <Uint8List>[];
      final captureProfile = BleRadioFaultProfile(
        onWireFrame: (from, to, frame) {
          if (from == 'ble-mobile' && (frame[1] & 0x0F) == BleFrameType.data.code) {
            capturedClientDataFrames.add(frame);
          }
        },
      );
      final network = SimulatedBleGattNetwork(faultProfile: captureProfile);
      final hostAdapter = network.createAdapter(peerId: 'ble-host');
      final mobileAdapter = network.createAdapter(peerId: 'ble-mobile');
      addTearDown(() async {
        await hostAdapter.dispose();
        await mobileAdapter.dispose();
      });

      final serverErrors = <String>[];
      final serverMetrics = BleTransportMetrics();
      final liveGuard = BleReplayGuard();
      final rpcServer = BleGattRpcServer(
        syncEngine: host.sync,
        sharedKey: keyA,
        localDeviceId: 'dev-host',
        expectedRemoteDeviceId: 'dev-mobile',
        replayGuard: liveGuard,
        metrics: serverMetrics,
        onSecurityError: (err) => serverErrors.add(err.code),
      );
      await rpcServer.bindToAdapter(hostAdapter);
      addTearDown(rpcServer.close);

      final conn1 = await mobileAdapter.connect('ble-host', desiredMtu: 185);
      final transport1 = BleMeshTransport.overGattSession(
        connection: conn1,
        sharedKey: keyA,
        localDeviceId: 'dev-mobile',
        remoteDeviceId: 'dev-host',
      );
      await transport1.handshake(SyncHandshakeRequest(
        deviceId: 'dev-mobile',
        authToken: 'tok-m',
        clientHlc: Hlc.initial('dev-mobile', DateTime.now().toUtc().millisecondsSinceEpoch),
        lastKnownRevision: 0,
      ));
      expect(capturedClientDataFrames, isNotEmpty);
      await transport1.close();

      // Open raw attacker GATT connection and (a) inject oversized DoS frame, (b) replay captured frames!
      final attackerConn = await mobileAdapter.connect('ble-host', desiredMtu: 185);
      addTearDown(attackerConn.close);
      await attackerConn.writeFrame(Uint8List(300)); // > 185 MTU
      for (final frame in List<Uint8List>.of(capturedClientDataFrames)) {
        await attackerConn.writeFrame(frame);
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(serverMetrics.oversizedFramesRejected, greaterThanOrEqualTo(1));
      expect(serverMetrics.replaysRejected, greaterThanOrEqualTo(1));
      expect(serverErrors, contains('BLE_FRAME_OVERSIZED'));
      expect(
        serverErrors.any((c) => c == 'BLE_REPLAY_DETECTED' || c == 'BLE_SESSION_REPLAY_DETECTED'),
        isTrue,
      );
    });

    test('red-team regressions: flag-bit AAD binding, pre-auth sessionId non-poisoning, and disconnect nonce retirement', () async {
      final host = await _createRealSqlitePeer(deviceId: 'dev-host', seedCatalog: true);
      addTearDown(host.storage.close);
      host.auth.registerToken(
        deviceId: 'dev-mobile',
        authToken: 'tok-rt',
        actorId: host.adminId,
      );

      final keyA = BleSecureChannel.deriveSharedKey('red-team-ble-secret');
      final network = SimulatedBleGattNetwork();
      final hostAdapter = network.createAdapter(peerId: 'ble-host');
      final mobileAdapter = network.createAdapter(peerId: 'ble-mobile');
      addTearDown(() async {
        await hostAdapter.dispose();
        await mobileAdapter.dispose();
      });

      final serverErrors = <String>[];
      final liveGuard = BleReplayGuard();
      final rpcServer = BleGattRpcServer(
        syncEngine: host.sync,
        sharedKey: keyA,
        localDeviceId: 'dev-host',
        expectedRemoteDeviceId: 'dev-mobile',
        replayGuard: liveGuard,
        onSecurityError: (err) => serverErrors.add(err.code),
      );
      await rpcServer.bindToAdapter(hostAdapter);
      addTearDown(rpcServer.close);

      // 1a. Reassembler rejects inconsistent fragment baseFlags + corrupt gzip throws DomainError
      final codec = BleSessionCodec(mtu: 64);
      final validPair = codec.encodeDataFrames(
        sessionId: 12,
        payload: Uint8List(90),
        flags: BleFrameFlags.encryptedAead,
      );
      final flippedPair = codec.encodeDataFrames(
        sessionId: 12,
        payload: Uint8List(90),
        flags: BleFrameFlags.encryptedAead | BleFrameFlags.compressedGzip,
      );
      final reassembler = BleSessionReassembler();
      reassembler.ingest(codec.decodeFrame(validPair[0]));
      expect(
        () => reassembler.ingest(codec.decodeFrame(flippedPair[1])),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_FLAGS_MISMATCH')),
      );
      expect(
        () => BleCompression.decompress(
          Uint8List.fromList(<int>[0x1F, 0x8B, 0x00, 0xFF, 0x42]),
          maxDecompressedBytes: 512,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_DECOMPRESS_FAILED')),
      );

      // 1b. Live GATT flag-bit flip (compressedGzip) with valid CRC-16 -> BLE_AUTH_FAILED (zero uncaught crash)
      final connFlag = await mobileAdapter.connect('ble-host', desiredMtu: 185);
      final rawChannel = BleSecureChannel(
        sharedKey: keyA,
        localDeviceId: 'dev-mobile',
        remoteDeviceId: 'dev-host',
        isInitiator: true,
      );
      final hsBody = SyncV1JsonCodec.encodeHandshakeRequest(
        SyncHandshakeRequest(
          deviceId: 'dev-mobile',
          authToken: 'tok-rt',
          clientHlc: Hlc.initial('dev-mobile', DateTime.now().toUtc().millisecondsSinceEpoch),
          lastKnownRevision: 0,
        ),
      );
      final plainReq = Uint8List.fromList(
        utf8.encode(jsonEncode(<String, Object?>{'op': 'handshake', 'body': hsBody})),
      );
      const origFlags = BleFrameFlags.encryptedAead;
      final sealedValid = rawChannel.seal(
        sessionId: 2,
        plaintext: plainReq,
        aad: Uint8List.fromList(utf8.encode('io-ble-rpc-v1|dev-mobile->dev-host|flags=$origFlags')),
      );
      final frameCodec185 = BleSessionCodec(mtu: 185);
      // Re-frame with flipped compressedGzip flag and freshly computed valid CRC-16
      final flippedFrames = frameCodec185.encodeDataFrames(
        sessionId: 2,
        payload: sealedValid,
        flags: origFlags | BleFrameFlags.compressedGzip,
      );
      for (final f in flippedFrames) {
        await connFlag.writeFrame(f);
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(serverErrors, contains('BLE_AUTH_FAILED'));
      await connFlag.close();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(rpcServer.activeConnectionCount, equals(0));

      // 2. Spoofed 1-frame DATA packet for sessionId=2 MUST NOT poison next legit sessionId=2 RPC!
      serverErrors.clear();
      final connPoison = await mobileAdapter.connect('ble-host', desiredMtu: 185);
      addTearDown(connPoison.close);
      final spoofedFrames = frameCodec185.encodeDataFrames(
        sessionId: 2,
        payload: Uint8List.fromList(List<int>.filled(64, 0xAB)),
        flags: BleFrameFlags.encryptedAead,
      );
      expect(spoofedFrames.length, equals(1));
      await connPoison.writeFrame(spoofedFrames.single);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(serverErrors, contains('BLE_AUTH_FAILED'));

      // Now run a legitimate BleMeshTransport handshake on the SAME connection (uses sessionId=2!)
      final legitTransport = BleMeshTransport.overGattSession(
        connection: connPoison,
        sharedKey: keyA,
        localDeviceId: 'dev-mobile',
        remoteDeviceId: 'dev-host',
      );
      final hsResp = await legitTransport.handshake(
        SyncHandshakeRequest(
          deviceId: 'dev-mobile',
          authToken: 'tok-rt',
          clientHlc: Hlc.initial('dev-mobile', DateTime.now().toUtc().millisecondsSinceEpoch),
          lastKnownRevision: 0,
        ),
      );
      expect(hsResp.serverRevision, equals(host.engine.currentRevision));
      await legitTransport.close();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(rpcServer.activeConnectionCount, equals(0));

      // 3. Disconnect immediately retires sessionNonce -> fresh counter on same nonce rejected with BLE_SESSION_REPLAY_DETECTED
      serverErrors.clear();
      final connSession1 = await mobileAdapter.connect('ble-host', desiredMtu: 185);
      final trackedChannel = BleSecureChannel(
        sharedKey: keyA,
        localDeviceId: 'dev-mobile',
        remoteDeviceId: 'dev-host',
        isInitiator: true,
      );
      final aadUncompressed = Uint8List.fromList(
        utf8.encode('io-ble-rpc-v1|dev-mobile->dev-host|flags=${BleFrameFlags.encryptedAead}'),
      );
      final msg1 = trackedChannel.seal(sessionId: 2, plaintext: plainReq, aad: aadUncompressed);
      for (final f in frameCodec185.encodeDataFrames(
        sessionId: 2,
        payload: msg1,
        flags: BleFrameFlags.encryptedAead,
      )) {
        await connSession1.writeFrame(f);
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(rpcServer.activeConnectionCount, equals(1));

      // Disconnect connSession1 WITHOUT shutting down rpcServer!
      await connSession1.close();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(rpcServer.activeConnectionCount, equals(0));

      // Open connSession2 and send next counter (sessionId=4) under the retired sessionNonce
      final connSession2 = await mobileAdapter.connect('ble-host', desiredMtu: 185);
      addTearDown(connSession2.close);
      final msg2SameNonce = trackedChannel.seal(
        sessionId: 4,
        plaintext: plainReq,
        aad: aadUncompressed,
      );
      for (final f in frameCodec185.encodeDataFrames(
        sessionId: 4,
        payload: msg2SameNonce,
        flags: BleFrameFlags.encryptedAead,
      )) {
        await connSession2.writeFrame(f);
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(serverErrors, contains('BLE_SESSION_REPLAY_DETECTED'));
    });
  });

  group('SyncTransportOrchestrator: Routerless Blackout -> Automatic BLE -> Wi-Fi LAN Upgrade', () {
    test('syncs over BLE during blackout, then upgrades to Wi-Fi LAN for bulk + media with ZERO duplicates', () async {
      final host = await _createRealSqlitePeer(deviceId: 'dev-host', seedCatalog: true);
      final mobile = await _createRealSqlitePeer(deviceId: 'dev-mobile', seedCatalog: false);
      addTearDown(() async {
        await host.storage.close();
        await mobile.storage.close();
      });

      host.auth.registerToken(
        deviceId: 'dev-mobile',
        authToken: 'tok-mobile',
        actorId: host.adminId,
      );
      final sharedKey = BleSecureChannel.deriveSharedKey('orchestrator-paired-secret');

      // Real BLE radio network
      final bleNet = SimulatedBleGattNetwork();
      final hostBle = bleNet.createAdapter(peerId: 'ble-host');
      final mobileBle = bleNet.createAdapter(peerId: 'ble-mobile');
      addTearDown(() async {
        await hostBle.dispose();
        await mobileBle.dispose();
      });

      final rpcServer = BleGattRpcServer(
        syncEngine: host.sync,
        sharedKey: sharedKey,
        localDeviceId: 'dev-host',
        expectedRemoteDeviceId: 'dev-mobile',
      );
      await rpcServer.bindToAdapter(hostBle);
      addTearDown(rpcServer.close);

      // Host advertises BLE beacon WITHOUT Wi-Fi (router blackout / basement)
      await hostBle.startAdvertising(
        BleBeacon.fromDevice(
          deviceId: 'dev-host',
          hlc: host.engine.currentHlc,
          wifiCapable: false,
        ),
        deviceId: 'dev-host',
        displayName: 'Warehouse Host',
      );

      // Backing Wi-Fi LAN peer hub (simulates reachable LAN HTTP endpoint once Wi-Fi recovers)
      final wifiHub = InMemoryPeerHub();
      wifiHub.register('dev-host', host.sync);
      var wifiFactoryInvocations = 0;

      final orchestrator = SyncTransportOrchestrator(
        localSyncEngine: mobile.sync,
        bleAdapter: mobileBle,
        localWifiSsid: null, // Blackout: no Wi-Fi!
        preferWifiLanOverBle: false, // Allow starting on BLE to verify mid-session BLE -> Wi-Fi upgrade
        bleTransportFactory: (peer) async {
          final conn = await mobileBle.connect(peer.blePeerId!, desiredMtu: 185);
          return BleMeshTransport.overGattSession(
            connection: conn,
            sharedKey: sharedKey,
            localDeviceId: 'dev-mobile',
            remoteDeviceId: peer.deviceId,
          );
        },
        wifiTransportFactory: (peer, {upgradeOffer}) async {
          wifiFactoryInvocations += 1;
          return wifiHub.transportTo(
            localDeviceId: 'dev-mobile',
            targetPeerId: 'dev-host',
          );
        },
      );
      addTearDown(orchestrator.dispose);

      orchestrator.registerKnownPeer(
        deviceId: 'dev-host',
        displayName: 'Warehouse Host',
        isPaired: true,
        isE2eeEnabled: true,
      );

      // Before discovery -> offline
      expect(orchestrator.currentStatus.state, equals(SyncConnectionState.offline));

      // Discover BLE peer during blackout
      await orchestrator.startDiscovery();
      expect(orchestrator.currentStatus.state, equals(SyncConnectionState.bleNearby));
      expect(orchestrator.currentStatus.blePeerCount, equals(1));
      expect(orchestrator.currentStatus.wifiPeerCount, equals(0));

      // PHASE A: Routerless BLE sync during blackout
      final blackoutRes = await orchestrator.syncWithPeer(
        'dev-host',
        authToken: 'tok-mobile',
        actorId: host.adminId,
      );
      expect(blackoutRes.transportUsed, equals(SyncTransportKind.bleMesh));
      expect(blackoutRes.upgradedFromBleToWifi, isFalse);
      expect(blackoutRes.blePulledEventsCount, greaterThan(0));
      expect(blackoutRes.wifiPulledEventsCount, equals(0));
      expect(wifiFactoryInvocations, equals(0));
      expect(mobile.engine.currentRevision, equals(host.engine.currentRevision));
      expect(mobile.engine.headHash, equals(host.engine.headHash));
      expect(orchestrator.currentStatus.state, equals(SyncConnectionState.synced));

      // PHASE B: Host accumulates 10 new bulk events while Wi-Fi LAN recovers on matching SSID!
      final adminCtx = RequestContext(actorId: host.adminId, deviceId: 'dev-host');
      for (var i = 0; i < 10; i++) {
        await host.engine.receiveItem(
          ctx: adminCtx,
          itemId: host.itemId,
          nodeId: host.nodeId,
          quantity: 1,
        );
      }

      const sharedSsid = 'Shop-WiFi-5G';
      final upgradeOffer = WifiUpgradeOffer(
        sessionId: 'wifi-up-phase2',
        host: '192.168.1.42',
        port: 53317,
        wifiDirectSsid: sharedSsid,
        ssidHashHex: BleBeacon.hashSsidHex(sharedSsid),
        ephemeralPublicKeyBase64: base64Encode(List<int>.filled(32, 9)),
        reason: 'lan_available_same_ssid',
      );
      await hostBle.startAdvertising(
        BleBeacon.fromDevice(
          deviceId: 'dev-host',
          hlc: host.engine.currentHlc,
          wifiCapable: true,
          wifiSsid: sharedSsid,
        ),
        deviceId: 'dev-host',
        displayName: 'Warehouse Host',
        wifiUpgradeOffer: upgradeOffer,
      );
      orchestrator.updateLocalWifiSsid(sharedSsid);

      // Prepare real SHA-256 verified media chunk to transfer over the upgraded Wi-Fi LAN link
      final photoBytes = Uint8List.fromList(List<int>.generate(2048, (i) => (i * 13) & 0xFF));
      final photoSha = crypto.sha256.convert(photoBytes).toString();
      final mediaChunk = MediaChunk(
        mediaId: 'photo-bolt-001',
        ownerAggregateType: AggregateType.item,
        ownerAggregateId: host.itemId,
        contentType: 'image/jpeg',
        chunkIndex: 0,
        totalChunks: 1,
        totalBytes: photoBytes.length,
        sha256Chunk: photoSha,
        sha256Full: photoSha,
        dataBase64: base64Encode(photoBytes),
        originDeviceId: 'dev-mobile',
        actorId: host.adminId,
      );

      // Execute sync: starts on BLE (pulls 3 events), detects hasMore + matching SSID WifiUpgradeOffer,
      // AUTOMATICALLY upgrades mid-session to Wi-Fi LAN for remaining 7 events + photo media chunk!
      final upgradeRes = await orchestrator.syncWithPeer(
        'dev-host',
        authToken: 'tok-mobile',
        actorId: host.adminId,
        blePullBatchSize: 3,
        pendingMediaChunks: <MediaChunk>[mediaChunk],
      );

      expect(upgradeRes.upgradedFromBleToWifi, isTrue);
      expect(upgradeRes.transportUsed, equals(SyncTransportKind.wifiLan));
      expect(upgradeRes.blePulledEventsCount, equals(3));
      expect(upgradeRes.wifiPulledEventsCount, equals(7));
      expect(upgradeRes.peerResult.pulledEventsCount, equals(10));
      expect(wifiFactoryInvocations, equals(1));
      expect(upgradeRes.hlcAfter.compareTo(upgradeRes.hlcBefore), greaterThanOrEqualTo(0));
      expect(upgradeRes.mediaAcks.single.accepted, isTrue);
      expect(upgradeRes.mediaAcks.single.completed, isTrue);
      expect(host.sync.getCompletedMedia('photo-bolt-001'), equals(photoBytes));

      // Verify strict convergence and ZERO duplicate events across the BLE -> Wi-Fi handoff!
      expect(mobile.engine.currentRevision, equals(host.engine.currentRevision));
      expect(mobile.engine.headHash, equals(host.engine.headHash));
      final hostEvents = await host.storage.eventStore.readAll();
      final mobileEvents = await mobile.storage.eventStore.readAll();
      expect(mobileEvents.length, equals(hostEvents.length));
      final uniqueEventIds = mobileEvents.map((e) => e.eventId).toSet();
      expect(uniqueEventIds.length, equals(mobileEvents.length));
      final uniqueRevisions = mobileEvents.map((e) => e.revision).toSet();
      expect(uniqueRevisions.length, equals(mobileEvents.length));

      // Verify conflict_attention status when a real sync_conflict task is open
      await mobile.engine.recordSyncConflictTask(
        ctx: RequestContext(actorId: host.adminId, deviceId: 'dev-mobile'),
        title: 'Stock conflict on M8 Stainless Bolt',
        description: 'Competing offline reservation exceeded available stock',
        relatedItemId: host.itemId,
        relatedNodeId: host.nodeId,
      );
      final conflictSnap = await orchestrator.refreshStatus();
      expect(conflictSnap.state, equals(SyncConnectionState.conflictAttention));
      expect(conflictSnap.pendingConflictCount, equals(1));
    });
  });
}
