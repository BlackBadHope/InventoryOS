import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'sqlite_schema.dart';

/// Synthetic load scale levels from Home/Apartment (L1) to Enterprise Warehouse (L4).
enum ScaleLevel {
  l1('L1', 'Home / Apartment'),
  l2('L2', 'Small Warehouse / Cafe'),
  l3('L3', 'Retail Store'),
  l4('L4', 'Enterprise Warehouse');

  final String code;
  final String label;
  const ScaleLevel(this.code, this.label);

  static ScaleLevel parse(String raw) {
    final norm = raw.trim().toLowerCase();
    for (final v in values) {
      if (v.name == norm || v.code.toLowerCase() == norm) return v;
    }
    throw ArgumentError('Unknown scale level "$raw". Expected one of: l1, l2, l3, l4');
  }
}

@immutable
final class ScaleProfile {
  final ScaleLevel level;
  final int skuCount;
  final int nodeCount;
  final int targetEvents;
  final int shiftCount;
  final int salesCount;
  final int refundCount;
  final int reservationCount;
  final int discrepancyCount;

  const ScaleProfile({
    required this.level,
    required this.skuCount,
    required this.nodeCount,
    required this.targetEvents,
    required this.shiftCount,
    required this.salesCount,
    required this.refundCount,
    required this.reservationCount,
    required this.discrepancyCount,
  });

  static ScaleProfile forLevel(ScaleLevel level) => switch (level) {
        ScaleLevel.l1 => const ScaleProfile(
            level: ScaleLevel.l1,
            skuCount: 100,
            nodeCount: 15,
            targetEvents: 500,
            shiftCount: 0,
            salesCount: 0,
            refundCount: 0,
            reservationCount: 5,
            discrepancyCount: 2,
          ),
        ScaleLevel.l2 => const ScaleProfile(
            level: ScaleLevel.l2,
            skuCount: 1500,
            nodeCount: 100,
            targetEvents: 15000,
            shiftCount: 4,
            salesCount: 400,
            refundCount: 15,
            reservationCount: 40,
            discrepancyCount: 15,
          ),
        ScaleLevel.l3 => const ScaleProfile(
            level: ScaleLevel.l3,
            skuCount: 10000,
            nodeCount: 500,
            targetEvents: 100000,
            shiftCount: 12,
            salesCount: 3000,
            refundCount: 150,
            reservationCount: 250,
            discrepancyCount: 80,
          ),
        ScaleLevel.l4 => const ScaleProfile(
            level: ScaleLevel.l4,
            skuCount: 50000,
            nodeCount: 2000,
            targetEvents: 250000,
            shiftCount: 16,
            salesCount: 5000,
            refundCount: 250,
            reservationCount: 600,
            discrepancyCount: 200,
          ),
      };
}

@immutable
final class GeneratedDbSummary {
  final ScaleLevel level;
  final String dbPath;
  final int seed;
  final int skuCount;
  final int nodeCount;
  final int itemCount;
  final int eventCount;
  final int salesCount;
  final int refundCount;
  final int reservationCount;
  final int discrepancyCount;
  final int dbBytes;
  final int elapsedMs;
  final double eventsPerSec;
  final String headHash;
  final String adminUserId;
  final String cashierUserId;
  final String openShiftId;
  final String primaryWarehouseNodeId;
  final List<String> sampleSearchTerms;
  final List<String> sampleBarcodes;
  final List<String> sampleSkus;
  final List<({String itemId, String nodeId, int unitPriceMinor})> sellableItems;

  const GeneratedDbSummary({
    required this.level,
    required this.dbPath,
    required this.seed,
    required this.skuCount,
    required this.nodeCount,
    required this.itemCount,
    required this.eventCount,
    required this.salesCount,
    required this.refundCount,
    required this.reservationCount,
    required this.discrepancyCount,
    required this.dbBytes,
    required this.elapsedMs,
    required this.eventsPerSec,
    required this.headHash,
    required this.adminUserId,
    required this.cashierUserId,
    required this.openShiftId,
    required this.primaryWarehouseNodeId,
    required this.sampleSearchTerms,
    required this.sampleBarcodes,
    required this.sampleSkus,
    required this.sellableItems,
  });

  double get dbSizeMb => dbBytes / (1024 * 1024);

  Map<String, Object?> toJson() => <String, Object?>{
        'level': level.code,
        'label': level.label,
        'seed': seed,
        'skuCount': skuCount,
        'nodeCount': nodeCount,
        'itemCount': itemCount,
        'eventCount': eventCount,
        'salesCount': salesCount,
        'refundCount': refundCount,
        'reservationCount': reservationCount,
        'discrepancyCount': discrepancyCount,
        'dbBytes': dbBytes,
        'dbSizeMb': double.parse(dbSizeMb.toStringAsFixed(2)),
        'elapsedMs': elapsedMs,
        'eventsPerSec': double.parse(eventsPerSec.toStringAsFixed(1)),
        'headHash': headHash,
      };
}

/// Deterministic, seeded pure-Dart synthetic InventoryOS SQLite database generator.
/// Produces cryptographically valid hash chains, signed envelopes, checkpoints,
/// multilingual (UK/EN/RU) catalogs, POS shifts/sales/refunds, reservations, and discrepancies.
final class SyntheticLoadGenerator {
  static bool _ffiReady = false;

  static const List<String> _ukProducts = <String>[
    'Кава зернова Арабіка',
    'Дриль акумуляторний',
    'Фільтр масляний',
    'Лампа світлодіодна',
    'Кабель живлення',
    'Ноутбук офісний',
    'Термочашка сталева',
    'Молоко ультрапастеризоване',
    'Чай зелений листовий',
    'Папір офісний А4',
    'Шуруповерт ударний',
    'Клавіатура механічна',
    'Миша бездротова',
    'Навушники студійні',
    'Зарядний пристрій USB-C',
    'Акумулятор літієвий',
    'Набір викруток',
    'Рулетка будівельна',
    'Скотч пакувальний',
    'Коробка картонна',
  ];

  static const List<String> _enProducts = <String>[
    'Arabica Coffee Beans',
    'Cordless Impact Drill',
    'Hydraulic Oil Filter',
    'LED Floodlight 50W',
    'Shielded Power Cable',
    'Thermal Label Printer',
    'Stainless Steel Tumbler',
    'Barista Oat Milk',
    'Matcha Green Tea',
    'A4 Copy Paper Ream',
    'Torque Wrench Set',
    'Mechanical Keyboard',
    'Wireless Barcode Scanner',
    'Industrial Ear Muffs',
    'GaN USB-C Charger 65W',
    'LiFePO4 Battery Pack',
    'Precision Screwdriver Kit',
    'Laser Distance Meter',
    'Heavy Duty Packing Tape',
    'Corrugated Shipping Box',
  ];

  static const List<String> _ruProducts = <String>[
    'Кофе в зернах Эспрессо',
    'Перфоратор сетевой',
    'Фильтр воздушный',
    'Светильник потолочный LED',
    'Кабель витая пара',
    'Принтер чеков термо',
    'Термос вакуумный',
    'Сироп ванильный',
    'Чай черный крупнолистовой',
    'Бумага для принтера А4',
    'Набор гаечных ключей',
    'Сканер штрих-кодов',
    'Весы торговые электронные',
    'Перчатки рабочие нитрил',
    'Блок питания 24В',
    'Батарейка щелочная АА',
    'Нож строительный',
    'Уровень лазерный',
    'Стрейч-пленка паллетная',
    'Контейнер складской',
  ];

  static const List<String> _brands = <String>[
    'Makita',
    'Bosch',
    'DeWalt',
    'Lavazza',
    'Philips',
    'Zebra',
    'Honeywell',
    'Schneider',
    'Dnipro-M',
    'KyivTech',
    'NordicPro',
    'Varta',
    '3M',
    'Epson',
    'Karcher',
    'Samsung',
  ];

  static const List<String> _categories = <String>[
    'tools',
    'electronics',
    'beverages',
    'consumables',
    'packaging',
    'lighting',
    'hardware',
    'office',
  ];

  static const List<String> _units = <String>['pcs', 'pack', 'box', 'kg', 'l'];

  static DatabaseFactory _ensureFfi() {
    if (!_ffiReady) {
      sqfliteFfiInit();
      _ffiReady = true;
    }
    return databaseFactoryFfi;
  }

  static String _ean13(int index) {
    final body = '482${(100000000 + index).toString().padLeft(9, '0')}';
    var sum = 0;
    for (var i = 0; i < 12; i++) {
      final d = body.codeUnitAt(i) - 48;
      sum += i.isEven ? d : d * 3;
    }
    final check = (10 - (sum % 10)) % 10;
    return '$body$check';
  }

  /// Generates a complete, cryptographically valid InventoryOS SQLite database at [dbPath].
  /// Optionally exports a catalog JSON file to [exportCatalogDir] for downstream benchmark suites.
  static Future<GeneratedDbSummary> generate({
    required ScaleProfile profile,
    required String dbPath,
    required EnvelopeSigner signer,
    int seed = 20261203,
    String? exportCatalogDir,
    DatabaseFactory? databaseFactory,
    bool createCheckpoint = true,
  }) async {
    final sw = Stopwatch()..start();
    final rng = Random(seed ^ profile.level.index * 7919);

    final outFile = File(dbPath);
    if (await outFile.exists()) {
      await outFile.delete();
    }
    final walFile = File('$dbPath-wal');
    if (await walFile.exists()) await walFile.delete();
    final shmFile = File('$dbPath-shm');
    if (await shmFile.exists()) await shmFile.delete();
    await outFile.parent.create(recursive: true);

    final factory = databaseFactory ?? _ensureFfi();
    final db = await factory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: SqliteSchema.schemaVersion,
        singleInstance: false,
        onCreate: (db, version) async {
          for (final stmt in SqliteSchema.createStatements) {
            await db.execute(stmt);
          }
        },
      ),
    );

    try {
      // Speed up bulk generation while keeping resulting DB 100% standard SQLite.
      await db.rawQuery('PRAGMA journal_mode = WAL');
      await db.execute('PRAGMA synchronous = NORMAL');
      await db.execute('PRAGMA temp_store = MEMORY');
      await db.execute('PRAGMA cache_size = -64000');
      await db.execute('PRAGMA mmap_size = 268435456');

      var ftsAvailable = false;
      try {
        await db.execute(SqliteSchema.createCatalogFtsStatement);
        ftsAvailable = true;
      } catch (_) {
        ftsAvailable = false;
      }

      var revision = 0;
      var prevHash = HashChainConstants.genesisHash;
      var nowMs = DateTime.utc(2026, 11, 1, 8, 0, 0).millisecondsSinceEpoch;
      var hlc = Hlc(physicalMs: nowMs, logical: 0, nodeId: 'gen-node-1');
      final state = InventoryState();
      final pendingRows = <Map<String, Object?>>[];

      Future<void> flushEvents() async {
        if (pendingRows.isEmpty) return;
        await db.transaction((txn) async {
          final batch = txn.batch();
          for (final row in pendingRows) {
            batch.insert('events', row, conflictAlgorithm: ConflictAlgorithm.abort);
          }
          await batch.commit(noResult: true);
        });
        pendingRows.clear();
      }

      Future<EventEnvelope> emit({
        required DomainEventType eventType,
        required AggregateType aggregateType,
        required String aggregateId,
        required int entityVersion,
        required Map<String, Object?> payload,
        String? actorId,
        bool bootstrapMode = false,
        String originDeviceId = 'gen-node-1',
        String? causalTransactionId,
      }) async {
        revision++;
        if (revision % 50 == 0) {
          nowMs += 1000;
        }
        hlc = hlc.tick(nowMs);
        final occurredAt = DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true).toIso8601String();
        final eventId = 'evt-${revision.toString().padLeft(7, '0')}';
        final env = await EventEnvelope.seal(
          revision: revision,
          eventId: eventId,
          eventType: eventType,
          aggregateType: aggregateType,
          aggregateId: aggregateId,
          hlc: hlc,
          occurredAt: occurredAt,
          originDeviceId: originDeviceId,
          actorId: actorId,
          bootstrapMode: bootstrapMode,
          causalTransactionId: causalTransactionId,
          baseRevision: revision - 1,
          entityVersion: entityVersion,
          idempotencyKey: eventId,
          prevHash: prevHash,
          payload: payload,
          signer: signer,
        );
        prevHash = env.eventHash;
        state.apply(env);

        pendingRows.add(<String, Object?>{
          'revision': env.revision,
          'event_id': env.eventId,
          'schema_version': env.schemaVersion,
          'event_type': env.eventType.wireName,
          'aggregate_type': env.aggregateType.wireName,
          'aggregate_id': env.aggregateId,
          'hlc_canonical': env.hlc.toCanonicalString(),
          'hlc_json': CanonicalJson.encode(env.hlc.toJson()),
          'occurred_at': env.occurredAt,
          'origin_device_id': env.originDeviceId,
          'actor_id': env.actorId,
          'bootstrap_mode': env.bootstrapMode ? 1 : 0,
          'causal_transaction_id': env.causalTransactionId,
          'base_revision': env.baseRevision,
          'entity_version': env.entityVersion,
          'idempotency_key': env.idempotencyKey,
          'prev_hash': env.prevHash,
          'event_hash': env.eventHash,
          'signature_json': CanonicalJson.encode(env.signature.toJson()),
          'payload_json': CanonicalJson.encode(env.payload),
          'envelope_json': CanonicalJson.encode(env.toJson()),
        });

        if (pendingRows.length >= 2000) {
          await flushEvents();
        }
        return env;
      }

      // 1. Bootstrap Roles & Users
      const adminId = 'user-admin';
      const cashierId = 'user-cashier';
      const viewerId = 'user-viewer';

      await emit(
        eventType: DomainEventType.roleCreated,
        aggregateType: AggregateType.role,
        aggregateId: 'role-admin',
        entityVersion: 1,
        bootstrapMode: true,
        payload: <String, Object?>{'name': 'Admin', 'permissions': Permissions.all, 'metadata': const <String, Object?>{}},
      );
      await emit(
        eventType: DomainEventType.roleCreated,
        aggregateType: AggregateType.role,
        aggregateId: 'role-cashier',
        entityVersion: 1,
        bootstrapMode: true,
        payload: <String, Object?>{
          'name': 'Cashier',
          'permissions': const <String>[
            Permissions.inventoryRead,
            Permissions.inventoryWrite,
            Permissions.codesScan,
            Permissions.posSell,
            Permissions.posShift,
            Permissions.posRefund,
          ],
          'metadata': const <String, Object?>{},
        },
      );
      await emit(
        eventType: DomainEventType.roleCreated,
        aggregateType: AggregateType.role,
        aggregateId: 'role-viewer',
        entityVersion: 1,
        bootstrapMode: true,
        payload: <String, Object?>{
          'name': 'Viewer',
          'permissions': const <String>[Permissions.inventoryRead],
          'metadata': const <String, Object?>{},
        },
      );
      await emit(
        eventType: DomainEventType.userCreated,
        aggregateType: AggregateType.user,
        aggregateId: adminId,
        entityVersion: 1,
        bootstrapMode: true,
        payload: <String, Object?>{'displayName': 'Olena Admin', 'roleIds': const <String>['role-admin'], 'metadata': const <String, Object?>{}},
      );
      await emit(
        eventType: DomainEventType.userCreated,
        aggregateType: AggregateType.user,
        aggregateId: cashierId,
        entityVersion: 1,
        bootstrapMode: true,
        payload: <String, Object?>{'displayName': 'Taras Cashier', 'roleIds': const <String>['role-cashier'], 'metadata': const <String, Object?>{}},
      );
      await emit(
        eventType: DomainEventType.userCreated,
        aggregateType: AggregateType.user,
        aggregateId: viewerId,
        entityVersion: 1,
        bootstrapMode: true,
        payload: <String, Object?>{'displayName': 'Iryna Viewer', 'roleIds': const <String>['role-viewer'], 'metadata': const <String, Object?>{}},
      );

      // 2. Storage Node Hierarchy
      final nodeIds = <String>[];
      final leafNodeIds = <String>[];
      final whCount = max(1, (profile.nodeCount / 100).ceil().clamp(1, 10));
      final zoneCount = max(2, (profile.nodeCount / 20).ceil().clamp(2, 60));

      for (var i = 0; i < profile.nodeCount; i++) {
        final nodeId = 'node-${(i + 1).toString().padLeft(5, '0')}';
        String name;
        NodeKind kind;
        String? parentId;
        if (i < whCount) {
          kind = NodeKind.warehouse;
          name = i == 0 ? 'Головний склад #1 / Main Warehouse' : 'Склад #${i + 1} / Warehouse ${i + 1}';
          parentId = null;
        } else if (i < whCount + zoneCount) {
          kind = NodeKind.zone;
          final pIdx = i % whCount;
          parentId = nodeIds[pIdx];
          name = 'Зона ${String.fromCharCode(65 + (i % 26))}-${i + 1}';
        } else {
          final mod = i % 3;
          kind = mod == 0 ? NodeKind.rack : (mod == 1 ? NodeKind.shelf : NodeKind.bin);
          final pIdx = whCount + (i % zoneCount);
          parentId = nodeIds[pIdx < nodeIds.length ? pIdx : 0];
          name = mod == 0 ? 'Стелаж R-${i + 1}' : (mod == 1 ? 'Полиця S-${i + 1}' : 'Комірка B-${i + 1}');
          leafNodeIds.add(nodeId);
        }
        nodeIds.add(nodeId);
        await emit(
          eventType: DomainEventType.nodeCreated,
          aggregateType: AggregateType.node,
          aggregateId: nodeId,
          entityVersion: 1,
          actorId: adminId,
          payload: <String, Object?>{
            'name': name,
            'kind': kind.name,
            'parentId': parentId,
            'labels': <String>[profile.level.code.toLowerCase()],
            'metadata': <String, Object?>{'zoneIndex': i % 10},
          },
        );
      }
      if (leafNodeIds.isEmpty) leafNodeIds.addAll(nodeIds);
      final primaryWarehouseNodeId = nodeIds.first;

      // 3. Multilingual SKUs (ItemTypes), Items, Active Placements, and EAN-13 Barcodes
      final itemMeta = <({String itemId, String typeId, String nodeId, String placementId, double qty, int priceMinor, int version})>[];
      final sampleSearchTerms = <String>[];
      final sampleBarcodes = <String>[];
      final sampleSkus = <String>[];
      final catalogExport = <Map<String, Object?>>[];
      var codeSeq = 0;

      for (var i = 0; i < profile.skuCount; i++) {
        final typeId = 'type-${(i + 1).toString().padLeft(6, '0')}';
        final itemId = 'item-${(i + 1).toString().padLeft(6, '0')}';
        final plId = 'pl-init-${(i + 1).toString().padLeft(6, '0')}';
        final category = _categories[i % _categories.length];
        final brand = _brands[(i + rng.nextInt(_brands.length)) % _brands.length];
        final langMod = i % 3;
        final baseTitle = langMod == 0
            ? _ukProducts[i % _ukProducts.length]
            : (langMod == 1 ? _enProducts[i % _enProducts.length] : _ruProducts[i % _ruProducts.length]);
        final sku = '${category.substring(0, 3).toUpperCase()}-${(i + 1).toString().padLeft(6, '0')}';
        final name = '$baseTitle $brand #${i + 1}';
        final priceMinor = (150 + rng.nextInt(45000)) * 100;
        final unit = _units[i % _units.length];
        final qty = (20 + rng.nextInt(180)).toDouble();
        final nodeId = leafNodeIds[i % leafNodeIds.length];
        final barcode = _ean13(i + 1);
        final label = '$brand $baseTitle Lot-${(i % 97) + 1}';

        await emit(
          eventType: DomainEventType.itemTypeCreated,
          aggregateType: AggregateType.itemType,
          aggregateId: typeId,
          entityVersion: 1,
          actorId: adminId,
          payload: <String, Object?>{
            'sku': sku,
            'name': name,
            'trackingMode': TrackingMode.bulk.name,
            'unit': unit,
            'defaultPriceMinor': priceMinor,
            'currency': 'UAH',
            'labels': <String>[category, brand.toLowerCase()],
            'metadata': <String, Object?>{'category': category, 'brand': brand, 'lang': langMod == 0 ? 'uk' : (langMod == 1 ? 'en' : 'ru')},
          },
        );
        await emit(
          eventType: DomainEventType.itemCreated,
          aggregateType: AggregateType.item,
          aggregateId: itemId,
          entityVersion: 1,
          actorId: adminId,
          payload: <String, Object?>{
            'typeId': typeId,
            'quantity': qty,
            'label': label,
            'metadata': <String, Object?>{'sku': sku, 'barcode': barcode},
            'reason': 'Initial catalog import',
          },
        );
        await emit(
          eventType: DomainEventType.itemPlaced,
          aggregateType: AggregateType.item,
          aggregateId: itemId,
          entityVersion: 2,
          actorId: adminId,
          payload: <String, Object?>{
            'placementId': plId,
            'toNodeId': nodeId,
            'quantity': qty,
            'reason': 'Initial putaway',
          },
        );

        // Assign EAN-13 barcode for all SKUs up to L3 and 50% at L4 (keeps event budget balanced while giving 25k+ barcodes at L4)
        final assignCode = profile.level != ScaleLevel.l4 || i.isEven;
        if (assignCode) {
          codeSeq++;
          await emit(
            eventType: DomainEventType.codeAssigned,
            aggregateType: AggregateType.code,
            aggregateId: 'code-${codeSeq.toString().padLeft(6, '0')}',
            entityVersion: 1,
            actorId: adminId,
            payload: <String, Object?>{
              'value': barcode,
              'kind': ObjectCodeKind.barcode.name,
              'target': <String, Object?>{'kind': ObjectCodeTargetKind.item.name, 'id': itemId},
            },
          );
        }

        itemMeta.add((
          itemId: itemId,
          typeId: typeId,
          nodeId: nodeId,
          placementId: plId,
          qty: qty,
          priceMinor: priceMinor,
          version: 2,
        ));

        if (sampleSkus.length < 120 && (i % max(1, profile.skuCount ~/ 120) == 0)) {
          sampleSkus.add(sku);
          sampleSearchTerms.add(baseTitle.split(' ').first);
          if (assignCode) sampleBarcodes.add(barcode);
        }
        if (exportCatalogDir != null && catalogExport.length < 2000) {
          catalogExport.add(<String, Object?>{
            'sku': sku,
            'name': name,
            'barcode': assignCode ? barcode : null,
            'itemId': itemId,
            'typeId': typeId,
            'nodeId': nodeId,
            'category': category,
            'brand': brand,
            'priceMinor': priceMinor,
            'currency': 'UAH',
          });
        }
      }

      // Mutable working state for stock tracking during event generation
      final itemQty = <String, double>{for (final m in itemMeta) m.itemId: m.qty};
      final itemVer = <String, int>{for (final m in itemMeta) m.itemId: m.version};
      final itemPl = <String, String>{for (final m in itemMeta) m.itemId: m.placementId};
      final itemNode = <String, String>{for (final m in itemMeta) m.itemId: m.nodeId};
      final itemPrice = <String, int>{for (final m in itemMeta) m.itemId: m.priceMinor};
      final reservedByItem = <String, double>{};
      var plSeq = 0;

      // 4. Reservations
      for (var i = 0; i < profile.reservationCount && i < itemMeta.length; i++) {
        final m = itemMeta[(i * 7) % itemMeta.length];
        final avail = itemQty[m.itemId]! - (reservedByItem[m.itemId] ?? 0.0);
        if (avail < 2.0) continue;
        final resQty = 1.0;
        reservedByItem[m.itemId] = (reservedByItem[m.itemId] ?? 0.0) + resQty;
        itemVer[m.itemId] = itemVer[m.itemId]! + 1;
        await emit(
          eventType: DomainEventType.itemReserved,
          aggregateType: AggregateType.reservation,
          aggregateId: 'res-${(i + 1).toString().padLeft(6, '0')}',
          entityVersion: 1,
          actorId: adminId,
          payload: <String, Object?>{
            'itemId': m.itemId,
            'nodeId': itemNode[m.itemId]!,
            'placementId': itemPl[m.itemId]!,
            'quantity': resQty,
            'reason': 'Order reservation #${i + 1}',
          },
        );
      }

      // 5. Discrepancy / Low-Stock Tasks
      for (var i = 0; i < profile.discrepancyCount && i < itemMeta.length; i++) {
        final m = itemMeta[(i * 11) % itemMeta.length];
        await emit(
          eventType: DomainEventType.taskCreated,
          aggregateType: AggregateType.task,
          aggregateId: 'task-${(i + 1).toString().padLeft(6, '0')}',
          entityVersion: 1,
          actorId: adminId,
          payload: <String, Object?>{
            'kind': i.isEven ? TaskKind.countDiscrepancy.wireName : TaskKind.manualReview.wireName,
            'severity': i % 3 == 0 ? TaskSeverity.critical.name : TaskSeverity.warning.name,
            'source': TaskSource.inventoryCount.wireName,
            'title': i.isEven ? 'Розбіжність обліку #${i + 1}' : 'Low stock alert #${i + 1}',
            'description': 'Automated cycle count discrepancy on ${m.itemId}',
            'relatedItemId': m.itemId,
            'relatedNodeId': itemNode[m.itemId]!,
            'metadata': <String, Object?>{'expected': itemQty[m.itemId], 'delta': -1},
          },
        );
      }

      // 6. POS Shifts, Completed Sales, and Refunds
      final totalShifts = max(1, profile.shiftCount);
      var actualSales = 0;
      var actualRefunds = 0;
      String openShiftId = 'shift-open-001';
      final completedSaleRecords = <({String saleId, String shiftId, String itemId, String nodeId, int totalMinor})>[];

      if (profile.salesCount > 0) {
        final salesPerShift = max(1, (profile.salesCount / totalShifts).ceil());
        for (var s = 0; s < totalShifts; s++) {
          final isLast = s == totalShifts - 1;
          final shiftId = isLast ? openShiftId : 'shift-${(s + 1).toString().padLeft(4, '0')}';
          var shiftCash = 50000;
          await emit(
            eventType: DomainEventType.shiftOpened,
            aggregateType: AggregateType.posShift,
            aggregateId: shiftId,
            entityVersion: 1,
            actorId: cashierId,
            originDeviceId: 'pos-term-${(s % 4) + 1}',
            payload: <String, Object?>{
              'deviceId': 'pos-term-${(s % 4) + 1}',
              'warehouseNodeId': primaryWarehouseNodeId,
              'currency': 'UAH',
              'openingCashMinor': shiftCash,
              'openedBy': cashierId,
            },
          );

          for (var k = 0; k < salesPerShift && actualSales < profile.salesCount; k++) {
            final idx = (actualSales * 13 + s * 5) % itemMeta.length;
            final m = itemMeta[idx];
            final avail = itemQty[m.itemId]! - (reservedByItem[m.itemId] ?? 0.0);
            if (avail < 2.0) continue;

            actualSales++;
            final saleId = 'sale-${actualSales.toString().padLeft(6, '0')}';
            final payId = 'pay-${actualSales.toString().padLeft(6, '0')}';
            final rcptId = 'rcpt-${actualSales.toString().padLeft(6, '0')}';
            final txId = 'tx-sale-$actualSales';
            final price = itemPrice[m.itemId]!;
            final taxMinor = (price * 0.2).round();
            final line = SaleLineItem(
              lineId: 'line-$actualSales-1',
              itemId: m.itemId,
              itemTypeId: m.typeId,
              nodeId: itemNode[m.itemId]!,
              quantity: 1.0,
              unitPriceMinor: price,
              taxMinor: taxMinor,
              lineTotalMinor: price + taxMinor,
            );
            final totalMinor = line.lineTotalMinor;
            final isCash = actualSales.isEven;

            await emit(
              eventType: DomainEventType.saleCreated,
              aggregateType: AggregateType.posSale,
              aggregateId: saleId,
              entityVersion: 1,
              actorId: cashierId,
              originDeviceId: 'pos-term-${(s % 4) + 1}',
              payload: <String, Object?>{
                'shiftId': shiftId,
                'currency': 'UAH',
                'cashierId': cashierId,
                'customerRef': 'cust-${(actualSales % 500) + 1}',
              },
            );
            await emit(
              eventType: DomainEventType.saleItemAdded,
              aggregateType: AggregateType.posSale,
              aggregateId: saleId,
              entityVersion: 2,
              actorId: cashierId,
              originDeviceId: 'pos-term-${(s % 4) + 1}',
              payload: <String, Object?>{'line': line.toJson()},
            );
            await emit(
              eventType: DomainEventType.paymentAuthorized,
              aggregateType: AggregateType.posPayment,
              aggregateId: payId,
              entityVersion: 1,
              actorId: cashierId,
              originDeviceId: 'pos-term-${(s % 4) + 1}',
              payload: <String, Object?>{
                'saleId': saleId,
                'method': isCash ? PaymentMethod.cash.wireName : PaymentMethod.cardTerminal.wireName,
                'amountMinor': totalMinor,
                'currency': 'UAH',
                'providerRef': 'auth-$actualSales',
              },
            );
            await emit(
              eventType: DomainEventType.paymentCaptured,
              aggregateType: AggregateType.posPayment,
              aggregateId: payId,
              entityVersion: 2,
              actorId: cashierId,
              originDeviceId: 'pos-term-${(s % 4) + 1}',
              payload: <String, Object?>{'providerRef': 'cap-$actualSales'},
            );

            // Atomic sale completion events
            plSeq++;
            final remPlId = 'pl-rem-$plSeq';
            final newQty = itemQty[m.itemId]! - 1.0;
            final nextVer = itemVer[m.itemId]! + 1;
            final closedPlId = itemPl[m.itemId]!;
            itemQty[m.itemId] = newQty;
            itemVer[m.itemId] = nextVer;
            itemPl[m.itemId] = remPlId;

            final consumeEnv = await emit(
              eventType: DomainEventType.itemConsumed,
              aggregateType: AggregateType.item,
              aggregateId: m.itemId,
              entityVersion: nextVer,
              actorId: cashierId,
              originDeviceId: 'pos-term-${(s % 4) + 1}',
              causalTransactionId: txId,
              payload: <String, Object?>{
                'closedPlacementId': closedPlId,
                'fromNodeId': itemNode[m.itemId]!,
                'quantity': 1.0,
                'remainingPlacementId': remPlId,
                'remainingQuantity': newQty,
                'itemQuantityAfter': newQty,
                'itemStatusAfter': ItemStatus.active.name,
                'reason': 'POS sale $saleId',
                'metadata': <String, Object?>{'saleId': saleId},
              },
            );
            await emit(
              eventType: DomainEventType.fiscalReceiptIssued,
              aggregateType: AggregateType.posReceipt,
              aggregateId: rcptId,
              entityVersion: 1,
              actorId: cashierId,
              originDeviceId: 'pos-term-${(s % 4) + 1}',
              causalTransactionId: txId,
              payload: <String, Object?>{
                'saleId': saleId,
                'fiscalNumber': 'FN-${actualSales.toString().padLeft(8, '0')}',
                'totalMinor': totalMinor,
                'currency': 'UAH',
                'fiscalSignature': 'fsig-$actualSales',
                'qrPayload': 'https://fiscal.local/r/$actualSales',
                'printed': false,
              },
            );
            await emit(
              eventType: DomainEventType.saleCompleted,
              aggregateType: AggregateType.posSale,
              aggregateId: saleId,
              entityVersion: 3,
              actorId: cashierId,
              originDeviceId: 'pos-term-${(s % 4) + 1}',
              causalTransactionId: txId,
              payload: <String, Object?>{
                'paymentIds': <String>[payId],
                'stockConsumptionEventIds': <String>[consumeEnv.eventId],
                'fiscalReceiptId': rcptId,
              },
            );

            if (isCash) shiftCash += totalMinor;
            if (completedSaleRecords.length < profile.refundCount) {
              completedSaleRecords.add((
                saleId: saleId,
                shiftId: shiftId,
                itemId: m.itemId,
                nodeId: itemNode[m.itemId]!,
                totalMinor: totalMinor,
              ));
            }
          }

          if (!isLast) {
            await emit(
              eventType: DomainEventType.shiftClosed,
              aggregateType: AggregateType.posShift,
              aggregateId: shiftId,
              entityVersion: 2,
              actorId: cashierId,
              originDeviceId: 'pos-term-${(s % 4) + 1}',
              payload: <String, Object?>{
                'closingCashMinor': shiftCash,
                'closedBy': cashierId,
              },
            );
          }
        }
      } else {
        // Open one ready POS shift for live POS benchmark even at L1
        await emit(
          eventType: DomainEventType.shiftOpened,
          aggregateType: AggregateType.posShift,
          aggregateId: openShiftId,
          entityVersion: 1,
          actorId: cashierId,
          originDeviceId: 'pos-term-1',
          payload: <String, Object?>{
            'deviceId': 'pos-term-1',
            'warehouseNodeId': primaryWarehouseNodeId,
            'currency': 'UAH',
            'openingCashMinor': 50000,
            'openedBy': cashierId,
          },
        );
      }

      // 7. Refunds (on open shift or recorded sales)
      for (final rec in completedSaleRecords) {
        if (actualRefunds >= profile.refundCount) break;
        actualRefunds++;
        final refundId = 'ref-${actualRefunds.toString().padLeft(6, '0')}';
        plSeq++;
        final restockPlId = 'pl-rst-$plSeq';
        final closedPlId = itemPl[rec.itemId]!;
        final nextQty = itemQty[rec.itemId]! + 1.0;
        final nextVer = itemVer[rec.itemId]! + 1;
        itemQty[rec.itemId] = nextQty;
        itemVer[rec.itemId] = nextVer;
        itemPl[rec.itemId] = restockPlId;

        final rcvEnv = await emit(
          eventType: DomainEventType.itemReceived,
          aggregateType: AggregateType.item,
          aggregateId: rec.itemId,
          entityVersion: nextVer,
          actorId: cashierId,
          causalTransactionId: 'tx-ref-$actualRefunds',
          payload: <String, Object?>{
            'closedPlacementId': closedPlId,
            'newPlacementId': restockPlId,
            'toNodeId': rec.nodeId,
            'quantity': 1.0,
            'newPlacementQuantity': nextQty,
            'newItemQuantity': nextQty,
            'reason': 'POS refund restock ${rec.saleId}',
          },
        );
        await emit(
          eventType: DomainEventType.refundProcessed,
          aggregateType: AggregateType.posRefund,
          aggregateId: refundId,
          entityVersion: 1,
          actorId: cashierId,
          causalTransactionId: 'tx-ref-$actualRefunds',
          payload: <String, Object?>{
            'saleId': rec.saleId,
            'shiftId': openShiftId,
            'amountMinor': rec.totalMinor,
            'currency': 'UAH',
            'reason': 'Customer return',
            'restocked': true,
            'restockNodeId': rec.nodeId,
            'restockedEventIds': <String>[rcvEnv.eventId],
            'processedBy': cashierId,
          },
        );
      }

      // 8. Top up remaining targetEvents with realistic stock receipts (itemReceived)
      var topUpIdx = 0;
      while (revision < profile.targetEvents && itemMeta.isNotEmpty) {
        final m = itemMeta[topUpIdx % itemMeta.length];
        topUpIdx++;
        plSeq++;
        final newPlId = 'pl-rcv-$plSeq';
        final closedPlId = itemPl[m.itemId]!;
        final addQty = 2.0;
        final nextQty = itemQty[m.itemId]! + addQty;
        final nextVer = itemVer[m.itemId]! + 1;
        itemQty[m.itemId] = nextQty;
        itemVer[m.itemId] = nextVer;
        itemPl[m.itemId] = newPlId;

        await emit(
          eventType: DomainEventType.itemReceived,
          aggregateType: AggregateType.item,
          aggregateId: m.itemId,
          entityVersion: nextVer,
          actorId: adminId,
          payload: <String, Object?>{
            'closedPlacementId': closedPlId,
            'newPlacementId': newPlId,
            'toNodeId': itemNode[m.itemId]!,
            'quantity': addQty,
            'newPlacementQuantity': nextQty,
            'newItemQuantity': nextQty,
            'reason': 'Supplier replenishment #$topUpIdx',
          },
        );
      }

      await flushEvents();

      // 9. Write signed chain_head metadata, materialized read tables, and optional signed checkpoint
      final headBody = <String, Object?>{
        'revision': revision,
        'headHash': prevHash,
        'eventCount': revision,
      };
      final headSig = await signer.sign(CanonicalJson.sha256Hex(headBody));
      final headMeta = <String, Object?>{...headBody, 'signature': headSig.toJson()};

      await db.transaction((txn) async {
        final batch = txn.batch();
        batch.insert(
          'store_meta',
          <String, Object?>{'key': 'chain_head', 'value': CanonicalJson.encode(headMeta)},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        for (final r in state.roles.values) {
          batch.insert('read_roles', <String, Object?>{
            'id': r.id,
            'name': r.name,
            'permissions_json': CanonicalJson.encode(r.permissions),
            'version': r.version,
            'raw_json': CanonicalJson.encode(r.toJson()),
          });
        }
        for (final u in state.users.values) {
          batch.insert('read_users', <String, Object?>{
            'id': u.id,
            'display_name': u.displayName,
            'status': u.status.name,
            'role_ids_json': CanonicalJson.encode(u.roleIds),
            'version': u.version,
            'raw_json': CanonicalJson.encode(u.toJson()),
          });
        }
        for (final n in state.nodes.values) {
          batch.insert('read_nodes', <String, Object?>{
            'id': n.id,
            'name': n.name,
            'kind': n.kind.name,
            'parent_id': n.parentId,
            'version': n.version,
            'raw_json': CanonicalJson.encode(n.toJson()),
          });
        }
        for (final it in state.itemTypes.values) {
          batch.insert('read_item_types', <String, Object?>{
            'id': it.id,
            'sku': it.sku,
            'name': it.name,
            'tracking_mode': it.trackingMode.name,
            'unit': it.unit,
            'version': it.version,
            'raw_json': CanonicalJson.encode(it.toJson()),
          });
        }
        for (final item in state.items.values) {
          batch.insert('read_items', <String, Object?>{
            'id': item.id,
            'type_id': item.typeId,
            'quantity': item.quantity,
            'status': item.status.name,
            'label': item.label,
            'version': item.version,
            'raw_json': CanonicalJson.encode(item.toJson()),
          });
        }
        for (final pl in state.placements.values) {
          batch.insert('read_placements', <String, Object?>{
            'id': pl.id,
            'item_id': pl.itemId,
            'node_id': pl.nodeId,
            'quantity': pl.quantity,
            'is_active': pl.isActive ? 1 : 0,
            'version': pl.version,
            'raw_json': CanonicalJson.encode(pl.toJson()),
          });
        }
        for (final res in state.reservations.values) {
          batch.insert('read_reservations', <String, Object?>{
            'id': res.id,
            'item_id': res.itemId,
            'node_id': res.nodeId,
            'quantity': res.quantity,
            'status': res.status.name,
            'version': res.version,
            'raw_json': CanonicalJson.encode(res.toJson()),
          });
        }
        for (final c in state.codes.values) {
          batch.insert('read_codes', <String, Object?>{
            'id': c.id,
            'value': c.value,
            'kind': c.kind.name,
            'target_kind': c.target.kind.name,
            'target_id': c.target.id,
            'status': c.status.name,
            'version': c.version,
            'raw_json': CanonicalJson.encode(c.toJson()),
          });
        }
        for (final t in state.tasks.values) {
          batch.insert('read_tasks', <String, Object?>{
            'id': t.id,
            'kind': t.kind.wireName,
            'severity': t.severity.name,
            'status': t.status.name,
            'title': t.title,
            'related_item_id': t.relatedItemId,
            'related_node_id': t.relatedNodeId,
            'version': t.version,
            'raw_json': CanonicalJson.encode(t.toJson()),
          });
        }
        for (final sh in state.posShifts.values) {
          batch.insert('read_pos_shifts', <String, Object?>{
            'id': sh.id,
            'opened_by': sh.openedBy,
            'status': sh.status.name,
            'version': sh.version,
            'raw_json': CanonicalJson.encode(sh.toJson()),
          });
        }
        for (final sa in state.posSales.values) {
          batch.insert('read_pos_sales', <String, Object?>{
            'id': sa.id,
            'shift_id': sa.shiftId,
            'status': sa.status.name,
            'total_minor': sa.totalMinor,
            'version': sa.version,
            'raw_json': CanonicalJson.encode(sa.toJson()),
          });
        }
        if (ftsAvailable) {
          final barcodesByItem = <String, List<String>>{};
          final barcodesByType = <String, List<String>>{};
          for (final c in state.codes.values) {
            if (c.status != ObjectCodeStatus.active) continue;
            if (c.target.kind == ObjectCodeTargetKind.item) {
              (barcodesByItem[c.target.id] ??= <String>[]).add(c.value);
            } else if (c.target.kind == ObjectCodeTargetKind.itemType) {
              (barcodesByType[c.target.id] ??= <String>[]).add(c.value);
            }
          }
          for (final item in state.items.values) {
            final it = state.itemTypes[item.typeId];
            final codes = <String>[
              ...?barcodesByItem[item.id],
              ...?barcodesByType[item.typeId],
            ];
            batch.insert('read_catalog_fts', <String, Object?>{
              'item_id': item.id,
              'type_id': item.typeId,
              'sku': it?.sku ?? '',
              'type_name': it?.name ?? '',
              'label': item.label ?? '',
              'barcodes': codes.join(' '),
            });
          }
        }
        await batch.commit(noResult: true);
      });

      if (createCheckpoint) {
        final snapshot = await state.exportSignedSnapshot(
          signer: signer,
          createdAt: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true).toIso8601String(),
        );
        await db.insert('checkpoints', <String, Object?>{
          'revision': snapshot.revision,
          'head_hash': snapshot.headHash,
          'state_hash': snapshot.stateHash,
          'created_at': snapshot.createdAt,
          'state_json': CanonicalJson.encode(snapshot.stateJson),
          'signature_json': CanonicalJson.encode(snapshot.signature.toJson()),
        });
      }

      // Checkpoint WAL back into main .db file so file size measurement is exact and self-contained.
      await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      await db.close();

      sw.stop();
      final dbBytes = await outFile.length();
      final elapsedMs = max(1, sw.elapsedMilliseconds);

      if (exportCatalogDir != null) {
        final dir = Directory(exportCatalogDir);
        await dir.create(recursive: true);
        final catFile = File('${dir.path}${Platform.pathSeparator}${profile.level.name}_catalog.json');
        await catFile.writeAsString(const JsonEncoder.withIndent('  ').convert(<String, Object?>{
          'level': profile.level.code,
          'seed': seed,
          'skuCount': profile.skuCount,
          'nodeCount': profile.nodeCount,
          'eventCount': revision,
          'sampleCatalog': catalogExport,
          'sampleNodes': state.nodes.values.take(100).map((n) => <String, Object?>{'id': n.id, 'name': n.name, 'kind': n.kind.name}).toList(growable: false),
        }));
      }

      // Pick 60 sellable items with plenty of free stock for POS benchmark
      final sellable = <({String itemId, String nodeId, int unitPriceMinor})>[];
      for (final m in itemMeta) {
        if (sellable.length >= 60) break;
        final avail = itemQty[m.itemId]! - (reservedByItem[m.itemId] ?? 0.0);
        if (avail >= 5.0) {
          sellable.add((itemId: m.itemId, nodeId: itemNode[m.itemId]!, unitPriceMinor: itemPrice[m.itemId]!));
        }
      }

      return GeneratedDbSummary(
        level: profile.level,
        dbPath: dbPath,
        seed: seed,
        skuCount: profile.skuCount,
        nodeCount: profile.nodeCount,
        itemCount: state.items.length,
        eventCount: revision,
        salesCount: actualSales,
        refundCount: actualRefunds,
        reservationCount: state.reservations.length,
        discrepancyCount: state.tasks.length,
        dbBytes: dbBytes,
        elapsedMs: elapsedMs,
        eventsPerSec: revision / (elapsedMs / 1000.0),
        headHash: prevHash,
        adminUserId: adminId,
        cashierUserId: cashierId,
        openShiftId: openShiftId,
        primaryWarehouseNodeId: primaryWarehouseNodeId,
        sampleSearchTerms: List<String>.unmodifiable(sampleSearchTerms),
        sampleBarcodes: List<String>.unmodifiable(sampleBarcodes),
        sampleSkus: List<String>.unmodifiable(sampleSkus),
        sellableItems: List<({String itemId, String nodeId, int unitPriceMinor})>.unmodifiable(sellable),
      );
    } catch (_) {
      await db.close();
      rethrow;
    }
  }
}
