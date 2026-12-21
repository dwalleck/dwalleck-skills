# Lower-cost implementation and review

Reduce recurring Kiro spend without losing concurrent spec execution, recovery, or deterministic merge checks. Make cost visible during real work, not through a separate paid baseline. The first deliverable is usable with the current workflow.

**Rollout:** All six tickets implemented. New runs use the [v2 rules template](../../../implement-spec/RULES-BASE.md#reviews). See [verification evidence](06-rollout.md#rollout-evidence) and [migration and rollback](../../../implement-spec/README.md#existing-runs-migration-and-rollback). Existing runs and standalone audit defaults are unchanged.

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

## Shared requirements

- Keep parallel worktrees, run-scoped ledgers, shared resource leases, tracker ownership, focused tests, candidate pins, mutation checks, verification windows, full checks, immutable evidence and recovery. No changes to merger ownership, model selection or validation frequency in this effort.
- Separate required review policy from evidence of completion. A narrower review can never satisfy a stronger requirement just because it found nothing. A valid exemption waives independent review only.
- Preserve existing standalone `code-review` levels and version 1 runs. Introduce v2 alongside them, then default **new** `implement-spec` runs to v2 once verified. Do not migrate in-flight rounds, discard paid work or silently relax repository policy.
- Use existing toolkit test conventions, temporary repositories, recorded/synthetic workflow outputs and negative controls. No paid baseline, shadow reviews or comprehensive audit by default. Report any untested live Kiro behavior explicitly.
- Each ticket is done when its acceptance criteria pass, relevant help/tests are updated and evidence is recorded. Record actual usage when available; worker counts are not credits.
