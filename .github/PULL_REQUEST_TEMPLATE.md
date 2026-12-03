## Summary

Briefly explain what this PR changes and why.

## Layer & Contract Scope

- [ ] `contracts/` (Draft 2020-12 JSON Schemas updated if wire payloads changed)
- [ ] `packages/inventory_core`
- [ ] `packages/inventory_storage`
- [ ] `packages/inventory_sync`
- [ ] `packages/inventory_enterprise`
- [ ] `apps/local_host`
- [ ] `apps/mobile_app`
- [ ] Docs / CI (`.github/`, `*.md`, `docs/assets/`)

## Verification

Describe the commands executed and observed results:

- [ ] `dart analyze --fatal-infos` & `dart test -r expanded` pass on all affected pure-Dart packages
- [ ] `flutter analyze` & `flutter test -r expanded` pass on `apps/mobile_app`
- [ ] Zero `package:flutter/` imports in `packages/` and `apps/local_host/`

## Security & Hygiene Checklist

- [ ] No shadow databases introduced (all mutations flow through append-only `EventEnvelope` log)
- [ ] Cryptographic, pairing, RBAC, geofence, and SMARTIS proposal gates preserve fail-closed behavior
- [ ] Zero secrets, keystores, `.sqlite`/`.db` files, `.env` files, or machine-specific paths committed
- [ ] Any new Markdown documentation contains zero ASCII box diagrams and zero deprecated GitHub dark/light URL hash fragments
