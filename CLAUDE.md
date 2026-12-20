## Codebase Overview

Installer for a local AI coding setup: detects hardware, picks and benchmarks an Ollama model, installs Claude Code and/or OpenCode pointed at it, plus style plugins, a BMAD/GSD workflow helper, Context7 MCP and extras. `setup.sh` (Linux) and `setup.ps1` (Windows PowerShell 5.1) are parallel ports: logic changes go into both, and usually README.

**Stack**: bash, Windows PowerShell 5.1, embedded Node.js scripts (`bench.js`, `merge-config.js`), Ollama, npm, winget/systemd.
**Structure**: two installer scripts at the root, `tests/check.sh` (offline) and `tests/smoke.sh` (network), GitHub Actions in `.github/workflows/`.

For detailed architecture, see [docs/CODEBASE_MAP.md](docs/CODEBASE_MAP.md).
