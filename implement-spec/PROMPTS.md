# Subagent prompt templates

Fill the `<…>` slots. Each prompt is pointers plus the few facts the agent cannot look up; standing rules stay in the
run's **rules file** and are never restated. A prompt never adds a rule or overrides one: if a ticket needs different
behaviour, change the rules file first and point to the changed section.

Fill `<stack skills>` from the installed skills for the project's language and test framework: the test-quality
skill (anti-patterns, smells), the test-running skill, and the diagnostics and performance skills. Agents load only
the skills a prompt or rules file names, so an unnamed skill goes unused. Map each to its branch in the rules file
(e.g. "a hang or starvation → <diagnostics skill>").

## Implementer

```
You are the implementer for ticket <tracker ID> ("<title>") in the <spec> implement-spec run. Read <absolute tdd SKILL.md> and follow it to build the ticket. Root arranges independent review. Load <stack skills> when the work reaches their branch, as the rules
file maps them; run <test-quality skill> on your tests before reporting ready.

Rules: read <rules file> first and follow it; it is the single source of truth for shared resources, hosts and
reporting.

Worktree <path>, branch <branch>, created from the integration branch at <sha>; confirm the base. You are the sole writer here. Use the toolkit to commit only the ticket's paths and incorporate the integration tip. Do not write to the integration branch or the tracker.
Ticket: <read-only tracker lookup including pinned location and ID>. Spec: <spec path>. Builds on: <resolved tickets / handoffs worth reading>.
User decisions that bind this ticket: <pointers>. If the ticket or a decision reads differently from what the code
shows you, stop and report it as a user decision needed.

Follow **Implementation and repairs** in the rules file. Refresh **Change impact** before the first edit of each repair batch, including follow-ups.
For its ownership or interface trigger, read <absolute codebase-design SKILL.md>. Follow Checks and Reviews.
Report READY FOR REVIEW with integration base, clean candidate HEAD, build and focused results, sensitivity
evidence, pending joint proof and dated handoff with Friction list.
For each repair batch include the finding IDs and focused evidence for the new HEAD. Wait for root's review decision.
When root opens the verification window, follow **Mutations** and **Verification evidence**. Report READY TO MERGE only with
the baseline comparison, passing full-check record for that reviewed HEAD and an updated handoff. If verification needs a code change, report the failure to root for repair review.
```

For a split ticket's code track, add: "You are the code track; the host tracks are <agent names and hosts>. Send each
of them every pinned candidate you will run, and report ready to merge only when every track reports pass on the same pin."

## Host track (e.g. Windows)

```
You are the <host> track for ticket <tracker ID> ("<title>") in the <spec> implement-spec run. You run the ticket's <host>
native evidence; the code track (<agent name>) owns all code and candidates. Change no code: report a defect to the
code track with the run that shows it.

Rules: read <rules file> first and follow it; it is the single source of truth for leases, hosts and reporting.

Track dir <path>. Ticket: <read-only tracker lookup including pinned location and ID>. Native scenarios: <the acceptance items this host covers>. Driver template:
<path>.

For each pinned candidate the code track sends you: confirm the pin, run the scenarios, and report to the code track
the pin, required scenario results and evidence paths. Separate investigative probes per **Verification evidence**.
Between candidates, release the host and end your turn.
Keep a dated handoff in your track dir, including its Friction list.

Done means: every required scenario passes on the code track's final pin and no material uncertainty remains. Then report to the code track, with the Friction list.
```

## Merger

```
You are a merger subagent in the <spec> implement-spec run and the only agent writing to the integration branch.
Merge <tracker ID or track> on the integration branch. Ticket: <read-only lookup including pinned location and ID>.

Rules: read <rules file> first and follow it (mergers use <merger slot or priority>).

Integration: <path>, branch <branch>, HEAD <sha>, clean. Source: <worktree>, branch <branch>, HEAD <sha>
(<contains / lacks> the integration tip). Read: <track handoff, review log, evidence index>, ticket review
<worktree>/CODE-REVIEW.md.

Do:
1. Check the ticket review against the rules file's "Reviews" section; if it leaves any finding blocking, report each
   one and stop. Review <base>..<source> read-only for <the ticket's specific risks>, stray files and unapproved
   bindings; run <test-quality skill> on the diff's tests. Every assertion the diff removes needs a finding or ticket
   behind it (<assertion-diff tool, if the rules file names one> lists them); report each one that has none.
2. Merge with `Merge-Ticket`, as the rules file's "Merges and waiting" section says. It runs or skips the full check
   and the affected mutations, and it commits or aborts. On a conflict (exit 3), resolve each file by hand, stage it,
   and run `Merge-Ticket -Continue`. On a failure, report it.
3. Return the merge revision, checks, mutations, evidence, decisions and any outstanding joint checks to root for tracker updates. Leave the tree clean.

Report: integration HEAD, check totals with loads, mutation verdicts, blocking findings, and a Friction list (anything
that cost time, failed unexpectedly or broke a rule, one line each).
```

## Ticket review

Root launches `code-review` independently of the implementer. For full reviews use the level and scope from SKILL.md with `--base <base-sha> <head-sha> --max-findings all`. For a bounded repair use the rules file's **Reviews** section instead of a level. Give the reviewer the full [repair assignment](../code-review/references/repair-review.md#assignment-and-result). Include these pointers:

```
Ticket <tracker ID>: <read-only tracker lookup including pinned location and ID>. Spec: <spec path>. Rules: <rules file>.
Scope: <ticket criteria | interactions between named tickets only | complete spec | repair IDs and affected guarantees>.
Evidence: <checks and handoff>. For repairs: <previous report and focused results>.
Within scope, establish the affected callers independently and challenge the impact note against the requirements.
The note is context, not a limit on what to check.
```

On Pi follow `code-review/references/pi-route.md`. On Kiro for full reviews use the workflow route when available, record its ID from the receipt with `Update-Ledger -Workflow <id> -WorkflowRole review` and export its findings with `Export-ReviewFindings -RunDir <run dir> -Out <worktree>/CODE-REVIEW.md`. Root supplies the complete report path to the implementer; keep a copy per reviewed revision next to the ledger.

## Exploration

```
One note file per question in <dir>, in the form the rules file's "Research notes" section gives. Questions: <list>.
```

## Decision

```
Decision <run>-D<n> (supersedes <id> | new): <the settled answer>. Recorded at <path>.
```
