#!/usr/bin/env bash
# Fast checks for setup.sh and setup.ps1, no installs: lint, parse, the model catalog, config merger,
# question/choice logic, style plugin removal, model picks (via --dry-run), Strata fallback, the opencode wrapper.
# Usage: bash tests/check.sh     (shellcheck and pwsh are used when on PATH, else skipped)
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
FAIL=0
pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAIL=$((FAIL+1)); }
# check "label" "expected" "actual"
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1"; printf '       expected: %s\n       actual:   %s\n' "$2" "$3"; fi; }
# Cut the lines between two patterns (inclusive) out of a file
# (patterns go through ENVIRON: awk -v would eat their backslashes)
cut_out() { A="$2" B="$3" awk '$0 ~ ENVIRON["A"] {f=1} f {print} f && $0 ~ ENVIRON["B"] {exit}' "$1"; }
nocolor() { sed 's/\x1b\[[0-9;]*m//g'; }

echo "Lint and parse"
if bash -n setup.sh && sh -n opencode-wrapper.sh; then pass "setup.sh and opencode-wrapper.sh syntax"; else fail "setup.sh and opencode-wrapper.sh syntax"; fi
if node --check merge-config.js; then pass "merge-config.js syntax"; else fail "merge-config.js syntax"; fi
if command -v shellcheck >/dev/null; then
  if shellcheck -S warning setup.sh opencode-wrapper.sh tests/check.sh tests/smoke.sh; then pass "shellcheck"; else fail "shellcheck"; fi
else echo "  skip shellcheck (not installed)"; fi
HAVE_PWSH=0; command -v pwsh >/dev/null && HAVE_PWSH=1
if [ "$HAVE_PWSH" -eq 1 ]; then
  out=$(pwsh -NoProfile -Command 'foreach ($f in "./setup.ps1", "./opencode-wrapper.ps1") { $t=$null;$e=$null;[void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $f),[ref]$t,[ref]$e); $e | ForEach-Object { "{0} {1}: {2}" -f $f, $_.Extent.StartLineNumber, $_.Message } }')
  check "setup.ps1 and opencode-wrapper.ps1 parse" "" "$out"
else echo "  skip setup.ps1 checks (pwsh not installed)"; fi
for f in setup.sh setup.ps1; do n=$(wc -l <"$f"); [ "$n" -lt 600 ] && pass "$f under 600 lines ($n)" || fail "$f under 600 lines ($n)"; done

echo "Model catalog (models.tsv)"
check "every row has 10 tab-separated columns" "" "$(awk -F'\t' 'NF != 10 {print NR}' models.tsv)"
check "an id always has the same engine, ctx, hf and args" "" \
  "$(awk -F'\t' 'NR > 1 {v = $4 FS $8 FS $9 FS $10; if (($1 in s) && s[$1] != v) print $1; s[$1] = v}' models.tsv)"
check "modes and roles are known" "" "$(awk -F'\t' 'NR > 1 && ($2 !~ /^(gpu|cpu|hybrid)$/ || $3 !~ /^(strong|fast)$/ || $4 !~ /^(llama\.cpp|strata)$/) {print NR}' models.tsv)"

echo "Config merger (merge-config.js)"
merge() { env "$@" node merge-config.js; }
json() { node -e 'process.stdout.write(JSON.stringify(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))))' "$1"; }
P=@dietrichgebert/ponytail
echo '{"model":"m","plugin":["./plugins/caveman"]}' >"$T/oc.json"
merge MODE=oc-plugin CFG_FILE="$T/oc.json" PLUGIN=$P; merge MODE=oc-plugin CFG_FILE="$T/oc.json" PLUGIN=$P
check "plugin add is idempotent, keeps others" '{"model":"m","plugin":["./plugins/caveman","@dietrichgebert/ponytail"]}' "$(json "$T/oc.json")"
merge MODE=oc-plugin REMOVE=1 CFG_FILE="$T/oc.json" PLUGIN=./plugins/caveman; merge MODE=oc-plugin REMOVE=1 CFG_FILE="$T/oc.json" PLUGIN=$P
check "plugin remove drops an empty list" '{"model":"m"}' "$(json "$T/oc.json")"
merge MODE=oc-plugin REMOVE=1 CFG_FILE="$T/none.json" PLUGIN=$P
check "plugin remove does not create a missing file" "no" "$([ -e "$T/none.json" ] && echo yes || echo no)"
echo '{"context_window":65536,"subagent_timeout":600000,"mine":1}' >"$T/gsd.json"
gsd_set() { merge MODE=json-set CFG_FILE="$T/gsd.json" VALUES='{"parallelization":false,"subagent_timeout":1,"context_window":65536}' 2>&1; }
out=$(gsd_set)
check "json-set: our values win, each replaced one is named, other keys stay" "{\"context_window\":65536,\"subagent_timeout\":1,\"mine\":1,\"parallelization\":false}|NOTE: $T/gsd.json: subagent_timeout was 600000, now 1" "$(json "$T/gsd.json")|$out"
check "json-set: a rerun replaces nothing" "" "$(gsd_set)"

# REQ-05 and REQ-07: several models, a rerun adds one, the user's own entries stay byte-for-byte
swap() { local m="" id; for id in "$@"; do m="$m,{\"id\":\"$id\",\"name\":\"$id (x)\",\"cmd\":\"srv --alias $id --port \${PORT}\"}"; done
  merge MODE=llama-swap CFG_FILE="$T/swap.yaml" MODELS="[${m#,}]"; }
cat >"$T/swap.yaml" <<'EOF'
# my own setup
healthCheckTimeout: 900
models:
  "mine":
    name: "My model"
    # keep this comment
    cmd: |
      /opt/llama-server -m /m.gguf
      --port ${PORT}

  other-mine:
    cmd: srv --port ${PORT}
EOF
cp "$T/swap.yaml" "$T/swap.orig"
swap a b; swap c
check "llama-swap: own entries kept byte-for-byte" "$(sed -n '4,13p' "$T/swap.orig")" "$(sed -n '5,14p' "$T/swap.yaml")"
check "llama-swap: --model a,b then c lists a, b and c" '"a": "b": "c":' "$(grep -oE '^  "[abc]":' "$T/swap.yaml" | tr -d ' ' | tr '\n' ' ' | sed 's/ $//; s/:"/: "/g')"
check "llama-swap: own healthCheckTimeout kept, globalTTL added" "healthCheckTimeout: 900 globalTTL: 1800" \
  "$(grep -oE '^(healthCheckTimeout|globalTTL): [0-9]+' "$T/swap.yaml" | tr '\n' ' ' | sed 's/ $//')"
cp "$T/swap.yaml" "$T/swap.1"; swap c
check "llama-swap: a rerun with the same model changes nothing" "" "$(diff "$T/swap.1" "$T/swap.yaml")"
rm -f "$T/new.yaml"; merge MODE=llama-swap CFG_FILE="$T/new.yaml" MODELS='[{"id":"s","name":"S","cmd":"sh -c \"x && exec sleep infinity\"","cmdStop":"sh -c \"x --stop; kill ${PID}\"","proxy":"http://127.0.0.1:8080"}]'
check "llama-swap: new file has the TTL, health timeout and a Strata entry" "globalTTL: 1800;healthCheckTimeout: 600;\"s\":;cmdStop: |;proxy: http://127.0.0.1:8080" \
  "$(grep -oE '^(globalTTL|healthCheckTimeout): [0-9]+|"s":|cmdStop: \||proxy: [^ ]+' "$T/new.yaml" | tr '\n' ';' | sed 's/;$//')"
# A user's CRLF file with a BOM, keys with a colon and an own entry named like a catalog id
printf '\xef\xbb\xbf# mine\r\nmodels:\r\n  "gpt-oss-20b:high":\r\n    cmd: srv high\r\n  gpt-oss-20b:low:\r\n    cmd: srv low\r\n  "a":\r\n    cmd: my own a\r\n' >"$T/crlf.yaml"
cp "$T/crlf.yaml" "$T/crlf.orig"
merge MODE=llama-swap CFG_FILE="$T/crlf.yaml" MODELS='[{"id":"gpt-oss-20b","name":"g","cmd":"srv g"},{"id":"a","name":"a","cmd":"srv a"}]' 2>"$T/crlf.err"
check "llama-swap: BOM and CRLF kept, own lines byte-for-byte" "efbbbf|$(wc -l <"$T/crlf.yaml")|same" \
  "$(head -c3 "$T/crlf.yaml" | od -An -tx1 | tr -d ' ')|$(grep -c $'\r$' "$T/crlf.yaml")|$(cmp -s <(sed -n '3,8p' "$T/crlf.orig") <(sed -n '5,10p' "$T/crlf.yaml") && echo same)"
check "llama-swap: keys with a colon are not taken for gpt-oss-20b" "1|1|1" \
  "$(grep -c '^  "gpt-oss-20b:high":' "$T/crlf.yaml")|$(grep -c '^  gpt-oss-20b:low:' "$T/crlf.yaml")|$(grep -c '^  "gpt-oss-20b":' "$T/crlf.yaml")"
check "llama-swap: own entry with a catalog id kept, not doubled, warned" "1|1|1" \
  "$(grep -c '"a":' "$T/crlf.yaml")|$(grep -c 'my own a' "$T/crlf.yaml")|$(grep -c 'kept your own llama-swap entry "a"' "$T/crlf.err")"
if command -v llama-swap >/dev/null; then
  if llama-swap -config "$T/new.yaml" -validate >/dev/null 2>&1 && llama-swap -config "$T/swap.yaml" -validate >/dev/null 2>&1; then pass "llama-swap -validate accepts the files"
  else fail "llama-swap -validate accepts the files"; fi
fi

oc_merge() { local m="" id; for id in "$@"; do m="$m,{\"id\":\"$id\",\"name\":\"$id (x)\",\"ctx\":65536}"; done
  merge MODE=opencode CFG_FILE="$T/opencode.json" MODELS="[${m#,}]" MODEL="$1" BASE_URL=http://127.0.0.1:8090/v1 C7_URL=https://c7; }
echo '{"share":"disabled","providers":{"mine":{"package":"@opencode/ai/providers/openai-compatible","models":{"m1":{}}}},"compaction":{"auto":true,"background":true},"agent":{"title":{"disable":false,"model":"x"}}}' >"$T/opencode.json"
oc_merge a b 2>"$T/oc.note"; oc_merge c 2>>"$T/oc.note"
oc_get() { node -e 'const c=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); console.log(eval(process.argv[2]))' "$T/opencode.json" "$1"; }
check "opencode: local models a, b and c, default is the last strong pick" "a,b,c local/c local/c" \
  "$(oc_get 'Object.keys(c.provider.local.models)+" "+c.model+" "+c.small_model')"
check "opencode: own keys and V2 providers kept, single-slot settings win and are named once" \
  'disabled {"mine":{"package":"@opencode/ai/providers/openai-compatible","models":{"m1":{}}}} {"auto":true,"background":false} {"disable":true,"model":"x"} compaction.background was true, now false;agent.title.disable was false, now true;' \
  "$(oc_get 'c.share+" "+JSON.stringify(c.providers)+" "+JSON.stringify(c.compaction)+" "+JSON.stringify(c.agent.title)') $(sed 's/^NOTE: [^ ]*: //' "$T/oc.note" | tr '\n' ';')"
check "opencode: llama-swap URL, context and V1 permissions" "http://127.0.0.1:8090/v1 65536 8192 allow deny" \
  "$(oc_get 'c.provider.local.options.baseURL+" "+c.provider.local.models.a.limit.context+" "+c.provider.local.models.a.limit.output+" "+c.permission["*"]+" "+c.permission.execute')"
echo '{"provider":{"ollama":{"name":"Ollama (local)","models":{"local-coder":{}}},"mine":{"models":{"x":{}}}}}' >"$T/opencode.json"; oc_merge a
check "F7 opencode: the old Ollama provider (only local-coder) is removed, other providers stay" "mine,local" "$(oc_get 'Object.keys(c.provider).join()')"
echo '{"provider":{"ollama":{"models":{"local-coder":{},"qwen":{}}}}}' >"$T/opencode.json"; oc_merge a
check "F7 opencode: an Ollama provider with other models stays" "ollama,local" "$(oc_get 'Object.keys(c.provider).join()')"
printf '{ broken' >"$T/opencode.json"; oc_merge a 2>"$T/inv.err"; oc_merge b 2>>"$T/inv.err"
merge MODE=oc-plugin CFG_FILE="$T/opencode.json" PLUGIN=$P
check "F9 unparseable config: the original survives several merges as .invalid, WARN names it" "{ broken|1|local/b" \
  "$(cat "$T/opencode.json.invalid")|$(grep -c "old file kept as $T/opencode.json.invalid" "$T/inv.err")|$(oc_get 'c.model')"

echo "Questions and choice memory (setup.sh)"
cut_out setup.sh '^if \[ -z "\$STYLE" \]' 'GSD runs parallel subagents' >"$T/q.sh"; echo true >>"$T/q.sh"
q_sh() {  # q_sh "VAR=value ..." -> "style workflow init" or "die"
  bash -c "set -euo pipefail; info(){ :; }; warn(){ :; }; die(){ echo die; exit 1; }
    ask(){ printf -v \"\$1\" '%s' \"\$3\"; }
    STYLE=''; WORKFLOW=''; WEAK=0; LAST_STYLE=''; LAST_WORKFLOW=''; $1
    . '$T/q.sh'; echo \"\$STYLE \$WORKFLOW \$INIT_CMDS\""
}
check "defaults are caveman + bmad" "caveman bmad bmad-init" "$(q_sh '')"
check "last picks are the defaults" "ponytail gsd gsd-init" "$(q_sh 'LAST_STYLE=ponytail LAST_WORKFLOW=gsd')"
check "flags beat last picks" "none bmad bmad-init" "$(q_sh 'STYLE=none WORKFLOW=bmad LAST_STYLE=both LAST_WORKFLOW=gsd')"
check "bad --style stops" "die" "$(q_sh 'STYLE=bad')"
check "bad --workflow stops" "die" "$(q_sh 'WORKFLOW=x')"
check "--workflow both makes both helpers" "caveman both bmad-init gsd-init" "$(q_sh 'WORKFLOW=both')"
check "both from last run is the default" "caveman both bmad-init gsd-init" "$(q_sh 'LAST_WORKFLOW=both')"

echo "Style plugin removal (setup.sh)"
cut_out setup.sh '^style_on\(\)' '^echo "\$STYLE_WANT" >"\$STYLE_STATE"' >"$T/r.sh"
# The fake npx prints the arg, HOME and OPENCODE_CONFIG_DIR it gets, and agent homes set outside (must be gone).
mkdir -p "$T/npxbin"; printf '#!/bin/sh\necho "npx-caveman $4 ${HOME#%s/} ${OPENCODE_CONFIG_DIR#%s/} ${CLAUDE_CONFIG_DIR:-unset} ${CODEX_HOME:-unset}" >&3\n' "$T" "$T" >"$T/npxbin/npx"; chmod +x "$T/npxbin/npx"
r_sh() {  # r_sh "old state" STYLE -> calls made, then the new state
  echo "$1" >"$T/style.conf"
  PATH="$T/npxbin:$PATH" CLAUDE_CONFIG_DIR=/real CODEX_HOME=/real OPENCODE_CONFIG_DIR="${OCD:-}" bash -c "set -euo pipefail; CONF_DIR='$T'; DATA_DIR='$T'; STYLE=$2; OC_CONFIG='$T/oc/opencode.json'; CFG_JS=x; CAVEMAN_REF=v
    info(){ :; }; warn(){ echo \"warn \$*\"; }; have(){ return 0; }; node(){ echo \"node \$MODE \${REMOVE:-} \$PLUGIN\" >&3; }
    . '$T/r.sh'" 3>&1 | tr '\n' ';'
  tr -s ' ' <"$T/style.conf" | sed 's/^ //'
}
check "F8 switch to ponytail: caveman uninstall sees an empty HOME and only our OpenCode dir, no other agent home" \
  "npx-caveman --uninstall no-claude oc unset unset;oc:ponytail" "$(r_sh 'claude:caveman oc:caveman claude:ponytail oc:ponytail' ponytail)"
check "style none removes everything ours" \
  "node oc-plugin 1 @dietrichgebert/ponytail;npx-caveman --uninstall no-claude oc unset unset;" "$(r_sh 'oc:ponytail oc:caveman' none)"
check "nothing recorded, nothing removed" "oc:caveman" "$(r_sh '' caveman)"
check "F8 a user-set OPENCODE_CONFIG_DIR (where caveman installed itself) is where the uninstall looks" "npx-caveman --uninstall no-claude mine unset unset;" "$(OCD="$T/mine" r_sh 'oc:caveman' none)"

echo "Model picks (setup.sh --dry-run)"
mkdir -p "$T/home/.config/ai-coding-setup"
dry() { HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" XDG_DATA_HOME="$T/home/.local/share" bash setup.sh "$@" 2>&1 | nocolor; }
picks() { dry --dry-run --yes "$@" | grep -o 'Models: .*' | head -1; }
check "REQ-01 8 GB NVIDIA + 31 GB RAM: Strata Qwen4 Compact + Qwen3.5 9B on the GPU" "Models: qwen4-35b-a3b-compact qwen3.5-9b-q4" "$(picks --simulate 31,8,600)"
check "REQ-01 the 9B runs fully on the GPU" "qwen3.5-9b-q4 llama.cpp GPU" "$(dry --dry-run --simulate 31,8,600 | grep -oE 'qwen3.5-9b-q4 +llama.cpp +GPU' | tr -s ' ')"
out=$(dry --dry-run --simulate 16,0,200)
check "REQ-02 no GPU, 16 GB: CPU rows only" "Models: qwen3.5-9b-cpu granite-4.0-h-tiny|0" \
  "$(grep -o 'Models: .*' <<<"$out")|$(grep -cE '^ +[0-9]+\) .* (GPU|GPU\+RAM) ' <<<"$out")"
out=$(dry --dry-run --simulate 4,0,50)
check "REQ-03 4 GB: the two smallest, with a warning" "Models: qwen3.5-2b qwen3.5-0.8b|1" "$(grep -o 'Models: .*' <<<"$out")|$(grep -c 'agent work is limited' <<<"$out")"
out=$(dry --yes --simulate 2,0,10); code=$?
check "REQ-04 nothing fits: smallest row shown, setup stops" "1|qwen3.5-0.8b does not fit|1" \
  "$code|$(grep -oE 'qwen3.5-0.8b +does not fit' <<<"$out" | tr -s ' ')|$(grep -c 'No model fits' <<<"$out")"
check "REQ-05 --model a,b keeps both" "Models: qwen3.5-9b-q4 granite-4.0-h-tiny" "$(picks --simulate 31,8,600 --model qwen3.5-9b-q4,granite-4.0-h-tiny)"
out=$(dry --dry-run --model nope --simulate 31,8,600); code=$?
check "REQ-05 unknown id: exit 2 with the valid ids" "2|1|1" "$code|$(grep -c 'Unknown model id: nope' <<<"$out")|$(grep -cx '  qwen3.5-0.8b' <<<"$out")"
out=$(dry --dry-run --simulate 31,8,20)
check "REQ-08 low disk: shown as disk, skipped" "1|Models: qwen3-coder-30b-iq3 qwen3.5-9b-q4" \
  "$(grep -cE 'qwen4-35b-a3b-compact .*disk \(needs 37.5 GB' <<<"$out")|$(grep -o 'Models: .*' <<<"$out")"
out=$(dry --dry-run --simulate 32,8,600 --mode cpu)
check "REQ-09 --mode cpu on a GPU machine: CPU rows only" "Models: qwen3-coder-30b-cpu granite-4.0-h-tiny|0" \
  "$(grep -o 'Models: .*' <<<"$out")|$(grep -cE '^ +[0-9]+\) .* (GPU|GPU\+RAM) ' <<<"$out")"
dry --dry-run --mode gpux >/dev/null; check "REQ-09 bad --mode: exit 2" "2" "$?"
pair=$(picks --simulate 30,8,15)
check "recommended pair is two different models" "Models: qwen3.5-9b-q4 qwen3.5-9b-iq3" "$pair"
check "24 GB GPU + 16 GB RAM: gpu-band model, not the hybrid 30B" "qwen3.8-27b-q4" "$(picks --simulate 16,24,600 | cut -d' ' -f2)"
check "8 GB GPU + 16 GB RAM: hybrid 30B IQ3" "qwen3-coder-30b-iq3" "$(picks --simulate 16,8,600 | cut -d' ' -f2)"
check "12 GB GPU + 16 GB RAM: gpu-band Qwen3.5 9B Q6" "qwen3.5-9b-q6" "$(picks --simulate 16,12,600 | cut -d' ' -f2)"
printf 'LAST_MODELS=%q\n' "qwen3.5-2b qwen3.5-0.8b" >"$T/home/.config/ai-coding-setup/choices.conf"
check "models from the last run are the defaults" "Models: qwen3.5-2b qwen3.5-0.8b" "$(picks --simulate 31,8,600)"
printf 'LAST_MODELS=%q\n' "qwen3.5-9b-q4 qwen3.5-2b" >"$T/home/.config/ai-coding-setup/choices.conf"
check "--mode cpu keeps only the last models listed for cpu" "Models: qwen3.5-2b" "$(picks --simulate 31,8,600 --mode cpu)"
printf 'LAST_MODELS=%q\n' "qwen3.5-9b-q4" >"$T/home/.config/ai-coding-setup/choices.conf"
check "a model from the last run needs no free disk" "Models: qwen3.5-9b-q4" "$(picks --simulate 31,8,2)"
rm "$T/home/.config/ai-coding-setup/choices.conf"

echo "Strata fallback (setup.sh, REQ-06)"
cut_out setup.sh '^row\(\) ' '^}$' >"$T/c.sh"
printf '#!/bin/sh\ncase "$*" in *--plan*) echo "Strata: this card is too small for $5"; exit 1 ;; esac\n' >"$T/strata-no"
printf '#!/bin/sh\nexit 0\n' >"$T/strata-yes"; chmod +x "$T/strata-no" "$T/strata-yes"
c_sh() {  # c_sh STRATA picks... -> picks after the fallback, then what was printed
  bash -c "set -euo pipefail; $(sed -n '/^fge()/p; /^fcalc()/p' setup.sh)
    info(){ echo \"\$*\"; }; ok(){ echo \"ok \$*\"; }; warn(){ echo \"warn \$*\"; }
    ROWS=(); while IFS= read -r l; do ROWS+=(\"\$l\"); done < <(tail -n +2 models.tsv)
    VRAM_GB=8; RAM_GB=31; DISK_GB=600; GPU_KIND=nvidia; HW_MODE=''; STRATA='$1'; shift; PICKS=(\"\$@\")
    . '$T/c.sh'; strata_fallback >'$T/c.out'; echo \${REFUSED:-} >'$T/c.ref'; echo \"\${PICKS[*]}\"" _ "$@"
}
check "REQ-06 Strata refuses: next fitting strong row (llama.cpp Qwen4 IQ3_XXS)" "qwen4-35b-a3b-iq3 qwen3.5-9b-q4" "$(c_sh "$T/strata-no" qwen4-35b-a3b-compact qwen3.5-9b-q4)"
check "REQ-06 Strata's reason is printed" "1" "$(grep -c 'too small for compact' "$T/c.out")"
check "REQ-06 the refused id is recorded (never the default model)" "qwen4-35b-a3b-compact" "$(cat "$T/c.ref")"
check "Strata accepts: picks unchanged" "qwen4-35b-a3b-compact qwen3.5-9b-q4" "$(c_sh "$T/strata-yes" qwen4-35b-a3b-compact qwen3.5-9b-q4)"
check "Strata missing: not run, same notice as setup.ps1, next strong row" "qwen4-35b-a3b-iq3 qwen3.5-9b-q4|1|0" \
  "$(c_sh false qwen4-35b-a3b-compact qwen3.5-9b-q4)|$(grep -c 'Strata is missing: qwen4-35b-a3b-compact cannot run\.' "$T/c.out")|$(grep -c 'refuses' "$T/c.out")"
printf '#!/bin/sh\necho "  [!] $GPU_ARCH. It may not start on this card."\n' >"$T/strata-warn"; chmod +x "$T/strata-warn"
check "Strata has no engine for the card (a warning, exit 0): next strong row" "qwen4-35b-a3b-iq3|qwen4-35b-a3b-iq3" \
  "$(GPU_ARCH='gfx1010: no engine build for it (RDNA 2, 3 and 4 cards only)' c_sh "$T/strata-warn" qwen4-35b-a3b-compact)|$(GPU_ARCH='sm_52: no engine build for a card older than Pascal' c_sh "$T/strata-warn" qwen4-35b-a3b-compact)"
check "Strata warnings that do not rule the card out: pick unchanged" "qwen4-35b-a3b-compact|qwen4-35b-a3b-compact" \
  "$(GPU_ARCH='Compact: may run slower' c_sh "$T/strata-warn" qwen4-35b-a3b-compact)|$(GPU_ARCH='this AMD card: no engine build for it' c_sh "$T/strata-warn" qwen4-35b-a3b-compact)"
check "REQ-06 a refused replacement candidate is recorded too (never the default model)" "qwen4-35b-a3b-iq3|qwen4-35b-a3b-balanced qwen4-35b-a3b-compact" \
  "$(c_sh "$T/strata-no" qwen4-35b-a3b-balanced)|$(cat "$T/c.ref")"
cut_out setup.sh '^STRONG=""' '>"\$CHOICES"$' >"$T/dl.sh"
mkdir -p "$T/dl"; printf '#!/bin/sh\nexit 1\n' >"$T/strata-fail"; printf '#!/bin/sh\nexit 0\n' >"$T/dl/llama"
printf '#!/bin/sh\necho "$*" >>"%s/dl/launches"\n' "$T" >"$T/strata-log"; printf '#!/bin/sh\ncase "$*" in *--stop*) exit 1 ;; esac\n' >"$T/strata-stopfail"
chmod +x "$T/strata-fail" "$T/dl/llama" "$T/strata-log" "$T/strata-stopfail"
dl_sh() {  # dl_sh STRATA picks... -> what the download loop prints; it reads and writes $T/dl/choices.conf like a real run
  bash -c "set -euo pipefail; step(){ :; }; info(){ :; }; ok(){ echo \"ok \$*\"; }; warn(){ echo \"warn \$*\"; }; die(){ echo die; exit 1; }
    $(sed -n '/^fge()/p; /^fcalc()/p' setup.sh)
    ROWS=(); while IFS= read -r l; do ROWS+=(\"\$l\"); done < <(tail -n +2 models.tsv); . '$T/c.sh'
    LAST_MODELS=''; LAST_PENDING=''; REFUSED=\"\${REFUSED-}\"; MODEL_OVERRIDE=\"\${MODEL_OVERRIDE-}\"; DISK_GB=600; [ -f '$T/dl/choices.conf' ] && . '$T/dl/choices.conf'
    KEEP=\"\${KEEP-\$LAST_MODELS \$LAST_PENDING}\"
    STRATA='$1'; LC_DIR='$T/dl'; CHOICES='$T/dl/choices.conf'; STYLE=caveman; WORKFLOW=bmad; FAILED=''; shift; PICKS=(\"\$@\"); . '$T/dl.sh'; echo \"default \$STRONG\"" _ "$@"
}
choices() { grep -E '^LAST_(MODELS|PENDING)=' "$T/dl/choices.conf" | tr '\n' '|' | sed 's/|$//'; }
out=$(dl_sh "$T/strata-fail" qwen4-35b-a3b-compact qwen3.5-9b-q4)
check "F2 a failed Strata pre-launch is saved as pending, not as downloaded" "1|ok qwen3.5-9b-q4 ready|LAST_MODELS=qwen3.5-9b-q4|LAST_PENDING=qwen4-35b-a3b-compact" \
  "$(grep -c 'Strata could not start qwen4-35b-a3b-compact' <<<"$out")|$(grep '^ok' <<<"$out")|$(choices)"
cp "$T/dl/choices.conf" "$T/home/.config/ai-coding-setup/choices.conf"; out=$(dry --dry-run --yes --simulate 31,8,600); rm "$T/home/.config/ai-coding-setup/choices.conf"
dl_sh "$T/strata-log" qwen3.5-9b-q4 qwen4-35b-a3b-compact >/dev/null
check "F2 the next run without --model still picks it (still to download), launches it, then saves it" \
  "Models: qwen3.5-9b-q4 qwen4-35b-a3b-compact|1|0|1|LAST_MODELS=qwen3.5-9b-q4\\ qwen4-35b-a3b-compact|LAST_PENDING=''" \
  "$(grep -o 'Models: .*' <<<"$out")|$(grep -c 'still to download: qwen4-35b-a3b-compact' <<<"$out")|$(grep -c 'nothing new to download' <<<"$out")|$(grep -c '^launch --family qwen4-35b-a3b --model compact ' "$T/dl/launches")|$(choices)"
rm "$T/dl/choices.conf"; out=$(dl_sh "$T/strata-stopfail" qwen4-35b-a3b-compact)
check "F2 a failing 'launch --stop' alone is not a failed pre-launch: the id is saved" "0|LAST_MODELS=qwen4-35b-a3b-compact|LAST_PENDING=''" "$(grep -c '^warn' <<<"$out")|$(choices)"
pend() { printf 'LAST_MODELS=%q\nLAST_PENDING=%q\n' qwen3.5-9b-q4 "$1" >"$T/dl/choices.conf"; }
P=qwen4-35b-a3b-compact
pend "$P gone-model"; out=$(dl_sh "$T/strata-yes" qwen3.5-9b-q4)
check "a pending model left out of the picks (or gone from the catalog) is no longer pending nor the default" "default qwen3.5-9b-q4|LAST_MODELS=qwen3.5-9b-q4|LAST_PENDING=''" "$(grep '^default' <<<"$out")|$(choices)"
pend "$P"; KEEP=qwen3.5-9b-q4 dl_sh "$T/strata-yes" qwen3.5-9b-q4 >/dev/null
check "a pending model hidden by --mode stays pending" "LAST_MODELS=qwen3.5-9b-q4|LAST_PENDING=$P" "$(choices)"
pend "$P"; out=$(MODEL_OVERRIDE=qwen3.5-9b-q4 REFUSED=$P dl_sh "$T/strata-yes" qwen3.5-9b-q4)
check "a pending model Strata refused is no longer pending nor the default" "default qwen3.5-9b-q4|LAST_MODELS=qwen3.5-9b-q4|LAST_PENDING=''" "$(grep '^default' <<<"$out")|$(choices)"
pend "$P"; out=$(MODEL_OVERRIDE=qwen3.5-2b dl_sh "$T/strata-yes" qwen3.5-2b)
check "--model does not drop a pending model, but an installed one is the default" "default qwen3.5-9b-q4|LAST_MODELS=qwen3.5-9b-q4\\ qwen3.5-2b|LAST_PENDING=$P" "$(grep '^default' <<<"$out")|$(choices)"
pend "$P"; dl_sh "$T/strata-fail" qwen3.5-9b-q4 "$P" >/dev/null
check "a pending model whose launch fails again stays pending" "LAST_MODELS=qwen3.5-9b-q4|LAST_PENDING=$P" "$(choices)"

echo "llama.cpp install (setup.sh, stubbed download)"
cut_out setup.sh '^LLAMA_SERVER="\$LC_DIR/llama-server"' '^fi$' >"$T/lc.sh"
mkdir -p "$T/lcsrc/llama-b1-bin-ubuntu-x64"; printf '#!/bin/sh\n' >"$T/lcsrc/llama-b1-bin-ubuntu-x64/llama-server"; chmod +x "$T/lcsrc/llama-b1-bin-ubuntu-x64/llama-server"
tar czf "$T/lc.tgz" -C "$T/lcsrc" llama-b1-bin-ubuntu-x64
lc_sh() {  # lc_sh GPU_KIND [fail] -> each curl call is logged to lc.log
  bash -c "set -euo pipefail; info(){ :; }; die(){ echo die; exit 1; }; gh_assets(){ echo https://x/llama-b1-bin-ubuntu-x64.tar.gz; }
    curl(){ echo curl >>'$T/lc.log'; [ -z '${2:-}' ] && cat '$T/lc.tgz'; }
    GPU_KIND=$1; ARCH=x64; LC_DIR='$T/lc'; . '$T/lc.sh'" 2>/dev/null
}
lc_sh cpu; lc_sh cpu
check "llama.cpp: installed once, the marker names the build" "1|ubuntu-x64|yes" \
  "$(wc -l <"$T/lc.log")|$(cat "$T/lc/variant.txt")|$([ -f "$T/lc/llama-server" ] && echo yes)"
touch "$T/lc/old"; : >"$T/lc.log"; lc_sh amd
check "llama.cpp: another GPU kind installs again into a clean folder" "1|ubuntu-vulkan-x64|no" \
  "$(wc -l <"$T/lc.log")|$(cat "$T/lc/variant.txt")|$([ -e "$T/lc/old" ] && echo yes || echo no)"
out=$(lc_sh cpu fail)
check "llama.cpp: a failed download keeps the old build, the next run retries" "die|ubuntu-vulkan-x64|yes|ubuntu-x64" \
  "$out|$(cat "$T/lc/variant.txt")|$([ -f "$T/lc/llama-server" ] && echo yes)|$(lc_sh cpu; cat "$T/lc/variant.txt")"
rm "$T/lc/llama-server"; : >"$T/lc.log"; lc_sh cpu
check "llama.cpp: a missing llama-server is installed again" "1|yes" "$(wc -l <"$T/lc.log")|$([ -f "$T/lc/llama-server" ] && echo yes)"

echo "Real OpenCode lookup, PATH lines, Strata pin (setup.sh)"
mkdir -p "$T/f1/bin" "$T/f1/real"; ln -s "$T/f1" "$T/f1link"
printf '#!/bin/sh\n' >"$T/f1/bin/opencode"; cp "$T/f1/bin/opencode" "$T/f1/real/opencode"; chmod +x "$T/f1/bin/opencode" "$T/f1/real/opencode"
check "F1 the wrapper is never the real OpenCode (PATH entry with a trailing slash, wrapper path through a symlink)" "$T/f1/real/opencode" \
  "$(PATH="$T/f1/bin/:$T/f1/real:$PATH" bash -c "$(sed -n '/^oc_real()/p' setup.sh); DATA_DIR='$T/f1/none'; BIN_DIR='$T/f1link/bin'; WRAP_MARK='# ai-coding-setup wrapper'; oc_real")"
rm "$T/f1/bin/opencode"; ln -s "$T/f1/real/opencode" "$T/f1/bin/opencode"
check "F1 opencode in ~/.local/bin is a link to a real one elsewhere on PATH: that real one is used" "$T/f1/real/opencode" \
  "$(PATH="$T/f1/bin:$T/f1/real:$PATH" bash -c "$(sed -n '/^oc_real()/p' setup.sh); DATA_DIR='$T/f1/none'; BIN_DIR='$T/f1/bin'; WRAP_MARK='# ai-coding-setup wrapper'; oc_real")"
rm "$T/f1/bin/opencode"; printf '#!/bin/sh\n# ai-coding-setup wrapper\n' >"$T/f1/bin/opencode"; chmod +x "$T/f1/bin/opencode"; mkdir -p "$T/f1/other"; ln -s "$T/f1/bin/opencode" "$T/f1/other/opencode"
check "F1 a link to the wrapper from another PATH folder (ahead of the real one) is never the real OpenCode" "$T/f1/real/opencode" \
  "$(PATH="$T/f1/other:$T/f1/bin:$T/f1/real:$PATH" bash -c "$(sed -n '/^oc_real()/p' setup.sh); DATA_DIR='$T/f1/none'; BIN_DIR='$T/f1/bin'; WRAP_MARK='# ai-coding-setup wrapper'; oc_real")"
cut_out setup.sh '^for rc in ' '^done$' >"$T/rc.sh"
mkdir -p "$T/rc/dots"; ln -s "$T/rc/dots/bashrc" "$T/rc/.bashrc"
printf 'alias a=b\nexport PATH="$HOME/.local/bin:$PATH"  # ai-coding-setup PATH\nexport NVM_DIR=x\nPATH="$NVM_DIR/bin:$PATH"' >"$T/rc/dots/bashrc"
HOME="$T/rc" bash "$T/rc.sh"; HOME="$T/rc" bash "$T/rc.sh"
check "F6 our PATH line moves after later PATH lines, once, the symlinked rc stays a link, no .zshrc made" \
  "export PATH=\"\$HOME/.local/bin:\$PATH\"  # ai-coding-setup PATH|1|4|link|no" \
  "$(grep PATH "$T/rc/.bashrc" | tail -1)|$(grep -c 'ai-coding-setup PATH' "$T/rc/.bashrc")|$(wc -l <"$T/rc/.bashrc")|$([ -L "$T/rc/.bashrc" ] && echo link)|$([ -e "$T/rc/.zshrc" ] && echo yes || echo no)"
ino=$(stat -c %i "$T/rc/dots/bashrc"); HOME="$T/rc" bash "$T/rc.sh"
check "F6 an rc that already ends with our line is not rewritten (same inode)" "$ino" "$(stat -c %i "$T/rc/dots/bashrc")"
check "F10 Strata's installer and its download feed come from the pinned tag v0.2.36, never latest" "v0.2.36|v0.2.36|1|1|0|1|1" \
  "$(sed -n 's/^STRATA_REF="\([^"]*\)".*/\1/p' setup.sh)|$(sed -n "s/^\$StrataRef *= '\([^']*\)'.*/\1/p" setup.ps1)|$(grep -cF 'Strata/releases/download/$STRATA_REF/install.sh' setup.sh)|$(grep -cF '"irm $env:STRATA_FEED/install.ps1 | iex") | Out-Null; Remove-Item Env:STRATA_FEED' setup.ps1)|$(cat setup.sh setup.ps1 | grep -c 'Strata/releases/latest')|$(grep -cF 'STRATA_FEED="https://github.com/Niko1221/Strata/releases/download/$STRATA_REF" sh' setup.sh)|$(grep -cF '$env:STRATA_FEED = "https://github.com/Niko1221/Strata/releases/download/$StrataRef"' setup.ps1)"

echo "opencode wrapper (REQ-07 and the auto-stop)"
cut_out setup.sh '^WRAP_NOTICE=""' '^fi$' >"$T/w.sh"
w_sh() {  # writes $W_BIN/opencode the way setup.sh does; prints info lines and the notice, if any
  bash -c "set -euo pipefail; ok(){ :; }; warn(){ :; }; info(){ echo \"info \$*\"; }; BIN_DIR=\$W_BIN; OC_WRAPPER=\$W_BIN/opencode; WRAP_MARK='# ai-coding-setup wrapper'
    SRC_DIR=.; OC_REAL=\$W_REAL; LS_CONFIG=\$W_CFG; SWAP_URL=x; . '$T/w.sh'; echo \"\$WRAP_NOTICE\""
}
export W_BIN="$T/bin" W_REAL="$T/real-opencode" W_CFG="$T/swap.yaml"
mkdir -p "$T/bin"; printf '#!/bin/sh\necho mine\n' >"$T/bin/opencode"; cp "$T/bin/opencode" "$T/own"
notice=$(w_sh)
check "REQ-07 own opencode is not overwritten, a notice says how to enable the wrapper" "same|1" \
  "$(cmp -s "$T/own" "$T/bin/opencode" && echo same)|$(grep -c 'move it away and rerun' <<<"$notice")"
rm "$T/bin/opencode"; ln -s "$T/own" "$T/bin/opencode"; notice=$(w_sh)
check "F3 a symlink elsewhere is kept, with the notice" "link|1" "$([ -L "$T/bin/opencode" ] && echo link)|$(grep -c 'move it away and rerun' <<<"$notice")"
NM="$T/nm/node_modules/@opencode/cli/bin"; mkdir -p "$NM"; printf '#!/bin/sh\necho npm\n' >"$NM/opencode"; cp "$NM/opencode" "$T/npm.orig"
rm "$T/bin/opencode"; ln -s "$NM/opencode" "$T/bin/opencode"; out=$(w_sh)
check "F3 an old npm link is replaced by the wrapper (info line), the npm file is untouched" "file|1|1|same" \
  "$([ -f "$T/bin/opencode" ] && [ ! -L "$T/bin/opencode" ] && echo file)|$(grep -c '^# ai-coding-setup wrapper$' "$T/bin/opencode")|$(grep -c '^info Replacing the npm link' <<<"$out")|$(cmp -s "$T/npm.orig" "$NM/opencode" && echo same)"
cp "$T/bin/opencode" "$T/wrapcopy"; rm "$T/bin/opencode"; ln -s "$T/wrapcopy" "$T/bin/opencode"; w_sh >/dev/null
check "F3 a symlink to a marked wrapper stays a link, the write goes through it" "link|0" "$([ -L "$T/bin/opencode" ] && echo link)|$(grep -c '@[A-Z_]*@' "$T/wrapcopy")"
rm "$T/bin/opencode"; w_sh >/dev/null; w_sh >/dev/null
check "wrapper written with marker and paths, a rerun rewrites it" "1|0|$T/real-opencode" \
  "$(grep -c '^# ai-coding-setup wrapper$' "$T/bin/opencode")|$(grep -c '@[A-Z_]*@' "$T/bin/opencode")|$(grep -o "^'[^']*'" "$T/bin/opencode" | tr -d "'")"
# Fakes for everything the wrapper calls except flock: it must start llama-swap, run OpenCode, then unload and stop.
# The fake llama-swap answers /health until 0.3 s after pkill.
mkdir -p "$T/fake"; L="$T/calls"
printf '#!/bin/sh\ncase "$*" in *health*) [ -e "%s/started" ] ;; *unload*) echo unload >>"%s" ;; esac\n' "$T" "$L" >"$T/fake/curl"
printf '#!/bin/sh\necho "start $1 $2 $3 $4 $5" >>"%s"; touch "%s/started"\n' "$L" "$T" >"$T/fake/setsid"
printf '#!/bin/sh\necho "pkill $*" >>"%s"; (sleep 0.3; rm -f "%s/started") >/dev/null 2>&1 9>&- &\n' "$L" "$T" >"$T/fake/pkill"
printf '#!/bin/sh\necho "opencode $*" >>"%s"\n' "$L" >"$T/real-opencode"
chmod +x "$T/fake/"* "$T/real-opencode"
PATH="$T/fake:$PATH" XDG_STATE_HOME="$T/state" sh "$T/bin/opencode" run hi
check "F5 the last session returns only once llama-swap no longer answers" "gone" "$([ -e "$T/started" ] && echo running || echo gone)"
check "wrapper: starts llama-swap on 8090, runs OpenCode, then unloads and stops llama-swap" \
  "start $T/bin/llama-swap -config $T/swap.yaml -listen 127.0.0.1:8090;opencode run hi;unload;pkill -x llama-swap;" "$(tr '\n' ';' <"$L")"
rm -f "$L"; touch "$T/started"; flock -s "$T/state/llama-swap/sessions.lock" sleep 3 & sleep 0.2
PATH="$T/fake:$PATH" XDG_STATE_HOME="$T/state" sh "$T/bin/opencode" second
check "wrapper: another session open, nothing is stopped" "opencode second;" "$(tr '\n' ';' <"$L")"
wait
# Two sessions opened together while llama-swap takes 0.5 s to answer /health.
rm -f "$L" "$T/started"; cp "$T/fake/setsid" "$T/setsid.orig"
printf '#!/bin/sh\necho start >>"%s"; sleep 0.5; touch "%s/started"\n' "$L" "$T" >"$T/fake/setsid"
for i in 1 2; do PATH="$T/fake:$PATH" XDG_STATE_HOME="$T/state" sh "$T/bin/opencode" "$i" & done; wait
check "wrapper: two sessions opened together start llama-swap once" "1|2" "$(grep -c '^start' "$L")|$(grep -c '^opencode' "$L")"
mv "$T/setsid.orig" "$T/fake/setsid"
D="$T/it's & co"; mkdir -p "$D/bin"; cp "$T/real-opencode" "$D/opencode"
W_BIN="$D/bin" W_REAL="$D/opencode" W_CFG="$D/swap.yaml" w_sh >/dev/null
rm -f "$L" "$T/started"; PATH="$T/fake:$PATH" XDG_STATE_HOME="$T/state" sh "$D/bin/opencode" run hi
check "F4 paths with ' and & reach llama-swap and OpenCode exactly" \
  "start $D/bin/llama-swap -config $D/swap.yaml -listen 127.0.0.1:8090;opencode run hi;unload;pkill -x llama-swap;" "$(tr '\n' ';' <"$L")"

if [ "$HAVE_PWSH" -eq 1 ]; then
  echo "Questions and style removal (setup.ps1)"
  cut_out setup.ps1 '^if \(-not \$Style\)' 'GSD runs parallel subagents' >"$T/q.ps1"
  cut_out setup.ps1 '^\$styleState = ' '^Write-Utf8NoBom \$styleState' >"$T/r.ps1"
  cat >"$T/t.ps1" <<'PS'
param($T)
function Info($t) {} function Warn($t) {} function Die($t) { throw $t } function Ask($q, $d) { $d } function Have($c) { $true }
function Write-Utf8NoBom($p, $t) { [IO.File]::WriteAllText($p, $t) }
# Run prints how many env vars point at the empty dir (17 agent homes) and the OpenCode dir the uninstaller gets.
function Run($Exe, $Arguments, [switch]$Quiet) { $script:calls += "$Exe $($Arguments -join ' ') $(@(Get-ChildItem Env: | Where-Object { $_.Value -eq (Join-Path $T 'no-claude') }).Count) $env:OPENCODE_CONFIG_DIR"; 0 }
function Invoke-MergeConfig($v) { $script:calls += "merge $($v.MODE) $($v.REMOVE) $($v.PLUGIN)"; 0 }
$Weak = $false
$Style = ''; $Workflow = ''; $last = [pscustomobject]@{ style = ''; workflow = '' }; . "$T/q.ps1"; "1 $Style $Workflow $($InitCmds -join ' ')"
$Style = ''; $Workflow = ''; $last = [pscustomobject]@{ style = 'both'; workflow = 'gsd' }; . "$T/q.ps1"; "2 $Style $Workflow"
$Style = 'PONYTAIL'; $Workflow = 'GSD'; . "$T/q.ps1"; "3 $Style $Workflow"
try { $Style = 'bad'; . "$T/q.ps1"; '4 no-stop' } catch { '4 stopped' }
$DataDir = $T; $OcConfig = "$T/oc/opencode.json"; $CavemanRef = 'v'; $Style = 'ponytail'; $script:calls = @(); $home0 = $env:HOME; $env:CODEX_HOME = "/real"; Remove-Item Env:OPENCODE_CONFIG_DIR, Env:XDG_CONFIG_HOME -ErrorAction SilentlyContinue
Set-Content "$T/style.txt" 'claude:caveman oc:caveman claude:ponytail oc:ponytail'
. "$T/r.ps1"; "5 $($script:calls -join ';') | $(Get-Content "$T/style.txt" -Raw)"; "7 $($env:HOME -eq $home0) $env:CODEX_HOME $($null -eq $env:OPENCODE_CONFIG_DIR)"
$Style = ''; $Workflow = ''; $last = [pscustomobject]@{ style = ''; workflow = 'both' }; . "$T/q.ps1"; "6 $Workflow $($InitCmds -join ' ')"
$Style = 'none'; $env:OPENCODE_CONFIG_DIR = "$T/mine"; $script:calls = @(); Set-Content "$T/style.txt" 'oc:caveman'; . "$T/r.ps1"; "8 $($script:calls -join ';') | $env:OPENCODE_CONFIG_DIR"
Remove-Item Env:OPENCODE_CONFIG_DIR; $env:XDG_CONFIG_HOME = "$T/xdg"; $script:calls = @(); Set-Content "$T/style.txt" 'oc:caveman'; . "$T/r.ps1"; "9 $($script:calls -join ';') | $env:XDG_CONFIG_HOME"
PS
  out=$(pwsh -NoProfile -File "$T/t.ps1" "$T")
  check "PS1 defaults" "1 caveman bmad bmad-init" "$(sed -n 1p <<<"$out")"
  check "PS1 last picks are the defaults" "2 both gsd" "$(sed -n 2p <<<"$out")"
  check "PS1 flags are lowercased" "3 ponytail gsd" "$(sed -n 3p <<<"$out")"
  check "PS1 bad -Style stops" "4 stopped" "$(sed -n 4p <<<"$out")"
  check "PS1 both from last run makes both helpers" "6 both bmad-init gsd-init" "$(grep "^6 " <<<"$out")"
  check "PS1 F8 switch to ponytail: caveman uninstall sees empty agent homes and only our OpenCode dir" \
    "5 npx.cmd -y github:JuliusBrussee/caveman#v -- --uninstall --non-interactive 17 $T/oc | oc:ponytail" "$(sed -n 5p <<<"$out")"
  check "PS1 F8 the uninstall looks where caveman installed itself: OPENCODE_CONFIG_DIR, else XDG_CONFIG_HOME (both restored)" \
    "8 npx.cmd -y github:JuliusBrussee/caveman#v -- --uninstall --non-interactive 17 $T/mine | $T/mine|9 npx.cmd -y github:JuliusBrussee/caveman#v -- --uninstall --non-interactive 17 $T/xdg/opencode | $T/xdg" \
    "$(grep '^8 ' <<<"$out")|$(grep '^9 ' <<<"$out")"
  check "PS1 F8 the environment is restored after the uninstall" "7 True /real True" "$(grep '^7 ' <<<"$out")"
  check "PS1 F1 the wrapper is never the real OpenCode (trailing separators on PATH and BinDir)" "$T/f1/real/opencode" \
    "$(pwsh -NoProfile -Command "\$env:PATH = '$T/f1/bin/:$T/f1/real'; \$BinDir = '$T/f1/bin/'; $(sed -n '/^function Get-OcReal/p' setup.ps1); Get-OcReal")"

  # The default model, download loop and saved choices, with a Strata that launches (0) or not (1).
  cut_out setup.ps1 "^if \(-not .Picks.Count\) \{ Die 'No model left" '^Write-Utf8NoBom .choicesFile' >"$T/dl.ps1"
  cat >"$T/dlt.ps1" <<'PS'
param($T, $Code, $Pending, $Keep, $Pick, $Ref, $Model)
function Step {} function Info {} function Ok {} function Warn {} function Die($m) { throw $m }
function Run($f, $a, [switch]$Quiet) { if ($f -eq 'strata') { [int]$Code } else { 0 } }
function Write-Utf8NoBom($p, $s) { $j = $s | ConvertFrom-Json; "$Strong|$($j.models)|$($j.pending)" }
$Rows = Import-Csv ./models.tsv -Delimiter "`t"; function Find-Row($id) { $Rows | Where-Object { $_.id -eq $id } | Select-Object -First 1 }
$lastIds = @('qwen3.5-9b-q4'); $lastPending = @($Pending -split ' '); $keep = @($Keep -split ' '); $Picks = @($Pick -split ' ')
$Refused = @($Ref | Where-Object { $_ }); $failed = @(); $Strata = 'strata'; $LcDir = $T; $DiskGB = 600; $Style = ''; $Workflow = ''; $choicesFile = ''
. "$T/dl.ps1"
PS
  F=qwen3.5-9b-q4; dl_ps() { pwsh -NoProfile -File "$T/dlt.ps1" "$T" "$@"; }
  check "PS1 a pending model left out of the picks (or gone from the catalog) is no longer pending nor the default" "$F|$F|" "$(dl_ps 0 "$P gone-model" "$F $P" "$F")"
  check "PS1 a pending model hidden by -Mode stays pending" "$F|$F|$P" "$(dl_ps 0 "$P" "$F" "$F")"
  check "PS1 a pending model Strata refused is no longer pending nor the default" "$F|$F|" "$(dl_ps 0 "$P" "$F $P" "$F" "$P" "$F")"
  check "PS1 -Model does not drop a pending model, but an installed one is the default" "$F|$F qwen3.5-2b|$P" "$(dl_ps 0 "$P" "$F $P" qwen3.5-2b "" qwen3.5-2b)"
  check "PS1 a pending model whose launch fails again stays pending" "$P|$F|$P" "$(dl_ps 1 "$P" "$F $P" "$F $P")"
  check "PS1 a pending model that launches is saved as downloaded" "$P|$F $P|" "$(dl_ps 0 "$P" "$F $P" "$F $P")"

  sed -n '/^function Test-Strata/,/^}/p' setup.ps1 >"$T/ts.ps1"
  check "PS1 Strata has no engine for the card (a warning, exit 0): refused; other warnings: not" "False True" "$(for g in 'gfx1010: no engine build for it' 'Compact: may run slower'; do
    GPU_ARCH=$g pwsh -NoProfile -Command "function Warn {} function Info {} . '$T/ts.ps1'; \$Strata = '$T/strata-warn'; Test-Strata ([pscustomobject]@{ id = 'x'; hf = 'a:b' })"; done | tr '\n' ' ' | sed 's/ $//')"
  mkdir -p "$T/p/none" "$T/p/npm" "$T/p/bin"; touch "$T/p/npm/opencode.ps1" "$T/p/bin/opencode.cmd"
  check "PS1 the first folder with an opencode command on PATH" "$T/p/npm|$T/p/bin|" "$(pwsh -NoProfile -Command "$(sed -n '/^function Get-OcDir/p' setup.ps1)
    \"\$(Get-OcDir '$T/p/none;;$T/p/gone;$T/p/npm;$T/p/bin')|\$(Get-OcDir '$T/p/none;$T/p/bin;$T/p/npm')|\$(Get-OcDir '$T/p/none')\"")"
  sed -n '/^function Resolve-Strata/,/^}/p' setup.ps1 >"$T/rs.ps1"
  cat >"$T/rst.ps1" <<'PS'
param($T)
function Test-Strata($r) { $false } function Test-ModeOk($m) { $true } function Get-Fit($r) { 'ok' } function Ok {}
$Rows = Import-Csv ./models.tsv -Delimiter "`t"; function Find-Row($id) { $Rows | Where-Object { $_.id -eq $id } | Select-Object -First 1 }
. "$T/rs.ps1"; $Refused = @(); $p = Resolve-Strata @('qwen4-35b-a3b-balanced')
"$p|$Refused"
PS
  check "PS1 a refused replacement candidate is recorded too (never the default model)" \
    "qwen4-35b-a3b-iq3|qwen4-35b-a3b-balanced qwen4-35b-a3b-compact" "$(pwsh -NoProfile -File "$T/rst.ps1" "$T")"

  echo "Windows wrapper gate (opencode-wrapper.ps1, F5)"
  # Another wrapper holds the gate for 2 s (in its unload and stop): this one must not probe /health before it is released.
  sed "s|@OPENCODE@|/bin/true|; s|@LLAMA_SWAP@|x|; s|@CONFIG@|x|" opencode-wrapper.ps1 >"$T/wrap.ps1"
  cat >"$T/gate.ps1" <<'PS'
param($T)
function Invoke-WebRequest { "probe $([DateTime]::UtcNow.Ticks)" | Add-Content "$T/gate.log"; throw 'down' }
function Start-Process {} function Get-CimInstance { @() } function Stop-Process {} function Wait-Process {} function Start-Sleep {}
. "$T/wrap.ps1"
PS
  pwsh -NoProfile -Command "\$m = New-Object Threading.Mutex(\$false, 'ai-coding-setup-llama-swap'); [void]\$m.WaitOne(); New-Item '$T/held' | Out-Null
    [Threading.Thread]::Sleep(2000); \"released \$([DateTime]::UtcNow.Ticks)\" | Add-Content '$T/gate.log'; \$m.ReleaseMutex()" &
  for _ in $(seq 100); do [ -e "$T/held" ] && break; sleep 0.1; done
  pwsh -NoProfile -File "$T/gate.ps1" "$T"; wait
  check "PS1 F5 a new session waits for the gate before it checks /health" "after" \
    "$(awk '$1 == "released" {r = $2} $1 == "probe" && !p {p = $2} END {print (r && p > r) ? "after" : "before"}' "$T/gate.log")"

  echo "Model picks (setup.ps1 -DryRun, Windows env faked)"
  mkdir -p "$T/win"
  dry_ps() { OS=Windows_NT LOCALAPPDATA="$T/win" USERPROFILE="$T/win" APPDATA="$T/win" pwsh -NoProfile -File setup.ps1 -DryRun -Yes "$@" 2>&1 | nocolor; }
  check "PS1 REQ-01" "Models: qwen4-35b-a3b-compact qwen3.5-9b-q4" "$(dry_ps -Simulate 31,8,600 | grep -o 'Models: .*')"
  check "PS1 REQ-02" "Models: qwen3.5-9b-cpu granite-4.0-h-tiny" "$(dry_ps -Simulate 16,0,200 | grep -o 'Models: .*')"
  check "PS1 REQ-08" "Models: qwen3-coder-30b-iq3 qwen3.5-9b-q4" "$(dry_ps -Simulate 31,8,20 | grep -o 'Models: .*')"
  check "PS1 REQ-09" "Models: qwen3-coder-30b-cpu granite-4.0-h-tiny" "$(dry_ps -Simulate 32,8,600 -Mode cpu | grep -o 'Models: .*')"
  dry_ps -Simulate 31,8,600 -Model nope >/dev/null; check "PS1 REQ-05 unknown id: exit 2" "2" "$?"
  mkdir -p "$T/win/ai-coding-setup"; echo '{ "models": "qwen3.5-2b" }' >"$T/win/ai-coding-setup/choices.json"
  check "PS1 models from the last run are the defaults" "Models: qwen3.5-2b" "$(dry_ps -Simulate 31,8,600 | grep -o 'Models: .*')"
  check "PS1 12 GB GPU + 16 GB RAM" "Models: qwen3.5-9b-q6 qwen3.5-4b-q4" "$(rm "$T/win/ai-coding-setup/choices.json"; dry_ps -Simulate 16,12,600 | grep -o 'Models: .*')"
  echo '{ "models": "qwen3.5-9b-q4 qwen3.5-2b" }' >"$T/win/ai-coding-setup/choices.json"
  check "PS1 -Mode cpu keeps only the last models listed for cpu" "Models: qwen3.5-2b" "$(dry_ps -Simulate 31,8,600 -Mode cpu | grep -o 'Models: .*')"
  echo '{ "models": "qwen3.5-9b-q4", "pending": "qwen4-35b-a3b-compact" }' >"$T/win/ai-coding-setup/choices.json"; out=$(dry_ps -Simulate 31,8,600)
  check "PS1 F2 a pending Strata model stays a default pick, still to download" "Models: qwen3.5-9b-q4 qwen4-35b-a3b-compact|1" \
    "$(grep -o 'Models: .*' <<<"$out")|$(grep -c 'still to download: qwen4-35b-a3b-compact' <<<"$out")"
  echo '{ "models": "qwen3.5-9b-q4" }' >"$T/win/ai-coding-setup/choices.json"
  check "PS1 a model from the last run needs no free disk" "Models: qwen3.5-9b-q4" "$(dry_ps -Simulate 31,8,2 | grep -o 'Models: .*')"
fi

echo
if [ "$FAIL" -eq 0 ]; then echo "All checks passed"; else echo "$FAIL check(s) failed"; exit 1; fi
