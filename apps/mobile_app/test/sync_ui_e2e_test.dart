import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventory_core/inventory_core.dart' hide DeviceIdentity;
import 'package:inventory_mobile_app/app/app.dart';
import 'package:inventory_mobile_app/features/sync/pairing_qr_sheet.dart';
import 'package:inventory_mobile_app/state/inventory_controller.dart';
import 'package:inventory_mobile_app/state/sync_controller.dart';
import 'package:inventory_storage/inventory_storage.dart';
import 'package:inventory_sync/inventory_sync.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Pumps Flutter frames while letting real async socket/SQLite/BLE futures
/// progress on the real Dart event loop.
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
  Duration step = const Duration(milliseconds: 25),
  String Function()? debugInfo,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) {
      await tester.pump();
      return;
    }
    await tester.runAsync(() => Future<void>.delayed(step));
    await tester.pump();
  }
  await tester.pump();
  expect(
    condition(),
    isTrue,
    reason:
        'Timed out after ${timeout.inMilliseconds}ms waiting for condition${debugInfo != null ? ' (${debugInfo()})' : ''}',
  );
}

/// Collects all visible Text strings inside [ancestor].
String _collectVisibleText(WidgetTester tester, Finder ancestor) {
  final texts = tester
      .widgetList<Text>(
        find.descendant(of: ancestor, matching: find.byType(Text)),
      )
      .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
      .where((s) => s.isNotEmpty)
      .toList();
  return texts.join(' | ');
}

/// Asserts that the top SyncStatusBanner never leaks raw URLs, IPs, ports,
/// or internal revision numbers.
void _expectCalmBannerNoRawInternals(
  WidgetTester tester, {
  int? serverPort,
}) {
  final bannerText = _collectVisibleText(
    tester,
    find.byKey(const Key('sync_status_banner')),
  );
  expect(bannerText, isNotEmpty);
  expect(bannerText, isNot(contains('http://')));
  expect(bannerText, isNot(contains('https://')));
  expect(bannerText, isNot(contains('ws://')));
  expect(bannerText, isNot(contains('127.0.0.1')));
  expect(bannerText, isNot(contains('localhost')));
  expect(bannerText, isNot(contains('rev:')));
  expect(bannerText, isNot(contains('revision')));
  if (serverPort != null) {
    expect(bannerText, isNot(contains(':$serverPort')));
    expect(bannerText, isNot(contains('$serverPort')));
  }
}

/// Creates a real shared genesis SQLite DB on disk, closes it cleanly, and
/// returns paths to two identical copies ([remoteDbPath] and [mobileDbPath]).
Future<({
  String remoteDbPath,
  String mobileDbPath,
  String ownerId,
  String warehouseId,
  String privateSpaceId,
  String laserItemId,
})> _createSharedGenesisDbPair({
  required Directory tempDir,
  required EnvelopeSigner signer,
  required FixedClock clock,
  required String remoteDeviceId,
  required String mobileDeviceId,
}) async {
  final genesisPath = p.join(tempDir.path, 'genesis.sqlite');
  final storage = await SqliteInventoryStorage.open(
    path: genesisPath,
    verifier: signer,
    databaseFactory: databaseFactoryFfiNoIsolate,
    verifyOnOpen: true,
    strictActorMode: true,
  );

  const ownerId = 'user-owner';
  const warehouseId = 'node-warehouse-main';
  const privateSpaceId = 'space-vault-1';
  const laserTypeId = 'type-laser-level';
  const laserItemId = 'item-laser-1';

  try {
    final boot = InventoryEngine(
      eventStore: storage,
      signer: signer,
      clock: clock,
      securityMode: SecurityMode.bootstrap,
      localDeviceId: remoteDeviceId,
    );
    final bCtx = RequestContext(deviceId: remoteDeviceId);
    await boot.createRole(
      ctx: bCtx,
      name: 'Owner',
      permissions: Permissions.all,
      explicitId: 'role-owner',
    );
    await boot.createUser(
      ctx: bCtx,
      displayName: 'Owner',
      roleIds: const <String>['role-owner'],
      explicitId: ownerId,
    );

    final engine = InventoryEngine(
      eventStore: storage,
      signer: signer,
      clock: clock,
      securityMode: SecurityMode.secured,
      localDeviceId: remoteDeviceId,
    );
    await engine.rebuildFromStore();

    final ctx = RequestContext(actorId: ownerId, deviceId: remoteDeviceId);
    await engine.registerDevice(
      ctx: ctx,
      deviceId: remoteDeviceId,
      name: 'Warehouse Host',
      kind: DeviceKind.desktop,
      publicKey: 'pub-$remoteDeviceId',
      capabilities: const <String>['wifi_lan', 'ble_mesh', 'offline_sqlite'],
      boundUserId: ownerId,
    );
    await engine.registerDevice(
      ctx: ctx,
      deviceId: mobileDeviceId,
      name: 'Mobile Client',
      kind: DeviceKind.mobilePos,
      publicKey: 'pub-$mobileDeviceId',
      capabilities: const <String>['scan', 'pos', 'wifi_lan', 'ble_mesh'],
      boundUserId: ownerId,
    );

    await engine.createNode(
      ctx: ctx,
      name: 'Main Warehouse',
      kind: NodeKind.warehouse,
      explicitId: warehouseId,
    );
    await engine.createNode(
      ctx: ctx,
      name: 'Private Vault',
      kind: NodeKind.room,
      parentId: warehouseId,
      explicitId: privateSpaceId,
    );

    await engine.createItemType(
      ctx: ctx,
      sku: 'LASER-01',
      name: 'Precision Laser Level',
      trackingMode: TrackingMode.bulk,
      unit: 'pcs',
      defaultPriceMinor: 350000,
      currency: 'UAH',
      explicitId: laserTypeId,
    );
    await engine.createItem(
      ctx: ctx,
      typeId: laserTypeId,
      quantity: 1,
      explicitId: laserItemId,
    );
    await engine.placeItem(
      ctx: ctx,
      itemId: laserItemId,
      nodeId: warehouseId,
      quantity: 1,
    );
  } finally {
    await storage.close();
  }

  final remoteDbPath = p.join(tempDir.path, 'remote.sqlite');
  final mobileDbPath = p.join(tempDir.path, 'mobile.sqlite');
  await File(genesisPath).copy(remoteDbPath);
  await File(genesisPath).copy(mobileDbPath);

  return (
    remoteDbPath: remoteDbPath,
    mobileDbPath: mobileDbPath,
    ownerId: ownerId,
    warehouseId: warehouseId,
    privateSpaceId: privateSpaceId,
    laserItemId: laserItemId,
  );
}

final class _RemoteSyncHost {
  _RemoteSyncHost({
    required this.deviceId,
    required this.storage,
    required this.engine,
    required this.peerRegistry,
    required this.fallbackAuth,
    required this.syncEngine,
    required this.server,
  });

  final String deviceId;
  final SqliteInventoryStorage storage;
  final InventoryEngine engine;
  final PairedPeerRegistry peerRegistry;
  final InMemoryDeviceAuthProvider fallbackAuth;
  final CausalSyncEngine syncEngine;
  final LanSyncServer server;

  Future<void> dispose() async {
    await server.close();
    await storage.close();
  }
}

Future<_RemoteSyncHost> _startRealRemoteHost({
  required String dbPath,
  required String deviceId,
  required String displayName,
  required EnvelopeSigner signer,
  required FixedClock clock,
}) async {
  final storage = await SqliteInventoryStorage.open(
    path: dbPath,
    verifier: signer,
    databaseFactory: databaseFactoryFfiNoIsolate,
    verifyOnOpen: true,
    strictActorMode: true,
  );
  final engine = InventoryEngine(
    eventStore: storage,
    signer: signer,
    clock: clock,
    securityMode: SecurityMode.secured,
    localDeviceId: deviceId,
  );
  await engine.rebuildFromStore();

  final fallbackAuth = InMemoryDeviceAuthProvider();
  final peerRegistry = PairedPeerRegistry(fallbackAuthProvider: fallbackAuth);
  final identity = await DeviceIdentity.generate(
    deviceId: deviceId,
    displayName: displayName,
  );
  final pairingManager = PairingManager(
    localIdentity: identity,
    peerRegistry: peerRegistry,
    clock: clock,
  );
  final syncEngine = CausalSyncEngine(
    engine: engine,
    receiptStore: storage.receiptStore,
    authProvider: peerRegistry,
    deviceId: deviceId,
  );
  final server = LanSyncServer(
    syncEngine: syncEngine,
    peerRegistry: peerRegistry,
    pairingManager: pairingManager,
    e2eeKeyRing: E2eeSpaceKeyRing(),
    advertiseHost: '127.0.0.1',
  );
  await server.start(
    bindAddress: InternetAddress.loopbackIPv4,
    bindPort: 0,
  );

  return _RemoteSyncHost(
    deviceId: deviceId,
    storage: storage,
    engine: engine,
    peerRegistry: peerRegistry,
    fallbackAuth: fallbackAuth,
    syncEngine: syncEngine,
    server: server,
  );
}

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late EnvelopeSigner signer;
  late FixedClock clock;
  HttpOverrides? previousHttpOverrides;

  setUp(() async {
    // Allow real loopback HTTP & WebSocket traffic to 127.0.0.1 inside testWidgets.
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;

    tempDir = await Directory.systemTemp.createTemp('inventoryos_p2_ui_e2e_');
    signer = HmacSha256Signer(
      keyId: 'p2-shared-key-v1',
      secret: 'inventoryos-phase2-ui-e2e-shared-secret-32b',
    );
    clock = FixedClock(DateTime.utc(2026, 12, 2, 12, 0, 0));
  });

  tearDown(() async {
    HttpOverrides.global = previousHttpOverrides;
    if (await tempDir.exists()) {
      for (var attempt = 0; attempt < 5; attempt++) {
        try {
          await tempDir.delete(recursive: true);
          break;
        } on FileSystemException {
          if (attempt == 4) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    }
  });

  testWidgets(
    'Real Wi-Fi LAN QR pair -> live item sync -> real sync_conflict resolution -> Private Space E2EE toggle -> Revoke device',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const remoteDeviceId = 'remote-host-1';
      const mobileDeviceId = 'mobile-client-1';

      late ({
        String remoteDbPath,
        String mobileDbPath,
        String ownerId,
        String warehouseId,
        String privateSpaceId,
        String laserItemId,
      }) genesis;
      late _RemoteSyncHost remote;
      late QrPairingOffer qrOffer;

      await tester.runAsync(() async {
        genesis = await _createSharedGenesisDbPair(
          tempDir: tempDir,
          signer: signer,
          clock: clock,
          remoteDeviceId: remoteDeviceId,
          mobileDeviceId: mobileDeviceId,
        );
        remote = await _startRealRemoteHost(
          dbPath: genesis.remoteDbPath,
          deviceId: remoteDeviceId,
          displayName: 'Warehouse Host',
          signer: signer,
          clock: clock,
        );

        // Add a brand-new item ONLY on the remote host before pairing.
        final remoteCtx = RequestContext(
          actorId: genesis.ownerId,
          deviceId: remoteDeviceId,
        );
        final drillType = await remote.engine.createItemType(
          ctx: remoteCtx,
          sku: 'MAK-18V-PRO',
          name: 'Makita Cordless Drill 18V',
          trackingMode: TrackingMode.bulk,
          unit: 'pcs',
          defaultPriceMinor: 499000,
          currency: 'UAH',
          explicitId: 'type-makita-drill',
        );
        final drillItem = await remote.engine.createItem(
          ctx: remoteCtx,
          typeId: drillType.id,
          quantity: 4,
          explicitId: 'item-makita-1',
        );
        await remote.engine.placeItem(
          ctx: remoteCtx,
          itemId: drillItem.id,
          nodeId: genesis.warehouseId,
          quantity: 4,
        );

        qrOffer = await remote.server.createPairingOffer(
          boundActorId: genesis.ownerId,
        );
      });

      final container = ProviderContainer(
        overrides: [
          inventoryBootstrapConfigProvider.overrideWithValue(
            InventoryBootstrapConfig(
              dbPath: genesis.mobileDbPath,
              signer: signer,
              databaseFactory: databaseFactoryFfiNoIsolate,
              clock: clock,
              deviceId: mobileDeviceId,
              backupDirectory: tempDir,
            ),
          ),
          syncRuntimeConfigProvider.overrideWithValue(
            SyncRuntimeConfig(
              advertiseHost: '127.0.0.1',
              bindAddress: InternetAddress.loopbackIPv4,
              bindPort: 0,
              enableUdpDiscovery: false,
              deviceDisplayName: 'Mobile Client',
            ),
          ),
        ],
      );

      addTearDown(() async {
        await tester.runAsync(() async {
          await container.read(syncControllerProvider.notifier).close();
          await container.read(inventoryControllerProvider.notifier).close();
          await remote.dispose();
        });
        container.dispose();
      });

      await tester.runAsync(() async {
        await container.read(inventoryControllerProvider.future);
        await container.read(syncControllerProvider.future);
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const InventoryOsApp(),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Verify initial calm banner (UK default) with zero raw URL/port/revision.
      expect(find.byKey(const Key('sync_status_banner')), findsOneWidget);
      expect(find.text('Офлайн'), findsWidgets);
      _expectCalmBannerNoRawInternals(tester, serverPort: remote.server.port);
      expect(find.textContaining('Makita Cordless Drill 18V'), findsNothing);

      // 2. Open Sync Screen -> Pair via real QR payload over live HTTP (127.0.0.1:port).
      await tester.tap(find.byKey(const Key('sync_banner_open_devices')));
      await tester.pumpAndSettle();
      expect(find.text('Синхронізація та пристрої'), findsOneWidget);

      await tester.tap(find.byKey(const Key('pair_device_qr_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('scanner_manual_input')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('scanner_manual_input')),
        qrOffer.encodeUri(),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('scanner_resolve_button')));

      await _pumpUntil(
        tester,
        () => find
            .byKey(const Key('paired_peer_card_remote-host-1'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('paired_peer_card_remote-host-1')),
        findsOneWidget,
      );
      expect(find.text('Warehouse Host'), findsOneWidget);
      expect(
        find.byKey(const Key('peer_transport_badge_remote-host-1')),
        findsOneWidget,
      );

      // 3. Trigger live Wi-Fi LAN sync from UI -> verify remote item converges & appears in UI.
      await tester.tap(find.byKey(const Key('peer_sync_now_remote-host-1')));
      await _pumpUntil(
        tester,
        () {
          final snap = container.read(inventoryControllerProvider).valueOrNull;
          return snap != null &&
              snap.items.any((it) => it.id == 'item-makita-1');
        },
      );
      await tester.pumpAndSettle();

      final mobileEngine =
          container.read(inventoryControllerProvider.notifier).engine;
      expect(mobileEngine.currentRevision, equals(remote.engine.currentRevision));
      expect(mobileEngine.headHash, equals(remote.engine.headHash));

      // Return to AppShell -> switch to Inventory tab and verify synced item renders in UI.
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      _expectCalmBannerNoRawInternals(tester, serverPort: remote.server.port);
      expect(find.textContaining('Синхронізовано'), findsWidgets);

      // Open Search tab in Home mode to verify 'Makita Cordless Drill 18V' renders in UI.
      await tester.tap(find.text('Пошук').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('Makita Cordless Drill 18V'), findsWidgets);

      // 4. Trigger a REAL HTTP sync_conflict (competing reserve on the last unit of Laser Level).
      late String conflictTaskId;
      await tester.runAsync(() async {
        final staleBaseRev = remote.engine.currentRevision;
        final remoteCtx = RequestContext(
          actorId: genesis.ownerId,
          deviceId: remoteDeviceId,
        );
        // Remote host reserves the ONLY unit (qty=1) first.
        await remote.engine.reserveItem(
          ctx: remoteCtx,
          itemId: genesis.laserItemId,
          fromNodeId: genesis.warehouseId,
          quantity: 1,
          reason: 'Remote Order #77',
        );

        // Mobile device pushes a competing offline reservation at staleBaseRev over real HTTP!
        final nowMs = clock.nowUtc().millisecondsSinceEpoch;
        final syncCtrl = container.read(syncControllerProvider.notifier);
        final res = await syncCtrl.syncWithPeer(
          remoteDeviceId,
          pendingOperations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'mobile-offline-reserve-laser-1',
              type: 'reserve_item',
              originDeviceId: mobileDeviceId,
              actorId: genesis.ownerId,
              baseRevision: staleBaseRev,
              targetEntityId: genesis.laserItemId,
              clientHlc: Hlc(
                physicalMs: nowMs + 50,
                logical: 0,
                nodeId: mobileDeviceId,
              ),
              payload: <String, Object?>{
                'itemId': genesis.laserItemId,
                'fromNodeId': genesis.warehouseId,
                'quantity': 1,
                'reason': 'Mobile Offline Order #88',
              },
            ),
          ],
        );

        expect(res.peerResult.pushOutcomes, hasLength(1));
        final outcome = res.peerResult.pushOutcomes.single;
        expect(outcome.status, equals(SyncOutcomeStatus.conflict));
        expect(
          outcome.conflict?.conflictType,
          equals(SyncConflictType.insufficientStockConflict),
        );
        conflictTaskId = outcome.conflict!.conflictTaskId!;
      });

      await _pumpUntil(
        tester,
        () => find
            .byKey(const Key('sync_banner_review_conflicts'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.pumpAndSettle();

      // Verify conflict attention banner in UK + open Conflict Resolution screen from banner.
      expect(find.text('Потрібна увага: 1 конфлікт'), findsOneWidget);
      _expectCalmBannerNoRawInternals(tester, serverPort: remote.server.port);

      await tester.tap(find.byKey(const Key('sync_banner_review_conflicts')));
      await tester.pumpAndSettle();

      expect(find.byKey(Key('conflict_card_$conflictTaskId')), findsOneWidget);
      expect(find.textContaining('Precision Laser Level'), findsWidgets);

      // Resolve the conflict via UI button -> verify it clears cleanly.
      await tester.tap(find.byKey(Key('conflict_resolve_$conflictTaskId')));
      await _pumpUntil(
        tester,
        () =>
            container
                .read(inventoryControllerProvider)
                .valueOrNull
                ?.openSyncConflicts
                .isEmpty ??
            false,
      );
      await tester.pumpAndSettle();

      expect(find.byKey(Key('conflict_card_$conflictTaskId')), findsNothing);
      expect(
        find.text('Конфліктів синхронізації немає — усі пристрої узгоджені'),
        findsOneWidget,
      );

      // Verify resolved filter shows the resolved task card.
      await tester.tap(find.text('Вирішені'));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('conflict_card_$conflictTaskId')), findsOneWidget);

      // Navigate back to AppShell -> verify conflict badge cleared completely!
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sync_banner_review_conflicts')), findsNothing);
      expect(find.text('Потрібна увага: 1 конфлікт'), findsNothing);

      // 5. Open Sync Screen -> Private Space E2EE toggle & Revoke Device action.
      await tester.tap(find.byKey(const Key('sync_banner_open_devices')));
      await tester.pumpAndSettle();

      final e2eeToggle = find.byKey(Key('e2ee_toggle_${genesis.privateSpaceId}'));
      await tester.scrollUntilVisible(
        e2eeToggle,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(e2eeToggle);
      await _pumpUntil(
        tester,
        () => container
            .read(syncControllerProvider.notifier)
            .e2eeKeyRing
            .encryptedSpaceIds
            .contains(genesis.privateSpaceId),
      );
      await tester.pumpAndSettle();

      final syncCtrl = container.read(syncControllerProvider.notifier);
      expect(
        syncCtrl.e2eeKeyRing.getSpaceKey(genesis.privateSpaceId),
        isNotNull,
      );
      expect(
        syncCtrl.e2eeKeyRing.getSpaceKey(genesis.privateSpaceId)!.length,
        equals(32),
      );

      // Scroll back up to paired peer card -> verify E2EE badge & tap Revoke Device!
      final revokeBtn = find.byKey(const Key('peer_revoke_remote-host-1'));
      await tester.scrollUntilVisible(
        revokeBtn,
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('peer_e2ee_badge_remote-host-1')),
        findsOneWidget,
      );

      await tester.tap(revokeBtn);
      await _pumpUntil(
        tester,
        () => syncCtrl.peerRegistry.isRevoked(remoteDeviceId),
      );
      await tester.pumpAndSettle();

      expect(syncCtrl.peerRegistry.isRevoked(remoteDeviceId), isTrue);
      expect(
        syncCtrl.orchestrator.currentStatus.peers
            .where((p) => p.deviceId == remoteDeviceId)
            .every((p) => !p.isPaired),
        isTrue,
      );
      expect(find.byKey(const Key('peer_revoke_remote-host-1')), findsNothing);
      expect(find.byKey(const Key('peer_sync_now_remote-host-1')), findsNothing);

      // Return to AppShell -> verify SyncStatusBanner returns to Offline (not stuck on Synced).
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Офлайн'), findsOneWidget);
      expect(find.textContaining('Синхронізовано'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Real SimulatedBleGattNetwork BLE status + automatic BLE-to-WiFi upgrade banner + UK/EN/RU labels (zero raw URL/port/revision)',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const remoteDeviceId = 'remote-ble-host';
      const mobileDeviceId = 'mobile-ble-client';
      const bleAuthToken = 'tok-ble-mobile-e2e';
      const sharedSsid = 'Warehouse-5G';

      late ({
        String remoteDbPath,
        String mobileDbPath,
        String ownerId,
        String warehouseId,
        String privateSpaceId,
        String laserItemId,
      }) genesis;
      late _RemoteSyncHost remote;
      late SimulatedBleGattNetwork bleNet;
      late BleGattAdapter hostBle;
      late BleGattAdapter mobileBle;
      late BleGattRpcServer rpcServer;
      final sharedBleKey =
          BleSecureChannel.deriveSharedKey('phase2-ui-ble-shared-secret');

      await tester.runAsync(() async {
        genesis = await _createSharedGenesisDbPair(
          tempDir: tempDir,
          signer: signer,
          clock: clock,
          remoteDeviceId: remoteDeviceId,
          mobileDeviceId: mobileDeviceId,
        );
        remote = await _startRealRemoteHost(
          dbPath: genesis.remoteDbPath,
          deviceId: remoteDeviceId,
          displayName: 'Basement BLE Host',
          signer: signer,
          clock: clock,
        );

        // Register token on remote fallback auth so both BLE GATT RPC & upgraded Wi-Fi LAN authenticate.
        remote.fallbackAuth.registerToken(
          deviceId: mobileDeviceId,
          authToken: bleAuthToken,
          actorId: genesis.ownerId,
        );

        // Add 1 blackout item on remote before initial routerless BLE sync.
        final remoteCtx = RequestContext(
          actorId: genesis.ownerId,
          deviceId: remoteDeviceId,
        );
        final wrenchType = await remote.engine.createItemType(
          ctx: remoteCtx,
          sku: 'WRENCH-BLE-01',
          name: 'Torque Wrench BLE',
          trackingMode: TrackingMode.bulk,
          unit: 'pcs',
          explicitId: 'type-wrench-ble',
        );
        final wrenchItem = await remote.engine.createItem(
          ctx: remoteCtx,
          typeId: wrenchType.id,
          quantity: 2,
          explicitId: 'item-wrench-ble',
        );
        await remote.engine.placeItem(
          ctx: remoteCtx,
          itemId: wrenchItem.id,
          nodeId: genesis.warehouseId,
          quantity: 2,
        );

        // Spin up real SimulatedBleGattNetwork + BleGattRpcServer (no Wi-Fi yet: router blackout).
        bleNet = SimulatedBleGattNetwork();
        hostBle = bleNet.createAdapter(peerId: 'ble-host-1');
        mobileBle = bleNet.createAdapter(peerId: 'ble-mobile-1');

        rpcServer = BleGattRpcServer(
          syncEngine: remote.syncEngine,
          sharedKey: sharedBleKey,
          localDeviceId: remoteDeviceId,
          expectedRemoteDeviceId: mobileDeviceId,
        );
        await rpcServer.bindToAdapter(hostBle);

        await hostBle.startAdvertising(
          BleBeacon.fromDevice(
            deviceId: remoteDeviceId,
            hlc: remote.engine.currentHlc,
            wifiCapable: false,
          ),
          deviceId: remoteDeviceId,
          displayName: 'Basement BLE Host',
        );
      });

      final container = ProviderContainer(
        overrides: [
          inventoryBootstrapConfigProvider.overrideWithValue(
            InventoryBootstrapConfig(
              dbPath: genesis.mobileDbPath,
              signer: signer,
              databaseFactory: databaseFactoryFfiNoIsolate,
              clock: clock,
              deviceId: mobileDeviceId,
              backupDirectory: tempDir,
            ),
          ),
          syncRuntimeConfigProvider.overrideWithValue(
            SyncRuntimeConfig(
              advertiseHost: '127.0.0.1',
              bindAddress: InternetAddress.loopbackIPv4,
              bindPort: 0,
              bleAdapter: mobileBle,
              bleTransportFactory: (peer) async {
                final conn = await mobileBle.connect(
                  peer.blePeerId!,
                  desiredMtu: 185,
                );
                return BleMeshTransport.overGattSession(
                  connection: conn,
                  sharedKey: sharedBleKey,
                  localDeviceId: mobileDeviceId,
                  remoteDeviceId: peer.deviceId,
                );
              },
              localWifiSsid: null, // Router blackout
              enableUdpDiscovery: false,
              deviceDisplayName: 'Mobile BLE Client',
            ),
          ),
        ],
      );

      addTearDown(() async {
        await tester.runAsync(() async {
          await container.read(syncControllerProvider.notifier).close();
          await container.read(inventoryControllerProvider.notifier).close();
          await rpcServer.close();
          await hostBle.dispose();
          await mobileBle.dispose();
          await remote.dispose();
        });
        container.dispose();
      });

      await tester.runAsync(() async {
        await container.read(inventoryControllerProvider.future);
        await container.read(syncControllerProvider.future);
        container.read(syncControllerProvider.notifier).registerBlePeerCredentials(
              peerDeviceId: remoteDeviceId,
              displayName: 'Basement BLE Host',
              authToken: bleAuthToken,
              actorId: genesis.ownerId,
            );
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const InventoryOsApp(),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Routerless blackout BLE status in UK default + zero raw URL/port/revision.
      expect(find.textContaining('Bluetooth / BLE'), findsWidgets);
      expect(find.textContaining('1 пристрій поруч'), findsOneWidget);
      _expectCalmBannerNoRawInternals(tester, serverPort: remote.server.port);

      // Open Sync screen -> verify BLE fallback chip & run routerless BLE sync!
      await tester.tap(find.byKey(const Key('sync_banner_open_devices')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sync_ble_fallback_chip')), findsOneWidget);
      expect(find.text('Автономний режим Bluetooth / BLE'), findsOneWidget);

      await tester.tap(find.byKey(const Key('peer_sync_now_remote-ble-host')));
      await _pumpUntil(
        tester,
        () =>
            container
                .read(inventoryControllerProvider)
                .valueOrNull
                ?.items
                .any((it) => it.id == 'item-wrench-ble') ??
            false,
      );
      await tester.pumpAndSettle();

      final mobileEngine =
          container.read(inventoryControllerProvider.notifier).engine;
      expect(mobileEngine.currentRevision, equals(remote.engine.currentRevision));
      expect(mobileEngine.headHash, equals(remote.engine.headHash));

      // 2. Wi-Fi LAN recovers on same SSID + 22 bulk events (> blePullBatchSize=20)
      //    -> triggers REAL mid-session BLE -> Wi-Fi LAN upgrade against real LanSyncServer!
      await tester.runAsync(() async {
        final remoteCtx = RequestContext(
          actorId: genesis.ownerId,
          deviceId: remoteDeviceId,
        );
        for (var i = 0; i < 22; i++) {
          await remote.engine.receiveItem(
            ctx: remoteCtx,
            itemId: 'item-wrench-ble',
            nodeId: genesis.warehouseId,
            quantity: 1,
          );
        }

        final upgradeOffer = WifiUpgradeOffer(
          sessionId: 'wifi-upgrade-e2e-1',
          host: '127.0.0.1',
          port: remote.server.port,
          wifiDirectSsid: sharedSsid,
          ssidHashHex: BleBeacon.hashSsidHex(sharedSsid),
          ephemeralPublicKeyBase64: base64Encode(List<int>.filled(32, 7)),
          reason: 'lan_available_same_ssid',
        );
        await hostBle.startAdvertising(
          BleBeacon.fromDevice(
            deviceId: remoteDeviceId,
            hlc: remote.engine.currentHlc,
            wifiCapable: true,
            wifiSsid: sharedSsid,
          ),
          deviceId: remoteDeviceId,
          displayName: 'Basement BLE Host',
          wifiUpgradeOffer: upgradeOffer,
        );

        container
            .read(syncControllerProvider.notifier)
            .updateLocalWifiSsid(sharedSsid);
      });
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('peer_sync_now_remote-ble-host')));
      await _pumpUntil(
        tester,
        () {
          final st = container.read(syncControllerProvider).valueOrNull;
          return st != null &&
              !st.isSyncing &&
              st.statusSnapshot.upgradedFromBleToWifi &&
              mobileEngine.currentRevision == remote.engine.currentRevision;
        },
        debugInfo: () {
          final st = container.read(syncControllerProvider).valueOrNull;
          return 'upgraded=${st?.statusSnapshot.upgradedFromBleToWifi}, '
              'mobileRev=${mobileEngine.currentRevision}, '
              'remoteRev=${remote.engine.currentRevision}, '
              'lastError=${st?.lastError}, '
              'blePeers=${st?.statusSnapshot.blePeerCount}, '
              'wifiPeers=${st?.statusSnapshot.wifiPeerCount}';
        },
      );
      await tester.pumpAndSettle();

      // Verify strict convergence & BLE -> Wi-Fi upgrade badges in Sync screen.
      expect(mobileEngine.currentRevision, equals(remote.engine.currentRevision));
      expect(mobileEngine.headHash, equals(remote.engine.headHash));
      expect(find.byKey(const Key('sync_ble_upgraded_chip')), findsOneWidget);
      expect(
        find.byKey(const Key('peer_upgraded_badge_remote-ble-host')),
        findsOneWidget,
      );

      // 3. Verify human-readable BLE->WiFi banner & sync labels in UK (default), EN, and RU
      //    with ZERO raw URL/IP/port/revision leakage!
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      // UK (default)
      expect(find.textContaining('Синхронізовано'), findsWidgets);
      expect(find.text('Оновлено до Wi-Fi LAN'), findsOneWidget);
      _expectCalmBannerNoRawInternals(tester, serverPort: remote.server.port);

      // Switch to EN via Settings
      await tester.tap(find.byKey(const Key('open_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('EN · English'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      expect(find.textContaining('Synced'), findsWidgets);
      expect(find.text('Upgraded to Wi-Fi LAN'), findsOneWidget);
      _expectCalmBannerNoRawInternals(tester, serverPort: remote.server.port);

      // Switch to RU via Settings
      await tester.tap(find.byKey(const Key('open_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('RU · Русский'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      expect(find.textContaining('Синхронизировано'), findsWidgets);
      expect(find.text('Переключено на Wi-Fi LAN'), findsOneWidget);
      _expectCalmBannerNoRawInternals(tester, serverPort: remote.server.port);

      // Open Sync screen in RU to verify localized screen header too
      await tester.tap(find.byKey(const Key('sync_banner_open_devices')));
      await tester.pumpAndSettle();
      expect(find.text('Синхронизация и устройства'), findsOneWidget);
      expect(find.text('Переключено на Wi-Fi LAN'), findsWidgets);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Real Show Pairing QR -> local LanSyncServer -> inbound remote client pairs via WifiLanTransport.pairWithOffer -> Revoke blocks access -> Offline banner',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const localDeviceId = 'mobile-local-host-1';
      const remoteClientId = 'remote-inbound-client';
      final dbPath = p.join(tempDir.path, 'local_host_inbound_e2e.sqlite');

      final container = ProviderContainer(
        overrides: [
          inventoryBootstrapConfigProvider.overrideWithValue(
            InventoryBootstrapConfig(
              dbPath: dbPath,
              signer: signer,
              databaseFactory: databaseFactoryFfiNoIsolate,
              clock: clock,
              deviceId: localDeviceId,
              backupDirectory: tempDir,
            ),
          ),
          syncRuntimeConfigProvider.overrideWithValue(
            SyncRuntimeConfig(
              advertiseHost: '127.0.0.1',
              bindAddress: InternetAddress.loopbackIPv4,
              bindPort: 0,
              enableUdpDiscovery: false,
              deviceDisplayName: 'Mobile Local Host',
            ),
          ),
        ],
      );

      addTearDown(() async {
        await tester.runAsync(() async {
          await container.read(syncControllerProvider.notifier).close();
          await container.read(inventoryControllerProvider.notifier).close();
        });
        container.dispose();
      });

      await tester.runAsync(() async {
        await container.read(inventoryControllerProvider.future);
        await container.read(syncControllerProvider.future);
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const InventoryOsApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Starts offline before host starts or any peer pairs.
      expect(find.text('Офлайн'), findsOneWidget);

      // Open Sync screen -> tap Show Pairing QR (starts real local LanSyncServer).
      await tester.tap(find.byKey(const Key('sync_banner_open_devices')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('show_pairing_qr_button')));
      await _pumpUntil(
        tester,
        () => find.byKey(const Key('pairing_qr_widget')).evaluate().isNotEmpty,
      );
      await tester.pump();

      final syncCtrl = container.read(syncControllerProvider.notifier);
      expect(syncCtrl.lanServer?.isRunning, isTrue);

      final qrSheet = tester.widget<PairingQrSheet>(find.byType(PairingQrSheet));
      expect(qrSheet.initialQrUri, startsWith('inventoryos://pair?'));

      // Real remote client decodes the QR URI and completes HTTP pairing against local LanSyncServer.
      QrPairingClientResult? pairResult;
      Object? pairErr;
      var pairDone = false;
      (() async {
        try {
          final remoteIdentity = await DeviceIdentity.generate(
            deviceId: remoteClientId,
            displayName: 'Remote Warehouse Tablet',
          );
          final offer = QrPairingOffer.decodeUri(qrSheet.initialQrUri);
          final paired = await WifiLanTransport.pairWithOffer(
            offer: offer,
            localIdentity: remoteIdentity,
            clock: clock,
          );

          // Verify paired remote client can perform an authenticated HTTP handshake.
          final clientTransport = WifiLanTransport(
            peer: paired.peer,
            pairingSession: paired.pairingSession,
          );
          try {
            final hs = await clientTransport.handshake(
              SyncHandshakeRequest(
                protocolVersion: 'sync-v1',
                deviceId: remoteClientId,
                authToken: paired.authToken,
                clientHlc: Hlc.initial(remoteClientId),
                lastKnownRevision: 0,
              ),
            );
            expect(hs.serverDeviceId, equals(localDeviceId));
          } finally {
            await clientTransport.close();
          }
          pairResult = paired;
        } catch (e) {
          pairErr = e;
        } finally {
          pairDone = true;
        }
      })();

      await _pumpUntil(tester, () => pairDone);
      expect(pairErr, isNull);
      expect(pairResult, isNotNull);

      // Dismiss PairingQrSheet -> SyncScreen refreshes and shows the inbound paired peer.
      Navigator.of(tester.element(find.byType(PairingQrSheet))).pop();
      await tester.pumpAndSettle();
      await _pumpUntil(
        tester,
        () => find
            .byKey(const Key('paired_peer_card_remote-inbound-client'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('paired_peer_card_remote-inbound-client')),
        findsOneWidget,
      );
      expect(find.text('Remote Warehouse Tablet'), findsOneWidget);

      // Tap Revoke Device on the inbound paired peer -> verify immediate revocation & HTTP rejection!
      await tester.tap(find.byKey(const Key('peer_revoke_remote-inbound-client')));
      await _pumpUntil(
        tester,
        () => syncCtrl.peerRegistry.isRevoked(remoteClientId),
      );
      await tester.pumpAndSettle();

      expect(
        syncCtrl.orchestrator.currentStatus.peers
            .where((p) => p.deviceId == remoteClientId)
            .every((p) => !p.isPaired),
        isTrue,
      );
      expect(
        find.byKey(const Key('peer_revoke_remote-inbound-client')),
        findsNothing,
      );

      // Revoked remote client MUST be rejected by local LanSyncServer on subsequent handshake.
      Object? revokedErr;
      var revokedCheckDone = false;
      (() async {
        final revokedTransport = WifiLanTransport(
          peer: pairResult!.peer,
          pairingSession: pairResult!.pairingSession,
        );
        try {
          await revokedTransport.handshake(
            SyncHandshakeRequest(
              protocolVersion: 'sync-v1',
              deviceId: remoteClientId,
              authToken: pairResult!.authToken,
              clientHlc: Hlc.initial(remoteClientId),
              lastKnownRevision: 0,
            ),
          );
        } catch (e) {
          revokedErr = e;
        } finally {
          await revokedTransport.close();
          revokedCheckDone = true;
        }
      })();

      await _pumpUntil(tester, () => revokedCheckDone);
      expect(revokedErr, isNotNull);

      // Stop local host -> navigate back to AppShell -> verify banner returns to Offline!
      await tester.tap(find.byKey(const Key('local_host_toggle')));
      await _pumpUntil(
        tester,
        () => !(syncCtrl.lanServer?.isRunning ?? false),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Офлайн'), findsOneWidget);
      expect(find.textContaining('Синхронізовано'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
