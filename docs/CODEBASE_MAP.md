---
last_mapped: 2026-12-21T12:00:00Z
total_files: 12
---

# Codebase Map

Installer for a local AI coding setup: it shows a model catalog fitted to the machine, installs OpenCode, llama.cpp, llama-swap (and Strata when a Strata row is picked), downloads the picked models, writes the llama-swap and OpenCode configs plus an `opencode` wrapper, adds style plugins, a BMAD/GSD workflow helper, Context7 MCP and extras, then verifies. Two parallel ports of the same logic: `setup.sh` (Linux, bash) and `setup.ps1` (Windows PowerShell 5.1). It never installs or touches Ollama, Claude Code or Copilot, and never uninstalls what an earlier version installed.

Line numbers below are as of the mapping date; treat them as approximate.

## System Overview

```mermaid
graph TB
    subgraph Entry
        SH[setup.sh - Linux]
        CMD[setup.cmd] --> PS1[setup.ps1 - Windows]
    end
    subgraph Repo data, fetched from GitHub when missing
        TSV[models.tsv]
        MERGE[merge-config.js]
        WRAP[opencode-wrapper.sh / .ps1]
    end
    subgraph Installed
        OC[OpenCode @opencode/cli@2]
        WR[opencode wrapper in ~/.local/bin]
        LS[llama-swap :8090]
        LC[llama.cpp llama-server]
        ST[Strata :8080, optional]
        HELP[bmad-init / gsd-init]
    end
    subgraph Config
        LSC[~/.config/llama-swap/config.yaml]
        OCC[~/.config/opencode/opencode.json]
        CONF[choices / style state]
    end
    SH & PS1 --> TSV & MERGE & WRAP
    MERGE --> LSC & OCC
    WRAP --> WR
    WR -->|starts, stops| LS
    WR --> OC
    OC -->|local/id| LS
    LS -->|cmd per model| LC & ST
    SH & PS1 --> HELP & CONF
    subgraph Tests
        CHK[tests/check.sh] -.cuts source ranges, dry runs.-> SH
        CHK -.-> PS1
        SMK[tests/smoke.sh] -.extracts heredocs.-> SH
    end
```

## Directory Structure

```
setup.sh              Linux installer (~590 lines); header comment is also --help (lines 2-24)
setup.ps1             Windows port (~590 lines), must stay PowerShell 5.1 compatible
setup.cmd             Double-click launcher: powershell -ExecutionPolicy Bypass -File setup.ps1 %*
models.tsv            Model catalog shared by both scripts (tab separated, header line, order = priority)
merge-config.js       Config merger run with MODE=opencode|oc-plugin|json-defaults|llama-swap
opencode-wrapper.sh   Linux 'opencode' wrapper template (@OPENCODE@ @LLAMA_SWAP@ @CONFIG@ placeholders)
opencode-wrapper.ps1  Windows wrapper template, started by %USERPROFILE%\.local\bin\opencode.cmd
README.md             User docs; flow, typical picks and pins mirror the scripts by hand
tests/check.sh        Fast offline checks: lint, parse, catalog, merger, questions, style removal, picks, Strata fallback, wrapper
tests/smoke.sh        Slow network check with real npm packages (bmad/gsd helpers, OpenCode V2 lists local/<id>)
.github/workflows/    check.yml (push/PR: Linux check.sh + Windows 5.1 parse and dry runs), smoke.yml (weekly + on change)
.gitignore            BMAD framework ignored (_bmad/, .claude/skills/bmad*/, bmod-*/, skills-lock.json); _bmad-output/ committed
```

## Module Guide

### setup.sh

**Purpose**: Linux installer, end to end.
**Entry point**: `bash setup.sh [flags]` (also works as `curl ... | bash`: then `models.tsv`, `merge-config.js` and `opencode-wrapper.sh` are downloaded from `RAW_URL` into the data dir; prompts read `/dev/tty`).

| Lines | Section |
|------|---------|
| 1-24 | Header = `--help` text (`usage()` prints `sed -n '2,24p'`) |
| 25-42 | Constants: `SCRIPT_VERSION`, `SWAP_URL` (127.0.0.1:8090), `RAW_URL`, `OC_PKG`, caveman ref, dirs, `WRAP_MARK` |
| 43-65 | Flag parsing (`--mode` → `HW_MODE`, bad value exits 2) |
| 66-120 | Helpers (`step info ok warn die have ask fge fcalc`), logging, sudo, `SRC_DIR` |
| 121-154 | Hardware detection (nvidia-smi, AMD sysfs, disk), `--simulate` |
| 155-232 | Catalog helpers (`row find_row mode_ok fit picked runs_on strata_ok strata_fallback`), table, recommendation, `--model` validation, `--dry-run` exit |
| 233-282 | Questions: style, workflow, models, Context7 key, extras, projects |
| 283-343 | System packages, Node via nvm, OpenCode (`oc_real`, `oc_v2`) |
| 344-399 | `gh_assets`, llama.cpp (CUDA 12/13, Vulkan, CPU), llama-swap, Strata + fallback, `STRONG` |
| 400-454 | Model downloads, save `choices.conf`, llama-swap + OpenCode config, wrapper |
| 455-548 | Agent style (install and removal), extras, workflow helpers, PATH in rc files |
| 549-591 | Verification, summary |

**Flags**: `-y/--yes`, `--style caveman|ponytail|both|none`, `--workflow bmad|gsd|both`, `--model id[,id...]`, `--mode gpu|cpu|hybrid`, `--project <dir>` (repeatable), `--context7-key`, `--no-extras`, `--dry-run`, `--simulate RAM,VRAM[,DISK]`, `-h`.

**Writes**:
- `${XDG_DATA_HOME:-~/.local/share}/ai-coding-setup/`: logs, `llama.cpp/`, `npm/` (per-user npm prefix when needed), `src/` clones, `no-claude/` (empty dir for the caveman uninstaller)
- `${XDG_CONFIG_HOME:-~/.config}/ai-coding-setup/`: `choices.conf` (`LAST_STYLE LAST_WORKFLOW LAST_MODELS`), `style.conf`
- `~/.local/bin/`: `opencode` (wrapper, only if missing or ours), `llama-swap`, `bmad-init`, `gsd-init`
- `~/.config/llama-swap/config.yaml`, `~/.config/opencode/opencode.json`, `~/.config/opencode/skills/`, `~/.gsd/defaults.json` (GSD)
- Models: Hugging Face cache (`~/.cache/huggingface/hub`) and Strata's own data folder
- `~/.bashrc`, `~/.zshrc`: PATH line with marker `# ai-coding-setup PATH`; `${XDG_CONFIG_HOME:-~/.config}/fish/conf.d/ai-coding-setup.fish` (`fish_add_path -mP`) when fish is installed

### setup.ps1 / setup.cmd

**Purpose**: Windows port of the same flow, driven by winget.
**Entry point**: `setup.cmd [-Flags]` (runs Windows PowerShell 5.1, not pwsh).

Same sections in the same order. Parameters mirror the shell flags (`-Yes -Style -Workflow -Model -Mode -Project -Context7Key -NoExtras -DryRun -Simulate -Help`).

**Differences from setup.sh**:
- State in `%LOCALAPPDATA%\ai-coding-setup`: `choices.json` (`style workflow models`), `style.txt`, helper `.ps1` files (wrapped by `.cmd` in `%USERPROFILE%\.local\bin`), the filled `opencode-wrapper.ps1`.
- Wrapper: `%USERPROFILE%\.local\bin\opencode.cmd` with the marker line `rem # ai-coding-setup wrapper`, first in the user PATH. "Last session" = no other powershell process running `opencode-wrapper.ps1`.
- llama.cpp and llama-swap from `.zip` assets (`win-cuda-12|13`, `win-vulkan-x64`, `win-cpu-x64` + `cudart-llama-bin-win-cuda-*`); Strata via its `install.ps1`.
- Strata llama-swap entries use `powershell -Command` (`while ($true) { Start-Sleep 3600 }` as foreground placeholder, `Stop-Process -Id ${PID}` in `cmdStop`).
- VRAM from `nvidia-smi`, else registry `qwMemorySize` (NVIDIA/AMD only) because `Win32_VideoController` caps at 4 GB.
- Flags are lowercased; `AskYN` accepts `i` (Hungarian "igen").

### models.tsv

Columns: `id mode role engine min_vram min_ram size_gb ctx hf args` (`args` `-` = none). One row per (model, hardware band); the same id may appear in several bands but always with the same engine, ctx, hf and args (checked by `tests/check.sh`).
- `mode`: `hybrid` (GPU + RAM; listed first, except the 4 GB / 16 GB rows, which sit after the gpu 11 rows), `gpu` (all layers on the GPU, `-ngl 999`, `min_ram` 0), `cpu` (`-ngl 0`). `gpu`/`hybrid` rows need a detected NVIDIA/AMD GPU unless `--mode` forces them.
- `role`: `strong` (default agent model) or `fast` (second, smaller model).
- `engine`: `llama.cpp` (`hf` = `repo:quant` for `-hf`) or `strata` (`hf` = `family:model` for `strata launch`).
- Fit (`fit`/`Get-Fit`): `no` if VRAM < min_vram or RAM < min_ram; `disk` if free disk < size + 3 (not for an id the last run saved); else `ok`.
- Recommendation: first `ok` strong row + first `ok` fast row with a different id. None → the smallest row is printed as "does not fit" and the setup dies "No model fits". RAM < 7 and VRAM < 5.5 → warning; strong ctx < 65536 → `WEAK` (warns against GSD).

### merge-config.js

`MODE=`:
- `opencode`: `provider.local` (`@ai-sdk/openai-compatible`, `baseURL` = llama-swap `/v1`, timeouts 2147483647, one model per `MODELS` entry with `limit.context = ctx`, `output = ctx/8`), `model` = `small_model` = `local/<MODEL>`, `compaction.background=false`, `agent.title.disable=true`, `mcp.context7`, `permission {'*':'allow', execute:'deny'}` (user rules merged after; V2 `permissions` array converted). Other keys (also a user's V2 `providers`) are kept.
- `llama-swap`: text edit of the YAML. Adds `globalTTL: 1800` / `healthCheckTimeout: 600` / `models:` only if missing; replaces only blocks it wrote (marker line `# ai-coding-setup: this entry is rewritten on every run`) whose key is a `MODELS` id; an unmarked user entry with a picked id is kept and a warning printed. Keys are read whole (`"gpt-oss-20b:high":`). Appends `"id":` blocks (marker, `name`, `cmd: |`, optional `cmdStop`/`proxy` + `unloadTimeout: 60`). Everything else stays byte-for-byte, BOM and CRLF included.
- `oc-plugin`: add/remove `plugin[]` entries (`REMOVE=1`).
- `json-defaults`: `DEFAULTS` only where missing, `OVERRIDE` always (GSD `defaults.json`).
- `load()` tolerates JSONC and a BOM; every write leaves `<file>.bak`.

### opencode wrapper

`opencode-wrapper.sh`: counts sessions with `flock` on `$XDG_STATE_HOME/llama-swap/sessions.lock`; starts `llama-swap -config ... -listen 127.0.0.1:8090` with `setsid` if `/health` fails; runs the real OpenCode; the last session posts `/api/models/unload` and runs `pkill -x llama-swap`. Line 2 is the marker `# ai-coding-setup wrapper`; a file without it is never overwritten (`WRAP_NOTICE`).

### tests/check.sh

**Purpose**: fast offline suite (needs node; uses shellcheck, pwsh and llama-swap if on PATH).
Covers: syntax, shellcheck, PowerShell AST parse, line counts < 600; catalog consistency; merger (all four modes, user entries byte-for-byte, a/b then c); question block; style removal (caveman uninstall gets `CLAUDE_CONFIG_DIR`); `--dry-run` picks REQ-01..05, 08, 09 and model memory; Strata fallback (REQ-06, fake `strata`); wrapper (REQ-07 marker, fake curl/setsid/pkill); the same question/style/dry-run checks for setup.ps1 under pwsh.
Not covered: real downloads, GPU detection, the Windows wrapper at runtime.

### tests/smoke.sh

**Purpose**: network check with real packages, isolated `HOME`/`XDG_*`.
Extracts `bmad-init`/`gsd-init` heredocs from setup.sh and runs them; installs `OC_PKG` (read from setup.sh), merges a config with two models next to a user V2 provider and checks `opencode models --standalone` lists `local/<id>` and the user's model.

### CI

- `check.yml` (push, PR, manual): Linux runs `tests/check.sh`; Windows (PowerShell 5.1) parses `setup.ps1` and `opencode-wrapper.ps1`, checks `-Help`, runs `-DryRun -Yes` real and simulated (REQ-01, REQ-02) and model memory via `choices.json`.
- `smoke.yml`: Mondays 06:17 UTC, manual, and pushes touching `setup.sh`/`merge-config.js`/`tests/smoke.sh`/the workflow. Uses latest Node on purpose.

## Data Flow

```mermaid
sequenceDiagram
    participant U as User
    participant S as setup.sh / setup.ps1
    participant M as merge-config.js
    participant W as opencode wrapper
    participant L as llama-swap
    U->>S: run (flags or answers)
    S->>S: detect RAM/VRAM/disk, show models.tsv rows that fit
    S->>U: questions (style, workflow, models, Context7, extras, projects)
    S->>S: packages, Node, OpenCode, llama.cpp, llama-swap, Strata (if picked, --plan check)
    S->>S: download models, save choices (union with earlier models)
    S->>M: llama-swap entries + OpenCode provider local
    S->>W: write wrapper (only if missing or ours)
    S->>U: verification + summary
    U->>W: opencode
    W->>L: start on :8090 (first session)
    L->>L: start llama-server / strata for the requested model
    W->>L: unload + stop (last session)
```

## Conventions

- Idempotent reruns: remember picks (`choices.conf`/`choices.json`), a rerun only adds models, merge configs instead of overwriting, remove only style plugins this setup installed (`style.conf`/`style.txt`), skip llama-swap when present, reinstall llama.cpp only when `llama.cpp/variant.txt` is missing or names another build, never relaunch an installed Strata model, models from an earlier run need no free disk.
- No timeouts on model requests: 2147483647 ms (largest timer value).
- Known limits are marked `# shortcut:` comments.
- Pins: caveman `v5.1.0`, nvm `v0.40.3`, `@opencode/cli@2`, `bmad-method@7`, `@opengsd/gsd-core@1`, Node ≥ 22 (24 with GSD). llama.cpp and llama-swap take the newest release.
- Shell helpers: `info ok warn die step`; `ask` reads `/dev/tty` and returns defaults with `--yes` or no TTY.

## Gotchas

- Every change to the installer logic must be made twice (sh and ps1) and usually in README too. `models.tsv`, `merge-config.js` are shared.
- Tests cut source by marker text: keep `if [ -z "$STYLE" ]`, the "GSD runs parallel subagents" line, `style_on()` … `echo "$STYLE_WANT" >"$STYLE_STATE"`, the one-line catalog helpers from `row() ` to the closing `}` of `strata_fallback`, `WRAP_NOTICE=""` … `fi`, the helper heredoc lines (smoke.sh), and in setup.ps1 `if (-not $Style)` and `$styleState = ` … `Write-Utf8NoBom $styleState`.
- Header of setup.sh is the `--help` text; `usage()` prints a fixed line range. setup.ps1 prints its first 21 lines.
- The Linux wrapper's `pkill -x llama-swap` stops every llama-swap of the user, also one started by hand.
- `~/.local/bin` must come before npm's bin dir on PATH, else `opencode` runs OpenCode without llama-swap.
- Intel GPUs are not detected (CPU rows only).
- `merge-config.js` rewrites `.bak` each call, so after several merges `.bak` is not the user's original.
- `setup.cmd` always `pause`s and does not propagate the exit code. Fish gets the PATH from `fish/conf.d/ai-coding-setup.fish`, bash/zsh from an existing rc file only.

## Navigation Guide

- **Add a model**: a row per hardware band in `models.tsv` (position = priority), README typical-picks table if it changes a recommendation, test expectations in `tests/check.sh` and `check.yml`.
- **Add an engine**: `runs_on`/`Get-RunsOn`, the install section, the llama-swap entry builder in both scripts, the download step, verification.
- **Add a workflow**: `--workflow` validation and `WF_NAME`/`INIT_CMDS` case, helper heredoc, project loop, verification, summary, README, smoke step; keep the "GSD runs parallel subagents" marker last in the question block.
- **Bump a pin**: constants in both scripts + README, then run `tests/smoke.sh`.
- **Run checks**: `bash tests/check.sh` (offline), `bash tests/smoke.sh` (network, Node 24+).
