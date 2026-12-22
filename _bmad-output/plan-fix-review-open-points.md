---
title: 'Fix the open points from the OpenCode-only review report'
type: bugfix
ticket: ''
created: '2026-12-21'
status: built
baseline_revision: '2fdfcadfcf41520b0b92cacb60791518055f474f'
route: full
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick]
review_loop_iteration: 0
followup_review_recommended: false
context:
  - CLAUDE.md
  - docs/CODEBASE_MAP.md
warnings: [multiple-goals, oversized]
deferred: []
---

<intent-contract>

## Intent

**Problem:** The review report (`reports/review/2026-12-21-opencode-only-installer-with-a-hardware-model-map/index.html`, "How to read" open points) and the deferred list of `plan-opencode-only-rewrite.md` name installer defects. Each can make the wrapper run itself, lose a user file, leave a dead provider, or silently skip a download.

**Approach:** Fix each defect at its root in both ports when it applies to both, with the smallest change and one offline test each in `tests/check.sh`. Points that need a policy decision, hardware measurement or upstream work are recorded as out of scope.

## Boundaries & Constraints

**Always:**
- `setup.sh` and `setup.ps1` stay parallel ports, and each stays under 600 lines (`tests/check.sh:29`). Join or tighten existing lines to make room; never drop behaviour.
- Never overwrite or delete a file the setup did not write, except the case F3 defines: an npm symlink.
- The setup never touches `~/.claude`, `~/.copilot` or any other agent's config.
- README describes every user-visible change.

**Never:**
- Run `setup.sh` or `setup.ps1` for real (only `--dry-run`, or the tests' isolated HOME).
- Write to the real `~/.config/opencode`, `~/.config/llama-swap`, `~/.local/bin` or `~/.local/share/strata`.
- Out of scope, recorded in Implementation Notes:
  - an update path for llama.cpp and llama-swap (a policy decision);
  - measuring the VRAM/RAM floors;
  - Qwen4 thinking mode;
  - the Windows exit race when two sessions close at once;
  - Strata's fixed port 8080;
  - tests for the real download loop.

## I/O & Edge-Case Matrix

| ID | Scenario | Input / State | Expected Output / Behavior | Error Handling |
|----|----------|--------------|---------------------------|----------------|
| F1 | wrapper on PATH, spelled differently | PATH holds `~/.local/bin/` (trailing slash) or a symlinked home | `oc_real` / `Get-OcReal` never return the wrapper | — |
| F2 | Strata pre-launch fails | `strata launch` exits non-zero | id not added to saved `LAST_MODELS` / `models`, so the next run pre-launches again | warning as now |
| F3 | old npm link at the wrapper path | `~/.local/bin/opencode` is a symlink resolving into a `node_modules` folder | the link is replaced by the wrapper, with an info line | a regular file or other symlink is kept, with the notice, as now |
| F4 | path with `'` or `&` | `OC_REAL`, the llama-swap path or the config path contains `'` or `&` | the generated Linux wrapper runs the exact path | — |
| F5 | new session while the last one is stopping | the last session's cleanup has just sent `pkill` | cleanup returns only once `/health` fails (max ~5 s), so the next session starts a fresh llama-swap; the Windows wrapper waits for the process to exit | — |
| F6 | rc line order | an rc file holds the `ai-coding-setup PATH` line followed by later nvm lines | after a run, our marked line is the last line that sets PATH in that file; no duplicates | rc files that do not exist are not created |
| F7 | old Ollama provider | `opencode.json` has `provider.ollama` whose models are exactly `{local-coder}` | `provider.ollama` is removed. Any other `provider.ollama` stays. | — |
| F8 | caveman removal | style no longer has caveman | the uninstaller sees only the OpenCode config dir; every other agent's home resolves to an empty dir | warn on failure, as now |
| F9 | unparseable config | `opencode.json` cannot be parsed, and the run merges it several times | the original survives as `<file>.invalid` | WARN line names `.invalid` |
| F10 | Strata pin | a Strata row is picked | the installer comes from the pinned tag `v0.2.36`, not `latest` | — |

</intent-contract>

## Code Map

- `setup.sh:328` `oc_real` -- compares with `!=`. Use `[ "$p" -ef "$OC_WRAPPER" ]` (same inode), so spelling does not matter.
- `setup.ps1:328` `Get-OcReal` -- compares `Split-Path` with `$BinDir` as strings. Compare the resolved full paths, case-insensitive, with the trailing `\` trimmed.
- `setup.sh:413-414`, `setup.ps1:412-413` -- the Strata pre-launch `continue` on failure.
  - `setup.sh:420` (`ALL_MODELS`) and `setup.ps1:417` (`$allModels`) build the saved list. Record failed ids, e.g. in `FAILED`, and exclude them.
- `setup.sh:449-457` -- the wrapper write and `WRAP_NOTICE`.
  - F3 adds the symlink case: `[ -L f ]` and `readlink -f` contains `/node_modules/`.
  - F4 changes line 455: single-quote-escape each path (`'` → `'\''`) and quote the replacement (`${t//@X@/"$v"}`), which disables bash 5.2 `patsub_replacement`.
- `opencode-wrapper.sh:22-27` `cleanup` -- after `pkill`, poll `/health` until it fails (50 × 0.1 s).
- `opencode-wrapper.ps1:18` -- add `Wait-Process -Name llama-swap -Timeout 5 -ErrorAction SilentlyContinue`.
- `setup.sh:550-552` -- the rc loop. Delete our marked line (`sed -i '/# ai-coding-setup PATH$/d'`), then append it. Fish already overwrites its conf.d file.
- `merge-config.js:22-27` -- the opencode mode. Add the F7 removal there.
- `merge-config.js:9-15` `load` -- on parse failure, also copy the raw original to `f + '.invalid'` before returning `{}`. F9; this closes the deferred `.bak` item.
- `setup.sh:474-476`, `setup.ps1:474-478` -- the caveman uninstall.
  - F8 on Linux: `env -i PATH="$PATH" HOME="$EMPTY" OPENCODE_CONFIG_DIR="$(dirname "$OC_CONFIG")" npm_config_allow_git=root npx …`.
  - F8 on Windows: set `USERPROFILE`, `HOME` and `CLAUDE_CONFIG_DIR` to the empty dir, set `OPENCODE_CONFIG_DIR`, and restore them after.
  - Before coding, list the env vars caveman v5.1.0 `installer/install.js` uses for agent homes (`CODEX_HOME`, `XDG_CONFIG_HOME` and so on) via Context7 `grep-code`, repo `JuliusBrussee/caveman`, version `v5.1.0`. Point each at the empty dir on Windows. On Linux `env -i` already drops them.
  - Facts already checked: `opencodeConfigDir()` reads `OPENCODE_CONFIG_DIR` first (install.js:1543), and `--uninstall` cannot take `--only` (install.js:171).
- `setup.sh:385`, `setup.ps1:389` -- the Strata installer URL. Add `STRATA_REF="v0.2.36"` / `$StrataRef` next to `CAVEMAN_REF` with the same `shortcut:` comment, and use `releases/download/$STRATA_REF/install.sh|ps1`.
- `tests/check.sh` -- reuse the `cut_out`, `check` and fake-binary patterns of the sections at lines 177-244. The caveman case at 124-139 fakes `npx`.
- `README.md` -- the wrapper section and the troubleshooting notes.

## Tasks & Acceptance

**Execution:**
- [x] `setup.sh`, `setup.ps1` -- F1, F2, F3 (Linux only), F4 (Linux only), F6 (Linux only), F8, F10; stay under 600 lines -- the defects listed in the matrix.
- [x] `opencode-wrapper.sh`, `opencode-wrapper.ps1` -- F5 -- closes the restart race.
- [x] `merge-config.js` -- F7, F9 -- removes the dead provider and keeps unparseable originals.
- [x] `tests/check.sh` -- one offline check per matrix row F1-F10 -- pins each fix.
  - F1: a PATH with a trailing slash.
  - F2: a stubbed failing strata, cut-out loop or dry-run.
  - F3: a symlink into a fake `node_modules`.
  - F4: a path with `'` and `&`, then run the generated wrapper with fakes.
  - F5: the fake curl reports health until pkill.
  - F6: an rc file with lines after ours.
  - F7 and F9: merge-config cases.
  - F8: the fake npx sees `HOME` = the empty dir and `OPENCODE_CONFIG_DIR`.
  - F10: both scripts fetch the Strata installer from `releases/download/` at the pinned tag, never `latest`.
- [x] `README.md`, `docs/CODEBASE_MAP.md` -- document F3, F6, F8, F9 and F10.

**Acceptance Criteria:**
- WHEN `bash tests/check.sh` runs, every check shall pass, including the new F1-F10 checks and the 600-line cap.
- WHEN `bash setup.sh --dry-run --simulate 31,8,600` runs, the picks shall be the same as before this change.

## Implementation Notes

Out of scope, not changed:
- An update path for llama.cpp and llama-swap (a policy decision).
- Measuring the VRAM/RAM floors in `models.tsv`.
- Qwen4 thinking mode.
- The Windows exit race when two sessions close at once.
- Strata's fixed port 8080.
- Tests for the real download loop (only a failing Strata pre-launch is covered, F2).

Done as planned:
- F8: caveman v5.1.0 `installer/install.js` and `installer/lib` read `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `COPILOT_HOME`, `GEMINI_CLI_HOME`, `HERMES_HOME`, `OPENCLAW_WORKSPACE`, `CAVEMAN_HOME`, `XDG_CONFIG_HOME`, `APPDATA`, `LOCALAPPDATA` (JetBrains roots), `os.homedir()`, and in `installer/lib/provider-skills.js` `GROK_HOME`, `CONTINUE_GLOBAL_DIR`, `AIDER_DESK_HOME_DIR`, `IFLOW_HOME`, `CRUSH_SKILLS_DIR` (the first pass missed these five; found by grepping `env\.[A-Z_]+` over `installer/`). setup.ps1 points all of them, `USERPROFILE` and `HOME` at `no-claude`, sets `OPENCODE_CONFIG_DIR` to where the install put caveman (the user's value, else `XDG_CONFIG_HOME\opencode`, else the `opencode.json` dir; Linux: the user's value, else the `opencode.json` dir), and restores every value after. These names come from v5.1.0's source; a caveman bump must recheck them.
- F3: a dangling symlink at the wrapper path counts as existing (kept with the notice). Only the npm link is removed; a symlink to a marked wrapper is written through and stays a link.
- F6: `sed -i --follow-symlinks`, so a symlinked rc stays a link; `$a\` adds a missing final newline before our line.
- F1 (ps1): the trailing separator trim covers `\` and `/`, so the check also runs under pwsh on Linux.

- F2 (second review): a failed Strata id is saved as pending (`LAST_PENDING` / `pending`): a default pick (joins `KEEP` / `$keep`, so `STRONG` stays), not counted as downloaded, pending until a launch works. A failing `launch --stop` alone is not a failure (setup.sh now matches setup.ps1).
Known side effect (F8, Linux): `env -i` also drops proxy variables (`HTTPS_PROXY`) and `~/.npmrc` is not read under the empty HOME, so behind a proxy the uninstall may fail; it warns, as before.

Review patches (2026-12-21):
- F10: the v0.2.36 installers download from `$STRATA_FEED` (default `releases/latest`), so both scripts now set `STRATA_FEED` to the pinned release folder.
- F1: `oc_real` compares resolved directories (`pwd -P`), not `-ef`, so a user's symlink at the wrapper path never hides the real binary it points to.
- F5: the cleanup poll's curl has `--max-time 1`.
- F6: the rc file is rewritten only when its last non-blank line is not ours (nvm's lines carry no `PATH=`, so a `PATH=` rule would not catch them). This replaces the earlier note's "every run".

## Plan Change Log

## Review Triage Log

### 2026-12-21 — Review pass
- verdicts: 7 findings — high 0, medium 3, low 4, false 0, maybe-false 0
- findings:
  - `[medium]` `[patch]` F10 pins only the installer script; it installs Strata from `STRATA_FEED`, which defaults to `releases/latest` (v0.2.36 install.sh:24, install.ps1:29, checked with Context7) — patched: both scripts set `STRATA_FEED` to the pinned release folder, and the F10 check asserts it.
  - `[medium]` `[patch]` `oc_real` uses `-ef`, which follows the wrapper path's symlink, so a user's link to a real OpenCode hides that binary and triggers an extra npm install — patched: resolved-directory comparison, plus a new check.
  - `[low]` `[reject]` `Get-OcReal` `GetFullPath` does not resolve junctions, so a symlinked Windows profile is not covered — rare on Windows, and resolving links adds new branches; trailing separators and case are handled.
  - `[low]` `[patch]` the wrapper cleanup's `/health` poll has no curl timeout, so the 5 s bound is not enforced — patched: `--max-time 1`.
  - `[medium]` `[patch]` the rc file is rewritten on every run (new inode, breaks hard links, fails silently on a read-only rc) — patched: rewritten only when its last non-blank line is not ours, plus an inode check.
  - `[low]` `[patch]` CODEBASE_MAP describes the Linux-only npm-link and quoting fixes under `opencode-wrapper.ps1` — patched: moved to the Linux wrapper text, marked Linux only.
  - `[low]` `[reject]` the F8 Windows environment swap has no `try/finally` — only an interrupted run in a dot-sourced session keeps the swapped values; `$ErrorActionPreference = 'Continue'` keeps `Run` from throwing, and `try/finally` adds structure for an unlikely case.

### 2026-12-21 — Review pass (follow-up)
- verdicts: 9 findings — high 0, medium 4, low 4, false 1, maybe-false 0
- findings:
  - `[medium]` `[patch]` F8 Windows env list misses `GROK_HOME`, `CONTINUE_GLOBAL_DIR`, `AIDER_DESK_HOME_DIR`, `IFLOW_HOME`, `CRUSH_SKILLS_DIR` (caveman v5.1.0 provider-skills.js:11-53, checked with Context7) — patched: all five point at the empty dir; the Implementation Notes list is corrected.
  - `[low]` `[patch]` the uninstall forces `OPENCODE_CONFIG_DIR` while the install used the user's `OPENCODE_CONFIG_DIR` / `XDG_CONFIG_HOME` (install.js:1542-1551), so caveman could stay — patched: same precedence as the install, with checks.
  - `[low]` `[patch]` the failure warning told the user to run a command that removes caveman from every agent — patched: the warning says so.
  - `[medium]` `[patch]` F2 with two saved models: the failed Strata id left the default picks and the default model moved (setup.sh:219-220) — patched: saved as pending in both ports, still a default pick, not counted as downloaded, retried until a launch works. Patch rather than plan loopback: a few lines per port, no interface change, and the F2 row already states the outcome.
  - `[low]` `[patch]` setup.sh marked a model failed when only `launch --stop` failed; setup.ps1 did not — patched: a failing stop is ignored in both.
  - `[medium]` `[patch]` the Windows wrapper still had the start-during-stop race while comment and README said it was fixed — patched: a named mutex gate, with a pwsh check that failed on the old wrapper.
  - `[false]` `[reject]` the health poll can take 55 s if `/health` hangs — a timed-out curl exits non-zero, so `|| break` leaves the loop at once; measured against a silent socket: 1 iteration, 1.0 s.
  - `[medium]` `[patch]` `oc_real` returned a symlink to the wrapper from another PATH folder, so the wrapper would run itself — patched: a candidate carrying the wrapper marker is skipped, with a check.
  - `[low]` `[patch]` the new `rm -f` replaced a user's symlink to a marked wrapper with a plain file — patched: removed, with a check that the link stays.

## Design Notes

Verified upstream, no code change:
- Strata serves `/health` (`terminal/serve/server.py:8233`), so llama-swap's default check works.
- `llama-server -hf` falls back to the cached file when the Hub is unreachable (llama.cpp `common/download.cpp:365`, "using cached file (HEAD failed)").

Replace in place rather than consolidate: each fix touches the one spot that owns it.

F4 example:
```bash
sq() { printf '%s' "${1//\'/\'\\\'\'}"; }
t=${t//@OPENCODE@/"$(sq "$OC_REAL")"}
```

## Verification

**Commands:**
- `PATH=/tmp/claude-1000/s/622950707338/scratchpad/tools/shellcheck-v0.12.0:/tmp/claude-1000/s/622950707338/scratchpad/tools/pwsh:$PATH bash tests/check.sh` -- expected: all pass, 0 failed
- `bash tests/smoke.sh` -- expected: 5/5 pass
- `bash setup.sh --dry-run --simulate 31,8,600` -- expected: `Models: qwen4-35b-a3b-compact …` as before

## Auto Run Result

Status: built

Summary: fixed the review report's open points F1-F10 in both installer ports, the wrappers and merge-config.js, then patched the findings of two review passes. Both scripts stay under 600 lines.

Files changed:
- `setup.sh`, `setup.ps1`:
  - F1: `oc_real` / `Get-OcReal` never pick the wrapper.
  - F2: a failed Strata pre-launch is saved as pending and retried.
  - F3, F4 (Linux): an old npm link at the wrapper path is replaced; wrapper paths are escaped.
  - F6 (Linux): rc line order.
  - F8: the caveman uninstall sees only the OpenCode config folder.
  - F10: Strata installer and download feed pinned.
- `opencode-wrapper.sh`: F5, cleanup waits until llama-swap is gone.
- `opencode-wrapper.ps1`: F5, the same guarantee through a named mutex gate.
- `merge-config.js`: F7 removes the old Ollama provider; F9 keeps an unparseable original as `.invalid`.
- `tests/check.sh`: checks for every fix.
- `README.md`, `docs/CODEBASE_MAP.md`: documentation.

Review findings breakdown (this follow-up pass): 8 patches applied (4 medium, 4 low), 0 deferred. 1 rejected: the "55 s if `/health` hangs" claim (false: a timed-out curl ends the loop, measured 1.0 s). The earlier pass (5 patches, 2 rejected) is in the triage log.

Follow-up review recommendation: false. This pass patched no `high` finding.

Verification:
- `tests/check.sh` (shellcheck and pwsh): all 103 checks pass.
- `tests/smoke.sh`: all pass.
- `setup.sh --dry-run --simulate 31,8,600`: still `qwen4-35b-a3b-compact qwen3.5-9b-q4`.
- Line counts: 599 / 599.

Residual risks:
- Windows behaviour, the mutex gate included, is checked only under pwsh on Linux, never on Windows PowerShell 5.1.
- With `--mode` filtering out a pending model, the "still to download" message still names it.
- F8 on Linux: `env -i` drops proxy settings for the uninstall.
- Out-of-scope items are listed in Implementation Notes.
