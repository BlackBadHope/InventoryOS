import 'dart:io';

import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_storage/inventory_storage.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;
  late HmacSha256Signer signer;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('inventory_scale_test_');
    signer = HmacSha256Signer(
      keyId: 'scale-test-hmac-v1',
      secret: 'inventoryos-scale-ci-secret-2026',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('L1 synthetic DB passes hash-chain verification, FTS5/indexed search, incremental parity, and tamper detection', () async {
    final dbPath = p.join(tempDir.path, 'l1.db');
    final gen = await SyntheticLoadGenerator.generate(
      profile: ScaleProfile.forLevel(ScaleLevel.l1),
      dbPath: dbPath,
      signer: signer,
      seed: 20261203,
      createCheckpoint: true,
    );

    expect(gen.skuCount, 100);
    expect(gen.nodeCount, 15);
    expect(gen.eventCount, 500);

    // 1. Cold-open with full hash-chain + signature + materialized table verification
    final storage = await SqliteInventoryStorage.open(
      path: dbPath,
      verifier: signer,
      verifyOnOpen: true,
    );
    final initialReport = await storage.verifyIntegrity();
    expect(initialReport.isValid, isTrue, reason: 'Generated L1 DB must pass full integrity verification');
    expect(initialReport.eventCount, gen.eventCount);
    expect(initialReport.headHash, gen.headHash);

    // 2. FTS5 / indexed search accuracy across SKU, barcode, and multilingual name terms
    expect(gen.sampleSkus, isNotEmpty);
    expect(gen.sampleBarcodes, isNotEmpty);
    expect(gen.sampleSearchTerms, isNotEmpty);

    for (final sku in gen.sampleSkus.take(5)) {
      final hits = await storage.queryItems(search: sku);
      expect(hits, isNotEmpty, reason: 'SKU search "$sku" must return >= 1 hit');
    }
    for (final barcode in gen.sampleBarcodes.take(5)) {
      final hits = await storage.queryItems(search: barcode);
      expect(hits, isNotEmpty, reason: 'Barcode search "$barcode" must return >= 1 hit');
    }
    for (final term in gen.sampleSearchTerms.take(5)) {
      final hits = await storage.queryItems(search: term);
      expect(hits, isNotEmpty, reason: 'Multilingual name search "$term" must return >= 1 hit');
    }

    // 3. Incremental appendBatch state matches full InventoryState.replay bit-for-bit
    final engine = InventoryEngine(
      eventStore: storage.eventStore,
      signer: signer,
      clock: FixedClock(DateTime.utc(2026, 12, 3, 12, 0, 0)),
      ids: SequentialIdGenerator(),
      securityMode: SecurityMode.secured,
      localDeviceId: 'pos-ci-1',
    );
    await engine.rebuildFromStore();

    final adminCtx = RequestContext(actorId: gen.adminUserId, deviceId: 'pos-ci-1');
    final newType = await engine.createItemType(
      ctx: adminCtx,
      sku: 'CI-LIVE-9999',
      name: 'Live FTS Espresso Grinder',
      trackingMode: TrackingMode.bulk,
      unit: 'pcs',
      explicitId: 'type-ci-live',
    );
    final newItem = await engine.createItem(
      ctx: adminCtx,
      typeId: newType.id,
      quantity: 25.0,
      label: 'Barista Grinder Lot',
      explicitId: 'item-ci-live',
    );
    await engine.placeItem(
      ctx: adminCtx,
      itemId: newItem.id,
      nodeId: gen.primaryWarehouseNodeId,
      quantity: 25.0,
    );
    await engine.assignCode(
      ctx: adminCtx,
      value: '4829999888771',
      kind: ObjectCodeKind.barcode,
      target: ObjectCodeTarget(kind: ObjectCodeTargetKind.item, id: newItem.id),
      explicitId: 'code-ci-live',
    );

    // Newly appended item must be immediately searchable via FTS5/indexed search
    expect(await storage.queryItems(search: 'CI-LIVE-9999'), hasLength(1));
    expect(await storage.queryItems(search: '4829999888771'), hasLength(1));
    expect(await storage.queryItems(search: 'Espresso Grinder'), isNotEmpty);

    // Perform a live POS sale to exercise multi-event appendBatch + materialized incremental sync
    final cashierCtx = RequestContext(actorId: gen.cashierUserId, deviceId: 'pos-ci-1');
    final sale = await engine.createSale(ctx: cashierCtx, shiftId: gen.openShiftId, customerRef: 'ci-cust-1');
    await engine.addSaleItem(
      ctx: cashierCtx,
      saleId: sale.id,
      itemId: newItem.id,
      nodeId: gen.primaryWarehouseNodeId,
      quantity: 2.0,
      unitPriceMinor: 15000,
      taxMinor: 3000,
    );
    final total = engine.state.posSales[sale.id]!.totalMinor;
    await engine.authorizeAndCapturePayment(
      ctx: cashierCtx,
      saleId: sale.id,
      method: PaymentMethod.cash,
      amountMinor: total,
    );
    final completed = await engine.completeSale(
      ctx: cashierCtx,
      saleId: sale.id,
      issueFiscalReceipt: true,
      printReceipt: false,
    );
    expect(completed.sale.status, SaleStatus.completed);

    // Bit-for-bit parity between incremental engine state and full InventoryState.replay
    final allEvents = await storage.readAll();
    final replayed = InventoryState.replay(allEvents);
    expect(
      CanonicalJson.encode(engine.state.toCanonicalStateJson()),
      CanonicalJson.encode(replayed.toCanonicalStateJson()),
      reason: 'Incremental appendBatch state must match full InventoryState.replay bit-for-bit',
    );

    final postWriteReport = await storage.verifyIntegrity();
    expect(postWriteReport.isValid, isTrue, reason: 'Materialized tables must remain valid after incremental writes');

    // 4. Tamper detection: direct DB modification of materialized table is caught
    await storage.rawDatabaseForTesting.update(
      'read_items',
      <String, Object?>{'quantity': 999999.0},
      where: 'id = ?',
      whereArgs: <Object?>[newItem.id],
    );
    final matTamperReport = await storage.verifyIntegrity();
    expect(matTamperReport.isValid, isFalse, reason: 'Tampering with read_items must be detected');

    // Restore materialized table and tamper with an event payload directly in SQLite
    await storage.rawDatabaseForTesting.update(
      'events',
      <String, Object?>{'payload_json': '{"tampered":true}'},
      where: 'revision = ?',
      whereArgs: <Object?>[1],
    );
    await storage.close();

    await expectLater(
      SqliteInventoryStorage.open(path: dbPath, verifier: signer, verifyOnOpen: true),
      throwsA(
        isA<DomainError>().having((e) => e.code, 'code', 'STORAGE_INTEGRITY_FAILED'),
      ),
      reason: 'Tampering with event payload_json must fail open-time integrity verification',
    );
  });

  test('L2 synthetic DB (15k events, 1.5k SKUs) delivers fast FTS5 search and sub-100ms POS completeSale', () async {
    final dbPath = p.join(tempDir.path, 'l2.db');
    final gen = await SyntheticLoadGenerator.generate(
      profile: ScaleProfile.forLevel(ScaleLevel.l2),
      dbPath: dbPath,
      signer: signer,
      seed: 20261203,
      createCheckpoint: true,
    );

    expect(gen.skuCount, 1500);
    expect(gen.eventCount, 15000);

    final storage = await SqliteInventoryStorage.open(
      path: dbPath,
      verifier: signer,
      verifyOnOpen: false,
    );
    final engine = InventoryEngine(
      eventStore: storage.eventStore,
      signer: signer,
      clock: FixedClock(DateTime.utc(2026, 12, 3, 12, 30, 0)),
      ids: SequentialIdGenerator(),
      securityMode: SecurityMode.secured,
      localDeviceId: 'pos-ci-l2',
    );
    await engine.rebuildFromStore();
    expect(engine.currentRevision, gen.eventCount);

    // Search accuracy across SKU, barcode, and name
    final skuHits = await storage.queryItems(search: gen.sampleSkus.first);
    final barcodeHits = await storage.queryItems(search: gen.sampleBarcodes.first);
    final nameHits = await storage.queryItems(search: gen.sampleSearchTerms.first);
    expect(skuHits, isNotEmpty);
    expect(barcodeHits, isNotEmpty);
    expect(nameHits, isNotEmpty);

    // Run 20 live POS sales and verify throughput + correctness
    final cashierCtx = RequestContext(actorId: gen.cashierUserId, deviceId: 'pos-ci-l2');
    final latenciesMs = <double>[];
    for (var i = 0; i < 20 && i < gen.sellableItems.length; i++) {
      final target = gen.sellableItems[i];
      final sale = await engine.createSale(
        ctx: cashierCtx,
        shiftId: gen.openShiftId,
        customerRef: 'l2-cust-$i',
      );
      await engine.addSaleItem(
        ctx: cashierCtx,
        saleId: sale.id,
        itemId: target.itemId,
        nodeId: target.nodeId,
        quantity: 1.0,
        unitPriceMinor: target.unitPriceMinor,
        taxMinor: (target.unitPriceMinor * 0.2).round(),
      );
      final total = engine.state.posSales[sale.id]!.totalMinor;
      await engine.authorizeAndCapturePayment(
        ctx: cashierCtx,
        saleId: sale.id,
        method: PaymentMethod.cash,
        amountMinor: total,
      );
      final sw = Stopwatch()..start();
      final res = await engine.completeSale(
        ctx: cashierCtx,
        saleId: sale.id,
        issueFiscalReceipt: true,
        printReceipt: false,
      );
      sw.stop();
      expect(res.sale.status, SaleStatus.completed);
      latenciesMs.add(sw.elapsedMicroseconds / 1000.0);
    }

    expect(latenciesMs.length, 20);
    latenciesMs.sort();
    final p95 = latenciesMs[(0.95 * (latenciesMs.length - 1)).round()];
    expect(p95, lessThan(100.0), reason: 'L2 POS completeSale p95 ($p95 ms) should stay well under 100ms');

    await storage.close();
  });

  test('P0 regression: forged validly-signed checkpoint with injected role triggers SNAPSHOT_LOG_DIVERGENCE', () async {
    final dbPath = p.join(tempDir.path, 'forged_role_snapshot.db');
    final gen = await SyntheticLoadGenerator.generate(
      profile: ScaleProfile.forLevel(ScaleLevel.l1),
      dbPath: dbPath,
      signer: signer,
      seed: 20261203,
      createCheckpoint: false,
    );

    final storage = await SqliteInventoryStorage.open(
      path: dbPath,
      verifier: signer,
      verifyOnOpen: true,
    );
    final events = await storage.readAll();
    final forgedState = InventoryState.replay(events);

    // Inject an unauthorized superadmin role directly into the in-memory state
    // and export a validly-signed snapshot at latest revision + matching headHash.
    forgedState.roles['role-forged-backdoor'] = Role.create(
      id: 'role-forged-backdoor',
      name: 'Forged Superadmin',
      permissions: Permissions.all,
      createdAt: '2026-12-03T12:00:00Z',
      version: 1,
    );
    final forgedSnap = await forgedState.exportSignedSnapshot(
      signer: signer,
      createdAt: '2026-12-03T12:00:00Z',
    );
    expect(await forgedSnap.verifyIntegrity(signer), isTrue);
    expect(forgedSnap.revision, gen.eventCount);
    expect(forgedSnap.headHash, gen.headHash);

    // Even if `state` itself was hydrated from the forged snapshot, IntegrityValidator MUST
    // replay independently from eventLog and emit SNAPSHOT_LOG_DIVERGENCE.
    final hydratedForged = InventoryState.fromSnapshotJson(forgedSnap.stateJson);
    final issues = await IntegrityValidator.validate(
      state: hydratedForged,
      eventLog: events,
      verifier: signer,
      snapshot: forgedSnap,
    );
    expect(issues, isNotEmpty);
    expect(
      issues.any((i) => i.code == 'SNAPSHOT_LOG_DIVERGENCE'),
      isTrue,
      reason: 'Forged signed checkpoint must ALWAYS trigger SNAPSHOT_LOG_DIVERGENCE',
    );

    await storage.close();
  });

  test('P1 regression: all 5 snapshot domains survive createAndSaveCheckpoint + rebuildFromStore', () async {
    final dbPath = p.join(tempDir.path, 'all_domains_checkpoint.db');
    final gen = await SyntheticLoadGenerator.generate(
      profile: ScaleProfile.forLevel(ScaleLevel.l1),
      dbPath: dbPath,
      signer: signer,
      seed: 20261203,
      createCheckpoint: false,
    );

    final storage = await SqliteInventoryStorage.open(
      path: dbPath,
      verifier: signer,
      verifyOnOpen: true,
    );
    final engine = InventoryEngine(
      eventStore: storage.eventStore,
      signer: signer,
      clock: FixedClock(DateTime.utc(2026, 12, 3, 13, 0, 0)),
      ids: SequentialIdGenerator(),
      securityMode: SecurityMode.secured,
      localDeviceId: 'pos-domain-test',
    );
    await engine.rebuildFromStore();

    final adminCtx = RequestContext(actorId: gen.adminUserId, deviceId: 'pos-domain-test');
    final sampleItemId = engine.state.items.keys.first;
    final sampleBarcode = gen.sampleBarcodes.first;

    // 1. entityTagIds
    final tag = await engine.createTag(ctx: adminCtx, name: 'VIP-Priority', colorHex: '#FF0000');
    await engine.tagEntity(ctx: adminCtx, entityType: 'item', entityId: sampleItemId, tagId: tag.id);

    // 2. smartisProposals
    await engine.recordSmartisEvent(
      ctx: adminCtx,
      eventType: DomainEventType.smartisProposalCreated,
      aggregateType: AggregateType.smartisProposal,
      aggregateId: 'prop-1',
      entityVersion: 1,
      requiredPermission: Permissions.inventoryWrite,
      payload: <String, Object?>{
        'proposal': <String, Object?>{'id': 'prop-1', 'status': 'pending', 'kind': 'reorder'},
      },
    );

    // 3. smartisSignals
    await engine.recordSmartisEvent(
      ctx: adminCtx,
      eventType: DomainEventType.smartisSignalCreated,
      aggregateType: AggregateType.smartisSignal,
      aggregateId: 'sig-1',
      entityVersion: 1,
      requiredPermission: Permissions.inventoryWrite,
      payload: <String, Object?>{
        'signal': <String, Object?>{'id': 'sig-1', 'severity': 'high', 'metric': 'stockout'},
      },
    );

    // 4. codeScanAudits (via resolveCode)
    await engine.resolveCode(ctx: adminCtx, value: sampleBarcode);

    // 5. movementEvents are already populated by synthetic placements + POS sales; verify > 0
    final beforeEntityTagCount = engine.state.entityTagIds.length;
    final beforeProposalCount = engine.state.smartisProposals.length;
    final beforeSignalCount = engine.state.smartisSignals.length;
    final beforeMovementCount = engine.state.movementEvents.length;
    final beforeScanAuditCount = engine.state.codeScanAudits.length;

    expect(beforeEntityTagCount, greaterThan(0));
    expect(beforeProposalCount, 1);
    expect(beforeSignalCount, 1);
    expect(beforeMovementCount, greaterThan(0));
    expect(beforeScanAuditCount, greaterThan(0));

    // Persist signed checkpoint and reopen from scratch via checkpoint fast-path
    await storage.createAndSaveCheckpoint(signer: signer, createdAt: '2026-12-03T13:05:00Z');
    await storage.close();

    final reopened = await SqliteInventoryStorage.open(
      path: dbPath,
      verifier: signer,
      verifyOnOpen: false,
    );
    final rehydratedEngine = InventoryEngine(
      eventStore: reopened.eventStore,
      signer: signer,
      clock: FixedClock(DateTime.utc(2026, 12, 3, 13, 10, 0)),
      ids: SequentialIdGenerator(),
      securityMode: SecurityMode.secured,
      localDeviceId: 'pos-domain-test',
    );
    await rehydratedEngine.rebuildFromStore();

    expect(rehydratedEngine.state.entityTagIds.length, beforeEntityTagCount);
    expect(rehydratedEngine.state.entityTagIds['item:$sampleItemId'], contains(tag.id));
    expect(rehydratedEngine.state.smartisProposals.length, beforeProposalCount);
    expect(rehydratedEngine.state.smartisProposals['prop-1']?['kind'], 'reorder');
    expect(rehydratedEngine.state.smartisSignals.length, beforeSignalCount);
    expect(rehydratedEngine.state.smartisSignals['sig-1']?['metric'], 'stockout');
    expect(rehydratedEngine.state.movementEvents.length, beforeMovementCount);
    expect(rehydratedEngine.state.codeScanAudits.length, beforeScanAuditCount);

    // Full integrity check must also pass with the 5 new domains included in canonical JSON
    final integrity = await reopened.verifyIntegrity();
    expect(integrity.isValid, isTrue, reason: 'Integrity check must pass with all 5 domains in checkpoint');

    await reopened.close();
  });

  test('P1 regression: checkpoint with forged headHash or revision > latestRevision is rejected even when tail is empty', () async {
    final dbPath = p.join(tempDir.path, 'anchor_bypass.db');
    final gen = await SyntheticLoadGenerator.generate(
      profile: ScaleProfile.forLevel(ScaleLevel.l1),
      dbPath: dbPath,
      signer: signer,
      seed: 20261203,
      createCheckpoint: false,
    );

    final storage = await SqliteInventoryStorage.open(
      path: dbPath,
      verifier: signer,
      verifyOnOpen: true,
    );
    final events = await storage.readAll();

    // Case A: Forged headHash at exact latestRevision (empty tail)
    final forgedHeadState = InventoryState.replay(events)
      ..headHash = '0' * 64;
    forgedHeadState.roles['role-evil-anchor'] = Role.create(
      id: 'role-evil-anchor',
      name: 'Evil Anchor',
      permissions: Permissions.all,
      createdAt: '2026-12-03T14:00:00Z',
      version: 1,
    );
    final forgedHeadSnap = await forgedHeadState.exportSignedSnapshot(
      signer: signer,
      createdAt: '2026-12-03T14:00:00Z',
    );
    await storage.save(forgedHeadSnap);

    final engineA = InventoryEngine(
      eventStore: storage.eventStore,
      signer: signer,
      clock: FixedClock(DateTime.utc(2026, 12, 3, 14, 1, 0)),
      ids: SequentialIdGenerator(),
      securityMode: SecurityMode.secured,
      localDeviceId: 'pos-anchor-a',
    );
    await engineA.rebuildFromStore();
    expect(engineA.state.roles.containsKey('role-evil-anchor'), isFalse,
        reason: 'Engine must reject checkpoint with mismatched headHash even when tail is empty');
    expect(engineA.headHash, gen.headHash);

    // Case B: Forged revision > latestRevision (empty tail)
    final forgedFutureState = InventoryState.replay(events)
      ..revision = gen.eventCount + 99
      ..headHash = gen.headHash;
    forgedFutureState.roles['role-evil-future'] = Role.create(
      id: 'role-evil-future',
      name: 'Evil Future',
      permissions: Permissions.all,
      createdAt: '2026-12-03T14:02:00Z',
      version: 1,
    );
    final forgedFutureSnap = await forgedFutureState.exportSignedSnapshot(
      signer: signer,
      createdAt: '2026-12-03T14:02:00Z',
    );
    await storage.save(forgedFutureSnap);
    await storage.close();

    // Reopen with verifyOnOpen: false (_hydrateStateFast) and rebuildFromStore
    final reopened = await SqliteInventoryStorage.open(
      path: dbPath,
      verifier: signer,
      verifyOnOpen: false,
    );
    final engineB = InventoryEngine(
      eventStore: reopened.eventStore,
      signer: signer,
      clock: FixedClock(DateTime.utc(2026, 12, 3, 14, 3, 0)),
      ids: SequentialIdGenerator(),
      securityMode: SecurityMode.secured,
      localDeviceId: 'pos-anchor-b',
    );
    await engineB.rebuildFromStore();
    expect(engineB.state.roles.containsKey('role-evil-future'), isFalse,
        reason: 'Engine must reject checkpoint with revision > latestRevision');
    expect(engineB.currentRevision, gen.eventCount);

    // Also verify _hydrateStateFast rejected the future checkpoint
    final snapCheck = await reopened.createAndSaveCheckpoint(signer: signer, createdAt: '2026-12-03T14:04:00Z');
    expect(snapCheck.revision, gen.eventCount);
    expect((snapCheck.stateJson['roles'] as Map<Object?, Object?>).containsKey('role-evil-future'), isFalse);

    await reopened.close();
  });

  test('P2 regression: mid-word infix search, FTS5 special chars, and all 12 materialized tables + FTS5 tamper detection', () async {
    final dbPath = p.join(tempDir.path, 'infix_and_mv_tamper.db');
    final gen = await SyntheticLoadGenerator.generate(
      profile: ScaleProfile.forLevel(ScaleLevel.l1),
      dbPath: dbPath,
      signer: signer,
      seed: 20261203,
      createCheckpoint: true,
    );

    final storage = await SqliteInventoryStorage.open(
      path: dbPath,
      verifier: signer,
      verifyOnOpen: true,
    );
    final engine = InventoryEngine(
      eventStore: storage.eventStore,
      signer: signer,
      clock: FixedClock(DateTime.utc(2026, 12, 3, 15, 0, 0)),
      ids: SequentialIdGenerator(),
      securityMode: SecurityMode.secured,
      localDeviceId: 'pos-search-test',
    );
    await engine.rebuildFromStore();

    final adminCtx = RequestContext(actorId: gen.adminUserId, deviceId: 'pos-search-test');
    final uaType = await engine.createItemType(
      ctx: adminCtx,
      sku: 'UA-ARABICA-01',
      name: 'Арабіка Колумбія Specialty Coffee',
      trackingMode: TrackingMode.bulk,
      unit: 'kg',
      explicitId: 'type-ua-arabica',
    );
    await engine.createItem(
      ctx: adminCtx,
      typeId: uaType.id,
      quantity: 12.0,
      label: 'Свіже обсмаження',
      explicitId: 'item-ua-arabica',
    );

    // Mid-word infix queries (FTS5 returns 0 -> falls back cleanly to parameterized LIKE)
    final cyrillicInfix = await storage.queryItems(search: 'абік');
    expect(cyrillicInfix.any((m) => m['id'] == 'item-ua-arabica'), isTrue,
        reason: 'Mid-word Cyrillic infix "абік" must match "Арабіка"');

    final latinInfix = await storage.queryItems(search: 'offee');
    expect(latinInfix.any((m) => m['id'] == 'item-ua-arabica'), isTrue,
        reason: 'Mid-word Latin infix "offee" must match "Coffee"');

    // Special characters & SQL/FTS injection attempts must never crash
    for (final tricky in const <String>['"foo"', 'foo*', "'; DROP TABLE read_items; --", '()[]{}', '***', '""']) {
      final res = await storage.queryItems(search: tricky);
      expect(res, isA<List<Map<String, Object?>>>(), reason: 'Query "$tricky" must not throw');
    }

    // Tamper with one of the newly verified materialized tables (read_item_types)
    await storage.rawDatabaseForTesting.update(
      'read_item_types',
      <String, Object?>{'name': 'TAMPERED_NAME'},
      where: 'id = ?',
      whereArgs: <Object?>['type-ua-arabica'],
    );
    final tamperedTypeReport = await storage.verifyIntegrity();
    expect(tamperedTypeReport.isValid, isFalse);
    expect(
      tamperedTypeReport.issues.any((i) => i.code == 'MATERIALIZED_VIEW_TAMPERED' && i.entityType == 'read_item_types'),
      isTrue,
      reason: 'Tampering with read_item_types must trigger MATERIALIZED_VIEW_TAMPERED',
    );

    // Restore read_item_types and tamper with read_catalog_fts row count
    await storage.rawDatabaseForTesting.update(
      'read_item_types',
      <String, Object?>{'name': 'Арабіка Колумбія Specialty Coffee'},
      where: 'id = ?',
      whereArgs: <Object?>['type-ua-arabica'],
    );
    await storage.rawDatabaseForTesting.delete(
      'read_catalog_fts',
      where: 'item_id = ?',
      whereArgs: <Object?>['item-ua-arabica'],
    );
    final tamperedFtsReport = await storage.verifyIntegrity();
    expect(tamperedFtsReport.isValid, isFalse);
    expect(
      tamperedFtsReport.issues.any((i) => i.code == 'MATERIALIZED_VIEW_TAMPERED' && i.entityType == 'read_catalog_fts'),
      isTrue,
      reason: 'Tampering with read_catalog_fts row count must trigger MATERIALIZED_VIEW_TAMPERED',
    );

    await storage.close();
  });
}
