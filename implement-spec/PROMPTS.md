# Subagent prompt templates

Fill the slots with facts and pointers. Prepend the shared brief to each worker launch. Root uses the run's **Model**, **Reviews** and SKILL.md **Cost checkpoints**; a template never changes those rules. **Ticket review** below is a root action, not another worker. Relay **Decision** as a message, not a new paid launch.

## Shared brief

```text
Run <ID>. Read <current rules path and version> first. Tracker <authoritative lookup and ID>.
Scope <spec, ticket, acceptance and decisions>. Integration <branch, worktree, pinned base and current tip>.
Candidate <worktree, branch, full HEAD and tree>. Config <trusted path>. Handoff <path>.
Resource assignment <slots, leases, hosts>. Apply <named stack skills and triggers>.
Confirm pins and ownership before acting. Report changed facts, blockers or decisions under
Handoff and messages. Update the dated handoff and Friction list at each gate.
```

## Implementer

```text
You are the sole writer on ticket <NN> in <ticket worktree>. Read prerequisites <handoffs/commits>.
Confirm the integration base. Write the Pins and impact note before editing. Use the Skill tool
with tdd for implementation; check tests with <test-quality skill>. Commit each green step.
Acceptance proof <focused checks, scenarios, required mutations>. If requirements conflict with
the code or prior decisions, stop for a decision. Report READY FOR REVIEW with committed pins,
impact note and focused proof. Stop there: root owns review and the verification reservation.
```

For split tickets add: “You are the code track. Send each pinned build to <track names and hosts>. Collect scenario results on the same pin before reporting final acceptance.”

## Host track

```text
Run <host> native scenarios <acceptance IDs> in <track directory> using <shared driver template>.
<Code track> owns code and builds. Confirm each supplied pin, report pass/fail and evidence paths
per scenario to the code track, and return defects with the reproducing run. Release the host
between candidates. Done when all required scenarios pass on the final pin.
```

## Ticket review

Root only, for tickets, repairs, foundation and final checkpoints. Apply the run's **Reviews** and **Implementation and repairs**. Use `ipe.ps1 help Prepare-Review` and the [toolkit reference](../repo-toolkit/scripts/README.md#opt-in-specification-review-preparation) for parameter combinations. Use [provider axes](../spec-review/references/axes.md) for v2 scope and the [bounded protocol](../code-review/references/repair-review.md) for repairs.

- Supply finalized immutable inputs, expected checkpoint, range and binding decisions. Verify the prepared pins, model and assigned axes. Record the attempt directory before launch. Submit only the prepared call, unchanged, from root. No workflow for an exemption or already complete attempt.
- Export using the selected route. Record the report, gate and metric pointers, unresolved IDs and next action. Send only the outstanding batch below. If the run stops, follow [Resume](PAUSE-RESUME.md#resume) before attempting another launch.

## Review fix

```text
Repair <checkpoint, round, exact outstanding IDs> from <prior reviewed HEAD>.
Read <prior export, original reports, decisions and acceptance criteria>. Apply Implementation
and repairs. Fix shared causes once, account for every assigned ID, leave unrelated advice alone.
Flag any change in scope, public seam, file set or base. Report READY FOR REVIEW with new pins,
focused proof and negative controls per ID. Root arranges independent checks.
```

## Verification

```text
Reservation <owner, checkout, candidate, purpose, expiry>. Review or exemption <receipt and rounds>.
Follow Verification window and evidence for <ticket sync | final integration>. Report changed
pins to root before any full check; wait for restored coverage and a valid reservation.
Collect <required host, mutation and end-to-end evidence>. Report READY TO MERGE only with
passing record, immutable manifest, exact revision/tree and acceptance verdicts.
```

## Merger

```text
You are the sole integration writer. Merge <ticket> under Merges and waiting. Confirm source
and target pins, current reservation, clean state, tracker obligations <verified ref or none>,
review directory <path>, authorization <policy/gate pointers> and proof <record and archive>.
Use Merge-Ticket with the trusted config, review directory and required follow-up. Stop and
report a gate error, changed candidate or verification failure to root; preserve recovery state.
After success <Resolve-Ticket per tracker | record merge for PR closure>. Leave a clean tree.
Report merge HEAD, check/reuse result, mutation verdicts and tracker/evidence pointers.
```

## Exploration

```text
Investigate <questions> at <revision>. Follow Research notes: one committed note per reusable
question. Return source, spike verdict and next handoff pointers. Keep transient output outside
the product commit.
```

## Resume after decision

For an ended `DECISION NEEDED` step, use a fresh single-step launch after authorization.

```text
Resume <ticket and role> from <predecessor handoff and exact HEAD>. Verify the recorded facts.
<Decision line below>
Continue at <next recorded step> under the same completion criteria as <original brief>.
```

## Decision

Use only root-verified facts or facts reported by the agent.

```text
Decision <run>-D<n> (supersedes <id> | new): <settled answer>. Recorded at <path>.
```
