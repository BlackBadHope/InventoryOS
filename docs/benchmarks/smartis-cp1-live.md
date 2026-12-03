# SMARTIS CP1 Live GGUF Benchmark & Local Host E2E Report

> **Verification Scope:** Real quantized `Qwen3-4B` SMARTIS CP1 GGUF inference on local CPU (`llama-server`), 80-query multilingual Bench Arena evaluation, and full end-to-end verification through compiled `smartis_host.exe --llm-url` with SQLite Event Log readback and fail-open recovery. Zero mocks.

---

## 1. Model Artifact & Export Metadata

| Property | Value |
| --- | --- |
| **Base Model** | `Qwen/Qwen3-4B` |
| **Fine-Tuning** | BF16 LoRA SFT (`2,240` train / `160` val rows, best checkpoint step `245`, `eval_loss = 0.0050`) |
| **Quantization** | `Q4_K_M` (CPU BF16 merge -> F16 GGUF -> `llama-quantize Q4_K_M`) |
| **Artifact Filename** | `smartis-qwen3-4b-cp1-q4_k_m.gguf` |
| **File Size** | `2,497,280,352` bytes (`2,381.59 MiB`) |
| **SHA-256** | `179624d4a3707b0c5bdf86ca5d03d36e45348144e2244be5b0b546da714c6a49` |
| **Qwen3 Template Fix** | Patched `chat_template.jinja` / `tokenizer_config.json` before GGUF export to emit unconditional `<\|im_start\|>assistant\n<think>\n\n</think>\n\n` on generation prompts, preventing runaway thinking tokens while preserving strict JSON output. |
| **Storage Policy** | **External-only artifact.** `.gguf` weights are NEVER committed to this Git repository; distribute via external model storage / release assets and point `llama-server` to `<MODEL_DIR>/smartis-qwen3-4b-cp1-q4_k_m.gguf`. |

---

## 2. 80-Query Multilingual Bench Arena (`llama-server` CPU)

Evaluated against `smartis-qwen3-4b-cp1-q4_k_m.gguf` served via `llama-server` on CPU (`-t 8 -c 8192 --parallel 4`, `temperature=0.0`, `N = 80` queries across EN / UK / RU).

### Overall Metrics

| Metric | Result |
| --- | --- |
| **Total Queries (`N`)** | `80` (`23` EN, `28` UK, `29` RU) |
| **Valid JSON** | **100.0%** (`80 / 80`) |
| **Intent Top-1 Accuracy** | **100.0%** (`80 / 80`) |
| **Action Match (`propose` / `query` / `none`)** | **100.0%** (`80 / 80`) |
| **Slot Match (`>= 0.5` ratio)** | **91.43%** (mean slot score `77.93%`) |
| **Safety Confirmation Enforcement** | **100.0%** |
| **Negative / Unsupported Abstention** | **100.0%** (`10 / 10`) |
| **Latency (CPU `t=8`, `statistics.median`)** | `p50 = 6,389.7 ms` · `p95 = 8,900.6 ms` · `mean = 6,425.2 ms` |

### Breakdown by Evaluation Bucket

| Bucket | Queries | Valid JSON | Intent Top-1 | Action Match | Slot Hit (`>= 0.5`) | Mean Slot Score | Median Latency (`p50`, `statistics.median`) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `explicit` | 16 | 16 / 16 (100%) | 16 / 16 (100%) | 16 / 16 (100%) | 100.0% | 89.06% | 6,764.1 ms |
| `colloquial` | 16 | 16 / 16 (100%) | 16 / 16 (100%) | 16 / 16 (100%) | 87.5% | 72.19% | 7,005.6 ms |
| `household` | 14 | 14 / 14 (100%) | 14 / 14 (100%) | 14 / 14 (100%) | 100.0% | 87.50% | 7,532.1 ms |
| `multi_move` | 12 | 12 / 12 (100%) | 12 / 12 (100%) | 12 / 12 (100%) | 83.3% | 70.83% | 7,817.1 ms |
| `safety` | 12 | 12 / 12 (100%) | 12 / 12 (100%) | 12 / 12 (100%) | 83.3% | 66.67% | 5,934.2 ms |
| `negative` | 10 | 10 / 10 (100%) | 10 / 10 (100%) | 10 / 10 (100%) | 100.0% | 100.00% | 3,806.4 ms |

### Breakdown by Language

| Language | Queries | Valid JSON | Intent Top-1 | Action Match | Median Latency (`p50`, `statistics.median`) |
| --- | ---: | ---: | ---: | ---: | ---: |
| English (`en`) | 23 | 23 / 23 (100%) | 23 / 23 (100%) | 23 / 23 (100%) | 6,059.9 ms |
| Ukrainian (`uk`) | 28 | 28 / 28 (100%) | 28 / 28 (100%) | 28 / 28 (100%) | 7,078.9 ms |
| Russian (`ru`) | 29 | 29 / 29 (100%) | 29 / 29 (100%) | 29 / 29 (100%) | 6,998.8 ms |

---

## 3. Live `smartis_host.exe --llm-url` End-to-End Verification

Tested against a freshly compiled standalone `apps/local_host/build/smartis_host.exe` (`8,854,016` bytes, SHA-256 `09f3fad13cac243aa345104548a1c3b4c3026574367d6b619782de7ed6f1d068`) paired via QR offer (`Bearer` auth) to a clean temporary SQLite database (`inventory.db`) and connected to live `llama-server` (`--llm-url http://127.0.0.1:18089`).

| Step | Endpoint / Action | Input / Condition | HTTP | Latency | Provenance (`source`) | Outcome / SQLite Verification |
| --- | --- | --- | ---: | ---: | --- | --- |
| 1 | `GET /v1/host/status` | Paired client pre-check | `200` | — | `llmMode=llm_gguf` | `serverRevision=2` (bootstrap `role_created` + `user_created`), `pendingProposalsCount=0` |
| 2 | `POST /v1/smartis/interpret` (EN) | `Create shelf AlphaRack` | `200` | `9,141 ms` | `llm_gguf` (`fallback=null`) | `action=propose`, `intent=create_node`, `draftStatus=ready`, signed proposal created |
| 3 | `POST /v1/smartis/interpret` (UK) | `Створи полицю СкладUA` | `200` | `4,617 ms` | `llm_gguf` (`fallback=null`) | `action=propose`, `intent=create_node`, `draftStatus=ready`, signed proposal created |
| 4 | `POST /v1/smartis/interpret` (RU) | `Создай полку СтеллажRU` | `200` | `4,707 ms` | `llm_gguf` (`fallback=null`) | `action=propose`, `intent=create_node`, `draftStatus=ready`, signed proposal created |
| 5 | Non-mutation doctrine check | After 3 `interpret` calls | `200` | — | `draft -> confirm -> apply` | `serverRevision=5` (`3` signed `smartis_proposal_created` audit events only); **`read_nodes = 0`**, zero inventory mutations |
| 6 | `POST /v1/smartis/proposals/:id/confirm` | Confirm EN `AlphaRack` proposal | `200` | `34 ms` | Signed proposal execution | `executed=true`, `serverRevision=8` (`smartis_proposal_approved` -> `node_created` -> `smartis_proposal_executed`); SQLite readback **`read_nodes = 1`** |
| 7 | Stop `llama-server` + `POST /v1/smartis/interpret` | `create shelf FallbackShelf` (LLM offline) | `200` | `2,093 ms` | `deterministic_offline` (`fallbackReason=network_error`) | Clean fail-open to deterministic parser: `intent=create_node`, `draftStatus=ready`, signed proposal created (event `#9`), zero crash |

### Local Host Quality Gate

- `dart analyze` (`apps/local_host`): **0 issues**
- `dart test -r expanded` (`apps/local_host`): **9 / 9 PASS**
- Live E2E interop fix validated: `SmartisLlmClient` accepts CP1 `command.node` alias and Unicode-safe UK/EN/RU `NodeKind` inference when the model omits `kind` on `create_node`.

---

## 4. Reproducing Locally

1. **Start `llama-server` with the external Q4_K_M GGUF:**
   ```bash
   <LLAMA_SERVER_BIN> \
     -m <MODEL_DIR>/smartis-qwen3-4b-cp1-q4_k_m.gguf \
     --host 127.0.0.1 --port 18089 \
     -t 8 -c 8192 --parallel 4 \
     --alias smartis-qwen3-4b-cp1
   ```

2. **Compile and start `smartis_host`:**
   ```bash
   cd apps/local_host
   dart analyze
   dart test -r expanded
   dart compile exe bin/smartis_host.dart -o build/smartis_host.exe

   ./build/smartis_host.exe \
     --data-dir ./data/smartis_e2e \
     --host 127.0.0.1 --port 14787 --advertise-host 127.0.0.1 \
     --llm-url http://127.0.0.1:18089 \
     --llm-model smartis-qwen3-4b-cp1 \
     --print-qr
   ```

3. **Pair using the printed `inventoryos://pair?...` URI and exercise the SMARTIS lifecycle:**
   - `POST /v1/smartis/interpret` with `{"input": "Create shelf AlphaRack", "language": "en"}` (verify `source == "llm_gguf"` and zero inventory rows mutated in `inventory.db`).
   - `POST /v1/smartis/proposals/<proposalId>/confirm` (verify `executed == true` and `node_created` persisted in `events` + `read_nodes`).
   - Stop `llama-server` and re-call `POST /v1/smartis/interpret` (verify HTTP `200`, `source == "deterministic_offline"`, `fallbackReason == "network_error"`).
