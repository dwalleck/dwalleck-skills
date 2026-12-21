# 05 — Adopt risk-based orchestration and cost checkpoints

**Blocked by:** [01](01-cost-accounting.md), [04](04-review-gates.md). · [Spec](./README.md)

As root, I need a short decision process for dispatch, review, verification and recovery, not instructions to reconstruct the review engine on each ticket.

## Deliverable

Update `implement-spec/SKILL.md`, `RULES-BASE.md`, `PROMPTS.md` and `PAUSE-RESUME.md`. Keep one authoritative policy; point to toolkit help for command mechanics and provider references for reviewer instructions. Keep the new route selectable for verification before ticket 06 enables it by default.

## Implementation checkpoint

Updated the four coordinator documents. [Rules 2.7](../../../implement-spec/RULES-BASE.md#reviews) keeps legacy as the new-run default pending ticket 06. The run copy selects the route. No hook, provider, toolkit or live run configuration changed in this ticket.

Manual v2 walkthroughs (instructions, not live launches):

| Case | Required path and stop condition |
| --- | --- |
| Wording in `docs/note.md` | Confirm approved `DocumentationOnly` against the whole diff, focused checks, `none` preparation and receipt export, zero reviewer launches. Sync, verify, archive and gate. A changed pin cannot reuse the exemption. |
| Ordinary behavior, one repair | `ticket` → export → batch outstanding IDs → independent bounded check with focused and negative evidence → append digest. Once resolved, reserve, sync and verify once on the unchanged pin. Advice remains in the backlog. |
| Interrupted sensitive review | Inspect unfinished workflow and reconcile billing. After confirmed stop, retain `ticket`, prepare only missing `correctness` from the latest directory. A paid retry gets a new attempt ID. No merge until both results validate. |
| Shared harness | Hold consumers while unrelated eligible work proceeds. Record rationale, review downstream compatibility on merged pins, release only after the foundation gate. If no reliance, record the skip and final scope before release. |
| Budget reached before final | Show summary, hold new paid work, preserve policy, evidence and open state. Reconcile at resume. Only after budget authorization proceed to the required two-axis product review and final proof; no downgrade. |

Checked all 16 Markdown links and heading targets, state-card prompt headings, legacy-only routing and absence of automatic audit/cleanup instructions in v2 prompts and recovery. `git diff --check` passed. `Run-SelfTests.ps1 -Sequential -Name` filters `Test-StateCard*`, `Test-UpdateLedger*`, `Test-Metrics*`: 15/15 Windows 11 via Parallels, 14/15 macOS. `Test-StateCardHookFilesParseAndRunQuietlyForAnUnregisteredSession` compares a Windows backslash path to a native slash path on macOS; reproduced separately on an unchanged `git archive HEAD` copy. No paid workflow. End-to-end fixtures and default selection remain ticket 06.

## Acceptance criteria

- [x] At run start pin tracker, scope, branch, base, policy, decisions and budget. Identify shared foundations and applicable standards once; refresh changed sources. Maintain the existing frontier, run ledger, worktree isolation, leases and user decision protocol.
- [x] At dispatch classify risk; at committed candidate preparation reconcile it against actual changes. Use approved `none` for eligible low-risk work, `ticket` for ordinary behavior and `sensitive` for auth, financial/data integrity, concurrency, public contracts and critical infrastructure. Elevate uncertain material risks or ask. Tooling and skill edits do not automatically require an audit or qualify for an exemption.
- [x] Route every candidate through focused checks and policy preparation. For exempt work go directly from the validated exemption to verification. Otherwise root launches the prepared assignment, exports results, resolves decisions, batches blocking repairs and respects the retry limit. No automatic cleanup wave. Report advisory work once, outside the run unless separately authorized.
- [x] Reserve the existing verification window, sync after review, refresh invalidated coverage and focused proof, run the full check once on the final candidate and archive immutable evidence. Preserve the merger, tracker resolution and clean-tree reuse rules. No exemption waives applicable checks.
- [x] Replace unconditional foundation review with a recorded decision based on shared contracts, state, harnesses or lifecycle relied on by remaining tickets. When required, gate dependent dispatch on a passing foundation result; unrelated ready work may continue. Do not release dependents before deciding.
- [x] Product specs receive the two-axis final integration review. Eligible documentation-only specs may end with a validated exemption. For low-risk tooling use a scoped review when warranted; for enforcement changes require targeted correctness coverage. Apply the strongest applicable requirement for mixed scope. Reserve comprehensive audits for explicit requests. Revalidate affected end-to-end proof after final fixes before PR readiness or main-merge approval.
- [x] Record costs and show the checkpoint summaries from 01. Preserve the original policy, workflow/attempt IDs, completed axes, open findings, exemptions, verification reservation and accounting state across pause, compaction and resume. Do not rerun paid work or count it twice.

## Verification

Walk through an exempt wording edit, ordinary ticket with one repair, sensitive dual review interrupted after one result, conditional foundation with an unrelated ready ticket, and budget pause before final review. Search all role prompts and recovery instructions for obsolete mandatory eight-finder launches, cleanup passes and contradictions with the v2 gate.
