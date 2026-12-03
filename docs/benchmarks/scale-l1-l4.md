# InventoryOS Scale Benchmark Report (L1–L4)

> [!NOTE]
> Deterministic pure-Dart synthetic load benchmark comparing **BEFORE** vs **AFTER** Wave E1 storage & projection optimizations across 4 real-world scale tiers (500 to 250,000 signed events; 100 to 50,000 SKUs). All generated databases use identical seed `20261203` and produce bit-identical cryptographic hash chains (`headHash`) on L1–L3.

## Dataset Profiles (Seed `20261203`)

| Tier | Profile | SKUs | Nodes | Events | POS Sales | Refunds | Reservations | Discrepancies | DB Size (BEFORE) | DB Size (AFTER, incl. FTS5) | Deterministic `headHash` (prefix) |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| **L1** | Home / Apartment | 100 | 15 | 500 | 0 | 0 | 5 | 2 | 1.46 MB | 1.63 MB | `25d82881f8cc...` |
| **L2** | Small Warehouse / Cafe | 1,500 | 100 | 15,000 | 400 | 15 | 40 | 15 | 38.34 MB | 41.43 MB | `68cfe614fac9...` |
| **L3** | Retail Store | 10,000 | 500 | 100,000 | 3,000 | 150 | 250 | 80 | 254.98 MB | 274.85 MB | `d5a9b7a14f32...` |
| **L4** | Enterprise Warehouse | 50,000 | 2,000 | 250,000 | 5,000 | 250 | 600 | 200 | N/A* | 703.35 MB | `e8f10df66488...` |

\* *L4 was not runnable end-to-end before Wave E1 due to `O(N)` full-table rewrite on every `appendBatch` write.*

## BEFORE vs AFTER Performance Comparison

### 1. Live POS `completeSale` Write Latency (50 transactions, `issueFiscalReceipt: true`)

| Tier | BEFORE Completed | BEFORE p50 | BEFORE p95 | AFTER Completed | AFTER p50 | AFTER p95 | p50 Speedup | p95 Speedup |
| :--- | :---: | ---: | ---: | :---: | ---: | ---: | ---: | ---: |
| **L1** | 50 / 50 | 49.96 ms | 68.03 ms | **50 / 50** | **1.65 ms** | **4.28 ms** | **30.3x** | **15.9x** |
| **L2** | 6 / 50 (budget cap) | 1,397.88 ms | 1,594.97 ms | **50 / 50** | **1.55 ms** | **3.08 ms** | **901.9x** | **517.8x** |
| **L3** | 1 / 3 (budget cap) | 6,441.65 ms | 6,441.65 ms | **50 / 50** | **1.61 ms** | **3.40 ms** | **4,001.0x** | **1,894.6x** |
| **L4** | N/A | N/A | N/A | **50 / 50** | **1.98 ms** | **3.03 ms** | — | — |

> [!TIP]
> Live POS `completeSale` latency is now **constant `O(1)` (`1.5–2.0 ms` p50, `3.0–4.3 ms` p95)** all the way from 500 events (L1) to 250,000 events / 50,000 SKUs (L4).

### 2. Catalog Search Latency (100 mixed queries: multilingual UK/EN/RU names, SKUs, EAN-13 barcodes)

| Tier | BEFORE Hits | BEFORE p50 | BEFORE p95 | AFTER Hits | AFTER p50 | AFTER p95 | p50 Speedup | p95 Speedup |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **L1** | 69 | 0.38 ms | 0.69 ms | **198** | **0.22 ms** | **0.37 ms** | **1.73x** | **1.86x** |
| **L2** | 0* | 1.78 ms | 2.80 ms | **3,500** | **0.41 ms** | **0.72 ms** | **4.34x** | **3.89x** |
| **L3** | 6,000 | 8.09 ms | 10.17 ms | **18,333** | **1.09 ms** | **2.07 ms** | **7.42x** | **4.91x** |
| **L4** | N/A | N/A | N/A | **105,829** | **6.72 ms** | **16.15 ms** | — | — |

\* *BEFORE `queryItems` only scanned `read_items` without joining SKU/type names or barcodes, returning 0 hits on SKU/barcode/type-name queries at L2. AFTER uses SQLite FTS5 (`read_catalog_fts` with `unicode61` tokenizer) covering item IDs, SKUs, multilingual names, labels, and active barcodes, with automatic parameterized `LIKE` infix fallback when FTS5 returns 0 hits or is unavailable.*

### 3. Cold-Open Tamper Verification & Checkpoint Replay

| Tier | Cold-Open Verify (BEFORE) | Cold-Open Verify (AFTER) | Verify Speedup | Cold Replay (BEFORE) | Cold Replay (AFTER) | Replay Speedup |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| **L1** | 100 ms (VALID) | **89 ms (VALID)** | **1.12x** | 34 ms | **31 ms** | **1.10x** |
| **L2** | 2,050 ms (VALID) | **1,315 ms (VALID)** | **1.56x** | 1,024 ms | **498 ms** | **2.06x** |
| **L3** | 17,301 ms (VALID) | **10,220 ms (VALID)** | **1.69x** | 3,673 ms | **3,950 ms** | **0.93x** |
| **L4** | N/A | **28,465 ms (VALID)** | — | N/A | **13,385 ms** | — |

## Wave E1 Optimizations Applied

1. **Incremental `appendBatch` & Materialized Sync (`packages/inventory_storage`)**: Replaced full-log replay + full `DELETE`/`INSERT` of all 12 materialized tables on every write with incremental in-memory `_cachedState` application and targeted dirty-row upserts (`_syncMaterializedDelta`), turning `appendBatch` from `O(N)` into `O(batch_size)`.
2. **SQLite WAL & Performance PRAGMAs (`packages/inventory_storage`)**: Enabled `journal_mode=WAL`, `synchronous=NORMAL`, `temp_store=MEMORY`, `cache_size=-64000`, and `mmap_size=268435456` on file-backed DBs.
3. **FTS5 Multilingual Catalog Index (`read_catalog_fts`)**: Added optional `fts5(..., tokenize='unicode61')` virtual table over `item_id`, `type_id`, `sku`, `type_name`, `label`, and active `barcodes` with incremental delta updates on write and automatic parameterized `LIKE` infix fallback when FTS5 returns 0 hits or is absent.
4. **Hardened Checkpoint Hydration (`_hydrateStateFast` & `rebuildFromStore`)**: Persists all domains (`entityTagIds`, `smartisProposals`, `smartisSignals`, `movementEvents`, `codeScanAudits`) in canonical snapshot JSON and strictly verifies the event-log anchor (`snapshot.revision <= latestRevision` and `anchorEvent.eventHash == snapshot.headHash`) even when the tail is empty.
5. **Independent Verification & Full 12-Table Tamper Detection (`packages/inventory_core`, `packages/inventory_storage`)**: `IntegrityValidator.validate` always replays independently from the immutable event log to detect forged signed checkpoints (`SNAPSHOT_LOG_DIVERGENCE`), and `_verifyMaterializedTables` verifies all 12 materialized tables plus `read_catalog_fts` row-count parity.

## Verification & CI Guardrails

All 4 workspace packages pass `dart analyze` (0 issues) and `dart test` (100% PASS):

| Package | `dart analyze` | `dart test` | Notes |
| :--- | :---: | :---: | :--- |
| `packages/inventory_core` | 0 issues | 31 / 31 PASS | Core invariants, POS, SMARTIS, HLC/crypto |
| `packages/inventory_storage` | 0 issues | 10 / 10 PASS | Includes `scale_benchmark_test.dart` + P0/P1/P2 adversarial regressions (`<6s` CI) |
| `packages/inventory_sync` | 0 issues | 18 / 18 PASS | Wi-Fi LAN, BLE mesh, conflict resolution |
| `packages/inventory_enterprise` | 0 issues | 22 / 22 PASS | Enterprise POS, PRRO, ERP CSV, IoT bridge |

## Reproducible Commands

Run the full L1–L4 synthetic benchmark from `packages/inventory_storage` (keep generated DBs outside git):

```bash
cd packages/inventory_storage
dart run bin/load_bench.dart \
  --levels l1,l2,l3,l4 \
  --out-dir <external-load-dbs-dir> \
  --json-out <external-load-dbs-dir>/bench_after.json
```

Run the fast CI scale regression suite (`<10s`):

```bash
cd packages/inventory_storage
dart analyze
dart test test/scale_benchmark_test.dart
```
