# What changes review cost

The v2 [review policy](RULES-BASE.md#reviews) selects independent reviewers by risk rather than launching a comprehensive audit on every ticket. It preserves parallel implementation, resource locks, focused proof, mutation requirements, post-review verification, tracker closure and independent final review of product work.

## Planned work, not measured savings

For ten behavioral tickets, eight ordinary and two sensitive, the initial assignments are `8 × 1 + 2 × 2 = 12` reviewer workers. Add one downstream reviewer if foundation review is warranted and two final integration axes: **15 worker assignments** before repairs, retries, additional sensitive coverage or explicit audits. A validated documentation exemption adds no reviewer. This counts assignments, not workflow launches, tokens, elapsed time or credits. Actual costs depend on context, model and retries. No paid baseline or measured savings are implied.

Avoid automatic cleanup rounds. Read the run's `advisory-findings.md` once at close. Batch shared fixes, check every outstanding ID, and resume only missing axes. A broad audit is additional coverage only when requested. Changing model, scope or concurrency requires an explicit decision, not a response to a warning.

## Measure a real run

On a routed run include the actual provider, model, effort, role, runtime and billing unit with each attempt. Track Pi local time and tokens separately from API charges and Kiro credits. See [provider fields and denominators](../repo-toolkit/scripts/README.md#run-cost-accounting). Never let a zero-credit local attempt hide a missing cloud charge.

Follow [Run cost accounting](../repo-toolkit/scripts/README.md#run-cost-accounting) and [root checkpoints](SKILL.md#cost-checkpoints-root). Use an out-of-repository `cost.json` per run, for example `{"BudgetCredits":5,"BudgetPercent":80}`. Root records launch and outcome with `Add-RunMetric`; a higher revision replaces the entire snapshot for that attempt. Reuse the attempt ID on resume and use a new one for a paid retry. Record an inclusive workflow charge only once. Keep unknown charges unknown until an attributable runtime or operator value exists. Never convert tokens or worker counts into credits.

Example from synthetic inputs: one failed review charged 4 and a retry with unknown cost. `Get-RunSummary -RunDir <run>` reports:

```text
Credits: 4 (partial, 1/2 attempts); resolved: unknown
Review / with repairs vs implementation: unknown; escalations: 0
Known: Review=4
Highest recorded ticket: 07 (4)
Budget warning threshold reached
```

A retry charge of 1 brings this run to 5 and `PAUSE`. Hold new paid dispatches for that run and ask the user. Existing work, recovery and evidence preservation continue. This is a coordinator check, not a Kiro spending cap. Missing charges and in-flight work can make actual spend higher. Warnings never waive gates. Use `Get-RunSummary -RunDir <runA>,<runB>` for combined visibility; enforce each budget independently. `Export-RunReport` writes `cost-report.md` at pause and completion. Keep the append-only `metrics.jsonl` with the ledger for reconciliation.
