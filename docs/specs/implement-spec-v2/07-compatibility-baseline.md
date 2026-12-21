# 07 — Reconcile branches and freeze compatibility fixtures

**Blocked by:** [06](06-rollout.md). · [Spec and hard requirements](README.md#hard-requirements-for-0713)

As a Kiro operator, I need Pi support added without changing what my installed commands, active runs or archived evidence mean.

## Implementation checkpoint

The operator approved published `998b58a` plus `424f860`, `9909ded` and `dba2603`, excluding `62564db`. Merge base `254e96b`, feature `291925d`, local main `dba2603`, approved replay `1760bcd`. Reconciled on `integration/pi-kiro` in a separate worktree. Original branches and unpublished research untouched.

- Kept feature v2 policy, Kiro preparation, gates, notices, legacy repair and standalone routes; restored main's Pi engine, model pinning, navigation and conditional efficiency. Kept v2 prompts, glossary and diagram. Early final review is opt-in and cannot count on changed pins. Kept main's impact guidance and the original bounded repair and verification rules.
- Combined toolkit neutral config discovery, publishing, cross-host execution, workflow evidence and mutation comparisons with feature ledger/merge logic. Retained wildcard and root-relative denials, deduplicated helpers and tests, restored portable test shells. Fixed a Windows handle leak on rejected workflow logs and rejected drive-qualified seed and mutation paths on both hosts.
- [Compatibility commands and provenance](../../../tests/compatibility/README.md). Baseline Windows 269/269, macOS 51 focused cases, Pi 7/7. Cross-version fixture passed on both platforms with original provider paths. Candidate macOS 281/281. Windows first run exposed the workflow log lock, reproduced separately; after repair 280/281 parallel including the fixed case, process-tree timeout passed alone. Provider 6/6 on Windows and Node 7/7 plus recipes on macOS. Synthetic fixtures, no live launches. Recheck after adapter integration; no claim of live parity.

## Deliverable

Reconcile the Pi implementation on `main` with the shipped v2 branch in an isolated integration worktree. Capture repeatable before/after compatibility cases **before** resolving conflicts. Preserve the existing Kiro implementation as the reference, not a hand-written approximation of its behavior.

## Acceptance criteria

- [ ] Record the merge base, feature tip, local `main` and `origin/main` SHAs and compare histories. Local `main` was ahead of the remote at planning time. Identify unpublished work and obtain approval for the source range before incorporating it. Do not reset branches, publish unrelated commits or disturb active worktrees.
- [ ] Inventory overlapping `implement-spec`, `code-review`, `repo-toolkit`, `tdd` and test changes. Record which behavior wins each conflict. Preserve v2 risk selection and gates, newer verification windows, per-attempt archives, leases and project-specific tooling. Do not restore mandatory comprehensive reviews.
- [ ] Retain `implement-spec/PI.md`, `code-review/references/pi-route.md`, `code-review/scripts/pi-durable.js` and `tests/code-review/pi-durable.test.mjs` from the approved source, including recovery and read-only roles. Keep incomplete Pi v2 execution unavailable rather than advertising a working route.
- [ ] Build fixtures with the pre-change tools for legacy level review and repair, v2 exemption, partial dual review, completed rounds, gate replay, ledger and metrics. Keep old producers separate from new readers. Use temporary paths for machine-bound receipts; do not rewrite signed or hashed inputs to make them pass.
- [ ] Document a reproducible compatibility command list and fixture provenance. Record baseline failures separately; unexplained changes to outcomes, launch inputs, CLI contracts or evidence identity block completion.

## Verification

Run the following cases before and after reconciliation. Give later tickets stable names or filters to rerun affected cases. Run the Kiro-only smoke case on **every** ticket, with no Pi runtime, Node-based Pi worker, Splash or local model installed in the test environment.

| Case | Required result |
| --- | --- |
| Kiro-only smoke | Existing CLI help, unmodified config, preparation and asset installation yield the same Kiro launch contract; standalone `code-review` keeps its defaults. No actual launch. |
| Legacy | Original v1 level and repair artifacts resume and merge under their original rules; no `PolicyRoot` required. |
| V2 | Old receipts, missing-axis resume, exemption and repair replay behave as before; stale pins, missing axes, failed verification and v1 substitutions still block. |
| Recovery and costs | Reopen an old ledger, workflow ID, hold and partial metrics stream; retain evidence and avoid duplicate submission or billing. |
| Pi baseline | Existing Pi durable tests and standalone review routes pass without Kiro; unsupported v2 operations fail before claiming work. |

Use `repo-toolkit/scripts/tests/Run-SelfTests.ps1` on Windows 11 via Parallels, portable groups on macOS, `spec-review/tests/Test-Provider.ps1`, `code-review/scripts/build-recipes.py --check` and the reconciled Node tests. Record host prerequisites and exact rerun commands. No live provider calls.
