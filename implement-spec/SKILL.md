---
name: implement-spec
description: "Implement the result of /to-spec and /to-tickets in code."
disable-model-invocation: true
---

You have been provided a spec. This spec should have tickets associated with it, describing how to implement the spec.

The issue tracker should have been provided to you. If not, tell the user to run `/setup-matt-pocock-skills`.

The goal is the entire spec implemented on a single **integration branch**, with every ticket resolved the way the issue tracker closes work.

The tickets are not a list of steps. They are a **task graph** with blocking relationships between them. This means there is always a **frontier** of tickets which are ready to be grabbed.

Communication to and from subagents should be sparse. Communicate primarily through **context pointers**: to the spec, tickets, research notes, and previous commits. Don't duplicate information already available via pointers.

Reusable system discoveries belong in committed, one-question research notes in the form required by RULES-BASE.md. Keep
transient spike output, run ledgers, workflow logs and handoffs outside the product commit or untracked; point to them
rather than copying them into prompts. A note is durable knowledge only when its claim, exact source or command, revision
pin and next handoff pointer are recorded.

**Implementer subagents** should be run in the background where possible for maximum concurrency.

Keep a **run ledger**: one file, in an out-of-repo directory every subagent can read, from which a fresh session can resume the run. Update it after every merge, every subagent start or stop, and every user decision. It records the integration branch tip; each ticket as resolved, active (worktree, branch, HEAD), blocked (by what), decision needed, or not started; the frontier; decisions the user made during the run and where each is recorded; and shared resources with their holders. Point to tickets, commits and evidence rather than copying them. An optional `Open findings` column lists each active ticket's open finding IDs; keep it current with `Update-Ledger -OpenFindings`, because the compaction state card reads it.

Keep a **rules file** beside the ledger: the current rules every subagent follows for shared resources (build locks, hosts, leases), reporting and binding user decisions; start it from [RULES-BASE.md](RULES-BASE.md). It is the single source of truth: prompts point to it rather than restating it, and a rule that changes is edited there, with a dated note of why in a separate log. Turn any rule broken twice into a script that enforces it.

When writing a subagent prompt, start from [PROMPTS.md](PROMPTS.md).

**Toolkit**: every build, test, check, commit and merge goes through `.kiro\skills\repo-toolkit\scripts\ipe.ps1`, the
repo-toolkit skill ([repo-toolkit scripts/README.md](../repo-toolkit/scripts/README.md)), configured by the repo's
`.kiro/repo-toolkit.psd1` (the old name `.kiro/implement-spec.psd1` is still read) plus its `.local.psd1` overlay for
machine values. implement-spec requires the repo-toolkit skill installed beside implement-spec. The root agent creates
worktrees with `New-TicketWorktree` and edits the ledger only with `Update-Ledger`. It records a workflow id only from
the `run_workflow` result. It lists every finding of the reviews in steps 5, 7 and 8, with no cap, through
`Export-ReviewFindings`, which also writes each finding's merge gate and adds deferred findings to the run's
`deferred-findings.md` (rules file "Reviews").

To pause the run, when the run starts from an earlier session's handoff, or after an unplanned stop with no handoff, read [PAUSE-RESUME.md](PAUSE-RESUME.md).

**Run safety gates**: Root records the tracker identity, authorized scope, integration branch, and full base revision
before dispatch. It recomputes the frontier after every merge and on resume, and names the fixed foundation wave before
parallel work. Every worktree, review, build, test, and evidence result carries exact base/head/tree pins. A branch name
or moving working tree does not satisfy a gate.

Before an implementer edits, it writes a change-impact note naming affected callers, interfaces, existing tests, and
compatibility risks. When several findings share a cause, fix that cause once and re-check every affected finding. A
bounded repair review carries the round's blocking and decide IDs, the previous report, exact base/head, patch hash,
focused evidence, and a
negative control; escalate to a full review only on one of the rules file's escalation conditions ("Implementation and
repairs"), which `Prepare-Review` checks.

Root reserves one verification window for the reviewed candidate. `READY FOR REVIEW` is the focused-check gate: the
committed ticket HEAD, focused evidence, exact base/head/tree pins and current handoff go to independent review without
`Sync-Integration` or `Invoke-FullCheck`. After the final review or repair round, the implementer opens the reserved
window, synchronizes the current integration tip and runs `Invoke-FullCheck` exactly once on the final candidate. Required
evidence proves acceptance on that pinned tree; archive snapshots with `Save-VerificationEvidence`, then report
`READY TO MERGE` with the passing full-check record and immutable evidence. If synchronization or conflict resolution
changes ticket-owned source or tests after the last review, the old review and focused proof are invalid; complete the
appropriate review or repair and focused checks before the final full check. Before resuming or merging, reconcile the
tracker, ledger, frontier, ownership, candidate pins, review rounds, mutation records, evidence paths, and
verification-window reservation. After two unsuccessful repair rounds, pause for reassessment rather than guessing.

## Steps

1. Read the spec and tickets to understand the task graph. Confirm the tracker identity and authorized scope, pin the
integration base, and name the **shared-foundation wave**: the earliest tickets that block the most scoped work. Compute
the initial frontier from the tracker; a ticket outside scope or with an unresolved blocker is not eligible. Once the
ledger exists, register the run with `Register-Run -LedgerPath <ledger> -Session <root's session id>`, so the
compaction hooks find it ("Compaction (root)").

2. (optional) Use an **exploration subagent** to conduct any exploration required by the tickets - relevant codebase files or external documentation. Ensure the exploration subagent can save one committed, one-question Markdown research note per reusable discovery, in the form the rules file's "Research notes" section gives. Raw spike output stays in a scratch directory outside the repo and is transient. This lets **implementer subagents** focus on implementation rather than exploration. Before ticket 01, run a short **spike** (a throwaway test in a scratch folder) for every `unverified` framework behaviour the plan relies on and for every seam a ticket says to test, and update the note. The spike shows the seam can be exercised as the ticket asks; when it cannot, root puts the ticket to the user as a decision before dispatching it.

3. Create the integration branch. First list the uncommitted and untracked files in the main branch's working tree that the integration branch will carry (spec, tickets, docs); ask the user to commit them on the main branch or set them aside, so the closing merge has nothing in its way. If the issue tracker closes work through PRs, or the user asks for one, open a draft PR after the first merge in step 5 (a branch with no commits ahead of main can't open one), marked as closing the spec and tickets.

4. Use **implementer subagents** to implement each ticket, each in its own worktree on its own branch (`New-TicketWorktree`). Each implementer subagent:
   - confirms its worktree is based on the integration branch before starting, and resets onto it if not;
   - calls the Skill tool with `tdd` to build the ticket;
   - keeps a dated **handoff** in its worktree current at every checkpoint (commit, test gate, review verdict, report): branch, HEAD, uncommitted paths, attempts with verdicts, resources held, next step, and a **Friction** list (anything that cost time, failed unexpectedly or broke a rule, one line each; retros read it);
   - commits on its ticket branch with `Commit-Change` after every green step (the step's tests pass), not once per ticket, and updates its handoff at every commit, so a stopped session loses at most one step;
   - stops only to report: ready to merge, a user decision needed, or a real blocker. A reading of a ticket or of a user decision that differs from its words (narrower, broader, or resting on a premise the code disproves) is a user decision needed: root puts it to the user and never settles it. A decision needed ends a single-step launch with a `DECISION NEEDED` report, while a step inside a multi-step recipe keeps the `warning` form (rules file "Handoff and messages");
   - reports READY FOR REVIEW only when its committed ticket HEAD passes focused tests and checks and the handoff records exact base, head and source-tree pins. It does not run `Sync-Integration` or `Invoke-FullCheck` before independent review. After the final review or repair round, inside root's reserved verification window, it synchronizes the current integration tip and runs `Invoke-FullCheck` exactly once on the final candidate before reporting READY TO MERGE. If synchronization or conflict resolution changes ticket-owned source or tests after the last review, it completes the appropriate review or repair and focused checks before that final full check.

   At dispatch, split a ticket whose acceptance needs native runs on more than one host into **tracks**: a **code track** that owns all code, builds and pins each candidate and runs its own host's natives, and a **host track** per other host that runs natives only on the candidates handed to it; one merger merges the code track once every track reports pass on the same pin.

5. When an implementer reports ready, root launches its **ticket review** (PROMPTS.md "Ticket review"), prepared with `Prepare-Review`: the code-review workflow recipe `code-review-8` at level medium, findings cap `all`, on `<base>...<ticket branch>`, where `<base>` is the integration tip the branch was cut from or last merged (`git merge-base <integration> <branch>`). Root launches it because step sessions cannot launch workflows. Root exports each round with `Export-ReviewFindings -Ticket <NN> -DeferredFile <run dir>\deferred-findings.md`, which gates every finding by category and verdict (rules file "Reviews"). A round with no blocking or decide finding needs no fix and no new round, because deferred findings are never fixed in the ticket. Otherwise root sends the implementer PROMPTS.md "Review fix": it fixes the blocking IDs and handles each decide ID per the rules file, by a fix or a disposition in its handoff. Every blocking or decide ID closes only through the next round, the bounded repair review of the fix commit (`<pre-fix HEAD>..<fix HEAD>`, `Prepare-Review -PriorRunDir ... -FindingIds <blocking, decide and still-open IDs> -Evidence <handoff>`, recipe `code-review-repair`), because `Merge-Ticket` keeps every blocking or decide ID open until a later round's check resolves it. New findings of that review are gated the same way, so cleanup remarks never open another round. A full `code-review-8` review of a fix runs only on an escalation condition. Before the merger runs, root files the ticket's one follow-up ticket for its test-coverage findings. After the final review or repair round, the implementer uses the reserved verification window to synchronize the current integration tip, run `Invoke-FullCheck` exactly once, and archive immutable evidence; if that synchronization changes ticket-owned source or tests, root requires the appropriate review or repair and focused verification first. Only then does a **merger subagent** merge (`Merge-Ticket -ReviewDir <run dir>\reviews\<NN> [-FollowUpTicket <ref>]`, then `Resolve-Ticket`), reusing the final record for a tree-equal source instead of starting a redundant full check; the merge stops while the gate is open.

6. If this changes the **frontier** of available tickets, kick off more **implementer subagents** to work on the new tickets. This allows for maximum concurrency.

7. When the shared-foundation wave is merged, launch one **cross-ticket review**: `code-review-8` at level high, findings cap `all`, on `<integration base>...<integration tip>`, aimed at duplication and seams between tickets, with `<run dir>\deferred-findings.md` as input. Export it with `Export-ReviewFindings -Ticket cross -DeferredFile <run dir>\deferred-findings.md`. One implementer fixes, in one batch, the review's blocking and decide findings (decide per the rules file) and the Cleanup rows of deferred-findings.md, followed by one bounded repair review. Unverified and Conventions rows are not fixed.

8. Once all tickets are complete, call the Skill tool with `code-review` on the integration branch, findings cap `all`, with `<run dir>\deferred-findings.md` as input. List every finding with `Export-ReviewFindings -Ticket final -DeferredFile <run dir>\deferred-findings.md`. A single **implementer subagent** fixes, in one batch, the review's blocking and decide findings and the Cleanup rows that step 7 did not already fix (it confirms and skips those), followed by one bounded repair review. Conventions rows stay for /retro and are never fixed in the run. The test-coverage findings of step 7 and of step 8 each go to one follow-up ticket per review. Pin end-to-end evidence to the source tree it ran on, and check the pin mechanically before step 9: fixes that change product code rerun the evidence they affect.

9. If a draft PR exists, mark it ready for review. Otherwise, resolve each ticket the way the issue tracker closes work, and report the integration branch. Then ask the user whether to merge it into the main branch: trial the merge in a scratch worktree and run the full check there, and report what the merge brings and any working-tree files that block it before touching the main branch.

10. Clean up all **implementer subagent** worktrees, and unregister the run with `Register-Run -LedgerPath <ledger> -Remove`.

## Compaction (root)

Root only.

- Install the hooks once per machine: copy `implement-spec\hooks\implement-spec-postcompact.json` and `implement-spec-precompact.json` into `~\.kiro\hooks`, replacing `<repo-toolkit scripts dir>` in each command with the absolute `scripts` folder of an installed repo-toolkit copy.
- Before compaction (`PreCompact`, automatic only), `Write-CompactionNote` appends a line to the ledger's `## Notes` and tells the summarizer to keep commit, decision, finding and workflow IDs verbatim. After compaction (`PostCompact`), `Get-StateCard` prints a short card: rules version and model, integration pins, active rows, decision IDs, and the files to re-read in full before acting. Re-read them.
- The hooks print nothing in a session `Register-Run` has not registered, so other sessions in the same workspace are unaffected. Register again after every resume, because a resumed root has a new session id.
- Raise `compaction.excludeMessages` to about 4, so the latest messages survive compaction verbatim.
- Workflow step sessions do not auto-compact (kiro-cli 3.11.1). That is why a decision ends a single-step launch instead of keeping its session waiting.

## Watching the run

Root only.

- On any failure or crash notification, first `inspect_workflow` the run, then relaunch or resume it, before any other action.
- After any reconnect, derive workflow IDs only from ledger rows that are unfinished or unresolved (for example active,
  decision needed, or a non-terminal review/repair row). `inspect_workflow` every selected ID regardless of whether it
  reports running, unknown, failed, or paused, then reconcile that state before relaunching or starting work. Do not
  re-inspect workflow IDs recorded only on completed historical rows.
- Launch a brief that depends on a file another step is writing only after that file exists and its writer has reported it final; put numbers into a brief only from that final file.
- At every turn, check each ledger row that is `active`: one with no notification for 45 minutes gets `inspect_workflow` and a handoff read, with the result recorded via `Update-Ledger -AppendNote`.
- At each gate (merge, review verdict, decision), check that the ticket's handoff is dated after the gate, and ask the agent to update a stale one before going on.

## Sign-in expiry

Root only.

- The user runs `pwsh -NoProfile -File .kiro\skills\implement-spec\scripts\Invoke-KiroSignIn.ps1 -RunDir <run dir>` at run start and during a planned pause, never while a step runs. `kiro-cli login` refuses while a sign-in is valid, so the script runs `kiro-cli logout` and then `kiro-cli login`. Root never runs the script, because logout ends root's own session. If `kiro-signin.json` is missing at run start, ask the user to run the script before the first launch.
- A Kiro logout and login alone does not start a new session. With IAM Identity Center sign-in, the session's end is set by the browser's AWS access portal session, which a Kiro logout leaves running: in one run, Kiro warned at about 14:00, the user logged out and back in, and the session still expired at about 15:00. To try for a fresh session, the user signs out of the AWS access portal in the browser first, then runs the script. Whether that gives a full new session is not yet proven; root records the sign-in time and the time of the next warning in the ledger.
- Kiro's own sign-in warning is the cutoff for long steps, and the session ends about an hour after it. Once the user reports the warning, root launches no new long step (implementer, review, review fix, full check, checkpoint gate or live-test run) and does a planned pause ([PAUSE-RESUME.md](PAUSE-RESUME.md)) before the session ends. A step that will finish well inside that hour may run on; otherwise root lets it reach a commit and pauses.
- The script writes `<run dir>\kiro-signin.json` with the sign-in time and estimates computed from it (`noNewLongStepAfter` at sign-in + 5h15m, `expiresAt` at + 6h), and schedules a toast for sign-in + 5h45m. These estimates are right only when the sign-in started a new session. Treat them as a record and a reminder, never as the time left, and never later than Kiro's warning.
- `kiro-cli chat _ get-kas-token` shows only the short-lived access token's expiry, which moves forward on each refresh, so it does not predict the session's end. Its output holds a live token: never print it into a chat, log or file.
- After the user signs in again, resume from the top-level handoff.

## Relaying decisions

- Send a paused agent only the message that unblocks it; hold FYIs for its next report.
- A decision for a step that ended with `DECISION NEEDED` goes into a fresh step's prompt (PROMPTS.md "Resume after decision"), never into the completed session. Set the ledger state `decision needed` until that step launches.
- Send every other message to the agent's current session. Answer a notification at the sessionId that notification carries; otherwise look up the step's current session with `inspect_workflow` before sending, because a ticket gets a new session on every pass. Record it in the ledger with `Update-Ledger -Session`.
- Send one settled message per decision, in PROMPTS.md's "Decision" form. Before sending, re-read your previous message to that agent and resolve any contradiction first.
- Number each decision (`<run>-D<n>`), so the agent can recognise a repeated message (rules file "Handoff and messages").
