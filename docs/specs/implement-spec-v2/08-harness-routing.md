# 08 — Route work by harness

**Blocked by:** [07](07-compatibility-baseline.md). · [Spec and hard requirements](README.md#hard-requirements-for-0713)

As root, I need to choose a supported execution route once, without duplicating the rules that determine what must be reviewed.

## Implementation checkpoint

`ExecutionRoute.ps1` and [the operator contract](../../../implement-spec/HARNESSES.md) implement opt-in `ExecutionSha256`, preflight, request pins and journal events. `Test-ExecutionPreflight` and `Test-ExecutionRecovery` exercise capabilities, engine mismatch, changed config/assignment, pending, unknown, duplicate and terminal events. Original Kiro help and preparation 22/22 on macOS. Singular Pi remains standalone only. Live authorization and recovery checks remain in 13.

## Deliverable

Separate policy and pinned assignment preparation from execution in `implement-spec`, `repo-toolkit/scripts/SpecRouting.ps1`, `ipe.psm1` and provider launch helpers. Use a shared router with Kiro and Pi adapters. Define the interface used by [09](09-pi-spec-review.md), [10](10-pi-repair-audit.md) and [11](11-role-models.md) with sample requests, responses and failure cases.

## Acceptance criteria

- [ ] Preserve existing Kiro entry points and defaults. For new Pi runs explicitly select Pi or resolve it from an unambiguous Pi entry point. Reject conflicting selections. Pin harness, Pi engine, state location, run scope and authorized roles before claiming work. Resume from the recorded selection, not whatever tools happen to be installed.
- [ ] Preflight required skills, authorized delegation, reviewer independence, launch capabilities and recovery storage. Distinguish durable `subagents` from singular `subagent`; document capability differences and refuse unsupported combinations. Never change engines to recover from failure. No claims or paid calls during preflight.
- [ ] Define a versioned execution record covering run, ticket, operation, role, profile/axis, assignment digest, immutable candidate and input pins, attempt, provider/model/effort, request ID, external receipt, state and artifact references. Keep execution metadata separate from trusted policy. Preserve legacy receipts and Kiro ID validation; never pass Pi IDs as Kiro workflow IDs.
- [ ] Share policy resolution, full-range classification, worker briefs and evidence validation. Only the Kiro route installs or verifies Kiro assets. Only Pi resolves Pi runtime tools. Validate assets relevant to each route and retain their immutable identity. `none` emits a receipt and no worker launch on either route.
- [ ] Route implementation, repair writing, review and merger assignments without giving a worker root authority. Preserve isolated worktrees, leases, single-writer ownership and independent read-only reviewers. Mark unfinished operations unavailable until their adapters pass tests.
- [ ] Support pending submission, running, waiting for a decision, completed, failed, cancelled and unknown outcomes. Save request identity before dispatch. Reconcile ambiguous submissions and actual artifacts before retry. A runtime success is not evidence of review or authorization to merge.

## Verification

Use fake launchers and disposable repos. Cover both harnesses installed, each installed alone, conflicting settings, unavailable engine, lost receipt, interrupted submission, duplicate completion and resume under a changed environment. Assert exact launch counts, no fallback and no claim on failed preflight. Run [07](07-compatibility-baseline.md#verification) Kiro smoke, legacy, v2 and recovery cases. Demonstrate that a Pi assignment can be prepared with an empty Kiro home without writing to it.
