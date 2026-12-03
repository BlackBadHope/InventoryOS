# Changelog

All notable changes to **InventoryOS** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### Planned (Phase 5)
- Automated Play Store / App Store signed release distribution pipelines.
- Multi-store fleet telemetry & remote diagnostics console.

---

## [1.1.0] - 2026-12-03

Public open-core (`Apache-2.0`) release adding L1–L4 scale benchmarks & core/SQLite optimizations, learned pure-Dart Multi-Tier SMARTIS Supervisor (`Tier 0 -> 1 -> 2 -> 3 opt-in`), and live Google Colab Pro+ L4 trained ultra-light `Qwen3-0.6B CP2` + `Qwen3-1.7B CP2` models.

### Added
- **Multi-Scale Synthetic Load Suite & Core/SQLite Optimization (`packages/inventory_core`, `packages/inventory_storage`)**:
  - Added deterministic seeded multilingual (`UK`/`EN`/`RU`) synthetic database generator (`SyntheticLoadGenerator`) and `bin/load_bench.dart` spanning **L1 Home** (100 SKUs / 500 events) through **L4 Enterprise** (50,000 SKUs / 250,000 events / 703 MB) with full hash-chained Event Sourcing & POS transactions.
  - Landed 5 verified storage/projection optimizations without weakening tamper detection: incremental `appendBatch` + SQLite `WAL`/cache PRAGMAs, 6 targeted indexes + FTS5 (`read_catalog_fts`) with parameterized `LIKE` infix fallback, O(1) secondary index maps in `InventoryState`, anchor-verified checkpoint+tail fast-path hydration across all domains, and full 12-table + FTS5 integrity verification (10 tests).
  - Measured L3 POS `completeSale` p50 speedup **`6,441.65 ms -> 1.61 ms` (`4,001x`)** and L4 POS `1.98 ms` p50 ([`docs/benchmarks/scale-l1-l4.md`](./docs/benchmarks/scale-l1-l4.md)).
- **Learned Pure-Dart Multi-Tier SMARTIS Supervisor & CP2 Colab Small Models (`apps/local_host`)**:
  - Added pure-Dart `SmartisSupervisor` cascade (`Tier 0 deterministic -> Tier 1 small local -> Tier 2 heavy local -> Tier 3 opt-in cloud OFF by default`) loading Python-trained [`supervisor_router_v1.json`](./apps/local_host/assets/supervisor_router_v1.json) (`<1e-4` verified across 8/8 parity vectors, `p95 ~1 ms`), with non-bypassable high-risk/multi-step/confidence escalation, HTTPS + no-redirect + `<=512 KiB` + no-`userInfo` guards, fail-closed `privateOnly`, and secret-free telemetry (25 tests).
  - Trained **`Qwen3-0.6B CP2`** (`378.33 MiB` `Q4_K_M`, `best_eval_loss=0.0472`) and **`Qwen3-1.7B CP2`** (`1,056.11 MiB` `Q4_K_M`, `best_eval_loss=0.0350`) live on Google Colab Pro+ L4 and published the 160-query CPU Head-to-Head Arena report ([`docs/benchmarks/smartis-cp2-colab-plan.md`](./docs/benchmarks/smartis-cp2-colab-plan.md)): **`cascade_cp2 (0 -> 0.6B -> 1.7B)`** reaches **86.25% Intent**, **92.50% Action**, **86.61% Slot**, **100% prompt-injection block** at **`252.1 ms` p50 / `717.7 ms` mean** (**`17.8x` faster p50** and **`6.5x` faster mean** than `Qwen3-4B CP1`).
- **Release `v1.1.0` Artifacts**:
  - Verified `app-release.apk`, `inventory_mobile_app.exe`, `smartis_host.exe`, and `SHA256SUMS.txt` (**125/125 tests passing**, GitHub Actions CI 7/7 green).

---

## [1.0.0] - 2026-12-03

Initial production-ready open-core (`Apache-2.0`) release of the InventoryOS local-first domain core, SQLite event store, multi-transport P2P sync, SMARTIS AI local host with live Qwen3-4B GGUF verification, Enterprise Mobile POS commerce adapters, and native Android/iOS hardware bridges (Phases 0–4 + Waves A–C).

### Added

- **Licensing & Governance**:
  - Added standard **Apache License, Version 2.0** ([`LICENSE`](./LICENSE)).
- **Contracts (`contracts/`)**:
  - Draft 2020-12 JSON Schemas for [`event-envelope.v1.json`](./contracts/event-envelope.v1.json), [`sync-v1.json`](./contracts/sync-v1.json), [`pos-events.v1.json`](./contracts/pos-events.v1.json), and [`smartis-cp1.json`](./contracts/smartis-cp1.json).
- **Phase 0 & Milestone 1 — Core Domain & Durable SQLite Storage (`packages/inventory_core`, `packages/inventory_storage`)**:
  - Pure Dart 3.11+ event-sourced `InventoryEngine` with zero Flutter dependencies (31 tests).
  - Hybrid Logical Clock (`Hlc`) with 60-second drift guard and canonical sort keys.
  - Deterministic `CanonicalJson` hashing, SHA-256 hash chain, HMAC-SHA256 / Ed25519 envelope signatures, collision-resistant receipt keys, and offline `IntegrityValidator`.
  - Append-only SQLite `EventStore`, immutable `ReceiptStore`, signed state checkpoints, materialized `read_*` projections, and verified backup/restore (4 tests).
- **Phase 2 — Local-First Wi-Fi LAN + BLE Mesh P2P Sync (`packages/inventory_sync`)**:
  - Causal `SyncV1` engine with optimistic concurrency and signed `ConflictReceipt` generation (18 tests).
  - Wi-Fi LAN HTTP/WebSocket server (`LanSyncServer`), client transport, and mDNS peer discovery.
  - Routerless BLE Mesh protocol (`BleBeacon` 24-byte advertisement, `BleSessionCodec` 14-byte MTU 20–512 B framing with CRC-16-CCITT, selective ACK/NACK/POLL, gzip/AEAD flags, and `BleProtocolLimits` DoS bounds).
  - `SyncTransportOrchestrator` merging BLE + Wi-Fi discovery with automatic BLE-to-Wi-Fi LAN upgrade on matching SSID.
  - Long-term Ed25519 `DeviceIdentity`, signed `inventoryos://pair` QR offers, X25519 ECDH + HKDF pairing, and per-space AES-256-GCM E2EE (`E2eeSpaceCipher`).
- **Phase 3 & Wave B — SMARTIS AI, Local Host & Live GGUF Benchmark (`apps/local_host`)**:
  - Standalone native pure-Dart `smartis_host` executable combining `SyncV1` LAN sync, QR pairing, and authenticated SMARTIS CP1/Advisor APIs (9 tests).
  - 15-intent multilingual SMARTIS CP1 (`UK` / `EN` / `RU`) enforcing `intent -> draft -> preview -> confirm -> apply` with `SignedProposal` and mandatory live dry-run revalidation.
  - Local `Qwen3-4B` (`Q4_K_M`) GGUF LLM bridge with `<think>` stripping, CP1 `command.node` alias + Unicode-safe `UK`/`EN`/`RU` `NodeKind` inference, and seamless fail-open fallback to the deterministic offline CP1 interpreter.
  - Live 80-query multilingual Bench Arena report & `smartis_host.exe --llm-url` SQLite E2E verification ([`docs/benchmarks/smartis-cp1-live.md`](./docs/benchmarks/smartis-cp1-live.md)): **100% valid JSON**, **100% Top-1 intent**, **100% action match**, **100% safety confirmation enforcement**.
  - Proactive Advisor signal lifecycle (`advise`, `dismiss`, `resolve`).
- **Phase 4 & Waves A–C — Enterprise Mobile POS, Production Adapters & Native Hardware Bridges (`packages/inventory_enterprise`, `apps/mobile_app`)**:
  - Context-aware RBAC (`ContextAccessPolicy` / `AccessPolicyEvaluator`) enforcing role permissions, Wi-Fi SSID allowlists with bounded grace windows, WGS-84 Haversine GPS geofencing with accuracy ceilings, and snapshot freshness.
  - Full Mobile POS commerce engine (`PosCommerceService`): shift lifecycle, deterministic minor-unit cart & proportional discount/tax math, signed supervisor discount overrides, multi-tender checkout, atomic stock consumption linkage, and full/partial refunds (22 tests).
  - Production HTTP commerce adapters: **Checkbox ПРРО** (`CheckboxPrroHttpAdapter`), **Monobank QR** (`MonobankQrHttpAdapter`), and **Stripe SoftPOS** (`StripeSoftPosHttpAdapter`), plus ESC/POS & ZPL printing, signed JSONL/CSV audit export (`AuditExporter`), ERP CSV connector, and IoT telemetry bridge.
  - Native **Android Kotlin** & **iOS Swift** platform channel hardware bridges for SoftPOS NFC, BLE GATT Mesh, and Bluetooth ESC/POS & ZPL thermal printers.
  - Flutter multi-platform client (Android Release APK, Windows x64 desktop, iOS-ready) with flagship UI polish, concurrency hardening, dark & light live-app screenshot suite, barcode/QR scanning, ML Kit document OCR, sync conflict resolution UI, SMARTIS console, Enterprise POS workspace, and native `UK` / `EN` / `RU` localization (`UAH` / `USD` / `EUR`) (19 E2E tests).
- **Documentation, Visuals, CI & Verified Artifacts**:
  - Flagship [`README.md`](./README.md), [`ARCHITECTURE.md`](./ARCHITECTURE.md), [`SECURITY.md`](./SECURITY.md), [`CONTRIBUTING.md`](./CONTRIBUTING.md), dark/light CSP-safe architecture SVGs, and live-app dark/light screenshots.
  - GitHub Actions CI matrix across all 5 pure-Dart packages/apps, Flutter mobile app (**103/103 tests passing**), and layer-boundary enforcement.
  - Verified `v1.0.0` release binaries (`app-release.apk`, `smartis_host.exe`, `inventory_mobile_app.exe`) with `SHA256SUMS.txt`.

### Security
- Enabled `android:allowBackup="false"` in `AndroidManifest.xml` to block unencrypted ADB/cloud extraction of local SQLite stores and paired keys.
- Parameterized Windows Puro wrapper (`apps/mobile_app/tool/flutter.ps1`) via `$env:USERPROFILE` / `$env:PURO_ROOT`, eliminating machine-specific paths.
- Enforced fail-closed `401 Unauthorized` on all protected `smartis_host` endpoints and constant-time comparison on MACs and bearer tokens.
