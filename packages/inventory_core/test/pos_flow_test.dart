import 'package:inventory_core/inventory_core.dart';
import 'package:test/test.dart';

import 'test_fixture.dart';

void main() {
  group('Day-1 Mobile POS Atomic Stock & Refund Flows', () {
    test('sale_completed atomically consumes stock, fulfills reservation, issues fiscal receipt, and prints', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final cashier = fx.ctx(fx.cashierId, deviceId: 'pos-handheld-1');

      final shop = await fx.engine.createNode(ctx: admin, name: 'Front Store', kind: NodeKind.warehouse);
      final coffeeType = await fx.engine.createItemType(
        ctx: admin,
        sku: 'COF-250',
        name: 'Coffee Beans 250g',
        trackingMode: TrackingMode.batch,
        defaultPriceMinor: 15000,
        currency: 'UAH',
      );
      final item = await fx.engine.createItem(ctx: admin, typeId: coffeeType.id, quantity: 10, label: 'Batch Oct');
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: shop.id);
      final res = await fx.engine.reserveItem(ctx: admin, itemId: item.id, quantity: 2, reason: 'VIP Pickup');

      final shift = await fx.engine.openShift(ctx: cashier, warehouseNodeId: shop.id, openingCashMinor: 50000, currency: 'UAH');
      final sale = await fx.engine.createSale(ctx: cashier, shiftId: shift.id, customerRef: 'cust-01');
      // Line 1: 3 units from free stock, Line 2: 2 units fulfilling VIP reservation
      await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 3, unitPriceMinor: 15000, taxMinor: 9000);
      await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 2, unitPriceMinor: 15000, taxMinor: 6000, reservationId: res.reservation.id);

      final draft = fx.engine.state.posSales[sale.id]!;
      expect(draft.totalMinor, 90000);

      // Completing before payment must fail atomically without touching stock
      await expectLater(
        () => fx.engine.completeSale(ctx: cashier, saleId: sale.id),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'INSUFFICIENT_PAYMENT')),
      );
      expect(fx.engine.state.items[item.id]!.quantity, 10);

      await fx.engine.authorizeAndCapturePayment(ctx: cashier, saleId: sale.id, method: PaymentMethod.cash, amountMinor: 90000);
      final completed = await fx.engine.completeSale(ctx: cashier, saleId: sale.id, issueFiscalReceipt: true, printReceipt: true);

      expect(completed.sale.status, SaleStatus.completed);
      expect(completed.fiscalReceipt, isNotNull);
      expect(completed.printed, isTrue);
      expect(fx.printer.printedReceiptIds, contains(completed.fiscalReceipt!.id));
      // All events in sale completion share the SAME causalTransactionId
      final txIds = completed.committedEvents.map((e) => e.causalTransactionId).toSet();
      expect(txIds.length, 1);
      expect(txIds.single, isNotNull);

      // Stock dropped atomically from 10 -> 5 and reservation fulfilled
      expect(fx.engine.state.items[item.id]!.quantity, 5);
      expect(fx.engine.state.reservations[res.reservation.id]!.status, ReservationStatus.fulfilled);
      // Shift cash updated: 50000 opening + 90000 cash sale = 140000 expected
      expect(fx.engine.state.posShifts[shift.id]!.expectedCashMinor, 140000);

      // Refund with atomic restock returns 5 units back to stock (5 -> 10)
      final refund = await fx.engine.processRefund(
        ctx: cashier,
        saleId: sale.id,
        shiftId: shift.id,
        amountMinor: 90000,
        reason: 'Customer return',
        restockItems: true,
      );
      expect(refund.restocked, isTrue);
      expect(fx.engine.state.items[item.id]!.quantity, 10);
      expect(fx.engine.state.posSales[sale.id]!.status, SaleStatus.refunded);
      expect(fx.engine.state.posShifts[shift.id]!.expectedCashMinor, 50000);

      // Close shift with exact cash -> discrepancy 0
      final closedShift = await fx.engine.closeShift(ctx: cashier, shiftId: shift.id, closingCashMinor: 50000);
      expect(closedShift.discrepancyMinor, 0);
      expect(await fx.engine.checkIntegrity(admin), isEmpty);
    });

    test('rejects POS sale completion atomically when stock is insufficient (zero partial writes)', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final cashier = fx.ctx(fx.cashierId, deviceId: 'pos-2');
      final shop = await fx.engine.createNode(ctx: admin, name: 'Shop', kind: NodeKind.warehouse);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'SKU-X', name: 'Gadget', trackingMode: TrackingMode.batch);
      final item = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 2);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: shop.id);

      final shift = await fx.engine.openShift(ctx: cashier, warehouseNodeId: shop.id, openingCashMinor: 0, currency: 'USD');
      final sale = await fx.engine.createSale(ctx: cashier, shiftId: shift.id);
      await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 5, unitPriceMinor: 1000);
      await fx.engine.authorizeAndCapturePayment(ctx: cashier, saleId: sale.id, method: PaymentMethod.nfcTapToPay, amountMinor: 5000);

      final revBefore = fx.engine.currentRevision;
      await expectLater(
        () => fx.engine.completeSale(ctx: cashier, saleId: sale.id),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'INSUFFICIENT_STOCK')),
      );
      expect(fx.engine.currentRevision, revBefore);
      expect(fx.engine.state.items[item.id]!.quantity, 2);
    });

    test('multi-line same-item sale depletion avoids stale placement double-close and depletes cleanly', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final cashier = fx.ctx(fx.cashierId, deviceId: 'pos-3');
      final shop = await fx.engine.createNode(ctx: admin, name: 'Shop', kind: NodeKind.warehouse);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'SKU-DEP', name: 'Filter', trackingMode: TrackingMode.batch);
      final item = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 5);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: shop.id);

      final shift = await fx.engine.openShift(ctx: cashier, warehouseNodeId: shop.id, openingCashMinor: 0, currency: 'UAH');
      final sale = await fx.engine.createSale(ctx: cashier, shiftId: shift.id);
      // Line 1 (2) + Line 2 (3) fully deplete placement (5 -> 0); Line 3 (1) exceeds depleted placement
      await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 2, unitPriceMinor: 1000);
      await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 3, unitPriceMinor: 1000);
      final withThird = await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 1, unitPriceMinor: 1000);
      await fx.engine.authorizeAndCapturePayment(ctx: cashier, saleId: sale.id, method: PaymentMethod.cash, amountMinor: 6000);

      final revBefore = fx.engine.currentRevision;
      await expectLater(
        () => fx.engine.completeSale(ctx: cashier, saleId: sale.id),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'INSUFFICIENT_STOCK')),
      );
      expect(fx.engine.currentRevision, revBefore);
      expect(fx.engine.state.items[item.id]!.quantity, 5);

      // Remove line 3 so lines 1 + 2 = 5 (exact full depletion across 2 lines on same placement)
      await fx.engine.removeSaleItem(
        ctx: cashier,
        saleId: sale.id,
        lineId: withThird.lines.last.lineId,
        reason: 'Trim to available stock',
      );
      final completed = await fx.engine.completeSale(ctx: cashier, saleId: sale.id, issueFiscalReceipt: false);
      expect(completed.sale.status, SaleStatus.completed);
      expect(fx.engine.state.items[item.id]!.quantity, 0);
      expect(fx.engine.state.items[item.id]!.status, ItemStatus.consumed);
      expect(fx.engine.state.activePlacementsForItem(item.id), isEmpty);
      expect(await fx.engine.checkIntegrity(admin), isEmpty);
    });

    test('rejects duplicate reservationId in completeSale and decrements fulfilled reservations across lines', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final cashier = fx.ctx(fx.cashierId, deviceId: 'pos-4');
      final shop = await fx.engine.createNode(ctx: admin, name: 'Shop', kind: NodeKind.warehouse);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'SKU-RES', name: 'Sensor', trackingMode: TrackingMode.batch);
      final item = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 5);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: shop.id);
      final res = await fx.engine.reserveItem(ctx: admin, itemId: item.id, quantity: 3, reason: 'Order #42');

      final shift = await fx.engine.openShift(ctx: cashier, warehouseNodeId: shop.id, openingCashMinor: 0, currency: 'UAH');

      // Part A: Duplicate reservationId in same sale must be rejected atomically
      final dupSale = await fx.engine.createSale(ctx: cashier, shiftId: shift.id);
      await fx.engine.addSaleItem(ctx: cashier, saleId: dupSale.id, itemId: item.id, nodeId: shop.id, quantity: 3, unitPriceMinor: 1000, reservationId: res.reservation.id);
      await fx.engine.addSaleItem(ctx: cashier, saleId: dupSale.id, itemId: item.id, nodeId: shop.id, quantity: 3, unitPriceMinor: 1000, reservationId: res.reservation.id);
      await fx.engine.authorizeAndCapturePayment(ctx: cashier, saleId: dupSale.id, method: PaymentMethod.cash, amountMinor: 6000);

      final revBeforeDup = fx.engine.currentRevision;
      await expectLater(
        () => fx.engine.completeSale(ctx: cashier, saleId: dupSale.id),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'DUPLICATE_RESERVATION_IN_SALE')),
      );
      expect(fx.engine.currentRevision, revBeforeDup);
      expect(fx.engine.state.reservations[res.reservation.id]!.status, ReservationStatus.active);

      // Part B: Line 1 fulfills reservation (3 of 5), Line 2 takes remaining free stock (2 of 5)
      final okSale = await fx.engine.createSale(ctx: cashier, shiftId: shift.id);
      await fx.engine.addSaleItem(ctx: cashier, saleId: okSale.id, itemId: item.id, nodeId: shop.id, quantity: 3, unitPriceMinor: 1000, reservationId: res.reservation.id);
      await fx.engine.addSaleItem(ctx: cashier, saleId: okSale.id, itemId: item.id, nodeId: shop.id, quantity: 2, unitPriceMinor: 1000);
      await fx.engine.authorizeAndCapturePayment(ctx: cashier, saleId: okSale.id, method: PaymentMethod.cash, amountMinor: 5000);

      final completed = await fx.engine.completeSale(ctx: cashier, saleId: okSale.id, issueFiscalReceipt: false);
      expect(completed.sale.status, SaleStatus.completed);
      expect(fx.engine.state.items[item.id]!.quantity, 0);
      expect(fx.engine.state.reservations[res.reservation.id]!.status, ReservationStatus.fulfilled);
      expect(await fx.engine.checkIntegrity(admin), isEmpty);
    });

    test('stockConsumptionEventIds contains real itemConsumed eventIds instead of lineIds', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final cashier = fx.ctx(fx.cashierId, deviceId: 'pos-5');
      final shop = await fx.engine.createNode(ctx: admin, name: 'Shop', kind: NodeKind.warehouse);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'SKU-EVT', name: 'Cable', trackingMode: TrackingMode.batch);
      final item = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 10);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: shop.id);

      final shift = await fx.engine.openShift(ctx: cashier, warehouseNodeId: shop.id, openingCashMinor: 0, currency: 'UAH');
      final sale = await fx.engine.createSale(ctx: cashier, shiftId: shift.id);
      await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 2, unitPriceMinor: 500);
      final draft = await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 3, unitPriceMinor: 500);
      final lineIds = draft.lines.map((l) => l.lineId).toSet();

      await fx.engine.authorizeAndCapturePayment(ctx: cashier, saleId: sale.id, method: PaymentMethod.cash, amountMinor: 2500);
      final completed = await fx.engine.completeSale(ctx: cashier, saleId: sale.id, issueFiscalReceipt: false);

      final consumedEventIds = completed.committedEvents
          .where((e) => e.eventType == DomainEventType.itemConsumed)
          .map((e) => e.eventId)
          .toList();
      expect(consumedEventIds.length, 2);
      expect(completed.sale.stockConsumptionEventIds, equals(consumedEventIds));
      for (final id in completed.sale.stockConsumptionEventIds) {
        expect(lineIds.contains(id), isFalse);
        expect(id.startsWith('evt-'), isTrue);
      }

      final saleCompletedEvent = completed.committedEvents.singleWhere((e) => e.eventType == DomainEventType.saleCompleted);
      expect(saleCompletedEvent.payload['stockConsumptionEventIds'], equals(consumedEventIds));
    });

    test('multi-line same-item refund succeeds with real restockedEventIds', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final cashier = fx.ctx(fx.cashierId, deviceId: 'pos-6');
      final shop = await fx.engine.createNode(ctx: admin, name: 'Shop', kind: NodeKind.warehouse);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'SKU-REF', name: 'Adapter', trackingMode: TrackingMode.batch);
      final item = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 8);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: shop.id);

      final shift = await fx.engine.openShift(ctx: cashier, warehouseNodeId: shop.id, openingCashMinor: 10000, currency: 'UAH');
      final sale = await fx.engine.createSale(ctx: cashier, shiftId: shift.id);
      await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 2, unitPriceMinor: 1000);
      await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 2, unitPriceMinor: 1000);
      final draft = await fx.engine.addSaleItem(ctx: cashier, saleId: sale.id, itemId: item.id, nodeId: shop.id, quantity: 1, unitPriceMinor: 1000);
      final lineIds = draft.lines.map((l) => l.lineId).toSet();

      await fx.engine.authorizeAndCapturePayment(ctx: cashier, saleId: sale.id, method: PaymentMethod.cash, amountMinor: 5000);
      await fx.engine.completeSale(ctx: cashier, saleId: sale.id, issueFiscalReceipt: false);
      expect(fx.engine.state.items[item.id]!.quantity, 3);

      final revBeforeRefund = fx.engine.currentRevision;
      final refund = await fx.engine.processRefund(
        ctx: cashier,
        saleId: sale.id,
        shiftId: shift.id,
        amountMinor: 5000,
        reason: 'Multi-line full return',
        restockItems: true,
      );

      expect(refund.restocked, isTrue);
      expect(fx.engine.state.items[item.id]!.quantity, 8);
      final activePls = fx.engine.state.activePlacementsForItem(item.id);
      expect(activePls.length, 1);
      expect(activePls.single.quantity, 8);

      final refundEvents = (await fx.eventStore.readAll()).where((e) => e.revision > revBeforeRefund).toList();
      final receivedEventIds = refundEvents
          .where((e) => e.eventType == DomainEventType.itemReceived)
          .map((e) => e.eventId)
          .toList();
      expect(receivedEventIds.length, 3);
      expect(refund.restockedEventIds, equals(receivedEventIds));
      for (final id in refund.restockedEventIds) {
        expect(lineIds.contains(id), isFalse);
        expect(id.startsWith('evt-'), isTrue);
      }
      expect(await fx.engine.checkIntegrity(admin), isEmpty);
    });
  });
}
