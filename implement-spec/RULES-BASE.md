# Baseline rules

Rules version: 3.1
Model: <model id>
Review route: v2

Root copies this file beside the ledger. Fill in the model, concrete commands, trusted toolkit/config paths, build slots, shared lock and lease protocol, hosts, run directory, tracker lookup, decision log and budget. Resolve skill-relative links to installed absolute paths in the copy. Map stack skills to their triggers, including test quality, test running, diagnostics and performance. Workers follow the run copy.

## Model

With `Review.ExecutionSha256` follow [the pinned execution route](HARNESSES.md). Explicit role targets replace the single model for those roles. Check the actual coordinator, endpoint, model and effort before dispatch. No ambient defaults, pools, automatic escalation or fallback. On Pi use Durable only for v2; use the same profile, gate and recovery obligations without Kiro-specific commands.

For single-model Kiro runs root sets `modelId` from `Model:` on every `run_workflow` launch, including reviews, investigations and mergers. Use `-Rules` with the pinned rules snapshot for review preparation. Verify the prepared model before dispatch. A resumed root keeps the recorded model, not its own default.

## Tracker and scope

- Pin run ID, tracker identity and read command, authorized spec and tickets, decisions, integration branch and full base before dispatch. Stop if the authoritative tracker is unavailable or inconsistent. Root owns claims, release, evidence and closure; the ledger records execution, not tracker authority.
- Recompute the frontier after each merge and on resume. Require in-scope, unclaimed work, all blockers resolved or explicitly waived by the user, and applicable foundation holds released. An external blocker grants no implementation authority.
- At start name the fixed prerequisite wave and downstream IDs, or record why there is none. Look for early prerequisites with the most dependents. A common downstream ticket alone does not establish a shared foundation. Reserve the dependency holds now, not after dispatch.

## Rules file

- Bump `Rules version:` on every edit and log date, reason and decision separately. Preserve prior snapshots. Read the current rules before reporting and name the version followed. Prompts supply facts, not exceptions. Turn a twice-broken rule into a mechanical check.
- Root alone records numbered user decisions. A proposed change in scope, meaning, model, review policy or budget is not approval. Record the answer and affected work before continuing. Keep policy and evidence separate.

## Toolkit

- Build, test, check, commit and merge through the installed sibling repo-toolkit's `scripts/ipe.ps1`. Use `ipe.ps1 help <Command>` and the [scripts reference](../repo-toolkit/scripts/README.md). Use the pinned `.kiro/repo-toolkit.psd1` (legacy `.kiro/implement-spec.psd1`) and machine `.local.psd1` overlay or approved run-specific config. Use `Search-Worktree` outside the workspace and `Commit-Change` for commits. Add missing operations to the toolkit rather than inventing one-off alternatives.
- Respect run and cross-run resource holders. Acquire the named build slot, host and device leases under the recorded protocol before use. Record owner and expiry, release at safe points, and confirm abandoned ownership before reassignment. A verification reservation is not a resource lease.

## Pins and impact

- Record worktree, branch, full base and HEAD commit IDs and Git tree hash at every gate. A moving branch, uncommitted tree or investigation is not proof.
- Before editing, write a change-impact note: callers, interfaces, existing tests, compatibility risks and focused proof. Challenge the note against the actual diff; it is not a scope limit. Implement one behavior at a time through public seams with TDD. Keep mutation and focused proof tied to HEAD.

## Impact analysis

- **Change impact.** For behavior changes and each repair batch, explore first, then add or refresh a few lines in the existing handoff before editing tests or implementation. State what changes for which callers, what must hold and what stays out of scope. Group equivalent cases; update consequential assumptions as they change. Proceed without routine approval; raise unresolved decisions as usual.
  - **Structure:** Find affected callers and implementations. Prefer semantic references from the declaration when available; inspect actual uses. Supplement with text search for indirect paths such as generated bindings, SQL, configuration and scripts. Fall back to search and source reads if navigation is unavailable, partial or empty. An empty result alone cannot establish that there are no callers.
  - **Behavior:** Trace each materially different path to its observable outcome. What can succeed independently? Which failures can coexist? Can an early return, cancellation or cleanup hide another result? Use project standards and realistic caller scenarios. Name the protective tests, gaps and an observation that distinguishes each material regression from correct behavior or a failure for the wrong reason.
- **Enforcement changes only.** In that note, state the rule, where it takes effect and which operating assumptions it relies on. Name an outcome observable independently of the guard and a negative control that would expose lost enforcement. Prefer checking what the consumer actually used over listing possible overrides. Distinguish supported mistakes from deliberate circumvention without narrowing any security or acceptance requirement.
- **Fix the cause.** A verified finding establishes the problem, not the proposed solution. For related findings, identify the shared guarantee before patching. Where was it lost, and which callers need it? If the current representation cannot express it or several callers reconstruct the same decision, use `codebase-design` to reconsider ownership and the interface. Prefer an existing owner when it fits. Keep the repair within the approved contract and trace each finding through the fix.

## Checks

- `READY FOR REVIEW` means the committed candidate passes focused tests and applicable deterministic checks, with current handoff, impact note, pins and evidence paths. Include applicable formatting, links, generated-artifact or script checks for mechanical work. Neither `Sync-Integration` nor `Invoke-FullCheck` belongs to this step.
- Batch focused runs, isolated reruns, red/green pairs and mutation sweeps under one build lock. For an unrelated test failure, rerun that test alone with `Invoke-Focused` or `Repeat-Tests`; record both results and load in the known-intermittent list. Investigate a repeated failure. A focused pass does not turn a failed full-check record into a pass.
- Count warnings from a non-incremental build against the stored baseline via `Compare-Warnings`. Missing required services, database or containers and unplanned skips do not pass. Run no full check alongside your own load or end-to-end run.
- Use per-command timeouts shorter than the tool-call timeout. For `New-TicketWorktree`, `Sync-Integration`, `Invoke-FullCheck` and `Merge-Ticket` allow at least 1800000 ms and outlive the configured toolkit timeouts. Run long jobs in the foreground from a script unless the run explicitly supports background jobs or a Monitor.

## Reviews

### Select once

New runs default to **v2**. Pin the route before dispatch and configure a private absolute `Review.PolicyRoot` in the trusted base config outside the checkout, unique per run. An explicit legacy override requires a numbered decision and version bump. Root owns this directory and the trusted config used for every preparation, gate and merge, including retries and `-Continue`. Confirm the effective config in each worktree; stop on a mismatch. Keep `Review.RequireGate = $true` for both routes. Keep legacy configs free of `PolicyRoot`. Missing assets, budget pressure or a failed gate never select a fallback.

For legacy use **Legacy only** instead of the v2 ticket, checkpoint, foundation and final sections. The shared checks, verification window, tracker and recovery rules apply to both routes.

Preserve existing runs. Change routes only prospectively at a clean ticket boundary by numbered user decision: finish or explicitly close in-flight rounds, reconcile outstanding obligations, retain paid evidence and prior versions, and pin the new policy/config before the next claim. Never migrate an active repair or use rollback to approve failed work.

### V2 ticket selection

Record expected risk at dispatch. At `READY FOR REVIEW`, reconcile against the **whole** committed range, including deletes, both sides of moves, config and generated files. Apply the strongest applicable requirement, including repository restrictions. Elevate uncertain material risk or ask. If an audit is requested, use at least `ticket` rather than combining it with a single-round exemption. Skill and tooling edits are neither automatic exemptions nor automatic audits.

| Minimum | When |
| --- | --- |
| `none` | Explicitly approved, mechanically eligible low-risk change only. Use the exact approved reason: `DocumentationOnly`, `GeneratedMetadata`, `Formatting` or `ReportingHelper`. Confirm the toolkit path restrictions and semantic eligibility. |
| `ticket` | Ordinary behavioral changes, scoped tooling or instructions not eligible for exemption. |
| `sensitive` | Auth, money or data integrity, concurrency, public contracts, critical infrastructure, protected paths, or changes to enforcement such as locks, dispatch, evidence and merge authorization. |

### V2 checkpoint loop

Use the toolkit reference for [preparation](../repo-toolkit/scripts/README.md#opt-in-specification-review-preparation) and [export, repair and authorization](../repo-toolkit/scripts/README.md#v2-review-gate-opt-in). Keep `spec-review` and `code-review` installed beside the toolkit. Use the prepared provider instructions, not a second reviewer brief.

1. Root records the required minimum, reason, decision, run/checkpoint ID and exact base/head **before** launch. Keep each attempt decision immutable and distinct from the coordinator's checkpoint policy. Snapshot absolute spec, ticket set, rules, binding decisions, impact note and focused evidence; preserve their paths and hashes. Never pin a live handoff or mutable tracker page. Refresh affected inputs when sources change.
2. `Prepare-Review` with the required profile and decision. For `none`, supply the matching reason; require a valid receipt and no launch. Otherwise root launches the printed request unchanged after the skill's cost check. Workers are independent and read-only; an implementer self-check never substitutes. Wait for all assigned results. For interrupted work use PAUSE-RESUME.md. An explicit comprehensive audit is supplementary only: prepare `audit` on the same full candidate and import via `-V2Audit` after required coverage. Never add it automatically.
3. `Export-ReviewFindings` for each completed attempt, including an exemption. Use consecutive `<PolicyRoot>\reviews\<id>\<n>.md` paths. Pin the gate digest in order in `<PolicyRoot>\<id>.json`. Preserve earlier rounds, actions and obligations. A valid exemption goes straight to verification, not a synthetic clean review. Missing, stale, mismatched or incomplete evidence stops progress.
4. Use the exported classifications. Fix blockers; ask the user about disputed scope or material risk. Record a reasoned, numbered `dispose` only for a decision, or `promote` to make an advisory blocking. Set `after_round` to the latest completed export at the time of the decision. Never dispose a technical blocker. Carry unresolved IDs into **Implementation and repairs**. No automatic cleanup pass. Keep other suggestions in `advisory-findings.md` for one closing report, outside implementation unless separately authorized. If tracker policy requires follow-up, group optional coverage items per checkpoint, file and verify the reference, record it and supply `-FollowUpTicket`.
5. On convergence, use the checkpoint's required verification below. Bind the actual authorized pins, ordered digests, actions, follow-up requirement and applicable manifest to the root policy. Require `Test-ReviewGate` with matching `-Checkpoint ticket|foundation|final`, ID, worktree, full base/head and review directory. `Ipe.ReviewGateOpen` means resolve obligations; `Ipe.ReviewGateInvalid` means restore evidence or coverage. Neither permits release. A later full review does not close earlier findings.

### Foundation

After the wave merges, record which remaining tickets rely on shared contracts, state, harnesses, fixtures or lifecycle and what could break. If reliance creates cross-ticket risk, hold those consumers and run the v2 checkpoint loop with `foundation` over the integration base through the merged tip, naming downstream tickets with `-Downstream`. Require a passing foundation gate before release; it uses focused proof, not a redundant release full check. If not needed, record why and what final review must cover before releasing dependents. Unrelated ready work may proceed. Recheck moved pins before release.

### Final

Classify the entire integrated change, not the last ticket. Use a distinct final ID. Product work requires `integration` (Spec and Standards) from original base through final tip, with all tickets, decisions, applicable standards and tooling context. Include shared harnesses, capture/replay boundaries, fixtures, configuration, duplicate helpers and conflicting assumptions, especially if foundation review was folded in. For eligible documentation-only work use a fresh authorized `none`; for other low-risk tooling use scoped `ticket`, for enforcement `sensitive`. Set the final integration policy's `require_sensitive` boolean explicitly. For mixed product and enforcement changes or protected paths set it true: export sensitive then integration over the full range on identical final pins. Refresh both after a change. Never substitute an audit or foundation for final coverage.

Run the checkpoint loop, then verify the final integration candidate under reservation. After fixes re-run affected end-to-end and joint acceptance and check every evidence pin mechanically. Require the final gate, including the passing full-check archive, before PR readiness or main-merge approval.

### Legacy only

Keep the pinned v1 workflow and [legacy review gate](../repo-toolkit/scripts/README.md#review-gate). Root prepares medium ticket reviews, high cross-ticket review after the fixed wave and the existing final `code-review` on integration, uncapped. Export all rounds with `-Ticket` and `-DeferredFile` to `deferred-findings.md` and the legacy review directory. Apply the v1 categories, grouped test-coverage follow-ups, promotion rules and previously authorized cross/final cleanup batches. Preserve the v1 round naming and content-based clean-sync rules, including `Review.Exclude` and `Review.ReviewCleanMerges`. Do not interpret these artifacts as v2 coverage.

## Implementation and repairs

- Before reviewing a shared checkpoint, designate its pinned source checkout. Keep that exact checkout for replay and bounded fixes. For integration repairs, serialize writes: one implementer works on an isolated repair branch in the reviewed checkout, then hands off to the sole merger. Verify the resulting integration tip under the required checkpoint, not just the repair commit. Stop if the source path, history or ownership cannot be preserved.
- Root sends one implementer the prior reports and exact outstanding IDs, including promoted and still-open earlier IDs. Repair shared causes once, recheck every affected ID and preserve acceptance scope. Return committed pins, patch, focused evidence and negative controls or why inapplicable. Stop for the user on scope expansion.
- Root prepares one independent bounded `code-review-repair` against the prior reviewed head, using `-PriorRunDir`, `-PriorReport`, `-FindingIds`, `-Evidence` and the separate integration checkout for ticket sync detection. Follow the [repair protocol](../code-review/references/repair-review.md). Only `RESOLVED` closes a checked ID. Export new findings under the same gate. Pause after two unsuccessful rounds for reassessment. Require a numbered user decision to proceed; record `reassess` with `after_round` on the pinned history before another attempt. Preserve all open IDs and earlier attempts.
- Escalate for `outside-files`, `new-seam` (root supplies the public API rationale) or `base-changed`. Record the printed note and show the cost checkpoint. Use `-Full -Escalation` as documented. V2 prepares only the bounded worker: export it first, then separately prepare fresh full-range profile coverage on that repaired head. A new public seam needs `sensitive`, plus any applicable foundation or integration axes. Stop on unprovable continuity.
- Legacy only: include unresolved decide IDs and handoff `## Dispositions` in bounded evidence for independent judgment; export both full and bounded runs prepared together on escalation. Preserve v1 IDs and prior obligations.

## Verification window and evidence

- Root reserves one exact checkout and candidate in the ledger with owner, revision, purpose and expiry. No overlapping full checks or edits. For a ticket, the only allowed change is the initial post-review `Sync-Integration` to the current tip. Resolve sync conflicts by hand, stage and `Sync-Integration -Continue`. Record new pins before proceeding. For final integration verify the actual tip, not a self-sync.
- If coverage changes, stop before the full check, secure the checkout, release or renew the reservation, refresh impact and focused proof and return to root. **V2 requires exact base and HEAD even after a clean sync**; no excluded-path shortcut. Preserve old obligations. For a moved exempt candidate, stop and reassess eligibility. Preserve the old exemption and authorization outside the active rounds, record supersession and obtain a fresh pinned decision before preparing the replacement single-round checkpoint. Never reset a history containing findings. Legacy follows its content gate; changed ticket-owned source, tests or conflict resolutions require refreshed proof and coverage.
- Confirm clean state, exact base/HEAD/tree, review and evidence paths. Run `Invoke-FullCheck` once on the final candidate; reuse only an already qualified passing record on that exact state. Another run requires failure or invalidation. Archive `last-full-check.json`, logs and required acceptance proof via `Save-VerificationEvidence` for the full revision. Record manifest path, digest and actual verdict separately. Probes do not satisfy acceptance. Report `READY TO MERGE` only with passing proof and immutable evidence. A stale reservation or unpinned log never qualifies.

## End-to-end evidence

Run final natives after review and synchronization, with at most one earlier smoke of a new scenario on one host. Build only the intended commit. Use the shared driver template and measure only specified targets. One pin at a time: the code track hands the candidate to host tracks. After a code change every track reruns on the new candidate. Record scenario verdicts and evidence paths per host.

## Mutations

- Use `Invoke-Mutations -AffectedSince <ref>` for changed hunks, removed lines and changed records; narrow with `-Only`. Skip stale records. Check mutation records into the configured spec directory with the last code commit using the toolkit front matter (file, original, replacement, match count and filter). Reuse a RED only with an applicability note showing the mutated line and assertions are unchanged.
- Restore files byte for byte in `finally`, use per-test timeouts and verify clean state. After a kill or timeout restore first with `Invoke-Mutations -RestoreOnly`, then `Stop-TestHosts` and check the tree. Preserve scripts, filters and restore journals.
- Validate active and control records against the staged merge. A mismatch stops with exit 3. Correct or explicitly stale the record under the applicable review rules before continuing. Tracked verdict lines belong in the merge commit; fast-forward paths do not write them.

## Handoff and messages

- Maintain the dated handoff in SKILL.md step 4. Act on each decision ID once. A single-step launch needing a decision records options, recommendation, verified facts and next step, commits only gated work, reaches a safe point and ends with `send_message` severity `success` starting `DECISION NEEDED` and naming the handoff. Root asks the user and starts a fresh **Resume after decision** step. Inside a multi-step recipe use `warning` instead, so the recipe does not advance. Report failures as failures.

## Research notes

Commit one Markdown note per reusable question. Mark each claim `verified (<how>)` with exact source or command and revision/tree pin, or `unverified` pending a spike or decision. Include question, evidence and next handoff pointers. Keep scratch output, ledgers, logs and handoffs outside product commits.

## Merges and waiting

- Only the merger writes integration. Verify both pins, trusted config, required tracker reference, clean state and passing evidence. Account for removed assertions against approved findings or ticket scope and flag stray files or unapproved bindings; this is a handoff check, not a second review. Always use `Merge-Ticket -ReviewDir <run dir>\reviews\<id>` with any required `-FollowUpTicket`, including continuation. Stop and report either gate error unchanged. Never edit policies, exports or rounds as merger.
- Preserve the toolkit's no-commit trial and abort-on-failure safeguards. Never choose a blanket conflict side. For legacy hand resolution, stage and `Merge-Ticket -Continue`. V2 must match the authorized staged tree: return changed resolutions to the source for review and verification, not an integration-side bypass.
- `Merge-Ticket` reuses a passing source record only for the identical HEAD and tree-equal merge; reusable dirty paths ignore only configured `Commit.DenyNames`. Otherwise retain normal verification and affected mutations relative to source HEAD. Required mutations must go red, controls survive. Resolve via the tracker only after success and leave the integration tree clean.
