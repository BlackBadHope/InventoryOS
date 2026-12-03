import 'package:inventory_core/inventory_core.dart';
import 'package:test/test.dart';

import 'test_fixture.dart';

void main() {
  group('HLC, Ed25519/HMAC Crypto & Causal Offline Sync', () {
    test('HLC monotonic tick, causal receive, and drift guard', () {
      var a = Hlc.initial('dev-a', 1000);
      a = a.tick(1000);
      expect(a.physicalMs, 1000);
      expect(a.logical, 1);

      final b = Hlc(physicalMs: 1000, logical: 5, nodeId: 'dev-b');
      final merged = a.receive(b, 1000);
      expect(merged.physicalMs, 1000);
      expect(merged.logical, 6);
      expect(merged > b, isTrue);

      final parsed = Hlc.parse(merged.toCanonicalString());
      expect(parsed, merged);

      // Drift guard rejects far-future clocks
      final farFuture = Hlc(physicalMs: 9999999, logical: 0, nodeId: 'bad-dev');
      expect(
        () => a.receive(farFuture, 1000),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'HLC_DRIFT_EXCEEDED')),
      );
    });

    test('Ed25519EnvelopeSigner signs and verifies event envelopes end-to-end', () async {
      final edSigner = await Ed25519EnvelopeSigner.generate(keyId: 'ed-dev-1');
      final store = InMemoryEventStore();
      final engine = InventoryEngine(
        eventStore: store,
        signer: edSigner,
        securityMode: SecurityMode.bootstrap,
      );
      const ctx = RequestContext(deviceId: 'ed-dev-1');
      await engine.createNode(ctx: ctx, name: 'Ed25519 Vault', kind: NodeKind.warehouse);

      final log = await store.readAll();
      expect(log.length, 1);
      expect(log.single.signature.algorithm, 'ed25519');
      expect(await log.single.verifyIntegrity(edSigner), isTrue);
    });

    test('two offline devices concurrently reserving/moving same item trigger causal conflict + sync_conflict Task', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final s1 = await fx.engine.createNode(ctx: admin, name: 'Shelf 1', kind: NodeKind.shelf);
      final s2 = await fx.engine.createNode(ctx: admin, name: 'Shelf 2', kind: NodeKind.shelf);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'CPU-1', name: 'CPU', trackingMode: TrackingMode.batch);
      final item = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 10);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: s1.id);

      final baseRev = fx.engine.currentRevision;
      final baseVer = fx.engine.state.items[item.id]!.version;
      final nowMs = fx.clock.nowUtc().millisecondsSinceEpoch;

      // Device 1 succeeds moving 8 units to Shelf 2
      final push1 = await fx.syncEngine.push(
        SyncPushRequest(
          deviceId: 'dev-op-1',
          actorId: fx.operatorId,
          clientHlc: Hlc(physicalMs: nowMs, logical: 1, nodeId: 'dev-op-1'),
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'op-d1-move',
              type: 'move_item',
              originDeviceId: 'dev-op-1',
              actorId: fx.operatorId,
              baseRevision: baseRev,
              targetEntityId: item.id,
              expectedEntityVersion: baseVer,
              clientHlc: Hlc(physicalMs: nowMs, logical: 1, nodeId: 'dev-op-1'),
              payload: <String, Object?>{'itemId': item.id, 'fromNodeId': s1.id, 'toNodeId': s2.id, 'quantity': 8},
            ),
          ],
        ),
        authToken: 'tok-op-1',
      );
      expect(push1.outcomes.single.status, SyncOutcomeStatus.applied);

      // Device 2 (offline at baseRev/baseVer) tries to reserve 6 units from Shelf 1 -> CAUSAL CONFLICT!
      final push2 = await fx.syncEngine.push(
        SyncPushRequest(
          deviceId: 'dev-op-2',
          actorId: fx.operatorId,
          clientHlc: Hlc(physicalMs: nowMs, logical: 2, nodeId: 'dev-op-2'),
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'op-d2-res',
              type: 'reserve_item',
              originDeviceId: 'dev-op-2',
              actorId: fx.operatorId,
              baseRevision: baseRev,
              targetEntityId: item.id,
              expectedEntityVersion: baseVer,
              clientHlc: Hlc(physicalMs: nowMs, logical: 2, nodeId: 'dev-op-2'),
              payload: <String, Object?>{'itemId': item.id, 'fromNodeId': s1.id, 'quantity': 6, 'reason': 'Offline Order'},
            ),
          ],
        ),
        authToken: 'tok-op-2',
      );

      final outcome2 = push2.outcomes.single;
      expect(outcome2.status, SyncOutcomeStatus.conflict);
      expect(outcome2.conflict?.conflictType, SyncConflictType.causalVersionConflict);
      expect(outcome2.conflict?.conflictTaskId, isNotNull);

      final conflictTask = fx.engine.state.tasks[outcome2.conflict!.conflictTaskId!]!;
      expect(conflictTask.kind, TaskKind.syncConflict);
      expect(conflictTask.status, TaskStatus.open);

      // Handshake & Pull work for authenticated operator
      final hs = await fx.syncEngine.handshake(SyncHandshakeRequest(
        deviceId: 'dev-op-2',
        authToken: 'tok-op-2',
        clientHlc: Hlc(physicalMs: nowMs, logical: 3, nodeId: 'dev-op-2'),
        lastKnownRevision: baseRev,
      ));
      expect(hs.serverRevision, greaterThan(baseRev));

      final pulled = await fx.syncEngine.pull(
        SyncPullRequest(deviceId: 'dev-op-2', actorId: fx.operatorId, sinceRevision: baseRev),
        authToken: 'tok-op-2',
      );
      expect(pulled.events, isNotEmpty);
    });

    test('viewer and sync-only user causal conflicts are denied by RBAC before creating any sync_conflict task (zero admin escalation)', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final s1 = await fx.engine.createNode(ctx: admin, name: 'Shelf A', kind: NodeKind.shelf);
      final s2 = await fx.engine.createNode(ctx: admin, name: 'Shelf B', kind: NodeKind.shelf);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'RBAC-1', name: 'Switch', trackingMode: TrackingMode.batch);
      final item = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 10);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: s1.id);

      final staleRev = fx.engine.currentRevision;
      final staleVer = fx.engine.state.items[item.id]!.version;
      // Advance item version so staleVer would otherwise trigger causal conflict
      await fx.engine.moveItem(ctx: admin, itemId: item.id, fromNodeId: s1.id, toNodeId: s2.id, quantity: 2);
      final nowMs = fx.clock.nowUtc().millisecondsSinceEpoch;

      // Subcase A: Viewer (lacks sync:push) is rejected at push gate with zero tasks created
      await expectLater(
        () => fx.syncEngine.push(
          SyncPushRequest(
            deviceId: 'dev-viewer',
            actorId: fx.viewerId,
            clientHlc: Hlc(physicalMs: nowMs, logical: 1, nodeId: 'dev-viewer'),
            operations: <SyncPushOperation>[
              SyncPushOperation(
                idempotencyKey: 'viewer-stale-move',
                type: 'move_item',
                originDeviceId: 'dev-viewer',
                actorId: fx.viewerId,
                baseRevision: staleRev,
                targetEntityId: item.id,
                expectedEntityVersion: staleVer,
                clientHlc: Hlc(physicalMs: nowMs, logical: 1, nodeId: 'dev-viewer'),
                payload: <String, Object?>{'itemId': item.id, 'fromNodeId': s1.id, 'toNodeId': s2.id, 'quantity': 1},
              ),
            ],
          ),
          authToken: 'tok-viewer',
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')),
      );
      expect(fx.engine.state.tasks, isEmpty);

      // Subcase B: Sync-push-only viewer (has sync:push + inventory:read, NO inventory:write, NO tasks:manage)
      // Op-level RBAC MUST reject BEFORE causal conflict detection creates any sync_conflict task
      final syncViewerRole = await fx.engine.createRole(
        ctx: admin,
        name: 'SyncViewer',
        permissions: const <String>[Permissions.inventoryRead, Permissions.syncRead, Permissions.syncPush],
      );
      final syncViewer = await fx.engine.createUser(
        ctx: admin,
        displayName: 'Vera SyncViewer',
        roleIds: <String>[syncViewerRole.id],
      );
      fx.authProvider.registerToken(deviceId: 'dev-sync-viewer', authToken: 'tok-sync-viewer', actorId: syncViewer.id);

      final pushRes = await fx.syncEngine.push(
        SyncPushRequest(
          deviceId: 'dev-sync-viewer',
          actorId: syncViewer.id,
          clientHlc: Hlc(physicalMs: nowMs, logical: 2, nodeId: 'dev-sync-viewer'),
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'sync-viewer-stale-move',
              type: 'move_item',
              originDeviceId: 'dev-sync-viewer',
              actorId: syncViewer.id,
              baseRevision: staleRev,
              targetEntityId: item.id,
              expectedEntityVersion: staleVer,
              clientHlc: Hlc(physicalMs: nowMs, logical: 2, nodeId: 'dev-sync-viewer'),
              payload: <String, Object?>{'itemId': item.id, 'fromNodeId': s1.id, 'toNodeId': s2.id, 'quantity': 1},
            ),
          ],
        ),
        authToken: 'tok-sync-viewer',
      );
      expect(pushRes.outcomes.single.status, SyncOutcomeStatus.rejected);
      expect(pushRes.outcomes.single.errorCode, 'FORBIDDEN');
      expect(pushRes.outcomes.single.conflict, isNull);
      expect(fx.engine.state.tasks, isEmpty);
    });

    test('INSUFFICIENT_STOCK and concurrent POS complete_sale sync conflict creates sync_conflict task without admin escalation', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final shop = await fx.engine.createNode(ctx: admin, name: 'POS Shop', kind: NodeKind.warehouse);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'POS-SYNC-1', name: 'Headset', trackingMode: TrackingMode.batch);
      final item = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 5);
      await fx.engine.placeItem(ctx: admin, itemId: item.id, nodeId: shop.id);

      // Cashier with sync:push + POS permissions, explicitly WITHOUT tasks:manage or admin
      final posSyncRole = await fx.engine.createRole(
        ctx: admin,
        name: 'PosSyncCashier',
        permissions: const <String>[
          Permissions.inventoryRead,
          Permissions.posRead,
          Permissions.posShift,
          Permissions.posSell,
          Permissions.syncRead,
          Permissions.syncPush,
        ],
      );
      final posSyncUser = await fx.engine.createUser(
        ctx: admin,
        displayName: 'Paul PosSync',
        roleIds: <String>[posSyncRole.id],
      );
      fx.authProvider.registerToken(deviceId: 'dev-pos-sync', authToken: 'tok-pos-sync', actorId: posSyncUser.id);

      final posCtx = fx.ctx(posSyncUser.id, deviceId: 'dev-pos-sync');
      final shift = await fx.engine.openShift(ctx: posCtx, warehouseNodeId: shop.id, openingCashMinor: 0, currency: 'UAH');

      final sale1 = await fx.engine.createSale(ctx: posCtx, shiftId: shift.id);
      await fx.engine.addSaleItem(ctx: posCtx, saleId: sale1.id, itemId: item.id, nodeId: shop.id, quantity: 4, unitPriceMinor: 1000);
      await fx.engine.authorizeAndCapturePayment(ctx: posCtx, saleId: sale1.id, method: PaymentMethod.cash, amountMinor: 4000);

      final sale2 = await fx.engine.createSale(ctx: posCtx, shiftId: shift.id);
      await fx.engine.addSaleItem(ctx: posCtx, saleId: sale2.id, itemId: item.id, nodeId: shop.id, quantity: 4, unitPriceMinor: 1000);
      await fx.engine.authorizeAndCapturePayment(ctx: posCtx, saleId: sale2.id, method: PaymentMethod.cash, amountMinor: 4000);

      final baseRev = fx.engine.currentRevision;
      // Concurrent sale 1 completes first -> stock drops 5 -> 1
      await fx.engine.completeSale(ctx: posCtx, saleId: sale1.id, issueFiscalReceipt: false);
      expect(fx.engine.state.items[item.id]!.quantity, 1);

      // Offline POS device pushes complete_sale for sale 2 against stale baseRev -> INSUFFICIENT_STOCK conflict
      final nowMs = fx.clock.nowUtc().millisecondsSinceEpoch;
      final pushRes = await fx.syncEngine.push(
        SyncPushRequest(
          deviceId: 'dev-pos-sync',
          actorId: posSyncUser.id,
          clientHlc: Hlc(physicalMs: nowMs, logical: 1, nodeId: 'dev-pos-sync'),
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'op-pos-sale2-complete',
              type: 'complete_sale',
              originDeviceId: 'dev-pos-sync',
              actorId: posSyncUser.id,
              baseRevision: baseRev,
              clientHlc: Hlc(physicalMs: nowMs, logical: 1, nodeId: 'dev-pos-sync'),
              payload: <String, Object?>{'saleId': sale2.id, 'issueFiscalReceipt': false, 'printReceipt': false},
            ),
          ],
        ),
        authToken: 'tok-pos-sync',
      );

      final outcome = pushRes.outcomes.single;
      expect(outcome.status, SyncOutcomeStatus.conflict);
      expect(outcome.errorCode, 'INSUFFICIENT_STOCK');
      expect(outcome.conflict, isNotNull);
      expect(outcome.conflict!.conflictType, SyncConflictType.insufficientStockConflict);
      expect(outcome.conflict!.conflictTaskId, isNotNull);

      final taskId = outcome.conflict!.conflictTaskId!;
      final task = fx.engine.state.tasks[taskId]!;
      expect(task.kind, TaskKind.syncConflict);
      expect(task.status, TaskStatus.open);
      expect(task.relatedItemId, item.id);
      expect(task.relatedNodeId, shop.id);

      // Verify zero admin escalation: taskCreated event is attributed to posSyncUser, NOT admin
      final allEvents = await fx.eventStore.readAll();
      final taskEvent = allEvents.singleWhere((e) => e.eventType == DomainEventType.taskCreated && e.aggregateId == taskId);
      expect(taskEvent.actorId, posSyncUser.id);
      expect(taskEvent.actorId, isNot(fx.adminId));
      expect(fx.engine.state.items[item.id]!.quantity, 1);
      expect(await fx.engine.checkIntegrity(admin), isEmpty);
    });

    test('HLC advances on engine from clientHlc during handshake and push', () async {
      final fx = await TestFixture.create();
      final nowMs = fx.clock.nowUtc().millisecondsSinceEpoch;
      final beforeHs = fx.engine.currentHlc;

      // Handshake with clientHlc ahead of engine clock (within drift limit)
      final hsClientHlc = Hlc(physicalMs: nowMs + 5000, logical: 7, nodeId: 'dev-op-1');
      final hs = await fx.syncEngine.handshake(
        SyncHandshakeRequest(
          deviceId: 'dev-op-1',
          authToken: 'tok-op-1',
          clientHlc: hsClientHlc,
          lastKnownRevision: 0,
        ),
      );
      expect(hs.serverHlc > hsClientHlc, isTrue);
      expect(fx.engine.currentHlc, hs.serverHlc);
      expect(fx.engine.currentHlc > beforeHs, isTrue);
      expect(fx.engine.currentHlc.physicalMs, nowMs + 5000);
      expect(fx.engine.currentHlc.logical, 8);

      // Push with higher batch and operation clientHlc advances engine HLC and committed event HLC
      final batchClientHlc = Hlc(physicalMs: nowMs + 10000, logical: 3, nodeId: 'dev-op-1');
      final opClientHlc = Hlc(physicalMs: nowMs + 12000, logical: 9, nodeId: 'dev-op-1');
      final revBeforePush = fx.engine.currentRevision;
      final pushRes = await fx.syncEngine.push(
        SyncPushRequest(
          deviceId: 'dev-op-1',
          actorId: fx.operatorId,
          clientHlc: batchClientHlc,
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'op-hlc-advance-node',
              type: 'create_node',
              originDeviceId: 'dev-op-1',
              actorId: fx.operatorId,
              baseRevision: revBeforePush,
              clientHlc: opClientHlc,
              payload: <String, Object?>{'name': 'HLC Shelf', 'kind': 'shelf'},
            ),
          ],
        ),
        authToken: 'tok-op-1',
      );
      expect(pushRes.outcomes.single.status, SyncOutcomeStatus.applied);
      expect(fx.engine.currentHlc > opClientHlc, isTrue);
      expect(fx.engine.currentHlc.physicalMs, nowMs + 12000);

      final committed = (await fx.eventStore.readAll()).where((e) => e.revision > revBeforePush).toList();
      expect(committed.length, 1);
      expect(committed.single.hlc > opClientHlc, isTrue);
      expect(committed.single.hlc.physicalMs, nowMs + 12000);
    });
  });
}
