import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_mobile_app/app/app.dart';
import 'package:inventory_mobile_app/app/l10n/app_locale.dart';
import 'package:inventory_mobile_app/app/modes/ui_mode.dart';
import 'package:inventory_mobile_app/state/inventory_controller.dart';
import 'package:inventory_mobile_app/state/preferences_provider.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late String dbPath;
  late EnvelopeSigner signer;
  late FixedClock clock;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('inventoryos_mobile_test_');
    dbPath = p.join(tempDir.path, 'inventoryos_test.sqlite');
    signer = HmacSha256Signer(
      keyId: 'test-key-v1',
      secret: 'inventoryos-test-signing-secret-32-bytes-ok',
    );
    clock = FixedClock(DateTime.utc(2026, 12, 1, 10, 0, 0));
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
        deviceId: 'test-device-1',
        backupDirectory: tempDir,
      );

  test('UAH/USD/EUR currency formatting & UK default locale', () {
    expect(AppCurrency.uah.formatMinor(12550), '125.50 ₴');
    expect(AppCurrency.usd.formatMinor(10000, alreadyInCurrency: true), '\$100.00');
    expect(AppCurrency.eur.formatMinor(10000, alreadyInCurrency: true), '€100.00');
    expect(AppCurrency.usd.formatMinor(100000), '\$24.00');
    expect(AppCurrency.eur.formatMinor(100000), '€22.00');
  });

  testWidgets('UK default, EN/RU switching, UAH/USD/EUR, and all 4 UI modes',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 900));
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

    await tester.runAsync(() => container.read(inventoryControllerProvider.future));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const InventoryOsApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Default UK locale + Home mode
    expect(find.textContaining('Дім / Особистий'), findsOneWidget);
    expect(find.text('Огляд'), findsWidgets);
    expect(find.text('Кошик'), findsWidgets);

    // Open Settings -> switch language to EN and currency to USD
    await tester.tap(find.byKey(const Key('open_settings_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('EN · English'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);

    await tester.tap(find.text('USD (\$)'));
    await tester.pumpAndSettle();

    // Switch to RU
    await tester.tap(find.text('RU · Русский'));
    await tester.pumpAndSettle();
    expect(find.text('Настройки'), findsOneWidget);

    // Switch back to EN for assertions on all 4 structural UI modes
    await tester.tap(find.text('EN · English'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();

    // Switch across Warehouse, POS, Manager modes
    for (final entry in [
      (UiMode.warehouse, 'Warehouse / Operator', 'Hierarchy'),
      (UiMode.pos, 'Mobile POS', 'Shift Closed'),
      (UiMode.manager, 'Manager', 'Integrity'),
    ]) {
      await tester.tap(find.byKey(const Key('mode_switcher_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('mode_menu_${entry.$1.id}')));
      await tester.pumpAndSettle();
      expect(find.textContaining(entry.$2), findsWidgets);
      expect(find.text(entry.$3), findsWidgets);
    }

    // Dispose widget tree cleanly so SQLite closes
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  test('End-to-end real SQLite lifecycle + reopen verification', () async {
    final container = ProviderContainer(
      overrides: [
        inventoryBootstrapConfigProvider.overrideWithValue(makeConfig()),
      ],
    );
    addTearDown(() async {
      await container.read(inventoryControllerProvider.notifier).close();
      container.dispose();
    });

    final initial = await container.read(inventoryControllerProvider.future);
    final ctrl = container.read(inventoryControllerProvider.notifier);

    expect(initial.integrityReport.isValid, isTrue);
    expect(initial.activeActorId, 'user-owner');

    // 1. Hierarchy: warehouse -> room -> shelf
    final wh = await ctrl.createNode(
      name: 'Main Warehouse',
      kind: NodeKind.warehouse,
      assignCodeValue: 'QR-WH-01',
    );
    final room = await ctrl.createNode(
      name: 'Room A',
      kind: NodeKind.room,
      parentId: wh.id,
    );
    final shelf1 = await ctrl.createNode(
      name: 'Shelf 1',
      kind: NodeKind.shelf,
      parentId: room.id,
    );
    final shelf2 = await ctrl.createNode(
      name: 'Shelf 2',
      kind: NodeKind.shelf,
      parentId: room.id,
    );

    // 2. Bucket quick capture -> 1-tap place + Trash soft-delete & restore
    final bucketItem = await ctrl.quickCaptureToBucket(
      title: 'USB-C Hub',
      sku: 'HUB-01',
      quantity: 1,
      defaultPriceMinor: 45000,
    );
    var snap = container.read(inventoryControllerProvider).requireValue;
    expect(snap.bucketItems.any((i) => i.id == bucketItem.id), isTrue);

    final trashTarget = await ctrl.quickCaptureToBucket(
      title: 'Broken Cable',
      sku: 'CABLE-OLD',
      quantity: 1,
    );
    final trashEntry = await ctrl.softDeleteEntity(
      entityType: 'item',
      entityId: trashTarget.id,
      reason: 'Damaged',
    );
    snap = container.read(inventoryControllerProvider).requireValue;
    expect(snap.activeTrash.any((t) => t.id == trashEntry.id), isTrue);

    await ctrl.restoreEntity(trashId: trashEntry.id, reason: 'Repaired');
    snap = container.read(inventoryControllerProvider).requireValue;
    expect(snap.activeTrash.any((t) => t.id == trashEntry.id), isFalse);
    expect(snap.items.any((i) => i.id == trashTarget.id && !i.deleted), isTrue);

    // Place bucketItem into shelf1
    await ctrl.placeItem(
      itemId: bucketItem.id,
      nodeId: shelf1.id,
      reason: 'Placed from bucket',
    );
    snap = container.read(inventoryControllerProvider).requireValue;
    expect(snap.bucketItems.any((i) => i.id == bucketItem.id), isFalse);

    // 3. Tags & Saved Views
    final tag = await ctrl.createTag('priority');
    await ctrl.tagEntity(entityType: 'item', entityId: bucketItem.id, tagId: tag.id);
    final view = await ctrl.createSavedView(
      name: 'Priority Gear',
      query: {'q': 'USB', 'tagId': tag.id},
    );
    snap = container.read(inventoryControllerProvider).requireValue;
    expect(snap.tagsForEntity(bucketItem.id).map((t) => t.id), contains(tag.id));
    expect(snap.savedViews.any((v) => v.id == view.id), isTrue);

    // 4. QR/Barcode assign, resolve & revoke
    final itemCode = await ctrl.assignCode(
      value: 'BAR-HUB-999',
      kind: ObjectCodeKind.barcode,
      target: ObjectCodeTarget(kind: ObjectCodeTargetKind.item, id: bucketItem.id),
    );
    final resolved = await ctrl.resolveCode('BAR-HUB-999');
    expect(resolved.item?.id, bucketItem.id);
    await ctrl.revokeCode(codeId: itemCode.id, reason: 'Relabeled');
    await expectLater(
      ctrl.resolveCode('BAR-HUB-999'),
      throwsA(isA<DomainError>()),
    );

    // 5. Full Warehouse Operations: Receive, Move, Split, Reserve, Release, Fulfill, Consume, Count discrepancy
    final bolts = await ctrl.receiveNewOrExistingStock(
      name: 'M6 Bolts Pack',
      sku: 'BOLT-M6',
      nodeId: shelf1.id,
      quantity: 20,
      defaultPriceMinor: 25000,
      currency: 'UAH',
    );
    // Split 8 units from shelf1 -> shelf2 (12 remain on shelf1, 8 on shelf2)
    await ctrl.moveOrSplitItem(
      itemId: bolts.id,
      fromNodeId: shelf1.id,
      toNodeId: shelf2.id,
      quantity: 8,
      reason: 'Split batch across shelves',
    );
    // Reserve 4 on shelf1 then release
    final res1 = await ctrl.reserveItem(
      itemId: bolts.id,
      fromNodeId: shelf1.id,
      quantity: 4,
      reason: 'Order #1',
    );
    await ctrl.releaseReservation(
      reservationId: res1.reservation.id,
      reason: 'Order #1 cancelled',
    );
    // Reserve 3 on shelf1 then fulfill (shelf1 drops 12 -> 9)
    final res2 = await ctrl.reserveItem(
      itemId: bolts.id,
      fromNodeId: shelf1.id,
      quantity: 3,
      reason: 'Order #2',
    );
    await ctrl.fulfillReservation(
      reservationId: res2.reservation.id,
      reason: 'Shipped Order #2',
    );
    // Consume 2 from shelf2 (shelf2 drops 8 -> 6)
    await ctrl.consumeItem(
      itemId: bolts.id,
      fromNodeId: shelf2.id,
      quantity: 2,
      reason: 'Internal use',
    );
    // Count shelf2 expecting 6, actually counted 9 (+3 overage -> creates count_discrepancy task)
    final countRes = await ctrl.countItem(
      itemId: bolts.id,
      nodeId: shelf2.id,
      countedQuantity: 9,
      reason: 'Cycle count overage',
    );
    expect(countRes.delta, 3);
    expect(countRes.discrepancyTask, isNotNull);
    expect(countRes.discrepancyTask!.kind, TaskKind.countDiscrepancy);

    // Resolve overage via Receive
    await ctrl.receiveNewOrExistingStock(
      existingItemId: bolts.id,
      nodeId: shelf2.id,
      quantity: 3,
      reason: 'Receive count overage',
      resolveTaskId: countRes.discrepancyTask!.id,
      resolution: 'Overage received +3',
    );
    snap = container.read(inventoryControllerProvider).requireValue;
    final resolvedTask = snap.tasks.firstWhere((t) => t.id == countRes.discrepancyTask!.id);
    expect(resolvedTask.status, TaskStatus.resolved);

    // 6. POS Shift + Atomic Sale + Close Shift
    final shift = await ctrl.openShift(
      warehouseNodeId: wh.id,
      openingCashMinor: 50000,
      currency: 'UAH',
    );
    final sale = await ctrl.createSale(shiftId: shift.id);
    await ctrl.addSaleItem(
      saleId: sale.id,
      itemId: bolts.id,
      nodeId: shelf2.id,
      quantity: 2,
      unitPriceMinor: 25000,
    );
    final completed = await ctrl.payAndCompleteSale(
      saleId: sale.id,
      method: PaymentMethod.cash,
    );
    expect(completed.sale.status, SaleStatus.completed);
    expect(completed.fiscalReceipt, isNotNull);

    await ctrl.closeShift(
      shiftId: shift.id,
      closingCashMinor: 100000,
      notes: 'End of day',
    );

    // 7. Actor Audit Trail + Integrity + JSON Backup & Validated Restore
    final audit = await ctrl.getActorAuditTrail('user-owner');
    expect(audit.length, greaterThan(10));

    final exported = await ctrl.exportBackup(writeFile: true);
    expect(exported.file, isNotNull);
    expect(await exported.file!.exists(), isTrue);
    final revBeforeMutate =
        container.read(inventoryControllerProvider).requireValue.revision;

    // Add one extra node, then restore backup and verify rollback to exact backup revision
    await ctrl.createNode(name: 'Ephemeral Node', kind: NodeKind.bin, parentId: shelf1.id);
    expect(
      container.read(inventoryControllerProvider).requireValue.revision,
      greaterThan(revBeforeMutate),
    );

    final restored = await ctrl.restoreBackup(exported.json);
    expect(restored.latestRevision, revBeforeMutate);

    final report = await ctrl.runIntegrityCheck();
    expect(report.isValid, isTrue);

    await ctrl.close();

    // 8. Reopen SAME SQLite temp DB file in a fresh ProviderContainer
    final reopenedContainer = ProviderContainer(
      overrides: [
        inventoryBootstrapConfigProvider.overrideWithValue(makeConfig()),
      ],
    );
    addTearDown(() async {
      await reopenedContainer.read(inventoryControllerProvider.notifier).close();
      reopenedContainer.dispose();
    });
    final reopenedSnap =
        await reopenedContainer.read(inventoryControllerProvider.future);
    expect(reopenedSnap.integrityReport.isValid, isTrue);
    expect(reopenedSnap.revision, revBeforeMutate);
    expect(reopenedSnap.nodes.any((n) => n.name == 'Main Warehouse'), isTrue);
    expect(reopenedSnap.nodes.any((n) => n.name == 'Ephemeral Node'), isFalse);
    expect(reopenedSnap.sales.any((s) => s.status == SaleStatus.completed), isTrue);
    await reopenedContainer.read(inventoryControllerProvider.notifier).close();
  });

  testWidgets('UI smoke: Quick capture -> Bucket -> Scanner manual resolve -> Integrity',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 900));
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

    await tester.runAsync(() => container.read(inventoryControllerProvider.future));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const InventoryOsApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Quick capture via Home Overview bar
    await tester.enterText(find.byKey(const Key('quick_capture_input')), 'Thermal Printer');
    await tester.tap(find.byKey(const Key('quick_capture_submit')));
    await tester.runAsync(() async {
      for (var i = 0; i < 60; i++) {
        final hasItem = container
            .read(inventoryControllerProvider)
            .value
            ?.bucketItems
            .any((it) => it.label == 'Thermal Printer') ?? false;
        if (hasItem) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    });
    await tester.pumpAndSettle();

    expect(
      container
          .read(inventoryControllerProvider)
          .requireValue
          .bucketItems
          .any((i) => i.label == 'Thermal Printer'),
      isTrue,
    );

    // Seed node + QR code via controller and resolve via Warehouse Scanner UI
    final ctrl = container.read(inventoryControllerProvider.notifier);
    await tester.runAsync(() => ctrl.createNode(
          name: 'Zone Alpha',
          kind: NodeKind.zone,
          assignCodeValue: 'QR-ZONE-A',
        ));
    await tester.pumpAndSettle();

    // Switch to Warehouse mode -> Scanner tab
    container.read(uiModeProvider.notifier).setMode(UiMode.warehouse);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сканер'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('scanner_manual_input')), 'QR-ZONE-A');
    await tester.tap(find.byKey(const Key('scanner_resolve_button')));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
      if (find.byKey(const Key('scan_result_card')).evaluate().isNotEmpty) {
        break;
      }
    }
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('scan_result_card')), findsOneWidget);
    expect(find.textContaining('Zone Alpha'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
