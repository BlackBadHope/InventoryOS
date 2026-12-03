<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/hero-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="./docs/assets/hero-light.svg">
  <img alt="InventoryOS — Local-First Event-Sourced Domain Core, Wi-Fi and BLE Sync, SMARTIS AI, and Enterprise Mobile POS" src="./docs/assets/hero-light.svg" width="100%">
</picture>

<p>
  <img alt="Dart 3.11+" src="https://img.shields.io/badge/Dart-3.11%2B-02569B?style=flat-square&logo=dart&logoColor=white">
  <img alt="Flutter 3.41+" src="https://img.shields.io/badge/Flutter-3.41%2B-027DFD?style=flat-square&logo=flutter&logoColor=white">
  <img alt="Architecture: Event-Sourced" src="https://img.shields.io/badge/Architecture-Event--Sourced-4F46E5?style=flat-square">
  <img alt="Sync: Wi-Fi + BLE Mesh" src="https://img.shields.io/badge/Sync-Wi--Fi%20%2B%20BLE%20Mesh-059669?style=flat-square">
  <img alt="Tests: 125 Passing" src="https://img.shields.io/badge/Tests-125%20Passing-16A34A?style=flat-square">
  <img alt="Zero Core Deps" src="https://img.shields.io/badge/Core-Zero%20Flutter%20Deps-0F172A?style=flat-square">
  <a href="./LICENSE"><img alt="License: Apache-2.0" src="https://img.shields.io/badge/License-Apache--2.0-2563EB?style=flat-square"></a>
</p>

<p>
  <a href="#overview">Overview</a> &middot;
  <a href="#interface-preview">Interface Preview</a> &middot;
  <a href="#architecture--monorepo-map">Architecture</a> &middot;
  <a href="#packages--applications">Packages</a> &middot;
  <a href="#quick-start">Quick Start</a> &middot;
  <a href="#enterprise-mobile-pos">Mobile POS</a> &middot;
  <a href="#security--integrity">Security</a> &middot;
  <a href="#contributing">Contributing</a> &middot;
  <a href="#license">License</a>
</p>

</div>

---

## Overview

**Catalog the physical world — from a single offline phone to an enterprise fleet where a smartphone replaces cash registers, POS terminals, and handheld barcode scanners.**

InventoryOS is a **local-first, cryptographically verifiable, event-sourced** domain engine and multi-platform runtime built in pure Dart and Flutter. Every stock movement, sale, payment, fiscal receipt, and AI-assisted command flows through one append-only, hash-chained SQLite event log — with zero shadow databases, zero cloud dependency, and native **Ukrainian (`UK`), English (`EN`), and Russian (`RU`)** operator localization (`UAH` / `USD` / `EUR`).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/scale-spectrum-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="./docs/assets/scale-spectrum-light.svg">
  <img alt="InventoryOS Scale Spectrum — Single Device to Enterprise POS Fleet" src="./docs/assets/scale-spectrum-light.svg" width="100%">
</picture>

### Core Capabilities

| Domain | Capabilities |
| :--- | :--- |
| **Local-First Event Core** | Append-only `EventEnvelope` v1 log with SHA-256 hash chain, Hybrid Logical Clock (HLC) causal ordering, HMAC-SHA256 / Ed25519 signing, signed SQLite checkpoints, FTS5 catalog search, and verified L1–L4 scale performance ([100 to 50,000 SKUs / 250k events: 1.98 ms POS checkout p50](./docs/benchmarks/scale-l1-l4.md)). |
| **Multi-Transport P2P Sync** | Offline-first causal `SyncV1` over Wi-Fi LAN (HTTP/WebSocket + mDNS) and routerless BLE Mesh (MTU 20–512 B, CRC-16-CCITT, selective ACK/NACK) with automatic BLE-to-Wi-Fi upgrade, QR X25519 pairing, and per-space AES-256-GCM E2EE. |
| **SMARTIS AI Doctrine** | Strict `intent -> draft -> preview -> confirm -> apply` pipeline across 15 intents in `UK` / `EN` / `RU`. Standalone native `smartis_host` runs a learned pure-Dart **Multi-Tier Supervisor Cascade** (`Tier 0 deterministic -> Tier 1 Qwen3-0.6B CP2 (378 MiB, 834 ms CPU, 100% safety) -> Tier 2 Qwen3-1.7B CP2 (1.03 GiB, 100% prompt-injection block) -> Tier 3 opt-in cloud OFF by default`) — achieving `86.25%` Intent, `92.50%` Action, `86.61%` Slot, `100%` injection block at `252 ms` p50 (`17.8x` faster than 4B); see [CP1 4B live benchmark](./docs/benchmarks/smartis-cp1-live.md) and [CP2 0.6B/1.7B Colab + Supervisor Arena](./docs/benchmarks/smartis-cp2-colab-plan.md). |
| **Enterprise Mobile POS** | Shift management, multi-tender checkout (Stripe SoftPOS Tap-to-Pay, Monobank QR instant, cash, split), atomic stock coupling, Checkbox ПРРО e-Receipt fiscalization, native Android Kotlin / iOS Swift hardware bridges (NFC, BLE GATT, Bluetooth ESC/POS & ZPL printing), contextual RBAC (Wi-Fi SSID grace + GPS geofencing), ERP CSV connector, IoT telemetry, and signed audit exports. |

---

## Interface Preview

Adaptive **Dark & Light** theme previews rendered directly from the live Flutter app (`UK` locale · `UAH` currency) with real SQLite state, POS fiscal checkout, SMARTIS AI proposal confirmation, and multi-transport P2P sync.

<table>
  <tr>
    <td width="25%" align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/screens/home-dark.png">
        <source media="(prefers-color-scheme: light)" srcset="./docs/assets/screens/home-light.png">
        <img alt="InventoryOS Home & Quick Capture" src="./docs/assets/screens/home-light.png" width="100%">
      </picture>
      <br><sub><b>Home &amp; Quick Capture</b><br>Metrics, Bucket, OCR &amp; Tasks</sub>
    </td>
    <td width="25%" align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/screens/pos-dark.png">
        <source media="(prefers-color-scheme: light)" srcset="./docs/assets/screens/pos-light.png">
        <img alt="InventoryOS Enterprise Mobile POS" src="./docs/assets/screens/pos-light.png" width="100%">
      </picture>
      <br><sub><b>Mobile POS &amp; ПРРО</b><br>Cart, Discount, VAT &amp; 2-Tap Pay</sub>
    </td>
    <td width="25%" align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/screens/smartis-dark.png">
        <source media="(prefers-color-scheme: light)" srcset="./docs/assets/screens/smartis-light.png">
        <img alt="InventoryOS SMARTIS AI Assistant" src="./docs/assets/screens/smartis-light.png" width="100%">
      </picture>
      <br><sub><b>SMARTIS AI Assistant</b><br>Draft Proposal Preview &amp; Confirm</sub>
    </td>
    <td width="25%" align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/screens/sync-dark.png">
        <source media="(prefers-color-scheme: light)" srcset="./docs/assets/screens/sync-light.png">
        <img alt="InventoryOS P2P Wi-Fi & BLE Sync" src="./docs/assets/screens/sync-light.png" width="100%">
      </picture>
      <br><sub><b>Wi-Fi &amp; BLE Mesh Sync</b><br>Local Host, E2EE &amp; Auto-Upgrade</sub>
    </td>
  </tr>
</table>

---

## Architecture & Monorepo Map

InventoryOS enforces strict Clean Architecture boundaries: `packages/inventory_core` has **zero Flutter, UI, or `dart:io` dependencies**, and all protocol payloads are governed by Draft 2020-12 JSON Schemas in [`contracts/`](./contracts/).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/architecture-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="./docs/assets/architecture-light.svg">
  <img alt="InventoryOS Layered Clean Architecture" src="./docs/assets/architecture-light.svg" width="100%">
</picture>

### Packages & Applications

| Path | Layer | Role & Key Guarantees |
| :--- | :--- | :--- |
| [`contracts/`](./contracts/) | Schemas | Versioned Draft 2020-12 JSON Schemas: [`event-envelope.v1.json`](./contracts/event-envelope.v1.json), [`sync-v1.json`](./contracts/sync-v1.json), [`pos-events.v1.json`](./contracts/pos-events.v1.json), [`smartis-cp1.json`](./contracts/smartis-cp1.json). |
| [`packages/inventory_core`](./packages/inventory_core/) | Domain Core | Pure Dart 3.11+ event-sourced engine, HLC, SHA-256 hash chain, Ed25519/HMAC crypto, RBAC, base POS entities, integrity validator, deterministic SMARTIS CP1 (`UK`/`EN`/`RU`) & advisor. **Zero Flutter deps.** (31 tests) |
| [`packages/inventory_storage`](./packages/inventory_storage/) | Durability | Authoritative append-only SQLite `EventStore`, immutable `ReceiptStore`, signed checkpoints, incremental WAL upserts, FTS5 search, L1–L4 synthetic benchmark CLI ([`scale-l1-l4.md`](./docs/benchmarks/scale-l1-l4.md)), and cryptographically verified backup/restore. (10 tests) |
| [`packages/inventory_sync`](./packages/inventory_sync/) | P2P Sync | Causal `SyncV1` engine, Wi-Fi LAN HTTP/WebSocket server & client, mDNS discovery, BLE Mesh framing (`BleBeacon` / `BleSessionCodec`), `SyncTransportOrchestrator`, Ed25519 QR pairing & AES-256-GCM E2EE. (18 tests) |
| [`packages/inventory_enterprise`](./packages/inventory_enterprise/) | Commerce & Ops | Pure Dart Mobile POS engine (`PosCommerceService`), `ContextAccessPolicy` (Wi-Fi SSID grace + WGS-84 Haversine geofencing), production Checkbox ПРРО / Monobank QR / Stripe SoftPOS HTTP adapters, ESC/POS & ZPL printing, signed JSONL/CSV audit exporter, ERP CSV connector, IoT telemetry bridge. (22 tests) |
| [`apps/local_host`](./apps/local_host/) | Local Host | Standalone native pure-Dart `smartis_host` binary combining `SyncV1` LAN server, signed QR pairing, learned pure-Dart **Multi-Tier SMARTIS Supervisor** (`Tier 0 -> 1 -> 2 -> 3 opt-in`), GGUF LLM bridges ([CP1 4B](./docs/benchmarks/smartis-cp1-live.md) · [CP2 0.6B + Arena](./docs/benchmarks/smartis-cp2-colab-plan.md)), signed proposals, and proactive advisor HTTP/WS API. (25 tests) |
| [`apps/mobile_app`](./apps/mobile_app/) | Client UI | Multi-platform Flutter app (Android, iOS, Windows desktop) with native Android Kotlin / iOS Swift hardware bridges (NFC SoftPOS, BLE GATT, ESC/POS & ZPL), barcode/QR scanning, document OCR, local SQLite persistence, Wi-Fi/BLE sync & conflict resolution UI, SMARTIS console, Enterprise POS, and `UK`/`EN`/`RU` localization. (19 E2E tests) |

See [`ARCHITECTURE.md`](./ARCHITECTURE.md) for the full wire-level protocol, hash-chain, BLE framing, and state projection specification.

---

## Protocol & Runtime Flows

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/flows-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="./docs/assets/flows-light.svg">
  <img alt="InventoryOS Multi-Device Sync and SMARTIS/POS Runtime Flows" src="./docs/assets/flows-light.svg" width="100%">
</picture>

---

## Enterprise Mobile POS

InventoryOS treats retail checkout as a first-class domain extension of the same event log rather than a bolted-on database:

- **Atomic Stock Coupling**: Completing a sale emits `sale_completed` atomically linked to `stockConsumptionEventIds`, guaranteeing inventory balances and register totals cannot diverge.
- **Deterministic Commerce Math**: Integer minor-unit pricing, line and proportional order discounts, basis-point VAT/tax calculation, discount ceiling enforcement with signed supervisor overrides, and full/partial refunds (restock vs. defect routing).
- **Multi-Tender & Fiscal Ready**: Cash drawer, SoftPOS NFC Tap-to-Pay, instant QR payments, split tenders, ПРРО e-Receipt issuance (`PrroFiscalAdapter`), Z-reports, and Bluetooth ESC/POS receipt + ZPL shelf/asset label printing.
- **Multilingual Operator UX**: Built-in instant switching between **Українська (`UK`)**, **English (`EN`)**, and **Русский (`RU`)** across UI screens, receipts, and SMARTIS voice/text commands, with `UAH` (`₴`), `USD` (`$`), and `EUR` (`€`) display formatting.

---

## Quick Start

### Prerequisites

- **Dart SDK** `3.11+`
- **Flutter SDK** `3.41+` (for `apps/mobile_app`)
- **SQLite3 native library** (`libsqlite3-dev` on Linux; bundled/FFI on macOS & Windows)

### 1. Run Analysis & Full Test Suite (125 Tests)

**macOS / Linux (Bash):**

```bash
for dir in \
  packages/inventory_core \
  packages/inventory_storage \
  packages/inventory_sync \
  packages/inventory_enterprise \
  apps/local_host; do
  (cd "$dir" && dart pub get && dart analyze --fatal-infos && dart test -r expanded)
done

(cd apps/mobile_app && flutter pub get && flutter analyze && flutter test -r expanded)
```

**Windows (PowerShell):**

```powershell
foreach ($dir in @(
  "packages/inventory_core",
  "packages/inventory_storage",
  "packages/inventory_sync",
  "packages/inventory_enterprise",
  "apps/local_host"
)) {
  Push-Location $dir
  dart pub get
  dart analyze --fatal-infos
  dart test -r expanded
  Pop-Location
}

Push-Location apps/mobile_app
flutter pub get
flutter analyze
flutter test -r expanded
Pop-Location
```

### 2. Build & Launch the Standalone SMARTIS Local Host

```bash
cd apps/local_host
mkdir -p build
dart compile exe bin/smartis_host.dart -o build/smartis_host

# Start on loopback with a signed QR pairing offer printed to stdout
./build/smartis_host \
  --data-dir /tmp/inventoryos_host \
  --host 127.0.0.1 \
  --port 14787 \
  --print-qr
```

- `GET /health` returns `200 OK` with service & protocol version metadata.
- `GET /v1/host/status` and all `/v1/smartis/*` and `/v1/sync/*` endpoints fail closed with `401 Unauthorized` without a paired bearer token.

### 3. Build Mobile & Desktop Clients

```bash
cd apps/mobile_app

# Android Release APK (requires JDK 17 + Android SDK)
flutter build apk --release

# Desktop release builds (run on target OS)
flutter build windows --release   # Windows x64
flutter build macos --release     # macOS
flutter build linux --release     # Linux
```

<details>
<summary><strong>Windows Puro Wrapper (Optional)</strong></summary>

If you manage Flutter via [Puro](https://puro.dev/) on Windows or run in environments where `cmd mklink` is restricted by Controlled Folder Access, `apps/mobile_app/tool/flutter.ps1` resolves `$env:FLUTTER_ROOT`, `$env:PUB_CACHE`, and `$env:PURO_ROOT` (falling back to `$env:USERPROFILE\.puro`) and creates Windows plugin junctions via PowerShell:

```powershell
Push-Location apps/mobile_app
.\tool\flutter.ps1 pub get
.\tool\flutter.ps1 analyze
.\tool\flutter.ps1 test -r expanded
.\tool\flutter.ps1 build apk --release
Pop-Location
```

</details>

---

## Security & Integrity

InventoryOS is engineered to fail closed and keep every state transition verifiable offline.

| Layer | Mechanism | Reference |
| :--- | :--- | :--- |
| **Event Log** | Canonical JSON + SHA-256 hash chain (`prevHash` / `eventHash`) + HMAC-SHA256 / Ed25519 signatures | [`ARCHITECTURE.md`](./ARCHITECTURE.md#event-sourcing--cryptographic-hash-chain) |
| **P2P Sync & Pairing** | Ed25519-signed `inventoryos://pair` QR offers, X25519 ECDH + HKDF, per-space AES-256-GCM E2EE with bound AAD | [`SECURITY.md`](./SECURITY.md#cryptographic-invariants) |
| **Contextual RBAC** | Role permissions + Wi-Fi SSID allowlist with bounded grace window + WGS-84 Haversine GPS geofencing | [`SECURITY.md`](./SECURITY.md#context-aware-access-control) |
| **SMARTIS AI Gate** | Signed CP1 proposals, mandatory dry-run revalidation, TTL expiry, optional distinct approver | [`SECURITY.md`](./SECURITY.md#smartis-ai-execution-safeguards) |
| **Android Hardening** | `android:allowBackup="false"`, scoped RFC1918 LAN sync justification, optional sensor features | [`SECURITY.md`](./SECURITY.md#android-manifest--transport-security) |

Read [`SECURITY.md`](./SECURITY.md) for the complete threat model and vulnerability disclosure policy.

---

## Roadmap & Milestones

| Phase | Milestone | Status | Highlights |
| :--- | :--- | :--- | :--- |
| **Phase 0 & M1** | Core Domain & SQLite Store | **Complete** | Pure Dart event-sourced engine, HLC, hash chain, HMAC/Ed25519, SQLite `EventStore`, `ReceiptStore`, checkpoints, backup/restore |
| **Phase 2** | Local-First Wi-Fi + BLE Sync | **Complete** | Causal `SyncV1`, Wi-Fi LAN HTTP/WS + mDNS, BLE Mesh (`BleBeacon` / `BleSessionCodec`), QR X25519 pairing, AES-256-GCM E2EE |
| **Phase 3** | SMARTIS AI & Local Host | **Complete** | Standalone `smartis_host` binary, Qwen3-4B GGUF bridge, deterministic `UK`/`EN`/`RU` CP1 fallback, signed proposals, proactive advisor |
| **Phase 4 & Waves A–C** | Enterprise POS, Live GGUF & Hardware Bridges | **Complete** | Contextual RBAC (SSID grace + geofence), Mobile POS commerce, production Checkbox ПРРО / Monobank QR / Stripe SoftPOS HTTP adapters, native Android Kotlin / iOS Swift hardware bridges (NFC, BLE GATT, ESC/POS & ZPL), live Qwen3-4B CP1 benchmark (`100%` JSON & intent), flagship dark/light UI |
| **Wave E & v1.1.0** | L1–L4 Scale Engine, CP2 0.6B/1.7B & Multi-Tier Supervisor | **Complete** | Seeded L1–L4 synthetic load DBs (100 to 50k SKUs / 250k events), 4,001× L3 POS checkout speedup (`1.61 ms` p50, L4 `1.98 ms`), FTS5 search, live Colab Pro+ L4 `Qwen3-0.6B CP2` (`378 MiB`) + `Qwen3-1.7B CP2` (`1.03 GiB`), learned pure-Dart Multi-Tier SMARTIS Supervisor (`252 ms` p50, `92.5%` Action, `100%` prompt-injection block) |
| **Phase 5** | Store Distribution & Fleet Ops | **Planned** | Automated Play Store / App Store signed release distribution pipelines and fleet telemetry console |

See [`CHANGELOG.md`](./CHANGELOG.md) for release notes.

---

## Contributing

Contributions, protocol audits, and adapter integrations are welcome. Please review [`CONTRIBUTING.md`](./CONTRIBUTING.md) before opening a pull request — in particular, the strict layer-boundary rules (zero Flutter imports inside `packages/` and `apps/local_host/`) and visual documentation standards.

---

## License

InventoryOS is licensed under the **Apache License, Version 2.0**. See [`LICENSE`](./LICENSE) for the full license text.
