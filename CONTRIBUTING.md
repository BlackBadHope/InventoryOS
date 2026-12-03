# Contributing to InventoryOS

Thank you for contributing to **InventoryOS**. This repository is structured as a strict, clean-architecture Dart & Flutter monorepo so the core domain, storage, sync, and enterprise commerce engines remain portable, deterministic, and independently testable.

---

## Architectural Layer Rules

Before modifying code, verify that your change respects the dependency direction:

| Package / App | Allowed Internal Dependencies | Forbidden Dependencies |
| :--- | :--- | :--- |
| [`contracts/`](./contracts/) | None (Draft 2020-12 JSON Schemas) | Executable code |
| [`packages/inventory_core`](./packages/inventory_core/) | Pure Dart only (`collection`, `crypto`, `cryptography`, `meta`) | `package:flutter/*`, `dart:io`, SQLite, HTTP/network libraries |
| [`packages/inventory_storage`](./packages/inventory_storage/) | `inventory_core` | `package:flutter/*`, UI state packages |
| [`packages/inventory_sync`](./packages/inventory_sync/) | `inventory_core`, `inventory_storage` | `package:flutter/*` |
| [`packages/inventory_enterprise`](./packages/inventory_enterprise/) | `inventory_core`, `inventory_storage`, `inventory_sync` | `package:flutter/*` |
| [`apps/local_host`](./apps/local_host/) | `inventory_core`, `inventory_storage`, `inventory_sync` | `package:flutter/*` |
| [`apps/mobile_app`](./apps/mobile_app/) | All `packages/*` (`local_host` in `dev_dependencies` for E2E tests) | Direct SQLite bypassing `InventoryEngine` / `EventStore` |

### Domain Invariants

- **Zero Shadow Databases**: Every state change (inventory, POS shifts/sales/refunds, SMARTIS proposals) must be appended as a signed `EventEnvelope` through `InventoryEngine` and projected deterministically.
- **Contract-First Wire Changes**: Any change to event envelopes, `SyncV1`, POS payloads, or SMARTIS CP1 intents must update the corresponding JSON Schema in [`contracts/`](./contracts/) alongside tests.
- **No Unbounded AI Writes**: SMARTIS changes must preserve `intent -> draft -> preview -> confirm -> apply` with mandatory live dry-run revalidation.

---

## Development Setup

### Requirements

- **Dart SDK** `3.11+`
- **Flutter SDK** `3.41+`
- **SQLite3 shared library** (`libsqlite3-dev` on Debian/Ubuntu; pre-installed on macOS; bundled via FFI on Windows)

### Running Static Analysis & Tests

Every pull request must pass analysis with zero issues and 100% test pass rate across all 6 workspace targets:

**macOS / Linux:**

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

Verify layer purity before opening a PR (must return zero matches):

```bash
git grep -n "package:flutter/" packages/ apps/local_host/
```

---

## Documentation & Visual Standards

- **Zero ASCII Architecture Diagrams**: Never commit ASCII box-drawing diagrams or text-art arrows in Markdown documentation. Use theme-adaptive SVGs embedded via `<picture>` with `prefers-color-scheme: dark` and `prefers-color-scheme: light`, or fenced Mermaid blocks for small inline flows.
- **GitHub CSP-Safe SVGs**: Custom SVGs in `docs/assets/` must contain zero `<script>`, zero `@import`, zero external URLs/fonts, and an explicit `viewBox`. Always visually verify both dark and light renders before committing.
- **Zero Deprecated Theme Fragments**: Never use deprecated GitHub URL hash fragments for dark/light image switching; always use `<picture>` with `prefers-color-scheme` media queries.
- **Portability**: Never commit personal usernames, local machine paths, or OS-locked paths into docs, scripts, or tests.

---

## Pull Request & Security Review Checklist

Before requesting review, confirm:

- [ ] All 5 pure-Dart packages pass `dart analyze --fatal-infos` and `dart test -r expanded`.
- [ ] `apps/mobile_app` passes `flutter analyze` and `flutter test -r expanded`.
- [ ] Zero `package:flutter/` imports exist in `packages/` or `apps/local_host/`.
- [ ] New domain/sync/POS features include deterministic unit or real-SQLite E2E tests (no mocked-out crypto or storage invariants).
- [ ] Cryptographic, RBAC, geofence, or pairing changes preserve fail-closed behavior and constant-time comparisons.
- [ ] No secrets, keystores, local `.sqlite`/`.db` files, `.env` files, or build artifacts are staged.
- [ ] Relevant documentation (`README.md`, `ARCHITECTURE.md`, `SECURITY.md`, `CHANGELOG.md`) and JSON Schemas in `contracts/` are updated.
