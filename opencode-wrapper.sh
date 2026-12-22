#!/bin/sh
# ai-coding-setup wrapper
# Runs OpenCode (@OPENCODE@) with llama-swap (on-demand local models) while any opencode session is open.
# A model starts on its first request; when the last session exits, the running model and llama-swap stop.
# setup.sh writes this file to ~/.local/bin/opencode; a rerun overwrites it only while the line above is in it.
set -u
PORT=8090
URL="http://127.0.0.1:$PORT"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/llama-swap"
mkdir -p "$STATE"

# Every session holds a shared lock; whoever can take it exclusively at exit is the last one out.
exec 9>"$STATE/sessions.lock"
flock -s 9

# One session at a time checks and starts: two opened together would both find no /health and start llama-swap twice.
exec 8>"$STATE/start.lock"
flock 8
if ! curl -sf -o /dev/null "$URL/health"; then
  setsid '@LLAMA_SWAP@' -config '@CONFIG@' -listen "127.0.0.1:$PORT" \
    >"$STATE/llama-swap.log" 2>&1 </dev/null 8>&- 9>&- &
  for _ in $(seq 50); do curl -sf -o /dev/null "$URL/health" && break; sleep 0.1; done
fi
exec 8>&-

cleanup() {
  flock -u 9
  flock -n -x 9 || return 0   # another opencode session still open
  curl -sf -o /dev/null -X POST --max-time 90 "$URL/api/models/unload" || true   # runs each model's stop (Strata's cmdStop)
  pkill -x llama-swap 2>/dev/null || true
  # Wait until it is gone (max 5 s): a session started meanwhile then finds no /health and starts a fresh one.
  for _ in $(seq 50); do curl -sf -o /dev/null --max-time 1 "$URL/health" || break; sleep 0.1; done
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 143' TERM

'@OPENCODE@' "$@" 9>&-   # keep the lock in this shell only, not in anything opencode leaves running
