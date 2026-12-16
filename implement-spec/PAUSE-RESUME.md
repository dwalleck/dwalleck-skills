# Pausing and resuming a run

## Pause

1. Freeze dispatch, including new review stages, before asking running agents to finish at their next **safe point**. On Pi use [PI.md](PI.md) for the pinned engine's hold and recovery semantics. A safe point means no build, test or launch in flight; shared locks and devices released; temporary edits to shared code reverted byte for byte; and a handoff dated after the last gate.
2. Confirm each safe point from its handoff and runtime state. Record open questions and held calls separately. Release any verification window once the checkout is safe. A crash is not a confirmed pause.
3. Leave unfinished work uncommitted and listed in its handoff, so every commit stays gated work.
4. Retain claims on unfinished work. Record the tracker location, scope, claim identity and any merged tickets awaiting joint evidence. Update the run ledger, then write a top-level handoff beside it: pointers to the ledger and to each active track's handoff, open user decisions, and the recommended resumption order.

The pause is complete when every subagent has confirmed its safe point and the ledger and top-level handoff are written.

## Resume

1. Read the top-level handoff, the run ledger, and each active track's handoff.
2. Verify every recorded fact against the environment before acting: branch tips, worktree HEADs, uncommitted path counts, ticket statuses, free resources. On any mismatch, stop and report both values to the user; the user decides which is true. Inspect every recorded runtime ID, including pending requests and open questions. Confirm recovery has settled before concluding work is missing. Do not start, release or resume work until step 3 succeeds.
3. Verify the pinned workspace and re-query the configured tracker for the complete scoped frontier and outstanding assignments, including claimed work not yet started. Match each to the ledger, integration tip and evidence. Resume existing claims without claiming twice. An unrecorded claim, missing merge or conflicting owner needs reconciliation before dispatch.
4. Reconcile any recorded verification window with the actual checkouts and in-flight work. Reconfirm or reopen it before continuing final checks or merging; a stale ledger entry is not a reservation. Resume held work on the original engine. Restart only a definitively inactive track still needing work, at the verified next step from its handoff. Retain completed gates and failures for their exact revisions. If the merge happened before a crash, verify the merged source and check records before recording missing acceptance evidence; do not merge or close twice. Runtime IDs locate work; paths, commit hashes and tracker ownership establish what is safe to do.
5. Recover the original foundation wave and its review status, last completed review, repair IDs, unsuccessful round count, pending dispositions and verification stage from the ledger. If the last foundation ticket merged before interruption, reconcile the review or recorded skip before dispatch. Respect any reassessment hold before dispatch. Continue the main Steps from that checkpoint.
