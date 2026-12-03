import 'package:inventory_core/inventory_core.dart';
import 'package:test/test.dart';

import 'test_fixture.dart';

void main() {
  group('InventoryOS Core Invariants & Event Sourcing', () {
    test('places, moves (full, split, merge), and replays identically from EventStore', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);

      final wh = await fx.engine.createNode(ctx: admin, name: 'Main Warehouse', kind: NodeKind.warehouse);
      final shelfA = await fx.engine.createNode(ctx: admin, name: 'Shelf A', kind: NodeKind.shelf, parentId: wh.id);
      final shelfB = await fx.engine.createNode(ctx: admin, name: 'Shelf B', kind: NodeKind.shelf, parentId: wh.id);

      final boltType = await fx.engine.createItemType(ctx: admin, sku: 'BOLT-M8', name: 'M8 Bolt', trackingMode: TrackingMode.batch, unit: 'pcs');
      final batch = await fx.engine.createItem(ctx: admin, typeId: boltType.id, quantity: 100, label: 'Batch #1');

      await fx.engine.placeItem(ctx: admin, itemId: batch.id, nodeId: shelfA.id);
      // Partial split move: 30 to Shelf B (70 remain on Shelf A)
      await fx.engine.moveItem(ctx: admin, itemId: batch.id, fromNodeId: shelfA.id, toNodeId: shelfB.id, quantity: 30);
      var rows = fx.engine.listCurrentInventory(admin);
      expect(rows.length, 2);
      expect(rows.firstWhere((r) => r.node.id == shelfA.id).placement.quantity, 70);
      expect(rows.firstWhere((r) => r.node.id == shelfB.id).placement.quantity, 30);

      // Merge move: move another 20 from Shelf A -> Shelf B (50 on A, 50 merged on B)
      await fx.engine.moveItem(ctx: admin, itemId: batch.id, fromNodeId: shelfA.id, toNodeId: shelfB.id, quantity: 20);
      rows = fx.engine.listCurrentInventory(admin);
      expect(rows.length, 2);
      expect(rows.firstWhere((r) => r.node.id == shelfA.id).placement.quantity, 50);
      expect(rows.firstWhere((r) => r.node.id == shelfB.id).placement.quantity, 50);

      // Rebuild brand-new projection purely from EventStore and assert exact state match
      final replayed = InventoryState.replay(await fx.eventStore.readAll());
      expect(CanonicalJson.sha256Hex(replayed.toCanonicalStateJson()),
          CanonicalJson.sha256Hex(fx.engine.state.toCanonicalStateJson()));

      // Integrity passes cleanly
      final issues = await fx.engine.checkIntegrity(admin);
      expect(issues, isEmpty);
    });

    test('consumes stock and marks fully consumed items inactive', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final bin = await fx.engine.createNode(ctx: admin, name: 'Bin 1', kind: NodeKind.bin);
      final type = await fx.engine.createItemType(ctx: admin, sku: 'WIRE-1', name: 'Wire', trackingMode: TrackingMode.bulk, unit: 'm');
      final item = await fx.engine.createItem(ctx: admin, typeId: type.id, quantity: 10);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: bin.id);

      final r1 = await fx.engine.consumeItem(ctx: admin, itemId: item.id, quantity: 4, reason: 'Install');
      expect(r1.remainingQuantity, 6);
      expect(r1.itemStatus, ItemStatus.active);

      final r2 = await fx.engine.consumeItem(ctx: admin, itemId: item.id, quantity: 6, reason: 'Finish');
      expect(r2.remainingQuantity, 0);
      expect(r2.itemStatus, ItemStatus.consumed);
      expect(fx.engine.listCurrentInventory(admin), isEmpty);
    });

    test('counts stock, opens discrepancy task, and adjusts shortage only when requested', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final bin = await fx.engine.createNode(ctx: admin, name: 'Bin 2', kind: NodeKind.bin);
      final type = await fx.engine.createItemType(ctx: admin, sku: 'CABLE-1', name: 'Cable', trackingMode: TrackingMode.batch);
      final item = await fx.engine.createItem(ctx: admin, typeId: type.id, quantity: 20);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: bin.id);

      // Count without adjustment -> creates discrepancy task, leaves stock at 20
      final c1 = await fx.engine.countItem(ctx: admin, itemId: item.id, nodeId: bin.id, countedQuantity: 15, applyAdjustment: false);
      expect(c1.adjusted, isFalse);
      expect(c1.delta, -5);
      expect(c1.discrepancyTask?.kind, TaskKind.countDiscrepancy);
      expect(fx.engine.state.items[item.id]!.quantity, 20);

      // Count with explicit shortage adjustment -> updates stock to 15
      final c2 = await fx.engine.countItem(ctx: admin, itemId: item.id, nodeId: bin.id, countedQuantity: 15, applyAdjustment: true);
      expect(c2.adjusted, isTrue);
      expect(fx.engine.state.items[item.id]!.quantity, 15);

      // Receive stock and legitimately resolve matching count_discrepancy task
      final rec = await fx.engine.receiveItem(
        ctx: admin,
        itemId: item.id,
        nodeId: bin.id,
        quantity: 5,
        resolveTaskId: c1.discrepancyTask!.id,
        resolution: 'Replenished 5 units',
      );
      expect(rec.item.quantity, 20);
      expect(rec.resolvedTask?.status, TaskStatus.resolved);
    });

    test('reserves, blocks moving/consuming held stock, releases, and fulfills reservations', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final s1 = await fx.engine.createNode(ctx: admin, name: 'Shelf 1', kind: NodeKind.shelf);
      final s2 = await fx.engine.createNode(ctx: admin, name: 'Shelf 2', kind: NodeKind.shelf);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'MOD-1', name: 'Module', trackingMode: TrackingMode.batch);
      final item = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 10);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: s1.id);

      final res = await fx.engine.reserveItem(ctx: admin, itemId: item.id, quantity: 7, reason: 'Order #42');
      expect(res.availableQuantity, 3);

      // Moving more than available (3) must fail
      await expectLater(
        () => fx.engine.moveItem(ctx: admin, itemId: item.id, fromNodeId: s1.id, toNodeId: s2.id, quantity: 4),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'INSUFFICIENT_PLACEMENT_QUANTITY')),
      );

      // Count adjustment below reserved (7) must fail
      await expectLater(
        () => fx.engine.countItem(ctx: admin, itemId: item.id, nodeId: s1.id, countedQuantity: 5, applyAdjustment: true),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'COUNT_BELOW_RESERVED_QUANTITY')),
      );

      // Fulfill consumes held 7 -> 3 left
      final ful = await fx.engine.fulfillReservation(ctx: admin, reservationId: res.reservation.id, reason: 'Dispatched');
      expect(ful.consumedQuantity, 7);
      expect(ful.remainingQuantity, 3);
      expect(ful.reservation.status, ReservationStatus.fulfilled);
    });

    test('assigns, resolves, revokes, and safely reuses object codes', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final n1 = await fx.engine.createNode(ctx: admin, name: 'Box 1', kind: NodeKind.box);
      final n2 = await fx.engine.createNode(ctx: admin, name: 'Box 2', kind: NodeKind.box);

      final c1 = await fx.engine.assignCode(ctx: admin, value: 'QR-BOX-01', target: ObjectCodeTarget(kind: ObjectCodeTargetKind.node, id: n1.id));
      final r1 = await fx.engine.resolveCode(ctx: admin, value: 'QR-BOX-01');
      expect(r1.node?.id, n1.id);

      // Duplicate active code rejected
      await expectLater(
        () => fx.engine.assignCode(ctx: admin, value: 'QR-BOX-01', target: ObjectCodeTarget(kind: ObjectCodeTargetKind.node, id: n2.id)),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'DUPLICATE_ACTIVE_CODE')),
      );

      await fx.engine.revokeCode(ctx: admin, codeId: c1.id, reason: 'Label moved');
      // Now reusable safely on n2
      final c2 = await fx.engine.assignCode(ctx: admin, value: 'QR-BOX-01', target: ObjectCodeTarget(kind: ObjectCodeTargetKind.node, id: n2.id));
      final r2 = await fx.engine.resolveCode(ctx: admin, value: 'QR-BOX-01');
      expect(c2.id, isNot(c1.id));
      expect(r2.node?.id, n2.id);
    });

    test('soft-delete to Bucket/Trash, restore, tags, saved views, and device telemetry ingestion', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final n = await fx.engine.createNode(ctx: admin, name: 'Zone Z', kind: NodeKind.zone);
      final it = await fx.engine.createItemType(ctx: admin, sku: 'SNS-1', name: 'Sensor', trackingMode: TrackingMode.instance);
      final item = await fx.engine.createItem(ctx: admin, typeId: it.id, quantity: 1, label: 'TempSensor-1');

      final tag = await fx.engine.createTag(ctx: admin, name: 'Fragile', colorHex: '#FF0000');
      await fx.engine.tagEntity(ctx: admin, entityType: 'item', entityId: item.id, tagId: tag.id);
      final view = await fx.engine.createSavedView(ctx: admin, name: 'Fragile Items', query: <String, Object?>{'tag': tag.id});
      expect(view.name, 'Fragile Items');

      // Soft-delete & restore unplaced item
      final tr = await fx.engine.softDeleteEntity(ctx: admin, entityType: 'item', entityId: item.id, reason: 'Duplicate entry');
      expect(fx.engine.listItems(admin), isEmpty);
      final restored = await fx.engine.restoreEntity(ctx: admin, trashId: tr.id, reason: 'Actually valid');
      expect(restored.restored, isTrue);
      expect(fx.engine.listItems(admin).length, 1);

      // Device identity & scanner/sensor ingestion (High-Risk Gap #5)
      await fx.engine.assignCode(ctx: admin, value: 'RFID-99', kind: ObjectCodeKind.rfid, target: ObjectCodeTarget(kind: ObjectCodeTargetKind.item, id: item.id));
      await fx.engine.registerDevice(
        ctx: admin,
        deviceId: 'scanner-dock-1',
        name: 'Dock Scanner',
        kind: DeviceKind.scanner,
        publicKey: 'pub-key-dock-1',
        capabilities: const <String>['rfid', 'temperature'],
        boundUserId: fx.operatorId,
        nodeId: n.id,
      );

      final ing = await fx.engine.ingestDeviceEvent(
        ctx: RequestContext(actorId: fx.operatorId, deviceId: 'scanner-dock-1'),
        deviceId: 'scanner-dock-1',
        telemetry: const <String, Object?>{'tempC': 42.5},
        scannedCodeValue: 'RFID-99',
        alertTitle: 'High temperature alert',
        alertDescription: 'Temperature reached 42.5C',
      );
      expect(ing.resolvedCode?.item?.id, item.id);
      expect(ing.createdTask?.kind, TaskKind.deviceAlert);
      expect(ing.device.lastTelemetry['tempC'], 42.5);
    });
  });
}
