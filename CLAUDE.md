## Codebase Overview

Installer for a local AI coding setup: detects hardware, offers models from `models.tsv` that fit, installs OpenCode, llama.cpp and llama-swap (Strata when picked), downloads the models, writes the llama-swap and OpenCode configs and an `opencode` wrapper, plus style plugins, a BMAD/GSD workflow helper, Context7 MCP and extras. It never installs or touches Ollama, Claude Code or Copilot. `setup.sh` (Linux) and `setup.ps1` (Windows PowerShell 5.1) are parallel ports: logic changes go into both, and usually README.

**Stack**: bash, Windows PowerShell 5.1, Node.js (`merge-config.js`), llama.cpp, llama-swap, Strata, npm, winget.
**Structure**: two installer scripts at the root sharing `models.tsv`, `merge-config.js` and the `opencode-wrapper.*` templates; `tests/check.sh` (offline) and `tests/smoke.sh` (network), GitHub Actions in `.github/workflows/`.

For detailed architecture, see [docs/CODEBASE_MAP.md](docs/CODEBASE_MAP.md).
