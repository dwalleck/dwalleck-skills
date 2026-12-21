# Lower-cost implementation and review

Reduce recurring Kiro spend without losing concurrent spec execution, recovery, or deterministic merge checks. Make cost visible during real work, not through a separate paid baseline. The first deliverable is usable with the current workflow.

**Rollout:** Tickets 01–06 implemented. Tickets 07–12 have an isolated implementation under test. [13](13-cross-harness-rollout.md) is in validation; Pi parity and deployment are not approved. New runs use the [v2 rules template](../../../implement-spec/RULES-BASE.md#reviews). See [verification evidence](06-rollout.md#rollout-evidence) and [migration and rollback](../../../implement-spec/README.md#existing-runs-migration-and-rollback). Existing runs and standalone audit defaults are unchanged.

## Local ticket index

| Ticket | Blocked by | Suggested independent review for this change |
| --- | --- | --- |
| [01 — Account for run costs and warn at checkpoints](01-cost-accounting.md) | None | None for reporting; review any change to dispatch enforcement |
| [02 — Run focused specification reviews](02-spec-review.md) | None | None; validate recipes and fixtures |
| [03 — Prepare and resume the required review](03-review-routing.md) | 02 | Ticket; elevate changes to authorization |
| [04 — Enforce results, exemptions and repairs](04-review-gates.md) | 03 | Sensitive |
| [05 — Adopt risk-based orchestration](05-orchestration.md) | 01, 04 | None for instructions; review enforcement changes |
| [06 — Verify rollout and document migration](06-rollout.md) | 05 | One targeted final review of enforcement, not a duplicate ticket review |

Start 01 first. 02 is independent if capacity permits. Coordinate edits to `repo-toolkit/scripts/ipe.psm1` and its tests; dependency independence does not grant concurrent ownership of a file. These are proposed review assignments, not permission to bypass current gates. Record any approved bootstrap policy before dispatch; never use an unfinished exemption mechanism to approve itself.

## Pi and Kiro compatibility — planned

One review policy, two execution harnesses. Keep Kiro usable on its own. Let Pi run a whole spec with local or cloud models without a Kiro installation. Harness selection controls **how** work runs; it never selects weaker coverage.

| Ticket | Blocked by | Suggested independent review |
| --- | --- | --- |
| [07 — Reconcile branches and freeze compatibility fixtures](07-compatibility-baseline.md) | 06 | Sensitive: integration and gate behavior |
| [08 — Route work by harness](08-harness-routing.md) | 07 | Sensitive: dispatch and recovery |
| [09 — Run focused specification reviews in Pi](09-pi-spec-review.md) | 08 | Sensitive: worker isolation and evidence |
| [10 — Adapt Pi repair and audit reviews](10-pi-repair-audit.md) | 09 | Sensitive: repair and audit replay |
| [11 — Select models and reasoning by role](11-role-models.md) | 08 | Ticket; sensitive for permission or dispatch changes |
| [12 — Account for local and cloud execution](12-provider-accounting.md) | 11 | Ticket; sensitive for budget enforcement |
| [13 — Validate both harnesses and document rollout](13-cross-harness-rollout.md) | 10, 12 | Final integration plus sensitive coverage of enforcement |

After 08, the review and model tracks can proceed independently with agreed receipt fields and exclusive ownership of overlapping files. Validate their combination in 13. The suggestions above do not override the current run policy.

### Hard requirements for 07–13

- **Backward compatibility is a release gate for every ticket.** Run the relevant [07 compatibility cases](07-compatibility-baseline.md#verification) before closing each ticket. No new dependency, repinning, policy rewrite or paid rerun for Kiro users. Preserve standalone commands, existing defaults, repository overrides, active workflows, v1 and v2 evidence, and legacy recovery under the original rules. Missing data in an old record is not permission to downgrade a new run.
- Preserve the safeguards below. Keep one coordinator, one pinned harness and one Pi engine per run. No Kiro-to-Pi orchestration, automatic fallback, automatic model escalation, or changes to claim, verification or merge authority. No in-flight migration. Missing required capabilities block the affected route, not the other harness.
- Use offline fixtures first. Live local validation requires a verified local endpoint and authorized delegation. Live Kiro or other paid calls require separate, explicit approval of scope and budget. These tickets grant neither permission. Record tests, failures, skipped coverage and actual usage in each ticket; never store credentials or private transcripts in the repo.

## Shared requirements for 01–06

- Keep parallel worktrees, run-scoped ledgers, shared resource leases, tracker ownership, focused tests, candidate pins, mutation checks, verification windows, full checks, immutable evidence and recovery. No changes to merger ownership, model selection or validation frequency in this effort.
- Separate required review policy from evidence of completion. A narrower review can never satisfy a stronger requirement just because it found nothing. A valid exemption waives independent review only.
- Preserve existing standalone `code-review` levels and version 1 runs. Introduce v2 alongside them, then default **new** `implement-spec` runs to v2 once verified. Do not migrate in-flight rounds, discard paid work or silently relax repository policy.
- Use existing toolkit test conventions, temporary repositories, recorded/synthetic workflow outputs and negative controls. No paid baseline, shadow reviews or comprehensive audit by default. Report any untested live Kiro behavior explicitly.
- Each ticket is done when its acceptance criteria pass, relevant help/tests are updated and evidence is recorded. Record actual usage when available; worker counts are not credits.
