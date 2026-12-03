import 'package:inventory_core/inventory_core.dart';

/// Test helper that bootstraps an admin, operator, cashier, viewer, and scanner user
/// in an event-sourced secured InventoryEngine.
final class TestFixture {
  final InMemoryEventStore eventStore;
  final HmacSha256Signer signer;
  final FixedClock clock;
  final SequentialIdGenerator ids;
  final InventoryEngine engine;
  final InMemoryReceiptStore receiptStore;
  final InMemoryDeviceAuthProvider authProvider;
  final SyncEngine syncEngine;
  final VirtualPrinterAdapter printer;

  late final String adminId;
  late final String operatorId;
  late final String cashierId;
  late final String viewerId;
  late final String scannerId;
  late final String suspendedId;

  TestFixture._({
    required this.eventStore,
    required this.signer,
    required this.clock,
    required this.ids,
    required this.engine,
    required this.receiptStore,
    required this.authProvider,
    required this.syncEngine,
    required this.printer,
  });

  RequestContext ctx(String actorId, {String deviceId = 'dev-admin'}) =>
      RequestContext(actorId: actorId, deviceId: deviceId);

  static Future<TestFixture> create({int scanRateLimitPerMinute = 120}) async {
    final eventStore = InMemoryEventStore();
    final signer = HmacSha256Signer(
      keyId: 'test-key-v1',
      secret: 'inventoryos-super-secret-signing-key-2026',
    );
    final clock = FixedClock(DateTime.utc(2026, 12, 2, 12, 0, 0));
    final ids = SequentialIdGenerator();
    final printer = VirtualPrinterAdapter();

    // Bootstrap roles & users using explicit bootstrap engine on the same authoritative store
    final bootstrapEngine = InventoryEngine(
      eventStore: eventStore,
      signer: signer,
      clock: clock,
      ids: ids,
      securityMode: SecurityMode.bootstrap,
      localDeviceId: 'bootstrap-node',
    );
    const bootCtx = RequestContext(deviceId: 'bootstrap-node');

    final adminRole = await bootstrapEngine.createRole(
      ctx: bootCtx,
      name: 'Admin',
      permissions: Permissions.all,
      explicitId: 'role-admin',
    );
    final operatorRole = await bootstrapEngine.createRole(
      ctx: bootCtx,
      name: 'Operator',
      permissions: const <String>[
        Permissions.inventoryRead,
        Permissions.inventoryWrite,
        Permissions.codesRead,
        Permissions.codesScan,
        Permissions.codesManage,
        Permissions.tasksRead,
        Permissions.tasksManage,
        Permissions.proposalsRead,
        Permissions.proposalsPropose,
        Permissions.proposalsApprove,
        Permissions.proposalsExecute,
        Permissions.syncRead,
        Permissions.syncPush,
        Permissions.trashManage,
      ],
      explicitId: 'role-operator',
    );
    final cashierRole = await bootstrapEngine.createRole(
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
    final viewerRole = await bootstrapEngine.createRole(
      ctx: bootCtx,
      name: 'Viewer',
      permissions: const <String>[Permissions.inventoryRead],
      explicitId: 'role-viewer',
    );
    final scannerRole = await bootstrapEngine.createRole(
      ctx: bootCtx,
      name: 'ScannerOnly',
      permissions: const <String>[Permissions.codesScan],
      explicitId: 'role-scanner',
    );

    final admin = await bootstrapEngine.createUser(ctx: bootCtx, displayName: 'Alice Admin', roleIds: <String>[adminRole.id], explicitId: 'user-admin');
    final op = await bootstrapEngine.createUser(ctx: bootCtx, displayName: 'Bob Operator', roleIds: <String>[operatorRole.id], explicitId: 'user-operator');
    final cashier = await bootstrapEngine.createUser(ctx: bootCtx, displayName: 'Carol Cashier', roleIds: <String>[cashierRole.id], explicitId: 'user-cashier');
    final viewer = await bootstrapEngine.createUser(ctx: bootCtx, displayName: 'Victor Viewer', roleIds: <String>[viewerRole.id], explicitId: 'user-viewer');
    final scanner = await bootstrapEngine.createUser(ctx: bootCtx, displayName: 'Sam Scanner', roleIds: <String>[scannerRole.id], explicitId: 'user-scanner');
    final susp = await bootstrapEngine.createUser(ctx: bootCtx, displayName: 'Mallory Suspended', roleIds: <String>[operatorRole.id], explicitId: 'user-suspended');
    await bootstrapEngine.suspendUser(ctx: bootCtx, userId: susp.id);

    // Production secured engine rehydrated from the authoritative EventStore
    final engine = InventoryEngine(
      eventStore: eventStore,
      signer: signer,
      clock: clock,
      ids: ids,
      securityMode: SecurityMode.secured,
      localDeviceId: 'srv-main',
      scanRateLimitPerMinute: scanRateLimitPerMinute,
      paymentAdapter: LocalCashPaymentAdapter(),
      fiscalAdapter: LocalOfflineFiscalAdapter(),
      printerAdapter: printer,
    );
    await engine.rebuildFromStore();

    final receiptStore = InMemoryReceiptStore();
    final authProvider = InMemoryDeviceAuthProvider()
      ..registerToken(deviceId: 'dev-admin', authToken: 'tok-admin', actorId: admin.id)
      ..registerToken(deviceId: 'dev-op-1', authToken: 'tok-op-1', actorId: op.id)
      ..registerToken(deviceId: 'dev-op-2', authToken: 'tok-op-2', actorId: op.id)
      ..registerToken(deviceId: 'dev-viewer', authToken: 'tok-viewer', actorId: viewer.id)
      ..registerToken(deviceId: 'dev-suspended', authToken: 'tok-suspended', actorId: susp.id);

    final syncEngine = SyncEngine(
      engine: engine,
      receipts: receiptStore,
      authProvider: authProvider,
    );

    final fx = TestFixture._(
      eventStore: eventStore,
      signer: signer,
      clock: clock,
      ids: ids,
      engine: engine,
      receiptStore: receiptStore,
      authProvider: authProvider,
      syncEngine: syncEngine,
      printer: printer,
    )
      ..adminId = admin.id
      ..operatorId = op.id
      ..cashierId = cashier.id
      ..viewerId = viewer.id
      ..scannerId = scanner.id
      ..suspendedId = susp.id;

    return fx;
  }
}
