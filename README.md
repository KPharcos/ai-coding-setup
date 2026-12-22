# Local AI coding setup

One installer per OS. It sets up local models behind **llama-swap** and the free coding agent **OpenCode**,
ready for BMAD or GSD.

| | Windows 10/11 | Linux |
|---|---|---|
| Start | double-click `setup.cmd` | `bash setup.sh` |
| Preview only | `setup.cmd -DryRun` | `bash setup.sh --dry-run` |
| No questions | `setup.cmd -Yes` | `bash setup.sh --yes` |
| Pick the stack | `setup.cmd -Style ponytail -Workflow gsd -Model qwen3.5-9b-q4` | `bash setup.sh --style ponytail --workflow gsd --model qwen3.5-9b-q4` |
| Only CPU models | `setup.cmd -Mode cpu` | `bash setup.sh --mode cpu` |

The installer asks three choices (Enter = default):

| Choice | Options | Default |
|---|---|---|
| Agent style | **caveman** (short replies, fewer output tokens), **ponytail** (smallest code change), both, none | caveman |
| Workflow | **BMAD Method** (step by step), **GSD** - Get Shit Done (parallel subagents), both | BMAD |
| Models | one or more numbers (or ids) from the list it prints | the recommended strong + fast pair |

On a rerun your last picks are the defaults (also with `--yes` / `-Yes`), so nothing new is downloaded;
flags still override them. A rerun only **adds** models, it never removes one.

Why these defaults: on a local model, generating output is the slow part, and caveman cuts it.
GSD runs subagents in parallel with big contexts; a local model serves one request at a time, so they queue.

It installs only OpenCode and what OpenCode needs. It does not install or touch Ollama, Claude Code or Copilot,
and it never uninstalls what an earlier version of this setup installed (an old Ollama keeps running until you
remove it yourself).

## What it does

1. **Detects hardware**: RAM, NVIDIA VRAM (`nvidia-smi`), AMD VRAM, free disk. An NVIDIA card without a working
   driver counts as CPU only (warning printed). `--simulate RAM,VRAM[,DISK]` fakes it for testing.
2. **Shows the model catalog** [`models.tsv`](models.tsv) for this machine. Each row is a model for one hardware
   band: `gpu` (all on the GPU), `hybrid` (GPU + RAM, MoE experts in RAM) or `cpu`, with its role (`strong` =
   the default agent model, `fast` = a smaller second model), engine, minimum VRAM and RAM, size and context.
   The order is the priority: the first fitting strong row and the first fitting fast row are recommended.
   A row whose files do not fit on the disk is shown as `disk` and skipped. If nothing fits, the smallest
   row is shown as "does not fit" and the setup stops. `--model id,id` picks rows directly (an unknown id
   lists the valid ones), `--mode gpu|cpu|hybrid` offers one kind only.

   | Typical machine | Recommended |
   |---|---|
   | 8 GB NVIDIA + 32 GB RAM | `qwen4-35b-a3b-compact` (Strata) + `qwen3.5-9b-q4` |
   | 24 GB GPU + 32 GB RAM | `qwen4-35b-a3b-balanced` (Strata) + `qwen3.8-27b-q4` |
   | 16 GB RAM, no GPU | `qwen3.5-9b-cpu` + `granite-4.0-h-tiny` |
   | 64 GB RAM, no GPU | `qwen3-coder-next` + `qwen3-coder-30b-cpu` |
   | 4 GB RAM | `qwen3.5-2b` + `qwen3.5-0.8b` (only small, single-file tasks) |

3. Installs **OpenCode V2** from npm (`@opencode/cli@2`; an npm-installed V1 `opencode-ai` is replaced).
4. Installs **llama.cpp** (newest release build: CUDA for NVIDIA, Vulkan for AMD, CPU otherwise) into
   `~/.local/share/ai-coding-setup/llama.cpp` (Windows: `%LOCALAPPDATA%\ai-coding-setup\llama.cpp`) and
   **llama-swap** into `~/.local/bin`. llama-swap is skipped when already there; llama.cpp is installed again
   only when the build variant changes (new GPU or driver) or an earlier download did not finish.
5. Installs **Strata** with its official installer (pinned to release `v0.2.36`), only when a Strata row is
   picked. Strata's own `--plan` check runs first; if it refuses the machine or has no engine for the graphics card
   (Radeon before RX 6000, NVIDIA before GTX 10), the next fitting strong row is used
   instead.
6. **Downloads the picked models** now (llama.cpp: `llama download -hf ...` into the Hugging Face cache;
   Strata: one launch and stop), so the first request only loads the model. A Strata model whose launch fails is
   remembered as pending, not as installed: it stays a default pick (and the default model) on the next run,
   which launches it again until a launch works (the first OpenCode request also tries). A run with `--model`
   that does not name it keeps it pending, but makes a picked or installed model the default. Leave it out when
   the setup asks for models, or have it replaced (Strata refuses it or is missing), and later runs no longer
   retry it or make it the default; an entry already written to the configs stays. A failing stop after a
   good launch does not count as a failure.
7. **Writes the configs**, keeping what you have (`.bak` backups). A config file that cannot be parsed is
   copied to `<file>.invalid` (a warning names it) before the setup starts it fresh; later merges do not touch
   that copy.
   - `~/.config/llama-swap/config.yaml`: one entry per picked model; your own entries stay byte for byte
     (line endings and BOM too). An entry of yours named like a catalog id is kept and used, with a warning.
     `globalTTL: 1800` unloads an idle model after 30 minutes, `healthCheckTimeout: 600` gives a first start time.
   - `~/.config/opencode/opencode.json`: a provider `local` (llama-swap at `http://127.0.0.1:8090/v1`) with
     every picked model as `local/<id>`; the strong pick is the default model and the small model (one model
     slot, so no swapping mid-session). Your own keys and providers are kept. Background compaction and the
     title agent are switched off on every run, also when you turned them on (they would queue behind the main
     request); the setup prints each value it replaces. Context7 MCP is added. The `ollama` provider
     an older version of this setup wrote (only the model `local-coder`) is removed; any other `ollama` provider stays.
   - **All permissions by default**, in the V1 format (`"permission": {...}`) that OpenCode V1 and V2 both
     read; your own rules stay after it and still win. **Code Mode is off** (`execute` denied): local models
     write Node code there and fail.
   - **No timeouts** on model requests (OpenCode request, header and chunk timeouts at the maximum).
8. Writes the **`opencode` wrapper** in `~/.local/bin` (Windows: `opencode.cmd`), first on PATH. It starts
   llama-swap on `127.0.0.1:8090` when the first OpenCode session starts and unloads the model and stops
   llama-swap when the last one ends. A session started while the last one is stopping gets a fresh llama-swap:
   on Linux the stopping session waits (up to 5 s) until llama-swap is gone; on Windows starting and stopping share
   one gate (a named mutex), so the new session waits until the old one has stopped llama-swap. A file there without the line `# ai-coding-setup wrapper` (your own wrapper or a
   symlink) is never overwritten; the setup prints how to switch instead. Only an old npm link (a symlink into a
   `node_modules` folder) is replaced by the wrapper. On Linux the line
   `export PATH="$HOME/.local/bin:$PATH"  # ai-coding-setup PATH` is moved to the end of an existing `~/.bashrc`
   and `~/.zshrc` on every run, after PATH lines added since (nvm's, for one); a file that already ends with it
   is left untouched; fish gets
   `fish/conf.d/ai-coding-setup.fish`.
9. Installs the **agent style** you picked, for OpenCode:
   - caveman (pinned to release `v5.1.0`): the caveman installer adds a `plugin` entry to `opencode.json`.
   - ponytail: a `plugin` entry `@dietrichgebert/ponytail`.
   - Rerun with another style: the style plugins the setup installed earlier and you no longer pick are removed
     (remembered in `style.conf` / `style.txt`). Plugins you installed yourself are left alone. caveman's
     uninstaller cannot be limited to one agent, so it runs with an empty home folder and sees only OpenCode's
     config folder (your `OPENCODE_CONFIG_DIR` if set, on Windows else `XDG_CONFIG_HOME\opencode`, where the
     caveman installer put it): Claude Code, Codex, Copilot and other agents keep their caveman. If that fails,
     the setup warns; `npx -y github:JuliusBrussee/caveman -- --uninstall` would remove it from every agent.
10. Installs **Cartographer** and **review-report** as OpenCode skills (plus `uv` to run Cartographer).
11. Creates the **workflow helper** (both with `--workflow both`), and optionally runs it for the projects you name:
   - BMAD: **`bmad-init [dir]`** installs BMAD Method v7 (method module, OpenCode) into a project.
   - GSD: **`gsd-init [dir]`** installs GSD (`@opengsd/gsd-core@1`) into the project's `.opencode/`.
     GSD needs Node 24+. It also saves GSD defaults in `~/.gsd/defaults.json` for a local model: sequential
     execution (`parallelization: false`), `model_profile: inherit` and no subagent timeout;
     `context_window` follows the strong model. These replace your own values on every run (the setup prints each
     one); your other keys are kept.
12. **Checks the installation** at the end: Node, OpenCode 2, llama-server, llama-swap, Strata (if used), the
   wrapper, the OpenCode config, one llama-swap entry per model, the helpers and the style plugins. On Windows it
   also warns when another `opencode` on the system PATH (nvm-windows, for one) comes before the wrapper.

## Daily use

BMAD:

```
cd my-project
bmad-init                 # once per project
opencode
> bmad setup
```

Tips: small changes go to `/bmad-build <what to change>`; start a fresh chat per story, keep stories small.

GSD:

```
cd my-project
gsd-init                  # once per project
opencode
> /gsd-new-project        # or /gsd-onboard for existing code
```

Tips: start a fresh chat per phase, keep phases small.
For large cross-file changes a cloud model still does better.

## Checks for changes

`bash tests/check.sh` runs fast checks without installing anything: syntax and shellcheck, the PowerShell
parser (if `pwsh` is on PATH), the model catalog, the config merger (llama-swap entries kept and added,
OpenCode providers kept), the question and rerun logic, style plugin removal, the model picks for typical
machines (through `--dry-run`, for both scripts), the Strata fallback and the `opencode` wrapper (with fakes).

GitHub Actions (`.github/workflows/check.yml`) runs the same checks on Linux, and on Windows it parses
`setup.ps1` with Windows PowerShell 5.1 and runs its dry run with simulated hardware.

`bash tests/smoke.sh` (network, about a minute, no sudo, no models) installs what the setup installs from npm
into a temp folder and runs it: `bmad-init`, `gsd-init`, OpenCode and the config the setup writes (OpenCode must
list the `local/<id>` models). GitHub Actions (`.github/workflows/smoke.yml`) runs it every Monday on the newest
Node and npm. BMAD, GSD and OpenCode are pinned to their major version; a new major is a deliberate upgrade:
bump the pin, run the smoke test.

## Requirements

- Windows: winget (App Installer), normal user account.
- Linux: curl, git, tar, flock (the setup installs missing ones with sudo: apt, dnf, pacman or zypper).
  Node.js comes from nvm, everything else installs per user.
- Disk: the model sizes in the list plus 3 GB.
- Logs: `%LOCALAPPDATA%\ai-coding-setup\` or `~/.local/share/ai-coding-setup/`.
