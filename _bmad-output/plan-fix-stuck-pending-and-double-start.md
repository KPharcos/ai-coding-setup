---
title: 'Fix the stuck pending Strata model and the double llama-swap start'
type: bugfix
ticket: ''
created: '2026-12-22'
status: built
baseline_revision: '3434fa130620ce3d7753c4030555008f262f3136'
route: oneshot
route_source: auto
risk: medium
review: quick
review_source: pinned
lenses_ran: [quick]
review_loop_iteration: 0
followup_review_recommended: false
context: []
warnings: [multiple-goals]
deferred:
  - summary: >-
      With --model / -Model, a pending (never downloaded) Strata model can still be the OpenCode default model.
    evidence: |-
      Pending ids stay in KEEP / $keep, which feeds STRONG. Same behaviour before this change (commit 3434fa1), and
      README step 6 says a pending model stays the default. The intent drops only ids the run offered; --model offers
      none. Moving the default to an installed model in such a run is a product choice.
    location: >-
      setup.sh:399, setup.ps1:398
    severity: medium
---

<intent-contract>

## Intent

**Problem:** (1) A Strata model saved as pending never leaves that state unless a launch works: when Strata's `--plan` check refuses it, the user leaves it out of the picks, or it left the catalog, every later run still offers it as a default ("still to download"), and a left-out one even becomes the OpenCode default model. (2) On Linux two `opencode` sessions started at the same moment both see no `/health` and both start llama-swap on port 8090; the second one fails to bind and truncates the first one's log.

**Approach:** (1) In both installer ports, a pending id that this run offered but did not end up picking (left out or refused) is dropped from the pending list and never becomes the default model; an unknown id is dropped too; one hidden by `--mode` stays pending, and a failed launch is still saved as pending. (2) The Linux wrapper holds an exclusive start lock around the health check and the start, as the Windows wrapper's mutex already does.

</intent-contract>

## Implementation Notes

Oneshot: two root causes, a few lines each, plus tests and docs.

- `REFUSED` / `$Refused` already means "never the default"; dropped pending ids join it, so one list drives both the default and the saved pending ids.
- `--model` / `-Model` skips the model question, so it drops no pending id.
- Strata missing (install failed) counts as replaced, like a refusal: the id is dropped.
- The Windows wrapper already had the start gate; unchanged.
- Follow-up review: a Strata candidate refused during replacement joins `REFUSED` / `$Refused` too. `--model` counts nothing as left out, but a model Strata refuses in that run is still dropped (this corrects the `--model` note above).

### Deferred items decided by the user (2026-12-22)

Covers this plan's `deferred` list and the one in `plan-opencode-only-rewrite.md`; all are closed.

- `--model` with a pending model: the default is a picked or installed model; the pending one stays pending.
- Strata `--plan` (checked in v0.2.36): memory shortage only says "may run slower" and exits 0, which does not mean "cannot run", so it is not judged. A card without an engine build is named exactly and now counts as a refusal.
- Windows PATH: setup.ps1 warns at the end when another `opencode` comes before the wrapper.
- Single-slot OpenCode and GSD settings: the setup's values win on every run; each replaced value is printed.
- `.bak` lost after a second merge: already closed by F9 (`.invalid`).

## Plan Change Log

## Review Triage Log

### 2026-12-22 — Review pass
- verdicts: 6 findings — high 0, medium 1, low 5, false 0, maybe-false 0
- findings:
  - `[low]` `[patch]` README says the setup "forgets" a dropped model, but its config entries stay — patched: README and map say so.
  - `[medium]` `[patch]` `--model` / `-Model` dropped pending ids without asking about them — patched: no drop with an override, tests in both ports.
  - `[low]` `[patch]` a missing Strata also drops the id, docs named only a `--plan` refusal — patched: docs state it; the user sees "Using X instead" and can pick the model again.
  - `[low]` `[reject]` double start still possible when llama-swap needs over 5 s to answer — unlikely in everyday use, same limit as the Windows wrapper, and a fix needs process tracking.
  - `[low]` `[patch]` no test for a refused pending id — patched: tests in both ports.
  - `[low]` `[patch]` map's "Covers" list not updated — patched.

### 2026-12-22 — Review pass (follow-up)
- verdicts: 4 findings — high 0, medium 2, low 2, false 0, maybe-false 0
- findings:
  - `[medium]` `[defer]` with `--model` / `-Model` a pending, never downloaded model can still be the default — real; same as before this change (3434fa1) and documented (README step 6); the intent drops only ids the run offered. The map sentence that said otherwise was fixed with the map patch below.
  - `[medium]` `[patch]` a replacement candidate Strata refuses was not recorded, so a pending model just refused could become the default and stay pending — patched: both ports add it to `REFUSED` / `$Refused`; one check per port, both fail on the previous commit.
  - `[low]` `[patch]` the refused-model checks could not fail on "nor the default" — patched: the pending id is now in `KEEP` and only `REFUSED` excludes it; both fail when that filter is removed.
  - `[low]` `[patch]` the map said `--model` drops no pending id, but a picked one that Strata refuses is dropped — patched: wording.

## Verification

**Commands:**
- `bash tests/check.sh` with shellcheck and pwsh on PATH -- expected: all checks passed

## Auto Run Result

Status: built

Summary: a pending Strata model that is left out or replaced is no longer retried or made the default; two OpenCode sessions opened together on Linux start llama-swap once. The follow-up pass also records replacement candidates that Strata refuses.

Files changed:
- `setup.sh`, `setup.ps1`: drop such pending ids from the saved list and from the default model choice; record refused replacement candidates.
- `opencode-wrapper.sh`: exclusive `start.lock` around the health check and the start.
- `tests/check.sh`: checks for both fixes.
- `README.md`, `docs/CODEBASE_MAP.md`: documentation.

Review findings (follow-up pass): 3 patched (1 medium, 2 low), 1 deferred (medium: a `--model` run can keep a never downloaded model as default), 0 rejected. First pass: 5 patched (1 medium, 4 low), 1 rejected (double start when llama-swap needs over 5 s to answer: unlikely, same limit on Windows, a fix needs process tracking).

Follow-up review recommendation: false (this pass patched no high finding).

Verification:
- `tests/check.sh` with shellcheck and pwsh: all 117 checks pass.
- The two new candidate checks fail on the previous commit's setup scripts; the refused checks fail when the default filter is removed.
- `tests/smoke.sh`: all pass.
- `setup.sh --dry-run --simulate 31,8,600`: picks unchanged.

Residual risks:
- Not run on Windows PowerShell 5.1 or with a real Strata launch.
- A dropped model's entry already written to the llama-swap and OpenCode configs stays selectable.
- The deferred `--model` default above.
