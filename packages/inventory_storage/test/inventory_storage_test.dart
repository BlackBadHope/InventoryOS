import 'dart:convert';
import 'dart:io';

import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_storage/inventory_storage.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Future<({InventoryEngine engine, String adminId, String viewerId})> _bootstrapEngine(
  SqliteInventoryStorage storage,
  HmacSha256Signer signer,
  FixedClock clock,
  SequentialIdGenerator ids,
) async {
  final boot = InventoryEngine(
    eventStore: storage.eventStore,
    signer: signer,
    clock: clock,
    ids: ids,
    securityMode: SecurityMode.bootstrap,
    localDeviceId: 'dev-boot',
  );
  const bootCtx = RequestContext(deviceId: 'dev-boot');
  await boot.createRole(
    ctx: bootCtx,
    name: 'Admin',
    permissions: Permissions.all,
    explicitId: 'role-admin',
  );
  await boot.createRole(
    ctx: bootCtx,
    name: 'Viewer',
    permissions: const <String>[Permissions.inventoryRead],
    explicitId: 'role-viewer',
  );
  final admin = await boot.createUser(
    ctx: bootCtx,
    displayName: 'Olena Admin',
    roleIds: const <String>['role-admin'],
    explicitId: 'user-admin',
  );
  final viewer = await boot.createUser(
    ctx: bootCtx,
    displayName: 'Petro Viewer',
    roleIds: const <String>['role-viewer'],
    explicitId: 'user-viewer',
  );

  final secured = InventoryEngine(
    eventStore: storage.eventStore,
    signer: signer,
    clock: clock,
    ids: ids,
    securityMode: SecurityMode.secured,
    localDeviceId: 'dev-main',
  );
  await secured.rebuildFromStore();
  return (engine: secured, adminId: admin.id, viewerId: viewer.id);
}

void main() {
  late Directory tempDir;
  late HmacSha256Signer signer;
  late FixedClock clock;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('inventory_storage_test_');
    signer = HmacSha256Signer(
      keyId: 'storage-test-key-v1',
      secret: 'inventoryos-storage-signing-secret-2026',
    );
    clock = FixedClock(DateTime.utc(2026, 12, 2, 14, 0, 0));
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('SQLite persistence reload preserves event log, receipts, checkpoints, and materialized read tables', () async {
    final dbFile = p.join(tempDir.path, 'warehouse.db');
    final ids = SequentialIdGenerator();

    // Session 1: write full domain state + receipt + checkpoint
    final storage1 = await SqliteInventoryStorage.open(path: dbFile, verifier: signer);
    final setup = await _bootstrapEngine(storage1, signer, clock, ids);
    final engine1 = setup.engine;
    final ctx = RequestContext(actorId: setup.adminId, deviceId: 'dev-main');

    final wh = await engine1.createNode(ctx: ctx, name: 'Main Warehouse', kind: NodeKind.warehouse, explicitId: 'node-wh');
    final shelf = await engine1.createNode(
      ctx: ctx,
      name: 'Shelf A1',
      kind: NodeKind.shelf,
      parentId: wh.id,
      explicitId: 'node-a1',
    );
    final sku = await engine1.createItemType(
      ctx: ctx,
      sku: 'DRILL-18V',
      name: 'Cordless Drill 18V',
      trackingMode: TrackingMode.bulk,
      unit: 'pcs',
      defaultPriceMinor: 350000,
      currency: 'UAH',
      explicitId: 'type-drill',
    );
    final item = await engine1.createItem(ctx: ctx, typeId: sku.id, quantity: 5, label: 'Makita Lot #1', explicitId: 'item-1');
    await engine1.placeItem(ctx: ctx, itemId: item.id, nodeId: shelf.id, quantity: 5);

    final receipt = await OperationReceipt.seal(
      deviceId: 'dev-main',
      idempotencyKey: 'op-place-1',
      operationType: 'place_item',
      requestHash: CanonicalJson.sha256Hex(<String, Object?>{'itemId': item.id, 'nodeId': shelf.id}),
      revision: engine1.currentRevision,
      response: const <String, Object?>{'ok': true},
      createdAt: clock.nowUtc().toIso8601String(),
      signer: signer,
    );
    await storage1.saveIfAbsent(receipt);
    final cp = await storage1.createAndSaveCheckpoint(createdAt: clock.nowUtc().toIso8601String());

    final revBeforeClose = engine1.currentRevision;
    final headBeforeClose = engine1.headHash;
    await storage1.close();

    // Session 2: reopen real SQLite file from disk -> verify automatic integrity + full reload
    final storage2 = await SqliteInventoryStorage.open(path: dbFile, verifier: signer, verifyOnOpen: true);
    final engine2 = InventoryEngine(
      eventStore: storage2.eventStore,
      signer: signer,
      clock: clock,
      securityMode: SecurityMode.secured,
      localDeviceId: 'dev-main',
    );
    await engine2.rebuildFromStore();

    expect(engine2.currentRevision, equals(revBeforeClose));
    expect(engine2.headHash, equals(headBeforeClose));
    expect(engine2.state.nodes.length, equals(2));
    expect(engine2.state.items[item.id]?.quantity, equals(5));
    expect(engine2.state.activePlacementsForItem(item.id).single.nodeId, equals(shelf.id));

    final loadedReceipt = await storage2.getByKey(receipt.receiptKey);
    expect(loadedReceipt, isNotNull);
    expect(loadedReceipt!.operationType, equals('place_item'));

    final loadedCp = await storage2.loadLatest();
    expect(loadedCp, isNotNull);
    expect(loadedCp!.stateHash, equals(cp.stateHash));

    // Materialized read tables match
    final queriedNodes = await storage2.queryNodes(parentId: wh.id);
    expect(queriedNodes.length, equals(1));
    expect(queriedNodes.single['name'], equals('Shelf A1'));
    final queriedItems = await storage2.queryItems(search: 'makita');
    expect(queriedItems.length, equals(1));
    expect(queriedItems.single['id'], equals(item.id));

    final report = await storage2.verifyIntegrity();
    expect(report.isValid, isTrue);
    expect(report.eventCount, equals(revBeforeClose));
    expect(report.receiptCount, equals(1));
    await storage2.close();
  });

  test('Direct SQLite tampering (event payload edit, tail deletion, receipt tamper, role escalation) is caught', () async {
    final dbFile = p.join(tempDir.path, 'tamper.db');
    final ids = SequentialIdGenerator();

    final storage = await SqliteInventoryStorage.open(path: dbFile, verifier: signer);
    final setup = await _bootstrapEngine(storage, signer, clock, ids);
    final ctx = RequestContext(actorId: setup.adminId, deviceId: 'dev-main');
    await setup.engine.createNode(ctx: ctx, name: 'Vault', kind: NodeKind.warehouse, explicitId: 'node-v');
    await setup.engine.createNode(ctx: ctx, name: 'Rack 1', kind: NodeKind.rack, parentId: 'node-v', explicitId: 'node-r1');

    final receipt = await OperationReceipt.seal(
      deviceId: 'dev-main',
      idempotencyKey: 'op-1',
      operationType: 'create_node',
      requestHash: CanonicalJson.sha256StringHex('req-1'),
      revision: setup.engine.currentRevision,
      response: const <String, Object?>{'id': 'node-r1'},
      createdAt: clock.nowUtc().toIso8601String(),
      signer: signer,
    );
    await storage.saveIfAbsent(receipt);

    // Save clean backup so we can test 4 independent SQLite tamper vectors cleanly
    final cleanBackup = await storage.exportBackup();

    // Vector 1: Direct role escalation in materialized read_users table
    await storage.rawDatabaseForTesting.execute(
      "UPDATE read_users SET role_ids_json = '[\"role-admin\"]' WHERE id = 'user-viewer'",
    );
    var report = await storage.verifyIntegrity();
    expect(report.isValid, isFalse);
    expect(report.issues.any((i) => i.code == 'MATERIALIZED_VIEW_TAMPERED'), isTrue);

    // Restore clean state, then Vector 2: Mutate event payload directly in SQLite
    await storage.restoreBackup(cleanBackup);
    final rows = await storage.rawDatabaseForTesting.query('events', where: 'revision = ?', whereArgs: <Object?>[6]);
    final mutatedEnv = jsonDecode(rows.single['envelope_json'] as String) as Map<String, dynamic>;
    (mutatedEnv['payload'] as Map<String, dynamic>)['name'] = 'HACKED RACK';
    await storage.rawDatabaseForTesting.update(
      'events',
      <String, Object?>{
        'payload_json': CanonicalJson.encode(mutatedEnv['payload']),
        'envelope_json': CanonicalJson.encode(mutatedEnv),
      },
      where: 'revision = ?',
      whereArgs: <Object?>[6],
    );
    report = await storage.verifyIntegrity();
    expect(report.isValid, isFalse);
    expect(report.issues.any((i) => i.code == 'EVENT_TAMPER_DETECTED'), isTrue);
    await storage.close();

    // Reopening with verifyOnOpen: true MUST fail!
    await expectLater(
      () => SqliteInventoryStorage.open(path: dbFile, verifier: signer, verifyOnOpen: true),
      throwsA(isA<DomainError>().having((e) => e.code, 'code', 'STORAGE_INTEGRITY_FAILED')),
    );

    // Vector 3: Delete LAST (tail) event directly in SQLite
    final storage3 = await SqliteInventoryStorage.open(path: dbFile, verifier: signer, verifyOnOpen: false);
    await storage3.restoreBackup(cleanBackup);
    await storage3.rawDatabaseForTesting.delete('events', where: 'revision = ?', whereArgs: <Object?>[6]);
    report = await storage3.verifyIntegrity();
    expect(report.isValid, isFalse);
    expect(report.issues.any((i) => i.code == 'EVENT_TAIL_DELETION_DETECTED'), isTrue);

    // Vector 4: Tamper operation_receipts response directly in SQLite
    await storage3.restoreBackup(cleanBackup);
    await storage3.rawDatabaseForTesting.update(
      'operation_receipts',
      <String, Object?>{'response_json': '{"id":"forged"}'},
      where: 'receipt_key = ?',
      whereArgs: <Object?>[receipt.receiptKey],
    );
    report = await storage3.verifyIntegrity();
    expect(report.isValid, isFalse);
    expect(report.issues.any((i) => i.code == 'RECEIPT_TAMPER_DETECTED'), isTrue);
    await storage3.close();
  });

  test('Operation receipts in SQLite are strictly immutable on duplicate key', () async {
    final storage = await SqliteInventoryStorage.openInMemory(verifier: signer);
    final r1 = await OperationReceipt.seal(
      deviceId: 'dev-a',
      idempotencyKey: 'idem-1',
      operationType: 'reserve_item',
      requestHash: CanonicalJson.sha256StringHex('payload-original'),
      revision: 1,
      response: const <String, Object?>{'reservationId': 'res-1'},
      createdAt: clock.nowUtc().toIso8601String(),
      signer: signer,
    );
    await storage.saveIfAbsent(r1);

    final rConflict = await OperationReceipt.seal(
      deviceId: 'dev-a',
      idempotencyKey: 'idem-1',
      operationType: 'reserve_item',
      requestHash: CanonicalJson.sha256StringHex('payload-different'),
      revision: 2,
      response: const <String, Object?>{'reservationId': 'res-evil'},
      createdAt: clock.nowUtc().toIso8601String(),
      signer: signer,
    );

    await expectLater(
      () => storage.saveIfAbsent(rConflict),
      throwsA(isA<DomainError>().having((e) => e.code, 'code', 'RECEIPT_ALREADY_EXISTS')),
    );

    final preserved = await storage.getByKey(r1.receiptKey);
    expect(preserved, isNotNull);
    expect(preserved!.requestHash, equals(r1.requestHash));
    expect(preserved.response['reservationId'], equals('res-1'));
    await storage.close();
  });

  test('Backup export -> valid restore roundtrip succeeds; tampered backup fails atomically without mutating live DB', () async {
    final ids = SequentialIdGenerator();
    final source = await SqliteInventoryStorage.openInMemory(verifier: signer);
    final setup = await _bootstrapEngine(source, signer, clock, ids);
    final ctx = RequestContext(actorId: setup.adminId, deviceId: 'dev-main');
    await setup.engine.createNode(ctx: ctx, name: 'Primary Depot', kind: NodeKind.warehouse, explicitId: 'node-depot');
    final backupJson = await source.exportBackup(exportedAt: clock.nowUtc().toIso8601String());

    // Restore valid backup into a brand-new SQLite database
    final target = await SqliteInventoryStorage.openInMemory(verifier: signer);
    final res = await target.restoreBackup(backupJson);
    expect(res.restoredEvents, equals(setup.engine.currentRevision));
    expect(res.headHash, equals(setup.engine.headHash));
    expect((await target.queryNodes()).single['name'], equals('Primary Depot'));

    // Tamper backup JSON (modify node name inside backup) -> restore MUST fail and keep target untouched
    final tamperedJson = backupJson.replaceFirst('Primary Depot', 'Evil Depot');
    await expectLater(
      () => target.restoreBackup(tamperedJson),
      throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BACKUP_TAMPERED')),
    );

    // Wrong signing key MUST also fail and keep target untouched
    final wrongKey = HmacSha256Signer(keyId: 'other', secret: 'wrong-secret-key');
    await expectLater(
      () => target.restoreBackup(backupJson, verifier: wrongKey),
      throwsA(isA<DomainError>().having((e) => e.code, 'code', 'BACKUP_SIGNATURE_INVALID')),
    );

    // Corrupt JSON MUST also fail cleanly
    await expectLater(
      () => target.restoreBackup('{not-valid-json'),
      throwsA(isA<DomainError>().having((e) => e.code, 'code', 'INVALID_BACKUP_JSON')),
    );

    // Live target DB MUST remain 100% intact!
    expect((await target.verifyIntegrity()).isValid, isTrue);
    expect((await target.queryNodes()).single['name'], equals('Primary Depot'));
    await source.close();
    await target.close();
  });
}
