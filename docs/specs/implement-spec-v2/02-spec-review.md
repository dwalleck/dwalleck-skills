# 02 — Run focused specification reviews

**Blocked by:** None. · [Spec](./README.md)

As root, I need one or two independent reviewers answering specific questions, without paying separate agents to discover context, verify every suggestion or format a report.

## Implementation checkpoint

Implemented in [spec-review](../../../spec-review/README.md). `pwsh -NoProfile -File spec-review/tests/Test-Provider.ps1` passed all six groups on macOS and Windows 11 via Parallels. Both workflows also passed the repository's offline recipe validator (one and two worker steps). No live Kiro launch, installation or paid review. Tickets 03 and 04 still own policy selection, resume reconciliation and merge authorization.

## Deliverable

Create `spec-review/` using the upstream engineering `code-review` skill's separate Spec and Standards perspectives. Preserve attribution in `THIRD_PARTY_NOTICES.md` as applicable. Provide role instructions, Kiro worker assets, single/dual workflow recipes and a documented, versioned machine-readable input/output contract with fixtures for tickets 03 and 04. Reuse existing recipe-generation conventions where useful. Leave the comprehensive audit skill intact.

| Profile | Independent axes | Required question |
| --- | --- | --- |
| `ticket` | Ticket | Are acceptance criteria, scope, existing caller behavior and relevant tests correct? |
| `sensitive` | Ticket + correctness | Also examine failure modes, compatibility, resource ownership and material risks independently. |
| `foundation` | Foundation | Can remaining dependent tickets use the shared contracts and lifecycle without workarounds? |
| `integration` | Whole spec + standards | Do all tickets compose and satisfy decisions and end-to-end requirements? Separately, which documented standards or design heuristics apply? |

## Acceptance criteria

- [x] Consume the supplied pinned diff, candidate identity and scoped paths to tickets, spec, decisions, impact note and evidence. Foundation receives downstream tickets; integration receives the full scope. No working-tree/untracked diff, repeated tracker discovery or full ledger ingestion. Missing required inputs produce an incomplete result, not a skipped pass.
- [x] Run exactly one fresh independent worker per required axis, in parallel for dual reviews. No implementer self-review, additional verifier or model reporter. Each writes only its own result artifact. Keep standards and spec results distinct.
- [x] Standards skip tooling-enforced rules, cite documented requirements and label Fowler smells as advisory judgment calls. Repository rules override heuristics. Ticket review does not solicit unrelated cleanup.
- [x] Each result binds schema, assignment/attempt, candidate and axis to explicit completion status and a findings array. `[]` is a completed clean result only with valid metadata. Actionable defects cite location, violated requirement or invariant, concrete failure scenario and evidence. Reviewers report facts, not merge permission.
- [x] Supply clean, defective, incomplete and mismatched fixtures, including a dual review with a spec defect and advisory smell. Validate recipe inputs, role counts, independent outputs and any generated assets offline. Document how to run one supplied assignment without the coordinator.
