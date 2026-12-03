# InventoryOS Architecture

This document describes the internal architecture, cryptographic primitives, wire protocols, storage layout, AI command pipeline, and POS domain coupling of **InventoryOS**.

---

## Architectural Principles & Layer Boundaries

InventoryOS follows strict Clean Architecture layering with contract-first Draft 2020-12 JSON Schemas ([`contracts/`](./contracts/)) and a zero-UI, zero-I/O pure Dart domain core ([`packages/inventory_core`](./packages/inventory_core/)).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/architecture-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="./docs/assets/architecture-light.svg">
  <img alt="InventoryOS Clean Architecture Layers" src="./docs/assets/architecture-light.svg" width="100%">
</picture>

### Hard Dependency Invariants

1. **`packages/inventory_core`** depends only on pure Dart standard libraries (`collection`, `crypto`, `cryptography`, `meta`). It must never import `package:flutter/*`, `dart:io`, or SQLite drivers.
2. **`packages/inventory_storage`** depends on `inventory_core` and SQLite FFI/common adapters; it owns durable append-only persistence and materialized read projections.
3. **`packages/inventory_sync`** depends on `inventory_core` and `inventory_storage`; it implements causal `SyncV1`, Wi-Fi LAN HTTP/WS, BLE Mesh framing, pairing, and E2EE.
4. **`packages/inventory_enterprise`** depends on `inventory_core`, `inventory_storage`, and `inventory_sync`; it implements Mobile POS commerce, contextual RBAC, fiscal/printer/ERP/IoT adapters, and tamper-evident audit exports.
5. **`apps/local_host`** compiles to a standalone pure-Dart native executable (`smartis_host`) with zero Flutter dependencies.
6. **`apps/mobile_app`** is the Flutter presentation & device-sensor shell (camera scanner, ML Kit OCR, platform BLE/mDNS adapters, localized UI in `UK` / `EN` / `RU`).

---

## Event Sourcing & Cryptographic Hash Chain

All state transitions across inventory, users/roles, reservations, codes, tasks, SMARTIS proposals, and Mobile POS transactions are recorded as immutable **`EventEnvelope` v1** entries defined in [`contracts/event-envelope.v1.json`](./contracts/event-envelope.v1.json).

### Envelope Structure

| Field | Type / Rule | Purpose |
| :--- | :--- | :--- |
| `schemaVersion` | `"1.0.0"` | Strict wire contract version |
| `revision` | Monotonic integer (`>= 1`) | Total order within the local append-only event log |
| `eventId` | Unique string (`1..128`) | Globally unique event identifier |
| `eventType` | Enum (50+ domain & POS events) | Strongly typed domain transition (`item_moved`, `sale_completed`, etc.) |
| `aggregateType` / `aggregateId` | Enum + ID | Target aggregate stream (`item`, `node`, `pos_sale`, `smartis_proposal`, etc.) |
| `hlc` | `{ physicalMs, logical, nodeId }` | Hybrid Logical Clock timestamp for cross-device causal ordering |
| `originDeviceId` / `actorId` | Device & authenticated user ID | Strict actor attribution (null allowed only in `bootstrapMode: true`) |
| `baseRevision` / `entityVersion` | Optimistic concurrency counters | Detects stale writes and concurrent aggregate edits during sync |
| `idempotencyKey` | Client-supplied unique key | Deduplicates retries without duplicating stock/cash mutations |
| `prevHash` / `eventHash` | 64-char hex SHA-256 | Cryptographic hash chain anchored at `HashChainConstants.genesisHash` |
| `signature` | `{ algorithm, keyId, value }` | `hmac-sha256` or `ed25519` signature over canonical envelope hash |
| `payload` | JSON object | Event-specific canonical domain payload |

### Canonical Hashing & Integrity Verification

- **Deterministic Encoding (`CanonicalJson`)**: All map keys are recursively sorted lexicographically prior to UTF-8 JSON encoding and SHA-256 hashing (`CanonicalJson.sha256Hex`), preventing non-deterministic map iteration order from breaking signatures across runtimes.
- **Collision-Resistant Receipt Keys (`CollisionResistantKey`)**: Operation receipts are indexed by `SHA-256("v1|d:<len>:<deviceId>|k:<len>:<idempotencyKey>")`, preventing delimiter injection or cross-device idempotency collisions.
- **Offline Verification (`IntegrityValidator`)**: Replays the full log from `revision = 1` and `genesisHash`, flagging gaps/reordering (`EVENT_LOG_GAP_OR_REORDER`), broken chain links (`EVENT_HASH_CHAIN_BROKEN`), signature/hash tampering (`EVENT_TAMPER_DETECTED`), missing actors in strict mode (`MISSING_EVENT_ACTOR`), orphan references, and stock/reservation projection mismatches.

---

## Hybrid Logical Clock (HLC) Causal Ordering

Offline devices cannot rely on synchronized wall clocks. InventoryOS implements `Hlc` ([`packages/inventory_core/lib/src/contracts/hlc.dart`](./packages/inventory_core/lib/src/contracts/hlc.dart)):

- **Tuple**: `(physicalMs, logical, nodeId)` where `logical` is bounded to `0..65535` (`0xFFFF`).
- **Canonical Sort Key**: Zero-padded `15-digit physicalMs : 5-digit logical : nodeId`, allowing direct lexicographical indexing in SQLite (`idx_events_hlc`).
- **Local Tick**: Advances `physicalMs` when wall time increases (resetting `logical` to `0`), or increments `logical` when multiple events occur within the same millisecond or after clock regression.
- **Remote Receive & Drift Guard**: Merges `max(local.physicalMs, remote.physicalMs, nowMs)` and rejects remote timestamps exceeding `maxDriftMs = 60,000 ms` ahead of local wall clock (`HLC_DRIFT_EXCEEDED`), mitigating future-timestamp pinning attacks.

---

## Durable SQLite Storage Engine

[`packages/inventory_storage`](./packages/inventory_storage/) uses SQLite as the authoritative local store ([`sqlite_schema.dart`](./packages/inventory_storage/lib/src/sqlite_schema.dart)):

| Table | Role |
| :--- | :--- |
| `events` | Append-only authoritative `EventEnvelope` log indexed by `revision`, `hlc_canonical`, `(aggregate_type, aggregate_id)`, and `actor_id`. |
| `operation_receipts` | Immutable idempotency receipts keyed by collision-resistant `receipt_key`, storing `request_hash`, `revision`, `response_json`, and `signature_json`. |
| `checkpoints` | Signed state snapshots (`revision`, `head_hash`, `state_hash`, `state_json`, `signature_json`) enabling fast cold starts without full genesis replay while preserving cryptographic verifiability. |
| `store_meta` | Schema version, head revision, head hash, and store metadata. |
| `read_*` tables | Materialized read projections (`read_roles`, `read_users`, `read_nodes`, `read_item_types`, `read_items`, `read_placements`, `read_reservations`, `read_codes`, `read_tasks`, POS views, etc.) updated atomically inside the same SQLite transaction as event append and fully rebuildable from `events`. |

Verified backup/restore exports and restores the database only after validating hash-chain continuity and checkpoint signatures.

---

## Multi-Transport P2P Sync, Pairing & E2EE

[`packages/inventory_sync`](./packages/inventory_sync/) implements offline-first peer synchronization governed by [`contracts/sync-v1.json`](./contracts/sync-v1.json).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/flows-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="./docs/assets/flows-light.svg">
  <img alt="InventoryOS Multi-Device Sync and SMARTIS/POS Runtime Flows" src="./docs/assets/flows-light.svg" width="100%">
</picture>

### 1. Ed25519 Identity, QR Pairing & X25519 + AES-256-GCM E2EE

- **Long-Term Device Identity**: Each device generates an Ed25519 key pair (`DeviceIdentity`) with a SHA-256 public-key fingerprint.
- **Signed QR Pairing Offer (`inventoryos://pair?...`)**: Embeds `deviceId`, LAN `host`/`port`, ephemeral 32-byte X25519 public key (`pk`), long-term 32-byte Ed25519 public key (`ik`), high-entropy `nonce`, UTC `exp` timestamp, and 64-byte Ed25519 `sig`.
- **Authenticated Key Exchange (`POST /v1/pair/complete`)**: The scanning peer verifies the host's Ed25519 signature and expiry, signs its own ephemeral X25519 key + nonce with its Ed25519 identity, and derives a shared secret via **X25519 ECDH + HKDF** to issue paired bearer tokens and exchange encrypted space keys.
- **Per-Space End-to-End Encryption (`E2eeSpaceCipher` / `E2eeSpaceKeyRing`)**: Private storage spaces encrypt canonical JSON payloads with **AES-256-GCM** using 32-byte space keys, fresh 12-byte random nonces, 16-byte authentication tags, and Additional Authenticated Data (AAD) cryptographically binding `spaceId` and `eventId` to prevent cross-space or cross-event ciphertext substitution.

### 2. BLE Mesh Framing (`BleBeacon` & `BleSessionCodec`)

Designed for routerless warehouse aisles, basements, and field handoffs:

- **24-Byte Compact Advertisement (`BleBeacon`)**: Fits inside legacy BLE 4.2 31-byte advertising packets:
  - Bytes `[0..1]`: Magic `0x49 0x4F` (`"IO"`).
  - Byte `[2]`: Protocol version (`1`).
  - Byte `[3]`: Capability flags (`wifiCapable`, `hasSsidHash`).
  - Bytes `[4..11]`: 8-byte truncated `SHA-256(deviceId)`.
  - Bytes `[12..17]`: 48-bit big-endian HLC `physicalMs` hint.
  - Bytes `[18..19]`: 16-bit big-endian HLC `logical` hint.
  - Bytes `[20..23]`: 4-byte truncated `SHA-256(normalizedSsid)` upgrade hint.
- **14-Byte Big-Endian Frame Header (`BleSessionCodec`)**:
  - Negotiates MTU from `20` to `512` bytes (BLE 4.2 default `23` B, BLE 5 preferred `185` B).
  - Header carries magic `0x49`, `(version << 4) | frameType` (`data`, `ack`, `nack`, `poll`, `upgradeOffer`, `error`), `sessionId`, `seq`, `totalFrames`, `flags` (`compressedGzip`, `encryptedAead`, `wifiCapable`, `endOfBurst`, `responseDirection`), `payloadLen`, and **CRC-16-CCITT** over header + payload.
  - Direction tags (`initiatorToResponder = 0x01`, `responderToInitiator = 0x02`) are bound into BLE AEAD subkeys/MACs to block reflection attacks.
  - Hard DoS limits (`BleProtocolLimits`): `maxPayloadBytes = 256 KiB`, `maxDecompressedBytes = 512 KiB` (gzip-bomb defense), `maxConcurrentSessions = 16`, `maxRetransmitRounds = 8`, `sessionTimeout = 15 s`.

### 3. Wi-Fi LAN Transport & `SyncTransportOrchestrator`

- **Simultaneous Discovery**: Merges mDNS Wi-Fi LAN advertisements with BLE beacons into a unified `OrchestratedPeer` view (`offline`, `ble_nearby`, `wifi_lan`, `syncing`, `synced`, `conflict_attention`).
- **Automatic BLE-to-Wi-Fi Upgrade**: When two peers meet over BLE and advertise a matching 4-byte SSID hash hint (`ssidMatches == true`), the orchestrator exchanges a `WifiUpgradeOffer` and upgrades bulk event/media transfer to the local Wi-Fi LAN HTTP/WebSocket channel (`LanSyncServer`).
- **Causal Sync & Conflict Receipts**: `SyncV1` executes `handshake -> pull -> push` with optimistic `expectedEntityVersion` checks. Divergent concurrent edits never silently overwrite stock; they emit signed `ConflictReceipt` records (`idempotency_payload_mismatch`, `causal_version_conflict`, `insufficient_stock_conflict`) and create reviewable conflict tasks in the UI.

---

## SMARTIS AI Doctrine & Unified Local Host

InventoryOS enforces a strict human-in-the-loop AI governance model defined in [`contracts/smartis-cp1.json`](./contracts/smartis-cp1.json):

### The 5-Stage Pipeline

`intent` &rarr; `draft` &rarr; `preview` &rarr; `confirm` &rarr; `apply`

1. **Intent Interpretation**: Natural-language text, voice transcript, or OCR output in **Ukrainian (`uk`)**, **English (`en`)**, or **Russian (`ru`)** is parsed into one of **15 deterministic CP1 intents** (`create_node`, `create_item_type`, `create_item`, `place_item`, `move_item`, `receive_item`, `consume_item`, `count_item`, `reserve_item`, `release_reservation`, `fulfill_reservation`, `assign_code`, `revoke_code`, `create_task`, `soft_delete_entity`).
2. **Draft Generation (`CommandDraft`)**: Produces a structured command with status `ready`, `needs_clarification`, `invalid`, or `unsupported` and zero database side effects.
3. **Preview & Signed Proposal (`SignedProposal`)**: Wraps the draft in an `ExecutionPolicy` (`proposedBy`, `requiredPermission`, `createdAt`, `expiresAt`, `requireDryRunRevalidation: true`, optional `requireDistinctApprover`) sealed with `payloadHash` and `EnvelopeSignature`.
4. **Confirm**: Operator (or distinct approver) explicitly approves the proposal before `expiresAt`.
5. **Apply**: The engine re-runs a live dry-run validation against current state, verifies RBAC and signature integrity, and appends the resulting domain `EventEnvelope` atomically.

### Unified Pure-Dart Local Host (`apps/local_host`)

`SmartisHostServer` (default LAN port `4787`) runs as a single standalone native binary (`smartis_host`) uniting:

- **All `SyncV1` LAN HTTP/WebSocket endpoints** (`/v1/pair/complete`, `/v1/sync/handshake`, `/v1/sync/pull`, `/v1/sync/push`, `/v1/sync/media`, `/v1/sync/stream`).
- **Authenticated SMARTIS CP1 & Advisor API** (`/v1/host/status`, `/v1/smartis/interpret`, `/v1/smartis/proposals`, `/v1/smartis/proposals/:id/confirm`, `/v1/smartis/proposals/:id/reject`, `/v1/smartis/advise`, `/v1/smartis/signals`, `/v1/smartis/signals/:id/dismiss`, `/v1/smartis/signals/:id/resolve`).
- **Fail-Open Local LLM Bridge**: Connects to a local OpenAI-compatible GGUF server (e.g., Qwen3-4B, stripping `<think>` reasoning tags) and automatically falls back to the zero-latency deterministic offline CP1 parser in `inventory_core` whenever the LLM server or host is unreachable.

---

## Enterprise Mobile POS & Atomic Stock Coupling

[`packages/inventory_enterprise`](./packages/inventory_enterprise/) implements full retail & warehouse commerce over [`contracts/pos-events.v1.json`](./contracts/pos-events.v1.json) and `InventoryEngine`:

- **Zero Shadow Database**: Shifts (`shift_opened`, `shift_closed`), carts (`sale_created`, `sale_item_added`, `sale_item_removed`), payments (`payment_authorized`, `payment_captured`, `payment_failed`), fiscalization (`fiscal_receipt_issued`), and returns (`refund_processed`) are all appended directly to the single hash-chained `EventStore`.
- **Atomic Checkout Coupling**: `PosCommerceService` computes deterministic integer minor-unit line totals, proportional order discounts (last line absorbs rounding remainder), and basis-point VAT/tax. Completing a sale emits stock consumption events and binds their IDs (`stockConsumptionEventIds`) inside `sale_completed`.
- **Discount & Shift Governance**: Exceeding cashier discount limits requires a cryptographically signed supervisor override verified by `overrideVerifier`.
- **Pluggable Adapters**:
  - **Payments**: `SoftPosTapToPayAdapter`, `QrPaymentAdapter`, `CashPaymentAdapter` (supporting split multi-tender checkout).
  - **Fiscalization**: `PrroFiscalAdapter` (ПРРО e-Receipt signing & offline-capable fiscal number issuance).
  - **Printing**: `BluetoothThermalPrinterAdapter` generating raw ESC/POS receipt byte streams and ZPL barcode/shelf label commands.
  - **Enterprise Integration**: `ErpCsvConnector` (deterministic CSV import/export), `IotBridgeService` (device telemetry ingestion), and `AuditExporter` (signed `inventoryos-audit-export-v1` JSONL/CSV bundles with per-line hashes and manifest signature).
