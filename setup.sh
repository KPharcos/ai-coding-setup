#!/usr/bin/env bash
# =============================================================================
#  Local AI coding setup (Linux)
#  OpenCode + llama-swap + llama.cpp (Strata where it fits) + local models
#  + caveman/ponytail + BMAD Method or GSD + Context7 MCP + Cartographer + review-report
#
#  Usage:
#    bash setup.sh                 # interactive
#    bash setup.sh --dry-run       # only detect hardware and show the model pick
#    bash setup.sh --yes           # accept every default, no questions
#
#  Options:
#    -y, --yes                 accept all defaults (non-interactive)
#    --style caveman|ponytail|both|none   agent style (default caveman)
#    --workflow bmad|gsd|both  project workflow (default bmad)
#    --model <id>[,<id>...]    models from models.tsv (default: the recommended strong + fast pair)
#    --mode gpu|cpu|hybrid     offer only models of this kind
#    --project <dir>           install the workflow into this project (repeatable)
#    --context7-key <key>      Context7 API key (optional, higher rate limits)
#    --no-extras               skip Cartographer and review-report
#    --dry-run                 detect hardware, print recommendation, exit
#    --simulate RAM,VRAM[,DISK] fake hardware in GB (for testing the picker)
#    -h, --help
# =============================================================================
set -euo pipefail

SCRIPT_VERSION="2.0.0"
CONTEXT7_URL="https://mcp.context7.com/mcp"
CAVEMAN_REF="v5.1.0"  # shortcut: caveman pinned to a release tag, bump it to upgrade
STRATA_REF="v0.2.36"  # shortcut: Strata pinned to a release tag, bump it to upgrade
OC_PKG="@opencode/cli@2"
SWAP_URL="http://127.0.0.1:8090"
RAW_URL="https://raw.githubusercontent.com/KPharcos/ai-coding-setup/main"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/ai-coding-setup"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/ai-coding-setup"
BIN_DIR="$HOME/.local/bin"
LC_DIR="$DATA_DIR/llama.cpp"
LS_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/llama-swap/config.yaml"
OC_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/opencode/opencode.json"
OC_SKILLS="${XDG_CONFIG_HOME:-$HOME/.config}/opencode/skills"
OC_WRAPPER="$BIN_DIR/opencode"
WRAP_MARK="# ai-coding-setup wrapper"

# --------------------------------------------------------------- arguments ---
ASSUME_YES=0; DRY_RUN=0; STYLE=""; WORKFLOW=""; MODEL_OVERRIDE=""; HW_MODE=""; C7_KEY=""; C7_KEY_SET=0
WITH_EXTRAS=1; SIMULATE=""; PROJECTS=(); a=""; p=""; REFUSED=""; FAILED=""
usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
while [ $# -gt 0 ]; do
  case "$1" in
    -y|--yes) ASSUME_YES=1 ;;
    --style) STYLE="${2:-}"; shift ;;
    --workflow) WORKFLOW="${2:-}"; shift ;;
    --model) MODEL_OVERRIDE="${2:-}"; shift ;;
    --mode) HW_MODE="${2:-}"; shift ;;
    --project) PROJECTS+=("${2:-}"); shift ;;
    --context7-key) C7_KEY="${2:-}"; C7_KEY_SET=1; shift ;;
    --no-extras) WITH_EXTRAS=0 ;;
    --dry-run) DRY_RUN=1 ;;
    --simulate) SIMULATE="${2:-}"; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1 (see --help)"; exit 2 ;;
  esac
  shift
done
case "$HW_MODE" in ""|gpu|cpu|hybrid) ;; *) echo "--mode must be gpu, cpu or hybrid"; exit 2 ;; esac

# ----------------------------------------------------------------- output ---
C_B=""; C_G=""; C_Y=""; C_R=""; C_C=""; C_0=""
[ -t 1 ] && { C_B=$'\e[1m'; C_G=$'\e[32m'; C_Y=$'\e[33m'; C_R=$'\e[31m'; C_C=$'\e[36m'; C_0=$'\e[0m'; }
step() { printf '\n%s==> %s%s\n' "$C_B$C_C" "$*" "$C_0"; }
info() { printf '    %s\n' "$@"; }
ok()   { printf '    %s[ok]%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '    %s[warn]%s %s\n' "$C_Y" "$C_0" "$*"; }
die()  { printf '\n%s[error]%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
# Questions read from the terminal, so the script also works as `curl ... | bash`.
TTY_OK=0
if [ "$ASSUME_YES" -eq 0 ] && [ -r /dev/tty ] && { : </dev/tty; } 2>/dev/null; then TTY_OK=1; fi
ask() {  # ask VAR "question" [default] [secret]   (secret: typing is not shown)
  local __var="$1" __q="$2" __def="${3:-}" __ans="" __s=""
  [ "${4:-}" = secret ] && __s="-s"
  if [ "$TTY_OK" -eq 1 ]; then
    if [ -n "$__def" ]; then printf '    %s [%s]: ' "$__q" "$__def"; else printf '    %s: ' "$__q"; fi
    IFS= read -r ${__s:+"$__s"} __ans </dev/tty || true
    [ -n "$__s" ] && echo
  fi
  [ -z "$__ans" ] && __ans="$__def"
  printf -v "$__var" '%s' "$__ans"
}
# ask_yn "Question" y|n  -> exit status 0 = yes
ask_yn() {
  local __a hint="y/N"; [ "$2" = "y" ] && hint="Y/n"
  ask __a "$1 ($hint)" ""
  [ -z "$__a" ] && __a="$2"
  case "$__a" in [yY]*) return 0 ;; *) return 1 ;; esac
}
# Float helpers (awk, so we do not depend on bc)
fge() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a+0>=b+0)}'; }
fcalc() { awk "BEGIN{printf \"%.1f\", $1}"; }

# ---------------------------------------------------------------- logging ---
mkdir -p "$DATA_DIR" "$CONF_DIR" "$BIN_DIR"
LOG_FILE="$DATA_DIR/setup-$(date +%Y%m%d-%H%M%S).log"
if [ "$DRY_RUN" -eq 0 ]; then exec > >(tee -a "$LOG_FILE") 2>&1; fi
printf '%sLocal AI coding setup for Linux, v%s%s\n' "$C_B" "$SCRIPT_VERSION" "$C_0"
[ "$DRY_RUN" -eq 0 ] && info "Log: $LOG_FILE"
[ "$(uname -s)" = "Linux" ] || die "This script is for Linux. On Windows use setup.cmd / setup.ps1."
[ "$(id -u)" -eq 0 ] && warn "Running as root. Better: run as your normal user (sudo is used only where needed)."
SUDO=""; [ "$(id -u)" -ne 0 ] && { have sudo && SUDO="sudo" || warn "sudo not found; system packages cannot be installed."; }

# The model catalog and the config merger sit next to this script; fetched when it runs as `curl ... | bash`
# (no script file then: a merge-config.js in the current folder must not run).
if [ -f "${BASH_SOURCE[0]:-}" ] && [ -f "$(dirname "${BASH_SOURCE[0]}")/models.tsv" ]; then SRC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
else
  SRC_DIR="$DATA_DIR"
  for f in models.tsv merge-config.js opencode-wrapper.sh; do curl -fsSL "$RAW_URL/$f" -o "$SRC_DIR/$f" || die "Could not download $f"; done
fi
CFG_JS="$SRC_DIR/merge-config.js"

# ======================================================== hardware detection ===
step "Detecting hardware"
RAM_GB=$(awk '/^MemTotal:/ {printf "%.1f", $2/1024/1024}' /proc/meminfo)
CPU_NAME=$(awk -F': ' '/^model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null || echo "unknown")
CPU_CORES=$(nproc 2>/dev/null || echo "?")
VRAM_GB="0"; GPU_NAME="none (CPU only)"; GPU_KIND="cpu"
if have nvidia-smi && nvidia-smi -L >/dev/null 2>&1; then
  # The largest single NVIDIA GPU: the catalog's VRAM bands are per card.
  VRAM_MIB=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | sort -n | tail -1 | tr -d ' ')
  VRAM_GB=$(fcalc "${VRAM_MIB:-0}/1024")
  GPU_NAME=$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1)
  GPU_KIND="nvidia"
elif grep -qs 0x10de /sys/bus/pci/devices/*/vendor; then
  warn "NVIDIA GPU found but nvidia-smi does not work (driver missing or updated without reboot): treating this machine as CPU only."
else
  # AMD (amdgpu driver exposes VRAM in sysfs, no ROCm tools needed); llama.cpp uses it through Vulkan.
  best=$(cat /sys/class/drm/card*/device/mem_info_vram_total 2>/dev/null | sort -n | tail -1 || true)
  if [ "${best:-0}" -gt $((2*1024*1024*1024)) ]; then
    VRAM_GB=$(fcalc "$best/1024/1024/1024"); GPU_KIND="amd"; GPU_NAME="AMD GPU"
  fi
fi
# Models go to ~/.cache/huggingface (llama.cpp) and ~/.local/share/strata (Strata).
DISK_GB=$(df -Pk "$HOME" | awk 'NR==2 {printf "%.1f", $4/1024/1024}')
if [ -n "$SIMULATE" ]; then
  IFS=',' read -r s_ram s_vram s_disk <<<"$SIMULATE"
  RAM_GB="${s_ram:-$RAM_GB}"; VRAM_GB="${s_vram:-0}"; DISK_GB="${s_disk:-500}"
  GPU_NAME="simulated"; GPU_KIND="nvidia"
  fge 0 "$VRAM_GB" && { GPU_NAME="none (simulated)"; GPU_KIND="cpu"; }
  warn "Simulated hardware: RAM ${RAM_GB} GB, VRAM ${VRAM_GB} GB, disk ${DISK_GB} GB"
fi
info "CPU : $CPU_NAME ($CPU_CORES threads), RAM ${RAM_GB} GB"
info "GPU : $GPU_NAME$( [ "$VRAM_GB" != "0" ] && printf ' (%s GB VRAM)' "$VRAM_GB")"
info "Disk: ${DISK_GB} GB free for models"

# ============================================================ model catalog ===
# models.tsv: one row per (model, hardware band); the order is the priority. Header line first, tab separated.
ROWS=()
while IFS= read -r line; do [ -n "$line" ] && ROWS+=("$line"); done < <(tail -n +2 "$SRC_DIR/models.tsv")
# The helpers below are one-liners up to strata_fallback (tests/check.sh cuts them out by that layout).
row() { IFS=$'\t' read -r R_ID R_MODE R_ROLE R_ENGINE R_VRAM R_RAM R_SIZE R_CTX R_HF R_ARGS <<<"$1"; }
find_row() { local r; for r in "${ROWS[@]}"; do row "$r"; [ "$R_ID" = "$1" ] && return 0; done; return 1; }
# gpu and hybrid rows need a usable GPU; --mode offers one kind only
mode_ok() { if [ -n "$HW_MODE" ]; then [ "$1" = "$HW_MODE" ]; else [ "$1" = cpu ] || [ "$GPU_KIND" != cpu ]; fi; }
fit() { if ! fge "$VRAM_GB" "$R_VRAM" || ! fge "$RAM_GB" "$R_RAM"; then echo no; elif [[ " ${LAST_MODELS:-} " == *" $R_ID "* ]] || fge "$DISK_GB" "$(fcalc "$R_SIZE+3")"; then echo ok; else echo disk; fi; }
picked() { case " ${PICKS[*]:-} " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
runs_on() { case "$R_ENGINE $R_ARGS" in strata*) echo GPU+RAM ;; *"-ngl 999"*) echo GPU ;; *"-ngl 0"*) echo CPU ;; *) echo GPU+RAM ;; esac; }
strata_ok() { local out; [ "$STRATA" = false ] && { warn "Strata is missing: $R_ID cannot run."; return 1; }; out=$("$STRATA" launch --family "${R_HF%%:*}" --model "${R_HF#*:}" --plan --no-tui --yes 2>&1) && ! grep -qE '(gfx|sm_)[0-9a-f]+: no engine build' <<<"$out" && return 0; warn "Strata refuses $R_ID:"; printf '%s\n' "$out" | tail -5 | sed 's/^/      /'; return 1; }
# A Strata pick that Strata's own --plan check refuses (or has no engine for: only a warning there, exit 0) is replaced by the next fitting strong row.
strata_fallback() {
  local i r refused after
  for i in "${!PICKS[@]}"; do
    find_row "${PICKS[$i]}"
    if [ "$R_ENGINE" != strata ] || strata_ok; then continue; fi
    refused=$R_ID; after=0; PICKS[i]=""; REFUSED="${REFUSED:-} $R_ID"
    for r in "${ROWS[@]}"; do
      row "$r"
      if [ "$R_ID" = "$refused" ]; then after=1; continue; fi
      [ "$after" = 1 ] && [ "$R_ROLE" = strong ] && mode_ok "$R_MODE" && [ "$(fit)" = ok ] && ! picked "$R_ID" || continue
      if [ "$R_ENGINE" = strata ] && ! strata_ok; then REFUSED="$REFUSED $R_ID"; continue; fi
      PICKS[i]=$R_ID; ok "Using $R_ID instead of $refused"; break
    done
  done
  read -r -a PICKS <<<"${PICKS[*]}"
}
CHOICES="$CONF_DIR/choices.conf"; LAST_STYLE=""; LAST_WORKFLOW=""; LAST_MODELS=""; LAST_PENDING=""  # pending: Strata launch failed
# shellcheck disable=SC1090
[ -f "$CHOICES" ] && . "$CHOICES"
step "Models for this machine"
[ -n "$HW_MODE" ] && info "Only $HW_MODE models (--mode $HW_MODE)"
printf '    %-4s %-24s %-9s %-8s %6s %5s  %s\n' "#" "Model" "Engine" "Runs on" "GB" "Ctx" "Fit"
IDS=(); OK_IDS=" "; REC_STRONG=""; REC_FAST=""; FAST_OK=""; SMALL=""; SMALL_GB=999; SMALL_NEED=""
for r in "${ROWS[@]}"; do
  row "$r"; mode_ok "$R_MODE" || continue
  fge "$SMALL_GB" "$R_SIZE" && { SMALL="$R_ID"; SMALL_GB="$R_SIZE"; SMALL_NEED="RAM $R_RAM GB, VRAM $R_VRAM GB, disk $(fcalc "$R_SIZE+3") GB"; }
  f=$(fit); [ "$f" = no ] && continue
  if [ "$f" = ok ]; then
    OK_IDS="$OK_IDS$R_ID "
    [ -z "$REC_STRONG" ] && [ "$R_ROLE" = strong ] && REC_STRONG=$R_ID
    [ "$R_ROLE" = fast ] && FAST_OK="$FAST_OK $R_ID"
  fi
  case " ${IDS[*]:-} " in *" $R_ID "*) continue ;; esac
  IDS+=("$R_ID")
  printf '    %-4s %-24s %-9s %-8s %6s %4sk  %s%s%s\n' "${#IDS[@]})" "$R_ID" "$R_ENGINE" "$(runs_on)" "$R_SIZE" "$((R_CTX/1024))" \
    "$( [ "$f" = ok ] && echo "$C_G" || echo "$C_Y")" "$( [ "$f" = ok ] && echo ok || echo "disk (needs $(fcalc "$R_SIZE+3") GB free)")" "$C_0"
done
# The fast pick is chosen after the strong one, so the pair is never the same model twice.
for id in $FAST_OK; do [ "$id" != "$REC_STRONG" ] && { REC_FAST=$id; break; }; done
if [ -z "$REC_STRONG" ]; then
  [ "${#IDS[@]}" -eq 0 ] && printf '    %-4s %-24s %s%s%s\n' "-" "$SMALL" "$C_R" "does not fit" "$C_0"
  die "No model fits this machine (RAM ${RAM_GB} GB, VRAM ${VRAM_GB} GB, disk ${DISK_GB} GB). $SMALL needs $SMALL_NEED."
fi
printf '\n    %sRecommended: %s%s%s\n' "$C_B" "$REC_STRONG" "${REC_FAST:+ + $REC_FAST}" "$C_0"
if ! fge "$RAM_GB" 7 && ! fge "$VRAM_GB" 5.5; then
  warn "Under 8 GB of memory only tiny models run: agent work is limited (small, single-file tasks)."
fi
find_row "$REC_STRONG"; WEAK=0; [ "$R_CTX" -lt 65536 ] && WEAK=1
known() { find_row "$1"; }
DEF_PICKS="$REC_STRONG${REC_FAST:+ $REC_FAST}"
# Earlier models stay the default; with --mode only those listed for that mode.
KEEP=""; for id in $LAST_MODELS $LAST_PENDING; do known "$id" && { [ -z "$HW_MODE" ] || [[ " ${IDS[*]:-} " == *" $id "* ]]; } && KEEP="$KEEP $id"; done
[ -n "$KEEP" ] && { DEF_PICKS="${KEEP# }"; info "Last time: $DEF_PICKS (Enter keeps them$([ -n "$LAST_PENDING" ] && echo "; still to download: $LAST_PENDING" || echo ', nothing new to download'))"; }
PICKS=()
if [ -n "$MODEL_OVERRIDE" ]; then
  for id in ${MODEL_OVERRIDE//,/ }; do
    if ! known "$id"; then
      printf '[error] Unknown model id: %s\nValid ids:\n' "$id" >&2; cut -f1 "$SRC_DIR/models.tsv" | tail -n +2 | sort -u | sed 's/^/  /' >&2; exit 2
    fi
    picked "$id" || PICKS+=("$id")
    [[ "$OK_IDS" == *" $id "* ]] || warn "$id probably does not fit this machine; it may fail to load or be very slow."
  done
fi
ok "Models: ${PICKS[*]:-$DEF_PICKS}"
[ "$DRY_RUN" -eq 1 ] && { info "Dry run: nothing was installed."; exit 0; }

# ================================================================ questions ===
step "A few questions (Enter = default)"
# Defaults are the lightest: caveman cuts output tokens (the slow part on a local model),
# BMAD runs step by step (GSD's parallel subagents queue up on the single local model).
if [ -z "$STYLE" ]; then
  info "Agent style: 1) caveman (short replies, fewer tokens)   2) ponytail (smallest code change)   3) both   4) none"
  DEF_STYLE=1
  case "$LAST_STYLE" in ponytail) DEF_STYLE=2 ;; both) DEF_STYLE=3 ;; none) DEF_STYLE=4 ;; esac
  ask a "Choose" "$DEF_STYLE"
  case "$a" in 2) STYLE=ponytail ;; 3) STYLE=both ;; 4) STYLE=none ;; *) STYLE=caveman ;; esac
fi
case "$STYLE" in caveman|ponytail|both|none) ;; *) die "--style must be caveman, ponytail, both or none" ;; esac
if [ -z "$WORKFLOW" ]; then
  info "Workflow: 1) BMAD Method (step by step, light)   2) GSD - Get Shit Done (parallel subagents, heavier)   3) both"
  DEF_WF=1; [ "$LAST_WORKFLOW" = "gsd" ] && DEF_WF=2; [ "$LAST_WORKFLOW" = "both" ] && DEF_WF=3
  ask a "Choose" "$DEF_WF"
  case "$a" in 2) WORKFLOW=gsd ;; 3) WORKFLOW=both ;; *) WORKFLOW=bmad ;; esac
fi
case "$WORKFLOW" in
  bmad) WF_NAME="BMAD"; INIT_CMDS="bmad-init" ;;
  gsd)  WF_NAME="GSD"; INIT_CMDS="gsd-init" ;;
  both) WF_NAME="BMAD + GSD"; INIT_CMDS="bmad-init gsd-init" ;;
  *) die "--workflow must be bmad, gsd or both" ;;
esac
wf_has() { [ "$WORKFLOW" = both ] || [ "$WORKFLOW" = "$1" ]; }
wf_has gsd && [ "$WEAK" -eq 1 ] && warn "GSD runs parallel subagents with big contexts; on this machine BMAD's /bmad-build is faster."
if [ "${#PICKS[@]}" -eq 0 ]; then
  info "Models: one or more numbers from the list (or ids), e.g. '1 3'. Several can be installed; OpenCode switches between them."
  ask a "Models" "$DEF_PICKS"
  for t in ${a//,/ }; do
    if [[ "$t" =~ ^[0-9]+$ ]] && [ "$t" -ge 1 ] && [ "$t" -le "${#IDS[@]}" ]; then t="${IDS[$((t-1))]}"; fi
    if known "$t"; then picked "$t" || PICKS+=("$t"); else warn "Unknown model: $t (skipped)"; fi
  done
  [ "${#PICKS[@]}" -eq 0 ] && read -r -a PICKS <<<"$DEF_PICKS"
fi
if [ "$C7_KEY_SET" -eq 0 ]; then
  info "Context7 works without a key (lower rate limit). Free key: https://context7.com/dashboard"
  ask C7_KEY "Context7 API key (Enter = none, typing is hidden)" "" secret
fi
[ "$WITH_EXTRAS" -eq 1 ] && { ask_yn "Install Cartographer (codebase map) and review-report (HTML diff walkthrough)?" y || WITH_EXTRAS=0; }
if [ "${#PROJECTS[@]}" -eq 0 ] && [ "$TTY_OK" -eq 1 ]; then
  info "$WF_NAME is installed per project. You can also do it later with: ${INIT_CMDS// / <dir>, } <dir>"
  while true; do
    ask p "Project folder to set up now (Enter = done)" ""
    [ -z "$p" ] && break
    p="${p/#\~/$HOME}"
    if [ -d "$p" ]; then PROJECTS+=("$(cd "$p" && pwd)"); else warn "Not a folder: $p"; fi
  done
fi

# ============================================================ prerequisites ===
step "Dependency check (system packages)"
PKG=""
for p in apt-get dnf pacman zypper; do have "$p" && { PKG="$p"; break; }; done
pkg_install() {
  [ -z "$SUDO" ] && [ "$(id -u)" -ne 0 ] && { warn "Cannot install $* (no sudo)."; return 1; }
  case "$PKG" in apt-get) $SUDO apt-get update -qq && $SUDO apt-get install -y -qq "$@" ;; dnf) $SUDO dnf install -y -q "$@" ;;
    pacman) $SUDO pacman -S --needed --noconfirm "$@" ;; zypper) $SUDO zypper -q install -y "$@" ;;
    *) warn "Unknown package manager; please install: $*"; return 1 ;; esac
}
need=()
# flock (util-linux): the opencode wrapper counts open sessions with it; python3: Cartographer fallback
for c in curl git tar flock python3; do if have "$c"; then ok "$c"; else warn "$c missing"; need+=("${c/flock/util-linux}"); fi; done
# Node.js from nvm needs libatomic, which minimal installs lack (Arch ships it in gcc-libs)
if grep -q 'libatomic\.so\.1' <<<"$(PATH="$PATH:/sbin:/usr/sbin" ldconfig -p 2>/dev/null)"; then ok "libatomic"
else warn "libatomic missing"; case "$PKG" in apt-get|zypper) need+=(libatomic1) ;; dnf) need+=(libatomic) ;; esac; fi
[ "${#need[@]}" -gt 0 ] && { info "Installing: ${need[*]}"; pkg_install "${need[@]}" || warn "Some packages failed; continuing."; }
for c in curl git tar flock; do have "$c" || die "$c is required."; done
have python3 || warn "python3 still missing; Cartographer needs uv or python3."
export PATH="$BIN_DIR:$PATH"

# ---------------------------------------------------------------- Node.js ---
NODE_MIN=22; wf_has gsd && NODE_MIN=24  # GSD needs Node 24+
step "Node.js ($NODE_MIN+ needed by OpenCode's config merge, $WF_NAME and review-report)"
node_major() { local m; m=$(node -v 2>/dev/null | sed 's/^v//; s/\..*//'); echo "${m:-0}"; }
NODE_MAJOR=$(node_major 2>/dev/null || true)
if [ -z "$NODE_MAJOR" ] || [ "$NODE_MAJOR" -lt "$NODE_MIN" ]; then
  info "Installing Node.js LTS with nvm (user level, no sudo)"
  export NVM_DIR="$HOME/.nvm"
  [ -s "$NVM_DIR/nvm.sh" ] || curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh | bash >/dev/null
  set +eu  # nvm is not compatible with strict mode
  # shellcheck disable=SC1091
  . "$NVM_DIR/nvm.sh"
  nvm install --lts >/dev/null
  nvm alias default 'lts/*' >/dev/null
  set -eu
fi
have node || die "Node.js install failed."
[ "$(node_major)" -ge "$NODE_MIN" ] || die "Node.js $NODE_MIN+ needed. node -v says: $(node -v 2>&1 | head -1)"
ok "Node.js $(node -v), npm $(npm -v)"

# ----------------------------------------------------------------- OpenCode ---
step "OpenCode"
# The real OpenCode: outside ~/.local/bin (dirs resolved, its own link not followed), not our wrapper; npm per user: $DATA_DIR/npm.
oc_real() { local p b; b=$(cd "$BIN_DIR" 2>/dev/null && pwd -P); for p in "$DATA_DIR/npm/bin/opencode" $(type -ap opencode); do [ "$(cd "$(dirname "$p")" 2>/dev/null && pwd -P)" != "$b" ] && [ -x "$p" ] && ! grep -qsF "$WRAP_MARK" "$p" && { echo "$p"; return; }; done; }
oc_v2() { OC_REAL=$(oc_real); [ -n "$OC_REAL" ] && grep -qE '^(opencode )?v?2\.' <<<"$("$OC_REAL" --version 2>/dev/null)"; }
# V2 lives in @opencode/cli (opencode-ai is legacy V1); pinned to the major so a V3 cannot break the setup.
# Runs, not just exists: npm 12+ skips install scripts by default, which leaves a dead 'opencode' shim.
if ! oc_v2; then
  # Distro Node keeps npm's global folder root-owned (/usr), and a ~/.local prefix would put OpenCode on the
  # wrapper's path: install per user into $DATA_DIR/npm then.
  NPM_G=(-g); np=$(npm config get prefix); [ -w "$np/lib" ] && [ "$np/bin" != "$BIN_DIR" ] || NPM_G=(-g --prefix "$DATA_DIR/npm")
  # V1 and V2 both own the 'opencode' command; take out a V1 that npm installed.
  npm uninstall "${NPM_G[@]}" opencode-ai >/dev/null 2>&1 || true
  # Its postinstall fetches the binary; older npm ignores --allow-scripts with a warning.
  npm install "${NPM_G[@]}" --allow-scripts="${OC_PKG%@*}" "$OC_PKG" >/dev/null
  hash -r
fi
oc_v2 || die "OpenCode 2 install failed. 'opencode' is ${OC_REAL:-missing}: $("${OC_REAL:-opencode}" --version 2>&1 | head -1). Remove an older OpenCode, or put npm's global bin first on PATH."
ok "OpenCode $("$OC_REAL" --version 2>/dev/null | head -1 | sed "s/^opencode //") ($OC_REAL)"

# ------------------------------------------------------ llama.cpp + llama-swap ---
gh_assets() {  # gh_assets owner/repo regex -> download URLs of the matching assets in the newest release that has one
  curl -fsSL "https://api.github.com/repos/$1/releases?per_page=10" | node -e 'let s = ""; process.stdin.on("data", d => s += d).on("end", () => {
    const re = new RegExp(process.argv[1]);
    for (const r of JSON.parse(s)) { const a = r.assets.filter(x => re.test(x.name)); if (a.length) { a.forEach(x => console.log(x.browser_download_url)); return; } } })' "$2"
}
case "$(uname -m)" in aarch64|arm64) ARCH=arm64; LS_ARCH=arm64 ;; *) ARCH=x64; LS_ARCH=amd64 ;; esac
step "llama.cpp"
LLAMA_SERVER="$LC_DIR/llama-server"
case "$GPU_KIND" in
  # CUDA 13 builds need driver 580+; older drivers get the CUDA 12 build (with its runtime, the cudart archive).
  nvidia) CUDA=12; drv=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)
          [ "${drv%%.*}" -ge 580 ] 2>/dev/null && CUDA=13; want="ubuntu-cuda-$CUDA\.[0-9]+-$ARCH" ;;
  amd) want="ubuntu-vulkan-$ARCH" ;;
  *) want="ubuntu-$ARCH" ;;
esac
# The marker is written after every archive is in: a changed GPU/driver or a missing binary installs again.
if [ ! -x "$LLAMA_SERVER" ] || [ "$(cat "$LC_DIR/variant.txt" 2>/dev/null)" != "$want" ]; then
  urls=$(gh_assets ggml-org/llama.cpp "^(cudart-)?llama-b[0-9]+-bin-$want\.tar\.gz$") || die "Could not reach the GitHub API for llama.cpp."
  [ -n "$urls" ] || die "No llama.cpp release matches $want (GitHub API: https://api.github.com/repos/ggml-org/llama.cpp/releases)."
  rm -rf "$LC_DIR.new"; mkdir -p "$LC_DIR.new"   # unpacked beside the old build: a failed download keeps it
  for u in $urls; do info "Downloading ${u##*/}"; curl -fL# "$u" | tar xz -C "$LC_DIR.new" --strip-components=1 || die "Could not download $u"; done
  rm -rf "$LC_DIR"; mv "$LC_DIR.new" "$LC_DIR"; echo "$want" >"$LC_DIR/variant.txt"
fi
ok "llama.cpp $(grep -m1 -oE 'version: [0-9]+' <<<"$("$LLAMA_SERVER" --version 2>&1)" || true) in $LC_DIR"
step "llama-swap"
if [ ! -x "$BIN_DIR/llama-swap" ]; then
  u=$(gh_assets mostlygeek/llama-swap "^llama-swap_[0-9.]+_linux_${LS_ARCH}\.tar\.gz$" | head -1) || die "Could not reach the GitHub API for llama-swap."
  [ -n "$u" ] || die "No llama-swap release for linux_$LS_ARCH."
  curl -fsSL "$u" | tar xz -C "$BIN_DIR" llama-swap || die "Could not download $u"
fi
ok "llama-swap $("$BIN_DIR/llama-swap" -version 2>&1 | head -1)"

# ------------------------------------------------------------------- Strata ---
STRATA=""
for id in "${PICKS[@]}"; do find_row "$id"; [ "$R_ENGINE" = strata ] && STRATA=strata; done
if [ -n "$STRATA" ]; then
  step "Strata"
  if ! have strata; then
    info "Installing Strata (official installer, no sudo)"
    curl -fsSL https://github.com/Niko1221/Strata/releases/download/$STRATA_REF/install.sh -o "$DATA_DIR/strata-install.sh" \
      && STRATA_FEED="https://github.com/Niko1221/Strata/releases/download/$STRATA_REF" sh "$DATA_DIR/strata-install.sh" || warn "Strata install failed."
    hash -r
  fi
  # 'false' when missing: every --plan check fails, so the fallback picks llama.cpp rows
  STRATA=$(command -v strata || echo false)
  [ "$STRATA" = false ] && warn "Strata is missing; its models are replaced below." || ok "Strata $("$STRATA" --version 2>&1 | head -1)"
  strata_fallback
  for id in "${PICKS[@]}"; do find_row "$id"; [ "$R_ENGINE" = strata ] && break; done
  [ "$R_ENGINE" = strata ] || STRATA=""
fi
[ "${#PICKS[@]}" -gt 0 ] || die "No model left to install."
# OpenCode's default: among this run's picks and the installed models (not a pending one left out), the first in the catalog's strong rows.
STRONG=""; for id in $LAST_PENDING; do [[ -z "$MODEL_OVERRIDE" && " $KEEP " == *" $id "* && " ${PICKS[*]} " != *" $id "* ]] && REFUSED="$REFUSED $id"; done  # offered, not picked: no longer pending (--model asks nothing)
for r in "${ROWS[@]}"; do row "$r"; [ "$R_ROLE" = strong ] && [[ (" ${PICKS[*]} " == *" $R_ID "* || (" $KEEP " == *" $R_ID "* && " $LAST_PENDING " != *" $R_ID "*)) && " $REFUSED " != *" $R_ID "* ]] && { STRONG=$R_ID; break; }; done
STRONG="${STRONG:-${PICKS[0]}}"
find_row "$STRONG"; STRONG_CTX=$R_CTX
NEED_GB=0; for id in "${PICKS[@]}"; do find_row "$id"; [[ " $LAST_MODELS " == *" $id "* ]] || NEED_GB=$(fcalc "$NEED_GB+$R_SIZE"); done
fge "$DISK_GB" "$NEED_GB" || warn "The new models need $NEED_GB GB together, only $DISK_GB GB is free: a download may fail."

# ------------------------------------------------------------------- models ---
# Downloaded now, so the first OpenCode request only loads the model.
step "Downloading models (this can take a while)"
for id in "${PICKS[@]}"; do
  find_row "$id"
  info "$id ($R_SIZE GB, $R_ENGINE)"
  # Strata fetches its engine and model on the first launch: start it once now, then stop it. Not again on a
  # rerun (a launch would restart a running engine). A failed launch stays a default pick (LAST_PENDING) and is retried.
  if [ "$R_ENGINE" = strata ]; then [[ " $LAST_MODELS " == *" $id "* ]] || { "$STRATA" launch --family "${R_HF%%:*}" --model "${R_HF#*:}" --yes --no-tui \
      && { "$STRATA" launch --stop >/dev/null || true; } || { warn "Strata could not start $id; the first OpenCode request will try again."; FAILED="$FAILED $id"; continue; }; }
  else
    "$LC_DIR/llama" download -hf "$R_HF" --no-mmproj || die "Could not download $id ($R_HF)."
  fi
  ok "$id ready"
done
ALL_MODELS="$LAST_MODELS"; for id in "${PICKS[@]}"; do [[ " $ALL_MODELS $FAILED " == *" $id "* ]] || ALL_MODELS="$ALL_MODELS $id"; done
PENDING=""; for id in $LAST_PENDING $FAILED; do ! find_row "$id" || [[ " $ALL_MODELS $PENDING $REFUSED " == *" $id "* ]] || PENDING="$PENDING $id"; done; printf 'LAST_STYLE=%q\nLAST_WORKFLOW=%q\nLAST_MODELS=%q\nLAST_PENDING=%q\n' "$STYLE" "$WORKFLOW" "${ALL_MODELS# }" "${PENDING# }" >"$CHOICES"

# ---------------------------------------------------- llama-swap + OpenCode ---
step "llama-swap and OpenCode config"
jstr() { local s=${1//\\/\\\\}; s=${s//\"/\\\"}; printf '"%s"' "$s"; }
SWAP_JSON=""; OC_JSON=""
for id in "${PICKS[@]}"; do
  find_row "$id"
  name="$id ($R_ENGINE, $(runs_on))"
  if [ "$R_ENGINE" = strata ]; then
    # strata launch daemonizes the engine: a foreground placeholder keeps llama-swap's process, cmdStop stops the engine.
    e="{\"cmd\":$(jstr "sh -c \"'$STRATA' launch --family ${R_HF%%:*} --model ${R_HF#*:} --yes --no-tui && exec sleep infinity\"")"
    e="$e,\"cmdStop\":$(jstr "sh -c \"'$STRATA' launch --stop; kill \${PID}\""),\"proxy\":\"http://127.0.0.1:8080\""
  else
    args=""; [ "$R_ARGS" != - ] && args=" $R_ARGS"
    # --no-mmproj: text only, like the download (a vision projector would take VRAM)
    e="{\"cmd\":$(jstr "\"$LLAMA_SERVER\" -hf $R_HF --no-mmproj --alias $id$args -c $R_CTX --host 127.0.0.1 --port \${PORT}")"
  fi
  SWAP_JSON="$SWAP_JSON,$e,\"id\":\"$id\",\"name\":$(jstr "$name")}"
  OC_JSON="$OC_JSON,{\"id\":\"$id\",\"name\":$(jstr "$name"),\"ctx\":$R_CTX}"
done
MODE=llama-swap CFG_FILE="$LS_CONFIG" MODELS="[${SWAP_JSON#,}]" node "$CFG_JS"
ok "Configured $LS_CONFIG (your own model entries are kept, backup .bak)"
MODE=opencode CFG_FILE="$OC_CONFIG" MODELS="[${OC_JSON#,}]" MODEL="$STRONG" BASE_URL="$SWAP_URL/v1" \
  C7_URL="$CONTEXT7_URL" C7_KEY="$C7_KEY" node "$CFG_JS"
ok "Configured $OC_CONFIG (provider 'local', default local/$STRONG, Context7, all permissions, Code Mode off)"
# The wrapper is the 'opencode' command: it starts llama-swap and stops it with the last session.
# Never over a file without our marker line (your own wrapper or script); an old npm link there is replaced.
WRAP_NOTICE=""
[ -L "$OC_WRAPPER" ] && [[ "$(readlink -f "$OC_WRAPPER")" == */node_modules/* ]] && { info "Replacing the npm link $OC_WRAPPER with the wrapper"; rm -f "$OC_WRAPPER"; }
if { [ -e "$OC_WRAPPER" ] || [ -L "$OC_WRAPPER" ]; } && ! grep -qsF "$WRAP_MARK" "$OC_WRAPPER"; then
  WRAP_NOTICE="Kept $OC_WRAPPER: this setup did not write it (your own script, or an OpenCode that npm installed there). To use the setup's wrapper (starts and stops the local models), move it away and rerun the setup. Or start llama-swap yourself: $BIN_DIR/llama-swap -config $LS_CONFIG -listen 127.0.0.1:8090"
  warn "$WRAP_NOTICE"
else
  # The paths go into '...' in the template: escape ' and quote the replacement (bash 5.2 would expand & in it).
  sq() { printf '%s' "${1//\'/\'\\\'\'}"; }; t=$(cat "$SRC_DIR/opencode-wrapper.sh")
  t=${t//@OPENCODE@/"$(sq "$OC_REAL")"}; t=${t//@LLAMA_SWAP@/"$(sq "$BIN_DIR/llama-swap")"}; t=${t//@CONFIG@/"$(sq "$LS_CONFIG")"}
  printf '%s\n' "$t" >"$OC_WRAPPER"; chmod +x "$OC_WRAPPER"
  ok "Wrapper created: $OC_WRAPPER (starts llama-swap on $SWAP_URL, stops it with the last session)"
fi

# -------------------------------------------------------------- agent style ---
style_on() { [ "$STYLE" = "$1" ] || [ "$STYLE" = "both" ]; }
# Remove style plugins an earlier run installed that are no longer picked.
# Only what this setup installed (listed in style.conf); plugins you added yourself stay.
# Claude Code entries from older versions are left alone: this setup no longer touches Claude Code.
STYLE_STATE="$CONF_DIR/style.conf"; STYLE_WANT=""
for s in caveman ponytail; do style_on "$s" && STYLE_WANT="$STYLE_WANT oc:$s"; done
STYLE_OLD=""; [ -f "$STYLE_STATE" ] && STYLE_OLD=$(cat "$STYLE_STATE")
for e in $STYLE_OLD; do
  case " $STYLE_WANT " in *" $e "*) continue ;; esac
  case "$e" in
    oc:ponytail) info "Removing $e (no longer picked)"
      MODE=oc-plugin REMOVE=1 CFG_FILE="$OC_CONFIG" PLUGIN="@dietrichgebert/ponytail" node "$CFG_JS" || warn "Could not remove ponytail from $OC_CONFIG." ;;
    # caveman's uninstaller cannot be limited to one agent: env -i and an empty HOME hide all but our OpenCode dir.
    oc:caveman) info "Removing $e (no longer picked)"; mkdir -p "$DATA_DIR/no-claude"
      env -i PATH="$PATH" HOME="$DATA_DIR/no-claude" OPENCODE_CONFIG_DIR="${OPENCODE_CONFIG_DIR:-$(dirname "$OC_CONFIG")}" npm_config_allow_git=root npx -y "github:JuliusBrussee/caveman#$CAVEMAN_REF" -- --uninstall --non-interactive </dev/null >/dev/null 2>&1 \
      || warn "Could not remove caveman from OpenCode. 'npx -y github:JuliusBrussee/caveman -- --uninstall' removes it from every agent." ;;
  esac
done
echo "$STYLE_WANT" >"$STYLE_STATE"
if [ "$STYLE" != "none" ]; then
  step "Agent style: $STYLE"
  if style_on caveman; then
    # Adds a "plugin" entry to opencode.json (backup .bak). npm 12+ needs allow-git for a github: package.
    npm_config_allow_git=root npx -y "github:JuliusBrussee/caveman#$CAVEMAN_REF" -- --only opencode --non-interactive >/dev/null 2>&1 \
      && ok "OpenCode plugin: caveman" || warn "caveman for OpenCode failed. Run: npx -y github:JuliusBrussee/caveman -- --only opencode"
  fi
  if style_on ponytail; then
    MODE=oc-plugin CFG_FILE="$OC_CONFIG" PLUGIN="@dietrichgebert/ponytail" node "$CFG_JS" \
      && ok "OpenCode plugin: ponytail (in $OC_CONFIG)" || warn "Could not add ponytail to $OC_CONFIG."
  fi
fi

# --------------------------------------------- Cartographer + review-report ---
if [ "$WITH_EXTRAS" -eq 1 ]; then
  step "Cartographer + review-report"
  have uv || { info "Installing uv (Cartographer runs its scanner with uv)"; curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null && hash -r; }
  have uv && ok "uv $(uv --version | awk '{print $2}')" || warn "uv missing; Cartographer falls back to python3 + tiktoken."
  SRC="$DATA_DIR/src"; mkdir -p "$SRC" "$OC_SKILLS"
  fetch_repo() { if [ -d "$SRC/$2/.git" ]; then git -C "$SRC/$2" pull -q --ff-only || true; else git clone -q --depth 1 "https://github.com/$1.git" "$SRC/$2"; fi; }
  fetch_repo kingbootoshi/cartographer cartographer
  fetch_repo Hiveteq/review-report review-report
  rm -rf "$OC_SKILLS/cartographer" "$OC_SKILLS/review-report"
  cp -R "$SRC/cartographer/plugins/cartographer/skills/cartographer" "$OC_SKILLS/cartographer"
  cp -R "$SRC/review-report/skills/review-report" "$OC_SKILLS/review-report"
  ok "OpenCode skills copied to $OC_SKILLS"
fi

# ---------------------------------------------------------------- workflow ---
step "$WF_NAME"
if wf_has bmad; then
  # Pinned to major 7: v7 dropped v6's flags (--user-name, languages), the agent asks those in 'bmad setup'.
  cat >"$BIN_DIR/bmad-init" <<'EOF'
#!/usr/bin/env bash
# Install or update BMAD Method (method module) for OpenCode in a project. Usage: bmad-init [dir]
set -euo pipefail
DIR="$(cd "${1:-$PWD}" && pwd)"
echo "BMAD -> $DIR (tools: opencode)"
npx -y bmad-method@7 install --directory "$DIR" --modules method --tools opencode --yes
echo "Done. Start opencode in $DIR and say: bmad setup"
EOF
fi
if wf_has gsd; then
  # One local model answers one request at a time: run GSD plans one after another, every agent on the session
  # model, no subagent timeout (GSD default: 5 min). These win over your own values. context_window follows the model.
  MODE=json-set CFG_FILE="${GSD_HOME:-$HOME}/.gsd/defaults.json" \
    VALUES="{\"parallelization\":false,\"model_profile\":\"inherit\",\"subagent_timeout\":2147483647,\"context_window\":$STRONG_CTX}" node "$CFG_JS" \
    && ok "GSD defaults: sequential, local model for all agents, context $STRONG_CTX, no subagent timeout" || warn "Could not write GSD defaults."
  cat >"$BIN_DIR/gsd-init" <<'EOF'
#!/usr/bin/env bash
# Install or update GSD (Get Shit Done) for OpenCode in a project. Usage: gsd-init [dir]
set -euo pipefail
DIR="$(cd "${1:-$PWD}" && pwd)"
echo "GSD -> $DIR (--opencode)"
cd "$DIR"
npx -y @opengsd/gsd-core@1 --opencode --local </dev/null
echo "Done. Start opencode in $DIR and run: /gsd-new-project (new) or /gsd-onboard (existing code)"
EOF
fi
for c in $INIT_CMDS; do chmod +x "$BIN_DIR/$c"; ok "Helper created: $c [dir]"; done
for p in "${PROJECTS[@]:-}"; do
  for c in $INIT_CMDS; do
    [ -n "$p" ] && { info "Installing ${c%-init} into $p"; "$BIN_DIR/$c" "$p" || warn "${c%-init} install failed for $p (see log)."; }
  done
done

# ------------------------------------------------------------------ PATH ---
# ~/.local/bin first: our line moves after nvm's and others, unless already last (a symlinked rc stays a link).
for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
  [ -f "$rc" ] && [[ "$(grep -v '^[[:space:]]*$' "$rc" | tail -1)" != *'# ai-coding-setup PATH' ]] && sed -i --follow-symlinks -e '/# ai-coding-setup PATH$/d' -e '$a\' "$rc" && echo 'export PATH="$HOME/.local/bin:$PATH"  # ai-coding-setup PATH' >>"$rc"
done
FISH_D="${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d"
have fish && mkdir -p "$FISH_D" && echo 'fish_add_path -mP $HOME/.local/bin  # ai-coding-setup PATH' >"$FISH_D/ai-coding-setup.fish"

# ============================================================ verification ===
step "Checking the installation"
VERIFY_FAIL=0
verify() {  # verify "label" command... -> ok or warn, counts failures
  if "${@:2}" >/dev/null 2>&1; then ok "$1"; else warn "$1: FAILED"; VERIFY_FAIL=$((VERIFY_FAIL+1)); fi
}
node_ok() { [ "$(node_major)" -ge "$NODE_MIN" ]; }
# OpenCode V1 and V2 both load the V1 "permission" object; a V2 "permissions" array breaks V1.
oc_config_ok() {
  node -e 'const c=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));
    if(c.permissions!==undefined||typeof c.permission!=="object"||c.model!==process.argv[2])process.exit(1)' "$OC_CONFIG" "local/$STRONG"
}
wrapper_ok() { grep -qF "$WRAP_MARK" "$OC_WRAPPER" || [ -n "$WRAP_NOTICE" ]; }
verify "Node.js $NODE_MIN+" node_ok
verify "OpenCode 2" oc_v2
verify "llama-server" "$LLAMA_SERVER" --version
verify "llama-swap" "$BIN_DIR/llama-swap" -version
[ -n "$STRATA" ] && verify "Strata" "$STRATA" --version
verify "opencode wrapper (or its notice)" wrapper_ok
verify "OpenCode config ($OC_CONFIG)" oc_config_ok
for id in "${PICKS[@]}"; do verify "llama-swap entry $id" grep -qE "^[[:space:]]*[\"']?${id//./\\.}[\"']?:" "$LS_CONFIG"; done
[ "$WITH_EXTRAS" -eq 1 ] && verify "uv (Cartographer)" have uv
for c in $INIT_CMDS; do verify "$c helper" test -x "$BIN_DIR/$c"; done
oc_has() { grep -q "$1" "$OC_CONFIG"; }
style_on caveman && verify "caveman (OpenCode plugin)" oc_has caveman
style_on ponytail && verify "ponytail (OpenCode plugin)" oc_has @dietrichgebert/ponytail
if [ "$VERIFY_FAIL" -eq 0 ]; then ok "All checks passed"
else warn "$VERIFY_FAIL check(s) failed, see above and the log: $LOG_FILE"; fi

# ================================================================== summary ===
step "Done"
info "Models     : ${PICKS[*]} (default: local/$STRONG; switch in OpenCode with /models)"
info "OpenCode   : run 'opencode' in a project folder; the model starts on the first request"
info "             and stops after 30 idle minutes or when the last opencode exits."
[ -n "$WRAP_NOTICE" ] && info "Wrapper    : $WRAP_NOTICE"
info "Style      : $STYLE"
wf_has bmad && info "BMAD       : 'bmad-init' in a project folder, then say 'bmad setup' to the agent" \
  "Tips       : small changes: /bmad-build <what to change>; one fresh chat per story, keep stories small."
wf_has gsd && info "GSD        : 'gsd-init' in a project folder, then run /gsd-new-project (or /gsd-onboard)" \
  "Tips       : one fresh chat per phase, keep phases small."
info "             For big cross-file changes a cloud model still does better."
info "Open a new terminal (or: source ~/.bashrc) so PATH changes apply."
info "Log: $LOG_FILE"
