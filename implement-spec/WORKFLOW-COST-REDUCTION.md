# Lower-cost implement-spec workflow

This note records options for reducing token and credit use in long implement-spec runs without removing focused validation or the final integration check.

## Why the current workflow is expensive

The default review route is intentionally broad:

- Multiple finder agents inspect the same diff from different angles.
- A verifier independently checks the pooled candidates.
- A report step aggregates the results.
- Repair findings can trigger another bounded review or an escalated full review.
- A foundation-wave review and a final integration review can both inspect overlapping code.

The expensive part is the number of model contexts, not whether the finder agents run at the same time. Running eight finders serially would take longer but would cost approximately the same.

In one Payments run, a high cross-ticket review used about 216 credits. The associated fix and repair rounds brought that review lane to more than 450 credits before its final repair review.

## Options

### Serial implementation

Run one ticket at a time instead of launching independent implementers in parallel.

This removes:

- Parallel worktree setup and cleanup.
- Shared live-site lock contention.
- Pause and resume coordination between implementers.
- Some integration-tip and merge-conflict handling.

It does not remove the implementation work or the need to test each ticket. Serial execution alone does not make the review pipeline cheap.

### Single-pass review

Use one reviewer with a bounded prompt that covers:

1. The ticket specification and acceptance criteria.
2. Caller-visible correctness and removed behavior.
3. Cross-file effects and compatibility risks.
4. Relevant repository standards.

The reviewer writes one report. Do not start eight finder agents or an independent verifier for ordinary tickets.

This is the lowest-cost option. It has less independent coverage, so focused tests and a final integration review remain important.

### Two-axis review

Use Matt Pocock's two-axis code-review skill when a separate standards and specification review is useful:

<https://raw.githubusercontent.com/mattpocock/skills/refs/heads/main/skills/engineering/code-review/SKILL.md>

The skill runs two fresh reviewers:

- **Standards:** documented repository standards and labelled code-smell heuristics.
- **Spec:** missing, partial, extra or incorrect behavior relative to the originating specification.

This replaces the larger finder and verifier graph with two review contexts. It is a useful middle ground, but it does not produce the `Gate:` files consumed by `Merge-Ticket` and does not implement the current bounded-repair protocol. A run using it must define how findings block or permit a merge.

### Remove the separate foundation-wave review

A lower-cost run can fold cross-ticket seam checking into the final integration review instead of running a separate review after the foundation wave.

This avoids a second broad review of code that will later appear in the final integration diff. The trade-off is that dependent tickets begin before the foundation seams receive their dedicated review.

If this option is used, the final review must explicitly cover:

- Shared harnesses and scripts.
- Capture and replay boundaries.
- Test fixtures and configuration.
- Duplicate helpers and conflicting assumptions between tickets.

This is a run-policy change. It should be recorded in the rules file before dispatching the next wave.

### Review at milestones

Instead of a full review and repair cycle for every small ticket:

- Run a focused review for each high-risk behavioral ticket.
- Group small, sequential migration hops into one review at a milestone.
- Run one final integration review over the complete migration diff.
- Re-review only when a fix changes the reviewed file set, adds a public seam, or changes the review base.

A review should not repeat merely because a documentation-only or excluded-file change occurred.

### Focused validation and batched live evidence

Keep validation, but avoid repeating expensive setup:

- Run only the tests affected by the current ticket during development.
- Hold the build lock while running a batch of related focused tests.
- Run live scenarios in one planned session where the acceptance criteria allow it.
- Avoid repeating common health, privilege and headroom phases for every exploratory probe.
- Run the full check at migration milestones and at the final candidate, rather than after every small merge.

The exact full-check schedule must follow the run's acceptance criteria and rules file.

### Use a lower-cost model for routine work

Reserve the strongest model for:

- Ambiguous user decisions.
- Difficult production failures.
- The final integration review.

Use the selected lower-cost model for routine implementation, focused test work and ordinary reviews. The run's model decision must be changed in the rules file before launching workers. Do not silently override a recorded model decision.

### Reduce bookkeeping overhead

Keep the ledger durable but concise:

- Record the current state, exact pins, workflow ID, open findings and next step.
- Put historical detail in dated notes or handoff files.
- Do not repeat the entire accumulated history in every prompt.
- Make toolkit status commands print a concise result instead of echoing a multi-thousand-character ledger row.
- Point agents to the ledger and handoff instead of copying their contents into prompts.

This saves root-session context without weakening the run's recovery state.

## Recommended budget modes

| Mode | Implementation | Review | Validation | Relative cost |
|---|---|---|---|---|
| Current | Parallel workers | Multi-angle finders, verifier, repairs, foundation and final reviews | Full gates and live evidence | Highest |
| Balanced | Serial workers | Two-axis Standards and Spec review per ticket or milestone, one final review | Focused checks plus milestone full checks | Medium |
| Strict budget | Serial workers | One single-pass review per ticket, one final integration review, targeted re-review only when needed | Focused checks, one pre-migration full check and one final full check | Lowest |

The strict-budget mode is the recommended default when credit usage is the primary constraint. The balanced mode is safer when the change is behavior-heavy or touches security boundaries.

## Safety that should remain in every mode

Lower cost should not remove these controls:

- Exact base, head and source-tree pins.
- A change-impact note before editing.
- Focused tests tied to the committed candidate.
- No live run without the shared resource lock.
- No secrets in committed files, command lines or browser environments.
- One independent final integration review.
- One final full check on the candidate that will be merged.
- Immutable evidence tied to the exact source tree.

## Adoption checklist

Before switching an existing run to a lower-cost mode:

1. Record a numbered user decision in the run ledger.
2. Bump the rules-file version and describe the changed review and model policy.
3. Finish or explicitly close any review already in flight. Do not discard paid review work.
4. Choose the review mode and model for the remaining tickets.
5. Define which findings block a merge and how the reviewer records them.
6. Start the new policy at the next ticket boundary, not in the middle of a repair round.
7. Preserve the final full check and final evidence gate.
