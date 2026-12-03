import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventory_core/inventory_core.dart' hide DeviceIdentity;
import 'package:inventory_enterprise/inventory_enterprise.dart';
import 'package:inventory_mobile_app/app/app.dart';
import 'package:inventory_mobile_app/app/l10n/app_locale.dart';
import 'package:inventory_mobile_app/app/modes/ui_mode.dart';
import 'package:inventory_mobile_app/app/theme/app_theme.dart';
import 'package:inventory_mobile_app/core/platform/ble_platform_adapter.dart';
import 'package:inventory_mobile_app/core/smartis/smartis_host_client.dart';
import 'package:inventory_mobile_app/features/smartis/smartis_screen.dart';
import 'package:inventory_mobile_app/features/sync/sync_screen.dart';
import 'package:inventory_mobile_app/state/inventory_controller.dart';
import 'package:inventory_mobile_app/state/pos_controller.dart';
import 'package:inventory_mobile_app/state/preferences_provider.dart';
import 'package:inventory_mobile_app/state/smartis_controller.dart';
import 'package:inventory_mobile_app/state/sync_controller.dart';
import 'package:inventory_sync/inventory_sync.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Directory _resolveMaterialFontsDir() {
  final envRoot = Platform.environment['FLUTTER_ROOT'];
  if (envRoot != null && envRoot.isNotEmpty) {
    final dir = Directory(
      p.join(envRoot, 'bin', 'cache', 'artifacts', 'material_fonts'),
    );
    if (dir.existsSync()) return dir;
  }

  var current = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 12; i++) {
    final candidate = Directory(
      p.join(current.path, 'bin', 'cache', 'artifacts', 'material_fonts'),
    );
    if (candidate.existsSync()) return candidate;
    final parent = current.parent;
    if (parent.path == current.path) break;
    current = parent;
  }

  throw StateError(
    'Unable to locate Flutter material_fonts directory. '
    'Run via ./tool/flutter.ps1 or set FLUTTER_ROOT.',
  );
}

Future<void> _loadFontFamily(String family, List<File> files) async {
  final existing = files.where((f) => f.existsSync()).toList(growable: false);
  if (existing.isEmpty) return;
  final loader = FontLoader(family);
  for (final file in existing) {
    final bytes = await file.readAsBytes();
    loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
}

Future<void> _loadRealFonts() async {
  final fontsDir = _resolveMaterialFontsDir();
  final materialIcons = File(p.join(fontsDir.path, 'materialicons-regular.otf'));
  final robotoRegular = File(p.join(fontsDir.path, 'roboto-regular.ttf'));
  final robotoMedium = File(p.join(fontsDir.path, 'roboto-medium.ttf'));
  final robotoBold = File(p.join(fontsDir.path, 'roboto-bold.ttf'));
  final robotoItalic = File(p.join(fontsDir.path, 'roboto-italic.ttf'));

  await _loadFontFamily('MaterialIcons', [materialIcons]);

  if (Platform.isWindows) {
    final winFonts = Platform.environment['WINDIR'] ?? r'C:\Windows';
    final winFontsDir = p.join(winFonts, 'Fonts');
    final segoeFiles = [
      File(p.join(winFontsDir, 'segoeui.ttf')),
      File(p.join(winFontsDir, 'segoeuib.ttf')),
      File(p.join(winFontsDir, 'seguisb.ttf')),
      File(p.join(winFontsDir, 'segoeuii.ttf')),
    ].where((f) => f.existsSync()).toList(growable: false);

    // Segoe UI includes full Cyrillic/Ukrainian, ₴ (U+20B4), and → (U+2192),
    // whereas Flutter's bundled test Roboto lacks ₴ and →.
    final uiFonts = segoeFiles.isNotEmpty
        ? segoeFiles
        : [robotoRegular, robotoMedium, robotoBold, robotoItalic];
    await _loadFontFamily('Roboto', uiFonts);
    await _loadFontFamily('FlutterTest', uiFonts);
    await _loadFontFamily('Segoe UI', uiFonts);

    final consola = File(p.join(winFontsDir, 'consola.ttf'));
    await _loadFontFamily('monospace', consola.existsSync() ? [consola] : uiFonts);
  } else {
    final linuxSystemFonts = [
      File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'),
      File('/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf'),
      File('/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf'),
      File('/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf'),
    ].where((f) => f.existsSync()).toList(growable: false);
    final uiFonts = linuxSystemFonts.isNotEmpty
        ? linuxSystemFonts
        : [robotoRegular, robotoMedium, robotoBold, robotoItalic];
    await _loadFontFamily('Roboto', uiFonts);
    await _loadFontFamily('FlutterTest', uiFonts);
    await _loadFontFamily('monospace', [uiFonts.first]);
  }
}

class _ScreenshotSyncController extends SyncController {
  _ScreenshotSyncController(this._state);

  final SyncUiState _state;

  @override
  Future<SyncUiState> build() async => _state;
}

class _ScreenshotSmartisController extends SmartisController {
  _ScreenshotSmartisController(this._state);

  final SmartisUiState _state;

  @override
  Future<SmartisUiState> build() async => _state;
}

Future<void> _captureBoundaryPng(
  WidgetTester tester,
  GlobalKey boundaryKey,
  File outputFile,
) async {
  await tester.pumpAndSettle();
  await tester.runAsync(() async {
    final boundary =
        boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2.0);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        throw StateError('Failed to encode PNG for ${outputFile.path}');
      }
      await outputFile.writeAsBytes(
        byteData.buffer.asUint8List(),
        flush: true,
      );
    } finally {
      image.dispose();
    }
  });
  expect(outputFile.existsSync(), isTrue);
  expect(outputFile.lengthSync(), greaterThan(8000));
}

Widget _standaloneApp({
  required ProviderContainer container,
  required GlobalKey boundaryKey,
  required Widget home,
  required ThemeMode themeMode,
  UiMode mode = UiMode.home,
}) {
  return UncontrolledProviderScope(
    container: container,
    child: RepaintBoundary(
      key: boundaryKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: AppLanguage.uk.locale,
        supportedLocales: [
          for (final lang in AppLanguage.values) lang.locale,
        ],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: AppTheme.buildLight(mode),
        darkTheme: AppTheme.buildDark(mode),
        themeMode: themeMode,
        home: home,
      ),
    ),
  );
}

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late String dbPath;
  late EnvelopeSigner signer;
  late FixedClock clock;
  late Directory screensDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadRealFonts();
    screensDir = Directory(
      p.normalize(
        p.join(Directory.current.path, '..', '..', 'docs', 'assets', 'screens'),
      ),
    );
    await screensDir.create(recursive: true);
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('inventoryos_shots_');
    dbPath = p.join(tempDir.path, 'inventoryos_shots.sqlite');
    signer = HmacSha256Signer(
      keyId: 'shots-key-v1',
      secret: 'inventoryos-shots-signing-secret-32-bytes-ok',
    );
    clock = FixedClock(DateTime.utc(2026, 12, 2, 14, 30, 0));
  });

  tearDown(() async {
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

  testWidgets('Capture 8 flagship Dark & Light screenshots', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(840, 1760);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final now = DateTime.utc(2026, 12, 2, 14, 28, 0);
    final smartisState = SmartisUiState(
      mode: SmartisConnectionMode.hostAi,
      hostName: 'Склад Сервер #1',
      hostDeviceId: 'host-kyiv-01',
      llmModelName: 'Qwen3-4B-Instruct',
      activeProposal: const SmartisProposalView(
        id: 'prop-receive-gll380',
        status: 'proposed',
        intent: 'receive_item',
        draftStatus: 'ready',
        language: 'uk',
        input: 'Прийняти 5 шт Bosch GLL 3-80 на Головний склад',
        explanation:
            'Оприбуткування 5 одиниць Bosch GLL 3-80 Лазерний рівень у вузол «Головний склад»',
        previewSummary:
            '+5 шт · Bosch GLL 3-80 Лазерний рівень → Головний склад',
        requiresConfirmation: true,
        isHighRisk: false,
        source: 'llm_gguf',
        expiresAt: '2026-12-02T14:45:00Z',
        createdAt: '2026-12-02T14:28:00Z',
        proposedBy: 'user-owner',
        command: <String, Object?>{
          'sku': 'BSH-GLL380',
          'name': 'Bosch GLL 3-80 Лазерний рівень',
          'quantity': 5,
          'nodeName': 'Головний склад',
        },
      ),
      proposals: const <SmartisProposalView>[
        SmartisProposalView(
          id: 'prop-receive-gll380',
          status: 'proposed',
          intent: 'receive_stock',
          draftStatus: 'ready',
          language: 'uk',
          input: 'Прийняти 5 шт Bosch GLL 3-80 на Головний склад',
          explanation:
              'Оприбуткування 5 одиниць Bosch GLL 3-80 Лазерний рівень у вузол «Головний склад»',
          previewSummary:
              '+5 шт · Bosch GLL 3-80 Лазерний рівень → Головний склад',
          requiresConfirmation: true,
          isHighRisk: false,
          source: 'llm_gguf',
          expiresAt: '2026-12-02T14:45:00Z',
          createdAt: '2026-12-02T14:28:00Z',
          proposedBy: 'user-owner',
        ),
        SmartisProposalView(
          id: 'prop-move-fluke',
          status: 'applied',
          intent: 'move_item',
          draftStatus: 'ready',
          language: 'uk',
          input: 'Перемістити Fluke 117 у Сервісна зона',
          explanation: 'Переміщено 3 шт Fluke 117 Мультиметр → Сервісна зона',
          previewSummary: '3 шт · Fluke 117 Мультиметр → Сервісна зона',
          requiresConfirmation: true,
          isHighRisk: false,
          source: 'deterministic_offline',
          expiresAt: '2026-12-02T14:10:00Z',
          createdAt: '2026-12-02T13:55:00Z',
          proposedBy: 'user-owner',
          approvedBy: 'user-owner',
        ),
      ],
      signals: const <SmartisSignalView>[
        SmartisSignalView(
          id: 'sig-low-stock-fluke',
          status: 'active',
          kind: 'reorderStock',
          severity: 'warning',
          dedupeKey: 'low-stock:FLK-117',
          reason: 'Fluke 117 Мультиметр: залишок 3 шт (мінімум 5 шт)',
          createdAt: '2026-12-02T14:15:00Z',
          updatedAt: '2026-12-02T14:15:00Z',
          suggestedCommand: 'Прийняти 4 шт Fluke 117 у Сервісна зона',
          fromRemoteHost: true,
        ),
        SmartisSignalView(
          id: 'sig-bucket-pending',
          status: 'active',
          kind: 'moveItem',
          severity: 'info',
          dedupeKey: 'bucket:pending',
          reason: '2 позиції в Кошику очікують розміщення на стелаж',
          createdAt: '2026-12-02T14:20:00Z',
          updatedAt: '2026-12-02T14:20:00Z',
          suggestedCommand: 'Перемістити Knipex Cobra на Стелаж A1',
          fromRemoteHost: true,
        ),
      ],
    );

    final syncState = SyncUiState(
      localDeviceId: 'dev-tablet-kyiv-01',
      localDisplayName: 'InventoryOS Основний',
      isHostRunning: true,
      isSyncing: false,
      hostPort: 8443,
      statusSnapshot: SyncStatusSnapshot(
        state: SyncConnectionState.synced,
        nearbyPeerCount: 2,
        wifiPeerCount: 2,
        blePeerCount: 1,
        activeTransport: SyncTransportKind.wifiLan,
        activePeerDeviceId: 'peer-terminal-02',
        lastSyncedAt: now,
        pendingConflictCount: 0,
        upgradedFromBleToWifi: true,
      ),
      pairedPeers: <PairedPeerUiEntry>[
        PairedPeerUiEntry(
          deviceId: 'peer-terminal-02',
          displayName: 'Склад Термінал #2',
          hasWifiLan: true,
          hasBle: true,
          isE2eeProtected: true,
          isRevoked: false,
          canSyncOutbound: true,
          upgradedFromBleToWifi: false,
          lastSyncedAt: now,
        ),
        PairedPeerUiEntry(
          deviceId: 'peer-pos-tablet-01',
          displayName: 'Каса ПРРО Tablet',
          hasWifiLan: true,
          hasBle: true,
          isE2eeProtected: true,
          isRevoked: false,
          canSyncOutbound: true,
          upgradedFromBleToWifi: true,
          lastSyncedAt: now.subtract(const Duration(minutes: 2)),
        ),
      ],
      nearbyPeers: const <OrchestratedPeer>[],
      e2eeSpaceIds: const <String>{'node-wh-main'},
      bleProfile: const BleRuntimeProfile(
        platformName: 'android',
        supportsCentralScan: true,
        supportsPeripheralAdvertise: true,
        supportsMultipeerWifiUpgrade: true,
        maxNegotiableMtu: 512,
      ),
    );

    final config = InventoryBootstrapConfig(
      dbPath: dbPath,
      signer: signer,
      databaseFactory: databaseFactoryFfiNoIsolate,
      clock: clock,
      deviceId: 'dev-tablet-kyiv-01',
      backupDirectory: tempDir,
    );

    final container = ProviderContainer(
      overrides: [
        inventoryBootstrapConfigProvider.overrideWithValue(config),
        syncControllerProvider.overrideWith(
          () => _ScreenshotSyncController(syncState),
        ),
        smartisControllerProvider.overrideWith(
          () => _ScreenshotSmartisController(smartisState),
        ),
      ],
    );
    addTearDown(() async {
      await tester.runAsync(() async {
        await container.read(inventoryControllerProvider.notifier).close();
      });
      container.dispose();
    });

    // Seed real SQLite inventory, nodes, bucket items & tasks
    late StorageNode mainWh;
    late Item boschItem;
    late Item flukeItem;
    late Item dewaltItem;

    await tester.runAsync(() async {
      await container.read(inventoryControllerProvider.future);
      await container.read(syncControllerProvider.future);
      await container.read(smartisControllerProvider.future);
      final inv = container.read(inventoryControllerProvider.notifier);

      mainWh = await inv.createNode(
        name: 'Головний склад',
        kind: NodeKind.warehouse,
        assignCodeValue: 'QR-WH-01',
      );
      final shelfA1 = await inv.createNode(
        name: 'Стелаж A1',
        kind: NodeKind.shelf,
        parentId: mainWh.id,
        assignCodeValue: 'QR-SH-A1',
      );
      final serviceZone = await inv.createNode(
        name: 'Сервісна зона',
        kind: NodeKind.room,
        parentId: mainWh.id,
      );

      await inv.receiveNewOrExistingStock(
        sku: 'MAK-DHP486',
        name: 'Makita DHP486 Перфоратор',
        nodeId: shelfA1.id,
        quantity: 4,
        defaultPriceMinor: 1245000,
        currency: 'UAH',
      );
      boschItem = await inv.receiveNewOrExistingStock(
        sku: 'BSH-GLL380',
        name: 'Bosch GLL 3-80 Лазерний рівень',
        nodeId: shelfA1.id,
        quantity: 6,
        defaultPriceMinor: 1890000,
        currency: 'UAH',
      );
      dewaltItem = await inv.receiveNewOrExistingStock(
        sku: 'DWT-DCF887',
        name: 'DeWalt DCF887 Гайковерт',
        nodeId: mainWh.id,
        quantity: 5,
        defaultPriceMinor: 985000,
        currency: 'UAH',
      );
      flukeItem = await inv.receiveNewOrExistingStock(
        sku: 'FLK-117',
        name: 'Fluke 117 Мультиметр',
        nodeId: serviceZone.id,
        quantity: 3,
        defaultPriceMinor: 1120000,
        currency: 'UAH',
      );

      // 2 items in Bucket
      await inv.quickCaptureToBucket(
        title: 'Knipex Cobra Кліщі 250мм',
        sku: 'KNP-8701',
        quantity: 2,
        defaultPriceMinor: 185000,
        currency: 'UAH',
      );
      await inv.quickCaptureToBucket(
        title: 'Wera Kraftform Набір викруток',
        sku: 'WER-0500',
        quantity: 1,
        defaultPriceMinor: 265000,
        currency: 'UAH',
      );

      // 2 open operational tasks
      final taskCtx = RequestContext(
        actorId: inv.activeActorId,
        deviceId: inv.deviceId,
      );
      await inv.engine.createTask(
        ctx: taskCtx,
        kind: TaskKind.manualReview,
        severity: TaskSeverity.info,
        title: 'Розмістити Knipex Cobra на Стелаж A1',
        description: 'Позиція у Кошику очікує розміщення',
        relatedNodeId: shelfA1.id,
      );
      await inv.engine.createTask(
        ctx: taskCtx,
        kind: TaskKind.countDiscrepancy,
        severity: TaskSeverity.warning,
        title: 'Перерахунок Fluke 117 у Сервісній зоні',
        description: 'Залишок 3 шт нижче мінімуму 5 шт',
        relatedItemId: flukeItem.id,
        relatedNodeId: serviceZone.id,
      );
      await inv.refresh();
    });

    // 1. HOME (Dark & Light)
    final homeKey = GlobalKey();
    container.read(languageProvider.notifier).setLanguage(AppLanguage.uk);
    container.read(currencyProvider.notifier).setCurrency(AppCurrency.uah);
    container.read(uiModeProvider.notifier).setMode(UiMode.home);
    container.read(themeModeProvider.notifier).setThemeMode(ThemeMode.dark);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: homeKey,
          child: const InventoryOsApp(),
        ),
      ),
    );
    await _captureBoundaryPng(
      tester,
      homeKey,
      File(p.join(screensDir.path, 'home-dark.png')),
    );

    container.read(themeModeProvider.notifier).setThemeMode(ThemeMode.light);
    await _captureBoundaryPng(
      tester,
      homeKey,
      File(p.join(screensDir.path, 'home-light.png')),
    );

    // 2. POS (Dark & Light)
    await tester.runAsync(() async {
      final pos = container.read(posControllerProvider.notifier);
      pos.setPrroOnline(true);
      await pos.openShift(
        warehouseNodeId: mainWh.id,
        openingCashMinor: 150000, // 1 500.00 UAH
        currency: 'UAH',
      );
      pos.addToCart(
        itemId: boschItem.id,
        nodeId: mainWh.id,
        label: 'Bosch GLL 3-80 Лазерний рівень',
        sku: 'BSH-GLL380',
        unitPriceMinor: 1890000,
        quantity: 1,
      );
      pos.addToCart(
        itemId: dewaltItem.id,
        nodeId: mainWh.id,
        label: 'DeWalt DCF887 Гайковерт',
        sku: 'DWT-DCF887',
        unitPriceMinor: 985000,
        quantity: 2,
      );
      pos.addToCart(
        itemId: flukeItem.id,
        nodeId: mainWh.id,
        label: 'Fluke 117 Мультиметр',
        sku: 'FLK-117',
        unitPriceMinor: 1120000,
        quantity: 1,
      );
      pos.setOrderDiscount(
        PosDiscount.percentBps(500, reason: 'Партнерська знижка 5%'),
      );
    });

    container.read(uiModeProvider.notifier).setMode(UiMode.pos);
    container.read(themeModeProvider.notifier).setThemeMode(ThemeMode.dark);
    await tester.pumpAndSettle();
    // Scroll down so cart, discount/VAT summary, and 2-tap checkout CTA are all framed
    await tester.drag(find.byType(ListView).first, const Offset(0, -340));
    await _captureBoundaryPng(
      tester,
      homeKey,
      File(p.join(screensDir.path, 'pos-dark.png')),
    );

    container.read(themeModeProvider.notifier).setThemeMode(ThemeMode.light);
    await _captureBoundaryPng(
      tester,
      homeKey,
      File(p.join(screensDir.path, 'pos-light.png')),
    );

    // 3. SMARTIS (Dark & Light)
    final smartisKeyDark = GlobalKey();
    await tester.pumpWidget(
      _standaloneApp(
        container: container,
        boundaryKey: smartisKeyDark,
        home: const SmartisScreen(),
        themeMode: ThemeMode.dark,
        mode: UiMode.manager,
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).first, const Offset(0, -260));
    await _captureBoundaryPng(
      tester,
      smartisKeyDark,
      File(p.join(screensDir.path, 'smartis-dark.png')),
    );

    final smartisKeyLight = GlobalKey();
    await tester.pumpWidget(
      _standaloneApp(
        container: container,
        boundaryKey: smartisKeyLight,
        home: const SmartisScreen(),
        themeMode: ThemeMode.light,
        mode: UiMode.manager,
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).first, const Offset(0, -260));
    await _captureBoundaryPng(
      tester,
      smartisKeyLight,
      File(p.join(screensDir.path, 'smartis-light.png')),
    );

    // 4. SYNC (Dark & Light)
    final syncKeyDark = GlobalKey();
    await tester.pumpWidget(
      _standaloneApp(
        container: container,
        boundaryKey: syncKeyDark,
        home: const SyncScreen(),
        themeMode: ThemeMode.dark,
        mode: UiMode.warehouse,
      ),
    );
    await _captureBoundaryPng(
      tester,
      syncKeyDark,
      File(p.join(screensDir.path, 'sync-dark.png')),
    );

    final syncKeyLight = GlobalKey();
    await tester.pumpWidget(
      _standaloneApp(
        container: container,
        boundaryKey: syncKeyLight,
        home: const SyncScreen(),
        themeMode: ThemeMode.light,
        mode: UiMode.warehouse,
      ),
    );
    await _captureBoundaryPng(
      tester,
      syncKeyLight,
      File(p.join(screensDir.path, 'sync-light.png')),
    );

    // Cleanly unmount before teardown
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
