import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_storage/inventory_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' as sqf;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/platform/backup_file_service.dart';

@immutable
class InventoryBootstrapConfig {
  const InventoryBootstrapConfig({
    this.dbPath,
    this.signer,
    this.databaseFactory,
    this.clock = const SystemClock(),
    this.deviceId = 'mobile-client-1',
    this.backupDirectory,
  });

  final String? dbPath;
  final EnvelopeSigner? signer;
  final DatabaseFactory? databaseFactory;
  final Clock clock;
  final String deviceId;
  final Directory? backupDirectory;
}

final inventoryBootstrapConfigProvider = Provider<InventoryBootstrapConfig>(
  (ref) => const InventoryBootstrapConfig(),
);

final backupFileServiceProvider = Provider<BackupFileService>(
  (ref) => BackupFileService(),
);

@immutable
class InventorySnapshot {
  const InventorySnapshot({
    required this.revision,
    required this.headHash,
    required this.activeActorId,
    required this.deviceId,
    required this.users,
    required this.nodes,
    required this.itemTypes,
    required this.items,
    required this.placements,
    required this.currentInventory,
    required this.reservations,
    required this.codes,
    required this.tasks,
    required this.tags,
    required this.entityTagIds,
    required this.savedViews,
    required this.trash,
    required this.shifts,
    required this.sales,
    required this.receipts,
    required this.integrityReport,
    required this.dbPath,
  });

  final int revision;
  final String headHash;
  final String activeActorId;
  final String deviceId;
  final List<User> users;
  final List<StorageNode> nodes;
  final List<ItemType> itemTypes;
  final List<Item> items;
  final List<Placement> placements;
  final List<CurrentInventoryRow> currentInventory;
  final List<Reservation> reservations;
  final List<ObjectCode> codes;
  final List<Task> tasks;
  final List<Tag> tags;
  final Map<String, Set<String>> entityTagIds;
  final List<SavedView> savedViews;
  final List<TrashEntry> trash;
  final List<PosShift> shifts;
  final List<SaleOrder> sales;
  final Map<String, FiscalReceipt> receipts;
  final StorageIntegrityReport integrityReport;
  final String dbPath;

  Map<String, ItemType> get itemTypeById => {
        for (final t in itemTypes) t.id: t,
      };

  Map<String, StorageNode> get nodeById => {
        for (final n in nodes) n.id: n,
      };

  Map<String, Item> get itemById => {
        for (final i in items) i.id: i,
      };

  /// Unplaced active items waiting in the quick-capture Bucket.
  List<Item> get bucketItems {
    final placedItemIds = {
      for (final pl in placements)
        if (pl.isActive) pl.itemId,
    };
    return items
        .where((i) => !i.deleted && i.status == ItemStatus.active && !placedItemIds.contains(i.id))
        .toList(growable: false);
  }

  List<Task> get openTasks =>
      tasks.where((t) => t.status == TaskStatus.open).toList(growable: false);

  List<Task> get syncConflictTasks => tasks
      .where((t) => t.kind == TaskKind.syncConflict)
      .toList(growable: false);

  List<Task> get openSyncConflicts => tasks
      .where((t) => t.status == TaskStatus.open && t.kind == TaskKind.syncConflict)
      .toList(growable: false);

  List<TrashEntry> get activeTrash =>
      trash.where((t) => !t.restored).toList(growable: false);

  PosShift? get openShift {
    for (final s in shifts) {
      if (s.status == PosShiftStatus.open) return s;
    }
    return null;
  }

  List<StorageNode> childNodesOf(String? parentId) => nodes
      .where((n) => !n.deleted && n.parentId == parentId)
      .toList(growable: false);

  List<StorageNode> breadcrumbFor(String? nodeId) {
    final trail = <StorageNode>[];
    final map = nodeById;
    var cursor = nodeId;
    final guard = <String>{};
    while (cursor != null && guard.add(cursor)) {
      final node = map[cursor];
      if (node == null) break;
      trail.add(node);
      cursor = node.parentId;
    }
    return trail.reversed.toList(growable: false);
  }

  List<ObjectCode> activeCodesFor(ObjectCodeTargetKind kind, String targetId) =>
      codes
          .where((c) =>
              c.status == ObjectCodeStatus.active &&
              c.target.kind == kind &&
              c.target.id == targetId)
          .toList(growable: false);

  bool hasTag(String entityId, String tagId, {String? entityType}) {
    if (entityType != null) {
      return (entityTagIds['$entityType:$entityId']?.contains(tagId) ?? false) ||
          (entityTagIds[entityId]?.contains(tagId) ?? false);
    }
    return tagsForEntity(entityId).any((t) => t.id == tagId);
  }

  List<Tag> tagsForEntity(String entityId, {String? entityType}) {
    final ids = <String>{};
    if (entityType != null) {
      ids.addAll(entityTagIds['$entityType:$entityId'] ?? const {});
      ids.addAll(entityTagIds[entityId] ?? const {});
    } else {
      ids.addAll(entityTagIds[entityId] ?? const {});
      for (final entry in entityTagIds.entries) {
        if (entry.key.endsWith(':$entityId')) {
          ids.addAll(entry.value);
        }
      }
    }
    if (ids.isEmpty) return const [];
    return tags.where((t) => ids.contains(t.id)).toList(growable: false);
  }

  String displayNameForItem(Item item) {
    if (item.label != null && item.label!.trim().isNotEmpty) {
      return item.label!;
    }
    return itemTypeById[item.typeId]?.name ?? item.id;
  }
}

class InventoryController extends AsyncNotifier<InventorySnapshot> {
  SqliteInventoryStorage? _storage;
  InventoryEngine? _engine;
  late String _activeActorId;
  late String _deviceId;
  late String _dbPath;
  late EnvelopeSigner _signer;
  late Clock _clock;
  int _idempSeq = 0;
  Future<void>? _mutationQueue;

  static bool _ffiReady = false;

  /// Serializes all state-mutating operations against the shared
  /// [InventoryEngine] and [SqliteInventoryStorage] so concurrent local writes,
  /// POS/SMARTIS operations, and peer sync reloads never interleave or race on
  /// `expectedBaseRevision`.
  Future<T> runSerializedMutation<T>(Future<T> Function() action) {
    final prev = _mutationQueue;
    final completer = Completer<void>();
    final current = completer.future;
    _mutationQueue = current;

    Future<T> execute() async {
      if (prev != null) {
        try {
          await prev;
        } catch (_) {
          // Previous mutation failed; still run the next queued mutation.
        }
      }
      try {
        return await action();
      } finally {
        if (identical(_mutationQueue, current)) {
          _mutationQueue = null;
        }
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    }

    return execute();
  }

  Future<void> close() async {
    final s = _storage;
    _storage = null;
    _engine = null;
    if (s != null) {
      await s.close();
    }
  }

  @override
  Future<InventorySnapshot> build() async {
    final config = ref.watch(inventoryBootstrapConfigProvider);
    _deviceId = config.deviceId;
    _clock = config.clock;

    ref.onDispose(() {
      close();
    });

    _dbPath = config.dbPath ?? await _resolveDefaultDbPath();
    _signer = config.signer ?? await _loadOrCreateLocalSigner(_dbPath);
    final factory = config.databaseFactory ?? _selectDatabaseFactory();

    final storage = await SqliteInventoryStorage.open(
      path: _dbPath,
      verifier: _signer,
      databaseFactory: factory,
      verifyOnOpen: true,
      strictActorMode: true,
    );
    _storage = storage;

    await _bootstrapIfEmpty(storage);

    final engine = InventoryEngine(
      eventStore: storage,
      signer: _signer,
      clock: _clock,
      securityMode: SecurityMode.secured,
      localDeviceId: _deviceId,
      paymentAdapter: LocalCashPaymentAdapter(),
      fiscalAdapter: LocalOfflineFiscalAdapter(),
      printerAdapter: VirtualPrinterAdapter(),
    );
    await engine.rebuildFromStore();
    _engine = engine;
    _activeActorId = _pickInitialActorId(engine.state);

    if (!engine.state.devices.containsKey(_deviceId)) {
      await engine.registerDevice(
        ctx: _ctx(),
        deviceId: _deviceId,
        name: 'InventoryOS Local Client',
        kind: DeviceKind.mobilePos,
        publicKey: 'local-pub-${_signer.keyId}',
        capabilities: const ['scan', 'ocr', 'pos', 'offline_sqlite'],
        boundUserId: _activeActorId,
      );
    }

    return _buildSnapshot();
  }

  static DatabaseFactory _selectDatabaseFactory() {
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      return sqf.databaseFactory;
    }
    if (!_ffiReady) {
      sqfliteFfiInit();
      _ffiReady = true;
    }
    return databaseFactoryFfi;
  }

  static Future<String> _resolveDefaultDbPath() async {
    final dir = await getApplicationDocumentsDirectory();
    final dbDir = Directory(p.join(dir.path, 'InventoryOS'));
    if (!await dbDir.exists()) {
      await dbDir.create(recursive: true);
    }
    return p.join(dbDir.path, 'inventoryos_v1.sqlite');
  }

  static Future<EnvelopeSigner> _loadOrCreateLocalSigner(String dbPath) async {
    if (dbPath == inMemoryDatabasePath) {
      return HmacSha256Signer(
        keyId: 'local-mem-key-v1',
        secret: _generateRandomHex(32),
      );
    }
    final keyFile = File('$dbPath.key.json');
    if (await keyFile.exists()) {
      final raw = jsonDecode(await keyFile.readAsString()) as Map<String, dynamic>;
      final keyId = raw['keyId'] as String;
      final secret = raw['secret'] as String;
      return HmacSha256Signer(keyId: keyId, secret: secret);
    }
    final keyId = 'local-device-key-v1';
    final secret = _generateRandomHex(32);
    await keyFile.parent.create(recursive: true);
    await keyFile.writeAsString(jsonEncode({'keyId': keyId, 'secret': secret}));
    return HmacSha256Signer(keyId: keyId, secret: secret);
  }

  static String _generateRandomHex(int byteCount) {
    final rng = Random.secure();
    final buf = StringBuffer();
    for (var i = 0; i < byteCount; i++) {
      buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  Future<void> _bootstrapIfEmpty(SqliteInventoryStorage storage) async {
    final rev = await storage.latestRevision();
    if (rev > 0) return;

    final bootEngine = InventoryEngine(
      eventStore: storage,
      signer: _signer,
      clock: _clock,
      securityMode: SecurityMode.bootstrap,
      localDeviceId: _deviceId,
    );
    await bootEngine.rebuildFromStore();

    const bootCtx = RequestContext(deviceId: 'bootstrap-init');
    await bootEngine.createRole(
      ctx: bootCtx,
      name: 'Owner',
      permissions: Permissions.all,
      explicitId: 'role-owner',
    );
    await bootEngine.createRole(
      ctx: bootCtx,
      name: 'Operator',
      permissions: const [
        Permissions.inventoryRead,
        Permissions.inventoryWrite,
        Permissions.codesRead,
        Permissions.codesScan,
        Permissions.codesManage,
        Permissions.tasksRead,
        Permissions.tasksManage,
        Permissions.trashManage,
        Permissions.posRead,
        Permissions.posShift,
        Permissions.posSell,
      ],
      explicitId: 'role-operator',
    );
    await bootEngine.createUser(
      ctx: bootCtx,
      displayName: 'Owner',
      roleIds: const ['role-owner'],
      explicitId: 'user-owner',
    );
    await bootEngine.createUser(
      ctx: bootCtx,
      displayName: 'Operator',
      roleIds: const ['role-operator'],
      explicitId: 'user-operator',
    );
  }

  static String _pickInitialActorId(InventoryState st) {
    if (st.users.containsKey('user-owner') &&
        st.users['user-owner']!.status == UserStatus.active) {
      return 'user-owner';
    }
    for (final u in st.users.values) {
      if (u.status == UserStatus.active) return u.id;
    }
    throw const DomainError('NO_ACTIVE_ACTOR', 'No active actor exists in database');
  }

  InventoryEngine get _eng {
    final e = _engine;
    if (e == null) {
      throw StateError('InventoryEngine not initialized');
    }
    return e;
  }

  SqliteInventoryStorage get _store {
    final s = _storage;
    if (s == null) {
      throw StateError('SqliteInventoryStorage not initialized');
    }
    return s;
  }

  bool get isReady => _engine != null && _storage != null;
  InventoryEngine get engine => _eng;
  SqliteInventoryStorage get storage => _store;
  EnvelopeSigner get signer => _signer;
  Clock get clock => _clock;
  String get deviceId => _deviceId;
  String get activeActorId => _activeActorId;

  /// Rebuilds the in-memory [InventoryEngine] from SQLite and refreshes UI
  /// state without acquiring [_mutationQueue]. Must ONLY be called while
  /// already holding [runSerializedMutation].
  Future<void> reloadFromStorageUnlocked() async {
    await _eng.rebuildFromStore();
    if (!_eng.state.users.containsKey(_activeActorId)) {
      _activeActorId = _pickInitialActorId(_eng.state);
    }
    await _refresh();
  }

  Future<void> reloadFromStorage() =>
      runSerializedMutation(reloadFromStorageUnlocked);

  RequestContext _ctx() {
    _idempSeq++;
    return RequestContext(
      actorId: _activeActorId,
      deviceId: _deviceId,
      idempotencyKey: 'ui-$_deviceId-${_clock.nowUtc().microsecondsSinceEpoch}-$_idempSeq',
    );
  }

  Future<InventorySnapshot> _buildSnapshot({StorageIntegrityReport? report}) async {
    final eng = _eng;
    final st = eng.state;
    final ctx = _ctx();
    final integrity = report ?? await _store.verifyIntegrity(strictActorMode: true);
    final canReadUsers =
        st.effectivePermissionsFor(_activeActorId).contains(Permissions.usersRead);
    final users = canReadUsers
        ? eng.listUsers(ctx)
        : st.users.values.toList(growable: false);
    final canReadTasks =
        st.effectivePermissionsFor(_activeActorId).contains(Permissions.tasksRead);
    final canReadCodes =
        st.effectivePermissionsFor(_activeActorId).contains(Permissions.codesRead);
    final canReadPos =
        st.effectivePermissionsFor(_activeActorId).contains(Permissions.posRead);

    return InventorySnapshot(
      revision: eng.currentRevision,
      headHash: eng.headHash,
      activeActorId: _activeActorId,
      deviceId: _deviceId,
      users: users,
      nodes: eng.listNodes(ctx),
      itemTypes: eng.listItemTypes(ctx),
      items: eng.listItems(ctx),
      placements: st.placements.values.toList(growable: false),
      currentInventory: eng.listCurrentInventory(ctx),
      reservations: eng.listReservations(ctx),
      codes: canReadCodes ? eng.listCodes(ctx) : const [],
      tasks: canReadTasks ? eng.listTasks(ctx) : const [],
      tags: st.tags.values.toList(growable: false),
      entityTagIds: {
        for (final entry in st.entityTagIds.entries)
          entry.key: Set<String>.unmodifiable(entry.value),
      },
      savedViews: st.savedViews.values.toList(growable: false),
      trash: eng.listTrash(ctx),
      shifts: canReadPos ? eng.listShifts(ctx) : const [],
      sales: canReadPos ? eng.listSales(ctx) : const [],
      receipts: Map<String, FiscalReceipt>.unmodifiable(st.posReceipts),
      integrityReport: integrity,
      dbPath: _dbPath,
    );
  }

  Future<void> _refresh({StorageIntegrityReport? report}) async {
    state = AsyncData(await _buildSnapshot(report: report));
  }

  Future<void> refresh() => _refresh();

  Future<void> setActiveActor(String actorId) => runSerializedMutation(() async {
        if (!_eng.state.users.containsKey(actorId)) return;
        _activeActorId = actorId;
        await _refresh();
      });

  // ---- HOME / BUCKET / HIERARCHY ----

  Future<Item> quickCaptureToBucket({
    required String title,
    String? sku,
    double quantity = 1,
    int? defaultPriceMinor,
    String currency = 'UAH',
    TrackingMode trackingMode = TrackingMode.bulk,
  }) =>
      runSerializedMutation(() async {
        final cleanTitle = title.trim();
        final effectiveSku = (sku != null && sku.trim().isNotEmpty)
            ? sku.trim().toUpperCase()
            : _deriveSku(cleanTitle);

        ItemType? type;
        for (final existing in _eng.state.itemTypes.values) {
          if (existing.sku.toLowerCase() == effectiveSku.toLowerCase()) {
            type = existing;
            break;
          }
        }
        type ??= await _eng.createItemType(
          ctx: _ctx(),
          sku: effectiveSku,
          name: cleanTitle,
          trackingMode: trackingMode,
          defaultPriceMinor: defaultPriceMinor,
          currency: defaultPriceMinor != null ? currency : null,
        );

        final item = await _eng.createItem(
          ctx: _ctx(),
          typeId: type.id,
          quantity: quantity,
          label: cleanTitle,
          reason: 'Quick capture to Bucket',
        );
        await _refresh();
        return item;
      });

  String _deriveSku(String title) {
    final slug = title
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final prefix = slug.isEmpty ? 'ITEM' : slug.substring(0, slug.length > 10 ? 10 : slug.length);
    return '$prefix-${_eng.currentRevision + 1}';
  }

  Future<StorageNode> createNode({
    required String name,
    required NodeKind kind,
    String? parentId,
    String? assignCodeValue,
  }) =>
      runSerializedMutation(() async {
        final node = await _eng.createNode(
          ctx: _ctx(),
          name: name,
          kind: kind,
          parentId: parentId,
        );
        if (assignCodeValue != null && assignCodeValue.trim().isNotEmpty) {
          await _eng.assignCode(
            ctx: _ctx(),
            value: assignCodeValue.trim(),
            kind: ObjectCodeKind.qr,
            target: ObjectCodeTarget(kind: ObjectCodeTargetKind.node, id: node.id),
          );
        }
        await _refresh();
        return node;
      });

  Future<Item> receiveNewOrExistingStock({
    String? existingItemId,
    String? name,
    String? sku,
    required String nodeId,
    required double quantity,
    int? defaultPriceMinor,
    String currency = 'UAH',
    String? reason,
    String? resolveTaskId,
    String? resolution,
  }) =>
      runSerializedMutation(() async {
        if (existingItemId != null) {
          await _eng.receiveItem(
            ctx: _ctx(),
            itemId: existingItemId,
            nodeId: nodeId,
            quantity: quantity,
            reason: reason ?? 'Warehouse receive',
            resolveTaskId: resolveTaskId,
            resolution: resolution,
          );
          await _refresh();
          return _eng.state.items[existingItemId]!;
        }

        final cleanName = (name ?? 'Stock Item').trim();
        final effectiveSku = (sku != null && sku.trim().isNotEmpty)
            ? sku.trim().toUpperCase()
            : _deriveSku(cleanName);
        ItemType? type;
        for (final existing in _eng.state.itemTypes.values) {
          if (existing.sku.toLowerCase() == effectiveSku.toLowerCase()) {
            type = existing;
            break;
          }
        }
        type ??= await _eng.createItemType(
          ctx: _ctx(),
          sku: effectiveSku,
          name: cleanName,
          trackingMode: TrackingMode.bulk,
          defaultPriceMinor: defaultPriceMinor,
          currency: defaultPriceMinor != null ? currency : null,
        );

        final item = await _eng.createItem(
          ctx: _ctx(),
          typeId: type.id,
          quantity: quantity,
          label: cleanName,
          reason: reason ?? 'Warehouse receive',
        );
        await _eng.placeItem(
          ctx: _ctx(),
          itemId: item.id,
          nodeId: nodeId,
          quantity: quantity,
          reason: reason ?? 'Initial placement on receive',
        );
        await _refresh();
        return _eng.state.items[item.id]!;
      });

  Future<Placement> placeItem({
    required String itemId,
    required String nodeId,
    double? quantity,
    String? reason,
  }) =>
      runSerializedMutation(() async {
        final placement = await _eng.placeItem(
          ctx: _ctx(),
          itemId: itemId,
          nodeId: nodeId,
          quantity: quantity,
          reason: reason,
        );
        await _refresh();
        return placement;
      });

  Future<Placement> moveOrSplitItem({
    required String itemId,
    String? fromNodeId,
    required String toNodeId,
    double? quantity,
    String? reason,
  }) =>
      runSerializedMutation(() async {
        final placement = await _eng.moveItem(
          ctx: _ctx(),
          itemId: itemId,
          fromNodeId: fromNodeId,
          toNodeId: toNodeId,
          quantity: quantity,
          reason: reason,
        );
        await _refresh();
        return placement;
      });

  Future<ReservationResult> reserveItem({
    required String itemId,
    String? fromNodeId,
    required double quantity,
    required String reason,
  }) =>
      runSerializedMutation(() async {
        final res = await _eng.reserveItem(
          ctx: _ctx(),
          itemId: itemId,
          fromNodeId: fromNodeId,
          quantity: quantity,
          reason: reason,
        );
        await _refresh();
        return res;
      });

  Future<ReservationResult> releaseReservation({
    required String reservationId,
    required String reason,
  }) =>
      runSerializedMutation(() async {
        final res = await _eng.releaseReservation(
          ctx: _ctx(),
          reservationId: reservationId,
          reason: reason,
        );
        await _refresh();
        return res;
      });

  Future<FulfillmentResult> fulfillReservation({
    required String reservationId,
    required String reason,
  }) =>
      runSerializedMutation(() async {
        final res = await _eng.fulfillReservation(
          ctx: _ctx(),
          reservationId: reservationId,
          reason: reason,
        );
        await _refresh();
        return res;
      });

  Future<ConsumptionResult> consumeItem({
    required String itemId,
    String? fromNodeId,
    double? quantity,
    String? reason,
  }) =>
      runSerializedMutation(() async {
        final res = await _eng.consumeItem(
          ctx: _ctx(),
          itemId: itemId,
          fromNodeId: fromNodeId,
          quantity: quantity,
          reason: reason,
        );
        await _refresh();
        return res;
      });

  Future<CountResult> countItem({
    required String itemId,
    required String nodeId,
    required double countedQuantity,
    bool applyAdjustment = false,
    String? reason,
  }) =>
      runSerializedMutation(() async {
        final res = await _eng.countItem(
          ctx: _ctx(),
          itemId: itemId,
          nodeId: nodeId,
          countedQuantity: countedQuantity,
          applyAdjustment: applyAdjustment,
          reason: reason,
        );
        await _refresh();
        return res;
      });

  // ---- CODES & SCANNING ----

  Future<CodeResolution> resolveCode(String value) =>
      runSerializedMutation(() async {
        final resolved = await _eng.resolveCode(ctx: _ctx(), value: value);
        await _refresh();
        return resolved;
      });

  Future<ObjectCode> assignCode({
    required String value,
    required ObjectCodeTarget target,
    ObjectCodeKind kind = ObjectCodeKind.qr,
  }) =>
      runSerializedMutation(() async {
        final code = await _eng.assignCode(
          ctx: _ctx(),
          value: value,
          kind: kind,
          target: target,
        );
        await _refresh();
        return code;
      });

  Future<ObjectCode> revokeCode({
    required String codeId,
    required String reason,
  }) =>
      runSerializedMutation(() async {
        final code = await _eng.revokeCode(
          ctx: _ctx(),
          codeId: codeId,
          reason: reason,
        );
        await _refresh();
        return code;
      });

  // ---- TAGS, SAVED VIEWS & TRASH ----

  Future<Tag> createTag(String name, {String? colorHex}) =>
      runSerializedMutation(() async {
        final tag = await _eng.createTag(ctx: _ctx(), name: name, colorHex: colorHex);
        await _refresh();
        return tag;
      });

  Future<void> tagEntity({
    required String entityType,
    required String entityId,
    required String tagId,
  }) =>
      runSerializedMutation(() async {
        await _eng.tagEntity(
          ctx: _ctx(),
          entityType: entityType,
          entityId: entityId,
          tagId: tagId,
        );
        await _refresh();
      });

  Future<SavedView> createSavedView({
    required String name,
    required Map<String, Object?> query,
  }) =>
      runSerializedMutation(() async {
        final view = await _eng.createSavedView(ctx: _ctx(), name: name, query: query);
        await _refresh();
        return view;
      });

  Future<TrashEntry> softDeleteEntity({
    required String entityType,
    required String entityId,
    required String reason,
  }) =>
      runSerializedMutation(() async {
        final entry = await _eng.softDeleteEntity(
          ctx: _ctx(),
          entityType: entityType,
          entityId: entityId,
          reason: reason,
        );
        await _refresh();
        return entry;
      });

  Future<TrashEntry> restoreEntity({
    required String trashId,
    required String reason,
  }) =>
      runSerializedMutation(() async {
        final entry = await _eng.restoreEntity(
          ctx: _ctx(),
          trashId: trashId,
          reason: reason,
        );
        await _refresh();
        return entry;
      });

  // ---- MOBILE POS ----

  Future<PosShift> openShift({
    required String warehouseNodeId,
    required int openingCashMinor,
    required String currency,
  }) =>
      runSerializedMutation(() async {
        final shift = await _eng.openShift(
          ctx: _ctx(),
          warehouseNodeId: warehouseNodeId,
          openingCashMinor: openingCashMinor,
          currency: currency,
        );
        await _refresh();
        return shift;
      });

  Future<PosShift> closeShift({
    required String shiftId,
    required int closingCashMinor,
    String? notes,
  }) =>
      runSerializedMutation(() async {
        final shift = await _eng.closeShift(
          ctx: _ctx(),
          shiftId: shiftId,
          closingCashMinor: closingCashMinor,
          notes: notes,
        );
        await _refresh();
        return shift;
      });

  Future<SaleOrder> createSale({
    required String shiftId,
    String? customerRef,
  }) =>
      runSerializedMutation(() async {
        final sale = await _eng.createSale(
          ctx: _ctx(),
          shiftId: shiftId,
          customerRef: customerRef,
        );
        await _refresh();
        return sale;
      });

  Future<SaleOrder> addSaleItem({
    required String saleId,
    required String itemId,
    required String nodeId,
    required double quantity,
    required int unitPriceMinor,
    int taxMinor = 0,
  }) =>
      runSerializedMutation(() async {
        final sale = await _eng.addSaleItem(
          ctx: _ctx(),
          saleId: saleId,
          itemId: itemId,
          nodeId: nodeId,
          quantity: quantity,
          unitPriceMinor: unitPriceMinor,
          taxMinor: taxMinor,
        );
        await _refresh();
        return sale;
      });

  Future<SaleOrder> removeSaleItem({
    required String saleId,
    required String lineId,
    required String reason,
  }) =>
      runSerializedMutation(() async {
        final sale = await _eng.removeSaleItem(
          ctx: _ctx(),
          saleId: saleId,
          lineId: lineId,
          reason: reason,
        );
        await _refresh();
        return sale;
      });

  Future<SaleCompletionResult> payAndCompleteSale({
    required String saleId,
    PaymentMethod method = PaymentMethod.cash,
    bool issueFiscalReceipt = true,
  }) =>
      runSerializedMutation(() async {
        final sale = _eng.state.posSales[saleId];
        if (sale == null) {
          throw DomainError('SALE_NOT_FOUND', 'Unknown sale: $saleId');
        }
        await _eng.authorizeAndCapturePayment(
          ctx: _ctx(),
          saleId: saleId,
          method: method,
          amountMinor: sale.totalMinor,
        );
        final completed = await _eng.completeSale(
          ctx: _ctx(),
          saleId: saleId,
          issueFiscalReceipt: issueFiscalReceipt,
        );
        await _refresh();
        return completed;
      });

  Future<SaleOrder> voidSale({
    required String saleId,
    required String reason,
  }) =>
      runSerializedMutation(() async {
        final sale = await _eng.voidSale(ctx: _ctx(), saleId: saleId, reason: reason);
        await _refresh();
        return sale;
      });

  // ---- MANAGER: TASKS, AUDIT, INTEGRITY, BACKUP/RESTORE ----

  Future<Task> resolveTask({
    required String taskId,
    required String resolution,
  }) =>
      runSerializedMutation(() async {
        final task = await _eng.resolveTask(
          ctx: _ctx(),
          taskId: taskId,
          resolution: resolution,
        );
        await _refresh();
        return task;
      });

  Future<Task> dismissTask({
    required String taskId,
    required String reason,
  }) =>
      runSerializedMutation(() async {
        final task = await _eng.dismissTask(
          ctx: _ctx(),
          taskId: taskId,
          reason: reason,
        );
        await _refresh();
        return task;
      });

  Future<List<ActorAuditEntry>> getActorAuditTrail(String actorId) {
    return _eng.getActorAuditTrail(_ctx(), actorId);
  }

  Future<StorageIntegrityReport> runIntegrityCheck() async {
    final report = await _store.verifyIntegrity(strictActorMode: true);
    await _refresh(report: report);
    return report;
  }

  Future<SignedStateSnapshot> createSignedCheckpoint() =>
      runSerializedMutation(() async {
        final snap = await _store.createAndSaveCheckpoint(
          signer: _signer,
          createdAt: _clock.nowUtc().toIso8601String(),
        );
        await _refresh();
        return snap;
      });

  Future<({String json, File? file})> exportBackup({bool writeFile = true}) async {
    final json = await _store.exportBackup(
      signer: _signer,
      exportedAt: _clock.nowUtc().toIso8601String(),
    );
    File? savedFile;
    if (writeFile) {
      final config = ref.read(inventoryBootstrapConfigProvider);
      final svc = ref.read(backupFileServiceProvider);
      savedFile = await svc.writeBackupJson(json, directory: config.backupDirectory);
    }
    return (json: json, file: savedFile);
  }

  Future<BackupRestoreResult> restoreBackup(String backupJson) =>
      runSerializedMutation(() async {
        final result = await _store.restoreBackup(
          backupJson,
          verifier: _signer,
          strictActorMode: true,
        );
        await _eng.rebuildFromStore();
        _activeActorId = _pickInitialActorId(_eng.state);
        await _refresh();
        return result;
      });
}

final inventoryControllerProvider =
    AsyncNotifierProvider<InventoryController, InventorySnapshot>(
  InventoryController.new,
);