---
last_mapped: 2026-12-21T16:43:04Z
total_files: 15
---

# Codebase Map

Installer for a local AI coding setup: it shows a model catalog fitted to the machine, installs OpenCode, llama.cpp, llama-swap (and Strata when a Strata row is picked), downloads the picked models, writes the llama-swap and OpenCode configs plus an `opencode` wrapper, adds style plugins, a BMAD/GSD workflow helper, Context7 MCP and extras, then verifies. Two parallel ports of the same logic: `setup.sh` (Linux, bash) and `setup.ps1` (Windows PowerShell 5.1). It never installs or touches Ollama, Claude Code or Copilot, and never uninstalls what an earlier version installed.

Line numbers below are as of the mapping date (HEAD 274e12e); they drift with every edit (the review fixes after 2fdfcad shifted them by a line or two).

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
setup.sh              Linux installer (599 lines, limit < 600); header comment is also --help (lines 2-24)
setup.ps1             Windows port (599 lines, limit < 600), must stay PowerShell 5.1 compatible
setup.cmd             Double-click launcher: powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" %*
models.tsv            Model catalog shared by both scripts (tab separated, header line, order = priority)
merge-config.js       Config merger run with MODE=opencode|oc-plugin|json-defaults|llama-swap
opencode-wrapper.sh   Linux 'opencode' wrapper template (@OPENCODE@ @LLAMA_SWAP@ @CONFIG@ placeholders)
opencode-wrapper.ps1  Windows wrapper template, started by %USERPROFILE%\.local\bin\opencode.cmd
README.md             User docs; flow, typical picks and pins mirror the scripts by hand
tests/check.sh        Fast offline checks: lint, parse, catalog, merger, questions, style removal, picks, Strata fallback, llama.cpp install, wrapper
tests/smoke.sh        Slow network check with real npm packages (bmad/gsd helpers, OpenCode V2 lists local/<id>)
.github/workflows/    check.yml (push/PR: Linux check.sh + Windows 5.1 parse and dry runs), smoke.yml (weekly + on change)
.gitignore            BMAD framework ignored (_bmad/, .claude/skills/bmad*/, bmod-*/, skills-lock.json); _bmad-output/ committed
```

## Module Guide

### setup.sh

**Purpose**: Linux installer, end to end.
**Entry point**: `bash setup.sh [flags]`. `SRC_DIR` is the script's folder only when `BASH_SOURCE[0]` is a regular file with `models.tsv` beside it; otherwise (`curl ... | bash`) `models.tsv`, `merge-config.js` and `opencode-wrapper.sh` are downloaded from `RAW_URL` (branch `main`) into the data dir on every run, so files in the current folder are never used. Prompts read `/dev/tty`.

| Lines | Section |
|------|---------|
| 1-24 | Header = `--help` text (`usage()` prints `sed -n '2,24p'`) |
| 25-42 | Constants: `SCRIPT_VERSION`, `SWAP_URL` (127.0.0.1:8090), `RAW_URL`, `OC_PKG`, caveman and Strata refs, dirs, `WRAP_MARK` |
| 43-65 | Flag parsing (`--mode` → `HW_MODE`, bad value exits 2) |
| 66-117 | Helpers (`step info ok warn die have ask ask_yn fge fcalc`), logging, sudo, `SRC_DIR` |
| 119-151 | Hardware detection (nvidia-smi, AMD sysfs, disk), `--simulate` |
| 153-232 | Catalog helpers (`row find_row mode_ok fit picked runs_on strata_ok strata_fallback`), `choices.conf`, table, recommendation, `KEEP`, `--model` validation, `--dry-run` exit |
| 234-282 | Questions: style, workflow, models, Context7 key, extras, projects |
| 284-343 | System packages, Node via nvm, OpenCode (`oc_real`, `oc_v2`) |
| 345-376 | `gh_assets`, llama.cpp (CUDA 12/13, Vulkan, CPU; x64/arm64), llama-swap |
| 378-403 | Strata install + fallback, `STRONG`, combined disk warning |
| 405-421 | Model downloads, save `choices.conf` |
| 423-458 | llama-swap + OpenCode config, wrapper |
| 460-554 | Agent style (install and removal), extras, workflow helpers, PATH in rc files |
| 556-598 | Verification, summary |

**Flags**: `-y/--yes`, `--style caveman|ponytail|both|none`, `--workflow bmad|gsd|both`, `--model id[,id...]`, `--mode gpu|cpu|hybrid`, `--project <dir>` (repeatable), `--context7-key`, `--no-extras`, `--dry-run`, `--simulate RAM,VRAM[,DISK]`, `-h`.

**Writes**:
- `${XDG_DATA_HOME:-~/.local/share}/ai-coding-setup/`: logs, `llama.cpp/` (with `variant.txt`; `llama.cpp.new/` while installing), `strata-install.sh`, `npm/` (per-user npm prefix when needed), `src/` clones, `no-claude/` (empty HOME for the caveman uninstaller)
- `${XDG_CONFIG_HOME:-~/.config}/ai-coding-setup/`: `choices.conf` (`LAST_STYLE LAST_WORKFLOW LAST_MODELS LAST_PENDING`), `style.conf`
- `~/.local/bin/`: `opencode` (wrapper, only if missing or ours), `llama-swap`, `bmad-init`, `gsd-init`
- `~/.config/llama-swap/config.yaml`, `~/.config/opencode/opencode.json`, `~/.config/opencode/skills/`, `${GSD_HOME:-~}/.gsd/defaults.json` (GSD); config paths follow `XDG_CONFIG_HOME`
- Models: Hugging Face cache (`~/.cache/huggingface/hub`) and Strata's own data folder
- `~/.bashrc`, `~/.zshrc` (only existing ones): PATH line with marker `# ai-coding-setup PATH`, deleted and appended again when it is not already the file's last non-blank line, so it comes after later PATH lines (`sed -i --follow-symlinks`, a symlinked rc stays a link; an rc already ending with it is not rewritten); `${XDG_CONFIG_HOME:-~/.config}/fish/conf.d/ai-coding-setup.fish` (`fish_add_path -mP`) when fish is installed

### setup.ps1 / setup.cmd

**Purpose**: Windows port of the same flow, driven by winget.
**Entry point**: `setup.cmd [-Flags]` (runs Windows PowerShell 5.1, not pwsh).

Mostly the same sections in the same order. Parameters mirror the shell flags (`-Yes -Style -Workflow -Model -Mode -Project -Context7Key -NoExtras -DryRun -Simulate -Help`).

| Lines | Section |
|------|---------|
| 1-36 | Header (`-Help` prints lines 2-21), `param` block |
| 37-105 | Constants, `-Mode` check, helpers (`Write-Utf8NoBom`, `Add-UserPath`, `RunLive`, `Install-Winget` ...) |
| 107-171 | Start, transcript, `$SrcDir`, hardware |
| 173-252 | Catalog (`Get-Fit`, `Test-Strata` 181, `Resolve-Strata` 188), `choices.json`, table, `-Model`, `-DryRun` exit |
| 254-302 | Questions |
| 304-339 | winget prerequisites (git, Node), `Add-UserPath` first in PATH, `Invoke-MergeConfig`, OpenCode |
| 341-381 | llama.cpp and llama-swap |
| 383-418 | Strata, `$Strong`, disk warning, model downloads, `choices.json` |
| 420-456 | Configs, wrapper |
| 458-560 | Style, extras, workflow helpers |
| 562-599 | Verification, summary |

**Differences from setup.sh**:
- No system-package or nvm step: winget installs git and Node.
- State in `%LOCALAPPDATA%\ai-coding-setup`: `choices.json` (`style workflow models pending`), `style.txt`, helper `.ps1` files (wrapped by `.cmd` in `%USERPROFILE%\.local\bin`), the filled `opencode-wrapper.ps1` (written UTF-8 **with** BOM, else PS 5.1 reads non-ASCII profile paths as ANSI; `opencode.cmd` and helpers use `Write-Utf8NoBom`).
- llama.cpp folder busy (OpenCode running) → dies "Could not replace ... (close OpenCode and run again)". A failed llama-swap API call gives a generic "llama-swap download failed".
- Wrapper: `%USERPROFILE%\.local\bin\opencode.cmd` with the marker line `rem # ai-coding-setup wrapper`, first in the user PATH. "Last session" = no other powershell process running `opencode-wrapper.ps1`.
- llama.cpp and llama-swap from `.zip` assets (`win-cuda-12|13`, `win-vulkan-x64`, `win-cpu-x64` + `cudart-llama-bin-win-cuda-*`; x64 only). Each backend zip ships `llama-server.exe` and `llama.exe` (checked on release b13565). Strata via its `install.ps1`.
- Strata llama-swap entries use `powershell -Command` (`while ($true) { Start-Sleep 3600 }` as foreground placeholder, `Stop-Process -Id ${PID}` in `cmdStop`).
- VRAM from `nvidia-smi`, else registry `qwMemorySize` (NVIDIA/AMD only) because `Win32_VideoController` caps at 4 GB.
- Flags are lowercased; `AskYN` accepts `i` (Hungarian "igen").

### models.tsv

Columns: `id mode role engine min_vram min_ram size_gb ctx hf args` (`args` `-` = none). One row per (model, hardware band); the same id may appear in several bands but always with the same engine, ctx, hf and args (checked by `tests/check.sh`).
- `mode`: `hybrid` (GPU + RAM; listed first, except the `min_vram 3.5 / min_ram 14` rows, which sit after the gpu 11 rows), `gpu` (all layers on the GPU, `-ngl 999`, `min_ram` 0), `cpu` (`-ngl 0`). `gpu`/`hybrid` rows need a detected NVIDIA/AMD GPU unless `--mode` forces them.
- Five hybrid rows (`qwen3.8-27b-q5`, `qwen3.8-27b-q4`, `qwen3.5-9b-q4`, `qwen3.5-9b-iq3`, `qwen3.5-4b-iq4`) carry `-ngl 999`: those ids also have gpu rows and the same-id rule forces identical args. The "Runs on" column comes from engine + args (`runs_on`/`Get-RunsOn`), not from `mode`, so they show "GPU".
- Strata sizes (`size_gb`, files on disk): compact 34.5, balanced 44.1, ultra 47.3. `tests/check.sh` (REQ-08, "needs 37.5 GB") and README depend on the compact size.
- `role`: `strong` (default agent model) or `fast` (second, smaller model).
- `engine`: `llama.cpp` (`hf` = `repo:quant` for `-hf`) or `strata` (`hf` = `family:model` for `strata launch`).
- Fit (`fit`/`Get-Fit`): `no` if VRAM < min_vram or RAM < min_ram; `disk` if free disk < size + 3 (not for an id the last run saved); else `ok`.
- Recommendation: first `ok` strong row + first `ok` fast row with a different id. None → the setup dies "No model fits", naming the smallest row's needs (the "does not fit" table line appears only when no row was listed at all). RAM < 7 and VRAM < 5.5 → warning; strong ctx < 65536 → `WEAK` (warns against GSD).

### merge-config.js

`MODE=`:
- `opencode`: removes `provider.ollama` when its models are exactly `{local-coder}` (what pre-rewrite versions wrote), any other `ollama` provider stays; `provider.local` (`@ai-sdk/openai-compatible`, `baseURL` = llama-swap `/v1`, timeouts 2147483647, one model per `MODELS` entry with `limit.context = ctx`, `output = ctx/8`), `model` = `small_model` = `local/<MODEL>`, defaults `compaction.background=false` and `agent.title.disable=true` (a user's own value wins), `mcp.context7` (replaced whole every run: a rerun without a key drops a stored key), `permission {'*':'allow', execute:'deny'}` (user rules merged after; V2 `permissions` array converted). Other keys (also a user's V2 `providers`) are kept.
- `llama-swap`: text edit of the YAML. Adds `globalTTL: 1800` / `healthCheckTimeout: 600` / `models:` only if missing; replaces only blocks it wrote (marker line `# ai-coding-setup: this entry is rewritten on every run`) whose key is a `MODELS` id; an unmarked user entry with a picked id is kept and a warning printed. Unmarked includes entries written before the marker existed (commit 18141ee); they are never updated, only warned about. Marked blocks of picked ids are dropped and re-appended at the end of `models:` (their position moves); marked blocks of other ids stay. Keys are read whole (`"gpt-oss-20b:high":`). Appends `"id":` blocks (marker, `name`, `cmd: |`, optional `cmdStop`/`proxy` + `unloadTimeout: 60`). Everything else stays byte-for-byte, BOM and CRLF included.
- `oc-plugin`: add/remove `plugin[]` entries (`REMOVE=1`).
- `json-defaults`: `DEFAULTS` only where missing, `OVERRIDE` always (GSD `defaults.json`).
- `read()` copies the file to `<file>.bak` on every read of an existing file (all modes). `load()` strips a BOM and tolerates only whole-line `//` comments and trailing commas; an unparseable file is copied to `<file>.invalid`, prints a WARN naming it, starts from `{}` and is overwritten (`.bak` is rewritten by every later merge, `.invalid` keeps the original).

### opencode wrapper

`opencode-wrapper.sh`: counts sessions with `flock` on `$XDG_STATE_HOME/llama-swap/sessions.lock`; starts `llama-swap -config ... -listen 127.0.0.1:8090` with `setsid` if `/health` fails; runs the real OpenCode; the last session posts `/api/models/unload`, runs `pkill -x llama-swap` and polls `/health` (`--max-time 1`) until it fails (50 × 0.1 s), so a session started meanwhile starts a fresh llama-swap. Linux only: setup.sh puts the paths into the template single-quote-escaped, with a quoted replacement (bash 5.2 `patsub_replacement` would expand `&`), and replaces an old npm link at `~/.local/bin/opencode` (a symlink resolving into a `node_modules` folder) with the wrapper, with an info line. State and log: `${XDG_STATE_HOME:-~/.local/state}/llama-swap/` (`sessions.lock`, `llama-swap.log`).

`opencode-wrapper.ps1`: a named mutex `ai-coding-setup-llama-swap` (the gate) is held around the health check / start and around the check for other wrappers / unload / stop, not while OpenCode runs; a session started during another's unload waits, then starts a fresh llama-swap (an abandoned gate of a killed wrapper passes to the waiter). Waits up to 5 s for `/health`, unload call with a 90 s timeout, then `Stop-Process -Name llama-swap -Force` and `Wait-Process` (5 s), exits with OpenCode's code. Line 2 is the marker `# ai-coding-setup wrapper`; on both OSes a file without it is never overwritten (`WRAP_NOTICE`; on Linux also a symlink, except the npm link above). The real OpenCode is found by `oc_real` (any candidate whose resolved directory is not the resolved `~/.local/bin` and that has no wrapper marker; its own link is not followed, so a user's link there to a real binary elsewhere on PATH finds that binary, and a link to the wrapper from another PATH folder is skipped) / `Get-OcReal` (full paths, case-insensitive, trailing separator trimmed).

### tests/check.sh

**Purpose**: fast offline suite (needs node and `flock`; uses shellcheck, pwsh and llama-swap if on PATH).
Covers: syntax, shellcheck, PowerShell AST parse, line counts < 600; catalog consistency; merger (all four modes, user entries byte-for-byte, a/b then c); question block; style removal (caveman uninstall gets an empty `HOME` and `OPENCODE_CONFIG_DIR` only, via `env -i` and a fake `npx` on PATH; a user-set `OPENCODE_CONFIG_DIR` is kept); `--dry-run` picks REQ-01..05, 08, 09 and model memory; Strata fallback (REQ-06, fake `strata`; refused id recorded; Strata missing → same notice as setup.ps1, no "refuses"); llama.cpp install with stubbed `gh_assets`/`curl` (install once with marker, other GPU kind reinstalls into a clean folder, failed download keeps the old build and retries, missing `llama-server` reinstalls); merger CRLF+BOM, colon keys, own entry with a catalog id; the review fixes F1-F10 (old Ollama provider, `.invalid`, failed Strata pre-launch saved as pending and relaunched by the next run, a failing stop alone not a failure, `oc_real` with a trailing-slash PATH, symlinked home and a link in `~/.local/bin` to a real binary, rc line order and no rewrite when ours is last, Strata pin and feed, npm link replaced, paths with `'` and `&`, the wrapper waits for llama-swap to go); wrapper (REQ-07 marker, fake curl/setsid/pkill); the same question/style/dry-run checks for setup.ps1 under pwsh (plus `Get-OcReal`, a pending model as default pick, the caveman uninstall environment with its OpenCode dir precedence, restored after, and the Windows wrapper gate with faked cmdlets and a second pwsh holding the mutex).
Not covered: real downloads, GPU detection, the download loop beyond the Strata launch cases (failed, stop failed, pending relaunched), the combined disk warning, ps1 `Resolve-Strata` and llama.cpp install, the Windows wrapper at runtime (only its gate, with faked cmdlets).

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

- Idempotent reruns: remember picks (`choices.conf`/`choices.json`), a rerun only adds models, merge configs instead of overwriting, remove only style plugins this setup installed (`style.conf`/`style.txt`), skip llama-swap when present.
- llama.cpp is reinstalled when `llama-server` is missing or `llama.cpp/variant.txt` (holds the asset regex `want`, e.g. `ubuntu-cuda-12\.[0-9]+-x64`) differs. The new build unpacks into `llama.cpp.new/` and replaces the old folder only after every archive is in; `variant.txt` is written last, so a failed download keeps the old build and the next run retries.
- Ids saved by an earlier run (`LAST_MODELS` / `$lastIds`) need no free disk and are not relaunched through Strata (the check is the saved list, not Strata's data). A failed Strata pre-launch (a failing `launch --stop` alone does not count) warns, skips "ready" and is saved as pending (`LAST_PENDING` / `pending`), not in the saved list: pending ids join `KEEP` / `$keep` (default picks, so `STRONG` stays), but need free disk, count in the disk warning and are launched again; they stay pending until a launch works. "Last time: ..." then says "still to download" instead of "nothing new to download".
- With `--mode`, only earlier ids listed for that mode stay default picks (`KEEP`); the saved list keeps all of them.
- `STRONG` (OpenCode default `local/<id>`, GSD `context_window`) = first catalog strong row among this run's picks plus `KEEP`, never an id Strata refused (`REFUSED` / `$Refused`).
- Combined disk warning: summed `size_gb` of picks not saved by an earlier run vs free disk (warning only, no +3 margin).
- `STRATA` sentinel: `""` (no Strata pick), `false` (missing: `strata_ok` prints "Strata is missing: <id> cannot run." and the fallback picks the next strong row) or the binary path; reset to `""` when no Strata pick remains.
- GitHub API failures die with "Could not reach the GitHub API for llama.cpp/llama-swap." `gh_assets`/`Get-GhAssets` scans the newest 10 releases unauthenticated.
- No timeouts on model requests: 2147483647 ms (largest timer value).
- caveman removal: its uninstaller cannot be limited to one agent, so it runs with every agent home it reads (v5.1.0: `HOME`/`USERPROFILE`, `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `COPILOT_HOME`, `GEMINI_CLI_HOME`, `HERMES_HOME`, `OPENCLAW_WORKSPACE`, `CAVEMAN_HOME`, `GROK_HOME`, `CONTINUE_GLOBAL_DIR`, `AIDER_DESK_HOME_DIR`, `IFLOW_HOME`, `CRUSH_SKILLS_DIR`, `XDG_CONFIG_HOME`, `APPDATA`, `LOCALAPPDATA`) on the empty `no-claude` dir (Linux: `env -i`, Windows: set and restored) and `OPENCODE_CONFIG_DIR` where the install put it (the user's value, on Windows else `XDG_CONFIG_HOME\opencode`, else the `opencode.json` dir). On failure it warns that the plain `--uninstall` removes caveman from every agent.
- Known limits are marked `# shortcut:` comments.
- Pins: caveman `v5.1.0`, Strata installer `v0.2.36` (`STRATA_REF` / `$StrataRef`, `releases/download/<tag>/install.sh|ps1`, with `STRATA_FEED` set to that release folder so the installer downloads the same release, not latest), nvm `v0.40.3`, `@opencode/cli@2`, `bmad-method@7`, `@opengsd/gsd-core@1`, Node ≥ 22 (24 with GSD). llama.cpp and llama-swap take the newest release at install time (llama-swap is then kept; llama.cpp only changes with the variant).
- Shell helpers: `info ok warn die step`; `ask` reads `/dev/tty` and returns defaults with `--yes` or no TTY.

## Gotchas

- setup.sh (599) and setup.ps1 (599) sit at the check's 600-line limit: compress before adding.
- Port 8090 is hardcoded in both scripts (twice each) and both wrapper templates; keep them in sync.
- A broken `nvidia-smi` makes an NVIDIA machine CPU only (sh warns; ps1 sets `$SmiFailed` and skips NVIDIA registry cards).
- A dry run still creates the data, config and bin dirs.
- Every change to the installer logic must be made twice (sh and ps1) and usually in README too. `models.tsv`, `merge-config.js` are shared.
- Tests cut source by marker text: keep `if [ -z "$STYLE" ]`, the "GSD runs parallel subagents" line, `style_on()` … `echo "$STYLE_WANT" >"$STYLE_STATE"`, the one-line catalog helpers from `row() ` to the closing `}` of `strata_fallback` (keep `strata_ok` one line), `LLAMA_SERVER="$LC_DIR/llama-server"` … the first column-0 `fi` (the test pins `variant.txt` values and the `curl -fL#` shape), `WRAP_NOTICE=""` … `fi`, `step "Downloading models` … the `>"$CHOICES"` line, `for rc in` … `done`, the one-line `oc_real()`, the helper heredoc lines (smoke.sh), and in setup.ps1 the one-line `function Get-OcReal`, `$StrataRef = '...'`, `if (-not $Style)` and `$styleState = ` … `Write-Utf8NoBom $styleState`.
- Header of setup.sh is the `--help` text; `usage()` prints a fixed line range. setup.ps1 prints its first 21 lines.
- The Linux wrapper's `pkill -x llama-swap` stops every llama-swap of the user, also one started by hand.
- `~/.local/bin` must come before npm's bin dir on PATH, else `opencode` runs OpenCode without llama-swap.
- Intel GPUs are not detected (CPU rows only).
- `merge-config.js` rewrites `.bak` each call, so after several merges `.bak` is not the user's original; an unparseable original is kept in `.invalid`.
- The fish conf file is overwritten on every run.
- `setup.cmd` always `pause`s and does not propagate the exit code. Fish gets the PATH from `fish/conf.d/ai-coding-setup.fish`, bash/zsh from an existing rc file only.

## Navigation Guide

- **Add a model**: a row per hardware band in `models.tsv` (position = priority), README typical-picks table if it changes a recommendation, test expectations in `tests/check.sh` (REQ-08 hardcodes compact size + 3) and `check.yml`.
- **Add an engine**: `runs_on`/`Get-RunsOn`, the engine regex in `tests/check.sh`, the install section, fit check and fallback (`strata_ok`/`Test-Strata`, `strata_fallback`/`Resolve-Strata` style), the llama-swap entry builder in both scripts, the download step, verification.
- **Add a workflow**: `--workflow` validation and `WF_NAME`/`INIT_CMDS` case, helper heredoc, project loop, verification, summary, README, smoke step; keep the "GSD runs parallel subagents" marker last in the question block.
- **Bump a pin**: `OC_PKG` in setup.sh (smoke.sh reads it, format `^OC_PKG="..."$`) and the inlined `@opencode/cli@2` in setup.ps1; bmad/gsd pins in the helper heredocs of both scripts; nvm only in setup.sh; README. Then run `tests/smoke.sh`.
- **Run checks**: `bash tests/check.sh` (offline), `bash tests/smoke.sh` (network, Node 24+).
