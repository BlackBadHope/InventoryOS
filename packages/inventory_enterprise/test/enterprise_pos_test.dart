import 'dart:convert';
import 'dart:io';

import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_enterprise/inventory_enterprise.dart';
import 'package:inventory_storage/inventory_storage.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final class _EnterpriseFixture {
  final Directory tempDir;
  final String dbPath;
  final SqliteInventoryStorage storage;
  final HmacSha256Signer signer;
  final FixedClock clock;
  final SequentialIdGenerator ids;
  final InventoryEngine engine;
  final String adminId;
  final String managerId;
  final String cashierId;
  final String viewerId;
  final String suspendedAdminId;
  final StorageNode shopNode;
  final StorageNode quarantineNode;
  final ItemType coffeeType;
  final Item coffeeItem;

  _EnterpriseFixture({
    required this.tempDir,
    required this.dbPath,
    required this.storage,
    required this.signer,
    required this.clock,
    required this.ids,
    required this.engine,
    required this.adminId,
    required this.managerId,
    required this.cashierId,
    required this.viewerId,
    required this.suspendedAdminId,
    required this.shopNode,
    required this.quarantineNode,
    required this.coffeeType,
    required this.coffeeItem,
  });

  RequestContext ctx(String actorId, {String deviceId = 'pos-handheld-1'}) =>
      RequestContext(actorId: actorId, deviceId: deviceId);

  Future<void> dispose() async {
    await storage.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }

  static Future<_EnterpriseFixture> create() async {
    final tempDir = Directory.systemTemp.createTempSync('inv_ent_test_');
    final dbPath = p.join(tempDir.path, 'enterprise.sqlite');
    final signer = HmacSha256Signer(
      keyId: 'ent-test-key-v1',
      secret: 'inventoryos-enterprise-phase4-secret-key-2026',
    );
    final clock = FixedClock(DateTime.utc(2026, 12, 2, 10, 0, 0));
    final ids = SequentialIdGenerator();
    final storage = await SqliteInventoryStorage.open(
      path: dbPath,
      verifier: signer,
    );

    final boot = InventoryEngine(
      eventStore: storage.eventStore,
      signer: signer,
      clock: clock,
      ids: ids,
      securityMode: SecurityMode.bootstrap,
      localDeviceId: 'bootstrap-node',
    );
    const bootCtx = RequestContext(deviceId: 'bootstrap-node');

    final adminRole = await boot.createRole(
      ctx: bootCtx,
      name: 'Admin',
      permissions: Permissions.all,
      explicitId: 'role-admin',
    );
    final managerRole = await boot.createRole(
      ctx: bootCtx,
      name: 'Manager',
      permissions: const <String>[
        Permissions.inventoryRead,
        Permissions.inventoryWrite,
        Permissions.posRead,
        Permissions.posShift,
        Permissions.posSell,
        Permissions.posRefund,
        Permissions.posVoid,
        Permissions.posDiscountOverride,
        Permissions.auditRead,
      ],
      explicitId: 'role-manager',
    );
    final cashierRole = await boot.createRole(
      ctx: bootCtx,
      name: 'Cashier',
      permissions: const <String>[
        Permissions.inventoryRead,
        Permissions.codesScan,
        Permissions.posRead,
        Permissions.posShift,
        Permissions.posSell,
        Permissions.posRefund,
        Permissions.posVoid,
      ],
      explicitId: 'role-cashier',
    );
    final viewerRole = await boot.createRole(
      ctx: bootCtx,
      name: 'Viewer',
      permissions: const <String>[
        Permissions.inventoryRead,
        Permissions.posRead,
      ],
      explicitId: 'role-viewer',
    );

    final admin = await boot.createUser(
      ctx: bootCtx,
      displayName: 'Store Owner',
      roleIds: <String>[adminRole.id],
      explicitId: 'user-admin',
    );
    final manager = await boot.createUser(
      ctx: bootCtx,
      displayName: 'Shift Supervisor',
      roleIds: <String>[managerRole.id],
      explicitId: 'user-manager',
    );
    final cashier = await boot.createUser(
      ctx: bootCtx,
      displayName: 'Front Cashier',
      roleIds: <String>[cashierRole.id],
      explicitId: 'user-cashier',
    );
    final viewer = await boot.createUser(
      ctx: bootCtx,
      displayName: 'Auditor Viewer',
      roleIds: <String>[viewerRole.id],
      explicitId: 'user-viewer',
    );
    final suspendedAdmin = await boot.createUser(
      ctx: bootCtx,
      displayName: 'Suspended Admin',
      roleIds: <String>[adminRole.id],
      explicitId: 'user-suspended-admin',
    );
    await boot.suspendUser(ctx: bootCtx, userId: suspendedAdmin.id);

    final engine = InventoryEngine(
      eventStore: storage.eventStore,
      signer: signer,
      clock: clock,
      ids: ids,
      securityMode: SecurityMode.secured,
      localDeviceId: 'pos-node-1',
    );
    await engine.rebuildFromStore();

    final adminCtx = RequestContext(actorId: admin.id, deviceId: 'admin-console');
    final shop = await engine.createNode(
      ctx: adminCtx,
      name: 'Kyiv Front Store',
      kind: NodeKind.warehouse,
      explicitId: 'node-shop',
    );
    final quarantine = await engine.createNode(
      ctx: adminCtx,
      name: 'Defect Quarantine',
      kind: NodeKind.zone,
      parentId: shop.id,
      explicitId: 'node-quarantine',
    );
    final coffeeType = await engine.createItemType(
      ctx: adminCtx,
      sku: 'COF-ARABICA-250',
      name: 'Arabica Beans 250g',
      trackingMode: TrackingMode.batch,
      defaultPriceMinor: 10000,
      currency: 'UAH',
    );
    final coffeeItem = await engine.createItem(
      ctx: adminCtx,
      typeId: coffeeType.id,
      quantity: 20,
      label: 'Lot 2026-12',
    );
    await engine.placeItem(ctx: adminCtx, itemId: coffeeItem.id, nodeId: shop.id);

    return _EnterpriseFixture(
      tempDir: tempDir,
      dbPath: dbPath,
      storage: storage,
      signer: signer,
      clock: clock,
      ids: ids,
      engine: engine,
      adminId: admin.id,
      managerId: manager.id,
      cashierId: cashier.id,
      viewerId: viewer.id,
      suspendedAdminId: suspendedAdmin.id,
      shopNode: shop,
      quarantineNode: quarantine,
      coffeeType: coffeeType,
      coffeeItem: coffeeItem,
    );
  }
}

void main() {
  group('1. Contextual Access Control (Wi-Fi SSID Grace + GPS Haversine + Exemptions)', () {
    test('enforces Wi-Fi SSID allowlist, grace period pass & expiry deny, and untrusted SSID deny', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      final policy = ContextAccessPolicy(
        allowedSsids: const <String>['Store-Corp-5G'],
        gracePeriodSeconds: 120,
        exemptRoles: const <String>['Owner', 'Admin'],
      );
      final evaluator = AccessPolicyEvaluator(policy: policy, clock: fx.clock);

      // 1. Trusted SSID passes and caches last verified timestamp
      final ok = evaluator.enforce(
        snapshot: DeviceContextSnapshot(
          deviceId: 'handheld-1',
          wifiSsid: 'Store-Corp-5G',
          observedAt: fx.clock.nowUtc(),
        ),
        actorId: fx.cashierId,
        engine: fx.engine,
      );
      expect(ok.allowed, isTrue);
      expect(ok.wifiWithinGrace, isFalse);

      // 2. Brief Wi-Fi drop (+90s <= 120s grace) passes with wifiWithinGrace=true
      fx.clock.advance(const Duration(seconds: 90));
      final inGrace = evaluator.enforce(
        snapshot: DeviceContextSnapshot(
          deviceId: 'handheld-1',
          wifiSsid: null,
          observedAt: fx.clock.nowUtc(),
        ),
        actorId: fx.cashierId,
        engine: fx.engine,
      );
      expect(inGrace.allowed, isTrue);
      expect(inGrace.wifiWithinGrace, isTrue);

      // 3. Advance past grace period (+40s -> 130s total > 120s) -> hard deny WIFI_GRACE_EXPIRED
      fx.clock.advance(const Duration(seconds: 40));
      expect(
        () => evaluator.enforce(
          snapshot: DeviceContextSnapshot(
            deviceId: 'handheld-1',
            wifiSsid: '',
            observedAt: fx.clock.nowUtc(),
          ),
          actorId: fx.cashierId,
          engine: fx.engine,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', AccessPolicyErrorCodes.wifiGraceExpired)),
      );

      // 4. Actively connecting to an UNTRUSTED SSID -> immediate WIFI_SSID_DENIED
      expect(
        () => evaluator.enforce(
          snapshot: DeviceContextSnapshot(
            deviceId: 'handheld-1',
            wifiSsid: 'Cafe-Free-WiFi',
            observedAt: fx.clock.nowUtc(),
          ),
          actorId: fx.cashierId,
          engine: fx.engine,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', AccessPolicyErrorCodes.wifiSsidDenied)),
      );

      // 5. Admin exemption passes with mandatory auditMetadata; suspended Admin is NOT exempt
      final adminExempt = evaluator.enforce(
        snapshot: DeviceContextSnapshot(
          deviceId: 'admin-phone',
          wifiSsid: 'Home-WiFi',
          observedAt: fx.clock.nowUtc(),
        ),
        actorId: fx.adminId,
        engine: fx.engine,
      );
      expect(adminExempt.allowed, isTrue);
      expect(adminExempt.exempted, isTrue);
      expect(adminExempt.exemptRole, 'Admin');
      expect(adminExempt.auditMetadata['exempted'], isTrue);
      expect(adminExempt.auditMetadata['actorId'], fx.adminId);

      expect(
        () => evaluator.enforce(
          snapshot: DeviceContextSnapshot(
            deviceId: 'suspended-phone',
            wifiSsid: 'Home-WiFi',
            observedAt: fx.clock.nowUtc(),
          ),
          actorId: fx.suspendedAdminId,
          engine: fx.engine,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', AccessPolicyErrorCodes.wifiSsidDenied)),
      );
    });

    test('enforces exact Haversine GPS geofencing (inside pass, outside deny, low/missing accuracy deny)', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      // Kyiv Maidan center: 50.4501, 30.5234, 150m radius, max 30m GPS accuracy
      final zone = GeofenceZone(
        id: 'kyiv-store-1',
        name: 'Kyiv Store',
        lat: 50.4501,
        lon: 30.5234,
        radiusMeters: 150.0,
        maxAccuracyMeters: 30.0,
      );
      final evaluator = AccessPolicyEvaluator(
        policy: ContextAccessPolicy(geofenceZone: zone),
        clock: fx.clock,
      );

      // ~44m north -> PASS
      final inside = evaluator.enforce(
        snapshot: DeviceContextSnapshot(
          deviceId: 'handheld-gps',
          gpsLat: 50.4505,
          gpsLon: 30.5234,
          gpsAccuracyMeters: 12.0,
          observedAt: fx.clock.nowUtc(),
        ),
        actorId: fx.cashierId,
        engine: fx.engine,
      );
      expect(inside.allowed, isTrue);
      expect(inside.matchedZoneId, 'kyiv-store-1');
      expect(inside.distanceMeters, lessThan(60.0));

      // ~556m north -> GEOFENCE_VIOLATION
      expect(
        () => evaluator.enforce(
          snapshot: DeviceContextSnapshot(
            deviceId: 'handheld-gps',
            gpsLat: 50.4551,
            gpsLon: 30.5234,
            gpsAccuracyMeters: 10.0,
            observedAt: fx.clock.nowUtc(),
          ),
          actorId: fx.cashierId,
          engine: fx.engine,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', AccessPolicyErrorCodes.geofenceViolation)),
      );

      // Inside center but poor GPS accuracy (80m > 30m) -> GEOFENCE_VIOLATION
      expect(
        () => evaluator.enforce(
          snapshot: DeviceContextSnapshot(
            deviceId: 'handheld-gps',
            gpsLat: 50.4501,
            gpsLon: 30.5234,
            gpsAccuracyMeters: 80.0,
            observedAt: fx.clock.nowUtc(),
          ),
          actorId: fx.cashierId,
          engine: fx.engine,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', AccessPolicyErrorCodes.geofenceViolation)),
      );

      // Missing GPS -> GEOFENCE_VIOLATION
      expect(
        () => evaluator.enforce(
          snapshot: DeviceContextSnapshot(
            deviceId: 'handheld-gps',
            observedAt: fx.clock.nowUtc(),
          ),
          actorId: fx.cashierId,
          engine: fx.engine,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', AccessPolicyErrorCodes.geofenceViolation)),
      );
    });
  });

  group('2. Full Mobile POS & Commerce Engine (SQLite E2E)', () {
    test('enforces cashier discount limit, rejects self/viewer override, and accepts manager override', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      final pos = PosCommerceService(
        engine: fx.engine,
        policy: const PosCommercePolicy(maxCashierDiscountBps: 1000, defaultTaxBps: 2000),
      );
      final cashierCtx = fx.ctx(fx.cashierId);
      final shift = await pos.openShift(
        ctx: cashierCtx,
        warehouseNodeId: fx.shopNode.id,
        openingCashMinor: 50000,
      );

      final cart = <PosCartLineRequest>[
        PosCartLineRequest(
          itemId: fx.coffeeItem.id,
          nodeId: fx.shopNode.id,
          quantity: 2,
          unitPriceMinor: 10000, // 20000 gross
          discount: PosDiscount.percentBps(1500, reason: 'VIP 15%'), // 15% > 10% cashier cap
          taxBps: 2000,
        ),
      ];
      // Gross 20000 - 3000 (15%) = 17000 taxable + 3400 (20% VAT) = 20400 net

      // 1. Without override -> DISCOUNT_LIMIT_EXCEEDED
      await expectLater(
        () => pos.checkout(
          ctx: cashierCtx,
          shiftId: shift.id,
          lines: cart,
          tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 20400)],
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'DISCOUNT_LIMIT_EXCEEDED')),
      );

      // 2. Self-approval token -> SUPERVISOR_SELF_APPROVAL_DENIED
      final selfToken = await SupervisorOverrideToken.issue(
        overrideId: 'ovr-self',
        supervisorId: fx.cashierId,
        cashierId: fx.cashierId,
        maxApprovedDiscountBps: 2000,
        reason: 'Trying self approval',
        issuedAt: fx.clock.nowUtc(),
        expiresAt: fx.clock.nowUtc().add(const Duration(minutes: 5)),
        signer: fx.signer,
      );
      await expectLater(
        () => pos.checkout(
          ctx: cashierCtx,
          shiftId: shift.id,
          lines: cart,
          tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 20400)],
          supervisorOverride: selfToken,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'SUPERVISOR_SELF_APPROVAL_DENIED')),
      );

      // 3. Viewer override token -> SUPERVISOR_OVERRIDE_FORBIDDEN
      final viewerToken = await SupervisorOverrideToken.issue(
        overrideId: 'ovr-viewer',
        supervisorId: fx.viewerId,
        cashierId: fx.cashierId,
        maxApprovedDiscountBps: 2000,
        reason: 'Viewer attempt',
        issuedAt: fx.clock.nowUtc(),
        expiresAt: fx.clock.nowUtc().add(const Duration(minutes: 5)),
        signer: fx.signer,
      );
      await expectLater(
        () => pos.checkout(
          ctx: cashierCtx,
          shiftId: shift.id,
          lines: cart,
          tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 20400)],
          supervisorOverride: viewerToken,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'SUPERVISOR_OVERRIDE_FORBIDDEN')),
      );
      // Stock must remain completely untouched (20)
      expect(fx.engine.state.items[fx.coffeeItem.id]!.quantity, 20);

      // 4. Valid Manager override -> PASS!
      final mgrToken = await SupervisorOverrideToken.issue(
        overrideId: 'ovr-mgr-1',
        supervisorId: fx.managerId,
        cashierId: fx.cashierId,
        maxApprovedDiscountBps: 2000,
        reason: 'Approved corporate VIP discount',
        issuedAt: fx.clock.nowUtc(),
        expiresAt: fx.clock.nowUtc().add(const Duration(minutes: 5)),
        signer: fx.signer,
      );
      final res = await pos.checkout(
        ctx: cashierCtx,
        shiftId: shift.id,
        lines: cart,
        tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 21000)],
        supervisorOverride: mgrToken,
      );

      expect(res.sale.status, SaleStatus.completed);
      expect(res.totals.totalDiscountMinor, 3000);
      expect(res.totals.taxMinor, 3400);
      expect(res.totals.netTotalMinor, 20400);
      expect(res.cashChangeDueMinor, 600);
      expect(res.appliedOverride?.supervisorId, fx.managerId);
      expect(fx.engine.state.items[fx.coffeeItem.id]!.quantity, 18);
      expect(await fx.engine.checkIntegrity(fx.ctx(fx.adminId)), isEmpty);
    });

    test('split payment (Cash + SoftPOS NFC), underpayment reject, PRRO online/offline queue, ESC/POS & ZPL sanitization', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      final btPort = InMemoryBluetoothPrinterPort();
      final printer = BluetoothThermalPrinterAdapter(
        port: btPort,
        storeName: 'Kyiv Coffee\x1B\x70\x00Store', // contains ESC p cash-drawer kick injection!
        paperWidth: ThermalPaperWidth.mm58,
      );
      final prro = PrroFiscalAdapter(
        registrarFiscalId: '4000998877',
        merchantName: 'Kyiv Coffee LLC',
        clock: fx.clock,
        signer: fx.signer,
        isOnline: true,
      );
      final softPos = ReferenceSoftPosAdapter(defaultLast4: '8819', defaultScheme: 'MASTERCARD');
      final pos = PosCommerceService(
        engine: fx.engine,
        policy: const PosCommercePolicy(maxCashierDiscountBps: 1000, defaultTaxBps: 2000),
        softPosAdapter: softPos,
        prroAdapter: prro,
        printerAdapter: printer,
      );

      final cashierCtx = fx.ctx(fx.cashierId);
      final shift = await pos.openShift(
        ctx: cashierCtx,
        warehouseNodeId: fx.shopNode.id,
        openingCashMinor: 100000,
      );

      // 3 units x 10000 = 30000 gross, 10% order discount (-3000) -> 27000 taxable + 5400 VAT = 32400 net
      final lines = <PosCartLineRequest>[
        PosCartLineRequest(
          itemId: fx.coffeeItem.id,
          nodeId: fx.shopNode.id,
          quantity: 3,
          unitPriceMinor: 10000,
          taxBps: 2000,
        ),
      ];
      final orderDisc = PosDiscount.percentBps(1000, reason: 'Promo 10%');

      // 1. Underpayment rejected atomically before touching SQLite stock
      final revBefore = fx.engine.currentRevision;
      await expectLater(
        () => pos.checkout(
          ctx: cashierCtx,
          shiftId: shift.id,
          lines: lines,
          orderDiscount: orderDisc,
          tenders: <PosTenderInput>[
            PosTenderInput(method: PosTenderMethod.softposNfc, amountMinor: 20000),
            PosTenderInput(method: PosTenderMethod.cash, amountMinor: 10000), // 30000 < 32400
          ],
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'INSUFFICIENT_PAYMENT')),
      );
      expect(fx.engine.currentRevision, revBefore);
      expect(fx.engine.state.items[fx.coffeeItem.id]!.quantity, 20);

      // 2. Successful split payment: 20000 SoftPOS NFC + 15000 Cash (change due = 2600)
      final sale1 = await pos.checkout(
        ctx: cashierCtx,
        shiftId: shift.id,
        lines: lines,
        orderDiscount: orderDisc,
        tenders: <PosTenderInput>[
          PosTenderInput(method: PosTenderMethod.softposNfc, amountMinor: 20000, reference: 'tap-MC'),
          PosTenderInput(method: PosTenderMethod.cash, amountMinor: 15000),
        ],
        printReceipt: true,
      );

      expect(sale1.sale.status, SaleStatus.completed);
      expect(sale1.totals.netTotalMinor, 32400);
      expect(sale1.cashTenderedMinor, 15000);
      expect(sale1.cashChangeDueMinor, 2600);
      expect(sale1.tenders.length, 2);
      expect(sale1.tenders.first.cardLast4, '8819');
      expect(sale1.tenders.first.cardScheme, 'MASTERCARD');
      expect(sale1.prroReceipt?.offlineMode, isFalse);
      expect(sale1.prroReceipt?.taxQrUri, contains('cabinet.tax.gov.ua/cashregs/check'));
      expect(sale1.printed, isTrue);
      expect(btPort.writtenJobs.length, 1);

      // Verify ESC/POS bytes start with ESC @ and DO NOT contain injected ESC p (0x1B 0x70)
      final escBytes = sale1.escPosBytes!;
      expect(escBytes[0], 0x1B);
      expect(escBytes[1], 0x40);
      var foundInjectedDrawerKick = false;
      for (var i = 0; i < escBytes.length - 1; i++) {
        if (escBytes[i] == 0x1B && escBytes[i + 1] == 0x70) {
          foundInjectedDrawerKick = true;
        }
      }
      expect(foundInjectedDrawerKick, isFalse);

      // Verify ZPL & TSPL label encoding strips command breakout characters (^, ~, ", \)
      final zplBytes = await printer.printShelfLabel(
        title: 'Coffee^XZ^XA^FDHACK~SD30',
        sku: 'COF-250',
        qrData: 'inv://COF-250^FS^XZ',
        priceText: '100.00 UAH',
        language: LabelLanguage.zpl,
      );
      final zplText = utf8.decode(zplBytes);
      expect(zplText.startsWith('^XA'), isTrue);
      expect(zplText.trim().endsWith('^XZ'), isTrue);
      expect(zplText.contains('^FDHACK'), isFalse);
      expect(zplText.contains('~SD30'), isFalse);

      final tsplBytes = await printer.printShelfLabel(
        title: 'Box "A"\r\nPRINT 99',
        sku: 'COF-250',
        qrData: 'inv://COF-250',
        language: LabelLanguage.tspl,
      );
      final tsplText = utf8.decode(tsplBytes);
      expect(tsplText.contains('PRINT 99'), isTrue); // neutralized inside single quoted text line, NOT as separate command
      expect(RegExp(r'^PRINT 99$', multiLine: true).hasMatch(tsplText), isFalse);

      // 3. Offline blackout ПРРО queue fallback: internet drops, sale MUST still succeed!
      prro.isOnline = false;
      final sale2 = await pos.checkout(
        ctx: cashierCtx,
        shiftId: shift.id,
        lines: <PosCartLineRequest>[
          PosCartLineRequest(
            itemId: fx.coffeeItem.id,
            nodeId: fx.shopNode.id,
            quantity: 2,
            unitPriceMinor: 10000,
            taxBps: 0,
          ),
        ],
        tenders: <PosTenderInput>[
          PosTenderInput(method: PosTenderMethod.qrInstant, amountMinor: 20000),
        ],
      );
      expect(sale2.prroReceipt?.offlineMode, isTrue);
      expect(sale2.prroReceipt?.queuedOffline, isTrue);
      expect(sale2.prroReceipt?.fiscalNumber.startsWith('OFF-'), isTrue);
      expect(prro.pendingOfflineQueue.length, 1);

      // Internet returns -> sync offline ПРРО queue
      prro.isOnline = true;
      final synced = await prro.syncOfflineQueue();
      expect(synced, 1);
      expect(prro.pendingOfflineQueue, isEmpty);

      // Stock deducted atomically in SQLite: 20 - 3 - 2 = 15
      expect(fx.engine.state.items[fx.coffeeItem.id]!.quantity, 15);

      // 4. Close shift with cash variance (+500 minor overage) and verify ShiftZReport
      // Expected cash = 100000 opening + 12400 net cash applied from sale1 = 112400
      final zReport = await pos.closeShiftAndBuildZReport(
        ctx: cashierCtx,
        shiftId: shift.id,
        countedCashMinor: 112900,
      );
      expect(zReport.status, PosShiftStatus.closed);
      expect(zReport.salesCount, 2);
      expect(zReport.grossSalesMinor, 50000);
      expect(zReport.discountsTotalMinor, 3000);
      expect(zReport.taxTotalMinor, 5400);
      expect(zReport.netSalesMinor, 52400);
      expect(zReport.totalsByTender['softpos_nfc'], 20000);
      expect(zReport.totalsByTender['cash'], 12400);
      expect(zReport.totalsByTender['qr_instant'], 20000);
      expect(zReport.expectedCashMinor, 112400);
      expect(zReport.countedCashMinor, 112900);
      expect(zReport.cashVarianceMinor, 500);
      expect(zReport.immutableCloseEventId, isNotNull);
      expect(await fx.engine.checkIntegrity(fx.ctx(fx.adminId)), isEmpty);
    });

    test('partial refunds (restock vs defect vs scrap) & double-refund rejection surviving SQLite restart', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      final pos = PosCommerceService(
        engine: fx.engine,
        policy: const PosCommercePolicy(defaultTaxBps: 0),
      );
      final cashierCtx = fx.ctx(fx.cashierId);
      final shift = await pos.openShift(
        ctx: cashierCtx,
        warehouseNodeId: fx.shopNode.id,
        openingCashMinor: 50000,
      );

      // Sell 5 units x 10000 = 50000 (stock 20 -> 15)
      final sale = await pos.checkout(
        ctx: cashierCtx,
        shiftId: shift.id,
        lines: <PosCartLineRequest>[
          PosCartLineRequest(
            itemId: fx.coffeeItem.id,
            nodeId: fx.shopNode.id,
            quantity: 5,
            unitPriceMinor: 10000,
            taxBps: 0,
          ),
        ],
        tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 50000)],
      );
      final lineId = sale.sale.lines.single.lineId;
      expect(fx.engine.state.items[fx.coffeeItem.id]!.quantity, 15);

      // Partial refund #1: 2 units restockToShelf -> stock 15 -> 17
      final ref1 = await pos.processRefund(
        ctx: cashierCtx,
        saleId: sale.sale.id,
        shiftId: shift.id,
        reason: 'Customer changed mind (unopened)',
        lines: <RefundLineRequest>[
          RefundLineRequest(
            lineId: lineId,
            quantity: 2,
            disposition: RefundDisposition.restockToShelf,
          ),
        ],
      );
      expect(ref1.refundRecord.amountMinor, 20000);
      expect(ref1.prroReturnReceipt.type, 'prro_return_receipt');
      expect(fx.engine.state.items[fx.coffeeItem.id]!.quantity, 17);

      // Partial refund #2: 2 units damagedDefect (sent to quarantine node, NOT front shelf) -> 4 of 5 refunded so far
      final ref2 = await pos.processRefund(
        ctx: cashierCtx,
        saleId: sale.sale.id,
        shiftId: shift.id,
        reason: 'Damaged bags',
        lines: <RefundLineRequest>[
          RefundLineRequest(
            lineId: lineId,
            quantity: 2,
            disposition: RefundDisposition.damagedDefect,
            restockNodeId: fx.quarantineNode.id,
          ),
        ],
      );
      expect(ref2.refundRecord.amountMinor, 20000);
      // Shop shelf stays at 17, quarantine got 2 -> total item qty = 19
      final shopPlacement = fx.engine.state
          .activePlacementsForItem(fx.coffeeItem.id)
          .firstWhere((pl) => pl.nodeId == fx.shopNode.id);
      final quarantinePlacement = fx.engine.state
          .activePlacementsForItem(fx.coffeeItem.id)
          .firstWhere((pl) => pl.nodeId == fx.quarantineNode.id);
      expect(shopPlacement.quantity, 17);
      expect(quarantinePlacement.quantity, 2);

      // Now close & reopen SQLite completely (cold restart!) and attempt double-refund!
      await fx.storage.close();
      final reopenedStorage = await SqliteInventoryStorage.open(
        path: fx.dbPath,
        verifier: fx.signer,
      );
      addTearDown(reopenedStorage.close);
      final reopenedEngine = InventoryEngine(
        eventStore: reopenedStorage.eventStore,
        signer: fx.signer,
        clock: fx.clock,
        ids: RandomIdGenerator(),
        securityMode: SecurityMode.secured,
      );
      await reopenedEngine.rebuildFromStore();
      final reopenedPos = PosCommerceService(engine: reopenedEngine);

      // 4 of 5 were refunded BEFORE restart; trying to refund 2 more (4 + 2 = 6 > 5) MUST fail with REFUND_QTY_EXCEEDED!
      await expectLater(
        () => reopenedPos.processRefund(
          ctx: cashierCtx,
          saleId: sale.sale.id,
          shiftId: shift.id,
          reason: 'Double refund attempt after restart',
          lines: <RefundLineRequest>[
            RefundLineRequest(lineId: lineId, quantity: 2, disposition: RefundDisposition.restockToShelf),
          ],
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'REFUND_QTY_EXCEEDED')),
      );

      // Refunding the final remaining 1 unit as writeOffScrap (no restock) succeeds cleanly!
      final ref3 = await reopenedPos.processRefund(
        ctx: cashierCtx,
        saleId: sale.sale.id,
        shiftId: shift.id,
        reason: 'Final unit scrapped',
        lines: <RefundLineRequest>[
          RefundLineRequest(lineId: lineId, quantity: 1, disposition: RefundDisposition.writeOffScrap),
        ],
      );
      expect(ref3.refundRecord.amountMinor, 10000);
      expect(reopenedEngine.state.items[fx.coffeeItem.id]!.quantity, 19); // scrap did NOT restock
      expect(reopenedEngine.state.posSales[sale.sale.id]!.status, SaleStatus.refunded);
      expect(await reopenedEngine.checkIntegrity(fx.ctx(fx.adminId)), isEmpty);
    });
  });

  group('3. Tamper-Evident Audit Export, ERP CSV Connector & IoT Telemetry Bridge', () {
    test('tamper-evident audit export (Ed25519 JSONL & HMAC CSV) detects edited, inserted, or deleted lines', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      final edSigner = await Ed25519EnvelopeSigner.generate(keyId: 'audit-ed25519-v1');
      final adminCtx = fx.ctx(fx.adminId);

      // Viewer lacks audit:read -> FORBIDDEN
      await expectLater(
        () => EnterpriseAuditExporter.exportAudit(engine: fx.engine, ctx: fx.ctx(fx.viewerId)),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')),
      );

      // 1. Clean JSONL bundle with Ed25519 manifest signature
      final jsonlBundle = await EnterpriseAuditExporter.exportAudit(
        engine: fx.engine,
        ctx: adminCtx,
        format: AuditExportFormat.jsonl,
        manifestSigner: edSigner,
      );
      final okRes = await EnterpriseAuditExporter.verifyAuditExport(
        bundle: jsonlBundle,
        manifestVerifier: edSigner,
        eventEnvelopeVerifier: fx.signer,
      );
      expect(okRes.isValid, isTrue);
      expect(okRes.verifiedEventCount, jsonlBundle.manifest.eventCount);

      // 2. Tamper: edit a single character in line 1
      final lines = jsonlBundle.content.split('\n');
      final editedLines = List<String>.from(lines);
      editedLines[0] = editedLines[0].replaceFirst('Admin', 'Adnin');
      final editedRes = await EnterpriseAuditExporter.verifyAuditExport(
        bundle: jsonlBundle.withContent(editedLines.join('\n')),
        manifestVerifier: edSigner,
        eventEnvelopeVerifier: fx.signer,
      );
      expect(editedRes.isValid, isFalse);
      expect(editedRes.issues.any((i) => i.contains('LINE_TAMPERED')), isTrue);

      // 3. Tamper: delete a line
      final deletedLines = List<String>.from(lines)..removeLast();
      final deletedRes = await EnterpriseAuditExporter.verifyAuditExport(
        bundle: jsonlBundle.withContent(deletedLines.join('\n')),
        manifestVerifier: edSigner,
      );
      expect(deletedRes.isValid, isFalse);
      expect(deletedRes.issues.any((i) => i.contains('LINE_COUNT_MISMATCH')), isTrue);

      // 4. Tamper: insert a duplicate line
      final insertedLines = List<String>.from(lines)..add(lines.last);
      final insertedRes = await EnterpriseAuditExporter.verifyAuditExport(
        bundle: jsonlBundle.withContent(insertedLines.join('\n')),
        manifestVerifier: edSigner,
      );
      expect(insertedRes.isValid, isFalse);
      expect(insertedRes.issues.any((i) => i.contains('LINE_COUNT_MISMATCH')), isTrue);

      // 5. Clean CSV bundle with HMAC-SHA256
      final csvBundle = await EnterpriseAuditExporter.exportAudit(
        engine: fx.engine,
        ctx: adminCtx,
        format: AuditExportFormat.csv,
      );
      final csvOk = await EnterpriseAuditExporter.verifyAuditExport(
        bundle: csvBundle,
        manifestVerifier: fx.signer,
      );
      expect(csvOk.isValid, isTrue);
    });

    test('ERP CSV/JSON import/export roundtrip, formula sanitization, dry-run preview & strict RBAC', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      final adminCtx = fx.ctx(fx.adminId);
      final viewerCtx = fx.ctx(fx.viewerId);

      // Export existing catalog & stock
      final exportedCsv = ErpCsvConnector.exportCatalogAndStockCsv(engine: fx.engine, ctx: adminCtx);
      expect(exportedCsv, contains('COF-ARABICA-250'));
      final exportedJson = ErpCsvConnector.exportCatalogAndStockJson(engine: fx.engine, ctx: adminCtx);
      expect(exportedJson, contains('COF-ARABICA-250'));

      // CSV with quoted comma, escaped quotes, and spreadsheet formula injection attack (=CMD, +SUM)
      const incomingCsv =
          'sku,name,tracking_mode,unit,default_price_minor,currency,node_name,node_kind,quantity,item_label\n'
          'TEA-01,"Matcha, ""Ceremonial"" Grade",batch,pack,25000,UAH,Kyiv Front Store,warehouse,12,Batch A\n'
          '=BAD-SKU,=CMD|\' /C calc\'!A0,batch,each,5000,UAH,+Warehouse-North,warehouse,5,@Promo\n';

      // Dry-run preview must NOT mutate EventStore
      final revBeforePreview = fx.engine.currentRevision;
      final preview = ErpCsvConnector.previewCsvImport(
        engine: fx.engine,
        ctx: viewerCtx,
        csvContent: incomingCsv,
      );
      expect(preview.isValid, isTrue);
      expect(preview.rows.length, 2);
      expect(preview.warnings, isNotEmpty);
      expect(preview.rows[0].name, 'Matcha, "Ceremonial" Grade');
      expect(preview.rows[1].name.startsWith("'="), isTrue); // Formula neutralized!
      expect(preview.rows[1].nodeName.startsWith("'+"), isTrue);
      expect(fx.engine.currentRevision, revBeforePreview);

      // Viewer MUST be rejected on apply (RBAC never bypassed!)
      await expectLater(
        () => ErpCsvConnector.applyCsvImport(
          engine: fx.engine,
          ctx: viewerCtx,
          csvContent: incomingCsv,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')),
      );
      expect(fx.engine.currentRevision, revBeforePreview);

      // Admin applies CSV import cleanly through InventoryEngine
      final applied = await ErpCsvConnector.applyCsvImport(
        engine: fx.engine,
        ctx: adminCtx,
        csvContent: incomingCsv,
      );
      expect(applied.totalRowsApplied, 2);
      expect(applied.nodesCreated, 1);
      expect(applied.itemTypesCreated, 2);
      expect(applied.itemsCreated, 2);

      // Re-export CSV verifies roundtrip + neutralized formula cells
      final reExported = ErpCsvConnector.exportCatalogAndStockCsv(engine: fx.engine, ctx: adminCtx);
      expect(reExported, contains('TEA-01'));
      expect(reExported, contains('""Ceremonial""'));
      expect(await fx.engine.checkIntegrity(adminCtx), isEmpty);
    });

    test('IoT bridge ingests Ed25519-signed smart scale, smart shelf & RFID telemetry and blocks spoofed/replayed devices', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      final adminCtx = fx.ctx(fx.adminId);
      final iot = IoTBridgeService(engine: fx.engine);

      final scaleSigner = await Ed25519EnvelopeSigner.generate(keyId: 'scale-key-1');
      final shelfSigner = await Ed25519EnvelopeSigner.generate(keyId: 'shelf-key-1');
      final rfidSigner = await Ed25519EnvelopeSigner.generate(keyId: 'rfid-key-1');
      final rogueSigner = await Ed25519EnvelopeSigner.generate(keyId: 'rogue-key');

      await iot.registerIoTDevice(
        ctx: adminCtx,
        deviceId: 'iot-scale-01',
        name: 'Counter Scale #1',
        category: IoTDeviceCategory.smartScale,
        publicKey: scaleSigner.publicKeyBase64,
        boundUserId: fx.adminId,
        nodeId: fx.shopNode.id,
      );
      await iot.registerIoTDevice(
        ctx: adminCtx,
        deviceId: 'iot-shelf-01',
        name: 'Coffee Smart Shelf',
        category: IoTDeviceCategory.smartShelf,
        publicKey: shelfSigner.publicKeyBase64,
        boundUserId: fx.adminId,
        nodeId: fx.shopNode.id,
      );
      await iot.registerIoTDevice(
        ctx: adminCtx,
        deviceId: 'iot-rfid-01',
        name: 'Dock Gate RFID',
        category: IoTDeviceCategory.rfidReader,
        publicKey: rfidSigner.publicKeyBase64,
        boundUserId: fx.adminId,
        nodeId: fx.shopNode.id,
      );

      // 1. Valid Smart Scale reading
      final scaleReading = SmartScaleReading(
        itemId: fx.coffeeItem.id,
        sku: fx.coffeeType.sku,
        nodeId: fx.shopNode.id,
        measuredWeightGrams: 5000.0,
        unitWeightGrams: 250.0,
      );
      expect(scaleReading.estimatedUnits, 20);
      final scaleEvent = await DeviceTelemetryEvent.sign(
        eventId: 'tel-scale-1',
        deviceId: 'iot-scale-01',
        category: IoTDeviceCategory.smartScale,
        occurredAt: fx.clock.nowUtc(),
        nonce: 'n-scale-001',
        payload: scaleReading.toPayload(),
        deviceSigner: scaleSigner,
      );
      final scaleRes = await iot.ingestSignedTelemetry(
        ctx: adminCtx,
        event: scaleEvent,
        deviceVerifier: scaleSigner,
      );
      expect(scaleRes.telemetryEvent.eventType, DomainEventType.deviceTelemetryRecorded);

      // 2. Valid Smart Shelf low-stock reading -> triggers automatic deviceAlert Task!
      final shelfReading = SmartShelfReading(
        nodeId: fx.shopNode.id,
        slotId: 'A-01',
        itemId: fx.coffeeItem.id,
        detectedCount: 2,
        expectedCount: 20,
        lowStockThreshold: 5,
      );
      final shelfEvent = await DeviceTelemetryEvent.sign(
        eventId: 'tel-shelf-1',
        deviceId: 'iot-shelf-01',
        category: IoTDeviceCategory.smartShelf,
        occurredAt: fx.clock.nowUtc(),
        nonce: 'n-shelf-001',
        payload: shelfReading.toPayload(),
        deviceSigner: shelfSigner,
      );
      final shelfRes = await iot.ingestSignedTelemetry(
        ctx: adminCtx,
        event: shelfEvent,
        deviceVerifier: shelfSigner,
      );
      expect(shelfRes.createdTask, isNotNull);
      expect(shelfRes.createdTask!.kind, TaskKind.deviceAlert);

      // 3. Valid RFID Reader reading
      final rfidReading = RfidReaderReading(
        nodeId: fx.shopNode.id,
        epcTags: const <String>['E28011700000020A12345678', 'E28011700000020A12345679'],
        rssiDbm: -48.5,
        antennaId: 'ANT-1',
      );
      final rfidEvent = await DeviceTelemetryEvent.sign(
        eventId: 'tel-rfid-1',
        deviceId: 'iot-rfid-01',
        category: IoTDeviceCategory.rfidReader,
        occurredAt: fx.clock.nowUtc(),
        nonce: 'n-rfid-001',
        payload: rfidReading.toPayload(),
        deviceSigner: rfidSigner,
      );
      final rfidRes = await iot.ingestSignedTelemetry(
        ctx: adminCtx,
        event: rfidEvent,
        deviceVerifier: rfidSigner,
      );
      expect(rfidRes.device.lastTelemetry['tagCount'], 2);

      // 4. Replay of same nonce -> IOT_REPLAY_DETECTED
      await expectLater(
        () => iot.ingestSignedTelemetry(
          ctx: adminCtx,
          event: scaleEvent,
          deviceVerifier: scaleSigner,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'IOT_REPLAY_DETECTED')),
      );

      // 5. Spoofed signature (rogue signer pretending to be iot-scale-01) -> IOT_SIGNATURE_INVALID / IOT_KEY_MISMATCH
      final spoofedEvent = await DeviceTelemetryEvent.sign(
        eventId: 'tel-spoof-1',
        deviceId: 'iot-scale-01',
        category: IoTDeviceCategory.smartScale,
        occurredAt: fx.clock.nowUtc(),
        nonce: 'n-spoof-001',
        payload: scaleReading.toPayload(),
        deviceSigner: rogueSigner,
      );
      await expectLater(
        () => iot.ingestSignedTelemetry(
          ctx: adminCtx,
          event: spoofedEvent,
          deviceVerifier: scaleSigner,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'IOT_SIGNATURE_INVALID')),
      );
      await expectLater(
        () => iot.ingestSignedTelemetry(
          ctx: adminCtx,
          event: spoofedEvent,
          deviceVerifier: rogueSigner,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'IOT_KEY_MISMATCH')),
      );

      // 6. Unregistered device -> IOT_UNAUTHORIZED_DEVICE
      final unknownEvent = await DeviceTelemetryEvent.sign(
        eventId: 'tel-unk-1',
        deviceId: 'iot-unknown-99',
        category: IoTDeviceCategory.rfidReader,
        occurredAt: fx.clock.nowUtc(),
        nonce: 'n-unk-001',
        payload: rfidReading.toPayload(),
        deviceSigner: rogueSigner,
      );
      await expectLater(
        () => iot.ingestSignedTelemetry(
          ctx: adminCtx,
          event: unknownEvent,
          deviceVerifier: rogueSigner,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'IOT_UNAUTHORIZED_DEVICE')),
      );

      // 7. Revoked device -> DEVICE_REVOKED
      await fx.engine.revokeDevice(ctx: adminCtx, deviceId: 'iot-rfid-01');
      final afterRevokeEvent = await DeviceTelemetryEvent.sign(
        eventId: 'tel-rfid-2',
        deviceId: 'iot-rfid-01',
        category: IoTDeviceCategory.rfidReader,
        occurredAt: fx.clock.nowUtc(),
        nonce: 'n-rfid-002',
        payload: rfidReading.toPayload(),
        deviceSigner: rfidSigner,
      );
      await expectLater(
        () => iot.ingestSignedTelemetry(
          ctx: adminCtx,
          event: afterRevokeEvent,
          deviceVerifier: rfidSigner,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'DEVICE_REVOKED')),
      );

      expect(await fx.engine.checkIntegrity(adminCtx), isEmpty);
    });
  });

  group('4. Red Team Round 1 Regression Hardening', () {
    test('F1+F2: fractional discount floor avoids INVALID_LINE_TOTAL and overrideId is single-use across SQLite restart + future issuedAt denied', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      final pos = PosCommerceService(
        engine: fx.engine,
        policy: const PosCommercePolicy(maxCashierDiscountBps: 1000, defaultTaxBps: 0),
      );
      final cashierCtx = fx.ctx(fx.cashierId);
      final shift = await pos.openShift(
        ctx: cashierCtx,
        warehouseNodeId: fx.shopNode.id,
        openingCashMinor: 10000,
      );

      // F1 Repro A: qty 3, unitPriceMinor 333, 10% percent discount, 0% tax -> gross=999, disc=99 (floored <=1000 bps), taxable=900
      final f1SaleA = await pos.checkout(
        ctx: cashierCtx,
        shiftId: shift.id,
        lines: <PosCartLineRequest>[
          PosCartLineRequest(
            itemId: fx.coffeeItem.id,
            nodeId: fx.shopNode.id,
            quantity: 3,
            unitPriceMinor: 333,
            discount: PosDiscount.percentBps(1000),
            taxBps: 0,
          ),
        ],
        tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 900)],
      );
      expect(f1SaleA.sale.status, SaleStatus.completed);
      expect(f1SaleA.sale.totalMinor, 900);

      // F1 Repro B: non-divisible taxable=950 across qty=3 (round(950/3)=317 -> 317*3=951 would crash without .floor())
      final f1SaleB = await pos.checkout(
        ctx: cashierCtx,
        shiftId: shift.id,
        lines: <PosCartLineRequest>[
          PosCartLineRequest(
            itemId: fx.coffeeItem.id,
            nodeId: fx.shopNode.id,
            quantity: 3,
            unitPriceMinor: 333,
            discount: PosDiscount.fixedMinor(49), // 999 - 49 = 950
            taxBps: 0,
          ),
        ],
        tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 950)],
      );
      expect(f1SaleB.sale.status, SaleStatus.completed);
      expect(f1SaleB.sale.totalMinor, 950);

      // F2a: Future-dated issuedAt rejected
      final futureOvr = await SupervisorOverrideToken.issue(
        overrideId: 'ovr-future-1',
        supervisorId: fx.managerId,
        cashierId: fx.cashierId,
        maxApprovedDiscountBps: 2500,
        reason: 'Future dated token',
        issuedAt: fx.clock.nowUtc().add(const Duration(minutes: 5)),
        expiresAt: fx.clock.nowUtc().add(const Duration(minutes: 15)),
        signer: fx.signer,
      );
      await expectLater(
        () => pos.checkout(
          ctx: cashierCtx,
          shiftId: shift.id,
          lines: <PosCartLineRequest>[
            PosCartLineRequest(
              itemId: fx.coffeeItem.id,
              nodeId: fx.shopNode.id,
              quantity: 1,
              unitPriceMinor: 10000,
              discount: PosDiscount.percentBps(2000),
              taxBps: 0,
            ),
          ],
          tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 8000)],
          supervisorOverride: futureOvr,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'SUPERVISOR_OVERRIDE_NOT_YET_VALID')),
      );

      // F2b: Valid single-use override succeeds once, then replay MUST fail even after SQLite cold restart!
      final singleUseOvr = await SupervisorOverrideToken.issue(
        overrideId: 'ovr-once-1',
        supervisorId: fx.managerId,
        cashierId: fx.cashierId,
        maxApprovedDiscountBps: 2500,
        reason: 'One-time 20% discount',
        issuedAt: fx.clock.nowUtc(),
        expiresAt: fx.clock.nowUtc().add(const Duration(minutes: 10)),
        signer: fx.signer,
      );
      await pos.checkout(
        ctx: cashierCtx,
        shiftId: shift.id,
        lines: <PosCartLineRequest>[
          PosCartLineRequest(
            itemId: fx.coffeeItem.id,
            nodeId: fx.shopNode.id,
            quantity: 1,
            unitPriceMinor: 10000,
            discount: PosDiscount.percentBps(2000),
            taxBps: 0,
          ),
        ],
        tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 8000)],
        supervisorOverride: singleUseOvr,
      );

      // Reopen SQLite cold and attempt replay of ovr-once-1
      await fx.storage.close();
      final reopenedStorage = await SqliteInventoryStorage.open(path: fx.dbPath, verifier: fx.signer);
      addTearDown(reopenedStorage.close);
      final reopenedEngine = InventoryEngine(
        eventStore: reopenedStorage.eventStore,
        signer: fx.signer,
        clock: fx.clock,
        ids: RandomIdGenerator(),
        securityMode: SecurityMode.secured,
      );
      await reopenedEngine.rebuildFromStore();
      final reopenedPos = PosCommerceService(
        engine: reopenedEngine,
        policy: const PosCommercePolicy(maxCashierDiscountBps: 1000, defaultTaxBps: 0),
      );
      await expectLater(
        () => reopenedPos.checkout(
          ctx: cashierCtx,
          shiftId: shift.id,
          lines: <PosCartLineRequest>[
            PosCartLineRequest(
              itemId: fx.coffeeItem.id,
              nodeId: fx.shopNode.id,
              quantity: 1,
              unitPriceMinor: 10000,
              discount: PosDiscount.percentBps(2000),
              taxBps: 0,
            ),
          ],
          tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 8000)],
          supervisorOverride: singleUseOvr,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'SUPERVISOR_OVERRIDE_ALREADY_USED')),
      );
    });

    test('F3: closed shift blocks refund before PRRO fiscalize, mixed-disposition same lineId splits nodes atomically, and core rejects phantom/negative restock', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      final prro = PrroFiscalAdapter(clock: fx.clock, signer: fx.signer, isOnline: false);
      final pos = PosCommerceService(
        engine: fx.engine,
        policy: const PosCommercePolicy(defaultTaxBps: 0),
        prroAdapter: prro,
      );
      final cashierCtx = fx.ctx(fx.cashierId);
      final shift = await pos.openShift(
        ctx: cashierCtx,
        warehouseNodeId: fx.shopNode.id,
        openingCashMinor: 50000,
      );

      final sale = await pos.checkout(
        ctx: cashierCtx,
        shiftId: shift.id,
        lines: <PosCartLineRequest>[
          PosCartLineRequest(
            itemId: fx.coffeeItem.id,
            nodeId: fx.shopNode.id,
            quantity: 5,
            unitPriceMinor: 10000,
            taxBps: 0,
          ),
        ],
        tenders: <PosTenderInput>[PosTenderInput(method: PosTenderMethod.cash, amountMinor: 50000)],
      );
      final lineId = sale.sale.lines.single.lineId;

      // F3c: Single processRefund with duplicate lineId split across restockToShelf (2 -> shop) + damagedDefect (2 -> quarantine)
      final splitRef = await pos.processRefund(
        ctx: cashierCtx,
        saleId: sale.sale.id,
        shiftId: shift.id,
        reason: '2 good + 2 damaged from same line',
        lines: <RefundLineRequest>[
          RefundLineRequest(lineId: lineId, quantity: 2, disposition: RefundDisposition.restockToShelf),
          RefundLineRequest(
            lineId: lineId,
            quantity: 2,
            disposition: RefundDisposition.damagedDefect,
            restockNodeId: fx.quarantineNode.id,
          ),
        ],
      );
      expect(splitRef.refundRecord.amountMinor, 40000);
      final shopPl = fx.engine.state
          .activePlacementsForItem(fx.coffeeItem.id)
          .firstWhere((pl) => pl.nodeId == fx.shopNode.id);
      final quarPl = fx.engine.state
          .activePlacementsForItem(fx.coffeeItem.id)
          .firstWhere((pl) => pl.nodeId == fx.quarantineNode.id);
      expect(shopPl.quantity, 17); // 20 - 5 + 2 = 17
      expect(quarPl.quantity, 2); // 0 + 2 = 2

      // F3d: Direct InventoryEngine.processRefund rejects negative or over-sold restock quantities
      await expectLater(
        () => fx.engine.processRefund(
          ctx: cashierCtx,
          saleId: sale.sale.id,
          shiftId: shift.id,
          amountMinor: 5000,
          reason: 'Negative qty attack',
          restockItems: true,
          restockQuantitiesByLineId: <String, double>{lineId: -1.0},
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'INVALID_QUANTITY')),
      );
      await expectLater(
        () => fx.engine.processRefund(
          ctx: cashierCtx,
          saleId: sale.sale.id,
          shiftId: shift.id,
          amountMinor: 5000,
          reason: 'Phantom stock mint attack',
          restockItems: true,
          restockQuantitiesByLineId: <String, double>{lineId: 99.0},
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'REFUND_QTY_EXCEEDED')),
      );

      // F3b: Closed shift fails BEFORE prro.fiscalizeReturn is called (zero orphaned offline PRRO return receipts)
      await pos.closeShiftAndBuildZReport(
        ctx: cashierCtx,
        shiftId: shift.id,
        countedCashMinor: 60000,
      );
      final queueLenBeforeClosedRefund = prro.offlineQueue.length;
      await expectLater(
        () => pos.processRefund(
          ctx: cashierCtx,
          saleId: sale.sale.id,
          shiftId: shift.id,
          reason: 'Refund on closed shift',
          lines: <RefundLineRequest>[
            RefundLineRequest(lineId: lineId, quantity: 1, disposition: RefundDisposition.writeOffScrap),
          ],
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'SHIFT_NOT_OPEN')),
      );
      expect(prro.offlineQueue.length, queueLenBeforeClosedRefund);
    });

    test('F4+F5: stale Wi-Fi snapshot cannot extend grace, untrusted SSID clears trust cache, ERP unit sanitized, IoT nonce replay blocked after restart', () async {
      final fx = await _EnterpriseFixture.create();
      addTearDown(fx.dispose);

      // F4a: Trusted snapshot observed 100s ago only leaves 20s of a 120s grace window (NOT 120s from now!)
      final evaluator = AccessPolicyEvaluator(
        policy: ContextAccessPolicy(allowedSsids: const <String>['Corp-5G'], gracePeriodSeconds: 120),
        clock: fx.clock,
      );
      final oldTrustedTime = fx.clock.nowUtc().subtract(const Duration(seconds: 100));
      evaluator.enforce(
        snapshot: DeviceContextSnapshot(
          deviceId: 'dev-f4',
          wifiSsid: 'Corp-5G',
          observedAt: oldTrustedTime,
        ),
        actorId: fx.cashierId,
        engine: fx.engine,
      );
      fx.clock.advance(const Duration(seconds: 30)); // 130s since observedAt > 120s grace!
      expect(
        () => evaluator.enforce(
          snapshot: DeviceContextSnapshot(
            deviceId: 'dev-f4',
            wifiSsid: null,
            observedAt: fx.clock.nowUtc(),
          ),
          actorId: fx.cashierId,
          engine: fx.engine,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', AccessPolicyErrorCodes.wifiGraceExpired)),
      );

      // F4b: Connecting to untrusted SSID clears cached trust so disconnecting immediately afterwards cannot regain grace
      evaluator.enforce(
        snapshot: DeviceContextSnapshot(
          deviceId: 'dev-f4b',
          wifiSsid: 'Corp-5G',
          observedAt: fx.clock.nowUtc(),
        ),
        actorId: fx.cashierId,
        engine: fx.engine,
      );
      expect(
        () => evaluator.enforce(
          snapshot: DeviceContextSnapshot(
            deviceId: 'dev-f4b',
            wifiSsid: 'Evil-Twin',
            observedAt: fx.clock.nowUtc(),
          ),
          actorId: fx.cashierId,
          engine: fx.engine,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', AccessPolicyErrorCodes.wifiSsidDenied)),
      );
      expect(
        () => evaluator.enforce(
          snapshot: DeviceContextSnapshot(
            deviceId: 'dev-f4b',
            wifiSsid: null,
            observedAt: fx.clock.nowUtc(),
          ),
          actorId: fx.cashierId,
          engine: fx.engine,
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', AccessPolicyErrorCodes.wifiSsidDenied)),
      );

      // F5a: ERP CSV unit formula injection neutralized
      final preview = ErpCsvConnector.previewCsvImport(
        engine: fx.engine,
        ctx: fx.ctx(fx.adminId),
        csvContent: 'sku,name,unit,node_name,quantity\nSKU-U1,Widget,=1+1,Kyiv Front Store,5\n',
      );
      expect(preview.rows.single.unit, "'=1+1");
      expect(preview.warnings, isNotEmpty);

      // F5b: IoT nonce replay blocked even AFTER SQLite cold restart!
      final adminCtx = fx.ctx(fx.adminId);
      final iot = IoTBridgeService(engine: fx.engine);
      final scaleSigner = await Ed25519EnvelopeSigner.generate(keyId: 'scale-f5');
      await iot.registerIoTDevice(
        ctx: adminCtx,
        deviceId: 'iot-scale-f5',
        name: 'Scale F5',
        category: IoTDeviceCategory.smartScale,
        publicKey: scaleSigner.publicKeyBase64,
        boundUserId: fx.adminId,
        nodeId: fx.shopNode.id,
      );
      final ev = await DeviceTelemetryEvent.sign(
        eventId: 'tel-f5-1',
        deviceId: 'iot-scale-f5',
        category: IoTDeviceCategory.smartScale,
        occurredAt: fx.clock.nowUtc(),
        nonce: 'nonce-f5-unique',
        payload: SmartScaleReading(
          nodeId: fx.shopNode.id,
          measuredWeightGrams: 1000,
          unitWeightGrams: 250,
        ).toPayload(),
        deviceSigner: scaleSigner,
      );
      await iot.ingestSignedTelemetry(ctx: adminCtx, event: ev, deviceVerifier: scaleSigner);

      // Reopen SQLite cold and create brand-new IoTBridgeService -> replay MUST STILL fail!
      await fx.storage.close();
      final reopenedStorage = await SqliteInventoryStorage.open(path: fx.dbPath, verifier: fx.signer);
      addTearDown(reopenedStorage.close);
      final reopenedEngine = InventoryEngine(
        eventStore: reopenedStorage.eventStore,
        signer: fx.signer,
        clock: fx.clock,
        ids: RandomIdGenerator(),
        securityMode: SecurityMode.secured,
      );
      await reopenedEngine.rebuildFromStore();
      final reopenedIot = IoTBridgeService(engine: reopenedEngine);
      await expectLater(
        () => reopenedIot.ingestSignedTelemetry(ctx: adminCtx, event: ev, deviceVerifier: scaleSigner),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'IOT_REPLAY_DETECTED')),
      );
    });
  });
}
