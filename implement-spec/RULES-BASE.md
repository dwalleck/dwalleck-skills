# Baseline rules

Start every run's rules file from these, then add the run's concrete commands, build slots, hosts and paths. Each
line came from a retro of an earlier run.

## Rules file

- The rules file is the single source of truth. Prompts point to it and add only the ticket's facts; a prompt that
  needs a different behaviour changes the rules file (with a dated log entry) instead of saying it in the prompt.
- Give the rules file a version line, bumped on every edit. Agents re-read it before reporting and name the version
  they followed.
- Every rule names the command, script or check that carries it out. A rule nobody can run is a wish.
- Root makes every edit to a steering file (`CLAUDE.md`, `AGENTS.md`, settings, a skill), on the integration branch
  after the ticket that needs it has merged, and only on the user's own word. Never assign one to a subagent or carry
  one on a ticket branch: a subagent cannot see the user's answer, so it stops, and so does the merger after it.

## Tracker

- Root fills in the tracker location, read command, authorized scope and run identity here before dispatch. Every track verifies that location and reads the current ticket and notes there, even from another worktree. Stop and tell root if unavailable or inconsistent.
- Root owns claims, start, evidence notes, release and closure. Other agents report evidence by tracker ID, including remaining joint checks. A merge alone is not acceptance. The ledger records execution checkpoints; the tracker decides availability.

## Toolkit

- Build, test, check, commit and merge only through `scripts/ipe.ps1` of the repo-toolkit
  skill (see [repo-toolkit scripts/README.md](../repo-toolkit/scripts/README.md)), which must be installed beside
  implement-spec. The repo's `.repo-toolkit.psd1` (`.kiro/repo-toolkit.psd1` and the old `.kiro/implement-spec.psd1` are still read)
  configures it, plus its `.local.psd1` overlay for machine values. When it lacks a job, add the job to the toolkit
  instead of writing a one-off script.
- From zsh, bash or sh, call the toolkit as `<repo-toolkit>/scripts/ipe <Command> ...`, by its path. The wrapper adds
  `-NonInteractive` and closes stdin; a command line kept in a shell variable is not split into words by zsh.
- In zsh, quote globs and separators: `--include='*.cs'`, `echo '====='`. Unquoted, each stops the whole command line.
  To read several files in one call, use `Show-Files -Paths 'a,b'`, which prints each under a header.
- Publish a project for an end-to-end try with `Publish-Project`, into a directory outside the repo.
- Commit only with `Commit-Change`. A directory in `-Paths` stands for its changed files.
- Search worktrees and paths outside the workspace with `Search-Worktree`.

## Implementation and repairs

- **Change impact.** For behavior changes and each repair batch, explore first, then add or refresh a few lines in the existing handoff before editing tests or implementation. State what changes for which callers, what must hold and what stays out of scope. Group equivalent cases; update consequential assumptions as they change. Proceed without routine approval; raise unresolved decisions as usual.
  - **Structure:** Find affected callers and implementations. Prefer semantic references from the declaration when available; inspect actual uses. Supplement with text search for indirect paths such as generated bindings, SQL, configuration and scripts. Fall back to search and source reads if navigation is unavailable, partial or empty. An empty result alone cannot establish that there are no callers.
  - **Behavior:** Trace each materially different path to its observable outcome. What can succeed independently? Which failures can coexist? Can an early return, cancellation or cleanup hide another result? Use project standards and realistic caller scenarios. Name the protective tests, gaps and an observation that distinguishes each material regression from correct behavior or a failure for the wrong reason.
- **Enforcement changes only.** In that note, state the rule, where it takes effect and which operating assumptions it relies on. Name an outcome observable independently of the guard and a negative control that would expose lost enforcement. Prefer checking what the consumer actually used over listing possible overrides. Distinguish supported mistakes from deliberate circumvention without narrowing any security or acceptance requirement.
- **Fix the cause.** A verified finding establishes the problem, not the proposed solution. For related findings, identify the shared guarantee before patching. Where was it lost, and which callers need it? If the current representation cannot express it or several callers reconstruct the same decision, use `codebase-design` to reconsider ownership and the interface. Prefer an existing owner when it fits. Keep the repair within the approved contract and trace each finding through the fix.

## Checks

- **Ready for review:** build and run focused checks (`Invoke-Focused` builds by default) plus the ticket's
  required sensitivity checks. During repairs repeat affected checks, not the whole suite.
- **Ready to merge:** after review and repairs clear, run `Invoke-FullCheck` once on the final clean reviewed HEAD
  against the agreed base. Check the record's head, path, base, clean state and result. A failed gate stays failed
  until a full check passes. A focused rerun never substitutes for it. Keep separate post-merge checks.
- If an untouched test fails, rerun it alone (`Invoke-Focused` or `Repeat-Tests`) and record both results and load.
  Diagnose and record intermittent failures. If a fix changes the candidate, update the pinned report with the
  failure, review the delta and require a new full pass.
- Run no full check while your own end-to-end run or a load test is running.
- Run a batch of focused runs (several test classes, isolated reruns, a red→green pair, a mutation sweep) inside one
  hold of the build lock.
- Count warnings from a non-incremental build and compare the set against a stored baseline file, not a number in
  prose. `Invoke-FullCheck` does this through `Compare-Warnings`.
- A test project that skipped tests it needs (database, containers, a service) has not passed. The full check
  (`Invoke-FullCheck`) reports skips per project and fails on any skip the run did not plan for.
- Give every test command its own timeout, shorter than the tool call's timeout, so a hang fails the run instead of
  killing the script mid-step. Every toolkit command does this, with the limits from the config's `Timeouts`.

## Verification window

- **Scheduling:** Advance independent lanes through implementation, review and repair as soon as eligible. A pending merge in another lane is not a dependency. Serialize only the verification window and operations that actually share an exclusive resource or require a predecessor's result.
- Before final checks, root verifies both checkouts are clean and the reviewed candidate contains the current integration tip. Announce the reserved branch, ticket, integration SHA and candidate SHA/tree; record them in the existing ledger. Queue unrelated merges and edits to that checkout (including docs). Other worktrees can continue. This is coordination, not a Git lock.
- Recheck the pins and clean state before merging. On drift, stop the merge, preserve results, reconcile the delta and repeat invalidated review and checks. Keep exact-tree requirements even for docs. Release the window after the merge and required post-merge checks, or explicitly abandon it and record why if blocked or pausing. Release is not acceptance. Recheck before reserving again.

## Verification evidence

- **Required** checks come from the spec, acceptance criteria, owner decisions and project rules. Missing, failed or invalid required proof holds the affected gate. **Investigative** probes answer a specific open question. Report their results separately, including missing observations and limits. If a probe fails, use other valid evidence or retry only if the question still matters. A failed probe is neither a failed product check nor a pass. Hold acceptance for an unresolved material risk or unproven requirement, not merely an absent optional capture.
- Before working logs can be reused or deleted, archive each final attempt's relevant files with `Save-VerificationEvidence` under the private run directory. Separate candidate, integration and retry results. Link the returned manifests in the existing handoff or ledger. Use fresh working paths, never redirect output into an archive, and leave finalized manifests unchanged. An archive proves which bytes were saved, not that a check passed.

## End-to-end evidence

- Run the final end-to-end (native) evidence once, after the last review verdict and the integration-tip merge. Before
  that, at most one smoke run of a new scenario on one host.
- Build a candidate only for the commit you will run.
- Measure timings only for a target the ticket or design names.
- Start a new driver or scenario from the run's shared driver template, not from another ticket's copy.
- A ticket split into tracks runs on one candidate at a time: the code track builds it, pins it by source tree, and
  hands the pin to every host track. A code change makes a new candidate, and every track reruns on it.

## Mutations

- Name a mutation only for a claim whose tests could not run red first; a red-first run is the sensitivity proof.
- A mutation's RED stays valid while its mutated line and the assertions that turned it red are unchanged. Cite it
  with an applicability line; never rerun the set as a final pass.
- Rerun only affected records. A record is affected in two cases: its `find` line, or the line its mutation would
  produce, is in a hunk the change adds, removes or rewrites, or the record itself was re-pointed
  (`Invoke-Mutations -AffectedSince <base>` selects these); or the change edits an assertion in a test the record's
  filter names (name those with `-Only`). A changed fixture, helper, call site or signature in a test class, a new
  test in it, and an edit elsewhere in the record's file do not make a record affected.
- During the verification window, before ready to merge, run `Compare-MutationBaseline -Worktree <candidate> -Integration <clean integration> -Base <reserved SHA> -Feature <candidate slugs>` once across the tracked inventory. Add `-Required 'feature:id,...'` for additional required records, including those protecting changed assertions. Check both reported pins. Block new, changed, in-scope or affected discrepancies and incomplete comparisons. Account for historical failures separately under project policy; they are neither passes nor authority to ignore an affected guarantee. Preserve the report. Applicability never replaces sensitivity checks. Keep `Merge-Ticket`'s feature check.
- Check a ticket's mutations into the repo's mutation spec directory in the ticket's last code commit, in a form the
  run's mutation runner reads (file, original text, mutated text, expected match count, test filter), so mergers
  rerun them instead of rewriting them. The runner is `Invoke-Mutations`, and the record format is its front matter
  (../repo-toolkit/scripts/README.md). Run it with `-CommitVerdicts <Id>` so the verdict lines are committed with
  the run, not left for a second commit by hand.
- A mutation run restores every file byte for byte in a `finally`, runs each test under its own timeout, and ends by
  checking the tree is clean. A run killed from outside skips its `finally`: after any timeout or kill, restore and
  check the tree before doing anything else (`Invoke-Mutations -RestoreOnly`, then `Stop-TestHosts -Path <tree>`).

## Reviews

- Root supplies this file and the pinned diff. Reviewers inspect read-only and report to root. If a finding needs
  executable proof, root arranges a separate isolated worktree and a capable worker for focused repros or mutations.
  Never run a mutation in another worker's tree.
- While a reviewer runs, keep working or end your turn, and let its notification wake you. If the notification
  arrives without the report, read the reviewer's output file.
- A review in the implementer's own context is a self-check, not a review. A ticket's independent review comes from
  root (the `code-review` skill, `max --max-findings all`), outside the implementer's context.
- Root records the project's review acceptance rule and follow-up procedure here before dispatch. Apply them to
  every review, including repairs. Preserve the verdict; record each disposition and reason separately, with
  repair evidence or a verified tracker ID where required. Only root writes follow-ups. Hold closure if required tracking is missing.
  Without a project disposition policy, fix every confirmed finding before merge unless the user records an exception.
  Mergers stop on unresolved blockers.
- **Bounded repairs:** batch the requested changes. Root runs `code-review repair --base <last-reviewed-sha>
  --findings <prior-report> <repaired-sha>` once per batch with the assigned IDs and focused evidence. Use one
  fresh independent reviewer to check all fixes and challenge the affected guarantees across callers, not a new
  level review. Preserve the original findings and append dispositions. For a new architectural decision, materially expanded scope, changed integration base
  or invalid prior coverage, require a full review of the affected area against the current base instead.
- **Convergence:** stop the repair loop when every blocker has an independently verified resolution and no new
  blocker remains. Record non-blocking follow-ups under the project policy; they do not start another round.
  An unchanged head needs no repeat review and cannot clear an outstanding blocker by itself.
- **Recurring defects:** when a second review round finds a verified product defect in the same mechanism, root compares fixing the underlying rule or representation with another local patch before dispatching that repair. Follow the mechanism across review stages in the run, even if the first repair passed. Cite the earlier findings and the choice in the existing repair brief. A local fix can still be right. Unrelated work continues.
- **Repeated checker changes:** before extending a checker again, name the required outcome an ordinary test, real caller or platform check still misses. If none, keep the simpler proof. Preserve mandatory checks and unique regression coverage. A hypothetical way around a checker doesn't by itself establish a product defect.
- **Two unsuccessful rounds:** count a completed repair batch that leaves or introduces a blocker as one failed
  round for that gate. Record the count, IDs, head and evidence in the ledger; a resume, new ID or changed reviewer
  does not reset it. After two, stop automatic repairs on that lane. Reassess the cause and record a changed
  approach before any further attempt. Take misunderstood requirements to the owner. For conflicting verdicts,
  request targeted independent adjudication with both arguments and the disputed evidence. If unresolved, pause.
  Never waive a blocker to meet a round limit.

## Handoff and messages

- Keep your handoff as the implement-spec skill's SKILL.md step 4 says; root checks it at each gate.
- A message can arrive twice: act on a numbered decision once.

## Research notes

- One file per question; each claim is marked `verified (<how>)` or `unverified`. Treat an unverified claim as a
  question: run a spike or ask root before building on it.

## Merges and waiting

- Merge with `Merge-Ticket`, which carries out the next three rules. A conflict stops it with the merge in progress:
  resolve, stage, then run `Merge-Ticket -Continue`. It stops the same way (exit 3) when a mutation record no longer
  matches the merged tree, which happens when two tickets were each valid alone: re-point the records it names so
  each mutates the same behaviour, stage them, and run `Merge-Ticket -Continue`. It writes the verdict lines of the
  records it reruns into the merge commit.
- Merge with `git merge --no-ff --no-commit` and resolve each conflict by hand; commit only after the check passes,
  and `git merge --abort` on failure, so a failed check never leaves a commit on the integration branch. `-X theirs`
  and `-X ours` silently drop your own edits.
- When the merged tree equals the source branch's HEAD tree and the source's handoff records a passing full check on
  that HEAD, record "verified by the implementer at <sha>" and skip the redundant pre-commit check. Otherwise run it once.
  Always perform separate post-merge verification required by the project on the integration branch.
- A merger reruns only the checked-in mutations whose files the merge changed relative to the source HEAD; on a
  tree-equal merge that is none. Each must still go red, except a record declared `control`, which must survive.
- Run long jobs (checks, builds, end-to-end runs) in the foreground from a script, with per-command timeouts. Use
  background jobs or a Monitor only where the run's rules file says the harness supports them.
