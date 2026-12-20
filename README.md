# Local AI coding setup

One installer per OS. It sets up a local model plus a free coding agent, ready for BMAD or GSD.

| | Windows 10/11 | Linux |
|---|---|---|
| Start | double-click `setup.cmd` | `bash setup.sh` |
| Preview only | `setup.cmd -DryRun` | `bash setup.sh --dry-run` |
| No questions | `setup.cmd -Yes` | `bash setup.sh --yes` |
| Pick the stack | `setup.cmd -Agent opencode -Style ponytail -Workflow gsd` | `bash setup.sh --agent opencode --style ponytail --workflow gsd` |

The installer asks three choices (Enter = default, the lightest option):

| Choice | Options | Default |
|---|---|---|
| Coding agent | Claude Code, OpenCode, both | both (OpenCode on weak PCs) |
| Agent style | **caveman** (short replies, fewer output tokens), **ponytail** (smallest code change), both, none | caveman |
| Workflow | **BMAD Method** (step by step), **GSD** - Get Shit Done (parallel subagents), both | BMAD |

On a rerun, your last picks are the defaults (also with `--yes` / `-Yes`), the model included, so nothing new
is downloaded; flags still override them.

Why these defaults: on a local model, generating output is the slow part, and caveman cuts it.
GSD runs subagents in parallel with big contexts; Ollama here serves one request at a time, so they queue.

## What it does

1. **Detects hardware** (RAM, NVIDIA/AMD VRAM, free disk) and picks the **fastest model that
   still works with BMAD** (tool calling + 32k-64k context). Thinking is off or minimal everywhere.

   | Model | Size | Thinking | Typical pick |
   |---|---|---|---|
   | `qwen3-coder-next` | ~52 GB | none | 128 GB RAM, no big GPU |
   | `hf.co/bartowski/Qwen4-35B-A3B-GGUF:IQ3_XXS` | 28.8 GB | off | 8-16 GB GPU + 32 GB RAM (3-bit Qwen4; uses ~22 GB, it reads its n-gram tables from disk) |
   | `qwen3-coder:30b` | 19 GB | none | 24 GB GPU, or 32-64 GB RAM without a GPU |
   | `qwen3.6:35b` | 24 GB | off | manual choice |
   | `qwen4:35b-a3b` | 37 GB | off | manual choice (uses ~27 GB, slower than the 3-bit below) |
   | `qwen3.8:27b` | 18 GB | off | manual choice (dense, GPU only) |
   | `gpt-oss:20b` | 14 GB | low | 16 GB RAM + 8 GB GPU |
   | `qwen3.5:9b` | 6.6 GB | off | 8-12 GB GPU |
   | `granite4:tiny-h` | 4.2 GB | none | weak PC: 16-24 GB RAM, no GPU |
   | `granite4:micro-h` | 1.9 GB | none | 8-12 GB RAM, `/bmad-build` only |

   A model that fits fully in VRAM wins over a bigger one split onto the CPU (speed first).
   You can accept the pick, choose another number, or type any Ollama tag.

   **GPU driver check** first: an NVIDIA card needs driver 550+ (570+ for cards older than RTX 20xx;
   Windows 551.61+), an AMD card the amdgpu/ROCm v7 driver. If the driver is missing or too old it prints
   the install command for your distro (or the download page on Windows), and asks whether to go on
   with CPU only; the model is then sized for the CPU. Install the driver, reboot and rerun for GPU speed.
2. Installs **Ollama**, tunes it for speed (flash attention, q8 KV cache, model kept loaded, one slot),
   pulls the model and creates the alias **`local-coder`** with a fixed context. On a rerun with the same
   settings it skips this (Linux: no sudo prompt, no service restart, the loaded model stays).
   Then a **BMAD check** runs: does the model call tools, how many tokens/s does it make, and how much
   of it sits on the GPU. **Under 10 tokens/s it switches automatically** (asks first, `--yes` accepts):
   first the same model with a 32k context (if it spills out of VRAM), then the next faster model that fits,
   always with 32k context, until it is fast enough or nothing faster fits. The slow model can be
   deleted to free disk (default yes). It also warns if the model does not call tools or Ollama ignores the GPU.
   On weak machines it suggests OpenCode (Claude Code's own prompt needs 64k+ context).
3. Installs **Claude Code** and/or **OpenCode**, points them at `local-coder` and switches thinking off.
   - Claude Code: `claude-local` launcher (plain `claude` keeps the Anthropic login, unless you choose otherwise).
   - OpenCode: **V2** from npm `@opencode/cli@2` (V1 `opencode-ai` is legacy; an npm-installed V1 is replaced).
     Config in `~/.config/opencode/opencode.json` (existing settings are kept, `.bak` backup).
   - **All permissions by default**, no prompts: `claude-local` runs with `--dangerously-skip-permissions`
     (and `defaultMode: bypassPermissions` if local is your default); OpenCode gets an allow-all rule.
     Your own OpenCode rules stay after it and still win.
   - OpenCode permissions are written in the **V1 format** (`"permission": {...}`), which OpenCode V1 and V2
     both read. The V2 `permissions` array made V1 fail with "V2 permissions are not supported by OpenCode V1";
     rerunning the setup converts an existing array (yours too) to the V1 format.
   - OpenCode **Code Mode is off** (`execute` denied): local models write Node code there (`import fs`)
     and fail with "Cannot import ... isn't available in Code Mode". Tools are called directly instead.
4. **No timeouts** anywhere, slow PCs may take as long as they need:
   Ollama (`OLLAMA_LOAD_TIMEOUT=0`, `OLLAMA_KEEP_ALIVE=-1`), OpenCode (request, header and SSE chunk
   timeouts at the maximum, about 24 days), Claude Code (API, stream idle, subagent, Bash and MCP timeouts).
   Note: a command that never ends (e.g. a dev server) is not stopped by the agent either; press Esc / Ctrl+C.
5. Adds the **Context7** MCP server (API key optional; typing it is not shown).
6. Installs the **agent style** you picked:
   - caveman (pinned to release `v5.1.0`, normal level): Claude Code plugin `caveman@caveman`; for OpenCode the
     caveman installer (`npx github:JuliusBrussee/caveman#v5.1.0 -- --only opencode`), which adds a `plugin`
     entry to `opencode.json`.
   - ponytail: Claude Code plugin `ponytail@ponytail`; for OpenCode a `plugin` entry `@dietrichgebert/ponytail`
     (the V1 key, which OpenCode V2 reads too).
   - Rerun with another style: the style plugins the setup installed earlier and you no longer pick are removed
     (it remembers them in `style.conf` / `style.txt`). Plugins you installed yourself are left alone.
7. Installs **Cartographer** and **review-report** (Claude Code plugins; skill folders for OpenCode).
8. Creates the **workflow helper** (both with `--workflow both`), and optionally runs it for the projects you name:
   - BMAD: **`bmad-init [dir]`** installs BMAD Method v7 (method module) into a project; name and languages are asked by `bmad setup`.
   - GSD: **`gsd-init [dir]`** installs GSD (`@opengsd/gsd-core@1`) into the project's `.claude/` and/or `.opencode/`.
     GSD needs Node 24+, so the setup installs that instead of 22. It also saves GSD defaults in
     `~/.gsd/defaults.json` for a local model: sequential execution (`parallelization: false`, Ollama serves one
     request at a time), `model_profile: inherit` (all agents use the local model) and no subagent timeout
     (GSD's default is 5 minutes). Keys you set yourself are kept. `context_window` is set to the model's real
     context on every run (GSD assumes 200k otherwise).
9. Linux only, optional: **colibri** (huge MoE models streamed from disk; experimental, slow).
10. **Checks the installation** at the end: git, Node 22+ (24+ for GSD), Ollama server, the model, GPU use,
   Claude Code, OpenCode and its config, uv, the style plugins, bmad-init or gsd-init. Each line says ok or FAILED.
   System packages (curl, git, python3, zstd) are checked and installed at the start.

## Daily use

BMAD:

```
cd my-project
bmad-init                 # once per project
claude-local              # or: opencode
> bmad setup
```

Tips: small changes go to `/bmad-build <what to change>`; start a fresh chat per story, keep stories small.

GSD:

```
cd my-project
gsd-init                  # once per project
claude-local              # or: opencode
> /gsd-new-project        # or /gsd-onboard for existing code
```

Tips: start a fresh chat per phase, keep phases small.
For large cross-file changes a cloud model still does better.

## Checks for changes

`bash tests/check.sh` runs fast checks without installing anything: syntax and shellcheck, the PowerShell
parser (if `pwsh` is on PATH), the config merger, the question and rerun logic, style plugin removal and the
model memory (through `--dry-run`, for both scripts).

GitHub Actions (`.github/workflows/check.yml`) runs the same checks on Linux, and on Windows it parses
`setup.ps1` with Windows PowerShell 5.1 and runs its dry run, including model memory.

`bash tests/smoke.sh` (network, about 30 s, no sudo) installs what the setup installs from npm into a temp
folder and runs it: `bmad-init`, `gsd-init`, OpenCode and the config the setup writes. GitHub Actions
(`.github/workflows/smoke.yml`) runs it every Monday on the newest Node and npm, so an upstream release that
breaks the setup shows up even when nothing here changed. BMAD, GSD and OpenCode are pinned to their major
version; a new major is a deliberate upgrade: bump the pin, run the smoke test.

## Requirements

- Windows: winget (App Installer), normal user account (UAC prompts may appear).
- Linux: sudo for Ollama and system packages; apt, dnf, pacman or zypper.
- Logs: `%LOCALAPPDATA%\ai-coding-setup\` or `~/.local/share/ai-coding-setup/`.
