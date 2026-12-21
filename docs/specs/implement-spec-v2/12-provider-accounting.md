# 12 — Account for local and cloud execution

**Blocked by:** [11](11-role-models.md). · [Spec and hard requirements](README.md#hard-requirements-for-0713)

As an operator, I need to compare the total work required to merge a ticket, including retries and repairs, without conflating local inference, Kiro credits and API charges.

## Implementation checkpoint

`ProviderUsage.ps1` extends the existing v1 stream without rewriting old rows. `Test-ProviderUsageMixed`, `Test-ProviderUsageLocalOnly` and four legacy metrics tests passed on macOS. The mixed test records 5 Kiro credits plus USD 0.25, retains the budget hold and excludes included charges. Separate API spending limits remain an operator control. See [billing fields](../../../repo-toolkit/scripts/README.md#run-cost-accounting).

## Deliverable

Extend `repo-toolkit/scripts/RunMetrics.ps1`, CLI help, reports, checkpoint instructions and tests. Keep the existing append-only `metrics.jsonl` readable in place. Record work at dispatch and reconciliation, not by scraping private conversations.

## Acceptance criteria

- [ ] Add backward-compatible fields for harness, engine, provider, endpoint alias, role, model and effort, operation, ticket, round, attempt and external usage identity. Capture elapsed time, input/output and cached or reasoning token counts when reported. State whether counts overlap; never add a subset twice.
- [ ] Record confirmed local-only inference as zero Kiro credits and no hosted API charge, not zero computational cost. Preserve unknown duration, tokens or energy costs as unknown. A local client talking to a hosted endpoint is not local inference. Do not infer credits or dollars from tokens, worker counts or elapsed time.
- [ ] Track actual API charges by currency separately from Kiro credits. Keep missing applicable charges unknown and distinguish not applicable. Show coverage per unit, not a misleading complete total because local attempts have zero Kiro charges. Preserve historical unknowns and avoid rewriting old rows.
- [ ] Keep per-run locking, idempotent attempt revisions, inclusive parent billing and independent paid retries. Reconcile interrupted submissions, failed calls, provider mismatches and late charges without double counting. Prevent collisions across runs or providers. Keep charges for unsuccessful work visible.
- [ ] Show totals by ticket, role, provider and operation, including implementation, review and repairs. Report costs per merged ticket with a documented denominator and outstanding/unattributed usage separately. Do not treat merged status as evidence that all costs are known.
- [ ] Preserve current `BudgetCredits` thresholds and pause behavior. Keep any optional API budget separate by currency. Never convert between units, clear an existing hold through a model switch or allow a warning to weaken a gate. Preserve legacy report fields for existing consumers.

## Verification

Run [07](07-compatibility-baseline.md#verification) Kiro smoke and recovery cases and extend `Metrics.Tests.ps1` with mixed historical/new rows. Example: a local implementation, a four-credit Kiro review with an included child, a one-credit retry and a USD 0.25 Pi review yield five Kiro credits and USD 0.25, not a combined amount. Verify the five-credit hold, unknown-to-known reconciliation, duplicate events, parallel writers, two independent runs and local-only reporting on Windows and macOS.
