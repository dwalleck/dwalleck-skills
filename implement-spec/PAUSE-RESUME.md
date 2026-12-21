# Pausing and resuming a run

For explicitly routed runs, first reconcile the [pinned execution journal](HARNESSES.md#dispatch-and-reconcile). Preserve the config digest, harness, engine, runtime home, role targets, request paths, receipt IDs, attempt revisions and observed usage. On Pi replace Kiro-only instructions (`run_workflow`, `inspect_workflow`, hooks, registration, sign-in and session IDs) with [Pi hold and resume](PI.md#hold-and-resume). Never put Pi receipts in the Kiro workflow column.

## Checkpoint

Root keeps these pointers current in `ledger.md` via `Update-Ledger` throughout the run, including before and after dispatch. Keep immutable evidence and decision files separate from the editable ledger and handoffs.

| State | Record enough to reconstruct |
| --- | --- |
| Authority | Run, tracker lookup, authorized scope, integration branch/base/tip, rules version and snapshot, model, original route, trusted config and policy root, numbered decisions and pending questions. |
| Work | Frontier, claims, foundation holds and release decisions, ticket and host handoffs, worktrees, branches, HEAD/tree, unfinished paths, leases, holders and verification reservation (owner, checkout, revision, purpose, expiry). |
| Review | Per checkpoint: expected and reconciled minimum, reason, policy and input snapshots, assignment and attempt directories, required/assigned/completed axes and result digests, exemption receipts, ordered gate and report paths/digests, actions, open IDs, failed repair count, escalation and follow-up. |
| Proof | Focused and negative controls, mutations and restore journals, native and joint acceptance, full-check verdict, revision, archive manifest and hash, next unmet gate. |
| Runtime and cost | Attempt ID, workflow ID only from `run_workflow`, current step session, observed status, billing parent, latest metric revision, `metrics.jsonl`, `cost.json` or no budget, unknown charges, warnings and any dispatch hold. |

## Pause

1. Hold new dispatch. Ask every active worker for a safe point: no launch, build or test in flight, temporary shared edits restored byte for byte, leases and devices released and handoff dated after the last gate. Wait for confirmation. List unfinished edits as uncommitted work. A crash is not confirmation.
2. Secure each checkout before releasing its reservation. Preserve completed and partial results even on failed workflows. Reconcile metrics and show the pause summary, then `Export-RunReport` per SKILL.md **Cost checkpoints**.
3. Update the checkpoint and write a top-level handoff beside the ledger pointing to active handoffs, pending decisions, budget state and safe resumption order. Only then is the pause complete. For sign-in expiry the user signs out of the AWS access portal and runs `Invoke-KiroSignIn.ps1` while no step runs.

## Resume

1. Read the top-level handoff if available, ledger, pinned rules, policies, decisions, latest metrics and each active handoff. Register a new root session with `Register-Run -LedgerPath <ledger> -Session <session id>`. Preserve the original review route and model, not current defaults. After compaction, read the `Get-StateCard` files and reconcile this checkpoint in the same session; do not restart healthy work.
2. Inspect every workflow ID from unfinished or unresolved rows with `inspect_workflow` before dispatch, including unknown, failed and paused states. Exclude IDs recorded only on completed historical rows. Reattach to running work and refresh session IDs. If a launch may have succeeded without a recorded ID, reconcile with runtime history or stop for help. Never infer failure from silence or rely on automatic continuation.
3. Compare tracker claims, integration and candidate pins, dirty paths, actual resources, mutation restoration, review rounds, verification and acceptance evidence to the checkpoint. Recompute the frontier from the pinned tracker, preserving foundation holds. Reuse existing claims. On conflicting facts show both values to the user and stop affected work. Reconfirm or renew a reservation before verification or merge. Completed verdicts, including failures, stand only on their recorded pins.
4. Reconcile `Add-RunMetric` by attempt ID. Resume the same billed attempt under the same ID; use a higher revision with the complete snapshot for late charges or status. Keep unknown charges unknown. Show `Get-RunSummary -RunDir <run dir>` and honor existing holds before **any** paid dispatch. A new paid retry needs a new ID. A budget decision never authorizes a missing review.
5. Continue from the first unmet gate. Reuse valid exports, exemptions and passing proof. For a stopped v2 specification workflow, `Prepare-Review -ResumeRunDir <latest attempt>` validates retained axes and prepares only missing or explicitly incomplete ones. Follow an existing `next-attempt.txt` rather than forking a second retry. If complete, export without launching. If a retry is needed, record the new directory, preserve retained artifacts, then apply the normal launch checks. Do not send exemptions or bounded repairs through specification retry. Reconcile those against their own receipt and exact open IDs. Stale or malformed evidence requires root reassessment, never silent replacement. Use fresh steps only for confirmed stopped work that still needs execution.

## Resume after an unplanned stop

Hold launches and start Resume steps 1–2 even without a top-level handoff. Rebuild missing checkpoint facts from the ledger, active handoffs, attempt directories and each worktree's Git HEAD, tree and status. Preserve unfinished paths for their original owner. Check for in-progress merges, live processes, expired leases and mutation restore journals before reclaiming anything. Follow the rules' **Mutations** recovery before new checks. Record recovered facts with `Update-Ledger -AppendNote`. If sign-in expired, follow SKILL.md **Sign-in expiry** at a safe point. Continue Resume steps 3–5.
