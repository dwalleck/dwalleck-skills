# 09 — Run focused specification reviews in Pi

**Blocked by:** [08](08-harness-routing.md). · [Spec and hard requirements](README.md#hard-requirements-for-0713)

As a Pi coordinator, I need the same focused independent coverage as Kiro without paying for or executing a comprehensive finder graph.

## Implementation checkpoint

`spec-review/scripts/pi-durable.js` and `PiReview.ps1` now prepare fresh read-only axis jobs, retain partial results and require matching coordinator receipts at replay. `Test-PiReviewProfiles` and `Test-PiReviewRecovery` pass without either Kiro asset directory on macOS. The mock Durable test checks acknowledgment-only output and missing coverage. The reciprocal Kiro-only snapshot passed 28 help, preparation and routing checks without Pi scripts. Live execution remains in 13.

## Deliverable

Add a Pi launch and result adapter to `spec-review`. Reuse `scripts/Contract.ps1`, `references/axes.md`, `references/worker.md` and the existing Pi read-only execution conventions. Keep one set of axis definitions and one export/gate path. Update the skill, preparation help and recovery instructions.

## Acceptance criteria

- [ ] Match the following assignment counts and exact axis names on a fresh candidate. Do not translate profiles into standalone review levels.

| Profile | Independent Pi assignments |
| --- | --- |
| `none` | Zero; validate the exemption receipt only |
| `ticket` | `ticket` |
| `sensitive` | `ticket` and `correctness` |
| `foundation` | `foundation` with downstream inputs |
| `integration` | `spec` and `standards` with full integration inputs |

- [ ] Dispatch fresh read-only contexts, never the writer or its continuation. Supply absolute pinned patch, spec, rules, decision and scope inputs. Keep dual reviewers independent and run them in parallel when resources permit. Prevent edits, tracker mutations and unrestricted tool activation. Missing access is incomplete coverage.
- [ ] Collect structured results in coordinator-owned per-attempt storage outside the checkout. Bind each response to the assigned worker, axis and exact pins. Reject malformed, duplicate, misattributed, stale or incomplete results, including a successful process returning only an acknowledgment. Never manufacture a clean result.
- [ ] Feed valid results through the existing `Export-ReviewFindings`, `Test-ReviewGate` and `Merge-Ticket` checks. Preserve stable finding IDs, decision handling, advisory backlog, mixed final coverage and separate verification requirements. Do not accept evidence from a different run or harness simply because its schema matches.
- [ ] On interruption retain valid completed results with matching digests and provenance. Reconcile pending workers first, dispatch only missing axes, and record new attempts. Refuse changed inputs or candidate pins; require fresh coverage rather than editing old receipts.

## Verification

Exercise all profiles with fixture responders and real temporary Git histories, including a clean result, seeded blocker, advisory only, inaccessible input, worker failure and partial dual resume. Compare normalized obligations and gate decisions against equivalent Kiro fixtures, not prose or provider IDs. Run [07](07-compatibility-baseline.md#verification) Kiro smoke and v2 cases, both provider contract suites and Pi adapter tests. Reserve live trials for [13](13-cross-harness-rollout.md).
