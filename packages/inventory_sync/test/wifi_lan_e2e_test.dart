import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:inventory_core/inventory_core.dart' hide DeviceIdentity;
import 'package:inventory_storage/inventory_storage.dart';
import 'package:inventory_sync/inventory_sync.dart';
import 'package:test/test.dart';

final class _PeerNode {
  final String deviceId;
  final SqliteInventoryStorage storage;
  final InventoryEngine engine;
  final PairedPeerRegistry peerRegistry;
  final InMemoryDeviceAuthProvider fallbackAuth;
  final DeviceIdentity identity;
  final PairingManager pairingManager;
  final CausalSyncEngine syncEngine;
  final LanSyncServer server;
  final E2eeSpaceKeyRing e2eeKeyRing;

  _PeerNode({
    required this.deviceId,
    required this.storage,
    required this.engine,
    required this.peerRegistry,
    required this.fallbackAuth,
    required this.identity,
    required this.pairingManager,
    required this.syncEngine,
    required this.server,
    required this.e2eeKeyRing,
  });

  Future<void> dispose() async {
    await server.close();
    await storage.close();
  }
}

Future<({
  _PeerNode peerA,
  _PeerNode peerB,
  String adminId,
  String operatorId,
  String limitedCashierId,
  String viewerId,
  String suspendedId,
  String itemId,
  String nodeAId,
  String nodeBId,
  String privateSpaceId,
  String shiftId,
})> _createTwoLivePeers({
  required HmacSha256Signer signer,
  required FixedClock clock,
  double initialQty = 1,
}) async {
  // Peer A: authoritative initial DB + live LanSyncServer on 127.0.0.1:0
  final storageA = await SqliteInventoryStorage.openInMemory(verifier: signer);
  final idsA = SequentialIdGenerator();
  final bootA = InventoryEngine(
    eventStore: storageA.eventStore,
    signer: signer,
    clock: clock,
    ids: idsA,
    securityMode: SecurityMode.bootstrap,
    localDeviceId: 'peer-a',
  );
  const bCtx = RequestContext(deviceId: 'peer-a');
  await bootA.createRole(ctx: bCtx, name: 'Admin', permissions: Permissions.all, explicitId: 'role-admin');
  await bootA.createRole(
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
  await bootA.createRole(
    ctx: bCtx,
    name: 'CashierLimited',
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
  await bootA.createRole(
    ctx: bCtx,
    name: 'Viewer',
    permissions: const <String>[Permissions.inventoryRead, Permissions.syncRead],
    explicitId: 'role-viewer',
  );

  final admin = await bootA.createUser(ctx: bCtx, displayName: 'Admin', roleIds: const <String>['role-admin'], explicitId: 'u-admin');
  final op = await bootA.createUser(ctx: bCtx, displayName: 'Operator', roleIds: const <String>['role-op'], explicitId: 'u-op');
  final limited = await bootA.createUser(
    ctx: bCtx,
    displayName: 'Limited Cashier',
    roleIds: const <String>['role-cashier-limited'],
    explicitId: 'u-cashier-limited',
  );
  final viewer = await bootA.createUser(ctx: bCtx, displayName: 'Viewer', roleIds: const <String>['role-viewer'], explicitId: 'u-viewer');
  final suspended = await bootA.createUser(ctx: bCtx, displayName: 'Suspended', roleIds: const <String>['role-op'], explicitId: 'u-susp');

  final engineA = InventoryEngine(
    eventStore: storageA.eventStore,
    signer: signer,
    clock: clock,
    ids: idsA,
    securityMode: SecurityMode.secured,
    localDeviceId: 'peer-a',
  );
  await engineA.rebuildFromStore();

  final adminCtx = RequestContext(actorId: admin.id, deviceId: 'peer-a');
  await engineA.suspendUser(ctx: adminCtx, userId: suspended.id);
  final nodeA = await engineA.createNode(ctx: adminCtx, name: 'Main Warehouse', kind: NodeKind.warehouse, explicitId: 'node-a');
  final nodeB = await engineA.createNode(ctx: adminCtx, name: 'Shelf B', kind: NodeKind.shelf, parentId: nodeA.id, explicitId: 'node-b');
  final privateSpace = await engineA.createNode(ctx: adminCtx, name: 'Private Vault', kind: NodeKind.room, explicitId: 'space-vault-1');
  final itemType = await engineA.createItemType(
    ctx: adminCtx,
    sku: 'LASER-PRO-1',
    name: 'Precision Laser Level',
    trackingMode: TrackingMode.bulk,
    unit: 'pcs',
    defaultPriceMinor: 350000,
    currency: 'UAH',
    explicitId: 'type-laser',
  );
  final item = await engineA.createItem(ctx: adminCtx, typeId: itemType.id, quantity: initialQty, explicitId: 'item-laser-1');
  await engineA.placeItem(ctx: adminCtx, itemId: item.id, nodeId: nodeA.id, quantity: initialQty);
  final shift = await engineA.openShift(
    ctx: adminCtx,
    warehouseNodeId: nodeA.id,
    currency: 'UAH',
    openingCashMinor: 10000,
  );

  final fallbackAuthA = InMemoryDeviceAuthProvider();
  final registryA = PairedPeerRegistry(fallbackAuthProvider: fallbackAuthA);
  final identityA = await DeviceIdentity.generate(deviceId: 'peer-a', displayName: 'Warehouse Host A');
  final pairingA = PairingManager(localIdentity: identityA, peerRegistry: registryA, clock: clock);
  final syncA = CausalSyncEngine(
    engine: engineA,
    receiptStore: storageA.receiptStore,
    authProvider: registryA,
    deviceId: 'peer-a',
  );
  final e2eeA = E2eeSpaceKeyRing();
  final serverA = LanSyncServer(
    syncEngine: syncA,
    peerRegistry: registryA,
    pairingManager: pairingA,
    e2eeKeyRing: e2eeA,
    advertiseHost: '127.0.0.1',
  );
  await serverA.start(bindAddress: InternetAddress.loopbackIPv4, bindPort: 0);

  // Peer B: independent second SQLite DB + second live LanSyncServer on 127.0.0.1:0
  final storageB = await SqliteInventoryStorage.openInMemory(verifier: signer);
  final engineB = InventoryEngine(
    eventStore: storageB.eventStore,
    signer: signer,
    clock: clock,
    ids: SequentialIdGenerator(),
    securityMode: SecurityMode.secured,
    localDeviceId: 'peer-b',
  );
  final fallbackAuthB = InMemoryDeviceAuthProvider();
  final registryB = PairedPeerRegistry(fallbackAuthProvider: fallbackAuthB);
  final identityB = await DeviceIdentity.generate(deviceId: 'peer-b', displayName: 'POS Tablet B');
  final pairingB = PairingManager(localIdentity: identityB, peerRegistry: registryB, clock: clock);
  final syncB = CausalSyncEngine(
    engine: engineB,
    receiptStore: storageB.receiptStore,
    authProvider: registryB,
    deviceId: 'peer-b',
  );
  final e2eeB = E2eeSpaceKeyRing();
  final serverB = LanSyncServer(
    syncEngine: syncB,
    peerRegistry: registryB,
    pairingManager: pairingB,
    e2eeKeyRing: e2eeB,
    advertiseHost: '127.0.0.1',
  );
  await serverB.start(bindAddress: InternetAddress.loopbackIPv4, bindPort: 0);

  return (
    peerA: _PeerNode(
      deviceId: 'peer-a',
      storage: storageA,
      engine: engineA,
      peerRegistry: registryA,
      fallbackAuth: fallbackAuthA,
      identity: identityA,
      pairingManager: pairingA,
      syncEngine: syncA,
      server: serverA,
      e2eeKeyRing: e2eeA,
    ),
    peerB: _PeerNode(
      deviceId: 'peer-b',
      storage: storageB,
      engine: engineB,
      peerRegistry: registryB,
      fallbackAuth: fallbackAuthB,
      identity: identityB,
      pairingManager: pairingB,
      syncEngine: syncB,
      server: serverB,
      e2eeKeyRing: e2eeB,
    ),
    adminId: admin.id,
    operatorId: op.id,
    limitedCashierId: limited.id,
    viewerId: viewer.id,
    suspendedId: suspended.id,
    itemId: item.id,
    nodeAId: nodeA.id,
    nodeBId: nodeB.id,
    privateSpaceId: privateSpace.id,
    shiftId: shift.id,
  );
}

Future<({int statusCode, Map<String, Object?> body})> _rawHttpRequest({
  required String method,
  required Uri uri,
  Map<String, String> headers = const <String, String>{},
  Object? jsonBody,
}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, uri);
    for (final e in headers.entries) {
      req.headers.set(e.key, e.value);
    }
    if (jsonBody != null) {
      req.headers.contentType = ContentType.json;
      final bytes = utf8.encode(jsonBody is String ? jsonBody : CanonicalJson.encode(jsonBody));
      req.headers.contentLength = bytes.length;
      req.add(bytes);
    }
    final res = await req.close();
    final str = await utf8.decoder.bind(res).join();
    Map<String, Object?> map;
    try {
      final decoded = jsonDecode(str);
      map = decoded is Map<Object?, Object?>
          ? decoded.map((k, v) => MapEntry(k.toString(), v))
          : <String, Object?>{'raw': str};
    } catch (_) {
      map = <String, Object?>{'raw': str};
    }
    return (statusCode: res.statusCode, body: map);
  } finally {
    client.close(force: true);
  }
}

void main() {
  late HmacSha256Signer signer;
  late FixedClock clock;

  setUp(() {
    signer = HmacSha256Signer(keyId: 'lan-phase2-key', secret: 'inventoryos-phase2-lan-e2ee-secret-key-2026');
    clock = FixedClock(DateTime.utc(2026, 12, 2, 20, 0, 0));
  });

  test('(a) Real QR Pairing + X25519 ECDH/HKDF + expired/replayed/tampered QR rejection', () async {
    final cluster = await _createTwoLivePeers(signer: signer, clock: clock, initialQty: 3);
    try {
      // 1. Create a signed short-lived QR offer on Peer A
      final offer = await cluster.peerA.server.createPairingOffer(
        boundActorId: cluster.operatorId,
        ttl: const Duration(minutes: 2),
      );
      final qrUri = offer.encodeUri();
      expect(qrUri, startsWith('inventoryos://pair?'));

      // Decode & verify Ed25519 signature
      final decodedOffer = QrPairingOffer.decodeUri(qrUri);
      expect(decodedOffer.deviceId, equals('peer-a'));
      expect(decodedOffer.port, equals(cluster.peerA.server.port));
      expect(await decodedOffer.verifySignature(), isTrue);

      // Tampering with port/host invalidates Ed25519 signature!
      final tamperedUri = qrUri.replaceFirst('p=${offer.port}', 'p=65000');
      final tamperedOffer = QrPairingOffer.decodeUri(tamperedUri);
      expect(await tamperedOffer.verifySignature(), isFalse);
      await expectLater(
        () => WifiLanTransport.pairWithOffer(
          offer: tamperedOffer,
          localIdentity: cluster.peerB.identity,
          clock: clock,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'INVALID_PAIRING_SIGNATURE')),
      );

      // 2. Complete real X25519 ECDH + HKDF pairing over loopback HTTP
      final pairResult = await WifiLanTransport.pairWithOffer(
        offer: decodedOffer,
        localIdentity: cluster.peerB.identity,
        clock: clock,
      );
      expect(pairResult.boundActorId, equals(cluster.operatorId));
      expect(pairResult.authToken, isNotEmpty);
      expect(pairResult.pairingSession.derivedSessionKeyHex.length, equals(64));
      expect(pairResult.masterE2eeKeyBytes.length, equals(32));
      expect(cluster.peerA.peerRegistry.getPeer('peer-b')?.actorId, equals(cluster.operatorId));

      // 3. Replaying the exact same QR nonce MUST fail with PAIRING_NONCE_REPLAYED (HTTP 409)
      final rogueIdentity = await DeviceIdentity.generate(deviceId: 'peer-rogue');
      await expectLater(
        () => WifiLanTransport.pairWithOffer(
          offer: decodedOffer,
          localIdentity: rogueIdentity,
          clock: clock,
        ),
        throwsA(
          isA<DomainError>()
              .having((e) => e.code, 'code', 'PAIRING_NONCE_REPLAYED')
              .having((e) => e.message, 'message', contains('409')),
        ),
      );

      // 4. Expired QR offer MUST be rejected on BOTH client and server (HTTP 401 PAIRING_QR_EXPIRED)
      final shortOffer = await cluster.peerA.server.createPairingOffer(
        boundActorId: cluster.operatorId,
        ttl: const Duration(seconds: 30),
      );
      clock.advance(const Duration(seconds: 45));

      // Client-side guard rejects expired offer
      await expectLater(
        () => WifiLanTransport.pairWithOffer(
          offer: shortOffer,
          localIdentity: rogueIdentity,
          clock: clock,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'PAIRING_QR_EXPIRED')),
      );

      // Even if a malicious client bypasses client-side clock check and POSTs directly to server:
      final rogueEphemeral = await EcdhKeyAgreement.generateEphemeralKeyPair();
      final rogueEphemeralPub = await EcdhKeyAgreement.extractPublicKeyBase64(rogueEphemeral);
      final rogueSig = await rogueIdentity.signBase64(
        utf8.encode(
          QrPairingCompletionRequest.canonicalSigningString(
            nonce: shortOffer.nonce,
            hostDeviceId: shortOffer.deviceId,
            hostEphemeralPubKey: shortOffer.ephemeralPubKey,
            clientDeviceId: rogueIdentity.deviceId,
            clientEphemeralPubKey: rogueEphemeralPub,
            clientIdentityPubKey: rogueIdentity.publicKeyBase64,
          ),
        ),
      );
      final rawExpiredRes = await _rawHttpRequest(
        method: 'POST',
        uri: cluster.peerA.server.baseUri.replace(path: '/v1/pair/complete'),
        jsonBody: QrPairingCompletionRequest(
          nonce: shortOffer.nonce,
          clientDeviceId: rogueIdentity.deviceId,
          clientDisplayName: 'Rogue',
          clientEphemeralPubKey: rogueEphemeralPub,
          clientIdentityPubKey: rogueIdentity.publicKeyBase64,
          signature: rogueSig,
        ).toJson(),
      );
      expect(rawExpiredRes.statusCode, equals(HttpStatus.unauthorized));
      expect(rawExpiredRes.body['code'], equals('PAIRING_QR_EXPIRED'));
    } finally {
      await cluster.peerA.dispose();
      await cluster.peerB.dispose();
    }
  });

  test('(b) Live HTTP + WebSocket bidirectional sync + AES-256-GCM E2EE private space & tamper rejection', () async {
    final cluster = await _createTwoLivePeers(signer: signer, clock: clock, initialQty: 5);
    try {
      // Pair Peer B -> Peer A over real loopback HTTP
      final offer = await cluster.peerA.server.createPairingOffer(boundActorId: cluster.operatorId);
      final paired = await WifiLanTransport.pairWithOffer(
        offer: offer,
        localIdentity: cluster.peerB.identity,
        clock: clock,
      );

      // Derive shared per-space AES-256-GCM key on both peers from ECDH master key
      final spaceKeyA = await cluster.peerA.e2eeKeyRing.deriveAndStoreSpaceKey(
        spaceId: cluster.privateSpaceId,
        masterKeyBytes: paired.masterE2eeKeyBytes,
      );
      final spaceKeyB = await cluster.peerB.e2eeKeyRing.deriveAndStoreSpaceKey(
        spaceId: cluster.privateSpaceId,
        masterKeyBytes: paired.masterE2eeKeyBytes,
      );
      expect(spaceKeyA, equals(spaceKeyB));

      // Encrypt private space payload with random 96-bit nonce + AAD(spaceId, eventId)
      const privateEventId = 'evt-private-vault-001';
      final secretDetails = <String, Object?>{
        'vaultCode': 'ALPHA-9921',
        'serial': 'SN-PRIVATE-888',
        'notes': 'Confidential high-value safe contents',
      };
      final encrypted1 = await cluster.peerA.e2eeKeyRing.encryptForSpace(
        spaceId: cluster.privateSpaceId,
        eventId: privateEventId,
        plaintextJson: secretDetails,
      );
      final encrypted2 = await cluster.peerA.e2eeKeyRing.encryptForSpace(
        spaceId: cluster.privateSpaceId,
        eventId: privateEventId,
        plaintextJson: secretDetails,
      );
      // Random 96-bit nonces MUST differ across encryptions
      expect(encrypted1.nonceBase64, isNot(equals(encrypted2.nonceBase64)));
      expect(base64Decode(encrypted1.nonceBase64).length, equals(12));
      expect(base64Decode(encrypted1.macBase64).length, equals(16));

      // Verify tampered ciphertext is STRICTLY rejected
      final ctBytes = base64Decode(encrypted1.ciphertextBase64);
      ctBytes[0] ^= 0x01;
      final tamperedCt = EncryptedSpacePayload(
        spaceId: encrypted1.spaceId,
        eventId: encrypted1.eventId,
        nonceBase64: encrypted1.nonceBase64,
        ciphertextBase64: base64Encode(ctBytes),
        macBase64: encrypted1.macBase64,
      );
      await expectLater(
        () => cluster.peerB.e2eeKeyRing.decryptForSpace(
          encrypted: tamperedCt,
          expectedSpaceId: cluster.privateSpaceId,
          expectedEventId: privateEventId,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'E2EE_DECRYPTION_FAILED')),
      );

      // Verify AAD mismatch (wrong spaceId or wrong eventId) is STRICTLY rejected
      await expectLater(
        () => E2eeSpaceCipher.decryptJson(
          encrypted: encrypted1,
          expectedSpaceId: 'wrong-space',
          expectedEventId: privateEventId,
          keyBytes: spaceKeyB,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'E2EE_AAD_MISMATCH')),
      );
      await expectLater(
        () => E2eeSpaceCipher.decryptJson(
          encrypted: encrypted1,
          expectedSpaceId: cluster.privateSpaceId,
          expectedEventId: 'wrong-event-id',
          keyBytes: spaceKeyB,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'E2EE_AAD_MISMATCH')),
      );

      // Store encrypted private note inside a real synced inventory item on Peer A
      final opCtxA = RequestContext(actorId: cluster.operatorId, deviceId: 'peer-a');
      final privateType = await cluster.peerA.engine.createItemType(
        ctx: opCtxA,
        sku: 'VAULT-ENCRYPTED-1',
        name: 'Encrypted Vault Entry',
        trackingMode: TrackingMode.instance,
        unit: 'pcs',
        explicitId: 'type-vault-secret',
      );
      await cluster.peerA.engine.createItem(
        ctx: opCtxA,
        typeId: privateType.id,
        metadata: <String, Object?>{'e2ee': encrypted1.toJson()},
        explicitId: 'item-vault-secret-1',
      );

      final transportBtoA = WifiLanTransport(
        peer: paired.peer,
        pairingSession: paired.pairingSession,
      );

      // 1. Initial sync: Peer B pulls full authoritative SQLite log from Peer A over real HTTP GET /v1/sync/pull
      final initialSync = await cluster.peerB.syncEngine.syncWithTransport(
        transportBtoA,
        authToken: paired.authToken,
        actorId: paired.boundActorId,
      );
      expect(initialSync.pulledEventsCount, greaterThan(0));
      expect(cluster.peerB.engine.currentRevision, equals(cluster.peerA.engine.currentRevision));
      expect(cluster.peerB.engine.headHash, equals(cluster.peerA.engine.headHash));

      // Verify Peer B received the encrypted metadata and can decrypt it cleanly
      final syncedSecretItem = cluster.peerB.engine.state.items['item-vault-secret-1']!;
      final rawEncryptedMap = (syncedSecretItem.metadata['e2ee'] as Map<Object?, Object?>)
          .map((k, v) => MapEntry(k.toString(), v));
      // Plaintext secret MUST NOT appear raw in synced item fields
      expect(jsonEncode(syncedSecretItem.metadata), isNot(contains('ALPHA-9921')));
      final decryptedOnB = await cluster.peerB.e2eeKeyRing.decryptForSpace(
        encrypted: EncryptedSpacePayload.fromJson(rawEncryptedMap),
        expectedSpaceId: cluster.privateSpaceId,
        expectedEventId: privateEventId,
      );
      expect(decryptedOnB['vaultCode'], equals('ALPHA-9921'));
      expect(decryptedOnB['serial'], equals('SN-PRIVATE-888'));

      // 2. Connect real WebSocket stream (`GET /v1/sync/stream`) and verify live push notification triggers sync!
      final wsStream = await transportBtoA.connectEventStream(
        deviceId: 'peer-b',
        authToken: paired.authToken,
      );
      final helloFuture = wsStream.notifications.firstWhere((n) => n.type == 'hello');
      final commitFuture = wsStream.notifications.firstWhere((n) => n.type == 'events_committed');

      final hello = await helloFuture.timeout(const Duration(seconds: 5));
      expect(hello.serverDeviceId, equals('peer-a'));

      // Peer B pushes a stock move over real HTTP POST /v1/sync/push -> Peer A commits & broadcasts WS notification!
      final pushRes = await cluster.peerB.syncEngine.syncWithTransport(
        transportBtoA,
        authToken: paired.authToken,
        actorId: paired.boundActorId,
        pendingOperations: <SyncPushOperation>[
          SyncPushOperation(
            idempotencyKey: 'lan-move-001',
            type: 'move_item',
            originDeviceId: 'peer-b',
            actorId: paired.boundActorId,
            baseRevision: cluster.peerB.engine.currentRevision,
            targetEntityId: cluster.itemId,
            clientHlc: Hlc(
              physicalMs: clock.nowUtc().millisecondsSinceEpoch + 100,
              logical: 0,
              nodeId: 'peer-b',
            ),
            payload: <String, Object?>{
              'itemId': cluster.itemId,
              'fromNodeId': cluster.nodeAId,
              'toNodeId': cluster.nodeBId,
              'quantity': 2,
            },
          ),
        ],
      );
      expect(pushRes.pushOutcomes.single.status, equals(SyncOutcomeStatus.applied));

      final commitEvent = await commitFuture.timeout(const Duration(seconds: 5));
      expect(commitEvent.serverRevision, equals(cluster.peerA.engine.currentRevision));
      expect(commitEvent.originDeviceId, equals('peer-b'));

      // Verify Peer A also triggers WS notification on local commit, causing Peer B to sync immediately
      final localCommitFuture = wsStream.notifications.firstWhere(
        (n) => n.type == 'events_committed' && n.serverRevision > commitEvent.serverRevision,
      );
      await cluster.peerA.engine.receiveItem(
        ctx: opCtxA,
        itemId: cluster.itemId,
        nodeId: cluster.nodeBId,
        quantity: 3,
      );
      cluster.peerA.server.notifyEventsCommitted(originDeviceId: 'peer-a');

      final localNotice = await localCommitFuture.timeout(const Duration(seconds: 5));
      expect(localNotice.serverRevision, equals(cluster.peerA.engine.currentRevision));

      // Peer B syncs immediately upon receiving WS notification
      await cluster.peerB.syncEngine.syncWithTransport(
        transportBtoA,
        authToken: paired.authToken,
        actorId: paired.boundActorId,
      );
      expect(cluster.peerB.engine.currentRevision, equals(cluster.peerA.engine.currentRevision));
      expect(cluster.peerB.engine.headHash, equals(cluster.peerA.engine.headHash));

      // Also verify HttpSyncTransport (real dart:io HttpClient) against Peer A's live LanSyncServer
      final httpTransport = HttpSyncTransport(
        baseUri: cluster.peerA.server.baseUri,
      );
      cluster.peerA.fallbackAuth.registerToken(
        deviceId: 'http-relay-client',
        authToken: 'relay-tok-1',
        actorId: cluster.operatorId,
      );
      final httpPull = await httpTransport.pull(
        SyncPullRequest(
          deviceId: 'http-relay-client',
          actorId: cluster.operatorId,
          sinceRevision: 0,
          limit: 500,
        ),
        authToken: 'relay-tok-1',
      );
      expect(httpPull.serverRevision, equals(cluster.peerA.engine.currentRevision));
      expect(httpPull.events.length, equals(cluster.peerA.engine.currentRevision));

      await httpTransport.close();
      await wsStream.close();
      await transportBtoA.close();
    } finally {
      await cluster.peerA.dispose();
      await cluster.peerB.dispose();
    }
  });

  test('(c) Chunked media transfer (POST /v1/sync/media + GET /v1/sync/media/:id) + SHA-256 tamper rejection', () async {
    final cluster = await _createTwoLivePeers(signer: signer, clock: clock, initialQty: 2);
    try {
      final offer = await cluster.peerA.server.createPairingOffer(boundActorId: cluster.operatorId);
      final paired = await WifiLanTransport.pairWithOffer(
        offer: offer,
        localIdentity: cluster.peerB.identity,
        clock: clock,
      );
      final transport = WifiLanTransport(peer: paired.peer, pairingSession: paired.pairingSession);

      // Build a 150 KB binary receipt photo split across 3 chunks (64 KB each)
      final photoBytes = Uint8List.fromList(List<int>.generate(150 * 1024, (i) => (i * 31 + 7) % 256));
      final expectedSha = crypto.sha256.convert(photoBytes).toString();

      final acks = await transport.uploadMediaBytes(
        mediaId: 'receipt-photo-42',
        ownerAggregateType: AggregateType.item,
        ownerAggregateId: cluster.itemId,
        contentType: 'image/jpeg',
        bytes: photoBytes,
        originDeviceId: 'peer-b',
        actorId: paired.boundActorId,
        authToken: paired.authToken,
        chunkSizeBytes: 64 * 1024,
      );
      expect(acks.length, equals(3));
      expect(acks[0].accepted, isTrue);
      expect(acks[0].completed, isFalse);
      expect(acks[1].completed, isFalse);
      expect(acks[2].accepted, isTrue);
      expect(acks[2].completed, isTrue);

      // Download back over real GET /v1/sync/media/:mediaId and verify SHA-256 & byte identity
      final downloaded = await transport.downloadMedia(
        'receipt-photo-42',
        deviceId: 'peer-b',
        authToken: paired.authToken,
        expectedSha256: expectedSha,
      );
      expect(downloaded, equals(photoBytes));

      // Tampered media chunk SHA-256 MUST be rejected with HTTP 422 MEDIA_CHUNK_HASH_MISMATCH
      final tamperedBytes = Uint8List.fromList(utf8.encode('corrupted-photo-bytes'));
      await expectLater(
        () => transport.transferMediaChunk(
          MediaChunk(
            mediaId: 'tampered-photo-99',
            ownerAggregateType: AggregateType.item,
            ownerAggregateId: cluster.itemId,
            contentType: 'image/jpeg',
            chunkIndex: 0,
            totalChunks: 1,
            totalBytes: tamperedBytes.length,
            sha256Chunk: '0' * 64,
            sha256Full: '0' * 64,
            dataBase64: base64Encode(tamperedBytes),
            originDeviceId: 'peer-b',
            actorId: paired.boundActorId,
          ),
          authToken: paired.authToken,
        ),
        throwsA(
          isA<DomainError>()
              .having((e) => e.code, 'code', 'MEDIA_CHUNK_HASH_MISMATCH')
              .having((e) => e.message, 'message', contains('422')),
        ),
      );

      await transport.close();
    } finally {
      await cluster.peerA.dispose();
      await cluster.peerB.dispose();
    }
  });

  test('(d) Concurrent offline reserve & POS sale conflict over real HTTP -> deterministic winner + sync_conflict task + zero admin escalation', () async {
    final cluster = await _createTwoLivePeers(signer: signer, clock: clock, initialQty: 1);
    try {
      // Pair TWO limited cashier devices (strictly WITHOUT Permissions.tasksManage!)
      final offer1 = await cluster.peerA.server.createPairingOffer(boundActorId: cluster.limitedCashierId);
      final dev1Id = await DeviceIdentity.generate(deviceId: 'pos-cashier-1', displayName: 'POS 1');
      final paired1 = await WifiLanTransport.pairWithOffer(offer: offer1, localIdentity: dev1Id, clock: clock);

      final offer2 = await cluster.peerA.server.createPairingOffer(boundActorId: cluster.limitedCashierId);
      final dev2Id = await DeviceIdentity.generate(deviceId: 'pos-cashier-2', displayName: 'POS 2');
      final paired2 = await WifiLanTransport.pairWithOffer(offer: offer2, localIdentity: dev2Id, clock: clock);

      expect(
        cluster.peerA.engine.state.effectivePermissionsFor(cluster.limitedCashierId).contains(Permissions.tasksManage),
        isFalse,
      );

      final transport1 = WifiLanTransport(peer: paired1.peer, pairingSession: paired1.pairingSession);
      final transport2 = WifiLanTransport(peer: paired2.peer, pairingSession: paired2.pairingSession);

      final staleBaseRev = cluster.peerA.engine.currentRevision;
      final nowMs = clock.nowUtc().millisecondsSinceEpoch;

      // Device 1 reserves the LAST unit (qty=1) at baseRevision -> wins!
      final push1 = await transport1.push(
        SyncPushRequest(
          deviceId: 'pos-cashier-1',
          actorId: cluster.limitedCashierId,
          clientHlc: Hlc(physicalMs: nowMs + 10, logical: 0, nodeId: 'pos-cashier-1'),
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'reserve-last-unit',
              type: 'reserve_item',
              originDeviceId: 'pos-cashier-1',
              actorId: cluster.limitedCashierId,
              baseRevision: staleBaseRev,
              targetEntityId: cluster.itemId,
              clientHlc: Hlc(physicalMs: nowMs + 10, logical: 0, nodeId: 'pos-cashier-1'),
              payload: <String, Object?>{
                'itemId': cluster.itemId,
                'nodeId': cluster.nodeAId,
                'quantity': 1,
                'reason': 'Order #101',
              },
            ),
          ],
        ),
        authToken: paired1.authToken,
      );
      expect(push1.outcomes.single.status, equals(SyncOutcomeStatus.applied));

      // Device 2 concurrently attempts offline POS quick-sale of the same LAST unit -> conflict + sync_conflict task!
      final push2 = await transport2.push(
        SyncPushRequest(
          deviceId: 'pos-cashier-2',
          actorId: cluster.limitedCashierId,
          clientHlc: Hlc(physicalMs: nowMs + 20, logical: 0, nodeId: 'pos-cashier-2'),
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'offline-sale-last-unit',
              type: 'pos_quick_sale',
              originDeviceId: 'pos-cashier-2',
              actorId: cluster.limitedCashierId,
              baseRevision: staleBaseRev,
              targetEntityId: cluster.itemId,
              clientHlc: Hlc(physicalMs: nowMs + 20, logical: 0, nodeId: 'pos-cashier-2'),
              payload: <String, Object?>{
                'shiftId': cluster.shiftId,
                'itemId': cluster.itemId,
                'nodeId': cluster.nodeAId,
                'quantity': 1,
                'unitPriceMinor': 350000,
                'paymentMethod': 'cash',
              },
            ),
          ],
        ),
        authToken: paired2.authToken,
      );
      final outcome2 = push2.outcomes.single;
      expect(outcome2.status, equals(SyncOutcomeStatus.conflict));
      expect(outcome2.conflict, isNotNull);
      expect(outcome2.conflict!.conflictType, equals(SyncConflictType.insufficientStockConflict));
      expect(outcome2.conflict!.conflictTaskId, isNotNull);

      final conflictTask = cluster.peerA.engine.state.tasks[outcome2.conflict!.conflictTaskId!]!;
      expect(conflictTask.kind, equals(TaskKind.syncConflict));
      expect(conflictTask.status, equals(TaskStatus.open));
      // Zero admin escalation: limited cashier still has NO tasksManage / admin permissions!
      expect(
        cluster.peerA.engine.state.effectivePermissionsFor(cluster.limitedCashierId).contains(Permissions.tasksManage),
        isFalse,
      );
      // Zero orphaned POS sales created by conflicting sale!
      expect(cluster.peerA.engine.state.posSales, isEmpty);

      await transport1.close();
      await transport2.close();
    } finally {
      await cluster.peerA.dispose();
      await cluster.peerB.dispose();
    }
  });

  test('(e) Revoked device (HTTP 403 + WS force-close), Viewer/Suspended denied (HTTP 403), and Idempotency conflict preserves original receipt over real HTTP', () async {
    final cluster = await _createTwoLivePeers(signer: signer, clock: clock, initialQty: 5);
    try {
      // 1. Pair an Operator device, open WebSocket, then REVOKE it immediately!
      final opOffer = await cluster.peerA.server.createPairingOffer(boundActorId: cluster.operatorId);
      final pairedOp = await WifiLanTransport.pairWithOffer(
        offer: opOffer,
        localIdentity: cluster.peerB.identity,
        clock: clock,
      );
      final opTransport = WifiLanTransport(peer: pairedOp.peer, pairingSession: pairedOp.pairingSession);

      // First push a legitimate operation with idempotencyKey = 'idem-immutable-1'
      final baseRev = cluster.peerA.engine.currentRevision;
      final nowMs = clock.nowUtc().millisecondsSinceEpoch;
      final firstPush = await opTransport.push(
        SyncPushRequest(
          deviceId: 'peer-b',
          actorId: cluster.operatorId,
          clientHlc: Hlc(physicalMs: nowMs + 5, logical: 0, nodeId: 'peer-b'),
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'idem-immutable-1',
              type: 'move_item',
              originDeviceId: 'peer-b',
              actorId: cluster.operatorId,
              baseRevision: baseRev,
              targetEntityId: cluster.itemId,
              clientHlc: Hlc(physicalMs: nowMs + 5, logical: 0, nodeId: 'peer-b'),
              payload: <String, Object?>{
                'itemId': cluster.itemId,
                'fromNodeId': cluster.nodeAId,
                'toNodeId': cluster.nodeBId,
                'quantity': 1,
              },
            ),
          ],
        ),
        authToken: pairedOp.authToken,
      );
      expect(firstPush.outcomes.single.status, equals(SyncOutcomeStatus.applied));
      final origReceiptKey = firstPush.outcomes.single.receiptKey;
      final origReceiptBefore = await cluster.peerA.storage.receiptStore.getByKey(origReceiptKey);
      expect(origReceiptBefore, isNotNull);

      // Reusing same idempotencyKey with a DIFFERENT payload over real HTTP MUST return conflict
      // and NEVER overwrite the original receipt in SQLite!
      final conflictPush = await opTransport.push(
        SyncPushRequest(
          deviceId: 'peer-b',
          actorId: cluster.operatorId,
          clientHlc: Hlc(physicalMs: nowMs + 15, logical: 0, nodeId: 'peer-b'),
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'idem-immutable-1',
              type: 'move_item',
              originDeviceId: 'peer-b',
              actorId: cluster.operatorId,
              baseRevision: baseRev,
              targetEntityId: cluster.itemId,
              clientHlc: Hlc(physicalMs: nowMs + 15, logical: 0, nodeId: 'peer-b'),
              payload: <String, Object?>{
                'itemId': cluster.itemId,
                'fromNodeId': cluster.nodeAId,
                'toNodeId': cluster.nodeBId,
                'quantity': 4, // Different payload!
              },
            ),
          ],
        ),
        authToken: pairedOp.authToken,
      );
      expect(conflictPush.outcomes.single.status, equals(SyncOutcomeStatus.conflict));
      expect(conflictPush.outcomes.single.conflict?.conflictType, equals(SyncConflictType.idempotencyPayloadMismatch));
      expect(conflictPush.outcomes.single.conflict?.originalReceiptPreserved, isTrue);

      final origReceiptAfter = await cluster.peerA.storage.receiptStore.getByKey(origReceiptKey);
      expect(origReceiptAfter?.requestHash, equals(origReceiptBefore?.requestHash));
      expect(origReceiptAfter?.revision, equals(origReceiptBefore?.revision));

      // Open live WebSocket, then REVOKE peer-b -> WS closes immediately with 4003 & HTTP returns 403!
      final ws = await opTransport.connectEventStream(
        deviceId: 'peer-b',
        authToken: pairedOp.authToken,
      );
      await ws.notifications.firstWhere((n) => n.type == 'hello').timeout(const Duration(seconds: 5));
      expect(cluster.peerA.server.activeWebSocketCount, equals(1));

      cluster.peerA.server.revokeDevice('peer-b');
      await ws.done.timeout(const Duration(seconds: 5));
      expect(ws.closeCode, equals(4003));

      // Revoked peer gets HTTP 403 DEVICE_REVOKED on pull/push/handshake and cannot reconnect WS!
      await expectLater(
        () => opTransport.pull(
          SyncPullRequest(deviceId: 'peer-b', actorId: cluster.operatorId, sinceRevision: 0),
          authToken: pairedOp.authToken,
        ),
        throwsA(
          isA<DomainError>()
              .having((e) => e.code, 'code', 'DEVICE_REVOKED')
              .having((e) => e.message, 'message', contains('403')),
        ),
      );
      await expectLater(
        () => opTransport.connectEventStream(deviceId: 'peer-b', authToken: pairedOp.authToken),
        throwsA(isA<WebSocketException>()),
      );

      // 2. Viewer actor paired via QR: pull succeeds (sync:read), push DENIED with HTTP 403 PERMISSION_DENIED!
      final viewerOffer = await cluster.peerA.server.createPairingOffer(boundActorId: cluster.viewerId);
      final viewerIdentity = await DeviceIdentity.generate(deviceId: 'dev-viewer');
      final pairedViewer = await WifiLanTransport.pairWithOffer(
        offer: viewerOffer,
        localIdentity: viewerIdentity,
        clock: clock,
      );
      final viewerTransport = WifiLanTransport(peer: pairedViewer.peer, pairingSession: pairedViewer.pairingSession);

      final viewerPull = await viewerTransport.pull(
        SyncPullRequest(deviceId: 'dev-viewer', actorId: cluster.viewerId, sinceRevision: 0),
        authToken: pairedViewer.authToken,
      );
      expect(viewerPull.events, isNotEmpty);

      await expectLater(
        () => viewerTransport.push(
          SyncPushRequest(
            deviceId: 'dev-viewer',
            actorId: cluster.viewerId,
            clientHlc: Hlc(physicalMs: nowMs + 30, logical: 0, nodeId: 'dev-viewer'),
            operations: <SyncPushOperation>[
              SyncPushOperation(
                idempotencyKey: 'viewer-forbidden-move',
                type: 'move_item',
                originDeviceId: 'dev-viewer',
                actorId: cluster.viewerId,
                baseRevision: cluster.peerA.engine.currentRevision,
                clientHlc: Hlc(physicalMs: nowMs + 30, logical: 0, nodeId: 'dev-viewer'),
                payload: <String, Object?>{
                  'itemId': cluster.itemId,
                  'fromNodeId': cluster.nodeAId,
                  'toNodeId': cluster.nodeBId,
                  'quantity': 1,
                },
              ),
            ],
          ),
          authToken: pairedViewer.authToken,
        ),
        throwsA(
          isA<DomainError>()
              .having((e) => e.code, 'code', 'FORBIDDEN')
              .having((e) => e.message, 'message', contains('403')),
        ),
      );

      // 3. Suspended actor denied with HTTP 403 USER_SUSPENDED on real HTTP push & pull!
      final suspOffer = await cluster.peerA.server.createPairingOffer(boundActorId: cluster.suspendedId);
      final suspIdentity = await DeviceIdentity.generate(deviceId: 'dev-susp');
      final pairedSusp = await WifiLanTransport.pairWithOffer(
        offer: suspOffer,
        localIdentity: suspIdentity,
        clock: clock,
      );
      final suspTransport = WifiLanTransport(peer: pairedSusp.peer, pairingSession: pairedSusp.pairingSession);
      await expectLater(
        () => suspTransport.push(
          SyncPushRequest(
            deviceId: 'dev-susp',
            actorId: cluster.suspendedId,
            clientHlc: Hlc(physicalMs: nowMs + 40, logical: 0, nodeId: 'dev-susp'),
            operations: const <SyncPushOperation>[],
          ),
          authToken: pairedSusp.authToken,
        ),
        throwsA(
          isA<DomainError>()
              .having((e) => e.code, 'code', 'USER_SUSPENDED')
              .having((e) => e.message, 'message', contains('403')),
        ),
      );

      // 4. Missing Bearer token gets HTTP 401 MISSING_AUTH_TOKEN
      final noAuthRes = await _rawHttpRequest(
        method: 'GET',
        uri: cluster.peerA.server.baseUri.replace(path: '/v1/sync/pull'),
        headers: const <String, String>{'x-device-id': 'dev-viewer'},
      );
      expect(noAuthRes.statusCode, equals(HttpStatus.unauthorized));
      expect(noAuthRes.body['code'], equals('MISSING_AUTH_TOKEN'));

      await opTransport.close();
      await viewerTransport.close();
      await suspTransport.close();
    } finally {
      await cluster.peerA.dispose();
      await cluster.peerB.dispose();
    }
  });

  test('(f) mDNS / UDP Multicast LanDiscoveryService announces & discovers _inventoryos._tcp peers cleanly', () async {
    LocalLanDiscoveryFallbackBus.instance.clearForTesting();
    final adA = const LanPeerAdvertisement(
      serviceName: 'Warehouse Host A',
      deviceId: 'peer-a',
      host: '127.0.0.1',
      port: 53317,
      tlsFingerprintSha256: 'abc123',
      useTls: false,
    );
    // Packet codec roundtrip
    final pktBytes = LanDiscoveryPacket.announce(adA).encodeBytes();
    final decoded = LanDiscoveryPacket.tryDecodeBytes(pktBytes);
    expect(decoded, isNotNull);
    expect(decoded!.advertisement?.deviceId, equals('peer-a'));
    expect(decoded.advertisement?.port, equals(53317));

    final serviceA = LanDiscoveryService(
      driver: UdpMulticastLanDiscoveryDriver(
        localDeviceId: 'peer-a',
        discoveryPort: 53319,
        announceInterval: const Duration(milliseconds: 100),
      ),
    );
    final serviceB = LanDiscoveryService(
      driver: UdpMulticastLanDiscoveryDriver(
        localDeviceId: 'peer-b',
        discoveryPort: 53319,
      ),
    );
    try {
      await serviceA.startAdvertising(adA);
      final peers = await serviceB.scan(timeout: const Duration(milliseconds: 250));
      expect(peers.any((p) => p.deviceId == 'peer-a' && p.port == 53317), isTrue);
      // Peer A never discovers itself
      final selfPeers = await serviceA.scan(timeout: const Duration(milliseconds: 100));
      expect(selfPeers.any((p) => p.deviceId == 'peer-a'), isFalse);
    } finally {
      await serviceA.dispose();
      await serviceB.dispose();
      LocalLanDiscoveryFallbackBus.instance.clearForTesting();
    }
  });
}
