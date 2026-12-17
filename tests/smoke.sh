#!/usr/bin/env bash
# Slow check with network: installs from npm what setup.sh installs and runs it, all in a temp folder.
# Catches upstream breaks the fast checks cannot see (a new major version, a new npm policy).
# Uses the helpers and package pins from setup.sh itself. Needs Node 24+ and npm; no Ollama, no sudo.
# Usage: bash tests/smoke.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
FAIL=0
pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAIL=$((FAIL+1)); }
# Everything the tools write goes into $T
export HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" XDG_DATA_HOME="$T/home/.local/share" \
  XDG_STATE_HOME="$T/home/.local/state" XDG_CACHE_HOME="$T/home/.cache"
mkdir -p "$XDG_CONFIG_HOME/ai-coding-setup" "$T/bin" "$T/proj"
git -C "$T/proj" init -q
heredoc() { S="$1" awk 'index($0, ENVIRON["S"]) {f=1; next} f && $0 == "EOF" {exit} f' setup.sh; }

echo "Workflow helpers (OpenCode target)"
heredoc 'cat >"$BIN_DIR/bmad-init" <<'"'"'EOF'"'" >"$T/bin/bmad-init"
heredoc 'cat >"$BIN_DIR/gsd-init" <<'"'"'EOF'"'" >"$T/bin/gsd-init"
echo 'BMAD_TOOLS=opencode' >"$XDG_CONFIG_HOME/ai-coding-setup/bmad.conf"
echo 'GSD_FLAGS=--opencode' >"$XDG_CONFIG_HOME/ai-coding-setup/gsd.conf"
if bash "$T/bin/bmad-init" "$T/proj" >"$T/bmad.log" 2>&1 && [ -d "$T/proj/.agents/skills/bmad" ]; then pass "bmad-init installs BMAD skills"
else fail "bmad-init installs BMAD skills"; tail -15 "$T/bmad.log"; fi
if bash "$T/bin/gsd-init" "$T/proj" >"$T/gsd.log" 2>&1 && [ -d "$T/proj/.opencode/gsd-core" ]; then pass "gsd-init installs GSD for OpenCode"
else fail "gsd-init installs GSD for OpenCode"; tail -15 "$T/gsd.log"; fi

echo "OpenCode"
OC_PKG=$(sed -n 's/^OC_PKG="\(.*\)"$/\1/p' setup.sh)
if npm install -g --prefix "$T/oc" --allow-scripts="${OC_PKG%@*}" "$OC_PKG" >"$T/oc.log" 2>&1 \
  && grep -qE '^(opencode )?v?2\.' <<<"$("$T/oc/bin/opencode" --version 2>&1)"; then pass "$OC_PKG installs and runs"
else fail "$OC_PKG installs and runs"; tail -15 "$T/oc.log"; "$T/oc/bin/opencode" --version 2>&1 | head -3; fi
# The config setup.sh writes (V1 keys) must still load: the model it sets is listed (no Ollama needed)
awk '/^cat >"\$CFG_JS" <<'"'"'JS'"'"'$/{f=1;next} /^JS$/{f=0} f' setup.sh >"$T/merge.js"
MODE=opencode CFG_FILE="$XDG_CONFIG_HOME/opencode/opencode.json" OLLAMA_URL=http://127.0.0.1:11434 \
  MODEL_ALIAS=local-coder CTX=65536 node "$T/merge.js"
if grep -qx 'ollama/local-coder' <<<"$(timeout 300 "$T/oc/bin/opencode" models --standalone 2>&1)"; then pass "OpenCode loads the setup's config"
else fail "OpenCode loads the setup's config"; fi

echo
if [ "$FAIL" -eq 0 ]; then echo "All smoke checks passed"; else echo "$FAIL smoke check(s) failed"; exit 1; fi
