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
deferred: []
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

## Verification

**Commands:**
- `bash tests/check.sh` with shellcheck and pwsh on PATH -- expected: all checks passed

## Auto Run Result

Status: built

Summary: a pending Strata model that is left out or replaced is no longer retried or made the default; two OpenCode sessions opened together on Linux start llama-swap once.

Files changed:
- `setup.sh`, `setup.ps1`: drop such pending ids from the saved list and from the default model choice.
- `opencode-wrapper.sh`: exclusive `start.lock` around the health check and the start.
- `tests/check.sh`: checks for both fixes.
- `README.md`, `docs/CODEBASE_MAP.md`: documentation.

Review findings: 5 patched (1 medium, 4 low), 0 deferred, 1 rejected (double start when llama-swap needs over 5 s to answer: unlikely, same limit on Windows, a fix needs process tracking).

Follow-up review recommendation: false (no high and only one medium entry patched).

Verification:
- `tests/check.sh` with shellcheck and pwsh: all 115 checks pass. The first version's left-out and double-start checks failed on the old code.
- `tests/smoke.sh`: all pass.
- `setup.sh --dry-run --simulate 31,8,600`: picks unchanged.

Residual risks:
- Not run on Windows PowerShell 5.1 or with a real Strata launch.
- A dropped model's entry already written to the llama-swap and OpenCode configs stays selectable.
