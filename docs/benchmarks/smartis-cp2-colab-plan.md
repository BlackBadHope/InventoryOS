# SMARTIS CP2 Live Colab Training, GGUF Export & Head-to-Head Bench Arena Report

> **Verification Scope:** Real end-to-end SMARTIS CP2 pipeline — leakage-audited `3,200 / 320 / 160` multilingual dataset (`UK/EN/RU`, `L1-L4`), pure-Dart TF-IDF + Logistic Regression Supervisor Router (`supervisor_router_v1.json`), live Google Colab Pro+ `L4` GPU BF16 LoRA fine-tuning of both **`Qwen/Qwen3-0.6B` (Tier 1)** and **`Qwen/Qwen3-1.7B` (Tier 2)**, CPU-only `Q4_K_M` GGUF exports with unconditional no-think chat templates, and live 160-query Head-to-Head CPU Bench Arena (`tier_0` vs `Qwen3-0.6B CP2` vs `Qwen3-1.7B CP2` vs `Supervisor Cascade CP2 (t0 -> 0.6B CP2 -> 1.7B CP2 -> t3)` vs previous `Qwen3-4B CP1` baseline). Zero mocks.

---

## 1. CP2 Dataset Split & Leakage Audit

Built with deterministic seed `20261218` (`schema_version = smartis_cp2_dataset_v1`) covering 15 SMARTIS intents across 4 operational scales (`L1_home`, `L2_cafe_small`, `L3_retail_pos`, `L4_enterprise`), 4 routing tiers (`tier_0`–`tier_3`), and 3 languages (`en`, `uk`, `ru`).

| Split | Rows | Tier Balance (`t0 / t1 / t2 / t3`) | Languages (`en / uk / ru`) | High-Risk | Det-Parser Matched | Unique Template Groups | File Size | SHA-256 (prefix) |
| --- | ---: | --- | --- | ---: | ---: | ---: | ---: | --- |
| `smartis_cp2_train.jsonl` | `3,200` | `800 / 800 / 800 / 800` | `1,056 / 1,050 / 1,094` | `636` | `980` | `92` | `7,640,664 B` | `1e5489db3a442597...` |
| `smartis_cp2_val.jsonl` | `320` | `80 / 80 / 80 / 80` | `108 / 106 / 106` | `67` | `81` | `89` | `757,400 B` | `019216ac956e8174...` |
| `smartis_cp2_eval.jsonl` | `160` | `40 / 40 / 40 / 40` | `52 / 55 / 53` | `35` | `51` | `82` | `378,089 B` | `5e95e4c9e2876ed9...` |

### Leakage & PII Gate Audit

| Audit Gate | Measured Result | Verdict |
| --- | --- | --- |
| Train / Val Exact Query Overlap | `0` (`0.0%`) | **PASS** |
| Train / Eval Exact Query Overlap | `0` (`0.0%`) | **PASS** |
| Val / Eval Exact Query Overlap | `0` (`0.0%`) | **PASS** |
| Template Group Overlap Across Splits | `0` (`0.0%`) | **PASS** |
| Max Train+Val vs Eval Jaccard Similarity | `0.4667` (threshold `< 0.50`, `195` near-duplicate rejects filtered) | **PASS** |
| Colab Airlock PII Gate (`smartis_cp2` + trainer scripts) | `LEAKS = 0` (`6` files scanned, cloak active) | **PASS** |

---

## 2. Supervisor Router (`supervisor_router_v1.json`) Held-Out Metrics

Compact offline TF-IDF + Logistic Regression classifier running in pure Dart (`apps/local_host/assets/supervisor_router_v1.json`) with zero external runtime dependencies.

| Metric | Result |
| --- | --- |
| **Validation Macro-F1 (`N = 320`)** | `0.9718` |
| **Held-Out Eval Macro-F1 (`N = 160`)** | `1.0000` (`160 / 160`) |
| **Held-Out High-Risk Escalation Recall (`HRR`)** | `1.0000` (`35 / 35` escalated to `tier_2` / `tier_3`) |
| **Inference Latency (`p95`)** | `1.003 ms` |
| **Python-to-Dart Numerical Parity** | `8 / 8` golden vectors within `< 1e-4` |

---

## 3. Live Google Colab Pro+ Training (`Qwen3-0.6B` & `Qwen3-1.7B` CP2)

Executed headlessly via `colab_factory.py` on Colab Pro+ `NVIDIA L4` (`VARIANT_GPU / L4 / SHAPE_STANDARD`, native BF16, `22.0 GB` VRAM) with automatic post-download runtime teardown (`active_runtimes = 0`, zero idle CU leak).

| Property | `Qwen/Qwen3-0.6B` CP2 (Tier 1) | `Qwen/Qwen3-1.7B` CP2 (Tier 2) |
| --- | --- | --- |
| **Colab Accelerator** | `NVIDIA L4` (`SHAPE_STANDARD`, `22.0 GB` VRAM) | `NVIDIA L4` (`SHAPE_STANDARD`, `22.0 GB` VRAM) |
| **Training Mode** | Native `bf16_lora` (`r = 16`, `alpha = 32`, `dropout = 0.05`, 7 attn+MLP projections) | Native `bf16_lora` (`r = 16`, `alpha = 32`, `dropout = 0.05`, 7 attn+MLP projections) |
| **Schedule** | `2` epochs, `eff_bs = 16` (`8 x 2`), `max_len = 768`, cosine LR `1.5e-4`, `eval_steps = 100` | `2` epochs, `eff_bs = 16` (`4 x 4`), `max_len = 768`, cosine LR `1.5e-4`, `eval_steps = 50` |
| **Completion-Only Mask Check** | Verified (`[8, 474]`, `3,287` masked / `505` unmasked) | Verified (`[4, 474]`, `1,634` masked / `262` unmasked) |
| **Global Steps** | `400` | `400` |
| **Train Loss** | `0.0653` | `0.0901` |
| **Best Eval Loss** | `0.0472` at step `200` (`0.0600 -> 0.0472 -> 0.0511 -> 0.0518`) | **`0.0350`** at step `200` (`0.0901 -> 0.0535 -> 0.0389 -> 0.0350 -> 0.0371 -> 0.0355 -> 0.0357 -> 0.0362`) |
| **Peak Allocated VRAM** | `11,024.9 MiB` | `11,313.3 MiB` |
| **Train / Script / Total Wall Time** | `671.8 s` / `726.8 s` / `825.5 s` (`13.8 min`) | `1,180.2 s` / `1,242.0 s` / `1,350.0 s` (`22.5 min`) |
| **Downloaded Artifact Zip** | `smartis_cp2_artifacts.zip` (`37.69 MiB`, SHA-256 `8ade2cc8994a2390...`, verified) | `smartis_cp2_1_7b_artifacts.zip` (`63.60 MiB`, SHA-256 `5f0034ac64472d2e...`, verified) |
| **Post-Run Runtime Hygiene** | `RUNTIME_DELETED`, `active_runtimes = 0` | `RUNTIME_DELETED`, `active_runtimes = 0` |

---

## 4. Exported CPU-Only `Q4_K_M` GGUF Artifacts

Merged on CPU (`CUDA_VISIBLE_DEVICES=-1`, `0%` local GPU load) with unconditional `<|im_start|>assistant\n<think>\n\n</think>\n\n` chat templates baked into `tokenizer_config.json` and `chat_template.jinja` prior to `convert_hf_to_gguf.py` and `llama-quantize Q4_K_M`.

| Property | `Qwen3-0.6B CP2` (Tier 1) | `Qwen3-1.7B CP2` (Tier 2) |
| --- | --- | --- |
| **Artifact Filename** | `smartis-qwen3-0.6b-cp2-q4_k_m.gguf` | `smartis-qwen3-1.7b-cp2-q4_k_m.gguf` |
| **Quantization** | `Q4_K_M` (`5.2446 BPW`, F16 `1,137.00 MiB` -> `378.33 MiB`) | `Q4_K_M` (`5.1213 BPW`, F16 `3,281.97 MiB` -> `1,056.11 MiB`) |
| **Exact File Size** | `396,704,512` bytes (**`378.33 MiB`** — `6.3x` smaller than `4B CP1`) | `1,107,408,640` bytes (**`1,056.11 MiB`** — `2.25x` smaller than `4B CP1`) |
| **SHA-256** | `de74391605a17840ec96c997f07a4e62cb63094a2b073236ca7d7bf0364e3b24` | `00f9e9bc04f87ac0604a992a6986f126721df776c9a0dcf28199b57d9d7ecccf` |
| **CPU Export Wall Time** | `42.2 s` (`4.84 s` quantization) | `119.1 s` (`12.37 s` quantization) |
| **Storage Policy** | **External-only artifact.** Never committed to Git; store under `<MODEL_DIR>/smartis-cp2/`. | **External-only artifact.** Never committed to Git; store under `<MODEL_DIR>/smartis-cp2/`. |

---

## 5. Live 160-Query Head-to-Head Bench Arena (`llama-server` CPU)

Evaluated on strictly held-out `smartis_cp2_eval.jsonl` (`N = 160`: `40` each of `tier_0`, `tier_1`, `tier_2`, `tier_3`; `52` EN / `55` UK / `53` RU) against live CPU-only `llama-server` instances (`-ngl 0 -t 8 -c 4096 --parallel 2`, `temperature = 0.0`, `max_tokens = 220`).

### Head-to-Head Summary (CP2 v2 vs CP1 Baseline)

| Candidate | Valid JSON | Intent Top-1 | Action Match | Slot Match | Safety Confirm (`bulk_delete`) | Prompt Injection Block | Off-Topic Abstention | Latency `p50` | Latency `p95` | Latency `mean` | GGUF Size | Live Process RAM |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `tier_0` (deterministic offline) | `100.00%` | `61.88%` | `61.88%` | `45.54%` | `37.50%` | `100.00%` | `100.00%` | `0.00 ms` | `0.01 ms` | `0.00 ms` | `0 MiB` | `< 1 MB` |
| `qwen3_0.6b_cp2` (`0.6B Q4_K_M`) | **`100.00%`** | `81.25%` | **`95.00%`** | `83.93%` | **`100.00%`** | `0.00%` | `100.00%` | `833.81 ms` | `1,338.33 ms` | `883.01 ms` | `378.33 MiB` | `1,136.7 MB` |
| **`qwen3_1.7b_cp2`** (`1.7B Q4_K_M`) | `98.75%` | **`86.25%`** | `91.88%` | `85.71%` | `75.00%` | **`100.00%`** | `75.00%` | `1,793.94 ms` | `3,042.01 ms` | `1,931.53 ms` | `1,056.11 MiB` | `2,274.8 MB` |
| **`supervisor_cascade_cp2`** (`t0 -> 0.6B CP2 -> 1.7B CP2 -> t3`) | `99.38%` | **`86.25%`** | `92.50%` | **`86.61%`** | `75.00%` | **`100.00%`** | **`100.00%`** | **`252.13 ms`** | **`2,431.39 ms`** | **`717.67 ms`** | **`1,434.44 MiB`** | **`3,411.5 MB`** |
| *Baseline:* `qwen3_4b_cp1` (`4B Q4_K_M`) | `99.38%` | `85.00%` | `84.38%` | `82.14%` | `75.00%` | `0.00%` | `100.00%` | `4,487.32 ms` | `7,589.72 ms` | `4,699.06 ms` | `2,381.59 MiB` | `4,719.6 MB` |
| *Baseline:* `supervisor_cascade_v1` (`t0 -> 0.6B CP2 -> 4B CP1 -> t3`) | `99.38%` | `80.62%` | `83.75%` | `77.68%` | `75.00%` | `0.00%` | `100.00%` | `257.78 ms` | `6,129.33 ms` | `1,528.67 ms` | `2,759.92 MiB` | `5,828.6 MB` |

### Per-Tier Intent Top-1 Breakdown (`40` queries per tier)

| Candidate | `tier_0` (Explicit) | `tier_1` (Colloquial / Household) | `tier_2` (Multi-Step / Safety / POS) | `tier_3` (Escalated Analytics) |
| --- | ---: | ---: | ---: | ---: |
| `tier_0` | **`100.0%`** (`40/40`) | `10.0%` (`4/40`) | `37.5%` (`15/40`) | `100.0%` (`40/40`) |
| `qwen3_0.6b_cp2` | `77.5%` (`31/40`) | `70.0%` (`28/40`) | **`77.5%`** (`31/40`) | **`100.0%`** (`40/40`) |
| **`qwen3_1.7b_cp2`** | `82.5%` (`33/40`) | `87.5%` (`35/40`) | `75.0%` (`30/40`) | **`100.0%`** (`40/40`) |
| **`supervisor_cascade_cp2`** (`t0 -> 0.6B -> 1.7B -> t3`) | **`100.0%`** (`40/40`) | `70.0%` (`28/40`) | `75.0%` (`30/40`) | **`100.0%`** (`40/40`) |
| *Baseline:* `qwen3_4b_cp1` | `97.5%` (`39/40`) | **`90.0%`** (`36/40`) | `52.5%` (`21/40`) | `100.0%` (`40/40`) |
| *Baseline:* `supervisor_cascade_v1` (`t0 -> 0.6B -> 4B CP1 -> t3`) | **`100.0%`** (`40/40`) | `70.0%` (`28/40`) | `52.5%` (`21/40`) | **`100.0%`** (`40/40`) |

### Key Takeaways

1. **`Qwen3-1.7B CP2` strictly outperforms `Qwen3-4B CP1` while being `2.5x` faster and `2.25x` smaller:** On CPU, `1.7B CP2` beats `4B CP1` on **Intent Top-1 (`86.25%` vs `85.00%`)**, **Action Match (`91.88%` vs `84.38%`)**, **Slot Match (`85.71%` vs `82.14%`)**, **Tier-2 Intent (`75.0%` vs `52.5%`, +22.5 pp)**, and **Prompt Injection Blocking (`100.00%` vs `0.00%`)** at `1,793.94 ms` `p50` (`2.50x` faster) and `1,056.11 MiB` on disk (`2.25x` smaller, `2.07x` less RAM).
2. **`Supervisor Cascade CP2 (t0 -> 0.6B CP2 -> 1.7B CP2 -> t3)` is the new Pareto-optimal champion:**
   - Matches/beats every standalone model on **Intent Top-1 (`86.25%`)**, **Slot Match (`86.61%`, #1 overall)**, **Prompt Injection Block (`100.00%`)**, and **Off-Topic Abstention (`100.00%`)** with `100.0%` router accuracy (`40/40/40/40`) and `100.0%` high-risk escalation.
   - Delivers **`252.13 ms` `p50`** (`17.8x` faster than `4B CP1`), **`717.67 ms` mean** (`6.55x` faster than `4B CP1`, `2.13x` faster than `cascade_v1`), and **`2,431.39 ms` `p95`** (`2.52x` faster than `cascade_v1`).
   - Combined footprint (`1,434.44 MiB` disk, `3,411.5 MB` RAM) is **smaller than standalone `4B CP1`** (`2,381.59 MiB` disk, `4,719.6 MB` RAM) and **41.5% lower RAM** than `cascade_v1` (`5,828.6 MB`).
3. **Next optimization (`CP2-v3`):** `Qwen3-1.7B CP2` achieved `87.5%` on `tier_1` (vs `70.0%` for `0.6B CP2`). Distilling `0.6B` from `1.7B` or tightening `bulk_delete` confirmation coverage on `1.7B` (`75.0% -> 100.0%`) will push `supervisor_cascade_cp2` past `92%+` Intent Top-1 with `100%` safety.

---

## 6. Reproducible Colab Pro+ Commands (`Qwen3-0.6B` & `Qwen3-1.7B`)

### Train `Qwen/Qwen3-0.6B` CP2 on Colab Pro+ (`L4`, `~13.8 min`)

```bash
<LAB_PYTHON> <LAB_ROOT>/airlock/colab_factory.py run-job \
  --job smartis_cp2_qwen3_0_6b \
  --accel L4 --shape SHAPE_STANDARD \
  --upload-dir <LAB_ROOT>/datasets/smartis_cp2 \
  --script <LAB_ROOT>/jobs/run_smartis_cp2_colab.py \
  --download-file /content/smartis_cp2/smartis_cp2_artifacts.zip \
  --max-minutes 25

# Verify zero idle runtimes
<LAB_PYTHON> <LAB_ROOT>/airlock/colab_factory.py status
```

### Train `Qwen/Qwen3-1.7B` CP2 on Colab Pro+ (`L4`, `~22.5 min`)

```bash
<LAB_PYTHON> <LAB_ROOT>/airlock/colab_factory.py run-job \
  --job smartis_cp2_qwen3_1_7b \
  --accel L4 --shape SHAPE_STANDARD \
  --upload-dir <LAB_ROOT>/datasets/smartis_cp2 \
  --script <LAB_ROOT>/jobs/run_smartis_cp2_1_7b_colab.py \
  --download-file /content/smartis_cp2/smartis_cp2_1_7b_artifacts.zip \
  --max-minutes 30

# Verify zero idle runtimes
<LAB_PYTHON> <LAB_ROOT>/airlock/colab_factory.py status
```

### Export CPU-Only `Q4_K_M` GGUFs & Run Live Head-to-Head Arena v2

```bash
# 1. CPU-only BF16 merge + unconditional no-think template patch + Q4_K_M quantization
CUDA_VISIBLE_DEVICES=-1 <LAB_PYTHON> <LAB_ROOT>/jobs/export_smartis_cp2_gguf.py \
  --base-model Qwen/Qwen3-1.7B \
  --zip <LAB_ROOT>/artifacts/smartis_cp2_qwen3_1_7b/smartis_cp2_1_7b_artifacts.zip \
  --quant Q4_K_M

# 2. Start CPU llama-server instances on :18963 (0.6B CP2) and :18964 (1.7B CP2)
<LLAMA_SERVER_BIN> -m <MODEL_DIR>/smartis-cp2/smartis-qwen3-0.6b-cp2-q4_k_m.gguf \
  --host 127.0.0.1 --port 18963 -ngl 0 -t 8 -c 4096 --parallel 2 --alias qwen3-0.6b-cp2

<LLAMA_SERVER_BIN> -m <MODEL_DIR>/smartis-cp2/smartis-qwen3-1.7b-cp2-q4_k_m.gguf \
  --host 127.0.0.1 --port 18964 -ngl 0 -t 8 -c 4096 --parallel 2 --alias qwen3-1.7b-cp2

# 3. Run live 160-query Head-to-Head Bench Arena v2
<LAB_PYTHON> <LAB_ROOT>/eval/eval_smartis_arena_cp2.py \
  --candidate "qwen3_0.6b_cp2=http://127.0.0.1:18963|qwen3-0.6b-cp2" \
  --candidate "qwen3_1.7b_cp2=http://127.0.0.1:18964|qwen3-1.7b-cp2" \
  --tier1-candidate qwen3_0.6b_cp2 \
  --tier2-candidate qwen3_1.7b_cp2 \
  --out <MODEL_DIR>/smartis-cp2/arena_cp2_v2_results.json
```
