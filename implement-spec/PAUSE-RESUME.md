# Pausing and resuming a run

## Pause

1. Tell every running subagent to stop at its next **safe point**: no build, test or launch in flight; shared locks and devices released; temporary edits to shared code reverted byte for byte; its handoff dated after its last gate.
2. Wait for each subagent to confirm its safe point.
3. Leave unfinished work uncommitted and listed in its handoff, so every commit stays gated work.
4. Update the run ledger, then write a top-level handoff beside it: pointers to the ledger and to each active track's handoff, open user decisions, and the recommended resumption order.

The pause is complete when every subagent has confirmed its safe point and the ledger and top-level handoff are written.

At the safe point, record the exact integration tip, each candidate HEAD/tree, tracker claims, frontier, review round,
open repair IDs, evidence paths, and any verification-window owner and expiry. Release a window only after its checkout
is safe. A crash is not confirmation that work paused.

For a sign-in pause (SKILL.md "Sign-in expiry"), the user signs out of the AWS access portal in the browser and runs `Invoke-KiroSignIn.ps1` once the pause is complete, then starts a fresh session that follows Resume.

## Resume

1. Read the top-level handoff, the run ledger, and each active track's handoff. Run `Register-Run -LedgerPath <ledger> -Session <your new session id>`, so the compaction hooks find the run (SKILL.md "Compaction (root)").
2. Verify every recorded fact against the environment before acting: branch tips, worktree HEADs, uncommitted path counts, ticket statuses, free resources. On any mismatch, stop and report both values to the user; the user decides which is true. Derive workflow IDs only from unfinished or unresolved ledger rows, then `inspect_workflow` every selected ID regardless of whether it is running, unknown, failed, or paused. Reconcile each selected state before relaunching anything; completed historical workflow IDs are not re-inspected.
3. Recompute the frontier from the ticket files on the integration branch.
4. Start fresh subagents, each pointed at its track's handoff and resuming at its recorded next step. Completed gates, qualified runs and recorded verdicts, failures included, stand as recorded. Paths and commit hashes carry the run across sessions; agent IDs from the earlier session do not.
5. Recompute the frontier from the pinned ticket graph and reconcile every tracker claim, owner, integration tip,
review report, repair ID, evidence path, and joint-acceptance item with the ledger. Resume an existing claim instead of
claiming it twice. Confirm or reopen the verification window before final checks or merge; a stale reservation is not a
reservation. Completed gates and failures remain valid only for their exact recorded revisions.

## Root session length

With the compaction hooks installed and the run registered (SKILL.md "Compaction (root)"), root keeps working through
automatic compaction and re-reads the files the state card lists. A manual root rotation (Pause, then Resume in a fresh
session) is needed only at planned pauses, such as the sign-in expiry.

## Resume after an unplanned stop

Use this when a session stopped with no top-level handoff, for example when the sign-in expired mid-step.

1. Derive workflow IDs only from ledger rows that are unfinished or unresolved. `inspect_workflow` every selected ID before relaunching anything, regardless of its running, unknown, failed, or paused status; reconcile the result and handle failed or paused work before a new launch. Do not re-inspect IDs recorded only on completed historical rows. Kiro's `chat.workflow.continueInterrupted` setting may continue a workflow after a reconnect; whether a step that failed on sign-in expiry counts as interrupted, and whether it resumes its session or starts again, is untested. Treat it as a convenience, not a recovery plan. Never relaunch a selected ticket whose workflow is still running.
2. Rebuild state from the run ledger and each active worktree's git state (`git -C <worktree> log -1 --format=%H`, `git -C <worktree> status --porcelain`) and its handoff, which is current at every committed step. Record each worktree's HEAD and uncommitted paths with `Update-Ledger -AppendNote`.
3. Uncommitted paths in a worktree belong to the step that was cut off and are not gated. List them in the ticket's handoff as unfinished work for the next implementer.
4. If the sign-in has expired, ask the user to sign out of the AWS access portal in the browser and run `Invoke-KiroSignIn.ps1` before any launch.
5. Continue with Resume steps 2 to 5.
