# Kiro migration prompt for two tickets stuck in review

Paste this into the Kiro root session on the machine running the workflow. If you know the two ticket IDs, include them. The first step is read-only. See [migration and rollback](README.md#existing-runs-migration-and-rollback).

```text
Move the two tickets stuck in repeated review/repair cycles to the risk-based
v2 flow. Keep Kiro, our current model, budget, tracker and integration branch.
Preserve both implementations. Do not start another review or repair to finish
an old cycle. This is not permission to merge, waive findings or spend credits.

Use dwalleck/dwalleck-skills at fc192d8cff0cd034177801250f0cf6fce2aa00f1.
Read implement-spec/README.md (Existing runs, migration and rollback),
RULES-BASE.md, PAUSE-RESUME.md and HARNESSES.md in implement-spec/, plus
repo-toolkit/scripts/README.md. Compare them with the run's pinned rules.

1. Inspect only. Hold new dispatch. Identify the two tickets from the ledger,
   tracker and handoffs. Ask me if ambiguous. Inspect unfinished workflow IDs
   with inspect_workflow. Reconcile missing IDs before assuming a job stopped.
   For each ticket show the worktree, branch, base, HEAD, dirty paths, owner,
   claims, leases, latest review and repair attempts, costs and reason the
   cycle repeats. Separate unresolved findings from already verified fixes.
   If already on v2, propose reassessment under its existing repair limits,
   not a reset of the attempt count.

2. Propose a numbered decision naming both tickets, the attempts to close,
   the new rules version, review profiles and rationale, model, remaining
   budget and the first unmet gate for each ticket. Map every outstanding
   finding ID to its original report, required proof and next action. Show
   what can be reused and what requires fresh review. Explain any blocker.
   Stop and wait for my explicit approval before making changes.

3. After approval, follow the planned pause procedure. Verify workers have
   stopped writing, shared edits are restored and leases are reconciled.
   Preserve the worktrees, uncommitted changes, claims and handoffs. Archive
   rules, config, skill paths, workflow IDs, review artifacts and costs by
   attempt. Keep unknown charges unknown and avoid double counting.
   Explicitly close only the approved old attempts, not the tickets or their
   findings. Closing an attempt is not a passing verdict. Never move a live
   repair between policies. If safe closure or a clean boundary cannot be
   established under the pinned rules, stop and report exactly what remains.

4. At that boundary, record the decision and pin the new flow for the next
   work on these same ticket IDs. Keep unrelated work on its original route.
   Stage implement-spec, repo-toolkit, spec-review, code-review and tdd as
   siblings at the pinned revision, preserving local customizations and old
   installations at their original paths. Use the v2 rules template in a
   new versioned run copy, retaining project rules. Set a fresh private
   Review.PolicyRoot in the trusted run-specific base config. Keep the
   existing Kiro single-model path; no Pi setup or harness switch.
   Verify the config and tools offline for root and workers before dispatch.

5. Prepare the restart from each existing implementation, not from scratch.
   Classify the full committed range against the integration base. Keep
   unfinished edits with their owner. Carry forward all unresolved obligations
   as explicit merge blockers. Never mix old and new rounds, count incompatible
   evidence as v2 approval, or repeat valid work unnecessarily. If the new
   gate cannot enforce an obligation, keep that ticket paused and ask me.
   Use fresh pinned v2 coverage where required. Respect repair limits: stop
   for reassessment rather than starting another unbounded cycle.

Leave the run paused. Give me a copyable prompt for a fresh Kiro root session
with the exact skill, config, rules, ledger, handoff and worktree paths, both
ticket IDs, budget holds and next action per ticket. Include how to resume
without duplicate dispatch and where to find the rollback snapshot.
```
