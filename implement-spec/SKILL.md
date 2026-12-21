---
name: implement-spec
description: "Implement the result of /to-spec and /to-tickets in code."
disable-model-invocation: true
---

Deliver the authorized ticket graph on one integration branch and resolve work through the supplied tracker. If the tracker is missing, ask the user to run `/setup-matt-pocock-skills` first. Root coordinates parallel work, owns decisions and launches reviews. Workers communicate by pointers, not repeated context.

For a pause, reconnect, compaction or unfinished run, use [PAUSE-RESUME.md](PAUSE-RESUME.md) before dispatch. Keep the existing run's rules and obligations. For a new run, copy [RULES-BASE.md](RULES-BASE.md) to `rules.md` beside the out-of-repo `ledger.md`. Its **Reviews** section selects the route and governs every checkpoint. Use [PROMPTS.md](PROMPTS.md) for role briefs. Use the installed sibling repo-toolkit's `scripts/ipe.ps1 help <Command>` for command mechanics.

## Steps

1. **Pin the run.** Record the run ID, authoritative tracker lookup, scope, integration branch and full base, rules version, review route, model, numbered decisions, tracker follow-up policy, budget or explicit absence of a limit, and trusted config. Identify the fixed prerequisite wave, its downstream consumers, applicable standards and sources once. Refresh affected pointers if they change. Compute the frontier using **Tracker and scope** in the rules. Register with `Register-Run -LedgerPath <ledger> -Session <root session id>` and check sign-in before dispatch.

   Keep the ledger readable by all agents. Use `Update-Ledger` after every start, stop, decision, verdict and merge. Record the integration tip, ticket status and blockers, frontier, claims, worktree/branch/HEAD, resource holders, verification reservation and pointers to decisions and evidence. Keep `-OpenFindings` current. Use the [recovery checklist](PAUSE-RESUME.md#checkpoint) as the durable record, not just at pause.

2. **Check assumptions.** Optionally dispatch exploration. Before the first implementation, spike every unverified framework assumption and required test seam. Store reusable discoveries as committed one-question notes per **Research notes**; keep transient probes outside the product commit. If a seam cannot be exercised, ask the user before dispatching affected work.

3. **Create the integration branch.** First list uncommitted and untracked inputs on main and ask the user to commit or set them aside. Record the actual branch and base. If the tracker closes through PRs or the user requested one, open a draft closing the spec and tickets after the first merge.

4. **Dispatch ready tickets.** Classify each ticket under **Reviews**, record the expected profile and why, then claim it. Use `New-TicketWorktree` for an isolated branch per ticket. Launch background implementers up to the available build, host and lease capacity. Confirm the integration base before edits; stop on a mismatch rather than resetting owned work. For multi-host acceptance, one code track owns changes and builds; host tracks run only the native scenarios on its pins. Merge the code track once, after every track passes on the same candidate.

   Require the impact note before edits, `tdd` for implementation and `Commit-Change` after each green step. At each commit, test, verdict or report, require a dated handoff with branch, HEAD, uncommitted paths, evidence and attempts with verdicts, resources, next step and a one-line **Friction** entry per failure, delay or broken rule. A reading that narrows, expands or contradicts the ticket or a decision goes to the user.

5. **Review, verify, merge.** At `READY FOR REVIEW`, confirm focused proof and reconcile expected risk with the entire committed change. Follow **Reviews** through preparation, export and any **Implementation and repairs** loop. Root starts only the required workflows. Once review obligations are met or the exemption is validated, reserve **Verification window and evidence**. Stop on changed pins and restore coverage before the full check. At `READY TO MERGE`, check proof and authorization, then dispatch the sole merger under **Merges and waiting**. Record the merge, evidence and tracker resolution; never mark a stopped merge resolved.

6. **Recompute the frontier** after each merge. Keep dependent claims on hold until step 7 releases them. Continue unrelated ready work under the same leases, budget and integration-writer constraint.

7. **Decide foundation coverage** when the named wave lands. Apply **Reviews → Foundation** to the actual shared changes before releasing consumers. Record the decision, downstream IDs and pins, and the passing checkpoint when required. Reopen affected dependencies if later work invalidates the basis for release.

8. **Gate completion.** When all scoped tickets have landed and tracker status agrees, show the cost checkpoint and apply **Reviews → Final** to the full integration range. Resolve obligations, revalidate affected joint and end-to-end acceptance after fixes, and verify the exact final HEAD/tree and evidence before release. Report outstanding advisory work once, with its backlog pointer. No extra implementation scope without user approval.

9. **Hand off.** Only after step 8 passes, mark the draft PR ready or finish tracker closure and report the integration branch. Before asking for main-merge approval, trial the merge in a scratch worktree, run the full check there, and report the change and any blocking working-tree files. Leave main untouched without explicit approval. Recheck pins if either branch moves.

10. **Close.** Show and export the final cost report. Preserve evidence and decision history. Release leases, remove only clean completed run-owned worktrees and unregister with `Register-Run -LedgerPath <ledger> -Remove`.

## Cost checkpoints (root)

Follow [Run cost accounting](../repo-toolkit/scripts/README.md#run-cost-accounting). Before **every** paid launch, including retries, check `Get-RunSummary -RunDir <run dir>`. On `PAUSE`, hold new paid work for that run and ask the user; preserve active work, recovery and evidence. Warnings never relax a gate. Record each launch and completion with `Add-RunMetric`, including failures and cancellations. Record attempt and workflow IDs, operation, ticket, profile, model, worker count, timing, round, escalation, outcome and known credits. Import findings from the exported gate. Count inclusive charges only once; unknown is not zero.

Show the summary at merge, escalation, second unsuccessful repair, foundation completion, before final review, pause/resume and completion. Include spend and coverage, review ratios, warnings and remaining work. `Export-RunReport` at pause and completion.

## Compaction (root)

- Install the hooks once per machine: copy `implement-spec\hooks\implement-spec-postcompact.json` and `implement-spec-precompact.json` into `~\.kiro\hooks`, replacing `<repo-toolkit scripts dir>` in each command with the absolute `scripts` folder of an installed repo-toolkit copy.
- `PreCompact` runs `Write-CompactionNote` on automatic compaction. `PostCompact` runs `Get-StateCard` for registered sessions only. Read the listed files and reconcile the checkpoint before acting. Register each new root session. Set `compaction.excludeMessages` to about 4 to keep recent messages verbatim.
- Workflow steps do not auto-compact in kiro-cli 3.11.1. End a single-step launch needing a decision per **Handoff and messages**.

## Watching the run

- On a failure or crash, first `inspect_workflow`, then reconcile under [recovery](PAUSE-RESUME.md#resume). An absent notification is not proof a workflow stopped.
- At each turn inspect active rows silent for 45 minutes, read their handoffs and record the result with `Update-Ledger -AppendNote`. At each gate require a handoff dated after the gate. Use a writer's file or figures only after the writer confirms them final.

## Sign-in expiry

- The user runs `pwsh -NoProfile -File .kiro\skills\implement-spec\scripts\Invoke-KiroSignIn.ps1 -RunDir <run dir>` at start and during planned pauses, never while steps run. If `kiro-signin.json` is missing, ask before launch. Root never runs the script: it logs out before login and would end root's session.
- With IAM Identity Center, Kiro login alone may reuse the AWS access portal session. Ask the user to sign out of that portal in the browser first. Record sign-in and warning times. The script's +5h15m cutoff, +5h45m toast and +6h expiry are estimates, not proof of time remaining. Never print `kiro-cli chat _ get-kas-token` output; it exposes a live token and its expiry is not the session end.
- At Kiro's warning, start no new long step. Let short work finish only if safely inside the remaining hour; otherwise pause at the next safe point. Follow [PAUSE-RESUME.md](PAUSE-RESUME.md) before expiry and after sign-in.

## Relaying decisions

- Number decisions `<run>-D<n>`. Verify facts, resolve contradictions with earlier messages and send one settled answer in PROMPTS.md's **Decision** form. Send a paused worker only the unblocker; hold FYIs until its next report.
- Mark a step ending `DECISION NEEDED` as `decision needed` until a fresh **Resume after decision** step launches. Never message a completed session. Otherwise reply to the notification's sessionId or look up the current step with `inspect_workflow`; record changes with `Update-Ledger -Session`.
