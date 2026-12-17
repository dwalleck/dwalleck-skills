---
name: implement-spec
description: "Implement the result of /to-spec and /to-tickets in code."
disable-model-invocation: true
---

Start from a spec and its implementation tickets. Read any named skill's `SKILL.md` and follow it; use a dedicated skill tool when the host provides one. Delegate only within the user's authorization.

On **Pi**, read [PI.md](PI.md) before dispatch or recovery. Pin one engine for the run. On other hosts use the native agent controls and the matching `code-review` route.

Read the project's tracker instructions and local implement-spec additions before dispatch or resume. If no tracker is configured, ask the user to run `/setup-matt-pocock-skills`. Pin the tracker location, authorized scope (one spec unless the user names a coordinated set), integration base and unique run identity in the rules file. Use the same tracker from every worktree. Stop on missing configuration or a different workspace.

The goal is the authorized scope implemented on a single **integration branch**, with every ticket resolved the way the issue tracker closes work. Preserve each spec's review boundary in a coordinated run.

The tracker owns ticket content, dependencies, claims and closure. Root alone writes it. Query the full **frontier** of unassigned, unblocked, agent-eligible tickets in scope, accounting for result limits. Apply the project's dispatch priorities and resource constraints. Related work that needs joint proof is not a reciprocal start blocker. An empty frontier is not completion: check active claims, human gates and unresolved prerequisites, including other specs.

Communication to and from subagents should be sparse. Communicate primarily through **context pointers**: to the spec, tickets, research notes, and previous commits. Don't duplicate information already available via pointers.

**Concurrent lanes:** Run steps 4–6 per ticket, not in lockstep. Use background dispatch where available. At each notification advance every eligible lane, including reviews and repairs, per the rules file's **Verification window**. Review against the integration revision actually incorporated; reconcile real changes before final verification rather than waiting for a prospective merge.

Keep a **run ledger**: one file, in an out-of-repo directory every subagent can read, from which a fresh session can resume the run. Update it after every merge, every subagent start or stop, and every user decision. Key rows by tracker ID. Record the integration branch tip, execution checkpoints (worktree, branch, HEAD, outstanding evidence), decisions the user made during the run and where each is recorded; and shared resources with their holders. Point to tickets, commits and evidence rather than copying them.

Keep a **rules file** beside the ledger: the current rules every subagent follows for shared resources (build locks, hosts, leases), reporting and binding user decisions; start it from [RULES-BASE.md](RULES-BASE.md). It is the single source of truth: prompts point to it rather than restating it, and a rule that changes is edited there, with a dated note of why in a separate log. Turn any rule broken twice into a script that enforces it.

When writing a subagent prompt, start from [PROMPTS.md](PROMPTS.md).

**Toolkit**: every build, test, check, commit and merge goes through `scripts/ipe.ps1` of the
repo-toolkit skill ([repo-toolkit scripts/README.md](../repo-toolkit/scripts/README.md)), configured by the repo's
`.repo-toolkit.psd1` (`.kiro/repo-toolkit.psd1` and the old name `.kiro/implement-spec.psd1` are still read) plus its `.local.psd1` overlay for
machine values. implement-spec requires the repo-toolkit skill installed beside implement-spec. The root agent creates
worktrees with `New-TicketWorktree` and edits the ledger only with `Update-Ledger`. Record only actual launch receipts. Save every finding and verdict from steps 5, 7 and 8 without a cap. Keep `CODE-REVIEW.md` and a separate record for each reviewed revision, including repair reports (Kiro full workflow artifacts: `Export-ReviewFindings`).

To pause the run, or when the run starts from an earlier session's handoff, read [PAUSE-RESUME.md](PAUSE-RESUME.md).

See the [workflow glossary](GLOSSARY.md) for the distinction between the frontier and the foundation wave, lanes and tracks, and review verdicts and dispositions.

## Foundation selection

At the start of the run, consider only authorized implementation tickets not yet merged into the starting integration revision. Use only blocking dependencies between those tickets. Related links, parentage and joint acceptance do not count. External prerequisites still govern dispatch.

Select **every** ticket with no prerequisite in that set and at least **two distinct downstream tickets** in the set. Count direct and indirect dependents once each, even when several paths reach them. Record the selected IDs and counts (or `none`) in the ledger. This is a review checkpoint, not a dispatch order or an additional dependency. Reuse it on resume rather than selecting a new wave as tickets merge.

For example, if A and B both block C, and C blocks D and E, A and B each have three downstream tickets. C has two but still depends on A and B. The foundation wave is A and B. A run authorized for C alone has no foundation wave.

## Steps

1. Verify tracker identity. Read the spec and fetch its tickets, notes and native relationships from the configured tracker. Identify joint acceptance checks and the integration tip that must contain each prerequisite. Apply [foundation selection](#foundation-selection) and record the wave before dispatch.

2. (optional) Use an **exploration subagent** to conduct any exploration required by the tickets - relevant codebase files or external documentation. Ensure the exploration subagent can save files - it should save its markdown notes in a directory outside the repo, accessible by all future subagents, in the form the rules file's "Research notes" section gives. This lets **implementer subagents** focus on implementation rather than exploration. Before the first dispatch, run a short **spike** (a throwaway test in a scratch folder) for every `unverified` framework behaviour the plan relies on, and update the note. Ask which required cases the current code cannot represent or has no place for. Put those and unresolved requirements to the user in one round before affected work starts.

3. Create the integration branch or verify the user's existing integration branch; record its starting commit. First list the uncommitted and untracked files in the main branch's working tree that the integration branch will carry (spec, docs, file-backed tickets if applicable); ask the user to commit them on the main branch or set them aside, so the closing merge has nothing in its way. If the issue tracker closes work through PRs, or the user asks for one, open a draft PR after the first merge in step 5 (a branch with no commits ahead of main can't open one), marked as closing the spec and tickets.

4. Before each dispatch, root claims and starts the ticket through the configured tracker where supported. Verify ownership before creating a worktree; on contention refresh the frontier. Record interrupted launches for recovery rather than redispatch. Use **implementer subagents** in separate worktrees and branches (`New-TicketWorktree`). Each implementer subagent:
   - confirms its worktree is based on the recorded integration revision before starting; stop on mismatch and preserve any edits for reconciliation;
   - follows **Change impact** in the rules file's **Implementation and repairs** before editing for a behavior change or repair batch, then follows `tdd` at the agreed test seams;
   - keeps a dated **handoff** in its worktree current at every checkpoint (commit, test gate, review verdict, report): branch, HEAD, uncommitted paths, attempts with verdicts, resources held, next step, and a **Friction** list (anything that cost time, failed unexpectedly or broke a rule, one line each; retros read it);
   - reports a user decision needed or a real blocker immediately. A reading of a ticket or decision that differs from its words (narrower, broader, or resting on a premise the code disproves) goes to the user via root;
   - incorporates the integration tip, builds, runs focused tests and required sensitivity checks, commits the candidate and reports **ready for review** with its clean HEAD, evidence and handoff. Wait for root before full verification.

   At dispatch, split a ticket whose acceptance needs native runs on more than one host into **tracks**: a **code track** that owns all code, builds and pins each candidate and runs its own host's natives, and a **host track** per other host that runs natives only on the candidates handed to it; one merger merges the code track once every track reports pass on the same pin.

5. On **ready for review**, root runs the independent **ticket review** (`PROMPTS.md`, “Ticket review”): `code-review max --max-findings all --base <base-sha> <ticket-sha>`. Pin the integration tip incorporated by the candidate and verify it is the merge base. Include the authorized acceptance criteria, not just code style. A missing or incomplete review blocks the lane.

   - For steps 5, 7 and 8, apply the rules file's **Reviews** procedure to findings, follow-ups and repairs. After the gate clears, check the current integration tip. If the candidate lacks it, have the implementer incorporate it and review the affected changes against the new base per **Reviews**.
   - **Review first (opt-in):** if authorized for this multi-ticket run, check [Final review on the last candidate](#final-review-on-the-last-candidate) before opening the verification window. Leave dispatch and earlier merges unchanged.
   - When the rules file's **Verification window** is available, root rechecks the pins, opens the window and requests **ready to merge**: the implementer runs `Invoke-FullCheck` on the final reviewed candidate and supplies the passing record for that clean HEAD. If a fix changes code, review the fix and verify the new revision before merging.
   - Root checks the recorded pins and merges via `Merge-Ticket` per project rules, using a merger subagent when needed. A changed integration base or conflict requires review of the affected integration changes before acceptance. Run the project's post-merge checks on the integrated revision, even for tree-equal merges. Follow **Verification evidence** for both revisions and release the window.
   - Verify integrated acceptance evidence. If final review ran early, reconcile it in step 8 before closing the affected tickets. Keep incomplete joint proof active with its partners and next check recorded. Otherwise record evidence and resolve via the configured tracker (`Resolve-Ticket` only for Markdown; defer PR-driven closure to the PR).

6. Refresh the tracker frontier after each change. Revisit pending joint checks when partners land. Dispatch independent work within scope while other tickets wait; never infer approval from silence. When nothing can proceed, checkpoint and report what is needed.

7. **Foundation review** (cross-ticket review): if the wave has fewer than two tickets, record the skip at selection. This includes every single-ticket run. Otherwise, when the last wave member merges, check for interactions once, without waiting for ticket closure. If no two members share a contract, behavior or acceptance requirement, record why the review is unnecessary and skip it.

   For interacting members, record one review in the ledger. Use `code-review high --max-findings all --base <integration-base-sha> <integration-tip-sha>`. Give every reviewer the participating tickets and restrict every angle to their interactions: conflicting assumptions, duplicate abstractions across tickets, boundary violations, producer/consumer mismatches and missing joint proof. No second cleanup pass on individual tickets.

8. At completion, reconcile any [early final review](#final-review-on-the-last-candidate) or evaluate the single-ticket exception below **before dispatch**. If neither covers the integrated scope, run **final review** at `code-review max --max-findings all --base <scope-base-sha> <integration-tip-sha>` against the complete authorized scope and its requirements. For each complete specification, pin the base before its first in-scope change, including work from earlier runs. If the base is uncertain, reconcile it from tracker and ledger evidence first.

   - **Single-ticket invocation:** reuse the ticket's max review instead of a duplicate final pass only if the scope and requirements are identical, the integration start equals the ticket review base, every repair is independently covered, and the final integrated tree equals the last reviewed candidate tree. Compare `git rev-parse <sha>^{tree}` for both and record the pins and report chain. If coverage differs or cannot be proved, run the final max review. A ticket-only run never closes a larger specification.
   - For required repairs in steps 7 and 8, use one implementer and the same repair, full-check, merge and post-merge gates as step 5. Do not restart a whole review for a bounded repair. Pin end-to-end evidence to the source tree it ran on, and check the pin mechanically before step 9: fixes that change product code rerun the evidence they affect.

9. Reconcile the tracker against the verified integration tip. Verify each required follow-up, including findings first raised after ticket closure. Resolve any remaining accepted work per tracker policy without repeating closure. Mark a draft PR ready for review if present and report the integration branch. Then ask the user whether to merge it into the main branch: trial the merge in a scratch worktree and run the full check there, and report what the merge brings and any working-tree files that block it before touching the main branch.

10. Clean up all **implementer subagent** worktrees.

## Final review on the last candidate

Use only when one clean, independently reviewed candidate contains the current integration tip and completes the authorized scope. Every other in-scope ticket must be integrated, foundation review settled and each scope base known. Check the tracker and ledger, not just an empty queue. If the project requires review after integration, or an outstanding decision or missing evidence prevents a complete review, use the ordinary order.

Before reserving the window, run `code-review max --max-findings all --base <scope-base-sha> <candidate-sha>` with step 8's original review boundaries and requirements. Label focused results by revision and list pending checks. Hold affected tickets, including earlier work that now needs correction. Resolve blockers on the candidate with one writer and independent repair review per **Reviews**. Record scope, integration tip, reviewed head/tree, report chain and outstanding evidence in the ledger.

Continue step 5. Verify the final candidate against the reserved integration tip, not the scope base or the last repair. Include all affected features in the mutation comparison. Inspect candidate results against open questions before merging. Recheck pins on resume and before merge. On drift follow **Verification window**; on a new blocker stop, repair, review and repeat invalidated checks.

At step 8 count this review once only if the scope and requirements still match, independent review covers every change through the verified head, the recorded integration parent and candidate match the landing, and the integrated tree equals the reviewed tree. Inspect actual results against outstanding questions, including required post-merge checks. Resolve new blockers under **Reviews** and repeat invalidated checks. If coverage cannot be established, review the integrated scope in the ordinary order.

## Watching the run

Root only.

- On failure or crash, stop the affected lane. Inspect runtime status, handoff and worktree. Report the failure and reconcile any side effects before recovery. Never duplicate a live or recovering writer.
- Launch a brief that depends on a file another step is writing only after that file exists and its writer has reported it final; put numbers into a brief only from that final file.
- At every turn, check each ledger row that is `active`: one with no notification for 45 minutes (or approaching its deadline sooner) gets a runtime status check and a handoff read, with the result recorded via `Update-Ledger -AppendNote`.
- At each gate (merge, review verdict, decision), check that the ticket's handoff is dated after the gate, and ask the agent to update a stale one before going on.

## Relaying decisions

- Send a paused agent only the message that unblocks it; hold FYIs for its next report.
- Send one settled message per decision, in PROMPTS.md's "Decision" form. Before sending, re-read your previous message to that agent and resolve any contradiction first.
- Number each decision (`<run>-D<n>`), so the agent can recognise a repeated message (rules file "Handoff and messages").
