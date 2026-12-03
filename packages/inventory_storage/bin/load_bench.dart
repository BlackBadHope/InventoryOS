import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_storage/inventory_storage.dart';
import 'package:path/path.dart' as p;

double _percentile(List<double> sorted, double pct) {
  if (sorted.isEmpty) return 0.0;
  final idx = ((pct / 100.0) * (sorted.length - 1)).round().clamp(0, sorted.length - 1);
  return sorted[idx];
}

Future<Map<String, Object?>> _benchmarkLevel({
  required ScaleLevel level,
  required String outDir,
  required int seed,
  required int searchQueries,
  required int posSales,
  required int posBudgetSec,
  required String? exportCatalogDir,
  required bool skipVerifyOnL4,
}) async {
  final profile = ScaleProfile.forLevel(level);
  final signer = HmacSha256Signer(
    keyId: 'bench-hmac-v1',
    secret: 'inventoryos-scale-benchmark-secret-2026',
  );
  final dbPath = p.join(outDir, 'inventory_${level.name}.db');

  stdout.writeln('\n=== [${level.code}] ${profile.level.label} (SKUs=${profile.skuCount}, Nodes=${profile.nodeCount}, TargetEvents=${profile.targetEvents}) ===');
  stdout.writeln('Generating SQLite DB -> $dbPath ...');

  final gen = await SyntheticLoadGenerator.generate(
    profile: profile,
    dbPath: dbPath,
    signer: signer,
    seed: seed,
    exportCatalogDir: exportCatalogDir,
    createCheckpoint: true,
  );
  stdout.writeln(
    '  Generated: ${gen.eventCount} events, ${gen.skuCount} SKUs, ${gen.nodeCount} nodes '
    'in ${gen.elapsedMs} ms (${gen.eventsPerSec.toStringAsFixed(0)} ev/s), size=${gen.dbSizeMb.toStringAsFixed(2)} MB',
  );

  // 1. Cold-open + full tamper verification latency
  int? coldOpenVerifyMs;
  bool verifyPassed = false;
  if (skipVerifyOnL4 && level == ScaleLevel.l4) {
    stdout.writeln('  Cold-open + verifyIntegrity: SKIPPED (flag --skip-verify-l4)');
  } else {
    final swVerify = Stopwatch()..start();
    final storageVerify = await SqliteInventoryStorage.open(
      path: dbPath,
      verifier: signer,
      verifyOnOpen: true,
    );
    swVerify.stop();
    coldOpenVerifyMs = swVerify.elapsedMilliseconds;
    verifyPassed = true;
    await storageVerify.close();
    stdout.writeln('  Cold-open + full tamper verification: $coldOpenVerifyMs ms (VALID)');
  }

  // 2. Cold checkpoint replay latency
  final swReplay = Stopwatch()..start();
  final storage = await SqliteInventoryStorage.open(
    path: dbPath,
    verifier: signer,
    verifyOnOpen: false,
  );
  final clock = FixedClock(DateTime.utc(2026, 12, 3, 10, 0, 0));
  final ids = SequentialIdGenerator();
  final engine = InventoryEngine(
    eventStore: storage.eventStore,
    signer: signer,
    clock: clock,
    ids: ids,
    securityMode: SecurityMode.secured,
    localDeviceId: 'pos-bench-1',
  );
  await engine.rebuildFromStore();
  swReplay.stop();
  final coldReplayMs = swReplay.elapsedMilliseconds;
  stdout.writeln('  Cold replay (open + rebuildFromStore): $coldReplayMs ms (rev=${engine.currentRevision})');

  // 3. Materialized search latency (p50 & p95 over >=100 queries)
  final searchTerms = <String>[
    ...gen.sampleSearchTerms,
    ...gen.sampleSkus,
    ...gen.sampleBarcodes,
  ];
  final searchLatenciesMs = <double>[];
  var totalHits = 0;
  for (var i = 0; i < searchQueries; i++) {
    final term = searchTerms[i % searchTerms.length];
    final sw = Stopwatch()..start();
    final rows = await storage.queryItems(search: term);
    sw.stop();
    totalHits += rows.length;
    searchLatenciesMs.add(sw.elapsedMicroseconds / 1000.0);
  }
  searchLatenciesMs.sort();
  final searchP50 = _percentile(searchLatenciesMs, 50);
  final searchP95 = _percentile(searchLatenciesMs, 95);
  stdout.writeln(
    '  Search ($searchQueries queries, totalHits=$totalHits): '
    'p50=${searchP50.toStringAsFixed(2)} ms, p95=${searchP95.toStringAsFixed(2)} ms',
  );

  // 4. Live POS completeSale transaction latency (p50 & p95 over >=50 sales, bounded by budget)
  final cashierCtx = RequestContext(actorId: gen.cashierUserId, deviceId: 'pos-bench-1');
  final posLatenciesMs = <double>[];
  final budgetSw = Stopwatch()..start();
  final sellable = gen.sellableItems;
  for (var i = 0; i < posSales && i < sellable.length; i++) {
    if (i > 0 && budgetSw.elapsed.inSeconds >= posBudgetSec) {
      stdout.writeln('  POS benchmark hit ${posBudgetSec}s time budget after $i/$posSales sales.');
      break;
    }
    final target = sellable[i];
    final sale = await engine.createSale(
      ctx: cashierCtx,
      shiftId: gen.openShiftId,
      customerRef: 'bench-cust-$i',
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
    final swSale = Stopwatch()..start();
    final result = await engine.completeSale(
      ctx: cashierCtx,
      saleId: sale.id,
      issueFiscalReceipt: true,
      printReceipt: false,
    );
    swSale.stop();
    if (result.sale.status != SaleStatus.completed) {
      throw StateError('POS sale ${sale.id} did not complete!');
    }
    posLatenciesMs.add(swSale.elapsedMicroseconds / 1000.0);
  }
  posLatenciesMs.sort();
  final posP50 = _percentile(posLatenciesMs, 50);
  final posP95 = _percentile(posLatenciesMs, 95);
  stdout.writeln(
    '  Live POS completeSale (${posLatenciesMs.length}/$posSales sales): '
    'p50=${posP50.toStringAsFixed(2)} ms, p95=${posP95.toStringAsFixed(2)} ms',
  );

  await storage.close();

  return <String, Object?>{
    'level': level.code,
    'label': level.label,
    'generation': gen.toJson(),
    'coldOpenVerifyMs': coldOpenVerifyMs,
    'verifyPassed': verifyPassed,
    'coldReplayMs': coldReplayMs,
    'searchQueries': searchQueries,
    'searchTotalHits': totalHits,
    'searchP50Ms': double.parse(searchP50.toStringAsFixed(2)),
    'searchP95Ms': double.parse(searchP95.toStringAsFixed(2)),
    'posSalesCompleted': posLatenciesMs.length,
    'posSalesTarget': posSales,
    'posP50Ms': double.parse(posP50.toStringAsFixed(2)),
    'posP95Ms': double.parse(posP95.toStringAsFixed(2)),
  };
}

Future<void> main(List<String> args) async {
  var levelsArg = 'l1,l2,l3,l4';
  var outDir = '${Directory.systemTemp.path}${Platform.pathSeparator}inventoryos_load_dbs';
  String? exportCatalogDir;
  String? jsonOutPath;
  var seed = 20261203;
  var searchQueries = 100;
  var posSales = 50;
  var posBudgetSec = 45;
  var skipVerifyOnL4 = false;

  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--levels':
        levelsArg = args[++i];
      case '--out-dir':
        outDir = args[++i];
      case '--export-catalog-json':
        exportCatalogDir = args[++i];
      case '--json-out':
        jsonOutPath = args[++i];
      case '--seed':
        seed = int.parse(args[++i]);
      case '--search-queries':
        searchQueries = max(1, int.parse(args[++i]));
      case '--pos-sales':
        posSales = max(1, int.parse(args[++i]));
      case '--pos-budget-sec':
        posBudgetSec = max(5, int.parse(args[++i]));
      case '--skip-verify-l4':
        skipVerifyOnL4 = true;
      case '--help':
      case '-h':
        stdout.writeln(
          'Usage: dart run bin/load_bench.dart '
          '[--levels l1,l2,l3,l4] [--out-dir <dir>] [--export-catalog-json <dir>] '
          '[--seed <int>] [--search-queries 100] [--pos-sales 50] [--pos-budget-sec 45] [--json-out <file>]',
        );
        return;
    }
  }

  final levels = levelsArg.split(',').where((s) => s.trim().isNotEmpty).map(ScaleLevel.parse).toList();
  final results = <Map<String, Object?>>[];
  for (final level in levels) {
    final res = await _benchmarkLevel(
      level: level,
      outDir: outDir,
      seed: seed,
      searchQueries: searchQueries,
      posSales: posSales,
      posBudgetSec: posBudgetSec,
      exportCatalogDir: exportCatalogDir,
      skipVerifyOnL4: skipVerifyOnL4,
    );
    results.add(res);
  }

  final payload = <String, Object?>{
    'timestampUtc': DateTime.now().toUtc().toIso8601String(),
    'seed': seed,
    'results': results,
  };
  if (jsonOutPath != null) {
    final f = File(jsonOutPath);
    await f.parent.create(recursive: true);
    await f.writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
    stdout.writeln('\nSaved benchmark JSON -> $jsonOutPath');
  }
}
