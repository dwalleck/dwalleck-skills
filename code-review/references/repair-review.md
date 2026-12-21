# Repair review, one independent bounded reviewer

`/code-review repair --base <last-reviewed-sha> --findings <report-path> <repaired-sha>`

This mode checks one batch of repairs against a prior report. It does not run the normal finder ensemble, sweep, cap, or
PR-comment flow. Use one fresh read-only reviewer, never the implementer or an inline self-check. If an independent route
is unavailable, stop and report that the repair gate is unproven.

## Pin the assignment

1. Require full base and repaired-head commit IDs, the previous completed report, and an explicit list of repair IDs.
   Stable IDs such as `max-1:C3` identify the original findings. Carry open IDs forward and retain dispositions for
   deferred items.
2. Verify the report identifies its reviewed head, original findings, requested repairs, and focused evidence. Confirm
   `git merge-base --is-ancestor <base> <head>` and that a clean checkout matches the repaired head. Record both SHAs and
   the repair patch hash in a short bounded context artifact. That artifact contains only the absolute repository/source
   tree, base/head, diff or repair-patch path, patch hash, finding IDs, ticket/spec/rules/impact/evidence paths, scope and
   the one escalation condition. Keep the full rules file, run ledger and transient handoff out of finder prompts. A
   missing report, missing IDs, empty patch, or mismatched checkout cannot prove a fix.
3. Escalate to a full review only when (a) the repair touches files outside the file set of the previously reviewed
   diff, (b) it adds a new public seam (a new exported function, command or public API), or (c) the base was rewritten
   or integration changed beneath the review. Root records which condition applied. An escalated full review reviews the
   diff as a whole; the bounded reviewer still checks the repair IDs, and angle finders are not told to re-verify
   repairs.

## Launch

For routed Pi v2 use [the prepared Durable launch](../../implement-spec/HARNESSES.md#dispatch-and-reconcile) instead of the Kiro launch below. One fresh read-only reviewer returns the v2 binding, checks and new findings through `report`; root persists the artifact. For standalone Pi use [Pi repair only](pi-route.md#repair-only). Do not switch engines or reuse the writer as reviewer.

On the workflow route, launch the `code-review-repair` recipe with the inputs `skill_dir`, `run_dir`, `repo_dir` and
`assignment_path`, plus the absolute `context_path` receipt. `assignment.md` lists the prior report, the pinned repair diff,
rules, requirements, evidence, the exact IDs, base and head, and the patch hash. The context is deliberately short and does
not copy the orchestration rules, run ledger or transient handoff. repo-toolkit's `Prepare-Review` writes the run folder
and prints the call; for an escalated repair it prepares the full review and this run together and prints both calls.

## Reviewer assignment and result

Give the reviewer absolute paths for the prior report, the pinned repair diff, project rules, applicable requirements,
and focused evidence. Include the exact ID list and this brief:

> For each assigned ID, trace the original failure through the fix. Check the relevant assertions, focused results, and
> negative control. Cite evidence for `RESOLVED`, `OPEN`, or `UNCERTAIN`. Inspect the entire delta for regressions,
> deleted assertions, unintended caller effects, and shared decisions. Do not add cleanup or edit files. If inputs are
> inaccessible or the change exceeds this assignment, stop and explain why.

Return one object per assignment, for example:

```json
{
  "checks": [{"id":"max-1:C3","verdict":"RESOLVED","evidence":"Example.cs:42 rejects missing input; the focused negative case passes after the fix."}],
  "regressionEvidence":"Checked the changed guard and both callers; valid empty input still takes the original path.",
  "findings": []
}
```

## V2 assignments

When the assignment says `V2`, read `repair-v2.json` beside it. Copy its `binding` object unchanged to the result alongside `checks`, `regressionEvidence` and `findings`. Use the exact case-sensitive IDs, including the round and axis. Read each original finding report listed in the assignment. Check focused evidence and return a nonempty `negativeControlEvidence` string describing the negative control and its observed result, or why no control applies. Only a demonstrated fix closes a blocker. Without proof, report `OPEN` or `UNCERTAIN`. User dispositions are handled outside this worker. New findings contain nonempty string `location`, `requirement`, `scenario`, `evidence`, `category` (correctness, acceptance, scope, risk or evidence) and `verdict` (CONFIRMED or PLAUSIBLE). The exporter assigns IDs. Escalated v2 coverage comes from a separately prepared specification profile, never an automatic finder audit.

## Reconcile

Require exactly one evidenced verdict per assigned ID, explicit regression evidence, and a findings array, including `[]`
when clean. Reject partial, duplicate, unknown, or stale results. Archive the prior report and append the new pins,
reviewer receipt, checks, and any newly numbered findings. A complete response is not approval: unresolved IDs,
regressions, or uncertainty remain blocking until resolved or independently adjudicated.
