# Baseline rules

Rules version: 2.6
Model: <model id>

Start every run's rules file from these, then add the run's concrete commands, build slots, hosts and paths. Each
line came from a retro of an earlier run. The rules file is the single source of truth for the run.

## Model

- Root passes the `Model:` value above as `modelId` on every `run_workflow` launch: implementers, mergers, ticket,
  cross-ticket and final reviews, and investigations. A recipe without per-step models uses the launch `modelId` for
  every step.
- A resumed root whose default model differs keeps launching with the `Model:` value. Only a rules-file edit changes it.

## Tracker and scope

- Root records the tracker location, read command, run identity, authorized scope, integration branch and exact base
  revision before dispatch. Every worker reads the current ticket from that pinned location and stops if the tracker is
  unavailable or inconsistent.
- Root owns claims, release, evidence notes and closure. A dependency outside authorized scope can block work but does
  not authorize implementation. The tracker decides ownership and closure; the ledger records execution checkpoints.
- After each merge and on resume, root recomputes the frontier from the scoped ticket graph. A ticket is eligible only
  when it is in scope, unclaimed, and all blocking tickets are resolved or explicitly waived by the user.
- Root names the fixed foundation wave at run start: the earliest resolved prerequisites that block the most scoped
  tickets. Sharing a downstream ticket alone does not make two tickets foundation work. Review foundation interactions
  after the wave merges.

## Pins and impact

- Record the integration base, candidate branch, candidate HEAD, source tree, reviewed base and reviewed head as full
  commit IDs. A branch name, moving worktree, or uncommitted tree cannot satisfy an exact-pin gate.
- Before editing, the implementer writes a change-impact note naming affected callers, interfaces, existing tests,
  compatibility risks, and the focused evidence that will prove the change. Reviewers challenge the note; it never
  narrows review scope.
- When several findings share a cause, repair the cause once and re-check every affected finding. Do not tailor a patch
  to one example or silently expand scope. After two unsuccessful repair rounds, pause for reassessment.

## Rules file

- The rules file is the single source of truth. Prompts point to it and add only the ticket's facts; a prompt that
  needs a different behaviour changes the rules file (with a dated log entry) instead of saying it in the prompt.
- Give the rules file a version line, bumped on every edit. Agents re-read it before reporting and name the version
  they followed.
- Every rule names the command, script or check that carries it out. A rule nobody can run is a wish. Name a toolkit
  command and point to `ipe.ps1 help <Command>` for its parameters instead of restating them.

## Toolkit

- Build, test, check, commit and merge only through `.kiro\skills\repo-toolkit\scripts\ipe.ps1`, the repo-toolkit
  skill (see [repo-toolkit scripts/README.md](../repo-toolkit/scripts/README.md)), which must be installed beside
  implement-spec. The repo's `.kiro/repo-toolkit.psd1` (the old name `.kiro/implement-spec.psd1` is still read)
  configures it, plus its `.local.psd1` overlay for machine values. When it lacks a job, add the job to the toolkit
  instead of writing a one-off script.
- Commit only with `Commit-Change`.
- Search worktrees and paths outside the workspace with `Search-Worktree`.

## Checks

- A failure in a test the diff does not touch: rerun that test alone, record both results and the load, and add it to
  the run's known-intermittent list (`Invoke-Focused`, or `Repeat-Tests` to rerun it several times). Rerun the full
  check only when the focused rerun fails too.
- One full check per verified state; a second only after a failure.
- `READY FOR REVIEW` is the focused-check gate: the ticket HEAD is committed, focused tests and checks pass, and the current handoff records the exact base, candidate HEAD and source-tree pins. Do not run `Sync-Integration` or `Invoke-FullCheck` before independent review.
- After the final ticket-review or repair round, inside the reserved verification window, the implementer synchronizes the current integration tip and runs `Invoke-FullCheck` exactly once on that final candidate. `READY TO MERGE` requires its passing record and immutable evidence tied to the exact candidate pins.
- If synchronization or conflict resolution changes ticket-owned source or tests after the last review, the old review and focused proof are invalid. Run the appropriate review or repair and focused verification before the final full check; do not claim that the old review covered the changed candidate.
- "Changes ticket-owned source or tests" means: a conflict in a file the ticket changes, however it was resolved (to either side, or to a result identical to the reviewed file); any edit of such a file after the sync merge; a file of the ticket in a folder the integration branch removed or renamed, or a file the integration branch added to a folder the ticket removed or renamed, which git's merge moves or stops on (a clean move counts too); or anything else committed after the last reviewed head. A file that both the ticket and the integration branch changed and that `Sync-Integration` merged without a conflict does not count: each side was reviewed, and the full check tests the combined file. A sync that brings in only other tickets' files keeps the review too, and so does a bounded repair round that starts at the last reviewed head. Files the review excluded (`Review.Exclude` or `-Exclude`: lock files, generated bundles, visual baselines and the like) are outside these rules and outside the review gate's content checks: a later change to one does not invalidate the review, and the gate does not stop it. To see the shared files before the sync, with `<review base>` the merge base the ticket review was cut from: a file listed by both `git diff --name-only --no-renames <review base> <integration tip>` and `git diff --name-only --no-renames <review base> <last reviewed head>` is one, unless the review excluded it. A repo whose config sets `Review.ReviewCleanMerges = $true` reviews every shared file, clean merge or not.
- `Merge-Ticket -ReviewDir` enforces the two rules above by content and refuses with `Ipe.ReviewGateInvalid` (scripts README "Review gate"). It accepts a cleanly merged shared file only once the integration branch's change to it is in the ticket branch, so a shared file always needs the sync first. The review that always restores coverage is a full review of the synced branch cut from the integration tip (`Prepare-Review -Base <tip> -Head <ticket head>`, without `-PriorRunDir`), exported as the next round. After a sync, an escalated repair (`-Full -Escalation base-changed`) does too when the ticket has finding IDs to check; export both of its runs, because its bounded patch then leaves the merged files out (`patch_limited` in its `params.json`) and the gate does not count that run without the full one. After a hand rebase that touched a file the ticket changes, or when a fix of several commits is rewritten after its repair round, only the full review from the tip does.
- Run no full check while your own end-to-end run or a load test is running.
- Run a batch of focused runs (several test classes, isolated reruns, a red→green pair, a mutation sweep) inside one
  hold of the build lock.
- Count warnings from a non-incremental build and compare the set against a stored baseline file, not a number in
  prose. `Invoke-FullCheck` does this through `Compare-Warnings`.
- A test project that skipped tests it needs (database, containers, a service) has not passed. The full check
  (`Invoke-FullCheck`) reports skips per project and fails on any skip the run did not plan for.
- Give every test command its own timeout, shorter than the tool call's timeout, so a hang fails the run instead of
  killing the script mid-step. Every toolkit command does this, with the limits from the config's `Timeouts`. Call
  `New-TicketWorktree`, `Invoke-FullCheck`, `Merge-Ticket` and `Sync-Integration` with a tool-call timeout of at least
  1800000 ms, so the tool call outlives the toolkit's own limits.

## End-to-end evidence

- Run the final end-to-end (native) evidence once, after the last review verdict and the integration-tip merge. Before
  that, at most one smoke run of a new scenario on one host.
- Build a candidate only for the commit you will run.
- Measure timings only for a target the ticket or design names.
- Start a new driver or scenario from the run's shared driver template, not from another ticket's copy.
- A ticket split into tracks runs on one candidate at a time: the code track builds it, pins it by source tree, and
  hands the pin to every host track. A code change makes a new candidate, and every track reruns on it.

## Verification window and evidence

- Root reserves a verification window for one exact candidate revision. Do not start overlapping full checks or mutate the
  candidate while the window is open. A reservation records owner, checkout, revision, purpose and expiry in the ledger.
- The post-review verification window is the only place the implementer performs the final `Sync-Integration` and
  `Invoke-FullCheck` pair. Root reserves it at the last reviewed head. The sync is the window's first step and the one
  change allowed in it: its result is the final candidate, so record that HEAD in the reservation before the full check
  and change nothing after it. Confirm the candidate HEAD, tree hash, clean state, reviewed base/head and evidence paths
  before the full check; archive its passing record and immutable evidence for that exact revision before reporting
  `READY TO MERGE`. The candidate may differ from the reviewed head only by the sync merge, and in files the review
  excluded, which the gate's content checks do not cover ("Checks").
- Required evidence proves the acceptance criterion on the pinned tree. Investigative probes can expose uncertainty but do
  not satisfy acceptance. Archive logs and reports with `Save-VerificationEvidence`; the archive is an immutable snapshot,
  while the command result and verdict remain separate evidence.
- Before the final full check, confirm the candidate HEAD, tree hash, clean state, review base/head and evidence paths. If a
  pause or crash occurs, reconcile those facts against Git and runtime state before reusing a result.
- If synchronization or conflict resolution changes ticket-owned source or tests after the last review, reconcile the pins,
  invalidate the old review and focused evidence, and complete the appropriate review or repair plus focused verification
  before the final full check. Never treat a stale reservation or unpinned log as proof.

## Implementation and repairs

- Implement one behavior at a time through the existing TDD and public seams. Trace affected callers and existing tests
  before changing behavior. Keep focused evidence tied to the candidate HEAD.
- A ticket implementer reports `READY FOR REVIEW` only after the committed ticket HEAD passes focused checks and the
  handoff records exact base, head and source-tree pins plus the current handoff. This report is not a full-check gate;
  `Sync-Integration` and `Invoke-FullCheck` wait until the final review or repair round is complete.
- A repair batch names the finding IDs, prior report, exact base/head, patch hash, focused checks, and any negative control.
  The IDs are only the round's blocking and decide IDs (see "Reviews"), plus IDs root promoted and every blocking or
  decide ID still open from an earlier round; deferred and follow-up findings never go to a repair review. An ID a
  round leaves out stays open, because Merge-Ticket carries it forward. For each decide ID it does
  not fix, the implementer writes `- <ID>: <why it stays>` under `## Dispositions` in its handoff, and root passes the
  handoff as `-Evidence` to `Prepare-Review`, so the bounded reviewer judges each disposition. New findings of a repair
  review are gated the same way as a full review's, so a cleanup remark on a fix commit never opens another round.
  Use one independent bounded reviewer (the `code-review-repair` recipe). Escalate to a full review only on one of these
  **escalation conditions**:
  (a) the repair changes files outside the previously reviewed diff's file set;
  (b) the repair adds a new public seam (a new exported function, command or public API);
  (c) the base was rewritten or the integration branch changed beneath the review.
- Root records which condition applied with `Update-Ledger -AppendNote`, using the note `Prepare-Review` prints.
- A repair review's scope is the bounded reviewer's job. Never tell angle finders of a full review to re-verify repairs.
- `Prepare-Review` (`ipe.ps1 help Prepare-Review`) carries this out: with `-PriorRunDir` it prepares the bounded review,
  it refuses a full review of a repair without `-Full -Escalation <condition>`, and it checks conditions (a) and (c).
  Condition (b) is root's judgment and needs `-EscalationNote`. An escalated preparation writes the full review and the
  bounded review together. A fix that merged the integration tip counts as (c), and its full review starts at that tip.
  Pass `-Integration <integration worktree>` with every repair preparation: `Prepare-Review` refuses a repair range that
  merges a commit not already in `-Base` without it, and treats a merged commit as a sync only when the integration
  branch has that commit. Any other merged commit is part of the repair and is reviewed with it. `-Integration` is the
  tree where the integration branch is checked out, a worktree of the ticket's repository as for `Sync-Integration`;
  the ticket's own tree and a separate clone are refused, and so is `-Integration` on a full review.
- A ticket review is converged when no blocking or unresolved decide ID is open and no new blocking finding appeared.
  Deferred findings never keep a ticket open; they stay in `<run dir>\deferred-findings.md`.

## Mutations

- Affected mutation selection is evidence-based: `Invoke-Mutations -AffectedSince <ref>` considers changed hunks, removed
  lines, and changed record files, then narrows with `-Only`. Stale records remain skipped. Before a merge, validate all
  active and control records against the staged merged tree; a mismatch leaves the merge in progress with exit 3 until
  the record is re-pointed or marked stale and `Merge-Ticket -Continue` validates it again.
- Merge-time mutation verdicts are appended to checked-in records and staged with the merge commit when the records are
  tracked. Fast-forward paths do not write verdicts. Preserve script records, project filters, restore journals, and
  clean-tree guarantees.
- A mutation's RED stays valid while its mutated line and the assertions that turned it red are unchanged. Cite it
  with an applicability line; never rerun the set as a final pass.
- Check a ticket's mutations into the repo's mutation spec directory in the ticket's last code commit, in a form the
  run's mutation runner reads (file, original text, mutated text, expected match count, test filter), so mergers
  rerun them instead of rewriting them. The runner is `Invoke-Mutations`, and the record format is its front matter
  (../repo-toolkit/scripts/README.md).
- A mutation run restores every file byte for byte in a `finally`, runs each test under its own timeout, and ends by
  checking the tree is clean. A run killed from outside skips its `finally`: after any timeout or kill, restore and
  check the tree before doing anything else (`Invoke-Mutations -RestoreOnly`, then `Stop-TestHosts`).

## Reviews

- Give your reviewer this file. A reviewer works in its own clone or worktree, runs mutations and repros with the
  focused filter of the affected tests, and reports to the implementer that started it.
- While a reviewer runs, keep working or end your turn, and let its notification wake you. If the notification
  arrives without the report, read the reviewer's output file.
- A review in the implementer's own context is a self-check, not a review. A ticket's independent review comes from
  root (`code-review-8`, medium, cap `all`), which can start workflows when its subagents cannot.
- Every finding is still listed (cap `all`); only the gate decides what blocks a merge. Root exports each round with
  `Export-ReviewFindings -Ticket <NN> -DeferredFile <run dir>\deferred-findings.md -Out <run dir>\reviews\<NN>\<round>.md`,
  which writes a `Gate:` line on every finding and the round's gate file. A round is `<n>.md`; when one round has a full
  and a bounded run (an escalated repair), they are `<n>-full.md` and `<n>-repair.md`. The **gate** comes from the
  finding's category (code-review `references\output.md`) and verdict alone, with no severity judgement:
  - correctness group (`correctness` and every slug not listed below) and CONFIRMED: **blocking**, fixed before merge;
  - correctness group and PLAUSIBLE: **decide**, fixed within the ticket's acceptance criteria or kept with a
    disposition that the bounded repair reviewer checks; an unresolved decide ID blocks the merge;
  - correctness group and `unverified (sweep)`: **deferred**, recorded, not blocking;
  - cleanup group (`reuse`, `simplification`, `efficiency`, `altitude`), any verdict: **deferred**, recorded in
    deferred-findings.md and not fixed in the ticket, even when it is easy; step 7 or 8 of the skill fixes them;
  - `test-coverage`, any verdict: **follow-up**, not blocking. Before the merge, root files one follow-up ticket in the
    tracker per source ticket, grouping all its test-coverage findings, and records it with
    `Update-Ledger -AppendNote 'follow-up <ref> for test-coverage <IDs>'`;
  - `conventions`, any verdict: **deferred**, never fixed in the run, not even at the final review. They stay in the
    Conventions section of deferred-findings.md for /retro, which turns repeated ones into analyzer or .editorconfig
    rules.
- Root may promote any finding to blocking: it records the reason with `Update-Ledger -AppendNote`, lists the ID as
  blocking in the "Review fix" prompt and passes it in the next repair round's `-FindingIds`. An implementer never
  demotes a finding. Merge-Ticket sees the promotion of a deferred or follow-up finding only through that later round's
  check, so root runs the round before it launches a merger; no tool enforces a promotion that no later round checks.
- Pass repair IDs as the finding IDs of the gate files (`C01`) or with the repair prefix (`medium-1:C01`); Merge-Ticket
  compares the part after the last `:`. A check closes the item of the most recent earlier round with that ID, so root
  checks a reused ID once per round that holds it.
- A blocking or decide ID closes only through a later round whose check for it is RESOLVED; an ID that no later round
  checks stays open, and a later full run that reuses an ID raises a new finding, not a resolution.
  `Merge-Ticket -ReviewDir <run dir>\reviews\<NN> [-FollowUpTicket <ref>]` reads the round files and refuses the merge
  while one is open. Its parameters are in `ipe.ps1 help Merge-Ticket`; the gate table, round files and file formats
  are in the repo-toolkit scripts README, "Review gate".
- Root prepares every ticket review with `Prepare-Review` and passes the `run_workflow` call it prints unchanged.

## Handoff and messages

- Keep your handoff as the implement-spec skill's SKILL.md step 4 says; root checks it at each gate.
- A message can arrive twice: act on a numbered decision once.
- A step launched as a single-step workflow (for example an `agent://wf-coder` implementer or review-fix pass) that
  needs a user decision does not wait for it. It writes the question in its handoff (the options, its recommendation,
  the facts it verified, its next step), commits only gated work, reaches a safe point (PAUSE-RESUME.md "Pause"), and
  ends with `send_message` severity `success` and a report that starts `DECISION NEEDED` and names the handoff path.
- Root then sets the ticket's ledger state to `decision needed`, asks the user, and starts a fresh step with PROMPTS.md
  "Resume after decision". Root never sends a decision into a completed step's session.
- This form applies only to single-step workflow launches. A step inside a multi-step recipe keeps the `warning`
  behaviour for a decision needed, because a `success` there would advance the next step as if the work were done.
- Blockers and failures are reported as before.

## Research notes

- Write one committed Markdown note per question when a discovery is reusable beyond the current transient spike. Every claim
  is marked `verified (<how>)` or `unverified`; a verified claim names the exact source or command and the revision/tree
  pin that produced it. Include the question, the claim, the evidence pointer, and the handoff pointer a later implementer
  should read. Commit reusable notes with `Commit-Change`; do not commit raw scratch output.
- Transient spike output, temporary probes, run ledgers, workflow logs, and handoffs stay outside the product commit or
  untracked. They remain pointers in the ledger or handoff, not copied into prompts or committed as research.
- Treat an unverified claim as a question: run a spike or ask root before building on it.

## Merges and waiting

- Merge with `Merge-Ticket`, which carries out the next three rules. A conflict stops it with the merge in progress:
  resolve, stage, then run `Merge-Ticket -Continue`.
- Merge with `git merge --no-ff --no-commit` and resolve each conflict by hand; commit only after the check passes,
  and `git merge --abort` on failure, so a failed check never leaves a commit on the integration branch. `-X theirs`
  and `-X ours` silently drop your own edits.
- When the merged tree equals the source branch's HEAD tree and the source's final post-review full-check record covers
  that exact HEAD, `Merge-Ticket` reuses the record and runs no redundant full check. Otherwise it runs the normal check
  once. The record's reusable dirty-path rule ignores only configured `Commit.DenyNames` matches; ordinary untracked
  paths and denied names or segments not configured remain invalidating.
- A merger reruns only the checked-in mutations whose files the merge changed relative to the source HEAD; on a
  tree-equal merge that is none. Each must still go red, except a record declared `control`, which must survive.
- A merger always passes `-ReviewDir <run dir>\reviews\<NN>`, plus `-FollowUpTicket <ref>` when the ticket has
  test-coverage findings. Set `Review.RequireGate = $true` in the repo-toolkit config, so Merge-Ticket refuses to run
  without `-ReviewDir`. The review gate is a hard stop: `Ipe.ReviewGateOpen` (exit 1) merges nothing, and the merger
  reports the open IDs to root instead of fixing them. `Ipe.ReviewGateInvalid` (exit 1) is the same hard stop when the
  rounds do not cover the change being merged: the merger reports its message, and root sends the ticket back for the
  review round the message names. A merger never prepares, exports or edits a review round.
- After the final ticket review or repair round, and only inside the reserved verification window, an implementer brings the
  current integration tip into its branch with `Sync-Integration`, which reruns the seed `Install` when the merge changes a
  `package.json` or `package-lock.json`, then runs `Invoke-FullCheck` exactly once on that candidate. A conflict exits 3
  with the merge in progress: resolve, stage, then run `Sync-Integration -Continue`. If the merge or its resolution
  changes ticket-owned source or tests ("Checks" defines when), stop for the appropriate review or repair and focused
  verification before the full check.
- Run long jobs (checks, builds, end-to-end runs) in the foreground from a script, with per-command timeouts. Use
  background jobs or a Monitor only where the run's rules file says the harness supports them.
