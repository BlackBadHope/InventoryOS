import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_enterprise/inventory_enterprise.dart';
import 'package:inventory_mobile_app/app/app.dart';
import 'package:inventory_mobile_app/app/modes/ui_mode.dart';
import 'package:inventory_mobile_app/state/inventory_controller.dart';
import 'package:inventory_mobile_app/state/pos_controller.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MutableTestClock implements Clock {
  _MutableTestClock(this._now);
  DateTime _now;

  void advance(Duration delta) {
    _now = _now.add(delta);
  }

  @override
  DateTime nowUtc() => _now.toUtc();
}

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late String dbPath;
  late EnvelopeSigner signer;
  late _MutableTestClock clock;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('inventoryos_p4_e2e_');
    dbPath = p.join(tempDir.path, 'inventoryos_p4_test.sqlite');
    signer = HmacSha256Signer(
      keyId: 'p4-test-key-v1',
      secret: 'inventoryos-p4-test-signing-secret-32-bytes',
    );
    clock = _MutableTestClock(DateTime.utc(2026, 12, 2, 12, 0, 0));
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

  InventoryBootstrapConfig makeConfig() => InventoryBootstrapConfig(
        dbPath: dbPath,
        signer: signer,
        databaseFactory: databaseFactoryFfiNoIsolate,
        clock: clock,
        deviceId: 'pos-handheld-01',
        backupDirectory: tempDir,
      );

  test(
      'Phase 4 real SQLite E2E: Shift, Discount Limit -> Supervisor Override, '
      'Split Tender, PRRO e-Receipt, ESC/POS & ZPL, Partial Refund (Restock + Defect), '
      'Z-Report, Geofence & Expired-SSID Block, Audit Export/Verify & ERP CSV roundtrip',
      () async {
    final container = ProviderContainer(
      overrides: [
        inventoryBootstrapConfigProvider.overrideWithValue(makeConfig()),
      ],
    );
    addTearDown(() async {
      await container.read(inventoryControllerProvider.notifier).close();
      container.dispose();
    });

    await container.read(inventoryControllerProvider.future);
    final invCtrl = container.read(inventoryControllerProvider.notifier);
    final posCtrl = container.read(posControllerProvider.notifier);

    // Grant pos:refund to Operator via a dedicated RBAC role (no pos:discount_override)
    await invCtrl.engine.createRole(
      ctx: RequestContext(
        actorId: 'user-owner',
        deviceId: invCtrl.deviceId,
        idempotencyKey: 'create-operator-refund-role',
      ),
      name: 'POS Refund Clerk',
      permissions: const [Permissions.posRefund],
      explicitId: 'role-pos-refund',
    );
    await invCtrl.engine.assignUserRole(
      ctx: RequestContext(
        actorId: 'user-owner',
        deviceId: invCtrl.deviceId,
        idempotencyKey: 'assign-operator-refund-role',
      ),
      userId: 'user-operator',
      roleId: 'role-pos-refund',
    );

    // Seed Store node + 2 products with real SQLite stock
    final storeNode = await invCtrl.createNode(
      name: 'Kyiv Flagship Store',
      kind: NodeKind.warehouse,
    );
    final coffeeItem = await invCtrl.receiveNewOrExistingStock(
      sku: 'COF-001',
      name: 'Arabica Beans 1kg',
      nodeId: storeNode.id,
      quantity: 10,
      defaultPriceMinor: 50000, // 500.00 UAH
      currency: 'UAH',
    );

    final cupItem = await invCtrl.receiveNewOrExistingStock(
      sku: 'CUP-002',
      name: 'Thermal Mug',
      nodeId: storeNode.id,
      quantity: 5,
      defaultPriceMinor: 20000, // 200.00 UAH
      currency: 'UAH',
    );

    // Switch active actor to cashier (user-operator — no pos:discount_override)
    await invCtrl.setActiveActor('user-operator');
    expect(invCtrl.activeActorId, 'user-operator');

    // 1. Open Shift with 1,000.00 UAH float
    final shift = await posCtrl.openShift(
      warehouseNodeId: storeNode.id,
      openingCashMinor: 100000,
      currency: 'UAH',
    );
    expect(shift.status, PosShiftStatus.open);

    // 2. Build cart: 2x Arabica (1000 UAH) + 2x Thermal Mug (400 UAH) = 1400 UAH gross
    posCtrl.addToCart(
      itemId: coffeeItem.id,
      nodeId: storeNode.id,
      label: 'Arabica Beans 1kg',
      sku: 'COF-001',
      unitPriceMinor: 50000,
      quantity: 2,
    );
    posCtrl.addToCart(
      itemId: cupItem.id,
      nodeId: storeNode.id,
      label: 'Thermal Mug',
      sku: 'CUP-002',
      unitPriceMinor: 20000,
      quantity: 2,
    );

    // Apply 20% order discount (> 10% cashier limit)
    posCtrl.setOrderDiscount(PosDiscount.percentBps(2000, reason: 'VIP 20%'));
    final totals = container.read(posControllerProvider).computedTotals!;
    expect(totals.grossMinor, 140000);
    expect(totals.effectiveDiscountBps, 2000);
    expect(posCtrl.needsSupervisorOverride, isTrue);

    // 3. Verify Cashier Discount Limit BLOCKS checkout without Supervisor Override
    await expectLater(
      () => posCtrl.checkout(
        shiftId: shift.id,
        tenders: [
          PosTenderInput(
            method: PosTenderMethod.cash,
            amountMinor: totals.netTotalMinor,
          ),
        ],
      ),
      throwsA(
        isA<DomainError>().having((e) => e.code, 'code', 'DISCOUNT_LIMIT_EXCEEDED'),
      ),
    );

    // 4. Supervisor Override issued by user-owner succeeds
    final supervisors = posCtrl.eligibleSupervisors();
    expect(supervisors.any((u) => u.id == 'user-owner'), isTrue);
    final overrideToken = await posCtrl.issueAndAttachSupervisorOverride(
      supervisorId: 'user-owner',
      maxApprovedDiscountBps: 2000,
      reason: 'Approved VIP bundle discount',
    );
    expect(overrideToken.supervisorId, 'user-owner');
    expect(posCtrl.needsSupervisorOverride, isFalse);
    expect(posCtrl.hasValidActiveOverride, isTrue);

    // 5. Split Payment (Cash 600.00 UAH + SoftPOS NFC remainder) -> Atomic SQLite stock deduction + PRRO e-Receipt
    final cashLeg = 60000;
    final softPosLeg = totals.netTotalMinor - cashLeg;
    final checkoutRes = await posCtrl.checkout(
      shiftId: shift.id,
      tenders: [
        PosTenderInput(method: PosTenderMethod.cash, amountMinor: cashLeg),
        PosTenderInput(
          method: PosTenderMethod.softposNfc,
          amountMinor: softPosLeg,
          reference: 'VISA-TAP',
        ),
      ],
      issueFiscalReceipt: true,
      printReceipt: true,
    );

    expect(checkoutRes.sale.status, SaleStatus.completed);
    expect(checkoutRes.tenders.length, 2);
    expect(checkoutRes.prroReceipt, isNotNull);
    expect(checkoutRes.prroReceipt!.taxQrUri, contains('cabinet.tax.gov.ua'));
    expect(checkoutRes.prroReceipt!.queuedOffline, isFalse);
    expect(checkoutRes.printed, isTrue);
    expect(checkoutRes.escPosBytes, isNotNull);
    expect(checkoutRes.escPosBytes!.length, greaterThan(20));

    // Verify real SQLite stock deduction: 10 - 2 = 8 coffee, 5 - 2 = 3 cups
    await invCtrl.reloadFromStorage();
    final afterSaleSnap = await container.read(inventoryControllerProvider.future);
    final coffeeAfterSale = afterSaleSnap.currentInventory
        .firstWhere((r) => r.item.id == coffeeItem.id);
    final cupAfterSale = afterSaleSnap.currentInventory
        .firstWhere((r) => r.item.id == cupItem.id);
    expect(coffeeAfterSale.placement.quantity, 8.0);
    expect(cupAfterSale.placement.quantity, 3.0);

    // Verify ESC/POS explicit reprint + ZPL shelf label bytes written to Bluetooth printer port
    final escPosBytes = await posCtrl.printReceiptForCheckout(checkoutRes);
    expect(escPosBytes.isNotEmpty, isTrue);
    final zplBytes = await posCtrl.printShelfLabel(
      title: 'Arabica Beans 1kg',
      sku: 'COF-001',
      qrData: checkoutRes.prroReceipt!.taxQrUri,
      priceText: '500.00 UAH',
      locationCode: storeNode.name,
      language: LabelLanguage.zpl,
    );
    final zplString = utf8.decode(zplBytes);
    expect(zplString, contains('^XA'));
    expect(zplString, contains('^XZ'));
    expect(posCtrl.printerPort.writtenJobs.length, greaterThanOrEqualTo(3));

    // 6. Partial Refund: 1x Arabica -> restockToShelf, 1x Mug -> damagedDefect
    final coffeeLine =
        checkoutRes.sale.lines.firstWhere((l) => l.itemId == coffeeItem.id);
    final cupLine =
        checkoutRes.sale.lines.firstWhere((l) => l.itemId == cupItem.id);

    final refundRes = await posCtrl.processRefund(
      saleId: checkoutRes.sale.id,
      shiftId: shift.id,
      lines: [
        RefundLineRequest(
          lineId: coffeeLine.lineId,
          quantity: 1,
          disposition: RefundDisposition.restockToShelf,
        ),
        RefundLineRequest(
          lineId: cupLine.lineId,
          quantity: 1,
          disposition: RefundDisposition.damagedDefect,
        ),
      ],
      reason: '1 unopened return + 1 cracked mug',
    );
    expect(refundRes.prroReturnReceipt.fiscalNumber, isNotEmpty);
    expect(refundRes.lineOutcomes.length, 2);

    // Verify stock after partial refund: coffee 8 + 1 = 9 (restocked!), cup stays 3 (damagedDefect!)
    await invCtrl.reloadFromStorage();
    final afterRefundSnap = await container.read(inventoryControllerProvider.future);
    expect(
      afterRefundSnap.currentInventory
          .firstWhere((r) => r.item.id == coffeeItem.id)
          .placement
          .quantity,
      9.0,
    );
    expect(
      afterRefundSnap.currentInventory
          .firstWhere((r) => r.item.id == cupItem.id)
          .placement
          .quantity,
      3.0,
    );

    // 7. Offline PRRO blackout queue + flush test
    posCtrl.setPrroOnline(false);
    posCtrl.addToCart(
      itemId: cupItem.id,
      nodeId: storeNode.id,
      label: 'Thermal Mug',
      sku: 'CUP-002',
      unitPriceMinor: 20000,
      quantity: 1,
    );
    final offlineTotals = container.read(posControllerProvider).computedTotals!;
    final offlineSale = await posCtrl.checkout(
      shiftId: shift.id,
      tenders: [
        PosTenderInput(
          method: PosTenderMethod.qrInstant,
          amountMinor: offlineTotals.netTotalMinor,
        ),
      ],
    );
    expect(offlineSale.prroReceipt!.queuedOffline, isTrue);
    expect(container.read(posControllerProvider).pendingPrroQueueCount, 1);

    posCtrl.setPrroOnline(true);
    final syncedCount = await posCtrl.syncOfflinePrroQueue();
    expect(syncedCount, 1);
    expect(container.read(posControllerProvider).pendingPrroQueueCount, 0);

    // 8. Close Shift Z-Report reconciled directly from Event Log
    final previewZ = await posCtrl.previewShiftZReport(shift.id);
    final zReport = await posCtrl.closeShift(
      shiftId: shift.id,
      countedCashMinor: previewZ.expectedCashMinor - 500, // -5.00 UAH variance
    );
    expect(zReport.status, PosShiftStatus.closed);
    expect(zReport.salesCount, 2);
    expect(zReport.refundsCount, 1);
    expect(zReport.cashVarianceMinor, -500);
    expect(zReport.reportHash, isNotEmpty);

    // 9. Contextual Access Perimeter: Outside-Geofence & Expired-SSID Block (for non-exempt Operator)
    final storeZone = GeofenceZone(
      id: 'kyiv-store',
      name: 'Kyiv Store',
      lat: 50.4501,
      lon: 30.5234,
      radiusMeters: 100.0,
      maxAccuracyMeters: 50.0,
    );
    posCtrl.updatePerimeterPolicy(
      enforce: true,
      allowedSsids: const ['Store-Trusted-WiFi'],
      gracePeriodSeconds: 60,
      zone: storeZone,
      exemptRoles: const ['Owner', 'Admin'],
    );

    // First verify inside store -> allowed (primes trusted Wi-Fi grace timestamp)
    final insideDec = posCtrl.updateDeviceContext(
      wifiSsid: 'Store-Trusted-WiFi',
      gpsLat: 50.4501,
      gpsLon: 30.5234,
      gpsAccuracyMeters: 10.0,
    );
    expect(insideDec.allowed, isTrue);

    // Open a new shift while inside store
    final shift2 = await posCtrl.openShift(
      warehouseNodeId: storeNode.id,
      openingCashMinor: 50000,
    );

    // Move outside GPS geofence (keep trusted Wi-Fi) -> GEOFENCE_VIOLATION blocks checkout!
    final outsideGpsDec = posCtrl.updateDeviceContext(
      wifiSsid: 'Store-Trusted-WiFi',
      gpsLat: 50.4700,
      gpsLon: 30.5500,
      gpsAccuracyMeters: 10.0,
    );
    expect(outsideGpsDec.allowed, isFalse);
    expect(outsideGpsDec.errorCode, AccessPolicyErrorCodes.geofenceViolation);

    posCtrl.addToCart(
      itemId: cupItem.id,
      nodeId: storeNode.id,
      label: 'Thermal Mug',
      sku: 'CUP-002',
      unitPriceMinor: 20000,
      quantity: 1,
    );
    final blockedTotals = container.read(posControllerProvider).computedTotals!;
    await expectLater(
      () => posCtrl.checkout(
        shiftId: shift2.id,
        tenders: [
          PosTenderInput(
            method: PosTenderMethod.cash,
            amountMinor: blockedTotals.netTotalMinor,
          ),
        ],
      ),
      throwsA(
        isA<DomainError>().having(
          (e) => e.code,
          'code',
          AccessPolicyErrorCodes.geofenceViolation,
        ),
      ),
    );

    // Move back inside GPS geofence, drop Wi-Fi, advance clock past 60s grace -> WIFI_GRACE_EXPIRED!
    clock.advance(const Duration(seconds: 90));
    final expiredWifiDec = posCtrl.updateDeviceContext(
      clearWifiSsid: true,
      gpsLat: 50.4501,
      gpsLon: 30.5234,
      gpsAccuracyMeters: 10.0,
    );
    expect(expiredWifiDec.allowed, isFalse);
    expect(expiredWifiDec.errorCode, AccessPolicyErrorCodes.wifiGraceExpired);

    await expectLater(
      () => posCtrl.checkout(
        shiftId: shift2.id,
        tenders: [
          PosTenderInput(
            method: PosTenderMethod.cash,
            amountMinor: blockedTotals.netTotalMinor,
          ),
        ],
      ),
      throwsA(
        isA<DomainError>().having(
          (e) => e.code,
          'code',
          AccessPolicyErrorCodes.wifiGraceExpired,
        ),
      ),
    );

    // 10. Switch to Owner -> Tamper-Evident Audit Export & Verify + ERP CSV Roundtrip
    await invCtrl.setActiveActor('user-owner');

    final auditBundle =
        await posCtrl.exportAudit(format: AuditExportFormat.jsonl);
    expect(auditBundle.manifest.eventCount, greaterThan(5));
    final verifyOk = await posCtrl.verifyAuditBundle(auditBundle);
    expect(verifyOk.isValid, isTrue);

    // Tamper 1 character -> verification MUST catch tampering
    final tamperedBundle = auditBundle.withContent('${auditBundle.content} ');
    final verifyTampered = await posCtrl.verifyAuditBundle(tamperedBundle);
    expect(verifyTampered.isValid, isFalse);
    expect(verifyTampered.issues, isNotEmpty);

    // ERP CSV Export -> Preview -> Import new ERP SKU -> Verify in SQLite!
    final exportedCsv = posCtrl.exportErpCsv();
    expect(exportedCsv, contains('COF-001'));
    expect(exportedCsv, contains('CUP-002'));

    final importCsv = [
      ErpCsvConnector.headers.join(','),
      'ERP-TEA-99,Matcha Tin 200g,bulk,pcs,35000,UAH,Kyiv Flagship Store,warehouse,7,Matcha Tin 200g',
    ].join('\n');

    final preview = posCtrl.previewErpCsv(importCsv);
    expect(preview.isValid, isTrue);
    expect(preview.rows.length, 1);

    final applied = await posCtrl.applyErpCsv(importCsv);
    expect(applied.totalRowsApplied, 1);
    expect(applied.itemTypesCreated, 1);
    expect(applied.itemsCreated, 1);

    await invCtrl.reloadFromStorage();
    final finalSnap = await container.read(inventoryControllerProvider.future);
    final matchaRow = finalSnap.currentInventory
        .firstWhere((r) => r.itemType.sku == 'ERP-TEA-99');
    expect(matchaRow.placement.quantity, 7.0);
    expect(finalSnap.integrityReport.isValid, isTrue);
  });

  testWidgets('POS 2-Tap UI & Manager Enterprise Panel widget integration test',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final container = ProviderContainer(
      overrides: [
        inventoryBootstrapConfigProvider.overrideWithValue(makeConfig()),
      ],
    );
    addTearDown(() async {
      await tester.runAsync(() async {
        await container.read(inventoryControllerProvider.notifier).close();
      });
      container.dispose();
    });

    await tester.runAsync(() async {
      await container.read(inventoryControllerProvider.future);
      final invCtrl = container.read(inventoryControllerProvider.notifier);
      final store = await invCtrl.createNode(
        name: 'Store 1',
        kind: NodeKind.warehouse,
      );
      await invCtrl.receiveNewOrExistingStock(
        sku: 'SKU-UI-1',
        name: 'Espresso Pack',
        nodeId: store.id,
        quantity: 4,
        defaultPriceMinor: 25000,
        currency: 'UAH',
      );
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const InventoryOsApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Switch to POS mode
    await tester.tap(find.byKey(const Key('mode_switcher_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('mode_menu_${UiMode.pos.id}')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('pos_shift_bar')), findsOneWidget);
    expect(find.byKey(const Key('pos_open_shift_btn')), findsOneWidget);

    // Open Shift via UI
    await tester.tap(find.byKey(const Key('pos_open_shift_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pos_open_shift_confirm_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('pos_close_shift_btn')), findsOneWidget);

    // Add item from quick catalog -> Pay Now -> 2-Tap SoftPOS -> e-Receipt QR
    final quickChip = find.textContaining('Espresso Pack');
    expect(quickChip, findsOneWidget);
    await tester.tap(quickChip);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pos_pay_now_cta')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pos_confirm_payment_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('pos_ereceipt_qr')), findsOneWidget);
    expect(find.byKey(const Key('pos_print_receipt_btn')), findsOneWidget);
    expect(find.byKey(const Key('pos_print_label_btn')), findsOneWidget);

    // Close e-Receipt modal
    await tester.tap(find.byIcon(Icons.close_rounded).last);
    await tester.pumpAndSettle();

    // Verify M3 UI: approved override chip exposes onDeleted -> clears override cleanly
    await tester.tap(find.textContaining('Espresso Pack ·'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final invCtrl = container.read(inventoryControllerProvider.notifier);
      final posCtrl = container.read(posControllerProvider.notifier);
      await invCtrl.setActiveActor('user-operator');
      posCtrl.setOrderDiscount(PosDiscount.percentBps(2000, reason: 'UI VIP'));
      await posCtrl.issueAndAttachSupervisorOverride(
        supervisorId: 'user-owner',
        maxApprovedDiscountBps: 2000,
        reason: 'UI approve',
      );
    });
    await tester.pumpAndSettle();
    final chipFinder = find.byKey(const Key('pos_override_approved_chip'));
    expect(chipFinder, findsOneWidget);
    final chipWidget = tester.widget<Chip>(chipFinder);
    expect(chipWidget.onDeleted, isNotNull);
    chipWidget.onDeleted!();
    await tester.pumpAndSettle();
    expect(chipFinder, findsNothing);
    expect(find.byKey(const Key('pos_supervisor_override_btn')), findsOneWidget);

    await tester.runAsync(() async {
      final invCtrl = container.read(inventoryControllerProvider.notifier);
      final posCtrl = container.read(posControllerProvider.notifier);
      posCtrl.clearCart();
      await invCtrl.setActiveActor('user-owner');
    });
    await tester.pumpAndSettle();

    // Switch to Manager -> Enterprise tab
    await tester.tap(find.byKey(const Key('mode_switcher_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('mode_menu_${UiMode.manager.id}')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Охорона / ERP').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('enterprise_perimeter_card')), findsOneWidget);
    expect(find.byKey(const Key('enterprise_audit_export_card')), findsOneWidget);
    expect(find.byKey(const Key('enterprise_erp_csv_card')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  test(
      'Regression M1-M3: concurrent POS_BUSY guard, setCommercePolicy recompute, '
      'and stale/expired supervisor override detection', () async {
    final container = ProviderContainer(
      overrides: [
        inventoryBootstrapConfigProvider.overrideWithValue(makeConfig()),
      ],
    );
    addTearDown(() async {
      await container.read(inventoryControllerProvider.notifier).close();
      container.dispose();
    });

    await container.read(inventoryControllerProvider.future);
    final invCtrl = container.read(inventoryControllerProvider.notifier);
    final posCtrl = container.read(posControllerProvider.notifier);

    final storeNode = await invCtrl.createNode(
      name: 'Regression Store',
      kind: NodeKind.warehouse,
    );
    final item = await invCtrl.receiveNewOrExistingStock(
      sku: 'REG-001',
      name: 'Regression Item',
      nodeId: storeNode.id,
      quantity: 5,
      defaultPriceMinor: 100000, // 1000.00 UAH
      currency: 'UAH',
    );

    await invCtrl.setActiveActor('user-operator');
    final shift = await posCtrl.openShift(
      warehouseNodeId: storeNode.id,
      openingCashMinor: 50000,
    );

    // M2: setCommercePolicy must recompute totals immediately with NEW policy
    posCtrl.addToCart(
      itemId: item.id,
      nodeId: storeNode.id,
      label: 'Regression Item',
      sku: 'REG-001',
      unitPriceMinor: 100000,
      quantity: 1,
    );
    final initialTotals =
        container.read(posControllerProvider).computedTotals!;
    expect(initialTotals.taxMinor, 20000);
    expect(initialTotals.netTotalMinor, 120000);

    posCtrl.setCommercePolicy(const PosCommercePolicy(
      defaultTaxBps: 700,
      maxCashierDiscountBps: 1000,
    ));
    final reducedVatTotals =
        container.read(posControllerProvider).computedTotals!;
    expect(reducedVatTotals.taxMinor, 7000);
    expect(reducedVatTotals.netTotalMinor, 107000);

    posCtrl.setCommercePolicy(const PosCommercePolicy(
      defaultTaxBps: 0,
      maxCashierDiscountBps: 1000,
    ));
    final zeroVatTotals =
        container.read(posControllerProvider).computedTotals!;
    expect(zeroVatTotals.taxMinor, 0);
    expect(zeroVatTotals.netTotalMinor, 100000);

    // M3: override invalidated on actor switch AND on TTL expiry
    posCtrl.setOrderDiscount(PosDiscount.percentBps(2000, reason: 'VIP 20%'));
    expect(posCtrl.needsSupervisorOverride, isTrue);
    expect(posCtrl.hasValidActiveOverride, isFalse);

    await posCtrl.issueAndAttachSupervisorOverride(
      supervisorId: 'user-owner',
      maxApprovedDiscountBps: 2000,
      reason: 'Short TTL override',
      ttl: const Duration(minutes: 5),
    );
    expect(posCtrl.needsSupervisorOverride, isFalse);
    expect(posCtrl.hasValidActiveOverride, isTrue);

    // Actor switch invalidates override for new active actor
    await invCtrl.setActiveActor('user-owner');
    expect(posCtrl.needsSupervisorOverride, isTrue);
    expect(posCtrl.hasValidActiveOverride, isFalse);

    // Switch back -> still valid before TTL
    await invCtrl.setActiveActor('user-operator');
    expect(posCtrl.needsSupervisorOverride, isFalse);
    expect(posCtrl.hasValidActiveOverride, isTrue);

    // Advance clock past 5m TTL -> expired override requires re-approval
    clock.advance(const Duration(minutes: 6));
    expect(posCtrl.needsSupervisorOverride, isTrue);
    expect(posCtrl.hasValidActiveOverride, isFalse);

    // Clear stale override and remove discount for M1 concurrency test
    posCtrl.clearOverride();
    posCtrl.setOrderDiscount(null);

    // M1: concurrent mutations while busy MUST fail with POS_BUSY (no double charge)
    final netMinor =
        container.read(posControllerProvider).computedTotals!.netTotalMinor;
    final firstCheckout = posCtrl.checkout(
      shiftId: shift.id,
      tenders: [
        PosTenderInput(method: PosTenderMethod.cash, amountMinor: netMinor),
      ],
    );
    expect(container.read(posControllerProvider).isBusy, isTrue);

    final dupCheckout = posCtrl.checkout(
      shiftId: shift.id,
      tenders: [
        PosTenderInput(method: PosTenderMethod.cash, amountMinor: netMinor),
      ],
    );
    final dupOpen = posCtrl.openShift(
      warehouseNodeId: storeNode.id,
      openingCashMinor: 10000,
    );
    final dupClose = posCtrl.closeShift(
      shiftId: shift.id,
      countedCashMinor: 50000,
    );
    final dupRefund = posCtrl.processRefund(
      saleId: 'dummy',
      shiftId: shift.id,
      lines: const [],
      reason: 'dup',
    );
    final dupErp = posCtrl.applyErpCsv('');

    final isPosBusy =
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'POS_BUSY'));
    await expectLater(dupCheckout, isPosBusy);
    await expectLater(dupOpen, isPosBusy);
    await expectLater(dupClose, isPosBusy);
    await expectLater(dupRefund, isPosBusy);
    await expectLater(dupErp, isPosBusy);

    final firstResult = await firstCheckout;
    expect(firstResult.sale.status, SaleStatus.completed);
    expect(container.read(posControllerProvider).isBusy, isFalse);

    // Verify stock deducted EXACTLY once (5 - 1 = 4, never 3)
    await invCtrl.reloadFromStorage();
    final snap = await container.read(inventoryControllerProvider.future);
    expect(
      snap.currentInventory
          .firstWhere((r) => r.item.id == item.id)
          .placement
          .quantity,
      4.0,
    );
  });
}
