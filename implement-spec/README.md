# implement-spec

`implement-spec` coordinates implementation of a specification and its tickets on one integration branch. This local version is adapted from [Matt Pocock's implement-spec skill](https://github.com/mattpocock/skills/blob/main/skills/engineering/implement-spec/SKILL.md) under the MIT notice in [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). It adds the Windows/Kiro workflow and the existing PowerShell `repo-toolkit` checks.

## Workflow

1. Confirm the tracker, authorized scope, integration base, and required tools. Pin the integration revision and the source tree used for each check.
2. Read the specification and tickets, record dependencies, select the fixed foundation wave, and recompute the frontier after every merge or resume.
3. Implement eligible tickets in separate worktrees. Before editing, record a change-impact note covering callers, interfaces, tests, and compatibility risks.
4. Run focused checks, then request the independent medium `code-review-8` review against exact base and head commits. Repairs use the bounded [repair-review protocol](../code-review/references/repair-review.md). `READY FOR REVIEW` is this focused-check gate; it does not run `Sync-Integration` or `Invoke-FullCheck`.
5. After the final review or repair round, reserve the verification window, synchronize the current integration tip, and run `Invoke-FullCheck` exactly once on the final candidate. Archive immutable evidence with `Save-VerificationEvidence`, validate checked-in mutation records when the run requires them, report `READY TO MERGE`, and merge only the pinned tree. If synchronization or conflict resolution changes ticket-owned source or tests after the last review, complete the appropriate review or repair and focused checks before this final full check.
6. Reconcile joint acceptance, tracker state, the frontier, verification windows, and ownership after a pause or resume.

The local workflow uses `.kiro\skills\repo-toolkit\scripts\ipe.ps1`, `.kiro\repo-toolkit.psd1` (with the `.local.psd1` overlay), classic VSTest support, WorktreeSeed/install triggers, Checkpoint, Sync-Integration, and `Invoke-KiroSignIn.ps1`. See [SKILL.md](SKILL.md), [RULES-BASE.md](RULES-BASE.md), [PROMPTS.md](PROMPTS.md), [PAUSE-RESUME.md](PAUSE-RESUME.md), and the [glossary](GLOSSARY.md). Root prepares every review with the toolkit's `Prepare-Review`, and the compaction hooks in [hooks](hooks) print a state card (`Get-StateCard`) into root's session after compaction.

```mermaid
flowchart TD
    A[Pin tracker, scope, integration base and tools] --> B[Select foundation wave and frontier]
    B --> C[Implement ticket in pinned worktree]
    C --> D[Focused checks and change-impact handoff]
    D --> E[Independent code-review-8]
    E --> F{Blockers?}
    F -->|yes| G[Repair shared cause in a bounded batch]
    G --> E
    F -->|no| H[Reserve final verification window]
    H --> I[Sync integration tip, full check once, immutable evidence]
    I --> J{Final record and evidence valid?}
    J -->|no| G
    J -->|yes| K[Merge pinned candidate]
    K --> L[Reconcile acceptance and recompute frontier]
    L --> B
```

The [Mermaid source](implement-spec.mmd) is kept beside this overview. The workflow does not add Pi-only runners, POSIX wrappers, macOS/Parallels validation, or a root configuration migration.
