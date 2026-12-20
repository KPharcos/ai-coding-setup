#!/usr/bin/env bash
# =============================================================================
#  Local AI coding setup (Linux)
#  Ollama + auto-selected local model + Claude Code and/or OpenCode
#  + caveman/ponytail + BMAD Method or GSD + Context7 MCP
#  + Cartographer + review-report (+ colibri)
#
#  Usage:
#    bash setup.sh                 # interactive
#    bash setup.sh --dry-run       # only detect hardware and show the model pick
#    bash setup.sh --yes           # accept every default, no questions
#
#  Options:
#    -y, --yes                 accept all defaults (non-interactive)
#    --agent claude|opencode|both
#    --style caveman|ponytail|both|none   agent style (default caveman)
#    --workflow bmad|gsd|both  project workflow (default bmad)
#    --model <ollama-tag>      skip auto selection, use this model
#    --project <dir>           install the workflow into this project (repeatable)
#    --context7-key <key>      Context7 API key (optional, higher rate limits)
#    --no-extras               skip Cartographer and review-report
#    --colibri                 also install colibri (experimental)
#    --dry-run                 detect hardware, print recommendation, exit
#    --simulate RAM,VRAM[,DISK] fake hardware in GB (for testing the picker)
#    -h, --help
# =============================================================================
set -euo pipefail

SCRIPT_VERSION="1.3.0"
MODEL_ALIAS="local-coder"
MIN_TPS=10        # below this many output tokens/s the setup switches to a faster model
MIN_CTX=32768     # smallest context BMAD works with
OLLAMA_URL="http://127.0.0.1:11434"
CONTEXT7_URL="https://mcp.context7.com/mcp"
CAVEMAN_REF="v5.1.0"  # shortcut: caveman pinned to a release tag, bump it to upgrade
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/ai-coding-setup"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/ai-coding-setup"
BIN_DIR="$HOME/.local/bin"
OC_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/opencode/opencode.json"
OC_SKILLS="${XDG_CONFIG_HOME:-$HOME/.config}/opencode/skills"
CLAUDE_SETTINGS="$HOME/.claude/settings.json"

# --------------------------------------------------------------- arguments ---
ASSUME_YES=0; DRY_RUN=0; AGENT=""; STYLE=""; WORKFLOW=""; MODEL_OVERRIDE=""; C7_KEY=""; C7_KEY_SET=0
WITH_EXTRAS=1; WITH_COLIBRI=""; SIMULATE=""; PROJECTS=()

usage() { sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    -y|--yes) ASSUME_YES=1 ;;
    --agent) AGENT="${2:-}"; shift ;;
    --style) STYLE="${2:-}"; shift ;;
    --workflow) WORKFLOW="${2:-}"; shift ;;
    --model) MODEL_OVERRIDE="${2:-}"; shift ;;
    --project) PROJECTS+=("${2:-}"); shift ;;
    --context7-key) C7_KEY="${2:-}"; C7_KEY_SET=1; shift ;;
    --no-extras) WITH_EXTRAS=0 ;;
    --colibri) WITH_COLIBRI=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --simulate) SIMULATE="${2:-}"; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1 (see --help)"; exit 2 ;;
  esac
  shift
done

# ----------------------------------------------------------------- output ---
if [ -t 1 ]; then
  C_B=$'\e[1m'; C_G=$'\e[32m'; C_Y=$'\e[33m'; C_R=$'\e[31m'; C_C=$'\e[36m'; C_0=$'\e[0m'
else
  C_B=""; C_G=""; C_Y=""; C_R=""; C_C=""; C_0=""
fi
step() { printf '\n%s==> %s%s\n' "$C_B$C_C" "$*" "$C_0"; }
info() { printf '    %s\n' "$*"; }
ok()   { printf '    %s[ok]%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '    %s[warn]%s %s\n' "$C_Y" "$C_0" "$*"; }
die()  { printf '\n%s[error]%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# Questions read from the terminal, so the script also works as `curl ... | bash`.
TTY_OK=0
if [ "$ASSUME_YES" -eq 0 ] && [ -r /dev/tty ] && { : </dev/tty; } 2>/dev/null; then TTY_OK=1; fi

# ask VAR "Question" "default"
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

SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  if have sudo; then SUDO="sudo"; else warn "sudo not found; system packages cannot be installed."; fi
fi

# ======================================================== hardware detection ===
step "Detecting hardware"

RAM_GB=$(awk '/^MemTotal:/ {printf "%.1f", $2/1024/1024}' /proc/meminfo)
CPU_NAME=$(awk -F': ' '/^model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null || echo "unknown")
CPU_CORES=$(nproc 2>/dev/null || echo "?")

VRAM_GB="0"; GPU_NAME="none (CPU only)"; GPU_KIND="cpu"
if have nvidia-smi && nvidia-smi -L >/dev/null 2>&1; then
  # Use the largest single NVIDIA GPU (Ollama spreads big models, but one card is the safe estimate).
  VRAM_MIB=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | sort -n | tail -1 | tr -d ' ')
  if [ -n "$VRAM_MIB" ]; then
    VRAM_GB=$(fcalc "$VRAM_MIB/1024")
    GPU_NAME=$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1)
    GPU_KIND="nvidia"
  fi
else
  # AMD (amdgpu driver exposes VRAM in sysfs, no ROCm tools needed)
  best=0
  for f in /sys/class/drm/card*/device/mem_info_vram_total; do
    [ -r "$f" ] || continue
    v=$(cat "$f"); [ "$v" -gt "$best" ] && best=$v
  done
  if [ "$best" -gt $((2*1024*1024*1024)) ]; then
    VRAM_GB=$(fcalc "$best/1024/1024/1024"); GPU_KIND="amd"
    GPU_NAME=$(lspci 2>/dev/null | grep -iE 'vga|3d|display' | grep -i amd | head -1 | sed 's/.*: //' || true)
    [ -z "$GPU_NAME" ] && GPU_NAME="AMD GPU"
  fi
fi

# Where Ollama keeps models: the systemd install uses /usr/share/ollama.
MODELS_DIR="${OLLAMA_MODELS:-/usr/share/ollama/.ollama/models}"
probe="$MODELS_DIR"; while [ ! -d "$probe" ] && [ "$probe" != "/" ]; do probe=$(dirname "$probe"); done
DISK_GB=$(df -Pk "$probe" | awk 'NR==2 {printf "%.1f", $4/1024/1024}')

if [ -n "$SIMULATE" ]; then
  IFS=',' read -r s_ram s_vram s_disk <<<"$SIMULATE"
  RAM_GB="${s_ram:-$RAM_GB}"; VRAM_GB="${s_vram:-0}"; DISK_GB="${s_disk:-500}"
  GPU_NAME="simulated"; [ "$VRAM_GB" = "0" ] && GPU_NAME="none (simulated)"
  warn "Simulated hardware: RAM ${RAM_GB} GB, VRAM ${VRAM_GB} GB, disk ${DISK_GB} GB"
fi

info "CPU : $CPU_NAME ($CPU_CORES threads)"
info "RAM : ${RAM_GB} GB"
info "GPU : $GPU_NAME$( [ "$VRAM_GB" != "0" ] && printf ' (%s GB VRAM)' "$VRAM_GB")"
info "Disk: ${DISK_GB} GB free for models"
[ "$GPU_KIND" = "amd" ] && warn "AMD GPU: Ollama uses ROCm on supported Radeon cards; if yours is not supported it falls back to CPU."

PKG=""
for p in apt-get dnf pacman zypper; do have "$p" && { PKG="$p"; break; }; done

# ============================================================ GPU drivers ===
# A GPU without a working driver makes Ollama fall back to the CPU (10x slower), so check first.
if [ -z "$SIMULATE" ]; then
  step "Checking GPU drivers"
  HAS_NV=0; HAS_AMD=0; DRIVER_BAD=""; NV_NEED=550
  # PCI display devices straight from sysfs (no lspci needed). 0x10de = NVIDIA, 0x1002 = AMD.
  for d in /sys/bus/pci/devices/*; do
    case "$(cat "$d/class" 2>/dev/null)" in 0x03*) ;; *) continue ;; esac
    case "$(cat "$d/vendor" 2>/dev/null)" in 0x10de) HAS_NV=1 ;; 0x1002) HAS_AMD=1 ;; esac
  done
  if [ "$HAS_NV" -eq 1 ]; then
    if [ "$GPU_KIND" = "nvidia" ]; then
      NV_DRV=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1 | tr -d ' ')
      NV_CC=$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | sort -n | head -1 | tr -d ' ')
      # Ollama: driver 550+, and 570+ for old cards (compute capability below 7.0)
      NV_NEED=550; [ -n "$NV_CC" ] && ! fge "$NV_CC" 7 && NV_NEED=570
      if [ "${NV_DRV%%.*}" -ge "$NV_NEED" ] 2>/dev/null; then ok "NVIDIA driver $NV_DRV (Ollama needs $NV_NEED+)"
      else warn "NVIDIA driver $NV_DRV is too old: Ollama needs $NV_NEED or newer, else it runs on the CPU."; DRIVER_BAD=nvidia; fi
    elif [ -e /proc/driver/nvidia/version ]; then
      warn "NVIDIA driver is installed but nvidia-smi does not work (driver updated without reboot?)."; DRIVER_BAD=nvidia
    elif [ -d /sys/module/nouveau ]; then
      warn "NVIDIA GPU runs on the open 'nouveau' driver: it has no CUDA, Ollama cannot use the GPU."; DRIVER_BAD=nvidia
    else
      warn "NVIDIA GPU found but no NVIDIA driver is installed."; DRIVER_BAD=nvidia
    fi
  fi
  if [ "$HAS_AMD" -eq 1 ]; then
    if [ ! -d /sys/module/amdgpu ]; then
      warn "AMD GPU found but the amdgpu kernel driver is not loaded."; DRIVER_BAD="${DRIVER_BAD:-amd}"
    elif [ ! -e /dev/kfd ]; then
      warn "amdgpu is loaded but /dev/kfd is missing: no ROCm compute, Ollama will use the CPU."; DRIVER_BAD="${DRIVER_BAD:-amd}"
    else
      ok "AMD amdgpu driver and /dev/kfd present (Ollama needs the ROCm v7 kernel driver)"
    fi
  fi
  [ "$HAS_NV$HAS_AMD" = "00" ] && ok "No NVIDIA/AMD GPU: models run on the CPU"

  if [ -n "$DRIVER_BAD" ]; then
    if [ "$DRIVER_BAD" = "nvidia" ]; then
      case "$PKG" in
        apt-get) info "Install: sudo ubuntu-drivers install   (Debian: sudo apt install nvidia-driver)" ;;
        dnf)     info "Install: enable RPM Fusion, then: sudo dnf install akmod-nvidia" ;;
        pacman)  info "Install: sudo pacman -S nvidia-open   (cards older than RTX 20xx: nvidia-580xx from AUR)" ;;
        *)       info "Install the proprietary NVIDIA driver from your distro (version $NV_NEED+ or newer)." ;;
      esac
    else
      info "Install ROCm v7 with amdgpu-install: https://rocm.docs.amd.com/projects/install-on-linux/en/latest/"
    fi
    info "Then reboot and run this setup again."
    ask_yn "Continue now without GPU acceleration (CPU only, slower)?" y || die "Stopped: fix the GPU driver, reboot, rerun."
    # Size the model for the CPU, since Ollama will not use the GPU.
    VRAM_GB="0"; GPU_KIND="cpu"; GPU_NAME="$GPU_NAME (not used: driver problem)"
  fi
fi

# ============================================================ model picker ===
# Speed first: non-thinking MoE models lead. Every entry has tool calling (needed by BMAD).
# tag | download GB (Q4, approx) | kind | thinking | description
#   kind: moe = few active params, OK on CPU/GPU split; dense = needs to fit the GPU;
#         small = tiny model, fast even on CPU;
#         engram = MoE that reads its n-gram tables from disk (Qwen4): needs less memory than its size
#   thinking: none = model never thinks; off = thinking switched off; low = minimum (gpt-oss)
CATALOG=(
  "qwen3-coder-next|52|moe|none|Qwen3-Coder-Next 80B-A3B - best quality, no thinking"
  "hf.co/bartowski/Qwen4-35B-A3B-GGUF:IQ3_XXS|28.8|engram|off|Qwen4 35B-A3B 3-bit - fits 8 GB GPU + 32 GB RAM, thinking off"
  "qwen3-coder:30b|19|moe|none|Qwen3-Coder 30B-A3B - fast agentic coder, no thinking"
  "qwen3.6:35b|24|moe|off|Qwen3.6 35B-A3B - newer, thinking switched off"
  "qwen4:35b-a3b|37|engram|off|Qwen4 35B-A3B - newest, bigger download, thinking off"
  "qwen3.8:27b|18|dense|off|Qwen3.8 27B - strong but dense: GPU only, thinking off"
  "gpt-oss:20b|14|moe|low|gpt-oss 20B - 16 GB machines, low reasoning effort"
  "qwen3.5:9b|6.6|dense|off|Qwen3.5 9B - 8-12 GB GPU, thinking off"
  "granite4:tiny-h|4.2|moe|none|Granite 4 Tiny 7B-A1B - weak PC, very fast on CPU"
  "granite4:micro-h|1.9|small|none|Granite 4 Micro 3B - 8 GB RAM minimum, /bmad-build only"
)

# Memory Ollama may use when the model is split between GPU and system RAM.
USABLE_GB=$(fcalc "$VRAM_GB + $RAM_GB*0.75 - 2")

# mem_of SIZE KIND -> GB the model needs when split between GPU and RAM
# shortcut: 0.66 comes from one machine (8 GB GPU + 31 GB RAM): Qwen4 IQ2_S/IQ3_XXS/Q4_K_M held 0.71-0.77x the
# download at 64k context, which 0.66x plus the 3 GB below matches. Re-measure when more machines report.
mem_of() { if [ "$2" = "engram" ]; then fcalc "$1*0.66"; else echo "$1"; fi; }
# fit_of SIZE KIND -> fast | ok | slow | no | disk
fit_of() {
  local size="$1" kind="$2"
  fge "$DISK_GB" "$(fcalc "$size+3")" || { echo disk; return; }
  if fge "$VRAM_GB" "$(fcalc "$size+2.5")"; then echo fast; return; fi
  # shortcut: Qwen4 was only measured with an 8 GB GPU; without a GPU it is not recommended. Measure, then drop this.
  if [ "$kind" = "engram" ] && ! fge "$VRAM_GB" 6; then fge "$USABLE_GB" "$(fcalc "$size+3")" && echo slow || echo no; return; fi
  if { [ "$kind" = "moe" ] || [ "$kind" = "engram" ]; } && fge "$USABLE_GB" "$(fcalc "$(mem_of "$size" "$kind")+3")"; then echo ok; return; fi
  if [ "$kind" = "small" ] && fge "$USABLE_GB" "$(fcalc "$size+2")"; then echo ok; return; fi
  if [ "$kind" = "dense" ] && fge 10 "$size" && fge "$USABLE_GB" "$(fcalc "$size+3")"; then echo slow; return; fi
  echo no
}
fit_text() {
  case "$1" in
    fast) echo "fast (all on GPU)" ;;
    ok)   echo "ok (CPU/GPU split)" ;;
    slow) echo "slow (spills to CPU)" ;;
    disk) echo "not enough disk" ;;
    *)    echo "too big" ;;
  esac
}
fit_color() { case "$1" in fast|ok) echo "$C_G" ;; slow) echo "$C_Y" ;; *) echo "$C_R" ;; esac; }
# ctx_for SIZE FIT KIND -> context length to configure
ctx_for() {
  local size="$1" fit="$2" spare
  if [ "$fit" = "fast" ]; then spare=$(fcalc "$VRAM_GB - $size")
  else spare=$(fcalc "$USABLE_GB - $(mem_of "$size" "$3") - 3"); fi
  if fge "$spare" 5; then echo 65536; else echo 32768; fi
}

REC_IDX=-1; SLOW_IDX=-1; FAST_TOP_IDX=-1; pick=""; a=""; p=""
# The last run's picks are the defaults, so a rerun (also with --yes) keeps them and downloads nothing new.
CHOICES="$CONF_DIR/choices.conf"
LAST_AGENT=""; LAST_STYLE=""; LAST_WORKFLOW=""; LAST_MODEL=""
# shellcheck disable=SC1090
[ -f "$CHOICES" ] && . "$CHOICES"

step "Choosing the best model for this machine"
printf '    %-3s %-18s %-6s %-24s %s\n' "#" "Model" "GB" "Fit" "Notes"
for i in "${!CATALOG[@]}"; do
  IFS='|' read -r tag size kind think desc <<<"${CATALOG[$i]}"
  fit=$(fit_of "$size" "$kind")
  if [ "$REC_IDX" -lt 0 ] && { [ "$fit" = "fast" ] || [ "$fit" = "ok" ]; }; then REC_IDX=$i; fi
  if [ "$SLOW_IDX" -lt 0 ] && [ "$fit" = "slow" ]; then SLOW_IDX=$i; fi
  if [ "$FAST_TOP_IDX" -lt 0 ] && [ "$i" -lt 6 ] && [ "$fit" = "fast" ]; then FAST_TOP_IDX=$i; fi
  printf '    %-3s %-18s %-6s %s%-24s%s %s\n' "$((i+1)))" "$tag" "$size" "$(fit_color "$fit")" "$(fit_text "$fit")" "$C_0" "$desc"
done
# Speed first: a strong model that fits fully in VRAM beats a bigger one split onto the CPU.
[ "$FAST_TOP_IDX" -ge 0 ] && REC_IDX=$FAST_TOP_IDX
[ "$REC_IDX" -lt 0 ] && REC_IDX=$SLOW_IDX

if [ -n "$MODEL_OVERRIDE" ]; then
  MODEL_TAG="$MODEL_OVERRIDE"; MODEL_FIT="manual"; MODEL_CTX=32768
  for i in "${!CATALOG[@]}"; do
    IFS='|' read -r tag size kind think desc <<<"${CATALOG[$i]}"
    if [ "$tag" = "$MODEL_TAG" ]; then MODEL_FIT=$(fit_of "$size" "$kind"); MODEL_CTX=$(ctx_for "$size" "$MODEL_FIT" "$kind"); fi
  done
  info "Model from --model: $MODEL_TAG"
else
  if [ "$REC_IDX" -lt 0 ]; then
    warn "This machine is below the minimum for local agentic coding (about 12 GB RAM)."
    warn "You can still try the smallest model, but expect poor results."
    REC_IDX=$(( ${#CATALOG[@]} - 1 ))
  fi
  IFS='|' read -r rtag _ _ _ _ <<<"${CATALOG[$REC_IDX]}"
  printf '\n    %sRecommended: %s%s\n' "$C_B" "$rtag" "$C_0"
  DEF_PICK=$((REC_IDX+1))
  if [ -n "$LAST_MODEL" ]; then
    DEF_PICK="$LAST_MODEL"
    for i in "${!CATALOG[@]}"; do
      IFS='|' read -r tag _ _ _ _ <<<"${CATALOG[$i]}"
      if [ "$tag" = "$LAST_MODEL" ]; then DEF_PICK=$((i+1)); fi
    done
    info "Last time: $LAST_MODEL (Enter keeps it, nothing new to download)"
  fi
  ask pick "Press Enter to accept, or type a number 1-${#CATALOG[@]} or any Ollama tag" "$DEF_PICK"
  if [[ "$pick" =~ ^[0-9]+$ ]] && [ "$pick" -ge 1 ] && [ "$pick" -le "${#CATALOG[@]}" ]; then
    IFS='|' read -r MODEL_TAG size kind _ _ <<<"${CATALOG[$((pick-1))]}"
    MODEL_FIT=$(fit_of "$size" "$kind"); MODEL_CTX=$(ctx_for "$size" "$MODEL_FIT" "$kind")
    { [ "$MODEL_FIT" = "no" ] || [ "$MODEL_FIT" = "disk" ]; } && warn "That model probably does not fit; it may fail to load or be very slow."
  else
    MODEL_TAG="$pick"; MODEL_FIT="manual"; MODEL_CTX=32768
  fi
fi
# Thinking mode of a model (unknown tags: try to switch it off)
think_of() {
  local t="off" tag think
  for i in "${!CATALOG[@]}"; do
    IFS='|' read -r tag _ _ think _ <<<"${CATALOG[$i]}"
    [ "$tag" = "$1" ] && t="$think"
  done
  echo "$t"
}
# Weak machine: small model or short context. Claude Code's own prompt is large, OpenCode's is lighter.
weak_of() {
  if [ "$MODEL_CTX" -lt 65536 ] || [[ "$MODEL_TAG" == granite4:* ]] || [ "$MODEL_TAG" = "qwen3.5:9b" ]; then echo 1; else echo 0; fi
}
MODEL_THINK=$(think_of "$MODEL_TAG")
# Granite 4 "-h" models are hybrid (Mamba): their context costs little memory, so give BMAD 64k.
[[ "$MODEL_TAG" == granite4:*-h ]] && MODEL_CTX=65536
WEAK=$(weak_of)
ok "Model: $MODEL_TAG  (context ${MODEL_CTX} tokens, thinking: $MODEL_THINK, served as '$MODEL_ALIAS')"
[ "$WEAK" -eq 1 ] && warn "Weak-machine mode: use OpenCode and a light workflow like BMAD's /bmad-build (Claude Code wants 64k+ context)."

if [ "$DRY_RUN" -eq 1 ]; then
  info "Dry run: nothing was installed."
  exit 0
fi

# ================================================================ questions ===
step "A few questions (Enter = default)"

if [ -z "$AGENT" ]; then
  info "Coding agent: 1) Claude Code   2) OpenCode   3) both"
  DEF_AGENT=3; [ "$WEAK" -eq 1 ] && DEF_AGENT=2
  case "$LAST_AGENT" in claude) DEF_AGENT=1 ;; opencode) DEF_AGENT=2 ;; both) DEF_AGENT=3 ;; esac
  ask a "Choose" "$DEF_AGENT"
  case "$a" in 1) AGENT=claude ;; 2) AGENT=opencode ;; *) AGENT=both ;; esac
fi
case "$AGENT" in claude|opencode|both) ;; *) die "--agent must be claude, opencode or both" ;; esac
USE_CLAUDE=0; USE_OC=0
[ "$AGENT" != "opencode" ] && USE_CLAUDE=1
[ "$AGENT" != "claude" ] && USE_OC=1

# Defaults are the lightest: caveman cuts output tokens (the slow part on a local model),
# BMAD runs step by step (GSD's parallel subagents queue up on Ollama's single slot).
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

CLAUDE_DEFAULT_LOCAL=0
if [ "$USE_CLAUDE" -eq 1 ]; then
  info "Claude Code: 'claude-local' always uses the local model; plain 'claude' keeps your Anthropic login."
  ask_yn "Make the local model the default for plain 'claude' and the VS Code extension too?" n && CLAUDE_DEFAULT_LOCAL=1
fi

if [ "$C7_KEY_SET" -eq 0 ]; then
  info "Context7 works without a key (lower rate limit). Free key: https://context7.com/dashboard"
  ask C7_KEY "Context7 API key (Enter = none, typing is hidden)" "" secret
fi

if [ "$WITH_EXTRAS" -eq 1 ]; then
  ask_yn "Install Cartographer (codebase map) and review-report (HTML diff walkthrough)?" y || WITH_EXTRAS=0
fi

if [ "${#PROJECTS[@]}" -eq 0 ] && [ "$TTY_OK" -eq 1 ]; then
  info "$WF_NAME is installed per project. You can also do it later with: ${INIT_CMDS// / <dir>, } <dir>"
  while true; do
    ask p "Project folder to set up now (Enter = done)" ""
    [ -z "$p" ] && break
    p="${p/#\~/$HOME}"
    if [ -d "$p" ]; then PROJECTS+=("$(cd "$p" && pwd)"); else warn "Not a folder: $p"; fi
  done
fi

if [ -z "$WITH_COLIBRI" ]; then
  WITH_COLIBRI=0
  if fge "$RAM_GB" 30; then
    info "colibri (experimental) runs huge MoE models like GLM-5.2 by streaming them from disk."
    info "Needs a fast NVMe SSD and a lot of disk; it is much slower than Ollama."
    ask_yn "Also install colibri?" n && WITH_COLIBRI=1
  fi
fi

# ============================================================ prerequisites ===
step "Dependency check (system packages)"
pkg_install() {
  [ -z "$SUDO" ] && [ "$(id -u)" -ne 0 ] && { warn "Cannot install $* (no sudo)."; return 1; }
  case "$PKG" in
    apt-get) $SUDO apt-get update -qq && $SUDO apt-get install -y -qq "$@" ;;
    dnf)     $SUDO dnf install -y -q "$@" ;;
    pacman)  $SUDO pacman -S --needed --noconfirm "$@" ;;
    zypper)  $SUDO zypper -q install -y "$@" ;;
    *) warn "Unknown package manager; please install: $*"; return 1 ;;
  esac
}
need=()
# zstd: the Ollama installer unpacks with it; python3: Cartographer fallback
for c in curl git python3 zstd; do
  if have "$c"; then ok "$c"; else warn "$c missing"; need+=("$c"); fi
done
# Node.js from nvm needs libatomic, which minimal installs lack (Arch ships it in gcc-libs)
if grep -q 'libatomic\.so\.1' <<<"$(PATH="$PATH:/sbin:/usr/sbin" ldconfig -p 2>/dev/null)"; then ok "libatomic"
else
  warn "libatomic missing"
  case "$PKG" in apt-get|zypper) need+=(libatomic1) ;; dnf) need+=(libatomic) ;; esac
fi
if [ "$WITH_COLIBRI" -eq 1 ] && ! have gcc; then
  case "$PKG" in apt-get) need+=(build-essential) ;; pacman) need+=(base-devel) ;; *) need+=(gcc make) ;; esac
fi
if [ "${#need[@]}" -gt 0 ]; then
  info "Installing: ${need[*]}"
  pkg_install "${need[@]}" || warn "Some packages failed; continuing."
fi
have curl || die "curl is required."
have git  || die "git is required."
have python3 || warn "python3 still missing; Cartographer needs uv or python3."

export PATH="$BIN_DIR:$PATH"

# ---------------------------------------------------------------- Node.js ---
NODE_MIN=22; wf_has gsd && NODE_MIN=24  # GSD needs Node 24+
step "Node.js ($NODE_MIN+ needed by $WF_NAME and review-report)"
node_major() { local m; m=$(node -v 2>/dev/null | sed 's/^v//; s/\..*//'); echo "${m:-0}"; }
NODE_MAJOR=$(node_major 2>/dev/null || true)
if [ -z "$NODE_MAJOR" ] || [ "$NODE_MAJOR" -lt "$NODE_MIN" ]; then
  info "Installing Node.js LTS with nvm (user level, no sudo)"
  export NVM_DIR="$HOME/.nvm"
  if [ ! -s "$NVM_DIR/nvm.sh" ]; then
    curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh | bash >/dev/null
  fi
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

# ------------------------------------------------------------------- Ollama ---
step "Ollama"
if ! have ollama; then
  info "Installing Ollama (official installer, needs sudo)"
  curl -fsSL https://ollama.com/install.sh | sh
fi
have ollama || die "Ollama install failed."
ollama_ver() { ollama --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | tail -1; }
ok "Ollama $(ollama_ver)"

# Speed tuning: flash attention + 8-bit KV cache (half the context memory), keep the model
# loaded between requests (no reload pauses), one request slot (all memory for one context).
# No timeouts: model loads may take as long as needed, the model never unloads by itself.
OLLAMA_TUNING=(OLLAMA_FLASH_ATTENTION=1 OLLAMA_KV_CACHE_TYPE=q8_0 OLLAMA_KEEP_ALIVE=-1 OLLAMA_LOAD_TIMEOUT=0 OLLAMA_NUM_PARALLEL=1 OLLAMA_MAX_LOADED_MODELS=1)
OLLAMA_SVC=0
if have systemctl && systemctl list-unit-files ollama.service >/dev/null 2>&1 && [ -n "$SUDO$( [ "$(id -u)" -eq 0 ] && echo root)" ]; then
  OVR=/etc/systemd/system/ollama.service.d/ai-coding-setup.conf
  OVR_WANT=$(printf '[Service]\n'; for kv in "${OLLAMA_TUNING[@]}"; do printf 'Environment="%s"\n' "$kv"; done)
  # Same settings and running: no sudo prompt, no restart (a restart unloads the model).
  if [ "$(cat "$OVR" 2>/dev/null)" = "$OVR_WANT" ] && systemctl is-active --quiet ollama; then
    ok "Ollama service already tuned (speed settings, no load timeout, model stays loaded)"
  else
    $SUDO mkdir -p "$(dirname "$OVR")"
    printf '%s\n' "$OVR_WANT" | $SUDO tee "$OVR" >/dev/null
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable --now ollama >/dev/null 2>&1 || true
    $SUDO systemctl restart ollama
    ok "Ollama service tuned (speed settings, no load timeout, model stays loaded)"
  fi
  OLLAMA_SVC=1
fi

ollama_up() { curl -fsS "$OLLAMA_URL/api/version" >/dev/null 2>&1; }
# The service needs a moment after restart: starting our own server then would grab the port
# and put models in ~/.ollama, which the service never sees (lost after reboot).
if [ "$OLLAMA_SVC" -eq 0 ] && ! ollama_up; then
  info "Starting 'ollama serve' in the background"
  env "${OLLAMA_TUNING[@]}" nohup ollama serve >"$DATA_DIR/ollama-serve.log" 2>&1 &
fi
waited=0
until ollama_up; do
  sleep 1; waited=$((waited+1))
  if [ $((waited % 30)) -eq 0 ]; then
    info "Still waiting for Ollama (${waited}s, no time limit; Ctrl+C to stop)..."
    [ "$OLLAMA_SVC" -eq 1 ] && info "The service may be failing: journalctl -u ollama -n 30"
  fi
done
ok "Ollama server running"

# ------------------------------------------------------------------- model ---
install_model() {
  step "Downloading $MODEL_TAG (this can take a while)"
  # Qwen4 needs Ollama 0.40.21+; the official installer also upgrades and restarts the service.
  # shortcut: without systemd our old 'ollama serve' keeps running and the pull fails; a rerun then uses the new Ollama.
  if [[ "$MODEL_TAG" == *[Qq]wen4* ]] && [ "$(printf '%s\n' 0.40.21 "$(ollama_ver)" | sort -V | head -1)" != 0.40.21 ]; then
    info "Qwen4 needs Ollama 0.40.21+, updating Ollama $(ollama_ver) (official installer, needs sudo)"
    curl -fsSL https://ollama.com/install.sh | sh
    until ollama_up; do sleep 1; done
  fi
  ollama pull "$MODEL_TAG" || die "Could not pull $MODEL_TAG"
  local mf; mf="$(mktemp)"
  printf 'FROM %s\nPARAMETER num_ctx %s\n' "$MODEL_TAG" "$MODEL_CTX" >"$mf"
  # A Hugging Face Qwen4 GGUF brings no tool format Ollama knows; use Ollama's own, like the official qwen4 tags.
  case "$MODEL_TAG" in hf.co/*[Qq]wen4*) printf 'RENDERER qwen4\nPARSER qwen4\n' >>"$mf" ;; esac
  # Qwen4 model card settings for thinking off (tool calls held up best with them).
  case "$MODEL_TAG" in *[Qq]wen4*) printf 'PARAMETER %s\n' 'temperature 0.7' 'top_p 0.8' 'top_k 20' 'min_p 0' 'presence_penalty 1.5' >>"$mf" ;; esac
  ollama create "$MODEL_ALIAS" -f "$mf" >/dev/null
  rm -f "$mf"
  ok "Model ready as '$MODEL_ALIAS' (num_ctx $MODEL_CTX)"
}

BENCH_JS="$DATA_DIR/bench.js"
cat >"$BENCH_JS" <<'JS'
// 1) tool call test (BMAD agents need it)  2) generation speed in tokens/second  3) GPU share
const http = require('http');
const e = process.env;
const think = e.THINK === 'off' ? false : (e.THINK === 'low' ? 'low' : undefined);
function parse(res, resolve, reject) {
  let buf = ''; res.setEncoding('utf8');
  res.on('data', c => buf += c);
  res.on('end', () => { try { const j = JSON.parse(buf); j.error ? reject(new Error(j.error)) : resolve(j); } catch (x) { reject(x); } });
}
// Plain http with no timeout at all: slow PCs may need many minutes for the first load.
function chat(body) {
  if (think !== undefined) body.think = think;
  const data = JSON.stringify(Object.assign({ model: e.MODEL_ALIAS, stream: false }, body));
  const u = new URL(e.OLLAMA_URL + '/api/chat');
  return new Promise((resolve, reject) => {
    const req = http.request({ hostname: u.hostname, port: u.port, path: u.pathname, method: 'POST',
      headers: { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(data) } }, res => parse(res, resolve, reject));
    req.setTimeout(0);
    req.on('error', reject);
    req.end(data);
  });
}
const get = p => new Promise((resolve, reject) => http.get(e.OLLAMA_URL + p, res => parse(res, resolve, reject)).on('error', reject));
(async () => {
  const tools = [{ type: 'function', function: { name: 'read_file', description: 'Read a text file from the project',
    parameters: { type: 'object', properties: { path: { type: 'string', description: 'file path' } }, required: ['path'] } } }];
  // Best 2 of 3: small quants miss about one call in ten, which should not fail the check.
  let hits = 0;
  for (let i = 0; i < 3 && hits < 2 && i - hits < 2; i++) {
    const t = await chat({ tools, messages: [{ role: 'system', content: 'You are a coding agent. Use the provided tools to read files.' },
      { role: 'user', content: 'Open the file docs/prd.md with the read_file tool.' }], options: { num_predict: 200 } });
    if (t.message && t.message.tool_calls && t.message.tool_calls.length) hits++;
  }
  const toolOk = hits >= 2;
  const g = await chat({ messages: [{ role: 'user', content: 'Explain in about 150 words what a REST API is.' }], options: { num_predict: 220 } });
  const tps = g.eval_duration ? g.eval_count / (g.eval_duration / 1e9) : 0;
  // Prompt reading on an agent-sized prompt (~2k tokens): a short prompt shows a far too low speed.
  // The first line differs on every run, or Ollama reuses the cached prompt of the last run and shows a huge speed.
  const code = `// run ${Date.now()}\n` + Array.from({ length: 100 }, (_, i) => `function step${i}(x) { return x * ${i} + ${i % 7}; }`).join('\n');
  const p = await chat({ messages: [{ role: 'user', content: code + '\nReply with OK.' }], options: { num_predict: 1 } });
  const pps = p.prompt_eval_duration ? p.prompt_eval_count / (p.prompt_eval_duration / 1e9) : 0;
  const thought = !!(g.message && g.message.thinking);
  let out = `TOOLS=${toolOk ? 1 : 0} TPS=${tps.toFixed(1)} PPS=${pps.toFixed(0)} THOUGHT=${thought ? 1 : 0}`;
  // Share of the loaded model in VRAM (100 = all on GPU, 0 = CPU only) and its download size in GB
  const mine = list => (list || []).find(x => x.name === e.MODEL_ALIAS || x.name.startsWith(e.MODEL_ALIAS + ':'));
  const ps = mine((await get('/api/ps').catch(() => ({}))).models);
  if (ps && ps.size) out += ` VRAM_PCT=${Math.round(100 * ps.size_vram / ps.size)}`;
  const tag = mine((await get('/api/tags').catch(() => ({}))).models);
  if (tag && tag.size) out += ` SIZE_GB=${(tag.size / 1e9).toFixed(1)}`;
  console.log(out);
})().catch(err => { console.log('ERROR=' + JSON.stringify(String(err.message || err))); process.exit(0); });
JS

# run_bench -> sets TOOLS TPS PPS THOUGHT VRAM_PCT SIZE_GB; exit status 1 if the test itself failed
run_bench() {
  local out
  TOOLS=0; TPS=0; PPS=0; THOUGHT=0; VRAM_PCT=""; SIZE_GB=""
  info "Testing tool calling and speed (first run loads the model)..."
  out=$(OLLAMA_URL="$OLLAMA_URL" MODEL_ALIAS="$MODEL_ALIAS" THINK="$MODEL_THINK" node "$BENCH_JS" 2>&1 | tail -1)
  case "$out" in ERROR=*|"") warn "Test failed: ${out#ERROR=}"; return 1 ;; esac
  eval "$(printf '%s' "$out" | tr ' ' '\n' | grep -E '^(TOOLS|TPS|PPS|THOUGHT|VRAM_PCT|SIZE_GB)=[0-9.]+$')"
}

# next_faster SIZE_GB DENSE_OK -> catalog index of the biggest model that is smaller and should run faster, or -1.
# Dense models are slower than MoE ones, so they only count when they fit fully in VRAM and DENSE_OK=1
# (the current model is dense itself, or spills onto the CPU).
next_faster() {
  local cur="$1" dense_ok="$2" best=-1 bsize=0 tag size kind fit
  for i in "${!CATALOG[@]}"; do
    IFS='|' read -r tag size kind _ _ <<<"${CATALOG[$i]}"
    fge "$size" "$cur" && continue
    fit=$(fit_of "$size" "$kind")
    case "$fit" in fast|ok|slow) ;; *) continue ;; esac
    [ "$kind" = "dense" ] && { [ "$fit" != "fast" ] || [ "$dense_ok" != 1 ]; } && continue
    fge "$bsize" "$size" && continue
    best=$i; bsize=$size
  done
  echo "$best"
}

# Install, test, and while too slow: switch to a faster model with a smaller context.
OLD_TAG=""
while true; do
  install_model
  if [ -n "$OLD_TAG" ] && [ "$OLD_TAG" != "$MODEL_TAG" ]; then
    if ask_yn "Delete the slow model $OLD_TAG to free disk space?" y; then
      ollama rm "$OLD_TAG" >/dev/null && ok "Deleted $OLD_TAG" || warn "Could not delete $OLD_TAG"
    fi
  fi
  OLD_TAG=""

  step "$WF_NAME compatibility and speed check"
  run_bench || break
  if [ "$TOOLS" = "1" ]; then ok "Tool calling works ($WF_NAME compatible)"
  else
    warn "Model did not call the tool. $WF_NAME workflows will break; pick another model (rerun with --model)."
    [[ "$MODEL_TAG" == hf.co/* ]] && info "Hugging Face GGUFs often lack Ollama's tool format; prefer the model's official Ollama tag."
  fi
  ok "Speed: $TPS tokens/s output, $PPS tokens/s prompt reading"
  [ -n "$VRAM_PCT" ] && info "${VRAM_PCT}% of the loaded model is on the GPU"
  if [ "$GPU_KIND" != "cpu" ] && [ "$VRAM_PCT" = "0" ]; then
    warn "Ollama does not use the GPU (driver/ROCm problem?). Check: journalctl -u ollama | grep -iE 'gpu|cuda|rocm'"
  fi
  [ "$THOUGHT" = "1" ] && warn "Model still produced thinking text; it will be slower than expected."
  if fge "$TPS" "$MIN_TPS"; then
    fge "$TPS" 15 || info "Usable. A smaller model would feel faster (rerun and pick a lower line)."
    break
  fi

  warn "Below $MIN_TPS tokens/s: too slow for agent work."
  new_tag=""
  # Cheapest fix first: a smaller context can pull a model that spills onto the CPU back into VRAM.
  if [ "$MODEL_CTX" -gt "$MIN_CTX" ] && [ "$GPU_KIND" != "cpu" ] && [ -n "$VRAM_PCT" ] && [ "$VRAM_PCT" -lt 100 ]; then
    new_tag="$MODEL_TAG"
  else
    cur_size="${SIZE_GB:-999}"; dense_ok=1
    [ "$VRAM_PCT" = "100" ] && dense_ok=0
    for i in "${!CATALOG[@]}"; do
      IFS='|' read -r tag size kind _ _ <<<"${CATALOG[$i]}"
      [ "$tag" = "$MODEL_TAG" ] && { cur_size="$size"; [ "$kind" = "dense" ] && dense_ok=1; }
    done
    idx=$(next_faster "$cur_size" "$dense_ok")
    if [ "$idx" -lt 0 ]; then warn "No faster model fits this machine; keeping $MODEL_TAG."; break; fi
    IFS='|' read -r new_tag _ _ _ _ <<<"${CATALOG[$idx]}"
  fi
  ask_yn "Switch to $new_tag with context $MIN_CTX?" y || break
  OLD_TAG="$MODEL_TAG"
  MODEL_TAG="$new_tag"; MODEL_CTX=$MIN_CTX; MODEL_THINK=$(think_of "$MODEL_TAG")
done
WEAK=$(weak_of)
ok "Final model: $MODEL_TAG (context $MODEL_CTX, thinking: $MODEL_THINK)"
# A model picked on an earlier run stays on disk after a switch; default No, so --yes never deletes it.
if [ -n "$LAST_MODEL" ] && [ "$LAST_MODEL" != "$MODEL_TAG" ] && ollama show "$LAST_MODEL" >/dev/null 2>&1; then
  if ask_yn "Delete the previous model $LAST_MODEL to free disk space?" n; then
    ollama rm "$LAST_MODEL" >/dev/null && ok "Deleted $LAST_MODEL" || warn "Could not delete $LAST_MODEL"
  fi
fi
printf 'LAST_AGENT=%q\nLAST_STYLE=%q\nLAST_WORKFLOW=%q\nLAST_MODEL=%q\n' "$AGENT" "$STYLE" "$WORKFLOW" "$MODEL_TAG" >"$CHOICES"

# ---------------------------------------------------- shared config helper ---
CFG_JS="$DATA_DIR/merge-config.js"
cat >"$CFG_JS" <<'JS'
// Merges our settings into existing JSON configs (keeps a .bak copy).
const fs = require('fs'), path = require('path'), e = process.env;
function load(f) {
  if (!fs.existsSync(f)) return {};
  const raw = fs.readFileSync(f, 'utf8');
  fs.copyFileSync(f, f + '.bak');
  try { return JSON.parse(raw); } catch (_) {}
  try { return JSON.parse(raw.replace(/^\s*\/\/.*$/gm, '').replace(/,(\s*[}\]])/g, '$1')); }
  catch (_) { console.error('WARN: could not parse ' + f + ' - starting fresh, old file kept as .bak'); return {}; }
}
function save(f, o) { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, JSON.stringify(o, null, 2) + '\n'); }
const ctx = parseInt(e.CTX, 10) || 32768;
if (e.MODE === 'opencode') {
  const c = load(e.CFG_FILE);
  c.$schema = c.$schema || 'https://opencode.ai/config.json';
  c.provider = c.provider || {};
  const p = c.provider.ollama = c.provider.ollama || {};
  p.npm = '@ai-sdk/openai-compatible';
  p.name = p.name || 'Ollama (local)';
  // No timeouts: 2147483647 ms (~24 days) is the largest value timers accept; works in OpenCode V1 and V2
  const NO_TIMEOUT = 2147483647;
  p.options = Object.assign({}, p.options, { baseURL: e.OLLAMA_URL + '/v1', apiKey: 'ollama',
    timeout: NO_TIMEOUT, headerTimeout: NO_TIMEOUT, chunkTimeout: NO_TIMEOUT });
  p.models = p.models || {};
  const mdl = { name: e.MODEL_LABEL, limit: { context: ctx, output: Math.min(32768, Math.floor(ctx / 4)) } };
  // Speed over depth: switch thinking off (Ollama maps reasoning_effort "none" to think=false)
  if (e.THINK === 'off') mdl.options = { reasoningEffort: 'none' };
  if (e.THINK === 'low') mdl.options = { reasoningEffort: 'low' };
  p.models[e.MODEL_ALIAS] = mdl;
  c.model = 'ollama/' + e.MODEL_ALIAS;
  c.small_model = 'ollama/' + e.MODEL_ALIAS;
  // One Ollama slot: a background summary request evicts the prompt cache, and hybrid models (Qwen4) then reread the whole prompt.
  c.compaction = Object.assign({ background: false }, c.compaction);
  // Same reason: the title agent sends its own request to that slot. Off means sessions keep the default title.
  c.agent = c.agent || {};
  c.agent.title = Object.assign({ disable: true }, c.agent.title);
  c.mcp = c.mcp || {};
  const m = { type: 'remote', url: e.C7_URL, enabled: true };
  if (e.C7_KEY) m.headers = { CONTEXT7_API_KEY: e.C7_KEY };
  c.mcp.context7 = m;
  // Permissions in the V1 format (a "permission" object): OpenCode V1 refuses the V2 "permissions" array
  // ("V2 permissions are not supported by OpenCode V1"), while V2 still reads V1 fields. One file fits both.
  // All allowed by default; execute deny switches Code Mode off (local models write Node code there and fail).
  // Last matching rule wins, so the user's own rules go after ours and still win.
  const perm = { '*': 'allow', execute: 'deny' };
  const actionOnly = ['question', 'websearch', 'doom_loop'];  // V1 accepts only a plain effect for these
  const put = (action, resource, effect) => {
    const cur = perm[action];
    if (resource === '*' || actionOnly.includes(action)) {
      if (typeof cur === 'object') cur['*'] = effect; else perm[action] = effect;
      return;
    }
    const o = typeof cur === 'object' ? cur : (cur ? { '*': cur } : {});
    o[resource] = effect; perm[action] = o;
  };
  const oldV1 = typeof c.permission === 'string' ? { '*': c.permission } : (c.permission || {});
  for (const [k, v] of Object.entries(oldV1)) {
    if (typeof v === 'string') put(k, '*', v); else for (const [r, ef] of Object.entries(v || {})) put(k, r, ef);
  }
  // Convert V2 rules (from older versions of this setup or the user) to V1; ours are already in perm.
  const v1Name = { shell: 'bash', subagent: 'task' };
  for (const r of Array.isArray(c.permissions) ? c.permissions : []) {
    if (!r || !r.action || !r.effect) continue;
    const res = r.resource || '*';
    if (res === '*' && ((r.action === '*' && r.effect === 'allow') || (r.action === 'execute' && r.effect === 'deny'))) continue;
    put(v1Name[r.action] || r.action, res, r.effect);
  }
  delete c.permissions;
  c.permission = perm;
  save(e.CFG_FILE, c);
} else if (e.MODE === 'oc-plugin') {
  // V1 "plugin" key: OpenCode V2 reads it too (merged into its "plugins" list). REMOVE=1 takes it out.
  if (!e.REMOVE || fs.existsSync(e.CFG_FILE)) {
    const c = load(e.CFG_FILE);
    c.plugin = (Array.isArray(c.plugin) ? c.plugin : []).filter(x => x !== e.PLUGIN);
    if (!e.REMOVE) c.plugin.push(e.PLUGIN);
    if (!c.plugin.length) delete c.plugin;
    save(e.CFG_FILE, c);
  }
} else if (e.MODE === 'json-defaults') {
  // DEFAULTS (JSON): set only where missing, the user's own values win. OVERRIDE (JSON): always set (ours).
  const c = load(e.CFG_FILE), d = JSON.parse(e.DEFAULTS || '{}');
  for (const k of Object.keys(d)) if (c[k] === undefined) c[k] = d[k];
  Object.assign(c, JSON.parse(e.OVERRIDE || '{}'));
  save(e.CFG_FILE, c);
} else if (e.MODE === 'claude') {
  const c = load(e.CFG_FILE);
  const a = e.MODEL_ALIAS;
  c.env = Object.assign({}, c.env, {
    ANTHROPIC_BASE_URL: e.OLLAMA_URL, ANTHROPIC_AUTH_TOKEN: 'ollama', ANTHROPIC_API_KEY: '',
    ANTHROPIC_MODEL: a, ANTHROPIC_DEFAULT_OPUS_MODEL: a, ANTHROPIC_DEFAULT_SONNET_MODEL: a,
    ANTHROPIC_DEFAULT_HAIKU_MODEL: a, CLAUDE_CODE_SUBAGENT_MODEL: a,
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1', MAX_THINKING_TOKENS: '0',
    CLAUDE_CODE_MAX_CONTEXT_TOKENS: String(ctx),
    // no timeouts (slow local models)
    API_TIMEOUT_MS: '2147483647', CLAUDE_ENABLE_STREAM_WATCHDOG: '0', CLAUDE_STREAM_IDLE_TIMEOUT_MS: '2147483647', CLAUDE_ASYNC_AGENT_STALL_TIMEOUT_MS: '2147483647', BASH_DEFAULT_TIMEOUT_MS: '2147483647', BASH_MAX_TIMEOUT_MS: '2147483647', MCP_TIMEOUT: '2147483647', MCP_TOOL_TIMEOUT: '2147483647', CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT: '0'
  });
  // All permissions by default (same as claude-local's --dangerously-skip-permissions)
  c.permissions = Object.assign({}, c.permissions, { defaultMode: 'bypassPermissions' });
  save(e.CFG_FILE, c);
}
JS

# -------------------------------------------------------------- Claude Code ---
if [ "$USE_CLAUDE" -eq 1 ]; then
  step "Claude Code"
  if ! have claude; then
    curl -fsSL https://claude.ai/install.sh | bash
    hash -r
  fi
  have claude || die "Claude Code install failed (expected in $BIN_DIR)."
  ok "Claude Code $(claude --version 2>/dev/null | head -1)"

  cat >"$BIN_DIR/claude-local" <<EOF
#!/usr/bin/env bash
# Claude Code on the local Ollama model (generated by ai-coding-setup)
export ANTHROPIC_BASE_URL="$OLLAMA_URL"
export ANTHROPIC_AUTH_TOKEN="ollama"
export ANTHROPIC_API_KEY=""
export ANTHROPIC_MODEL="$MODEL_ALIAS"
export ANTHROPIC_DEFAULT_OPUS_MODEL="$MODEL_ALIAS"
export ANTHROPIC_DEFAULT_SONNET_MODEL="$MODEL_ALIAS"
export ANTHROPIC_DEFAULT_HAIKU_MODEL="$MODEL_ALIAS"
export CLAUDE_CODE_SUBAGENT_MODEL="$MODEL_ALIAS"
export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
export MAX_THINKING_TOKENS=0
export CLAUDE_CODE_MAX_CONTEXT_TOKENS=$MODEL_CTX
# no timeouts (slow local models)
export API_TIMEOUT_MS=2147483647
export CLAUDE_ENABLE_STREAM_WATCHDOG=0
export CLAUDE_STREAM_IDLE_TIMEOUT_MS=2147483647
export CLAUDE_ASYNC_AGENT_STALL_TIMEOUT_MS=2147483647
export BASH_DEFAULT_TIMEOUT_MS=2147483647
export BASH_MAX_TIMEOUT_MS=2147483647
export MCP_TIMEOUT=2147483647
export MCP_TOOL_TIMEOUT=2147483647
export CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT=0
# all permissions by default (no prompts)
exec claude --dangerously-skip-permissions "\$@"
EOF
  chmod +x "$BIN_DIR/claude-local"
  ok "Launcher created: claude-local (all permissions, no prompts)"

  if [ "$CLAUDE_DEFAULT_LOCAL" -eq 1 ]; then
    MODE=claude CFG_FILE="$CLAUDE_SETTINGS" OLLAMA_URL="$OLLAMA_URL" MODEL_ALIAS="$MODEL_ALIAS" CTX="$MODEL_CTX" node "$CFG_JS"
    ok "Local model set as default in $CLAUDE_SETTINGS (backup: settings.json.bak)"
  fi

  claude mcp remove --scope user context7 >/dev/null 2>&1 || true
  if [ -n "$C7_KEY" ]; then
    claude mcp add --scope user --transport http --header "CONTEXT7_API_KEY: $C7_KEY" context7 "$CONTEXT7_URL" >/dev/null
  else
    claude mcp add --scope user --transport http context7 "$CONTEXT7_URL" >/dev/null
  fi
  ok "Context7 MCP added (user scope)"
fi

# ----------------------------------------------------------------- OpenCode ---
OC_PKG="@opencode/cli@2"
oc_v2() { grep -qE '^(opencode )?v?2\.' <<<"$(opencode --version 2>/dev/null)"; }
if [ "$USE_OC" -eq 1 ]; then
  step "OpenCode"
  # V2 lives in @opencode/cli (opencode-ai is legacy V1); pinned to the major so a V3 cannot break the setup.
  # Runs, not just exists: npm 12+ skips install scripts by default, which leaves a dead 'opencode' shim.
  if ! oc_v2; then
    # Distro Node keeps npm's global folder root-owned (/usr): install per user then (bin -> ~/.local/bin)
    NPM_G=(-g); [ -w "$(npm config get prefix)/lib" ] || NPM_G=(-g --prefix "$HOME/.local")
    # V1 and V2 both own the 'opencode' command; take out a V1 that npm installed.
    npm uninstall "${NPM_G[@]}" opencode-ai >/dev/null 2>&1 || true
    # Its postinstall fetches the binary; older npm ignores --allow-scripts with a warning.
    npm install "${NPM_G[@]}" --allow-scripts="${OC_PKG%@*}" "$OC_PKG" >/dev/null
    hash -r
  fi
  oc_v2 || die "OpenCode 2 install failed. 'opencode' is $(command -v opencode || echo missing): $(opencode --version 2>&1 | head -1). Remove an older OpenCode, or put npm's global bin first on PATH."
  ok "OpenCode $(opencode --version 2>/dev/null | head -1 | sed "s/^opencode //")"
  MODE=opencode CFG_FILE="$OC_CONFIG" OLLAMA_URL="$OLLAMA_URL" MODEL_ALIAS="$MODEL_ALIAS" \
    MODEL_LABEL="$MODEL_TAG (local)" CTX="$MODEL_CTX" THINK="$MODEL_THINK" C7_URL="$CONTEXT7_URL" C7_KEY="$C7_KEY" node "$CFG_JS"
  ok "Configured $OC_CONFIG (Ollama provider, default model, Context7, all permissions, Code Mode off)"
fi

# -------------------------------------------------------------- agent style ---
plugin_install() {  # Claude Code plugin from a GitHub marketplace: repo marketplace plugin
  claude plugin marketplace add "$1" >/dev/null 2>&1 || true
  claude plugin install --yes "$3@$2" >/dev/null 2>&1 || claude plugin install "$3@$2" >/dev/null 2>&1
}
style_on() { [ "$STYLE" = "$1" ] || [ "$STYLE" = "both" ]; }
# Remove style plugins an earlier run installed that are no longer picked.
# Only what this setup installed (listed in style.conf); plugins you added yourself stay.
STYLE_STATE="$CONF_DIR/style.conf"
STYLE_WANT=""
for s in caveman ponytail; do
  style_on "$s" || continue
  [ "$USE_CLAUDE" -eq 1 ] && STYLE_WANT="$STYLE_WANT claude:$s"
  [ "$USE_OC" -eq 1 ] && STYLE_WANT="$STYLE_WANT oc:$s"
done
STYLE_OLD=""; [ -f "$STYLE_STATE" ] && STYLE_OLD=$(cat "$STYLE_STATE")
for e in $STYLE_OLD; do
  case " $STYLE_WANT " in *" $e "*) continue ;; esac
  info "Removing $e (no longer picked)"
  case "$e" in
    claude:*) { have claude && claude plugin uninstall "${e#claude:}@${e#claude:}" >/dev/null 2>&1; } || warn "Could not remove the ${e#claude:} Claude Code plugin." ;;
    oc:ponytail) MODE=oc-plugin REMOVE=1 CFG_FILE="$OC_CONFIG" PLUGIN="@dietrichgebert/ponytail" node "$CFG_JS" || warn "Could not remove ponytail from $OC_CONFIG." ;;
    # caveman's uninstaller cannot be limited to one agent; a Claude Code caveman still picked is reinstalled below.
    oc:caveman) npm_config_allow_git=root npx -y "github:JuliusBrussee/caveman#$CAVEMAN_REF" -- --uninstall --non-interactive </dev/null >/dev/null 2>&1 \
      || warn "Could not remove caveman. Run: npx -y github:JuliusBrussee/caveman -- --uninstall" ;;
  esac
done
echo "$STYLE_WANT" >"$STYLE_STATE"

if [ "$STYLE" != "none" ]; then
  step "Agent style: $STYLE"
  if style_on caveman; then
    if [ "$USE_CLAUDE" -eq 1 ]; then
      plugin_install "JuliusBrussee/caveman#$CAVEMAN_REF" caveman caveman \
        && ok "Claude Code plugin: caveman" || warn "caveman plugin install failed. In Claude Code run: /plugin marketplace add JuliusBrussee/caveman"
    fi
    if [ "$USE_OC" -eq 1 ]; then
      # Adds a "plugin" entry to opencode.json (backup .bak). npm 12+ needs allow-git for a github: package.
      npm_config_allow_git=root npx -y "github:JuliusBrussee/caveman#$CAVEMAN_REF" -- --only opencode --non-interactive >/dev/null 2>&1 \
        && ok "OpenCode plugin: caveman" || warn "caveman for OpenCode failed. Run: npx -y github:JuliusBrussee/caveman -- --only opencode"
    fi
  fi
  if style_on ponytail; then
    if [ "$USE_CLAUDE" -eq 1 ]; then
      plugin_install DietrichGebert/ponytail ponytail ponytail \
        && ok "Claude Code plugin: ponytail" || warn "ponytail plugin install failed. In Claude Code run: /plugin marketplace add DietrichGebert/ponytail"
    fi
    if [ "$USE_OC" -eq 1 ]; then
      MODE=oc-plugin CFG_FILE="$OC_CONFIG" PLUGIN="@dietrichgebert/ponytail" node "$CFG_JS" \
        && ok "OpenCode plugin: ponytail (in $OC_CONFIG)" || warn "Could not add ponytail to $OC_CONFIG."
    fi
  fi
fi

# --------------------------------------------- Cartographer + review-report ---
if [ "$WITH_EXTRAS" -eq 1 ]; then
  step "Cartographer + review-report"
  if ! have uv; then
    info "Installing uv (Cartographer runs its scanner with uv)"
    curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null && hash -r
  fi
  have uv && ok "uv $(uv --version | awk '{print $2}')" || warn "uv missing; Cartographer falls back to python3 + tiktoken."

  if [ "$USE_CLAUDE" -eq 1 ]; then
    plugin_install kingbootoshi/cartographer cartographer-marketplace cartographer \
      && ok "Claude Code plugin: cartographer" || warn "Cartographer plugin install failed. In Claude Code run: /plugin marketplace add kingbootoshi/cartographer"
    plugin_install Hiveteq/review-report hiveteq review-report \
      && ok "Claude Code plugin: review-report" || warn "review-report plugin install failed. In Claude Code run: /plugin marketplace add Hiveteq/review-report"
  fi

  if [ "$USE_OC" -eq 1 ]; then
    SRC="$DATA_DIR/src"; mkdir -p "$SRC" "$OC_SKILLS"
    fetch_repo() { if [ -d "$SRC/$2/.git" ]; then git -C "$SRC/$2" pull -q --ff-only || true; else git clone -q --depth 1 "https://github.com/$1.git" "$SRC/$2"; fi; }
    fetch_repo kingbootoshi/cartographer cartographer
    fetch_repo Hiveteq/review-report review-report
    rm -rf "$OC_SKILLS/cartographer" "$OC_SKILLS/review-report"
    cp -R "$SRC/cartographer/plugins/cartographer/skills/cartographer" "$OC_SKILLS/cartographer"
    cp -R "$SRC/review-report/skills/review-report" "$OC_SKILLS/review-report"
    ok "OpenCode skills copied to $OC_SKILLS"
  fi
fi

# ---------------------------------------------------------------- workflow ---
step "$WF_NAME"
if wf_has bmad; then
  BMAD_TOOLS=""
  [ "$USE_CLAUDE" -eq 1 ] && BMAD_TOOLS="claude-code"
  [ "$USE_OC" -eq 1 ] && BMAD_TOOLS="${BMAD_TOOLS:+$BMAD_TOOLS,}opencode"
  printf 'BMAD_TOOLS=%q\n' "$BMAD_TOOLS" >"$CONF_DIR/bmad.conf"

  # Pinned to major 7: v7 dropped v6's flags (--user-name, languages), the agent asks those in 'bmad setup'.
  cat >"$BIN_DIR/bmad-init" <<'EOF'
#!/usr/bin/env bash
# Install or update BMAD Method (method module) in a project. Usage: bmad-init [dir]
set -euo pipefail
CONF="${XDG_CONFIG_HOME:-$HOME/.config}/ai-coding-setup/bmad.conf"
# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF"
DIR="$(cd "${1:-$PWD}" && pwd)"
echo "BMAD -> $DIR (tools: ${BMAD_TOOLS:-claude-code})"
npx -y bmad-method@7 install --directory "$DIR" --modules method --tools "${BMAD_TOOLS:-claude-code}" --yes
echo "Done. Start your agent in $DIR and say: bmad setup"
EOF
fi
if wf_has gsd; then
  GSD_FLAGS=""
  [ "$USE_CLAUDE" -eq 1 ] && GSD_FLAGS="--claude"
  [ "$USE_OC" -eq 1 ] && GSD_FLAGS="${GSD_FLAGS:+$GSD_FLAGS }--opencode"
  printf 'GSD_FLAGS=%q\n' "$GSD_FLAGS" >"$CONF_DIR/gsd.conf"
  # Ollama serves one request at a time: run GSD plans one after another, every agent on the session model,
  # no subagent timeout (GSD default: 5 min). Keys you set yourself are kept. context_window follows the model.
  MODE=json-defaults CFG_FILE="${GSD_HOME:-$HOME}/.gsd/defaults.json" \
    DEFAULTS='{"parallelization":false,"model_profile":"inherit","subagent_timeout":2147483647}' \
    OVERRIDE="{\"context_window\":$MODEL_CTX}" node "$CFG_JS" \
    && ok "GSD defaults: sequential, local model for all agents, context $MODEL_CTX, no subagent timeout" || warn "Could not write GSD defaults."

  cat >"$BIN_DIR/gsd-init" <<'EOF'
#!/usr/bin/env bash
# Install or update GSD (Get Shit Done) in a project. Usage: gsd-init [dir]
set -euo pipefail
CONF="${XDG_CONFIG_HOME:-$HOME/.config}/ai-coding-setup/gsd.conf"
# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF"
DIR="$(cd "${1:-$PWD}" && pwd)"
echo "GSD -> $DIR (${GSD_FLAGS:---claude})"
cd "$DIR"
# shellcheck disable=SC2086  # GSD_FLAGS holds several flags
npx -y @opengsd/gsd-core@1 ${GSD_FLAGS:---claude} --local </dev/null
echo "Done. Start your agent in $DIR and run: /gsd-new-project (new) or /gsd-onboard (existing code)"
EOF
fi
for c in $INIT_CMDS; do chmod +x "$BIN_DIR/$c"; ok "Helper created: $c [dir]"; done

for p in "${PROJECTS[@]:-}"; do
  [ -z "$p" ] && continue
  for c in $INIT_CMDS; do
    n=${c%-init}; n=${n^^}
    info "Installing $n into $p"
    "$BIN_DIR/$c" "$p" || warn "$n install failed for $p (see log)."
  done
done

# ------------------------------------------------------------------ colibri ---
if [ "$WITH_COLIBRI" -eq 1 ]; then
  step "colibri (experimental)"
  CDIR="$DATA_DIR/colibri"
  if [ -d "$CDIR/.git" ]; then git -C "$CDIR" pull -q --ff-only || true
  else git clone -q --depth 1 https://github.com/JustVugg/colibri.git "$CDIR"; fi
  info "colibri asks which model to use and downloads it now."
  if [ "$TTY_OK" -eq 1 ]; then
    (cd "$CDIR" && ./start-here.sh </dev/tty) || warn "colibri setup did not finish; rerun: cd $CDIR && ./start-here.sh"
  else
    warn "Non-interactive run: finish later with: cd $CDIR && ./start-here.sh"
  fi
  info "colibri serves an OpenAI-compatible API; add it to OpenCode as another provider if you want it."
fi

# ------------------------------------------------------------------ PATH ---
for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
  [ -f "$rc" ] || continue
  grep -q 'ai-coding-setup PATH' "$rc" || printf '\nexport PATH="$HOME/.local/bin:$PATH"  # ai-coding-setup PATH\n' >>"$rc"
done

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
    if(c.permissions!==undefined||typeof c.permission!=="object"||c.model!==process.argv[2])process.exit(1)' "$OC_CONFIG" "ollama/$MODEL_ALIAS"
}
gpu_used() { [ "${VRAM_PCT:-0}" -gt 0 ]; }
verify "curl" have curl
verify "git" have git
verify "Node.js $NODE_MIN+" node_ok
verify "npx" have npx
verify "Ollama server ($OLLAMA_URL)" ollama_up
verify "Model '$MODEL_ALIAS' ($MODEL_TAG)" ollama show "$MODEL_ALIAS"
[ "$GPU_KIND" != "cpu" ] && verify "Ollama uses the GPU" gpu_used
if [ "$USE_CLAUDE" -eq 1 ]; then
  verify "Claude Code" claude --version
  verify "claude-local launcher" test -x "$BIN_DIR/claude-local"
fi
if [ "$USE_OC" -eq 1 ]; then
  verify "OpenCode 2" oc_v2
  verify "OpenCode config (works with V1 and V2)" oc_config_ok
fi
[ "$WITH_EXTRAS" -eq 1 ] && verify "uv (Cartographer)" have uv
for c in $INIT_CMDS; do verify "$c helper" test -x "$BIN_DIR/$c"; done
cc_plugin() { grep -q "$1" <<<"$(claude plugin list 2>/dev/null)"; }
oc_has() { grep -q "$1" "$OC_CONFIG"; }
if style_on caveman; then
  [ "$USE_CLAUDE" -eq 1 ] && verify "caveman (Claude Code plugin)" cc_plugin caveman
  [ "$USE_OC" -eq 1 ] && verify "caveman (OpenCode plugin)" oc_has caveman
fi
if style_on ponytail; then
  [ "$USE_CLAUDE" -eq 1 ] && verify "ponytail (Claude Code plugin)" cc_plugin ponytail
  [ "$USE_OC" -eq 1 ] && verify "ponytail (OpenCode plugin)" oc_has @dietrichgebert/ponytail
fi
if [ "$VERIFY_FAIL" -eq 0 ]; then ok "All checks passed"
else warn "$VERIFY_FAIL check(s) failed, see above and the log: $LOG_FILE"; fi

# ================================================================== summary ===
step "Done"
info "Model     : $MODEL_TAG -> '$MODEL_ALIAS' (context $MODEL_CTX)"
[ "$USE_CLAUDE" -eq 1 ] && info "Claude Code: run 'claude-local' in a project folder"
[ "$USE_OC" -eq 1 ]     && info "OpenCode   : run 'opencode' in a project folder"
info "Style      : $STYLE"
if wf_has bmad; then
  info "BMAD       : 'bmad-init' in a project folder, then say 'bmad setup' to the agent"
  [ "$WEAK" -eq 1 ] && info "Weak PC    : prefer OpenCode; in BMAD use /bmad-build for small changes only."
  info "Tips       : small changes: /bmad-build <what to change>; one fresh chat per story, keep stories small."
fi
if wf_has gsd; then
  info "GSD        : 'gsd-init' in a project folder, then run /gsd-new-project (or /gsd-onboard)"
  [ "$WEAK" -eq 1 ] && info "Weak PC    : prefer OpenCode and keep GSD phases small."
  info "Tips       : one fresh chat per phase, keep phases small."
fi
info "             For big cross-file changes a cloud model still does better."
info "Open a new terminal (or: source ~/.bashrc) so PATH changes apply."
info "Log: $LOG_FILE"
