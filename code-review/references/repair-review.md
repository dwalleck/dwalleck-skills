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
   the repair patch hash. A missing report, missing IDs, empty patch, or mismatched checkout cannot prove a fix.
3. Escalate to a full review when the base was rewritten, integration changed beneath the review, the repair changes
   scope or architecture, or the earlier coverage no longer applies. Reconstruct missing coverage first.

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

## Reconcile

Require exactly one evidenced verdict per assigned ID, explicit regression evidence, and a findings array, including `[]`
when clean. Reject partial, duplicate, unknown, or stale results. Archive the prior report and append the new pins,
reviewer receipt, checks, and any newly numbered findings. A complete response is not approval: unresolved IDs,
regressions, or uncertainty remain blocking until resolved or independently adjudicated.
