# 06 — Verify the complete workflow and document migration

**Blocked by:** [05](05-orchestration.md). · [Spec](./README.md)

As the operator, I need to start new lower-cost runs and safely finish existing ones without buying a separate baseline or replaying reviews.

## Deliverable

Add end-to-end regression fixtures under `repo-toolkit/scripts/tests/`. Update `implement-spec/README.md`, `GLOSSARY.md`, `implement-spec.mmd`, `WORKFLOW-COST-REDUCTION.md`, toolkit help/README and review skill cross-references. Confirm attribution and installation instructions. Enable v2 for new `implement-spec` runs after verification, without changing standalone audit defaults.

## Rollout evidence

The single independent, read-only enforcement review initially blocked rollout. Its five findings and fixes, exercised in `repo-toolkit/scripts/tests/`:

| Finding | Correction and regression |
| --- | --- |
| v2 exports missing metric ticket | Export and replay `ticket` on every round. `Test-RolloutRepairMergeAndBilling` ingests real review and repair exports and merges. |
| Fast-forward could reread another candidate | Pass authorized SHAs, reject movement/rebase and merge by SHA. `Test-RolloutFastForwardMoved` and `Test-RolloutExemptMerge` cover refusal and success. |
| Mixed final could lose sensitive coverage | Require a separate policy flag, force both on protected paths and check both exact pins. `Test-RolloutMixedFinal` rejects missing and stale coverage. |
| No recovery after two failed repairs | Numbered reassessment reopens a repair window, not approval. `Test-V2GateRepairs` retains the failed rounds and requires resolution of the original ID. |
| Late promotions changed earlier obligations | Replay actions at `after_round`. `Test-RolloutLatePromotion` checks a later promotion and successful second repair. |

`Test-RolloutResumeBudgetIsolation` uses concurrent isolated directories, interrupted dual coverage, a single-axis retry, advisory-only acceptance, unknown credit warning, duplicate notification, reconciled totals and a per-run hold. `Test-SpecRouting*` and `Test-V2Gate*` cover exemptions, malformed/missing axes, stale evidence, failed checks, continuation, legacy receipt refusal, explicit audits, open findings and final checkpoints. These are offline fixtures with real temporary Git histories, synthetic worker output and simulated build records, not a live Kiro run or a measurement of savings.

### Checks before switching the template

- Windows 11 via Parallels: `pwsh -NoProfile -File repo-toolkit/scripts/tests/Run-SelfTests.ps1` — 263/269 in the parallel pass. All six failures passed individually with `-Sequential -Name`: `Test-UseDriveReturnsTheTreeWhenUseSubstIsOff` saw a concurrent mapping disappear, and five CLI conflict/continuation tests needed process-local `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`, `GIT_COMMITTER_NAME` and `GIT_COMMITTER_EMAIL` (VM `git var GIT_COMMITTER_IDENT` exited 128). No global config change. Final isolated reruns of `Test-StateCardHook*`, `Test-PrepareReview*`, `Test-Rollout*` and `Test-V2Gate*`: 34/34.
- macOS: same runner with `-Sequential -Name` for `Test-Rollout*`, `Test-V2Gate*`, `Test-PrepareReview*`, `Test-Help*`, `Test-Metrics*`, `Test-SpecRouting*`, `Test-ExportReview*` and `Test-StateCard*`: 58/58. The hook assertion now compares resolved paths after checking the literal Windows template; no hook changes.
- `pwsh -NoProfile -File spec-review/tests/Test-Provider.ps1`: six groups on each host. `python3 code-review/scripts/build-recipes.py --check`: three generated recipes and inline bundle passed. Applied its `validate` function with the `spec-review` skill and agent roots to both focused recipes: no errors. `git diff --check`, local Markdown link/anchor checks and byte comparison of the README Mermaid block with `implement-spec.mmd` passed.
- All five blockers were addressed and exercised; no second general review or paid baseline. The default change is limited to the new-run template. Existing runs, standalone commands and external installations are not migrated.

## Acceptance criteria

- [x] Document required sibling skills/assets, installation, run policy and overrides, cost data limitations, commands, exemption examples, escalation, recovery and rollback. Keep rendered and source workflow diagrams consistent. Clearly distinguish planned worker reductions from measured savings.
- [x] Demonstrate in temporary repositories: an exempt documentation ticket with zero reviewer launches; ordinary product work with one ticket reviewer, one batched repair and a passing merge; sensitive work with two axes and interrupted/resumed execution; final integration with two axes. Verify no implicit audit or advisory-only repair and no duplicate charges. Use fixtures, not paid shadow workflows.
- [x] Demonstrate refusal of a stale candidate, missing required result, unsafe exemption and unresolved finding. Confirm deterministic checks still fail closed. Run relevant toolkit regression suites and validate generated workflow assets. Record commands, results and any environment limitations, distinguishing fixture coverage from live Kiro verification.
- [x] Verify concurrent run summaries remain isolated and totals reconcile after resume. Show a compact example checkpoint including unknown costs and a budget warning. No new historical baseline or benchmarking phase.
- [x] Confirm existing legacy runs and explicit standalone audit commands still work. Migration is opt-in at a clean ticket boundary: finish or explicitly close in-flight reviews, preserve evidence and outstanding obligations, record the numbered decision and new policy version. Rollback is prospective, never retroactive approval of a failed gate.
- [x] Obtain one targeted final review of integration risks across policy selection, merge authorization, repair continuity and budget enforcement. Reuse ticket evidence; do not repeat general cleanup review. Address any blocking issues, rerun affected checks and record final evidence before switching the new-run default. If required verification is unavailable, document the blocker and leave the default unchanged.
