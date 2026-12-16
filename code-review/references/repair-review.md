# Repair review — one independent reviewer

`/skill:code-review repair --base <last-reviewed-sha> --findings <report-path> <repaired-sha>`

This checks a batch of fixes, not the whole ticket. Use one fresh read-only reviewer, never the implementer, a prior writer's session or an inline self-check. No finder ensemble, per-candidate votes, gap sweep, cap or PR posting. Require authorization and a supported independent route. Report a blocker if either is missing.

## Root: pin the assignment

1. Require two local commit IDs, the previous completed report and an explicit list of repair IDs. The report (or its attached index) identifies its reviewed head, the original findings, the repairs requested and the supporting tests. Use stable IDs such as `max-1:C3`; carry open IDs forward. Exclude deferred items but retain their dispositions. For a failure found during verification, attach its failing evidence and assign it an ID before dispatch.
2. Verify the report covers the base, `git merge-base --is-ancestor <base> <head>` succeeds, and the clean checkout matches the repaired head. Use the pinned branch diff from [Phase 0](../SKILL.md#phase-0--gather-the-diff), with no path filter. Save both SHAs and patch hash. A missing report, no repair IDs, an empty patch or mismatched pins cannot prove a fix.
3. If the base was rewritten, integration changed beneath the review, the repair introduces a new architectural decision or materially changes scope, return to root for a full review of the affected area against the current integration base. Reconstruct missing coverage before relying on earlier results.

## Assignment and result

Give the reviewer absolute paths for the earlier report, full repair delta, project rules, applicable requirements and focused check evidence. Include the exact ID list and this brief:

> For each assigned ID, trace the original failure or cost through the fix. Check the relevant assertions, focused results and any required negative control. Cite the location and evidence for `RESOLVED`, `OPEN` or `UNCERTAIN`. Inspect the entire delta for regressions, including deleted assertions and unintended effects on callers. Where the fix changes a shared decision, check a contrasting case that would expose a fix tailored only to the reported example. Use existing tests or trace the path in code. Read unchanged code only for context. Report what you checked even when no regression is found. No new cleanup pass. If the change exceeds this assignment or needed inputs are inaccessible, stop and explain why. Do not edit files, launch workers or update the tracker.

Return one object, for example:

```json
{
  "checks": [{"id":"max-1:C3","verdict":"RESOLVED","evidence":"Example.cs:42 rejects missing input; the new negative case failed before the fix and passes now."}],
  "regressionEvidence":"Checked the changed guard and both callers; valid empty input still takes the original path.",
  "findings": []
}
```

For each new regression supply `file`, positive `line`, `summary`, `failure_scenario` and `category`. On Pi use the [Pi repair route](pi-route.md#repair-only). On a host with direct independent delegation, send this single assignment through its authorized tool (Kiro: `invoke_sub_agent`), not a multi-angle workflow. If unsupported, stop before dispatch.

## Root: reconcile

Require exactly one evidenced verdict per assigned ID, explicit regression evidence and a findings array, including `[]` when clean. Reject partial, duplicate, unknown or stale results. Archive the prior report and append the new pins, reviewer receipt, checks and any newly numbered findings to the evidence chain. Report new issues as reviewer observations, not independently confirmed votes. A complete response is not approval: return unresolved IDs, regressions and uncertainty to the caller for disposition. Only evidenced resolutions count. A potential blocker holds the gate until resolved or independently adjudicated.
