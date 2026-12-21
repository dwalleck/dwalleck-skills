# 01 — Account for run costs and warn at checkpoints

**Blocked by:** None. Start first. · [Spec](./README.md)

As the coordinator, I need to see which activities are consuming credits while work is still underway, across one or more concurrent specs. This must work before the new review profiles ship.

## Implementation checkpoint

Implemented in `repo-toolkit/scripts/RunMetrics.ps1` with CLI integration and root checkpoint instructions. `Run-SelfTests.ps1 -Sequential` with `-Name` filters `Test-Metrics*`, `Test-RunSummary*` and `Test-Help*`: 17/17 passed on macOS and 17/17 on Windows 11 via Parallels. The Windows boundary test caught a decimal conversion bug, fixed before the passing rerun. Usage and dispatch are coordinator-mediated; no live Kiro billing or paid workflow was exercised. Full regression remains in ticket 06.

## Deliverable

Extend `repo-toolkit/scripts/ipe.psm1`, CLI help, tests and `scripts/README.md` with `Add-RunMetric`, `Get-RunSummary` and `Export-RunReport`. Add the minimal recording/checkpoint instructions to `implement-spec` now. Inspect existing usage records and available workflow results without launching paid work. Document which data is actually available, its units, attribution and whether parent totals include children. Provide explicit manual reconciliation when automatic attribution is unavailable.

## Acceptance criteria

- [x] Store concurrency-safe, append-only `metrics.jsonl` beside each ledger, outside product commits. Capture run, ticket or run-wide scope, operation, workflow/attempt identity, profile, round, model, worker count, timestamps, outcome, credit value/source, blocking/advisory counts and escalation reason as applicable. No prompt text, secrets or raw session dumps.
- [x] Attribute implementation, initial reviews by profile, repair implementation, repair verification, verification and coordination separately. Record failures, cancellations and paid retries. Replaying the same notification or resuming a workflow does not double count; a genuinely new attempt counts. Reconcile late usage without counting both parent totals and child charges.
- [x] Automate capture where toolkit operations have data. Give root a single documented path for recording external workflow completions. Unknown cost stays unknown, not zero. Summaries distinguish measured, partial and unavailable totals and show coverage. A missing or zero denominator yields no ratio.
- [x] `Get-RunSummary -RunDir …` prints concise totals, progress, top ticket, escalations, review/implementation and (review + repairs)/implementation. Define the first numerator as initial reviews and the second as initial reviews plus repair implementation and repair reviews, each counted once. Support aggregate reporting over selected runs without mixing ticket IDs. `Export-RunReport` renders a durable Markdown breakdown, including confirmed findings by profile and credits per confirmed finding where meaningful.
- [x] Surface summaries at merge, escalation, second failed repair, foundation completion, before final review, pause/resume and completion. Configurable defaults warn at review ratios above 40% and 60% respectively and at 80% of an explicit run budget. Flag individual reviews exceeding ticket implementation cost. Label partial data; never claim an affordable remaining balance from incomplete records.
- [x] With an explicit budget and reliable evidence of exhaustion, pause new paid dispatches for a decision; do not interrupt active work, recovery or evidence capture. Warnings never downgrade a gate. No configured budget means no budget stop.

## Verification

Use synthetic records for simultaneous writers, two runs sharing a ticket number, replay, late corrections, parent/child charges, missing usage, cancellation, retries and threshold boundaries. Example: 100 implementation + 45 initial review + 10 repair work + 8 repair review = 163 credits, ratios 45% and 63%. Re-exporting the same inputs must not change totals. Demonstrate a legacy run summary without requiring v2 review artifacts.
