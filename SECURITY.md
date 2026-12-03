# Security Policy & Threat Model

InventoryOS is designed as a **local-first, tamper-evident, fail-closed** inventory and Mobile POS platform. Because devices operate offline in warehouses, retail floors, and field environments before syncing over untrusted or ad-hoc networks, security invariants are enforced at the **domain, storage, and cryptographic protocol layers** rather than delegated to a perimeter cloud firewall.

---

## Supported Versions

| Version | Status | Security Fixes |
| :--- | :--- | :--- |
| `1.0.x` (`main`) | Active | Supported |
| `< 1.0.0` | Pre-release | Not supported |

---

## Threat Model & Trust Boundaries

| Boundary | Assumed Threats | Primary Defenses |
| :--- | :--- | :--- |
| **Local Device Storage** | Offline SQLite row tampering, event deletion/reordering, ADB/cloud backup extraction | SHA-256 hash chain (`prevHash` / `eventHash`), HMAC-SHA256 / Ed25519 envelope signatures, signed checkpoints, `IntegrityValidator`, `android:allowBackup="false"` |
| **Wi-Fi LAN & BLE Mesh** | Eavesdropping, MITM peer spoofing, frame corruption, gzip bombs, reflection & session DoS | Ed25519-signed QR pairing offers, X25519 ECDH + HKDF, paired bearer tokens (constant-time comparison), AES-256-GCM E2EE with bound AAD, BLE direction-bound AEAD tags, CRC-16-CCITT, `BleProtocolLimits` |
| **SMARTIS Local Host** | Unauthenticated LAN requests, prompt injection via LLM output, replay of stale proposals, oversized payloads | Fail-closed `401 Unauthorized` on all `/v1/*` routes, strict 15-intent CP1 allowlist, signed proposals with TTL + mandatory live dry-run revalidation + optional distinct approver, `maxBodyBytes` / `maxSmartisBodyBytes` caps |
| **Mobile POS & Enterprise Staff** | Off-site/unauthorized checkout, excessive cashier discounts, silent inventory drift, spoofed GPS or stale telemetry | Contextual RBAC (`ContextAccessPolicy`), Wi-Fi SSID allowlist + grace timer, WGS-84 Haversine GPS geofence + accuracy ceiling, signed supervisor overrides, atomic `sale_completed` stock linkage |

---

## Cryptographic Invariants

| Mechanism | Implementation | File Reference |
| :--- | :--- | :--- |
| **Canonical Serialization** | Deterministic lexicographically sorted JSON (`CanonicalJson.encode`) prior to every hash/signature | [`packages/inventory_core/lib/src/contracts/crypto.dart`](./packages/inventory_core/lib/src/contracts/crypto.dart) |
| **Event Hash Chain** | SHA-256 over canonical envelope anchored at `HashChainConstants.genesisHash`; verified sequentially by `IntegrityValidator` | [`packages/inventory_core/lib/src/application/integrity.dart`](./packages/inventory_core/lib/src/application/integrity.dart) |
| **Envelope & Proposal Signatures** | `ed25519` or `hmac-sha256` (`EnvelopeSignature`) with key ID binding | [`packages/inventory_core/lib/src/contracts/event_envelope.dart`](./packages/inventory_core/lib/src/contracts/event_envelope.dart) |
| **Collision-Resistant Receipts** | Length-prefixed `SHA-256("v1|d:<len>:<deviceId>|k:<len>:<idempotencyKey>")` preventing cross-device collisions | [`packages/inventory_core/lib/src/contracts/crypto.dart`](./packages/inventory_core/lib/src/contracts/crypto.dart) |
| **Constant-Time Verification** | Constant-time byte comparison (`constantTimeEquals` / `constantTimeBytesEquals`) for MACs and bearer tokens | [`packages/inventory_sync/lib/src/security/pairing_and_e2ee.dart`](./packages/inventory_sync/lib/src/security/pairing_and_e2ee.dart) |
| **Device Identity & QR Pairing** | Long-term Ed25519 `DeviceIdentity` signing ephemeral 32-byte X25519 public key + nonce + expiry in `inventoryos://pair` | [`packages/inventory_sync/lib/src/security/pairing_and_e2ee.dart`](./packages/inventory_sync/lib/src/security/pairing_and_e2ee.dart) |
| **Per-Space E2EE** | AES-256-GCM (32-byte key, 12-byte random nonce, 16-byte MAC) with AAD binding `spaceId` and `eventId` | [`packages/inventory_sync/lib/src/security/pairing_and_e2ee.dart`](./packages/inventory_sync/lib/src/security/pairing_and_e2ee.dart) |
| **HLC Drift Protection** | Rejects remote HLC physical timestamps more than `60,000 ms` ahead of local wall clock (`HLC_DRIFT_EXCEEDED`) | [`packages/inventory_core/lib/src/contracts/hlc.dart`](./packages/inventory_core/lib/src/contracts/hlc.dart) |
| **Tamper-Evident Audit Export** | `inventoryos-audit-export-v1` bundles include `headHash`, `contentSha256`, per-line `lineHashes`, and signed manifest | [`packages/inventory_enterprise/lib/src/enterprise/audit_exporter.dart`](./packages/inventory_enterprise/lib/src/enterprise/audit_exporter.dart) |

---

## Context-Aware Access Control

Enterprise POS and warehouse operations can attach a `ContextAccessPolicy` evaluated by `AccessPolicyEvaluator` ([`packages/inventory_enterprise/lib/src/access/context_access_policy.dart`](./packages/inventory_enterprise/lib/src/access/context_access_policy.dart)):

1. **RBAC Enforcement**: Every domain command checks role permissions in `inventory_core`; suspended users and revoked devices are denied immediately.
2. **Wi-Fi SSID Allowlist & Grace Window**: Restricts sensitive actions to approved facility SSIDs while permitting a bounded offline grace duration during brief AP roaming. Violations fail closed with `WIFI_SSID_DENIED` or `WIFI_GRACE_EXPIRED`.
3. **WGS-84 Haversine GPS Geofencing**: Computes exact spherical Haversine distance against configured `GeofenceZone` perimeters (`lat`, `lon`, `radiusMeters`) and enforces a strict `maxAccuracyMeters` ceiling (default `50.0 m`) so coarse cell-tower or degraded fixes cannot bypass the perimeter (`GEOFENCE_VIOLATION`).
4. **Telemetry Freshness**: Rejects outdated `DeviceContextSnapshot` readings (`STALE_CONTEXT_SNAPSHOT`) to prevent replaying an old in-store location snapshot after leaving the premises.

---

## SMARTIS AI Execution Safeguards

- **Zero Autonomous Mutations**: Neither the local Qwen3-4B LLM bridge nor the deterministic CP1 interpreter can write directly to SQLite.
- **Strict Protocol Allowlist**: Output is constrained to the 15 intents declared in [`contracts/smartis-cp1.json`](./contracts/smartis-cp1.json); reasoning tags (`<think>...</think>`) are stripped and malformed output degrades cleanly to `invalid`/`unsupported`.
- **Signed Proposal Lifecycle**: Every actionable draft becomes a `SignedProposal` with `payloadHash`, `signature`, `expiresAt`, and mandatory `requireDryRunRevalidation: true`. High-risk roles can enable `requireDistinctApprover: true` for four-eyes approval.

---

## BLE & LAN DoS Hardening

- **BLE Protocol Bounds (`BleProtocolLimits`)**: Caps frame size (`20..512 B`), `maxFramesPerMessage = 4096`, `maxPayloadBytes = 256 KiB`, `maxDecompressedBytes = 512 KiB` (preventing gzip decompression bombs), `maxConcurrentSessions = 16`, `maxRetransmitRounds = 8`, and `sessionTimeout = 15 s`.
- **HTTP Body Bounds (`SmartisHostServer`)**: Enforces `maxBodyBytes = 16 MiB` for sync/media and `maxSmartisBodyBytes = 64 KiB` for SMARTIS command payloads.
- **Fail-Closed Auth**: Only `GET /health` is unauthenticated; `/v1/host/status`, `/v1/sync/*`, and `/v1/smartis/*` return `401 Unauthorized` without a valid paired token.

---

## Android Manifest & Transport Security

Review [`apps/mobile_app/android/app/src/main/AndroidManifest.xml`](./apps/mobile_app/android/app/src/main/AndroidManifest.xml):

- **`android:allowBackup="false"`**: Explicitly disables Android Auto Backup and unencrypted ADB backup extraction so local SQLite event logs, paired peer bearer tokens, and per-space AES-256-GCM keys cannot be exfiltrated off-device.
- **`android:usesCleartextTraffic="true"` (Scoped Local-First LAN Justification)**: Intentionally enabled **solely** for local-first RFC1918 LAN HTTP/WebSocket `SyncV1` traffic with `smartis_host` and peer LAN nodes, where ad-hoc private IP addresses cannot obtain public CA-signed TLS certificates. Confidentiality, peer identity, and tamper resistance are enforced at the application/protocol layer via Ed25519-signed QR pairing, X25519 key agreement, paired bearer tokens, AES-256-GCM per-space E2EE, and signed hash-chained event envelopes.
- **Least-Privilege Permissions & Optional Hardware**: Legacy Bluetooth permissions (`BLUETOOTH`, `BLUETOOTH_ADMIN`) are capped with `android:maxSdkVersion="30"`; Android 12+ uses `BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`, and `BLUETOOTH_ADVERTISE`. Camera, BLE, and NFC hardware features are marked `android:required="false"` so devices without a specific sensor can still operate.

---

## Repository & Release Hygiene

`.gitignore` strictly excludes runtime databases (`*.sqlite*`, `*.db`), environment files (`.env*`), local build configs (`local.properties`), GGUF model weights (`*.gguf`), compiled binaries (`*.exe`, `*.apk`, `*.aab`), and release signing credentials (`*.jks`, `*.keystore`, `*.pem`, `*.key`, `key.properties`). Production Android builds must supply release signing keys via an untracked local `key.properties` or CI secrets store — never commit keystores or signing credentials.

---

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues.

1. Use **GitHub Private Vulnerability Reporting** (Security &rarr; Advisories &rarr; Report a vulnerability) on this repository if enabled, or contact the repository maintainers privately with the subject `[InventoryOS Security] <short summary>`.
2. Include the affected package/file, reproduction steps or failing test case, threat impact, and any suggested mitigation.
3. We aim to acknowledge reports within **72 hours**, confirm severity and remediation timeline within **7 days**, and coordinate disclosure once a verified fix is released.
