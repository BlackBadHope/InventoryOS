import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_storage/inventory_storage.dart';
import 'package:inventory_sync/inventory_sync.dart';
import 'package:test/test.dart';

final class _LoopbackBleDriver implements BleLinkDriver {
  final CausalSyncEngine server;
  final BleFrameCodec codec;
  int exchangedFramesCount = 0;
  bool wifiUpgradeRequested = false;

  _LoopbackBleDriver({
    required this.server,
    required this.codec,
  });

  @override
  Future<List<Uint8List>> exchangeFrames(List<Uint8List> outboundFrames) async {
    exchangedFramesCount += outboundFrames.length;
    // Simulate out-of-order BLE packet arrival by reversing chunks before reassembly!
    final reordered = outboundFrames.reversed.toList(growable: false);
    final raw = codec.decode(reordered);
    final req = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
    final op = req['op'] as String;
    final body = (req['body'] as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v));

    Map<String, Object?> result;
    if (op == 'handshake') {
      final hs = await server.handleHandshake(SyncV1JsonCodec.decodeHandshakeRequest(body));
      result = SyncV1JsonCodec.encodeHandshakeResponse(hs);
    } else if (op == 'pull') {
      final token = body['authToken'] as String;
      final pullReq = SyncV1JsonCodec.decodePullRequest(
        (body['request'] as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v)),
      );
      final resp = await server.handlePull(pullReq, authToken: token);
      result = SyncV1JsonCodec.encodePullResponse(resp);
    } else if (op == 'push') {
      final token = body['authToken'] as String;
      final pushReq = SyncV1JsonCodec.decodePushRequest(
        (body['request'] as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v)),
      );
      final resp = await server.handlePush(pushReq, authToken: token);
      result = SyncV1JsonCodec.encodePushResponse(resp);
    } else {
      throw DomainError('UNKNOWN_OP', 'Unknown BLE op: $op');
    }

    final responseBytes = Uint8List.fromList(utf8.encode(jsonEncode(<String, Object?>{'result': result})));
    return codec.encode(messageId: 42, payload: responseBytes);
  }

  @override
  Future<WifiUpgradeOffer?> requestWifiUpgrade({
    required String reason,
    required int estimatedBytes,
  }) async {
    wifiUpgradeRequested = true;
    return WifiUpgradeOffer(
      sessionId: 'wifi-up-1',
      host: '192.168.49.1',
      port: 53317,
      wifiDirectSsid: 'DIRECT-IO-01',
      ephemeralPublicKeyBase64: base64Encode(List<int>.filled(32, 7)),
      reason: reason,
    );
  }

  @override
  Future<void> close() async {}
}

Future<({
  SqliteInventoryStorage storage,
  InventoryEngine engine,
  InMemoryDeviceAuthProvider auth,
  CausalSyncEngine sync,
  String adminId,
  String operatorId,
  String viewerId,
  String suspendedId,
  String itemId,
  String nodeAId,
  String nodeBId,
  String nodeCId,
  String shiftId,
})> _createHostCluster({
  required HmacSha256Signer signer,
  required FixedClock clock,
  double initialQty = 1,
}) async {
  final storage = await SqliteInventoryStorage.openInMemory(verifier: signer);
  final ids = SequentialIdGenerator();
  final boot = InventoryEngine(
    eventStore: storage.eventStore,
    signer: signer,
    clock: clock,
    ids: ids,
    securityMode: SecurityMode.bootstrap,
    localDeviceId: 'host-server',
  );
  const bCtx = RequestContext(deviceId: 'host-server');
  await boot.createRole(ctx: bCtx, name: 'Admin', permissions: Permissions.all, explicitId: 'role-admin');
  await boot.createRole(
    ctx: bCtx,
    name: 'Operator',
    permissions: const <String>[
      Permissions.inventoryRead,
      Permissions.inventoryWrite,
      Permissions.tasksRead,
      Permissions.tasksManage,
      Permissions.syncRead,
      Permissions.syncPush,
      Permissions.posRead,
      Permissions.posShift,
      Permissions.posSell,
    ],
    explicitId: 'role-op',
  );
  await boot.createRole(
    ctx: bCtx,
    name: 'Viewer',
    permissions: const <String>[Permissions.inventoryRead, Permissions.syncRead],
    explicitId: 'role-viewer',
  );

  final admin = await boot.createUser(ctx: bCtx, displayName: 'Admin', roleIds: const <String>['role-admin'], explicitId: 'u-admin');
  final op = await boot.createUser(ctx: bCtx, displayName: 'Operator', roleIds: const <String>['role-op'], explicitId: 'u-op');
  final viewer = await boot.createUser(ctx: bCtx, displayName: 'Viewer', roleIds: const <String>['role-viewer'], explicitId: 'u-viewer');
  final susp = await boot.createUser(ctx: bCtx, displayName: 'Suspended', roleIds: const <String>['role-op'], explicitId: 'u-susp');

  final engine = InventoryEngine(
    eventStore: storage.eventStore,
    signer: signer,
    clock: clock,
    ids: ids,
    securityMode: SecurityMode.secured,
    localDeviceId: 'host-server',
  );
  await engine.rebuildFromStore();

  final adminCtx = RequestContext(actorId: admin.id, deviceId: 'host-server');
  await engine.suspendUser(ctx: adminCtx, userId: susp.id);
  final wh = await engine.createNode(ctx: adminCtx, name: 'Warehouse 1', kind: NodeKind.warehouse, explicitId: 'node-a');
  final shelfB = await engine.createNode(ctx: adminCtx, name: 'Shelf B', kind: NodeKind.shelf, parentId: wh.id, explicitId: 'node-b');
  final shelfC = await engine.createNode(ctx: adminCtx, name: 'Shelf C', kind: NodeKind.shelf, parentId: wh.id, explicitId: 'node-c');
  final itemType = await engine.createItemType(
    ctx: adminCtx,
    sku: 'LAST-ITEM-1',
    name: 'Last Rare Laser Level',
    trackingMode: TrackingMode.bulk,
    unit: 'pcs',
    defaultPriceMinor: 420000,
    currency: 'UAH',
    explicitId: 'type-laser',
  );
  final item = await engine.createItem(ctx: adminCtx, typeId: itemType.id, quantity: initialQty, explicitId: 'item-last');
  await engine.placeItem(ctx: adminCtx, itemId: item.id, nodeId: wh.id, quantity: initialQty);
  final shift = await engine.openShift(
    ctx: RequestContext(actorId: op.id, deviceId: 'host-server'),
    warehouseNodeId: wh.id,
    currency: 'UAH',
    openingCashMinor: 10000,
  );

  final auth = InMemoryDeviceAuthProvider()
    ..registerToken(deviceId: 'dev-a', authToken: 'tok-a', actorId: op.id)
    ..registerToken(deviceId: 'dev-b', authToken: 'tok-b', actorId: op.id)
    ..registerToken(deviceId: 'dev-viewer', authToken: 'tok-viewer', actorId: viewer.id)
    ..registerToken(deviceId: 'dev-susp', authToken: 'tok-susp', actorId: susp.id);

  final sync = CausalSyncEngine(
    engine: engine,
    receiptStore: storage.receiptStore,
    authProvider: auth,
    deviceId: 'host-server',
  );

  return (
    storage: storage,
    engine: engine,
    auth: auth,
    sync: sync,
    adminId: admin.id,
    operatorId: op.id,
    viewerId: viewer.id,
    suspendedId: susp.id,
    itemId: item.id,
    nodeAId: wh.id,
    nodeBId: shelfB.id,
    nodeCId: shelfC.id,
    shiftId: shift.id,
  );
}

void main() {
  late HmacSha256Signer signer;
  late FixedClock clock;

  setUp(() {
    signer = HmacSha256Signer(keyId: 'sync-key-v1', secret: 'inventoryos-sync-test-secret-2026');
    clock = FixedClock(DateTime.utc(2026, 12, 2, 15, 0, 0));
  });

  test('Multi-device SQLite peer sync + pull verification + RBAC enforcement + immutable idempotency receipts', () async {
    final host = await _createHostCluster(signer: signer, clock: clock, initialQty: 5);
    final devAStorage = await SqliteInventoryStorage.openInMemory(verifier: signer);
    final devAEngine = InventoryEngine(
      eventStore: devAStorage.eventStore,
      signer: signer,
      clock: clock,
      securityMode: SecurityMode.secured,
      localDeviceId: 'dev-a',
    );
    final devASync = CausalSyncEngine(
      engine: devAEngine,
      receiptStore: devAStorage.receiptStore,
      authProvider: host.auth,
      deviceId: 'dev-a',
    );

    final hub = InMemoryPeerHub()
      ..register('host-server', host.sync)
      ..register('dev-a', devASync);
    final transportA = hub.transportTo(localDeviceId: 'dev-a', targetPeerId: 'host-server');

    // 1. Initial pull syncs entire signed event log into devA SQLite
    final firstSync = await devASync.syncWithTransport(
      transportA,
      authToken: 'tok-a',
      actorId: host.operatorId,
    );
    expect(firstSync.pulledEventsCount, equals(host.engine.currentRevision));
    expect(devAEngine.currentRevision, equals(host.engine.currentRevision));
    expect((await devAStorage.verifyIntegrity()).isValid, isTrue);

    // 2. Network partition blocks sync cleanly
    hub.setPartitioned('dev-a', offline: true);
    await expectLater(
      () => devASync.syncWithTransport(transportA, authToken: 'tok-a', actorId: host.operatorId),
      throwsA(isA<DomainError>().having((e) => e.code, 'code', 'PEER_OFFLINE')),
    );
    hub.setPartitioned('dev-a', offline: false);

    // 3. RBAC enforcement on push: viewer denied, suspended user denied, actorless rejected
    await expectLater(
      () => host.sync.handlePush(
        SyncPushRequest(
          deviceId: 'dev-viewer',
          actorId: host.viewerId,
          clientHlc: host.engine.currentHlc.tick(clock.nowUtc().millisecondsSinceEpoch),
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'v-op-1',
              type: 'reserve_item',
              originDeviceId: 'dev-viewer',
              actorId: host.viewerId,
              baseRevision: host.engine.currentRevision,
              clientHlc: host.engine.currentHlc,
              payload: <String, Object?>{'itemId': host.itemId, 'nodeId': host.nodeAId, 'quantity': 1, 'reason': 'nope'},
            ),
          ],
        ),
        authToken: 'tok-viewer',
      ),
      throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')),
    );

    await expectLater(
      () => host.sync.handlePush(
        SyncPushRequest(
          deviceId: 'dev-susp',
          actorId: host.suspendedId,
          clientHlc: host.engine.currentHlc,
          operations: const <SyncPushOperation>[],
        ),
        authToken: 'tok-susp',
      ),
      throwsA(isA<DomainError>().having((e) => e.code, 'code', 'USER_SUSPENDED')),
    );

    // 4. Immutable receipt guard: apply op -> send conflicting payload with same key -> replay original succeeds!
    final originalOp = SyncPushOperation(
      idempotencyKey: 'idem-reserve-99',
      type: 'reserve_item',
      originDeviceId: 'dev-a',
      actorId: host.operatorId,
      baseRevision: devAEngine.currentRevision,
      clientHlc: devAEngine.currentHlc.tick(clock.nowUtc().millisecondsSinceEpoch),
      payload: <String, Object?>{'itemId': host.itemId, 'nodeId': host.nodeAId, 'quantity': 2, 'reason': 'Order #99'},
    );
    final res1 = await devASync.syncWithTransport(
      transportA,
      authToken: 'tok-a',
      actorId: host.operatorId,
      pendingOperations: <SyncPushOperation>[originalOp],
    );
    expect(res1.pushOutcomes.single.status, equals(SyncOutcomeStatus.applied));

    final conflictingOp = SyncPushOperation(
      idempotencyKey: 'idem-reserve-99',
      type: 'reserve_item',
      originDeviceId: 'dev-a',
      actorId: host.operatorId,
      baseRevision: devAEngine.currentRevision,
      clientHlc: devAEngine.currentHlc.tick(clock.nowUtc().millisecondsSinceEpoch + 10),
      payload: <String, Object?>{'itemId': host.itemId, 'nodeId': host.nodeAId, 'quantity': 4, 'reason': 'TAMPERED'},
    );
    final conflictResp = await host.sync.handlePush(
      SyncPushRequest(
        deviceId: 'dev-a',
        actorId: host.operatorId,
        clientHlc: conflictingOp.clientHlc,
        operations: <SyncPushOperation>[conflictingOp],
      ),
      authToken: 'tok-a',
    );
    expect(conflictResp.outcomes.single.status, equals(SyncOutcomeStatus.conflict));
    expect(conflictResp.outcomes.single.conflict!.originalReceiptPreserved, isTrue);

    // Replaying the original request MUST STILL return `replayed` with the preserved original receipt!
    final replayResp = await host.sync.handlePush(
      SyncPushRequest(
        deviceId: 'dev-a',
        actorId: host.operatorId,
        clientHlc: originalOp.clientHlc,
        operations: <SyncPushOperation>[originalOp],
      ),
      authToken: 'tok-a',
    );
    expect(replayResp.outcomes.single.status, equals(SyncOutcomeStatus.replayed));
    expect(replayResp.outcomes.single.result, equals(res1.pushOutcomes.single.result));

    await host.storage.close();
    await devAStorage.close();
  });

  test('Concurrent offline reserve, move, and POS sale of last item produce deterministic winner + sync_conflict Task', () async {
    final nowMs = clock.nowUtc().millisecondsSinceEpoch;

    // --- Case A: Two offline devices concurrently RESERVE the same last 1 unit ---
    final hostReserve = await _createHostCluster(signer: signer, clock: clock, initialQty: 1);
    final baseRevA = hostReserve.engine.currentRevision;
    final opReserveEarly = SyncPushOperation(
      idempotencyKey: 'res-dev-a',
      type: 'reserve_item',
      originDeviceId: 'dev-a',
      actorId: hostReserve.operatorId,
      baseRevision: baseRevA,
      clientHlc: Hlc(physicalMs: nowMs + 100, logical: 0, nodeId: 'dev-a'),
      payload: <String, Object?>{'itemId': hostReserve.itemId, 'nodeId': hostReserve.nodeAId, 'quantity': 1, 'reason': 'Device A order'},
    );
    final opReserveLate = SyncPushOperation(
      idempotencyKey: 'res-dev-b',
      type: 'reserve_item',
      originDeviceId: 'dev-b',
      actorId: hostReserve.operatorId,
      baseRevision: baseRevA,
      clientHlc: Hlc(physicalMs: nowMs + 200, logical: 0, nodeId: 'dev-b'),
      payload: <String, Object?>{'itemId': hostReserve.itemId, 'nodeId': hostReserve.nodeAId, 'quantity': 1, 'reason': 'Device B order'},
    );

    // Deliberately pass out-of-order [late, early] to prove HLC total ordering picks deterministic winner!
    final reserveRec = await hostReserve.sync.reconcileOfflineOperations(
      <SyncPushOperation>[opReserveLate, opReserveEarly],
      authTokensByDevice: const <String, String>{'dev-a': 'tok-a', 'dev-b': 'tok-b'},
    );
    expect(reserveRec.orderedOperations.first.idempotencyKey, equals('res-dev-a'));
    expect(reserveRec.outcomes[0].status, equals(SyncOutcomeStatus.applied));
    expect(reserveRec.outcomes[1].status, equals(SyncOutcomeStatus.conflict));
    expect(reserveRec.conflictTasks.length, equals(1));
    expect(reserveRec.conflictTasks.single.kind, equals(TaskKind.syncConflict));
    expect(hostReserve.engine.state.activeReservedQuantity(hostReserve.itemId, hostReserve.nodeAId), equals(1));
    expect((await hostReserve.storage.verifyIntegrity()).isValid, isTrue);
    await hostReserve.storage.close();

    // --- Case B: Two offline devices concurrently MOVE the same last 1 unit to different shelves ---
    final hostMove = await _createHostCluster(signer: signer, clock: clock, initialQty: 1);
    final baseRevB = hostMove.engine.currentRevision;
    final opMoveA = SyncPushOperation(
      idempotencyKey: 'move-dev-a',
      type: 'move_item',
      originDeviceId: 'dev-a',
      actorId: hostMove.operatorId,
      baseRevision: baseRevB,
      clientHlc: Hlc(physicalMs: nowMs + 100, logical: 0, nodeId: 'dev-a'),
      payload: <String, Object?>{'itemId': hostMove.itemId, 'fromNodeId': hostMove.nodeAId, 'toNodeId': hostMove.nodeBId, 'quantity': 1},
    );
    final opMoveB = SyncPushOperation(
      idempotencyKey: 'move-dev-b',
      type: 'move_item',
      originDeviceId: 'dev-b',
      actorId: hostMove.operatorId,
      baseRevision: baseRevB,
      clientHlc: Hlc(physicalMs: nowMs + 150, logical: 0, nodeId: 'dev-b'),
      payload: <String, Object?>{'itemId': hostMove.itemId, 'fromNodeId': hostMove.nodeAId, 'toNodeId': hostMove.nodeCId, 'quantity': 1},
    );
    final moveRec = await hostMove.sync.reconcileOfflineOperations(
      <SyncPushOperation>[opMoveB, opMoveA],
      authTokensByDevice: const <String, String>{'dev-a': 'tok-a', 'dev-b': 'tok-b'},
    );
    expect(moveRec.outcomes[0].status, equals(SyncOutcomeStatus.applied));
    expect(moveRec.outcomes[1].status, equals(SyncOutcomeStatus.conflict));
    expect(moveRec.conflictTasks.length, equals(1));
    expect(moveRec.conflictTasks.single.kind, equals(TaskKind.syncConflict));
    final activePlacements = hostMove.engine.state.activePlacementsForItem(hostMove.itemId);
    expect(activePlacements.length, equals(1));
    expect(activePlacements.single.nodeId, equals(hostMove.nodeBId));
    expect((await hostMove.storage.verifyIntegrity()).isValid, isTrue);
    await hostMove.storage.close();

    // --- Case C: Two offline devices concurrently SELL the same last 1 unit via Mobile POS ---
    final hostSale = await _createHostCluster(signer: signer, clock: clock, initialQty: 1);
    final baseRevC = hostSale.engine.currentRevision;
    final opSaleA = SyncPushOperation(
      idempotencyKey: 'sale-dev-a',
      type: 'pos_quick_sale',
      originDeviceId: 'dev-a',
      actorId: hostSale.operatorId,
      baseRevision: baseRevC,
      clientHlc: Hlc(physicalMs: nowMs + 100, logical: 0, nodeId: 'dev-a'),
      payload: <String, Object?>{
        'shiftId': hostSale.shiftId,
        'itemId': hostSale.itemId,
        'nodeId': hostSale.nodeAId,
        'quantity': 1,
        'unitPriceMinor': 420000,
        'paymentMethod': 'cash',
      },
    );
    final opSaleB = SyncPushOperation(
      idempotencyKey: 'sale-dev-b',
      type: 'pos_quick_sale',
      originDeviceId: 'dev-b',
      actorId: hostSale.operatorId,
      baseRevision: baseRevC,
      clientHlc: Hlc(physicalMs: nowMs + 120, logical: 0, nodeId: 'dev-b'),
      payload: <String, Object?>{
        'shiftId': hostSale.shiftId,
        'itemId': hostSale.itemId,
        'nodeId': hostSale.nodeAId,
        'quantity': 1,
        'unitPriceMinor': 420000,
        'paymentMethod': 'card_terminal',
      },
    );
    final saleRec = await hostSale.sync.reconcileOfflineOperations(
      <SyncPushOperation>[opSaleB, opSaleA],
      authTokensByDevice: const <String, String>{'dev-a': 'tok-a', 'dev-b': 'tok-b'},
    );
    expect(saleRec.outcomes[0].status, equals(SyncOutcomeStatus.applied));
    expect(saleRec.outcomes[1].status, equals(SyncOutcomeStatus.conflict));
    expect(saleRec.conflictTasks.length, equals(1));
    expect(saleRec.conflictTasks.single.kind, equals(TaskKind.syncConflict));
    expect(hostSale.engine.state.items[hostSale.itemId]!.quantity, equals(0));
    expect(hostSale.engine.state.items[hostSale.itemId]!.status, equals(ItemStatus.consumed));
    expect((await hostSale.storage.verifyIntegrity()).isValid, isTrue);
    await hostSale.storage.close();
  });

  test('BLE Mesh MTU-chunked framing + CRC16 verification + automatic Wi-Fi upgrade + MediaChunk transfer', () async {
    final host = await _createHostCluster(signer: signer, clock: clock, initialQty: 3);
    final codec = BleFrameCodec(mtu: 64);

    // Verify chunking + CRC tampering detection
    final sample = Uint8List.fromList(utf8.encode('InventoryOS BLE GATT delta test payload ' * 10));
    final frames = codec.encode(messageId: 7, payload: sample);
    expect(frames.length, greaterThan(5));
    expect(frames.every((f) => f.length <= 64), isTrue);
    expect(codec.decode(frames.reversed.toList()), equals(sample));

    // Flip 1 byte in a frame -> CRC16 MUST catch it!
    final corrupted = Uint8List.fromList(frames.first);
    corrupted[corrupted.length - 1] ^= 0xFF;
    expect(
      () => codec.decode(<Uint8List>[corrupted, ...frames.skip(1)]),
      throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BLE_CRC_MISMATCH')),
    );

    // End-to-end BLE handshake & pull + automatic Wi-Fi upgrade for media chunks
    final hub = InMemoryPeerHub()..register('host-server', host.sync);
    final bleDriver = _LoopbackBleDriver(server: host.sync, codec: codec);
    final bleTransport = BleMeshTransport(
      linkDriver: bleDriver,
      frameCodec: codec,
      wifiUpgradeThresholdBytes: 512,
      wifiUpgradeFactory: (offer) async => hub.transportTo(
        localDeviceId: 'dev-a',
        targetPeerId: 'host-server',
      ),
    );

    final hs = await bleTransport.handshake(SyncHandshakeRequest(
      deviceId: 'dev-a',
      authToken: 'tok-a',
      clientHlc: Hlc.initial('dev-a', clock.nowUtc().millisecondsSinceEpoch),
      lastKnownRevision: 0,
    ));
    expect(hs.authenticatedDeviceId, equals('dev-a'));
    expect(bleDriver.exchangedFramesCount, greaterThan(2));
    expect(bleTransport.isUpgradedToWifi, isFalse);

    // Transferring a media chunk triggers automatic Wi-Fi upgrade!
    final rawMedia = Uint8List.fromList(utf8.encode('FAKE-JPEG-PHOTO-BYTES-FOR-ITEM-1'));
    final mediaHash = crypto.sha256.convert(rawMedia).toString();
    final ack = await bleTransport.transferMediaChunk(
      MediaChunk(
        mediaId: 'photo-1',
        ownerAggregateType: AggregateType.item,
        ownerAggregateId: host.itemId,
        contentType: 'image/jpeg',
        chunkIndex: 0,
        totalChunks: 1,
        totalBytes: rawMedia.length,
        sha256Chunk: mediaHash,
        sha256Full: mediaHash,
        dataBase64: base64Encode(rawMedia),
        originDeviceId: 'dev-a',
        actorId: host.operatorId,
      ),
      authToken: 'tok-a',
    );
    expect(bleDriver.wifiUpgradeRequested, isTrue);
    expect(bleTransport.isUpgradedToWifi, isTrue);
    expect(ack.accepted, isTrue);
    expect(ack.completed, isTrue);
    expect(host.sync.getCompletedMedia('photo-1'), equals(rawMedia));

    await bleTransport.close();
    await host.storage.close();
  });

  test('WifiLanTransport (QR ECDH pairing + session MAC) and HttpSyncTransport SyncV1 wire roundtrip', () async {
    final host = await _createHostCluster(signer: signer, clock: clock, initialQty: 2);

    // 1. QR Pairing URI roundtrip + session key derivation
    final qr = QrPairingPayload(
      deviceId: 'host-server',
      host: '192.168.1.50',
      port: 53317,
      ecdhPublicKeyBase64: base64Encode(List<int>.filled(32, 9)),
      pairingNonce: 'nonce-abc-123',
      expiresAtIso: clock.nowUtc().add(const Duration(minutes: 5)).toIso8601String(),
    );
    final decodedQr = QrPairingPayload.decodeQrUri(qr.encodeQrUri());
    expect(decodedQr.deviceId, equals('host-server'));
    expect(decodedQr.port, equals(53317));

    final session = LanPairingSession.deriveFromSharedSecret(
      localDeviceId: 'dev-a',
      peerQr: decodedQr,
      sharedSecretBase64: base64Encode(List<int>.filled(32, 5)),
      nowUtc: clock.nowUtc(),
    );
    expect(session.derivedSessionKeyHex.length, equals(64));

    // Mock HTTP handler wiring straight to host.sync
    Future<http.Response> routeRequest(http.Request req) async {
      final body = (jsonDecode(req.body) as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v));
      final authHeader = req.headers['authorization'] ?? '';
      final token = authHeader.replaceFirst('Bearer ', '');
      if (req.url.path.endsWith('/handshake')) {
        final r = await host.sync.handleHandshake(SyncV1JsonCodec.decodeHandshakeRequest(body));
        return http.Response(CanonicalJson.encode(SyncV1JsonCodec.encodeHandshakeResponse(r)), 200);
      }
      if (req.url.path.endsWith('/pull')) {
        final r = await host.sync.handlePull(SyncV1JsonCodec.decodePullRequest(body), authToken: token);
        return http.Response(CanonicalJson.encode(SyncV1JsonCodec.encodePullResponse(r)), 200);
      }
      return http.Response('{"code":"NOT_FOUND","message":"Unknown path"}', 404);
    }

    var lanMacSeen = false;
    final lanClient = MockClient((req) async {
      lanMacSeen = (req.headers['x-lan-session-mac'] ?? '').length == 64;
      return routeRequest(req);
    });
    final lanTransport = WifiLanTransport(
      peer: const LanPeerAdvertisement(
        serviceName: 'WarehouseHost',
        deviceId: 'host-server',
        host: '192.168.1.50',
        port: 53317,
        tlsFingerprintSha256: 'abc',
      ),
      pairingSession: session,
      httpClient: lanClient,
    );
    expect(WifiLanTransport.mdnsServiceType, equals('_inventoryos._tcp'));
    final lanHs = await lanTransport.handshake(SyncHandshakeRequest(
      deviceId: 'dev-a',
      authToken: 'tok-a',
      clientHlc: Hlc.initial('dev-a', clock.nowUtc().millisecondsSinceEpoch),
      lastKnownRevision: 0,
    ));
    expect(lanMacSeen, isTrue);
    expect(lanHs.serverDeviceId, equals('host-server'));

    // 2. HttpSyncTransport wire roundtrip
    final httpTransport = HttpSyncTransport(
      baseUri: Uri.parse('https://smartis.local:8443'),
      httpClient: MockClient(routeRequest),
    );
    final httpPull = await httpTransport.pull(
      SyncPullRequest(deviceId: 'dev-a', actorId: host.operatorId, sinceRevision: 0, limit: 100),
      authToken: 'tok-a',
    );
    expect(httpPull.events.length, equals(host.engine.currentRevision));

    await lanTransport.close();
    await httpTransport.close();
    await host.storage.close();
  });

  test('Red-team regressions: interpolated conflict tasks, non-manager recordSyncConflictTask, HLC advance, and atomic pos_quick_sale pre-validation', () async {
    final host = await _createHostCluster(signer: signer, clock: clock, initialQty: 1);
    final adminCtx = RequestContext(actorId: host.adminId, deviceId: 'host-server');

    // Create a cashier/warehouse role strictly WITHOUT Permissions.tasksManage
    await host.engine.createRole(
      ctx: adminCtx,
      name: 'CashierNoTasksManage',
      permissions: const <String>[
        Permissions.inventoryRead,
        Permissions.inventoryWrite,
        Permissions.syncRead,
        Permissions.syncPush,
        Permissions.posRead,
        Permissions.posSell,
      ],
      explicitId: 'role-cashier-limited',
    );
    final cashier = await host.engine.createUser(
      ctx: adminCtx,
      displayName: 'Limited Cashier',
      roleIds: const <String>['role-cashier-limited'],
      explicitId: 'u-cashier-limited',
    );
    expect(host.engine.state.effectivePermissionsFor(cashier.id).contains(Permissions.tasksManage), isFalse);

    final auth = InMemoryDeviceAuthProvider()
      ..registerToken(deviceId: 'dev-c1', authToken: 'tok-c1', actorId: cashier.id)
      ..registerToken(deviceId: 'dev-c2', authToken: 'tok-c2', actorId: cashier.id)
      ..registerToken(deviceId: 'dev-client', authToken: 'tok-client', actorId: cashier.id);
    final sync = CausalSyncEngine(
      engine: host.engine,
      receiptStore: host.storage.receiptStore,
      authProvider: auth,
      deviceId: 'host-server',
    );

    // (3a) Atomic pre-validation on pos_quick_sale: closed/missing shift & missing item leave ZERO orphaned sales/payments
    final revBeforeInvalid = host.engine.currentRevision;
    final salesBefore = host.engine.state.posSales.length;
    final paymentsBefore = host.engine.state.posPayments.length;
    final nowMs = clock.nowUtc().millisecondsSinceEpoch;

    final invalidShiftResp = await sync.handlePush(
      SyncPushRequest(
        deviceId: 'dev-c1',
        actorId: cashier.id,
        clientHlc: Hlc(physicalMs: nowMs + 50, logical: 0, nodeId: 'dev-c1'),
        operations: <SyncPushOperation>[
          SyncPushOperation(
            idempotencyKey: 'bad-shift-sale',
            type: 'pos_quick_sale',
            originDeviceId: 'dev-c1',
            actorId: cashier.id,
            baseRevision: revBeforeInvalid,
            clientHlc: Hlc(physicalMs: nowMs + 50, logical: 0, nodeId: 'dev-c1'),
            payload: <String, Object?>{
              'shiftId': 'shift-does-not-exist',
              'itemId': host.itemId,
              'nodeId': host.nodeAId,
              'quantity': 1,
              'unitPriceMinor': 15000,
              'paymentMethod': 'cash',
            },
          ),
          SyncPushOperation(
            idempotencyKey: 'bad-item-sale',
            type: 'pos_quick_sale',
            originDeviceId: 'dev-c1',
            actorId: cashier.id,
            baseRevision: revBeforeInvalid,
            clientHlc: Hlc(physicalMs: nowMs + 60, logical: 0, nodeId: 'dev-c1'),
            payload: <String, Object?>{
              'shiftId': host.shiftId,
              'itemId': 'item-does-not-exist',
              'nodeId': host.nodeAId,
              'quantity': 1,
              'unitPriceMinor': 15000,
              'paymentMethod': 'cash',
            },
          ),
        ],
      ),
      authToken: 'tok-c1',
    );
    expect(invalidShiftResp.outcomes[0].status, equals(SyncOutcomeStatus.rejected));
    expect(invalidShiftResp.outcomes[0].errorCode, equals('SHIFT_NOT_FOUND'));
    expect(invalidShiftResp.outcomes[1].status, equals(SyncOutcomeStatus.rejected));
    expect(invalidShiftResp.outcomes[1].errorCode, equals('ITEM_NOT_FOUND'));
    expect(host.engine.state.posSales.length, equals(salesBefore));
    expect(host.engine.state.posPayments.length, equals(paymentsBefore));
    expect(host.engine.currentRevision, equals(revBeforeInvalid));

    // (1) & (2a) Non-manager cashier concurrent move_item -> interpolated title/description + populated sync_conflict task attributed to cashier
    final baseRevMove = host.engine.currentRevision;
    final moveRec = await sync.reconcileOfflineOperations(
      <SyncPushOperation>[
        SyncPushOperation(
          idempotencyKey: 'c-move-2',
          type: 'move_item',
          originDeviceId: 'dev-c2',
          actorId: cashier.id,
          baseRevision: baseRevMove,
          clientHlc: Hlc(physicalMs: nowMs + 200, logical: 0, nodeId: 'dev-c2'),
          payload: <String, Object?>{'itemId': host.itemId, 'fromNodeId': host.nodeAId, 'toNodeId': host.nodeCId, 'quantity': 1},
        ),
        SyncPushOperation(
          idempotencyKey: 'c-move-1',
          type: 'move_item',
          originDeviceId: 'dev-c1',
          actorId: cashier.id,
          baseRevision: baseRevMove,
          clientHlc: Hlc(physicalMs: nowMs + 100, logical: 0, nodeId: 'dev-c1'),
          payload: <String, Object?>{'itemId': host.itemId, 'fromNodeId': host.nodeAId, 'toNodeId': host.nodeBId, 'quantity': 1},
        ),
      ],
      authTokensByDevice: const <String, String>{'dev-c1': 'tok-c1', 'dev-c2': 'tok-c2'},
    );
    expect(moveRec.outcomes[0].status, equals(SyncOutcomeStatus.applied));
    expect(moveRec.outcomes[1].status, equals(SyncOutcomeStatus.conflict));
    expect(moveRec.outcomes[1].conflict?.conflictTaskId, isNotNull);
    expect(moveRec.conflictTasks.length, equals(1));
    final moveConflictTask = moveRec.conflictTasks.single;
    expect(moveConflictTask.title, contains('move_item'));
    expect(moveConflictTask.description, contains('SOURCE_PLACEMENT_NOT_FOUND'));
    final allEventsAfterMove = await host.storage.eventStore.readAll();
    final moveTaskEvent = allEventsAfterMove.lastWhere((e) => e.aggregateId == moveConflictTask.id);
    expect(moveTaskEvent.actorId, equals(cashier.id));

    // (2b) & (3b) Non-manager cashier concurrent pos_quick_sale + HLC advance from op.clientHlc
    final baseRevSale = host.engine.currentRevision;
    final futureSaleMs = nowMs + 5000;
    final saleRec = await sync.reconcileOfflineOperations(
      <SyncPushOperation>[
        SyncPushOperation(
          idempotencyKey: 'c-sale-2',
          type: 'pos_quick_sale',
          originDeviceId: 'dev-c2',
          actorId: cashier.id,
          baseRevision: baseRevSale,
          clientHlc: Hlc(physicalMs: futureSaleMs + 100, logical: 0, nodeId: 'dev-c2'),
          payload: <String, Object?>{
            'shiftId': host.shiftId,
            'itemId': host.itemId,
            'nodeId': host.nodeBId,
            'quantity': 1,
            'unitPriceMinor': 25000,
            'paymentMethod': 'card_terminal',
          },
        ),
        SyncPushOperation(
          idempotencyKey: 'c-sale-1',
          type: 'pos_quick_sale',
          originDeviceId: 'dev-c1',
          actorId: cashier.id,
          baseRevision: baseRevSale,
          clientHlc: Hlc(physicalMs: futureSaleMs, logical: 0, nodeId: 'dev-c1'),
          payload: <String, Object?>{
            'shiftId': host.shiftId,
            'itemId': host.itemId,
            'nodeId': host.nodeBId,
            'quantity': 1,
            'unitPriceMinor': 25000,
            'paymentMethod': 'cash',
          },
        ),
      ],
      authTokensByDevice: const <String, String>{'dev-c1': 'tok-c1', 'dev-c2': 'tok-c2'},
    );
    expect(saleRec.outcomes[0].status, equals(SyncOutcomeStatus.applied));
    expect(saleRec.outcomes[1].status, equals(SyncOutcomeStatus.conflict));
    expect(saleRec.outcomes[1].conflict?.conflictTaskId, isNotNull);
    expect(saleRec.conflictTasks.length, equals(1));
    expect(host.engine.currentHlc.physicalMs, greaterThanOrEqualTo(futureSaleMs + 100));
    final allEventsAfterSale = await host.storage.eventStore.readAll();
    final saleTaskEvent = allEventsAfterSale.lastWhere((e) => e.aggregateId == saleRec.conflictTasks.single.id);
    expect(saleTaskEvent.actorId, equals(cashier.id));

    // (3c) syncWithTransport advances client engine HLC from hs.serverHlc
    final clientStorage = await SqliteInventoryStorage.openInMemory(verifier: signer);
    final clientEngine = InventoryEngine(
      eventStore: clientStorage.eventStore,
      signer: signer,
      clock: clock,
      securityMode: SecurityMode.secured,
      localDeviceId: 'dev-client',
    );
    final clientSync = CausalSyncEngine(
      engine: clientEngine,
      receiptStore: clientStorage.receiptStore,
      authProvider: auth,
      deviceId: 'dev-client',
    );
    final hub = InMemoryPeerHub()
      ..register('host-server', sync)
      ..register('dev-client', clientSync);
    final hlcBeforeSync = clientEngine.currentHlc;
    await clientSync.syncWithTransport(
      hub.transportTo(localDeviceId: 'dev-client', targetPeerId: 'host-server'),
      authToken: 'tok-client',
      actorId: cashier.id,
    );
    expect(clientEngine.currentHlc.compareTo(hlcBeforeSync), greaterThan(0));
    expect(clientEngine.currentHlc.physicalMs, greaterThanOrEqualTo(host.engine.currentHlc.physicalMs));

    await clientStorage.close();
    await host.storage.close();
  });
}
