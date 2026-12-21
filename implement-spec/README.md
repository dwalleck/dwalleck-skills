# implement-spec

Coordinate a ticket graph on one integration branch using isolated worktrees, shared resource leases and independent review. Adapted from [Matt Pocock's implement-spec](https://github.com/mattpocock/skills/blob/main/skills/engineering/implement-spec/SKILL.md); see the [MIT notices](../THIRD_PARTY_NOTICES.md) for this skill and the review perspectives.

**New runs default to v2.** Existing runs keep their pinned route. The template selects the workflow; the trusted toolkit config enforces it. Standalone toolkit commands without `Review.PolicyRoot` retain legacy behavior.

## Install and start

For **Pi**, follow [first-time Pi setup](HARNESSES.md#first-time-pi-setup) and [pin the execution route](HARNESSES.md#pin-and-preflight) instead of installing Kiro hooks. Pi v2 remains opt-in; see [acceptance results](../tests/compatibility/RESULTS.md). For optional Kiro role pins or missing workflow tools, see [Kiro preflight](HARNESSES.md#kiro). No Pi dependency is added to existing Kiro runs.

1. Install the complete `implement-spec`, `repo-toolkit`, `spec-review`, `code-review` and `tdd` directories as siblings under `.kiro/skills/`. Keep `scripts`, PowerShell helpers, assets and references together at a compatible revision. Use PowerShell 7.2+, Git and Kiro with background workflow support. See [toolkit prerequisites](../repo-toolkit/scripts/README.md#requirements) for project tooling. Install the [compaction hooks](SKILL.md#compaction-root) and follow the user-only [sign-in procedure](SKILL.md#sign-in-expiry).
2. Supply the tracker, spec, authorized tickets, integration branch, model, decisions and budget to `/implement-spec`. Create a private directory per run outside the product checkout. Copy [the rules template](RULES-BASE.md) there; pin its version, route and inputs. The run copy, not a newer installation, controls an existing run.
3. For v2, use a trusted **base config** per run, not a machine `.local.psd1` overlay for review keys. Retain the project's build settings. Point every worker and root at that same config with `-ConfigPath` or `IPE_CONFIG`. Supply separate paths to concurrent runs. Example section:

```powershell
Review = @{
    RequireGate = $true
    PolicyRoot = 'C:\runs\payments-3'
    SensitivePaths = @('src/auth/*', 'eng/merge.ps1')
    ExemptPaths = @('generated/manifest.json')
}
```

`Prepare-Review` installs required provider assets in the active Kiro home and prints a launch description. Only root submits it. Preserve the default worker state directory and the pinned input files. If the provider, trusted config or evidence is unavailable, stop; never silently switch routes. See [preparation](../repo-toolkit/scripts/README.md#opt-in-specification-review-preparation) and [gate examples](../repo-toolkit/scripts/README.md#v2-review-gate-opt-in).

## Workflow

The [skill](SKILL.md#steps) defines sequence; [run rules](RULES-BASE.md#reviews) select required coverage. Use the [role briefs](PROMPTS.md), [glossary](GLOSSARY.md) and [recovery checklist](PAUSE-RESUME.md#checkpoint). This diagram shows v2. Check the [run budget](WORKFLOW-COST-REDUCTION.md) before each paid launch. An unresolved decision, stale proof or failed gate stops that transition. Other eligible work can continue independently.

```mermaid
flowchart TD
    A[Pin tracker, scope, policy, budget and base] --> R{Pinned harness}
    R -->|Kiro| S[Check workflow support and model]
    R -->|Pi| T[Check Durable, provider and model]
    S --> B[Claim eligible ticket in isolated worktree]
    T --> B
    B --> C[Impact note, implementation and focused proof]
    C --> D{Reconcile committed risk}
    D -->|Approved none| E[Validate exemption receipt]
    D -->|Ticket or sensitive| F[Run assigned axes and export]
    F --> G{Open obligations?}
    G -->|Yes| H[Decide or batch fixes and bounded checks]
    H -->|Escalated| F
    H -->|Replay| G
    G -->|No| I[Reserve window and sync]
    E --> I
    I -->|Changed pins| C
    I -->|Covered| J[Full check, archive evidence and gate]
    J -->|Pass| K[Merge and resolve]
    K --> L{Foundation decision due?}
    L -->|Yes| M[Record skip or pass downstream gate]
    M --> N{Scoped work complete?}
    L -->|No| N
    N -->|No| B
    N -->|Yes| O[Final coverage, acceptance and release gate]
    O -->|Pass| P[PR readiness or request main approval]
```

[Mermaid source](implement-spec.mmd). An approved wording-only change to `docs/setup.md` can use `none` with `DocumentationOnly`; an edit to `eng/merge.ps1` in the same diff requires sensitive coverage. An exact approved metadata path may use `GeneratedMetadata`. A reason alone never bypasses deterministic proof. See [profiles and escalation](RULES-BASE.md#v2-ticket-selection) for exceptions, including public seams. Product completion needs both integration axes. Explicit standalone `/code-review` audits retain their existing defaults.

## Existing runs, migration and rollback

For an active run, paste the [Kiro migration prompt](MIGRATION-PROMPT.md) into the current root session. It asks for a read-only plan and stops for approval before changing anything.

A run with v1 evidence stays on its pinned legacy rules and config without `PolicyRoot`. Keep its prior installed snapshot available; never replace provider assets under a running worker. For an old run without a route marker, confirm the original rules and v1 history rather than applying a new template. Resume through [PAUSE-RESUME.md](PAUSE-RESUME.md#resume).

Migration is opt-in at a clean ticket boundary. Finish or explicitly close in-flight work, reconcile open findings, tracker claims, holds and costs, and preserve all receipts, manifests, policies and workflow IDs. Record a numbered user decision, bump the rules version, specify the new model, budget, scope and effective ticket, and validate the new config before dispatch. Never mix v1 and v2 rounds or drop existing obligations. If continuity cannot be established, finish on the old route. Rollback follows the same process in reverse for **future** tickets only; it cannot approve a failed candidate. Restore the prior config and provider snapshot in a separate run context, not by deleting evidence.
