---
title: 'OpenCode-only installer with a hardware model and engine map'
type: refactor
ticket: ''
created: '2026-12-20'
status: built
baseline_revision: '4ead811ec45efa58a49249357805e6a347544bc3'
route: full
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick]
review_loop_iteration: 0
followup_review_recommended: false
context: ['docs/CODEBASE_MAP.md']
warnings: [oversized]
deferred:
  - summary: >-
      merge-config.js copies the config to .bak on every call, so an unparseable user opencode.json is lost after a second merge in the same run.
    evidence: |-
      read() runs fs.copyFileSync(f, f + '.bak') each call; MODE=opencode starts fresh on a parse failure, then MODE=oc-plugin (ponytail) copies the new file over .bak. Same load() existed at baseline setup.sh:718-721.
    location: >-
      merge-config.js:4-15
    severity: medium
  - summary: >-
      Strata's --plan check reports most fit problems as warnings and exits 0, so the refused-Strata fallback (REQ-06) rarely fires on weak hardware (unverified).
    evidence: |-
      Strata 0.1.85 strata_control/cmd.py fails only on notes with level "error"; settings.py says a choice that does not fit is a warning. The catalog's min_vram/min_ram gate applies first; no machine was found where a row passes the gate and then cannot run. A fix means judging `--plan --output json` warnings.
    location: >-
      setup.sh strata_ok, setup.ps1 Test-Strata
    severity: medium
  - summary: >-
      On Windows the opencode.cmd wrapper may be shadowed when npm's global folder is on the Machine PATH, for example with nvm-windows (unverified).
    evidence: |-
      Add-UserPath only reorders the user PATH, and Windows puts the Machine PATH before it. Not reproduced: no Windows machine.
    location: >-
      setup.ps1 Add-UserPath
    severity: medium
  - summary: >-
      Single-slot OpenCode and GSD settings are defaults, so a user's own value (for example compaction.background true) wins on every run.
    evidence: |-
      Pre-existing: the same Object.assign defaults are at 4ead811 setup.sh:745, and the json-defaults case in tests/check.sh asserts that user keys win. Enforcing the values would override the user's own explicit choice, so this is a rule decision, not a defect of this change.
    location: >-
      merge-config.js:38
    severity: low
---

<intent-contract>

## Intent

**Problem:** The installer is about 2,100 lines across two ports. It installs Ollama, Claude Code and colibri, benchmarks the model and switches it in a loop, and sizes models with memory formulas. The user's hand-built setup is simpler and about twice as fast: OpenCode talks to llama-swap, which starts llama.cpp or Strata on demand and stops idle models.

**Approach:** Rewrite `setup.sh` and `setup.ps1` so they install only:
- OpenCode;
- llama-swap with an opencode wrapper that starts and stops models automatically;
- llama.cpp, plus Strata where it fits;
- one or more models picked from a shared hardware map (`models.tsv`) that covers 4–64 GB in three categories: GPU only, CPU only, and hybrid;
- the parts that already work and stay: caveman/ponytail, `bmad-init`/`gsd-init`, Context7, and the Cartographer and review-report skills.

## Boundaries & Constraints

**Always:**
- Linux (`setup.sh`) and Windows (`setup.ps1` + `setup.cmd`) behave the same.
- Keep the existing user-facing behaviour of these flags and features:
  - Flags: `--yes`, `--style caveman|ponytail|both|none`, `--workflow bmad|gsd|both`, `--project`, `--context7-key`, `--no-extras`, `--dry-run`, `--simulate RAM,VRAM[,DISK]`.
  - Choices are remembered on rerun.
  - Style removal works exactly as today (`style.conf`/`style.txt`).
- `--model id[,id...]` (several ids allowed) and `--mode gpu|cpu|hybrid` are new, so are flags with no questions.
- The questions are style, workflow and models. The model question accepts several catalog numbers. Enter takes the recommended pair: the first fitting `strong` row plus the first fitting `fast` row. A rerun adds models and never removes them.
- Leave the user's own entries in place:
  - in `llama-swap/config.yaml`, keep every entry the installer did not write;
  - in `opencode.json`, keep every key and provider the installer does not own;
  - never overwrite a `~/.local/bin/opencode` (or `opencode.cmd`) that lacks the installer's marker line. Print how to enable the wrapper instead.
- Models are downloaded at install time, so the first OpenCode request downloads nothing.
- Keep the single-slot OpenCode settings: `compaction.background=false`, `agent.title.disable=true`, and GSD `parallelization:false` with `subagent_timeout` set to the maximum.
- No timeouts on model requests.

**Never:**
- Install or configure Ollama, Claude Code, claude-local, colibri, systemd units, or the VS Code extension.
- Run a benchmark, a speed-switch loop or memory-factor formulas. The fit test is only the `min_vram`/`min_ram`/disk columns plus Strata's own `--plan` check.
- Uninstall or modify anything an earlier version installed (Ollama, Claude plugins, `~/.claude`).
- Commit model files.

## I/O & Edge-Case Matrix

| ID | Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----|----------|--------------|---------------------------|----------------|
| REQ-01 | 8 GB NVIDIA + 31 GB RAM (the user's laptop) | `--simulate 31,8,600 --yes --dry-run`, nvidia | Recommends `qwen4-35b-a3b-compact` (strata, hybrid) + `qwen3.5-9b-q4` (llama.cpp, fully on GPU) | No error expected |
| REQ-02 | No GPU, 16 GB RAM | `--simulate 16,0,200 --dry-run` | Only `cpu` rows are offered; recommends `qwen3.5-9b-cpu` + `granite-4.0-h-tiny` | No error expected |
| REQ-03 | 4 GB device | `--simulate 4,0,50 --dry-run` | Recommends `qwen3.5-2b` + `qwen3.5-0.8b` | Warns that agent work is limited |
| REQ-04 | Nothing fits | `--simulate 2,0,10` | Lists the smallest row as "does not fit" | Dies: "no model fits" |
| REQ-05 | Several models | `--model a,b` then a rerun with `--model c` | `config.yaml` and `opencode.json` list a, b and c | Unknown id: die, list valid ids, exit 2 |
| REQ-06 | Strata refuses | `strata launch --plan` fails for the picked row | Takes the next fitting `strong` row (llama.cpp Qwen4 IQ3_XXS) | Prints Strata's reason |
| REQ-07 | User files present | Own llama-swap entries, own `opencode` wrapper, `opencode.json` with `providers` | Own entries kept byte-for-byte; wrapper untouched | Prints how to enable the wrapper |
| REQ-08 | Low disk | DISK below the row's `size_gb + 3` | Row is shown as `disk` and skipped | No error expected |
| REQ-09 | `--mode cpu` on a GPU machine | `--simulate 32,8,600 --mode cpu --dry-run` | Only `cpu` rows are offered | Bad mode value: exit 2 |

</intent-contract>

## Code Map

- `setup.sh`: rewrite. Keep, trimmed:
  - helpers (`info ok warn die ask ask_yn`), lines 68-121;
  - RAM/VRAM/disk detection, 123-172. Drop the driver hint wall: if `nvidia-smi` fails, warn and treat the machine as CPU;
  - Node via nvm, 476-496;
  - OpenCode install `oc_v2`/`OC_PKG`, 870-891;
  - the style block 893-945, but only the OpenCode branches (`oc:*`);
  - extras for OpenCode, 947-973;
  - the workflow helper heredocs 975-1033 (BMAD tools: `opencode` only; GSD flags: `--opencode` only);
  - verification and summary.
  Delete everything about Ollama, bench, Claude and colibri.
- `setup.ps1`: the same cut as `setup.sh`. Keep the nvidia-smi and registry VRAM detection (lines 129-188), `Install-Winget`, `Update-SessionPath`, and the `.cmd`+`.ps1` helper pattern.
- `models.tsv` (new): the one catalog both scripts read from the script's folder.
- `merge-config.js` (new, moved out of the heredoc): keep the `opencode`, `oc-plugin` and `json-defaults` modes, add a `llama-swap` mode, and drop the `claude` mode. Both scripts call it from the script's folder, which removes the two embedded copies.
- `tests/check.sh`: keep the lint/parse step, the merger tests, and the question and style-removal cuts (keep the marker lines they cut on). Replace the model-memory section with REQ-01..05, 08 and 09.
- `tests/smoke.sh`: keep the helper and OpenCode checks. OpenCode must list the `local/<id>` models.
- `.github/workflows/check.yml`: Windows dry-run expectations become REQ-01/REQ-02.
- `README.md`, `CLAUDE.md`, `docs/CODEBASE_MAP.md`: update.
- Golden examples, read only, do not modify: `~/.config/llama-swap/config.yaml`, `~/.local/bin/opencode`, `~/.local/state/strata/launch/compact-128k.json`.

## Tasks & Acceptance

**Execution:**
- [x] `models.tsv`: write the catalog from Design Notes, verifying each `hf` file through the HF API. Mixing several catalogs is what the user called overthinking; this keeps one.
- [x] `merge-config.js`: extract it from `setup.sh`, add a `llama-swap` mode, drop `claude`. Shared code ends the sh/ps1 drift.
- [x] `setup.sh`: rewrite per the Code Map. Install, in this order:
  - the llama.cpp release asset for the GPU (CUDA for NVIDIA, Vulkan for AMD/Intel, CPU otherwise) into `~/.local/share/ai-coding-setup/llama.cpp`;
  - the llama-swap release binary into `~/.local/bin`;
  - Strata via its official `install.sh`, only when a `strata` row is picked;
  - pre-download the models;
  - write the wrapper and the configs.
- [x] `setup.ps1` and `setup.cmd`: the same, using `.zip` assets and an `opencode.cmd` wrapper.
- [x] `tests/check.sh`, `tests/smoke.sh`, `.github/workflows/check.yml`: cover the I/O matrix.
- [x] `README.md`, `CLAUDE.md`, `docs/CODEBASE_MAP.md`: describe the new flow and the map.

**Acceptance Criteria:**
- WHEN setup finishes, `opencode` shall start llama-swap on 127.0.0.1:8090 if it is not running. llama-swap shall stop an idle model after 1800 s, and the wrapper shall stop the model and llama-swap when the last OpenCode session exits.
- WHEN `opencode models` runs after setup, it shall list one `local/<id>` per installed model, and `model` shall be the strong pick.
- WHEN setup finishes, verification shall fail for any missing piece: `llama-server`, `llama-swap`, the wrapper or its notice, `opencode.json` parsing, each `*-init` helper, or each style plugin.
- The rewritten `setup.sh` and `setup.ps1` shall each be under 600 lines.

## Implementation Notes

- `merge-config.js` `opencode` writes the V1 `provider.local` (`@ai-sdk/openai-compatible`); OpenCode V2 merges it with a user's V2 `providers` map (smoke test lists both).
- `small_model` is the strong pick too, so llama-swap never swaps models in the middle of a session.
- llama.cpp downloads and serves with `--no-mmproj` (text only). The newest llama.cpp build release is used (not pinned).
- Strata entries follow the golden config: a foreground placeholder (`exec sleep infinity` / `Start-Sleep` loop), `cmdStop` stops Strata and the placeholder, `unloadTimeout: 60`.
- The Windows wrapper counts other powershell processes running `opencode-wrapper.ps1` to find the last session.
- The caveman uninstaller cannot be limited to one agent; it runs with an empty `CLAUDE_CONFIG_DIR` so `~/.claude` is never touched.
- Intel GPUs are not detected (CPU rows only); only NVIDIA (nvidia-smi / registry) and AMD (sysfs / registry).
- Catalog order deviates from "hybrid rows first": the two hybrid 4/16 rows (`qwen3-coder-30b-iq3`, `qwen3.5-4b-iq4`) sit after the gpu 11 rows, so 12-24 GB GPUs with 16 GB RAM get their gpu-band models; all other hybrid rows stay first.
- Hybrid rows of `qwen3.8-27b-q5`, `qwen3.8-27b-q4`, `qwen3.5-9b-q4`, `qwen3.5-9b-iq3` and `qwen3.5-4b-iq4` keep `-ngl 999` instead of the Design Notes' `--fit on`: each id also has a gpu row, the same-id rule needs identical args, and the hybrid row only adds a RAM floor (review pass 3).

## Plan Change Log

- 2026-12-21, follow-up review: the Design Note said the installer owns every `models.tsv` id, which contradicts the intent ("keep every entry the installer did not write") and overwrote a hand-written `qwen4-35b-a3b-compact` entry. Note amended to marker-based ownership. Patched in place; the code was not reverted and re-derived, because the fix is a marker line.

## Review Triage Log

### 2026-12-21 — Review pass
- verdicts: 9 findings — high 0, medium 5, low 4, false 0, maybe-false 0
- findings:
  - `[medium]` `[patch]` Rerun default model could become a fast model (STRONG taken only from this run's picks) — fixed: default chosen from this run's picks plus kept LAST_MODELS, first among strong rows (setup.sh, setup.ps1).
  - `[low]` `[patch]` Recommended pair could name the same id twice (`--simulate 30,8,15`) — fixed: strong picked first, fast = first fitting fast row with a different id; check.sh case added.
  - `[medium]` `[patch]` Hybrid 4/16 rows above all gpu rows made gpu bands dead on 12-24 GB GPUs with 16 GB RAM — fixed: the two rows moved after the gpu 16 rows; check.sh cases `16,24,600` and `16,8,600` added; deviation recorded in Implementation Notes.
  - `[medium]` `[patch]` npm prefix ~/.local put OpenCode on the wrapper path and setup died — fixed: per-user `--prefix "$DATA_DIR/npm"` also when npm's bin is ~/.local/bin.
  - `[medium]` `[patch]` Windows: broken nvidia-smi still led to NVIDIA via the registry fallback (CUDA build, gpu rows) — fixed: registry fallback skips NVIDIA when nvidia-smi failed, matching setup.sh.
  - `[medium]` `[defer]` merge-config.js rewrites `.bak` on every call, so an unparseable user opencode.json is lost after a second merge in the same run — pre-existing (baseline setup.sh:718-721 had the same load()), not caused by this change.
  - `[low]` `[patch]` setup.ps1 ignored the OpenCode merge result and always printed "Configured" — fixed: exit code checked, Die on failure like the llama-swap merge.
  - `[low]` `[reject]` Windows wrapper does not clean up when the console window is closed — harm is bounded (llama-swap globalTTL unloads the idle model after 30 min, the next wrapper reuses the running llama-swap) and a fix needs console-close handling that cannot be verified without Windows; not worth the added complexity.
  - `[low]` `[patch]` fish users never get ~/.local/bin first, so `opencode` bypasses the wrapper — fixed: setup.sh writes `fish/conf.d/ai-coding-setup.fish` with `fish_add_path -mP` when fish is installed. (The "only existing rc files" half is pre-existing baseline behavior.)

### 2026-12-21 — Review pass (follow-up)
- verdicts: 17 findings — high 1, medium 9, low 5, false 0, maybe-false 2
- findings:
  - `[high]` `[patch]` A llama-swap entry the user wrote under a catalog id was overwritten — installer blocks carry a marker line, only those are replaced; an unmarked same id is kept with a warning. Plan flaw in a Design Note, see Plan Change Log. check.sh case.
  - `[medium]` `[patch]` `--mode` ignored on a rerun (last picks not filtered) — last picks filtered to ids listed for the mode; checks in both ports.
  - `[medium]` `[patch]` A Strata-refused id could stay the default through the kept picks (introduced by the previous pass) — refused ids recorded and excluded from the default; only the recording is tested.
  - `[maybe-false]` `[defer]` Strata `--plan` does not refuse weak hardware — exit 0 on warnings confirmed in Strata 0.1.85; harm unverified (unverified).
  - `[medium]` `[patch]` Strata `size_gb` far too small (compact 18, on disk 34.5 GB measured) — 34.5 / 44.1 / 47.3; balanced and ultra computed from Strata's pinned sizes, not measured.
  - `[low]` `[patch]` The disk rule also applied to already downloaded models, so a rerun on a full disk died — last run's ids need no free disk; checks.
  - `[low]` `[patch]` Picks that each fit can exceed the disk together — warning once picks are final; no test.
  - `[medium]` `[patch]` 12 GB GPU + 16 GB RAM got the hybrid 30B (the previous pass claimed 12-24 GB fixed) — hybrid 4/16 rows moved after the gpu 11 rows; checks.
  - `[medium]` `[patch]` llama.cpp never replaced after a CPU fallback or a partial download — `variant.txt` marker; downloads into `llama.cpp.new` and swaps only on success; a missing binary reinstalls; checks (setup.sh), ps1 run once by hand with stubs.
  - `[medium]` `[patch]` A user key with a colon (`"gpt-oss-20b:high":`) was read as `gpt-oss-20b` and dropped — whole key read; check.
  - `[medium]` `[patch]` CRLF line endings and BOM rewritten in the llama-swap config — both kept; check.
  - `[medium]` `[patch]` Windows: the generated wrapper had no BOM, so a non-ASCII user name broke it under PS 5.1 — written with BOM; no test.
  - `[maybe-false]` `[defer]` Windows wrapper shadowed by an npm folder on the Machine PATH — not reproduced (unverified).
  - `[low]` `[patch]` "Kept your own opencode" was wrong for an npm-installed OpenCode — notice reworded.
  - `[medium]` `[patch]` Under `curl | bash` a `merge-config.js` in the current folder would run — the script folder is used only when the script is a real file.
  - `[low]` `[patch]` Every rerun launched and stopped Strata, killing a running engine — skipped for installed ids; no test.
  - `[low]` `[patch]` docs/CODEBASE_MAP.md said fish is not updated — fixed, fish file listed.

### 2026-12-21 — Review pass
- verdicts: 7 findings — high 0, medium 2, low 4, false 1, maybe-false 0
- findings:
  - `[false]` `[reject]` Windows CUDA and Vulkan zips lack `llama-server.exe` and `llama.exe`, so setup.ps1 never gets the server — refuted: release b13565 lists both binaries beside the backend DLL: `llama-b13565-bin-win-cuda-12.4-x64.zip` (53 entries: `llama-server.exe`, `llama.exe`, `ggml-cuda.dll`), and the CUDA 13 and Vulkan zips the same. The finding read upstream workflow text at another commit, not the shipped asset; only the newest release was listed.
  - `[medium]` `[patch]` setup.sh and setup.ps1 printed "<id> ready" after a failed Strata pre-download, though the model was not on disk — fixed: a failed launch warns and skips the ready line in both scripts; the warn text is kept.
  - `[low]` `[patch]` With Strata missing, setup.sh printed "Strata refuses <id>" with a blank line, while setup.ps1 prints "Strata is missing" — fixed: `strata_ok` prints the setup.ps1 notice and returns without running Strata; a check.sh case covers it.
  - `[low]` `[patch]` A failed GitHub API call stops setup.sh with no message under `set -euo pipefail`, and setup.ps1 reports "No llama.cpp release matches" — fixed: both stop with "Could not reach the GitHub API for …". The baseline had no such download, so this change introduced it.
  - `[low]` `[defer]` Single-slot OpenCode and GSD settings are defaults, so a user's own value wins on every run (`merge-config.js:38`) — pre-existing: the same line is at 4ead811 setup.sh:745, and the json-defaults test asserts that user keys win. Enforcing would override the user's explicit choice, so it is a rule decision; recorded in the deferred list.
  - `[low]` `[reject]` Five hybrid rows (`qwen3.8-27b-q5`, `qwen3.8-27b-q4`, `qwen3.5-9b-q4`, `qwen3.5-9b-iq3`, `qwen3.5-4b-iq4`) use `-ngl 999`, not the Design Notes' `--fit on` — no harm shown: each id has a gpu row with identical args and VRAM floor, so the hybrid row only adds a RAM floor and no new load failure; the same-id rule forces identical args, and changing them would break that rule. Recorded in Implementation Notes.
  - `[medium]` `[defer]` merge-config.js rewrites `.bak` on every call, so an unparseable user opencode.json is lost after a second merge in the same run — carried: `merge-config.js:6` still copies on each read; already in the deferred list, not added again.

## Design Notes

**Catalog** (`models.tsv`). Columns: `id mode role engine min_vram min_ram size_gb ctx hf args`.
- The order is the priority, and the file lists hybrid rows first, then gpu, then cpu. The recommended pair is the first fitting `strong` row plus the first fitting `fast` row.
- Filtering keeps rows where `VRAM>=min_vram`, `RAM>=min_ram`, `DISK>=size_gb+3` and the mode is allowed (cpu always; gpu and hybrid only with a usable GPU, or as `--mode` says).
- Band labels are nominal sizes. A 32 GB laptop reports about 30.6 GB, so `min_*` in the file is set about 10% lower than the label:
  - RAM: 4→3.5, 8→7, 16→14, 32→28, 48→43, 64→56.
  - VRAM: 4→3.5, 6→5.5, 8→7.5, 12→11, 16→15, 24→22, 32→30.
- An id may appear in several rows (other thresholds or role), always with the same `engine hf ctx args`. cpu rows use their own `-cpu` ids. Examples: `qwen3.5-9b-q4` vs `qwen3.5-9b-cpu`.
- For `engine=strata`, `hf` holds `family:model` (for example `qwen4-35b-a3b:compact`) instead of a repo.

Starting rows. Sizes are measured from the HF API on 2026-12-20. Ids are kebab-case:

| mode | strong | fast |
|---|---|---|
| gpu 4 | Qwen3.5-4B IQ4_XS, ctx 32k | Qwen3.5-2B Q4_K_M |
| gpu 6 | Qwen3.5-9B UD-IQ3_XXS, 32k | Qwen3.5-4B Q4_K_M |
| gpu 8 | Qwen3.5-9B Q4_K_M, 64k | Qwen3.5-4B Q4_K_M |
| gpu 12 | Qwen3.5-9B Q6_K, 64k | Qwen3.5-4B Q4_K_M |
| gpu 16 | Qwen3.8-27B UD-IQ3_XXS, 32k | gpt-oss-20b MXFP4 |
| gpu 24 | Qwen3.8-27B UD-Q4_K_XL, 64k | gpt-oss-20b MXFP4 |
| gpu 32 | Qwen3.8-27B UD-Q5_K_M, 128k | Qwen3.6-35B-A3B UD-Q4_K_XL |
| hybrid 32 / 48 | Strata Qwen4 Ultra, 128k | Qwen3.8-27B UD-Q5_K_M (gpu 32 strong) |
| hybrid 24 / 32 | Strata Qwen4 Balanced, 128k | Qwen3.8-27B UD-Q4_K_XL (gpu 24 strong) |
| hybrid 6 / 32 | Strata Qwen4-35B-A3B Compact, 128k; next row: llama.cpp `bartowski` Qwen4 IQ3_XXS, 64k | hybrid 8: Qwen3.5-9B Q4_K_M; hybrid 6: Qwen3.5-9B UD-IQ3_XXS |
| hybrid 4 / 16 | Qwen3-Coder-30B-A3B UD-IQ3_XXS, 32k | Qwen3.5-4B IQ4_XS (gpu 4 strong) |
| cpu 4 | Qwen3.5-2B Q4_K_M, 32k | Qwen3.5-0.8B Q4_K_M |
| cpu 8 | Qwen3.5-4B Q4_K_M, 32k | Qwen3.5-2B Q4_K_M |
| cpu 16 | Qwen3.5-9B Q4_K_M, 32k | granite-4.0-h-tiny Q4_K_M |
| cpu 32 | Qwen3-Coder-30B-A3B UD-Q4_K_XL, 64k | granite-4.0-h-tiny Q4_K_M |
| cpu 64 | Qwen3-Coder-Next UD-IQ4_XS, 64k | Qwen3-Coder-30B-A3B UD-Q4_K_XL |

llama.cpp `args`:
- gpu: `-ngl 999 -fa on -ctk q8_0 -ctv q8_0`.
- hybrid: llama.cpp's default `--fit on` with q8_0 KV.
- cpu: `-ngl 0`.
- Qwen4 rows also need the model-card sampling settings, the same ones `install_model` uses today.

**llama-swap entries.** Copy the shape of the golden config:
- llama.cpp: `cmd: <llama-server> -hf <repo:quant> --alias <id> <args> -c <ctx> --host 127.0.0.1 --port ${PORT}`.
- Strata: `cmd: sh -c "strata launch --family F --model M --yes --no-tui && exec sleep infinity"`, `cmdStop: strata launch --stop`, `proxy: http://127.0.0.1:8080`.
- Top level: `globalTTL: 1800`, `healthCheckTimeout: 600`.
- The installer owns only the blocks it wrote (marker comment line) whose id is in `models.tsv`, and rewrites only those. An entry without the marker under a catalog id is the user's: kept, with a warning.

**OpenCode.** One provider, `local`, with `baseURL http://127.0.0.1:8090/v1` and one model entry per installed id (`limit.context` = `ctx`). Check the OpenCode v2 provider schema through Context7 before writing it. The user's live file uses the V2 `providers` shape, and the existing merge writes `provider`; both must keep working.

**Wrapper.** Copy `~/.local/bin/opencode` and add a marker line, `# ai-coding-setup wrapper`. The Windows `opencode.cmd` starts `llama-swap.exe` if it is not running, runs the real `opencode`, and when no other `opencode` process is left it POSTs `/api/models/unload` and stops llama-swap.

## Verification

**Commands:**
- `bash tests/check.sh` -- expected: all pass, including REQ-01..05, 08 and 09.
- `bash tests/smoke.sh` -- expected: helpers install, and `opencode models --standalone` lists the `local/` models.
- `for f in setup.sh setup.ps1; do wc -l < $f; done` -- expected: each below 600.

**Manual checks (if no CLI):**
- On a spare user account on the laptop, `bash setup.sh --yes`, then `opencode`. The first reply comes from Strata. Exiting OpenCode stops llama-swap (`ss -ltn | grep 8090` is empty).

## Auto Run Result

Status: built

**Summary:** OpenCode-only installer with a hardware model map, as built in 18141ee and fixed in c2ab86a. This third review pass patched three things: a failed Strata pre-download no longer prints "ready"; a missing Strata prints the setup.ps1 notice in both scripts; a failed GitHub API call stops with a clear message. No high finding, so the work has converged.

**Files changed:**
- `setup.sh`, `setup.ps1` -- the three patches above (598 / 599 lines).
- `tests/check.sh` -- a Strata-missing case; `c_sh` takes the Strata value.
- `_bmad-output/plan-opencode-only-rewrite.md` -- triage log, deferred item, Implementation Notes line, this result.

**Review findings breakdown:** 7 findings from the quick lens (pinned).
- Patched 3: medium 1 (ready line after a failed Strata pre-download), low 2 (missing-Strata notice, GitHub API failure message).
- Deferred 1 new: low, single-slot settings are defaults (pre-existing, a rule decision). Carried 1: medium, `.bak` overwrite (already deferred earlier).
- Rejected 2: `false` -- Windows binaries (the shipped release zips contain `llama-server.exe`); `low` -- hybrid rows keep `-ngl 999` (no harm shown, same-id rule).

**Follow-up review recommended:** false. This pass patched no high (patched counts: high 0, medium 1, low 2), so the work has converged.

**Verification:**
- `bash tests/check.sh` -- all passed (shellcheck and pwsh on PATH), including the new Strata-missing case.
- `bash tests/smoke.sh` -- all 5 passed.
- Line counts: setup.sh 598, setup.ps1 599 (both under 600).
- Windows asset layout checked by listing release b13565's zips over HTTP range requests; nothing extracted or installed.
- setup.ps1 changes parsed by pwsh only.
- The user's machine was not touched.

**Residual risks:**
- Never run under Windows PowerShell 5.1 or on real Windows.
- The setup.ps1 "ready" and GitHub-message changes are parse-checked only; no test runs them.
- In setup.sh, a Strata launch that works but whose `--stop` fails prints "could not start" (the model is downloaded).
- A failed Strata pre-download is not retried by a rerun; the first OpenCode request downloads it.
- Both scripts sit at the 600-line limit.
- Windows asset layout was checked for release b13565 only (newest at check time).
- Still unverified and deferred: Strata `--plan` warnings, Windows PATH shadowing.
- Deferred: user values override single-slot settings; `.bak` overwrite (pre-existing).
