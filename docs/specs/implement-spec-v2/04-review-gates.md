# 04 — Enforce review results, exemptions and bounded repairs

**Blocked by:** [03](03-review-routing.md). · [Spec](./README.md)

As a merger, I need to distinguish valid coverage, an authorized exemption and missing work without relying on a model's summary. A cheap review must not create a cheap bypass.

## Implementation checkpoint

Implemented the [opt-in v2 gate](../../../repo-toolkit/scripts/README.md#v2-review-gate-opt-in) in `SpecGate.ps1`, `SpecPolicyGate.ps1` and `ipe.psm1`. The trusted `Review.PolicyRoot` selects v2. It replays evidence, reuses existing merge coverage checks and requires a synchronized candidate. Escalated profile preparation is a separate coordinator step; the bounded recipe never starts a full audit. No live Kiro workflow or independent review was run.

`Run-SelfTests.ps1 -Sequential` results: `Test-V2Gate*` 9/9 and `Test-ExportReview*` 4/4 on macOS and Windows 11 (Parallels); `Test-MergeTicketReviewGate*` 32/32 on Windows; `Test-PrepareReview*` 18/18, `Test-SpecRouting*` 6/6 and `Test-Help*` 4/4 on macOS. Provider offline checks and `code-review/scripts/build-recipes.py --check` passed. Tests use real Git histories with fixture workflow outputs and simulated build results. Full regression and independent enforcement review remain in ticket 06.

## Deliverable

Extend `Export-ReviewFindings`, `Test-IpeReviewGate`, `Assert-IpeReviewCoversMerge` and `Merge-Ticket` in `repo-toolkit/scripts/ipe.psm1`. Expose equivalent validation for foundation/final checkpoints through `Test-ReviewGate`. Adapt `code-review/references/repair-review.md` and the bounded recipe as needed. Implement in order: clean and exempt paths, findings and repairs, then escalation and compatibility.

## Acceptance criteria

- [x] Resolve the requirement from the pinned run/ticket policy, not the supplied report. Require gate evidence on v2 merges, including continuation paths; omitting `-ReviewDir` cannot bypass the policy. Validate candidate/patch coverage and all required completed axes. Reject missing, malformed, duplicate, stale, partial, foreign or weaker results. Preserve legacy gate behavior for legacy runs only.
- [x] Accept `none` only with a matching approved exemption, rechecked against the actual change at merge. Reject added protected changes, invalid reasons or obsolete pins. Still require applicable deterministic checks, evidence, mutation and merge safety checks. Distinguish exemption from a clean review in reports.
- [x] Normalize lightweight, audit and bounded outputs deterministically. Preserve originating axis and stable, unambiguous round/finding identity. Export Markdown, machine gate and run-wide `advisory-findings.md` idempotently. No model aggregation. Do not silently drop unmapped findings or stale open IDs.
- [x] Block demonstrated correctness defects, missing acceptance criteria/evidence, regressions and mandatory policy violations. Material unresolved risks or scope disputes require a recorded decision. Other plausible concerns, optional tests, cleanup and smells are advisory. A documented promotion is enforceable; advisory items alone never trigger repair. Respect mandatory tracker follow-ups.
- [x] A single bounded reviewer checks the batched fix against the prior report, exact IDs, patch, focused evidence and relevant negative control. Require an evidenced verdict for every assigned ID and regression evidence. Open/uncertain checks and new blockers remain open. A recorded decision without a code change uses an explicit authorized disposition, not a fabricated patch or silent closure of a defect.
- [x] Retain existing escalation triggers initially. When prior coverage is invalid, rerun the applicable profile over the newly pinned candidate plus the bounded ID checks when required. New public seams require at least sensitive coverage. Do not automatically launch an audit; do not lose original obligations. Pause after two failed repair rounds.
- [x] `Test-ReviewGate` applies the same policy to non-merge checkpoints. Report invalid evidence separately from valid evidence with open findings. A final pass requires both review coverage and applicable current verification evidence before release.

## Verification

Extend `repo-toolkit/scripts/tests/Review.Tests.ps1` and related suites. Use real temporary Git histories and fixture results for clean, exempt, blocked, repaired and escalated paths. Include reused IDs across rounds, missing axes, re-export, stale sync/conflict edits, an omitted review directory, a v1 gate under v2 policy and an attempted exempt merge with failed deterministic checks. For each refused merge assert the integration tip did not advance.
