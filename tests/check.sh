#!/usr/bin/env bash
# Fast checks for setup.sh and setup.ps1, no installs: lint, parse, config merger,
# question/choice logic, style plugin removal, model memory (via --dry-run).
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

echo "Lint and parse"
if bash -n setup.sh; then pass "setup.sh syntax"; else fail "setup.sh syntax"; fi
if command -v shellcheck >/dev/null; then
  if shellcheck -S warning setup.sh tests/check.sh; then pass "shellcheck"; else fail "shellcheck"; fi
else echo "  skip shellcheck (not installed)"; fi
HAVE_PWSH=0; command -v pwsh >/dev/null && HAVE_PWSH=1
if [ "$HAVE_PWSH" -eq 1 ]; then
  out=$(pwsh -NoProfile -Command '$t=$null;$e=$null;[void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path ./setup.ps1),[ref]$t,[ref]$e); $e | ForEach-Object { "{0}: {1}" -f $_.Extent.StartLineNumber, $_.Message }')
  check "setup.ps1 parses" "" "$out"
else echo "  skip setup.ps1 checks (pwsh not installed)"; fi

echo "Config merger (merge-config.js)"
awk '/^cat >"\$CFG_JS" <<'"'"'JS'"'"'$/{f=1;next} /^JS$/{f=0} f' setup.sh >"$T/merge.js"
merge() { env "$@" node "$T/merge.js"; }
json() { node -e 'process.stdout.write(JSON.stringify(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))))' "$1"; }
P=@dietrichgebert/ponytail
echo '{"model":"m","plugin":["./plugins/caveman"]}' >"$T/oc.json"
merge MODE=oc-plugin CFG_FILE="$T/oc.json" PLUGIN=$P; merge MODE=oc-plugin CFG_FILE="$T/oc.json" PLUGIN=$P
check "plugin add is idempotent, keeps others" '{"model":"m","plugin":["./plugins/caveman","@dietrichgebert/ponytail"]}' "$(json "$T/oc.json")"
merge MODE=oc-plugin REMOVE=1 CFG_FILE="$T/oc.json" PLUGIN=./plugins/caveman; merge MODE=oc-plugin REMOVE=1 CFG_FILE="$T/oc.json" PLUGIN=$P
check "plugin remove drops an empty list" '{"model":"m"}' "$(json "$T/oc.json")"
merge MODE=oc-plugin REMOVE=1 CFG_FILE="$T/none.json" PLUGIN=$P
check "plugin remove does not create a missing file" "no" "$([ -e "$T/none.json" ] && echo yes || echo no)"
echo '{"context_window":65536,"subagent_timeout":600000}' >"$T/gsd.json"
merge MODE=json-defaults CFG_FILE="$T/gsd.json" DEFAULTS='{"parallelization":false,"subagent_timeout":1}' OVERRIDE='{"context_window":32768}'
check "json-defaults keeps user keys, override wins" '{"context_window":32768,"subagent_timeout":600000,"parallelization":false}' "$(json "$T/gsd.json")"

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
r_sh() {  # r_sh "old state" STYLE USE_CLAUDE USE_OC -> calls made, then the new state
  echo "$1" >"$T/style.conf"
  bash -c "set -euo pipefail; CONF_DIR='$T'; STYLE=$2; USE_CLAUDE=$3; USE_OC=$4; OC_CONFIG=x; CFG_JS=x; CAVEMAN_REF=v
    info(){ :; }; warn(){ echo \"warn \$*\"; }; have(){ return 0; }
    claude(){ echo \"claude \$*\" >&3; }; npx(){ echo \"npx-caveman \${*: -2:1}\" >&3; }; node(){ echo \"node \$MODE \${REMOVE:-} \$PLUGIN\" >&3; }
    . '$T/r.sh'" 3>&1 | tr '\n' ';'
  tr -s ' ' <"$T/style.conf" | sed 's/^ //'
}
check "switch to ponytail removes only caveman" \
  "claude plugin uninstall caveman@caveman;npx-caveman --uninstall;claude:ponytail oc:ponytail" \
  "$(r_sh 'claude:caveman oc:caveman claude:ponytail oc:ponytail' ponytail 1 1)"
check "style none, Claude only removes everything ours" \
  "claude plugin uninstall ponytail@ponytail;node oc-plugin 1 @dietrichgebert/ponytail;" \
  "$(r_sh 'claude:ponytail oc:ponytail' none 1 0)"
check "nothing recorded, nothing removed" "claude:caveman" "$(r_sh '' caveman 1 0)"

echo "Previous model cleanup (setup.sh)"
cut_out setup.sh '^# A model picked on an earlier run' '^fi$' >"$T/d.sh"
d_sh() {  # d_sh LAST_MODEL MODEL_TAG ANSWER -> ollama calls made
  bash -c "set -euo pipefail; LAST_MODEL='$1'; MODEL_TAG='$2'; ok(){ :; }; warn(){ :; }
    ask(){ printf -v \"\$1\" '%s' '$3'; }; ollama(){ [ \"\$1\" = rm ] && echo \"rm \$2\" >&3; return 0; }
    $(sed -n '/^ask_yn()/,/^}/p' setup.sh); . '$T/d.sh'" 3>&1 | tr '\n' ';'
}
check "switch + yes deletes the old model" "rm qwen3-coder:30b;" "$(d_sh qwen3-coder:30b qwen4x y)"
check "switch + Enter keeps the old model" "" "$(d_sh qwen3-coder:30b qwen4x '')"
check "same model is never offered" "" "$(d_sh qwen4x qwen4x y)"

echo "Model memory (setup.sh --dry-run)"
mkdir -p "$T/home/.config/ai-coding-setup"
dry() { HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" XDG_DATA_HOME="$T/home/.local/share" \
  bash setup.sh --dry-run --yes --simulate 32,0,200 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -o 'Model: [^ ]*' | head -1; }
check "no memory: the recommendation" "Model: qwen3-coder:30b" "$(dry)"
q4() { HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" XDG_DATA_HOME="$T/home/.local/share" \
  bash setup.sh --dry-run --yes --simulate 31,8,600 --model hf.co/bartowski/Qwen4-35B-A3B-GGUF:IQ3_XXS 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
check "Qwen4 3-bit fits 8 GB GPU + 31 GB RAM with 64k context" "context 65536 tokens, thinking: off" "$(q4 | grep -o 'context [0-9]* tokens, thinking: [a-z]*' | head -1)"
rec8() { HOME="$T/fresh" XDG_CONFIG_HOME="$T/fresh/.config" XDG_DATA_HOME="$T/fresh/.local/share" \
  bash setup.sh --dry-run --yes --simulate 31,8,600 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -o 'Model: [^ ]*' | head -1; }
check "8 GB GPU + 31 GB RAM: Qwen4 3-bit recommended" "Model: hf.co/bartowski/Qwen4-35B-A3B-GGUF:IQ3_XXS" "$(rec8)"
printf 'LAST_MODEL=%q\n' "granite4:tiny-h" >"$T/home/.config/ai-coding-setup/choices.conf"
check "catalog model from last run is kept" "Model: granite4:tiny-h" "$(dry)"
printf 'LAST_MODEL=%q\n' "my/custom:tag" >"$T/home/.config/ai-coding-setup/choices.conf"
check "any Ollama tag from last run is kept" "Model: my/custom:tag" "$(dry)"

if [ "$HAVE_PWSH" -eq 1 ]; then
  echo "Questions and style removal (setup.ps1)"
  cut_out setup.ps1 '^if \(-not \$Style\)' 'GSD runs parallel subagents' >"$T/q.ps1"
  cut_out setup.ps1 '^\$styleState = ' '^Write-Utf8NoBom \$styleState' >"$T/r.ps1"
  cat >"$T/t.ps1" <<'PS'
param($T)
function Info($t) {} function Warn($t) {} function Die($t) { throw $t } function Ask($q, $d) { $d } function Have($c) { $true }
function Write-Utf8NoBom($p, $t) { [IO.File]::WriteAllText($p, $t) }
function Run($Exe, $Arguments, [switch]$Quiet) { $script:calls += "$Exe $($Arguments -join ' ')"; 0 }
function Invoke-MergeConfig($v) { $script:calls += "merge $($v.MODE) $($v.REMOVE) $($v.PLUGIN)"; 0 }
$Weak = $false
$Style = ''; $Workflow = ''; $last = [pscustomobject]@{ style = ''; workflow = '' }; . "$T/q.ps1"; "1 $Style $Workflow $($InitCmds -join ' ')"
$Style = ''; $Workflow = ''; $last = [pscustomobject]@{ style = 'both'; workflow = 'gsd' }; . "$T/q.ps1"; "2 $Style $Workflow"
$Style = 'PONYTAIL'; $Workflow = 'GSD'; . "$T/q.ps1"; "3 $Style $Workflow"
try { $Style = 'bad'; . "$T/q.ps1"; '4 no-stop' } catch { '4 stopped' }
$DataDir = $T; $OcConfig = 'x'; $CavemanRef = 'v'; $UseClaude = $true; $UseOc = $true; $Style = 'ponytail'; $script:calls = @()
Set-Content "$T/style.txt" 'claude:caveman oc:caveman claude:ponytail oc:ponytail'
. "$T/r.ps1"; "5 $($script:calls -join ';') | $(Get-Content "$T/style.txt" -Raw)"
$Style = ''; $Workflow = ''; $last = [pscustomobject]@{ style = ''; workflow = 'both' }; . "$T/q.ps1"; "6 $Workflow $($InitCmds -join ' ')"
PS
  out=$(pwsh -NoProfile -File "$T/t.ps1" "$T")
  check "PS1 defaults" "1 caveman bmad bmad-init" "$(sed -n 1p <<<"$out")"
  check "PS1 last picks are the defaults" "2 both gsd" "$(sed -n 2p <<<"$out")"
  check "PS1 flags are lowercased" "3 ponytail gsd" "$(sed -n 3p <<<"$out")"
  check "PS1 bad -Style stops" "4 stopped" "$(sed -n 4p <<<"$out")"
  check "PS1 both from last run makes both helpers" "6 both bmad-init gsd-init" "$(grep "^6 " <<<"$out")"
  check "PS1 switch to ponytail removes only caveman" \
    "5 claude plugin uninstall caveman@caveman;npx.cmd -y github:JuliusBrussee/caveman#v -- --uninstall --non-interactive | claude:ponytail oc:ponytail" \
    "$(sed -n 5p <<<"$out")"

  echo "Model memory (setup.ps1 -DryRun, Windows env faked)"
  mkdir -p "$T/win"
  dry_ps() { OS=Windows_NT LOCALAPPDATA="$T/win" USERPROFILE="$T/win" APPDATA="$T/win" \
    pwsh -NoProfile -File setup.ps1 -DryRun -Yes -Simulate 32,0,200 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -o 'Model: [^ ]*' | head -1; }
  check "PS1 no memory: the recommendation" "Model: qwen3-coder:30b" "$(dry_ps)"
  q4_ps=$(OS=Windows_NT LOCALAPPDATA="$T/win" USERPROFILE="$T/win" APPDATA="$T/win" pwsh -NoProfile -File setup.ps1 -DryRun -Yes -Simulate 31,8,600 \
    -Model hf.co/bartowski/Qwen4-35B-A3B-GGUF:IQ3_XXS 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -o 'context [0-9]* tokens, thinking: [a-z]*' | head -1)
  check "PS1 Qwen4 3-bit fits 8 GB GPU + 31 GB RAM with 64k context" "context 65536 tokens, thinking: off" "$q4_ps"
  mkdir -p "$T/win/ai-coding-setup"; echo '{ "model": "granite4:tiny-h" }' >"$T/win/ai-coding-setup/choices.json"
  check "PS1 model from last run is kept" "Model: granite4:tiny-h" "$(dry_ps)"
fi

echo
if [ "$FAIL" -eq 0 ]; then echo "All checks passed"; else echo "$FAIL check(s) failed"; exit 1; fi
