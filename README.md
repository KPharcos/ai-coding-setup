# Local AI coding setup

One installer per OS. It sets up a local model plus a free coding agent, ready for BMAD.

| | Windows 10/11 | Linux |
|---|---|---|
| Start | double-click `setup.cmd` | `bash setup.sh` |
| Preview only | `setup.cmd -DryRun` | `bash setup.sh --dry-run` |
| No questions | `setup.cmd -Yes` | `bash setup.sh --yes` |

## What it does

1. **Detects hardware** (RAM, NVIDIA/AMD VRAM, free disk) and picks the **fastest model that
   still works with BMAD** (tool calling + 32k-64k context). Thinking is off or minimal everywhere.

   | Model | Size | Thinking | Typical pick |
   |---|---|---|---|
   | `qwen3-coder-next` | ~52 GB | none | 128 GB RAM, no big GPU |
   | `qwen3-coder:30b` | 19 GB | none | 24 GB GPU, or 32-64 GB RAM |
   | `qwen3.6:35b` | 24 GB | off | manual choice |
   | `qwen3.8:27b` | 18 GB | off | manual choice (dense, GPU only) |
   | `gpt-oss:20b` | 14 GB | low | 16 GB RAM + 8 GB GPU |
   | `qwen3.5:9b` | 6.6 GB | off | 8-12 GB GPU |
   | `granite4:tiny-h` | 4.2 GB | none | weak PC: 16-24 GB RAM, no GPU |
   | `granite4:micro-h` | 1.9 GB | none | 8-12 GB RAM, Quick Flow only |

   A model that fits fully in VRAM wins over a bigger one split onto the CPU (speed first).
   You can accept the pick, choose another number, or type any Ollama tag.

   **GPU driver check** first: an NVIDIA card needs driver 550+ (570+ for cards older than RTX 20xx;
   Windows 551.61+), an AMD card the amdgpu/ROCm v7 driver. If the driver is missing or too old it prints
   the install command for your distro (or the download page on Windows), and asks whether to go on
   with CPU only; the model is then sized for the CPU. Install the driver, reboot and rerun for GPU speed.
2. Installs **Ollama**, tunes it for speed (flash attention, q8 KV cache, model kept loaded, one slot),
   pulls the model and creates the alias **`local-coder`** with a fixed context.
   Then a **BMAD check** runs: does the model call tools, how many tokens/s does it make, and how much
   of it sits on the GPU. **Under 10 tokens/s it switches automatically** (asks first, `--yes` accepts):
   first the same model with a 32k context (if it spills out of VRAM), then the next faster model that fits,
   always with 32k context, until it is fast enough or nothing faster fits. The slow model can be
   deleted to free disk (default yes). It also warns if the model does not call tools or Ollama ignores the GPU.
   On weak machines it suggests OpenCode (Claude Code's own prompt needs 64k+ context).
3. Installs **Claude Code** and/or **OpenCode**, points them at `local-coder` and switches thinking off.
   - Claude Code: `claude-local` launcher (plain `claude` keeps the Anthropic login, unless you choose otherwise).
   - OpenCode: `~/.config/opencode/opencode.json` (existing settings are kept, `.bak` backup).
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
5. Adds the **Context7** MCP server (API key optional).
6. Installs **Cartographer** and **review-report** (Claude Code plugins; skill folders for OpenCode).
7. Creates **`bmad-init [dir]`**, which installs BMAD Method (bmm module) into a project, and optionally runs it for the projects you name.
8. Linux only, optional: **colibri** (huge MoE models streamed from disk; experimental, slow).
9. **Checks the installation** at the end: git, Node 22+, Ollama server, the model, GPU use, Claude Code,
   OpenCode and its config, uv, bmad-init. Each line says ok or FAILED. System packages (curl, git, python3,
   zstd) are checked and installed at the start.

## Daily use

```
cd my-project
bmad-init                 # once per project
claude-local              # or: opencode
> bmad-help
```

Tips: use the Quick Flow track, start a fresh chat per story, keep stories small.
For large cross-file changes a cloud model still does better.

## Requirements

- Windows: winget (App Installer), normal user account (UAC prompts may appear).
- Linux: sudo for Ollama and system packages; apt, dnf, pacman or zypper.
- Logs: `%LOCALAPPDATA%\ai-coding-setup\` or `~/.local/share/ai-coding-setup/`.
