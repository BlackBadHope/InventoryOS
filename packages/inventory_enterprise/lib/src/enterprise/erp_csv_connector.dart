import 'dart:convert';

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

/// Strict RFC 4180 CSV encoder/decoder with spreadsheet formula-injection neutralization.
abstract final class Rfc4180Csv {
  /// Neutralizes spreadsheet formula injection triggers (`=`, `+`, `-`, `@`, `\t`, `\r`)
  /// even when preceded by whitespace.
  static String sanitizeFormulaCell(String value) {
    if (value.isEmpty) return value;
    final trimmedLeft = value.trimLeft();
    if (trimmedLeft.isEmpty) return value;
    final first = trimmedLeft.codeUnitAt(0);
    // '=', '+', '-', '@', '\t' (0x09), '\r' (0x0D)
    if (first == 0x3D ||
        first == 0x2B ||
        first == 0x2D ||
        first == 0x40 ||
        first == 0x09 ||
        first == 0x0D ||
        value.codeUnitAt(0) == 0x09 ||
        value.codeUnitAt(0) == 0x0D) {
      return "'$value";
    }
    return value;
  }

  /// Strips a leading formula-neutralization apostrophe when round-tripping exported strings.
  static String stripFormulaGuard(String value) {
    if (value.length >= 2 && value.startsWith("'")) {
      final rest = value.substring(1).trimLeft();
      if (rest.isNotEmpty) {
        final first = rest.codeUnitAt(0);
        if (first == 0x3D || first == 0x2B || first == 0x2D || first == 0x40) {
          return value.substring(1);
        }
      }
    }
    return value;
  }

  static String encodeField(String value, {bool sanitizeFormulas = true}) {
    final safe = sanitizeFormulas ? sanitizeFormulaCell(value) : value;
    final needsQuotes =
        safe.contains(',') || safe.contains('"') || safe.contains('\n') || safe.contains('\r');
    if (!needsQuotes) return safe;
    return '"${safe.replaceAll('"', '""')}"';
  }

  static String encodeRow(List<String> fields, {bool sanitizeFormulas = true}) =>
      fields.map((f) => encodeField(f, sanitizeFormulas: sanitizeFormulas)).join(',');

  /// RFC 4180 compliant parser supporting quoted fields, embedded commas, escaped quotes `""`,
  /// and embedded newlines.
  static List<List<String>> parse(String input) {
    if (input.isEmpty) return const <List<String>>[];
    final rows = <List<String>>[];
    var row = <String>[];
    final field = StringBuffer();
    var inQuotes = false;
    var i = 0;

    while (i < input.length) {
      final ch = input[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < input.length && input[i + 1] == '"') {
            field.write('"');
            i += 2;
            continue;
          } else {
            inQuotes = false;
            i++;
            continue;
          }
        }
        field.write(ch);
        i++;
      } else {
        if (ch == '"' && field.isEmpty) {
          inQuotes = true;
          i++;
        } else if (ch == ',') {
          row.add(field.toString());
          field.clear();
          i++;
        } else if (ch == '\r') {
          if (i + 1 < input.length && input[i + 1] == '\n') {
            i += 2;
          } else {
            i++;
          }
          row.add(field.toString());
          field.clear();
          rows.add(row);
          row = <String>[];
        } else if (ch == '\n') {
          i++;
          row.add(field.toString());
          field.clear();
          rows.add(row);
          row = <String>[];
        } else {
          field.write(ch);
          i++;
        }
      }
    }

    assertDomain(!inQuotes, 'CSV_UNCLOSED_QUOTE', 'Malformed CSV: unterminated quoted field');
    if (field.isNotEmpty || row.isNotEmpty) {
      row.add(field.toString());
      rows.add(row);
    }
    return rows;
  }
}

@immutable
final class ErpCatalogStockRow {
  final String sku;
  final String name;
  final TrackingMode trackingMode;
  final String unit;
  final int? defaultPriceMinor;
  final String? currency;
  final String nodeName;
  final NodeKind nodeKind;
  final double quantity;
  final String? itemLabel;

  const ErpCatalogStockRow({
    required this.sku,
    required this.name,
    required this.trackingMode,
    required this.unit,
    this.defaultPriceMinor,
    this.currency,
    required this.nodeName,
    this.nodeKind = NodeKind.warehouse,
    required this.quantity,
    this.itemLabel,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'sku': sku,
        'name': name,
        'trackingMode': trackingMode.name,
        'unit': unit,
        'defaultPriceMinor': defaultPriceMinor,
        'currency': currency,
        'nodeName': nodeName,
        'nodeKind': nodeKind.name,
        'quantity': quantity,
        'itemLabel': itemLabel,
      };
}

@immutable
final class ErpImportPreview {
  final List<ErpCatalogStockRow> rows;
  final List<String> errors;
  final List<String> warnings;
  final int newNodesCount;
  final int newItemTypesCount;
  final int stockAdditionsCount;

  ErpImportPreview({
    required List<ErpCatalogStockRow> rows,
    required List<String> errors,
    required List<String> warnings,
    required this.newNodesCount,
    required this.newItemTypesCount,
    required this.stockAdditionsCount,
  })  : rows = List<ErpCatalogStockRow>.unmodifiable(rows),
        errors = List<String>.unmodifiable(errors),
        warnings = List<String>.unmodifiable(warnings);

  bool get isValid => errors.isEmpty;
}

@immutable
final class ErpImportApplyResult {
  final ErpImportPreview preview;
  final int nodesCreated;
  final int itemTypesCreated;
  final int itemsCreated;
  final int itemsReceived;
  final int totalRowsApplied;

  const ErpImportApplyResult({
    required this.preview,
    required this.nodesCreated,
    required this.itemTypesCreated,
    required this.itemsCreated,
    required this.itemsReceived,
    required this.totalRowsApplied,
  });
}

/// Deterministic ERP CSV/JSON catalog & stock connector with RFC 4180 parsing,
/// formula-injection sanitization, dry-run preview, and strict RBAC-gated [InventoryEngine] apply.
abstract final class ErpCsvConnector {
  static const List<String> headers = <String>[
    'sku',
    'name',
    'tracking_mode',
    'unit',
    'default_price_minor',
    'currency',
    'node_name',
    'node_kind',
    'quantity',
    'item_label',
  ];

  /// Exports current catalog and active stock placements as formula-safe RFC 4180 CSV.
  static String exportCatalogAndStockCsv({
    required InventoryEngine engine,
    required RequestContext ctx,
  }) {
    final rows = _extractCurrentRows(engine: engine, ctx: ctx);
    final lines = <String>[Rfc4180Csv.encodeRow(headers, sanitizeFormulas: false)];
    for (final r in rows) {
      lines.add(Rfc4180Csv.encodeRow(<String>[
        r.sku,
        r.name,
        r.trackingMode.name,
        r.unit,
        r.defaultPriceMinor?.toString() ?? '',
        r.currency ?? '',
        r.nodeName,
        r.nodeKind.name,
        r.quantity.toString(),
        r.itemLabel ?? '',
      ]));
    }
    return lines.join('\n');
  }

  /// Exports current catalog and active stock placements as deterministic canonical JSON.
  static String exportCatalogAndStockJson({
    required InventoryEngine engine,
    required RequestContext ctx,
  }) {
    final rows = _extractCurrentRows(engine: engine, ctx: ctx);
    return CanonicalJson.encode(<String, Object?>{
      'schemaVersion': 'inventoryos-erp-v1',
      'rowCount': rows.length,
      'rows': rows.map((r) => r.toJson()).toList(growable: false),
    });
  }

  /// Zero-write dry-run preview of an ERP CSV payload. Enforces `inventory:read`.
  static ErpImportPreview previewCsvImport({
    required InventoryEngine engine,
    required RequestContext ctx,
    required String csvContent,
  }) {
    engine.authorize(ctx, Permissions.inventoryRead);
    final rawRows = Rfc4180Csv.parse(csvContent);
    if (rawRows.isEmpty) {
      return ErpImportPreview(
        rows: const <ErpCatalogStockRow>[],
        errors: const <String>['CSV_EMPTY: Input CSV contains no rows'],
        warnings: const <String>[],
        newNodesCount: 0,
        newItemTypesCount: 0,
        stockAdditionsCount: 0,
      );
    }

    final headerMap = <String, int>{};
    for (var i = 0; i < rawRows.first.length; i++) {
      headerMap[rawRows.first[i].trim().toLowerCase()] = i;
    }
    final errors = <String>[];
    for (final requiredCol in const <String>['sku', 'name', 'node_name', 'quantity']) {
      if (!headerMap.containsKey(requiredCol)) {
        errors.add('MISSING_COLUMN: Required column "$requiredCol" not found in CSV header');
      }
    }
    if (errors.isNotEmpty) {
      return ErpImportPreview(
        rows: const <ErpCatalogStockRow>[],
        errors: errors,
        warnings: const <String>[],
        newNodesCount: 0,
        newItemTypesCount: 0,
        stockAdditionsCount: 0,
      );
    }

    String cell(List<String> row, String col) {
      final idx = headerMap[col];
      if (idx == null || idx >= row.length) return '';
      return row[idx].trim();
    }

    final parsedMaps = <Map<String, Object?>>[];
    for (var r = 1; r < rawRows.length; r++) {
      final row = rawRows[r];
      if (row.every((c) => c.trim().isEmpty)) continue;
      parsedMaps.add(<String, Object?>{
        '_rowNumber': r + 1,
        'sku': cell(row, 'sku'),
        'name': cell(row, 'name'),
        'trackingMode': cell(row, 'tracking_mode'),
        'unit': cell(row, 'unit'),
        'defaultPriceMinor': cell(row, 'default_price_minor'),
        'currency': cell(row, 'currency'),
        'nodeName': cell(row, 'node_name'),
        'nodeKind': cell(row, 'node_kind'),
        'quantity': cell(row, 'quantity'),
        'itemLabel': cell(row, 'item_label'),
      });
    }

    return _buildPreview(engine: engine, rawRecords: parsedMaps);
  }

  /// Zero-write dry-run preview of an ERP JSON payload. Enforces `inventory:read`.
  static ErpImportPreview previewJsonImport({
    required InventoryEngine engine,
    required RequestContext ctx,
    required String jsonContent,
  }) {
    engine.authorize(ctx, Permissions.inventoryRead);
    final decoded = jsonDecode(jsonContent);
    if (decoded is! Map<String, Object?> || decoded['rows'] is! List<Object?>) {
      return ErpImportPreview(
        rows: const <ErpCatalogStockRow>[],
        errors: const <String>['INVALID_ERP_JSON: Expected JSON object with "rows" array'],
        warnings: const <String>[],
        newNodesCount: 0,
        newItemTypesCount: 0,
        stockAdditionsCount: 0,
      );
    }
    final rawList = decoded['rows'] as List<Object?>;
    final maps = <Map<String, Object?>>[];
    for (var i = 0; i < rawList.length; i++) {
      final item = rawList[i];
      if (item is Map<Object?, Object?>) {
        maps.add(<String, Object?>{
          '_rowNumber': i + 1,
          ...item.map((k, v) => MapEntry(k.toString(), v)),
        });
      }
    }
    return _buildPreview(engine: engine, rawRecords: maps);
  }

  /// Applies an ERP CSV import strictly through [InventoryEngine] RBAC (`inventory:write`).
  /// Never bypasses authorization; aborts with zero writes if preview has validation errors.
  static Future<ErpImportApplyResult> applyCsvImport({
    required InventoryEngine engine,
    required RequestContext ctx,
    required String csvContent,
  }) async {
    engine.authorize(ctx, Permissions.inventoryWrite);
    final preview = previewCsvImport(engine: engine, ctx: ctx, csvContent: csvContent);
    return _applyPreview(engine: engine, ctx: ctx, preview: preview);
  }

  /// Applies an ERP JSON import strictly through [InventoryEngine] RBAC (`inventory:write`).
  static Future<ErpImportApplyResult> applyJsonImport({
    required InventoryEngine engine,
    required RequestContext ctx,
    required String jsonContent,
  }) async {
    engine.authorize(ctx, Permissions.inventoryWrite);
    final preview = previewJsonImport(engine: engine, ctx: ctx, jsonContent: jsonContent);
    return _applyPreview(engine: engine, ctx: ctx, preview: preview);
  }

  static Future<ErpImportApplyResult> _applyPreview({
    required InventoryEngine engine,
    required RequestContext ctx,
    required ErpImportPreview preview,
  }) async {
    assertDomain(
      preview.isValid,
      'ERP_IMPORT_VALIDATION_FAILED',
      'ERP import failed validation: ${preview.errors.join("; ")}',
    );

    var nodesCreated = 0;
    var itemTypesCreated = 0;
    var itemsCreated = 0;
    var itemsReceived = 0;

    for (final row in preview.rows) {
      // 1. Resolve or create StorageNode by case-insensitive name
      StorageNode? node;
      for (final n in engine.state.nodes.values) {
        if (!n.deleted && n.name.toLowerCase() == row.nodeName.toLowerCase()) {
          node = n;
          break;
        }
      }
      if (node == null) {
        node = await engine.createNode(
          ctx: ctx,
          name: row.nodeName,
          kind: row.nodeKind,
        );
        nodesCreated++;
      }

      // 2. Resolve or create ItemType by case-insensitive SKU
      ItemType? itemType;
      for (final t in engine.state.itemTypes.values) {
        if (t.sku.toLowerCase() == row.sku.toLowerCase()) {
          itemType = t;
          break;
        }
      }
      if (itemType == null) {
        itemType = await engine.createItemType(
          ctx: ctx,
          sku: row.sku,
          name: row.name,
          trackingMode: row.trackingMode,
          unit: row.unit,
          defaultPriceMinor: row.defaultPriceMinor,
          currency: row.currency,
        );
        itemTypesCreated++;
      }

      // 3. Receive into existing active item at node (same type + label) or create + place new item
      Item? existingItem;
      for (final pl in engine.state.placements.values) {
        if (!pl.isActive || pl.nodeId != node.id) continue;
        final candidate = engine.state.items[pl.itemId];
        if (candidate != null &&
            !candidate.deleted &&
            candidate.status == ItemStatus.active &&
            candidate.typeId == itemType.id &&
            (candidate.label ?? '') == (row.itemLabel ?? '')) {
          existingItem = candidate;
          break;
        }
      }

      if (existingItem != null) {
        await engine.receiveItem(
          ctx: ctx,
          itemId: existingItem.id,
          nodeId: node.id,
          quantity: row.quantity,
          reason: 'ERP import replenishment (${row.sku})',
        );
        itemsReceived++;
      } else {
        final created = await engine.createItem(
          ctx: ctx,
          typeId: itemType.id,
          quantity: row.quantity,
          label: row.itemLabel,
        );
        await engine.placeItem(
          ctx: ctx,
          itemId: created.id,
          nodeId: node.id,
        );
        itemsCreated++;
      }
    }

    return ErpImportApplyResult(
      preview: preview,
      nodesCreated: nodesCreated,
      itemTypesCreated: itemTypesCreated,
      itemsCreated: itemsCreated,
      itemsReceived: itemsReceived,
      totalRowsApplied: preview.rows.length,
    );
  }

  static ErpImportPreview _buildPreview({
    required InventoryEngine engine,
    required List<Map<String, Object?>> rawRecords,
  }) {
    final rows = <ErpCatalogStockRow>[];
    final errors = <String>[];
    final warnings = <String>[];

    final existingNodeNames = engine.state.nodes.values
        .where((n) => !n.deleted)
        .map((n) => n.name.toLowerCase())
        .toSet();
    final existingSkus = engine.state.itemTypes.values.map((t) => t.sku.toLowerCase()).toSet();
    final plannedNewNodes = <String>{};
    final plannedNewSkus = <String>{};

    for (final rec in rawRecords) {
      final rowNum = rec['_rowNumber'] ?? '?';
      final rawSku = (rec['sku']?.toString() ?? '').trim();
      final rawName = (rec['name']?.toString() ?? '').trim();
      final rawNode = (rec['nodeName']?.toString() ?? '').trim();
      final rawQty = rec['quantity'];

      if (rawSku.isEmpty) {
        errors.add('Row $rowNum: SKU is required');
        continue;
      }
      if (rawName.isEmpty) {
        errors.add('Row $rowNum: name is required');
        continue;
      }
      if (rawNode.isEmpty) {
        errors.add('Row $rowNum: node_name is required');
        continue;
      }

      final qty = rawQty is num ? rawQty.toDouble() : double.tryParse(rawQty?.toString() ?? '');
      if (qty == null || !qty.isFinite || qty <= 0) {
        errors.add('Row $rowNum: quantity must be a positive number');
        continue;
      }

      final rawTracking = (rec['trackingMode']?.toString() ?? '').trim();
      TrackingMode trackingMode;
      try {
        trackingMode = rawTracking.isEmpty ? TrackingMode.batch : TrackingMode.parse(rawTracking);
      } catch (_) {
        errors.add('Row $rowNum: invalid tracking_mode "$rawTracking"');
        continue;
      }

      final rawKind = (rec['nodeKind']?.toString() ?? '').trim();
      NodeKind nodeKind;
      try {
        nodeKind = rawKind.isEmpty ? NodeKind.warehouse : NodeKind.parse(rawKind);
      } catch (_) {
        errors.add('Row $rowNum: invalid node_kind "$rawKind"');
        continue;
      }

      final rawPrice = rec['defaultPriceMinor'];
      int? defaultPriceMinor;
      if (rawPrice != null && rawPrice.toString().trim().isNotEmpty) {
        defaultPriceMinor = rawPrice is int ? rawPrice : int.tryParse(rawPrice.toString().trim());
        if (defaultPriceMinor == null || defaultPriceMinor < 0) {
          errors.add('Row $rowNum: default_price_minor must be a non-negative integer');
          continue;
        }
      }

      final rawCurrency = (rec['currency']?.toString() ?? '').trim().toUpperCase();
      String? currency;
      if (rawCurrency.isNotEmpty) {
        if (!RegExp(r'^[A-Z]{3}$').hasMatch(rawCurrency)) {
          errors.add('Row $rowNum: invalid ISO-4217 currency "$rawCurrency"');
          continue;
        }
        currency = rawCurrency;
      }

      final rawUnit = (rec['unit']?.toString() ?? '').trim();
      final rawLabel = (rec['itemLabel']?.toString() ?? '').trim();

      // Sanitize spreadsheet formula prefixes cleanly on import if any were present.
      final safeSku = Rfc4180Csv.sanitizeFormulaCell(rawSku);
      final safeName = Rfc4180Csv.sanitizeFormulaCell(rawName);
      final safeNode = Rfc4180Csv.sanitizeFormulaCell(rawNode);
      final safeUnit = rawUnit.isEmpty ? 'each' : Rfc4180Csv.sanitizeFormulaCell(rawUnit);
      final safeLabel = rawLabel.isEmpty ? null : Rfc4180Csv.sanitizeFormulaCell(rawLabel);

      if (safeName != rawName ||
          safeSku != rawSku ||
          safeNode != rawNode ||
          (rawUnit.isNotEmpty && safeUnit != rawUnit) ||
          (safeLabel != null && safeLabel != rawLabel)) {
        warnings.add('Row $rowNum: formula-like prefix neutralized in text field');
      }

      if (!existingNodeNames.contains(safeNode.toLowerCase())) {
        plannedNewNodes.add(safeNode.toLowerCase());
      }
      if (!existingSkus.contains(safeSku.toLowerCase())) {
        plannedNewSkus.add(safeSku.toLowerCase());
      }

      rows.add(ErpCatalogStockRow(
        sku: safeSku,
        name: safeName,
        trackingMode: trackingMode,
        unit: safeUnit,
        defaultPriceMinor: defaultPriceMinor,
        currency: currency,
        nodeName: safeNode,
        nodeKind: nodeKind,
        quantity: qty,
        itemLabel: safeLabel,
      ));
    }

    return ErpImportPreview(
      rows: rows,
      errors: errors,
      warnings: warnings,
      newNodesCount: plannedNewNodes.length,
      newItemTypesCount: plannedNewSkus.length,
      stockAdditionsCount: rows.length,
    );
  }

  static List<ErpCatalogStockRow> _extractCurrentRows({
    required InventoryEngine engine,
    required RequestContext ctx,
  }) {
    final inventory = engine.listCurrentInventory(ctx);
    final rows = inventory
        .map((row) => ErpCatalogStockRow(
              sku: row.itemType.sku,
              name: row.itemType.name,
              trackingMode: row.itemType.trackingMode,
              unit: row.itemType.unit,
              defaultPriceMinor: row.itemType.defaultPriceMinor,
              currency: row.itemType.currency,
              nodeName: row.node.name,
              nodeKind: row.node.kind,
              quantity: row.placement.quantity,
              itemLabel: row.item.label,
            ))
        .toList(growable: false)
      ..sort((a, b) {
        final skuCmp = a.sku.compareTo(b.sku);
        if (skuCmp != 0) return skuCmp;
        return a.nodeName.compareTo(b.nodeName);
      });
    return rows;
  }
}
