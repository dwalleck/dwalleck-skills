# Subagent prompt templates

Fill the `<…>` slots. Each prompt is pointers plus the few facts the agent cannot look up; standing rules stay in the
run's **rules file** and are never restated. A prompt never adds a rule or overrides one: if a ticket needs different
behaviour, change the rules file first and point to the changed section. Every prompt carries exact tracker, scope,
integration-base, candidate-head and source-tree pointers; never use a moving branch where a gate requires a pin.

Launch each prompt as its own `run_workflow` call with `modelId` set to the rules file's `Model:` value (rules file
"Model"). A step that needs a user decision reports it as the rules file's "Handoff and messages" section says; the form
differs between single-step launches and steps inside a multi-step recipe.

Before implementation, point the worker at the rules file's **Pins and impact** section and require a change-impact note
covering affected callers, interfaces, tests, and compatibility risks. Before independent review, require focused evidence tied
to the committed candidate pins. Reusable discoveries belong in committed, one-question research notes with exact source/command
and revision pointers; transient spikes, logs and handoffs stay outside the product commit. After the final review or repair
round, point the worker at **Verification window and evidence** and require the post-review `Sync-Integration`, one
`Invoke-FullCheck`, its passing record and immutable evidence for the final candidate.

Fill `<stack skills>` from the installed skills for the project's language and test framework: the test-quality
skill (anti-patterns, smells), the test-running skill, and the diagnostics and performance skills. Agents load only
the skills a prompt or rules file names, so an unnamed skill goes unused. Map each to its branch in the rules file
(e.g. "a hang or starvation → <diagnostics skill>").

## Implementer

```
You are the implementer for ticket <NN> ("<title>") in the <spec> implement-spec run. Use the Skill tool with `tdd`
to build it<, and `<review skill>` for review>. Load <stack skills> when the work reaches their branch, as the rules
file maps them; run <test-quality skill> on your tests before reporting ready.

Rules: read <rules file> first and follow it; it is the single source of truth for shared resources, hosts and
reporting.

Worktree <path>, branch <branch>, created from the integration branch at the full <sha>; confirm the base. Ticket:
<read-only tracker lookup including pinned location and ID>. Spec: <spec path>. Builds on: <resolved tickets / handoffs
worth reading>. You are the sole writer in this worktree. Before editing, write the change-impact note required by
**Pins and impact**.
User decisions that bind this ticket: <pointers>. If the ticket or a decision reads differently from what the code
shows you, stop and report it as a user decision needed.

Done means: the ticket's checkboxes are met with evidence tied to the committed candidate HEAD, focused tests and checks
pass, and your handoff is current with the change-impact note, verification paths, and Friction list. Report READY FOR
REVIEW with the exact integration base, candidate HEAD and source-tree pins. This gate does not run `Sync-Integration`
or `Invoke-FullCheck`. After the final review or repair round, inside root's reserved verification window, synchronize the
current integration tip and run `Invoke-FullCheck` exactly once on that final candidate. If synchronization or conflict
resolution changes ticket-owned source or tests (the rules file's "Checks" section says when: a conflict in a file the
ticket changes always counts, a shared file that merged without a conflict does not), the old review and focused
evidence no longer cover the candidate; complete the appropriate review or repair and focused checks before the final
full check. Report READY TO MERGE only then, with the
passing full-check record and immutable evidence for that exact revision. Repairs name finding IDs, use the bounded
[repair-review protocol](../code-review/references/repair-review.md), and include focused evidence for the new HEAD.
```

For a split ticket's code track, add: "You are the code track; the host tracks are <agent names and hosts>. Send each
of them every pinned candidate you will run, and report ready only when every track reports pass on the same pin."

## Host track (e.g. Windows)

```
You are the <host> track for ticket <NN> ("<title>") in the <spec> implement-spec run. You run the ticket's <host>
native evidence; the code track (<agent name>) owns all code and candidates. Change no code: report a defect to the
code track with the run that shows it.

Rules: read <rules file> first and follow it; it is the single source of truth for leases, hosts and reporting.

Track dir <path>. Ticket: <ticket path>. Native scenarios: <the acceptance items this host covers>. Driver template:
<path>.

For each pinned candidate the code track sends you: confirm the pin, run the scenarios, and report to the code track
the pin, a pass or fail per scenario, and the evidence paths. Between candidates, release the host and end your turn.
Keep a dated handoff in your track dir, including its Friction list.

Done means: every scenario passes on the code track's final pin. Then report to the code track, with the Friction list.
```

## Merger

```
You are a merger subagent in the <spec> implement-spec run and the only agent writing to the integration branch.
Merge <ticket or track> and <resolve the ticket | record the merge> on the integration branch, following the form of
<earlier resolution commit>.

Rules: read <rules file> first and follow it (mergers use <merger slot or priority>).

Integration: <path>, branch <branch>, HEAD <sha>, clean. Source: <worktree>, branch <branch>, HEAD <sha>
(<contains / lacks> the integration tip). Read: <track handoff, review log, evidence index>, ticket review rounds
<run dir>\reviews\<NN>\. Follow-up ticket for the test-coverage findings: <tracker ref | none>.

Do:
1. Check the ticket review against the rules file's "Reviews" section. When the rounds have test-coverage findings,
   confirm in the tracker that the follow-up ticket exists; if it does not, report that and stop. Review
   <base>..<source> read-only for <the ticket's specific risks>, stray files and unapproved
   bindings; run <test-quality skill> on the diff's tests. Every assertion the diff removes needs a finding or ticket
   behind it (<assertion-diff tool, if the rules file names one> lists them); report each one that has none.
2. Verify that the source handoff identifies the passing post-review full-check record and immutable evidence for the
   exact source HEAD. Merge with `Merge-Ticket ... -ReviewDir <run dir>\reviews\<NN> [-FollowUpTicket <ref>]`, as the
   rules file's "Merges and waiting" section says. `Ipe.ReviewGateOpen` means the review gate is open: report each ID it
   names and stop. `Ipe.ReviewGateInvalid` means the review rounds are unusable or do not cover the change being merged
   (for example a file changed after the last reviewed head, a shared file that is not git's clean merge or not synced yet,
   or a round does not continue the one before it): report its message and stop; do not prepare or export a review
   round yourself. When the merged tree equals the source tree, `Merge-Ticket` reuses that final record and does not run
   a redundant full check; otherwise it runs the normal check and affected mutations. On a conflict (exit 3), resolve
   each file by hand, stage it, and run `Merge-Ticket -Continue`. On a failure, report it.
3. <Resolve the ticket with `Resolve-Ticket` | record the merge>, covering the merge, checks, mutations, evidence and
   decisions. Leave the tree clean.

Report: integration HEAD, check totals with loads, mutation verdicts, blocking findings, and a Friction list (anything
that cost time, failed unexpectedly or broke a rule, one line each).
```

## Ticket review

Root's own launch, not a subagent prompt. Prepare it with `Prepare-Review` (`ipe.ps1 help Prepare-Review`) and pass the
`run_workflow` call it prints unchanged (rules file "Reviews"):

- Full review: `-Worktree -Base -Head -Label -Scope -Ticket -Spec -Rules -ImpactNote -Evidence`, all paths absolute.
  `-ImpactNote` is the change-impact note itself, not a whole handoff.
- Repair review: add `-PriorRunDir -PriorReport -FindingIds -Integration <integration worktree>`; it prepares the
  bounded `code-review-repair` run. `-Integration` lets it tell a sync merge from any other merge in the repair.
  `-FindingIds` are only the round's blocking and decide IDs, plus promoted IDs and every ID still open from an
  earlier round (Merge-Ticket keeps an omitted ID open); pass the
  implementer's handoff (with its `## Dispositions`) as `-Evidence` (rules file "Implementation and repairs").
- Escalated repair: add `-Full -Escalation <condition>` (rules file "Implementation and repairs"). It prepares the full
  review and the bounded repair review together; launch both calls it prints and record the ledger note it prints.

`Prepare-Review` writes this `instructions.md` for a full review:

```
Ticket <tracker ID>: <read-only tracker lookup including pinned location and ID>. Spec: <spec path>. Rules: <rules file>.
Integration base: <full sha>. Reviewed head: <full sha>. Source tree: <absolute path>.
Scope: <ticket criteria | named interactions | complete spec | repair IDs>.
Impact note: <path>. Evidence: <focused evidence paths tied to the reviewed pins>; the post-review full-check record and
immutable evidence are added only for the final candidate in the reserved verification window.
Challenge the impact note against affected callers and requirements; it is context, not a review limit.
```

Export every round with `Export-ReviewFindings -RunDir <code-review run folder> -Ticket <NN> -DeferredFile <run
dir>\deferred-findings.md -Out <run dir>\reviews\<NN>\<round>.md`, where a round is `<n>.md`, or `<n>-full.md` and
`<n>-repair.md` for an escalated repair's two runs (rules file "Reviews"). Send the implementer the report path. After
a round with `Gate: follow-up` findings, file the ticket's one follow-up ticket for all of them in the tracker before the
merger runs, and record it with `Update-Ledger -AppendNote 'follow-up <ref> for test-coverage <IDs>'`.

## Review fix

```
Ticket <NN> review round <round>: <run dir>\reviews\<NN>\<round>.md lists every finding with its verdict and Gate line.
Ticket <NN>'s acceptance criteria (<ticket path>) bound what a fix may add. Handle the findings by gate, as the rules
file's "Reviews" section says: fix every blocking ID<, and these IDs root promoted to blocking: <IDs>>. Fix a decide ID
only when the fix stays inside those criteria; otherwise write `- <ID>: <why it stays>` under `## Dispositions` in your
handoff. Never touch a deferred or follow-up finding, even an easy one. A fix that would go beyond the criteria is a
user decision needed: report it and leave it unmade. Then report ready under the same Done means.
```

## Exploration

```
One committed research note per reusable question in <repo path>; transient spike output stays outside the commit. The note uses the form the rules file's "Research notes" section gives. Questions: <list>.
```

## Resume after decision

Launch this as a fresh single-step workflow after a step ended with `DECISION NEEDED` (rules file "Handoff and
messages").

```
You resume ticket <NN> ("<title>") in the <spec> implement-spec run after a user decision.

Rules: read <rules file> first and follow it; it is the single source of truth for shared resources, hosts and
reporting.

Worktree <path>, branch <branch>; confirm HEAD is the full <sha>. Read <predecessor's handoff path> first: it holds the
question, the facts the previous step verified and its next step.
<Decision line in the "Decision" form>

Resume at the handoff's next step under the same Done means as <the prompt the previous step ran: Implementer | Review
fix>.
```

## Decision

State only code facts that root verified or the agent reported. For a step that ended with `DECISION NEEDED`, put this
line into the fresh step's prompt ("Resume after decision"); never send it to the completed step's session.

```
Decision <run>-D<n> (supersedes <id> | new): <the settled answer>. Recorded at <path>.
```
