import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:inventory_core/inventory_core.dart' hide DeviceIdentity;
import 'package:inventory_mobile_app/app/app.dart';
import 'package:inventory_mobile_app/core/platform/ocr_service.dart';
import 'package:inventory_mobile_app/state/inventory_controller.dart';
import 'package:inventory_mobile_app/state/smartis_controller.dart';
import 'package:inventory_mobile_app/state/sync_controller.dart';
import 'package:inventory_storage/inventory_storage.dart';
import 'package:inventory_sync/inventory_sync.dart';
import 'package:local_host/local_host.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 12),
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

void _expectNoRawInternalsInUi(
  WidgetTester tester, {
  int? serverPort,
  String? secretToken,
}) {
  final allText = _collectVisibleText(tester, find.byType(Scaffold).last);
  expect(allText, isNot(contains('http://')));
  expect(allText, isNot(contains('https://')));
  expect(allText, isNot(contains('ws://')));
  expect(allText, isNot(contains('127.0.0.1')));
  expect(allText, isNot(contains('localhost')));
  expect(allText, isNot(contains('Bearer ')));
  if (serverPort != null) {
    expect(allText, isNot(contains(':$serverPort')));
  }
  if (secretToken != null && secretToken.isNotEmpty) {
    expect(allText, isNot(contains(secretToken)));
  }
}

class _DeterministicTestOcrService extends OcrCaptureService {
  _DeterministicTestOcrService(this.recognizedText);

  final String recognizedText;

  @override
  Future<OcrCaptureResult?> captureAndRecognize({
    ImageSource source = ImageSource.gallery,
  }) async {
    return OcrCaptureResult(
      recognizedText: recognizedText,
      lines: [recognizedText],
      usedDesktopFallback: false,
      imagePath: 'test_ocr_label.png',
    );
  }
}

Future<({
  String hostDbPath,
  String mobileDbPath,
  String ownerId,
  String warehouseId,
  String shelfBId,
  String laserItemId,
})> _createSharedGenesisDbPair({
  required Directory tempDir,
  required EnvelopeSigner signer,
  required FixedClock clock,
  required String hostDeviceId,
  required String mobileDeviceId,
  bool includeLowStockItems = false,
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
  const shelfBId = 'node-shelf-b';
  const laserTypeId = 'type-laser-level';
  const laserItemId = 'item-laser-1';

  try {
    final boot = InventoryEngine(
      eventStore: storage,
      signer: signer,
      clock: clock,
      securityMode: SecurityMode.bootstrap,
      localDeviceId: hostDeviceId,
    );
    final bCtx = RequestContext(deviceId: hostDeviceId);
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
      localDeviceId: hostDeviceId,
    );
    await engine.rebuildFromStore();

    final ctx = RequestContext(actorId: ownerId, deviceId: hostDeviceId);
    await engine.registerDevice(
      ctx: ctx,
      deviceId: hostDeviceId,
      name: 'SMARTIS Local Host',
      kind: DeviceKind.desktop,
      publicKey: 'pub-$hostDeviceId',
      capabilities: const <String>['wifi_lan', 'smartis_cp1', 'offline_sqlite'],
      boundUserId: ownerId,
    );
    await engine.registerDevice(
      ctx: ctx,
      deviceId: mobileDeviceId,
      name: 'Mobile Client',
      kind: DeviceKind.mobilePos,
      publicKey: 'pub-$mobileDeviceId',
      capabilities: const <String>['scan', 'pos', 'wifi_lan'],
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
      name: 'Shelf B',
      kind: NodeKind.shelf,
      parentId: warehouseId,
      explicitId: shelfBId,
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
      label: 'Precision Laser Level',
      quantity: 1,
      explicitId: laserItemId,
    );
    await engine.placeItem(
      ctx: ctx,
      itemId: laserItemId,
      nodeId: warehouseId,
      quantity: 1,
    );

    if (includeLowStockItems) {
      final cableType = await engine.createItemType(
        ctx: ctx,
        sku: 'CABLE-USB-C',
        name: 'USB-C Sensor Cable',
        trackingMode: TrackingMode.bulk,
        unit: 'pcs',
        metadata: const <String, Object?>{'minQuantity': 5},
        explicitId: 'type-cable-usbc',
      );
      final cableItem = await engine.createItem(
        ctx: ctx,
        typeId: cableType.id,
        label: 'USB-C Sensor Cable',
        quantity: 1,
        explicitId: 'item-cable-1',
      );
      await engine.placeItem(
        ctx: ctx,
        itemId: cableItem.id,
        nodeId: warehouseId,
        quantity: 1,
      );

      final sensorType = await engine.createItemType(
        ctx: ctx,
        sku: 'TEMP-SENS-01',
        name: 'Thermal Probe Sensor',
        trackingMode: TrackingMode.bulk,
        unit: 'pcs',
        metadata: const <String, Object?>{'minQuantity': 10},
        explicitId: 'type-temp-sensor',
      );
      final sensorItem = await engine.createItem(
        ctx: ctx,
        typeId: sensorType.id,
        label: 'Thermal Probe Sensor',
        quantity: 1,
        explicitId: 'item-sensor-1',
      );
      await engine.placeItem(
        ctx: ctx,
        itemId: sensorItem.id,
        nodeId: shelfBId,
        quantity: 1,
      );
    }
  } finally {
    await storage.close();
  }

  final hostDbPath = p.join(tempDir.path, 'host.sqlite');
  final mobileDbPath = p.join(tempDir.path, 'mobile.sqlite');
  await File(genesisPath).copy(hostDbPath);
  await File(genesisPath).copy(mobileDbPath);

  return (
    hostDbPath: hostDbPath,
    mobileDbPath: mobileDbPath,
    ownerId: ownerId,
    warehouseId: warehouseId,
    shelfBId: shelfBId,
    laserItemId: laserItemId,
  );
}

double _qtyAtNode(
  InventoryEngine engine,
  String actorId,
  String deviceId,
  String itemId,
  String nodeId,
) {
  final rows = engine.listCurrentInventory(
    RequestContext(actorId: actorId, deviceId: deviceId),
  );
  final match = rows
      .where((r) => r.item.id == itemId && r.node.id == nodeId)
      .firstOrNull;
  return match?.placement.quantity ?? 0;
}

final class _LiveSmartisHostHarness {
  _LiveSmartisHostHarness({
    required this.storage,
    required this.engine,
    required this.server,
    required this.llmClient,
    required this.mockLlmServer,
    required this.getLlmCallCount,
  });

  final SqliteInventoryStorage storage;
  final InventoryEngine engine;
  final SmartisHostServer server;
  final SmartisLlmClient llmClient;
  final HttpServer mockLlmServer;
  final int Function() getLlmCallCount;

  Future<void> stopHostOnly() async {
    if (server.isRunning) {
      await server.close();
    }
  }

  Future<void> dispose() async {
    await stopHostOnly();
    await mockLlmServer.close(force: true);
    await storage.close();
  }
}

Future<_LiveSmartisHostHarness> _startRealSmartisHostWithQwen3Mock({
  required Directory tempDir,
  required String dbPath,
  required String hostDeviceId,
  required EnvelopeSigner signer,
  required FixedClock clock,
  required String laserItemId,
  required String warehouseId,
}) async {
  var llmCalls = 0;
  final mockLlm = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  mockLlm.listen((HttpRequest req) async {
    if (req.method == 'POST' && req.uri.path == '/v1/chat/completions') {
      llmCalls++;
      await utf8.decoder.bind(req).join();
      final qwen3Content = '<think>'
          'User asks in Ukrainian to add 4 Precision Laser Level units to Main Warehouse. '
          'Mapping to CP1 receive_item with itemId=$laserItemId, nodeId=$warehouseId, quantity=4.'
          '</think>\n'
          '${jsonEncode(<String, Object?>{
            'action': 'propose',
            'intent': 'receive_item',
            'language': 'uk',
            'explanation': 'Приймання 4 шт Precision Laser Level у Main Warehouse',
            'requires_confirmation': true,
            'command': <String, Object?>{
              'itemId': laserItemId,
              'nodeId': warehouseId,
              'quantity': 4,
            },
          })}';
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(<String, Object?>{
          'id': 'chatcmpl-smartis-test-$llmCalls',
          'object': 'chat.completion',
          'model': 'smartis-qwen3-4b-cp1',
          'choices': <Object?>[
            <String, Object?>{
              'index': 0,
              'message': <String, Object?>{
                'role': 'assistant',
                'content': qwen3Content,
              },
              'finish_reason': 'stop',
            },
          ],
        }));
      await req.response.close();
      return;
    }
    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  });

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
    localDeviceId: hostDeviceId,
  );
  await engine.rebuildFromStore();

  final proposalStore = FileSmartisProposalStore(
    File(p.join(tempDir.path, 'host_proposals.json')),
  );
  final lifecycle = SmartisProposalLifecycle(
    store: proposalStore,
    engine: engine,
    interpreter: DeterministicSmartisInterpreter(),
  );
  final llmClient = SmartisLlmClient(
    config: SmartisLlmConfig(
      baseUrl: Uri.parse('http://127.0.0.1:${mockLlm.port}'),
      modelName: 'smartis-qwen3-4b-cp1',
      timeout: const Duration(seconds: 5),
    ),
  );
  final smartisService = SmartisHostService(
    engine: engine,
    proposalLifecycle: lifecycle,
    llmClient: llmClient,
  );

  final fallbackAuth = InMemoryDeviceAuthProvider();
  final peerRegistry = PairedPeerRegistry(fallbackAuthProvider: fallbackAuth);
  final identity = await DeviceIdentity.generate(
    deviceId: hostDeviceId,
    displayName: 'SMARTIS Host AI',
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
    deviceId: hostDeviceId,
  );
  final server = SmartisHostServer(
    syncEngine: syncEngine,
    peerRegistry: peerRegistry,
    pairingManager: pairingManager,
    smartisService: smartisService,
    e2eeKeyRing: E2eeSpaceKeyRing(),
    hostName: 'SMARTIS Host AI',
    advertiseHost: '127.0.0.1',
  );
  await server.start(
    bindAddress: InternetAddress.loopbackIPv4,
    bindPort: 0,
  );

  return _LiveSmartisHostHarness(
    storage: storage,
    engine: engine,
    server: server,
    llmClient: llmClient,
    mockLlmServer: mockLlm,
    getLlmCallCount: () => llmCalls,
  );
}

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late EnvelopeSigner signer;
  late FixedClock clock;
  HttpOverrides? previousHttpOverrides;

  setUp(() async {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    tempDir = await Directory.systemTemp.createTemp('inventoryos_smartis_ui_');
    signer = HmacSha256Signer(
      keyId: 'p3-smartis-key-v1',
      secret: 'inventoryos-phase3-smartis-e2e-secret',
    );
    clock = FixedClock(DateTime.utc(2026, 6, 15, 10, 0, 0));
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
    'Test 1 (100% Offline Mobile Fast-Path): OCR pre-fill -> UK/EN/RU proposal preview without DB mutation -> Confirm commits to SQLite -> Advisor signals + Resolve/Dismiss',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const hostDeviceId = 'smartis-host-offline-ref';
      const mobileDeviceId = 'mobile-smartis-offline-1';

      late ({
        String hostDbPath,
        String mobileDbPath,
        String ownerId,
        String warehouseId,
        String shelfBId,
        String laserItemId,
      }) genesis;

      await tester.runAsync(() async {
        genesis = await _createSharedGenesisDbPair(
          tempDir: tempDir,
          signer: signer,
          clock: clock,
          hostDeviceId: hostDeviceId,
          mobileDeviceId: mobileDeviceId,
          includeLowStockItems: true,
        );
      });

      const ocrUkCommand = 'прийми 5 Precision Laser Level в Main Warehouse';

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
              deviceDisplayName: 'Mobile Offline Client',
            ),
          ),
          ocrCaptureServiceProvider.overrideWithValue(
            _DeterministicTestOcrService(ocrUkCommand),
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
        await container.read(smartisControllerProvider.future);
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const InventoryOsApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Open SMARTIS Assistant screen from AppBar.
      await tester.tap(find.byKey(const Key('open_smartis_button')));
      await tester.pumpAndSettle();

      // Verify Offline Parser status pill & calm UX (no raw URLs/IPs/tokens).
      final statusPill = find.byKey(const Key('smartis_status_pill'));
      expect(statusPill, findsOneWidget);
      expect(_collectVisibleText(tester, statusPill), contains('Офлайн-парсер'));
      _expectNoRawInternalsInUi(tester);

      final invNotifier = container.read(inventoryControllerProvider.notifier);
      expect(
        _qtyAtNode(
          invNotifier.engine,
          genesis.ownerId,
          mobileDeviceId,
          genesis.laserItemId,
          genesis.warehouseId,
        ),
        1.0,
      );

      // 1. OCR-to-SMARTIS pre-fill works cleanly.
      await tester.tap(find.byKey(const Key('smartis_ocr_button')));
      await _pumpUntil(
        tester,
        () {
          final tf = tester.widget<TextField>(
            find.byKey(const Key('smartis_command_input')),
          );
          return tf.controller?.text == ocrUkCommand;
        },
      );

      // 2. Submit UK command -> Proposal Preview Card appears AND real SQLite DB is NOT mutated yet.
      await tester.tap(find.byKey(const Key('smartis_interpret_button')));
      await _pumpUntil(
        tester,
        () => find
            .byKey(const Key('smartis_proposal_preview_card'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('smartis_confirm_proposal_button')),
        findsOneWidget,
      );
      expect(
        _qtyAtNode(
          invNotifier.engine,
          genesis.ownerId,
          mobileDeviceId,
          genesis.laserItemId,
          genesis.warehouseId,
        ),
        1.0,
        reason: 'AI Doctrine: DB must NOT mutate before explicit Confirm',
      );

      // 3. Tap Confirm -> item quantity committed to real SQLite (1 + 5 = 6).
      await tester.tap(find.byKey(const Key('smartis_confirm_proposal_button')));
      await _pumpUntil(
        tester,
        () =>
            _qtyAtNode(
              invNotifier.engine,
              genesis.ownerId,
              mobileDeviceId,
              genesis.laserItemId,
              genesis.warehouseId,
            ) ==
            6.0,
      );
      await tester.pumpAndSettle();

      // 4. EN offline command: move 2 units to Shelf B -> verify zero mutation until Confirm.
      await tester.enterText(
        find.byKey(const Key('smartis_command_input')),
        'move 2 Precision Laser Level from Main Warehouse to Shelf B',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('smartis_interpret_button')));
      await _pumpUntil(
        tester,
        () => find
            .byKey(const Key('smartis_confirm_proposal_button'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.pumpAndSettle();

      expect(
        _qtyAtNode(
          invNotifier.engine,
          genesis.ownerId,
          mobileDeviceId,
          genesis.laserItemId,
          genesis.shelfBId,
        ),
        0.0,
      );

      await tester.tap(find.byKey(const Key('smartis_confirm_proposal_button')));
      await _pumpUntil(
        tester,
        () =>
            _qtyAtNode(
              invNotifier.engine,
              genesis.ownerId,
              mobileDeviceId,
              genesis.laserItemId,
              genesis.shelfBId,
            ) ==
            2.0,
      );
      expect(
        _qtyAtNode(
          invNotifier.engine,
          genesis.ownerId,
          mobileDeviceId,
          genesis.laserItemId,
          genesis.warehouseId,
        ),
        4.0,
      );

      // 5. RU offline command: create shelf "Полка C1" -> preview only, then confirm commits to SQLite.
      await tester.enterText(
        find.byKey(const Key('smartis_command_input')),
        'создай полку Полка C1',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('smartis_interpret_button')));
      await _pumpUntil(
        tester,
        () => find
            .byKey(const Key('smartis_confirm_proposal_button'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.pumpAndSettle();

      expect(
        invNotifier.engine.state.nodes.values.any((n) => n.name == 'Полка C1'),
        isFalse,
      );

      await tester.tap(find.byKey(const Key('smartis_confirm_proposal_button')));
      await _pumpUntil(
        tester,
        () => invNotifier.engine.state.nodes.values
            .any((n) => n.name == 'Полка C1'),
      );
      await tester.pumpAndSettle();

      // 6. Switch to Signals Inbox -> tap Run Advisor -> verify low-stock signals appear.
      await tester.tap(find.text('Сигнали'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('smartis_run_advisor_button')));
      await _pumpUntil(
        tester,
        () =>
            (container.read(smartisControllerProvider).valueOrNull?.activeSignalCount ??
                0) >=
            2,
      );
      await tester.pumpAndSettle();

      final activeSignals = container
          .read(smartisControllerProvider)
          .valueOrNull!
          .signals
          .where((s) => s.isActive)
          .toList(growable: false);
      expect(activeSignals.length, greaterThanOrEqualTo(2));

      final signalToResolve = activeSignals[0];
      final signalToDismiss = activeSignals[1];

      expect(
        find.byKey(Key('smartis_signal_card_${signalToResolve.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(Key('smartis_signal_card_${signalToDismiss.id}')),
        findsOneWidget,
      );

      // 7. Resolve first signal -> persisted to SQLite & shown in Resolved filter.
      final resolveBtn =
          find.byKey(Key('smartis_signal_resolve_${signalToResolve.id}'));
      await tester.ensureVisible(resolveBtn);
      await tester.tap(resolveBtn);
      await _pumpUntil(
        tester,
        () =>
            invNotifier.engine.state.smartisSignals[signalToResolve.id]
                ?['status'] ==
            'resolved',
      );
      await tester.pumpAndSettle();

      // 8. Dismiss second signal -> persisted to SQLite & shown in Dismissed filter.
      final dismissBtn =
          find.byKey(Key('smartis_signal_dismiss_${signalToDismiss.id}'));
      await tester.ensureVisible(dismissBtn);
      await tester.tap(dismissBtn);
      await _pumpUntil(
        tester,
        () =>
            invNotifier.engine.state.smartisSignals[signalToDismiss.id]
                ?['status'] ==
            'dismissed',
      );
      await tester.pumpAndSettle();

      // Verify filter tabs display Resolved and Dismissed signals cleanly.
      await tester.tap(find.byKey(const Key('smartis_signal_filter_resolved')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(Key('smartis_signal_card_${signalToResolve.id}')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('smartis_signal_filter_dismissed')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(Key('smartis_signal_card_${signalToDismiss.id}')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Test 2 (Live Connected SmartisHostServer + Simulated Qwen3 LLM): QR pair -> SMARTIS Host (AI) pill -> Qwen3 <think> stripped -> Proposal Preview -> Confirm executes on real SQLite -> Stop Host -> seamless fail-open to offline parser',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const hostDeviceId = 'smartis-host-live-1';
      const mobileDeviceId = 'mobile-smartis-live-1';

      late ({
        String hostDbPath,
        String mobileDbPath,
        String ownerId,
        String warehouseId,
        String shelfBId,
        String laserItemId,
      }) genesis;
      late _LiveSmartisHostHarness liveHost;
      late QrPairingOffer qrOffer;

      await tester.runAsync(() async {
        genesis = await _createSharedGenesisDbPair(
          tempDir: tempDir,
          signer: signer,
          clock: clock,
          hostDeviceId: hostDeviceId,
          mobileDeviceId: mobileDeviceId,
        );
        liveHost = await _startRealSmartisHostWithQwen3Mock(
          tempDir: tempDir,
          dbPath: genesis.hostDbPath,
          hostDeviceId: hostDeviceId,
          signer: signer,
          clock: clock,
          laserItemId: genesis.laserItemId,
          warehouseId: genesis.warehouseId,
        );
        qrOffer = await liveHost.server.createPairingOffer(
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
              deviceDisplayName: 'Mobile Live Client',
            ),
          ),
        ],
      );

      addTearDown(() async {
        await tester.runAsync(() async {
          await container.read(syncControllerProvider.notifier).close();
          await container.read(inventoryControllerProvider.notifier).close();
          await liveHost.dispose();
        });
        container.dispose();
      });

      await tester.runAsync(() async {
        await container.read(inventoryControllerProvider.future);
        await container.read(syncControllerProvider.future);
        await container.read(smartisControllerProvider.future);
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const InventoryOsApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Open SMARTIS screen.
      await tester.tap(find.byKey(const Key('open_smartis_button')));
      await tester.pumpAndSettle();

      final statusPill = find.byKey(const Key('smartis_status_pill'));
      expect(_collectVisibleText(tester, statusPill), contains('Офлайн-парсер'));

      // 1. Pair via QR with REAL SmartisHostServer on 127.0.0.1:<port>.
      await tester.tap(find.byKey(const Key('smartis_pair_host_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('scanner_manual_input')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('scanner_manual_input')),
        qrOffer.encodeUri(),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('scanner_resolve_button')));

      // Wait for QR pairing + /v1/host/status probe to switch Status Pill to "SMARTIS Host (AI)".
      await _pumpUntil(
        tester,
        () =>
            container.read(smartisControllerProvider).valueOrNull?.mode ==
            SmartisConnectionMode.hostAi,
      );
      await tester.pumpAndSettle();

      expect(
        _collectVisibleText(tester, statusPill),
        contains('SMARTIS Host (AI)'),
      );
      final pairedToken = container
          .read(syncControllerProvider.notifier)
          .activeHttpHostEndpoints
          .first
          .authToken;
      _expectNoRawInternalsInUi(
        tester,
        serverPort: liveHost.server.port,
        secretToken: pairedToken,
      );

      // 2. Submit natural-language command -> real SmartisHostServer calls simulated Qwen3 llama-server
      // returning <think>...</think>{...} JSON -> Proposal Preview Card appears, NO SQLite mutation yet!
      await tester.enterText(
        find.byKey(const Key('smartis_command_input')),
        'додай 4 лазерних рівні на головний склад',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('smartis_interpret_button')));

      await _pumpUntil(
        tester,
        () => find
            .byKey(const Key('smartis_proposal_preview_card'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.pumpAndSettle();

      expect(liveHost.getLlmCallCount(), 1);
      final summaryText = _collectVisibleText(
        tester,
        find.byKey(const Key('smartis_proposal_preview_card')),
      );
      expect(summaryText, isNot(contains('<think>')));
      expect(summaryText, contains('Локальний AI (Host)'));
      expect(
        find.byKey(const Key('smartis_confirm_proposal_button')),
        findsOneWidget,
      );

      // Verify ZERO SQLite mutation on both Host and Mobile before explicit Confirm!
      expect(
        _qtyAtNode(
          liveHost.engine,
          genesis.ownerId,
          hostDeviceId,
          genesis.laserItemId,
          genesis.warehouseId,
        ),
        1.0,
      );

      // 3. Tap Confirm -> executes cleanly on real Host SQLite (1 + 4 = 5) and syncs to Mobile SQLite!
      await tester.tap(find.byKey(const Key('smartis_confirm_proposal_button')));
      await _pumpUntil(
        tester,
        () =>
            _qtyAtNode(
              liveHost.engine,
              genesis.ownerId,
              hostDeviceId,
              genesis.laserItemId,
              genesis.warehouseId,
            ) ==
            5.0,
      );
      final invNotifier = container.read(inventoryControllerProvider.notifier);
      await _pumpUntil(
        tester,
        () =>
            _qtyAtNode(
              invNotifier.engine,
              genesis.ownerId,
              mobileDeviceId,
              genesis.laserItemId,
              genesis.warehouseId,
            ) ==
            5.0,
      );
      await tester.pumpAndSettle();

      // 4. Stop REAL SmartisHostServer -> submit another command -> seamless fail-open to offline parser!
      await tester.runAsync(() => liveHost.stopHostOnly());

      await tester.enterText(
        find.byKey(const Key('smartis_command_input')),
        'прийми 2 Precision Laser Level в Main Warehouse',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('smartis_interpret_button')));

      await _pumpUntil(
        tester,
        () =>
            container.read(smartisControllerProvider).valueOrNull?.mode ==
                SmartisConnectionMode.offlineLocal &&
            find
                .byKey(const Key('smartis_confirm_proposal_button'))
                .evaluate()
                .isNotEmpty,
      );
      await tester.pumpAndSettle();

      expect(
        _collectVisibleText(tester, statusPill),
        contains('Офлайн-парсер'),
      );
      expect(
        container
            .read(smartisControllerProvider)
            .valueOrNull
            ?.failedOpenFromHost,
        isTrue,
      );

      // Confirm offline fail-open proposal -> commits cleanly to local SQLite (5 + 2 = 7).
      await tester.tap(find.byKey(const Key('smartis_confirm_proposal_button')));
      await _pumpUntil(
        tester,
        () =>
            _qtyAtNode(
              invNotifier.engine,
              genesis.ownerId,
              mobileDeviceId,
              genesis.laserItemId,
              genesis.warehouseId,
            ) ==
            7.0,
      );
    },
  );
}
