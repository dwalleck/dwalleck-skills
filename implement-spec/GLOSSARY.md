# implement-spec workflow glossary

These terms describe an implementation run, not the product being built. The [skill instructions](SKILL.md#steps) define the work sequence.

## Scope and dependencies

**Authorized scope**: The tickets the user authorized for this run. A dependency outside the scope can block work without authorizing the orchestrator to implement it.

**Frontier**: The unassigned, unblocked tickets in scope that can start now. Recompute it after each merge and after resuming a run.

**Foundation ticket**: An early prerequisite for several later tickets. It is a run role, not a tracker type, priority, or permanent label.

**Foundation wave**: The fixed set of foundation tickets selected at run start. It determines when root must decide whether downstream work needs a foundation gate. Hold affected consumers until the decision and any required gate pass.

**Foundation review**: An independent review of interactions among foundation tickets, including shared formats, contracts, and decisions.

**Joint acceptance**: Evidence that two or more changes work together. A ticket may merge while joint acceptance remains open.

## Execution and recovery

**Orchestrator (root)**: The agent responsible for dispatch, tracker updates, independent reviews, and acceptance decisions.

**Lane**: A unit of work that can progress or pause independently, usually one ticket.

**Track**: A division of responsibility within a ticket when verification spans hosts. The code track owns changes; host tracks verify the same candidate.

**Run ledger**: The out-of-repository record of decisions, active work, revisions, and outstanding evidence. The tracker remains authoritative for ownership and closure.

**Handoff**: A dated worker account of its worktree, checks, outstanding changes, and next action.

**Research note**: A committed, one-question Markdown record of a reusable system discovery. Each claim is marked
`verified (<how>)` or `unverified` and points to its exact source or command, revision/tree pin, evidence and next handoff.

**Transient handoff**: Uncommitted or out-of-repo run state such as spike output, logs, ledgers and handoffs. It is a
pointer for resumption, not durable product knowledge and not a substitute for a research note.

**State card**: A short summary of the run's state that `Get-StateCard` prints into root's session after compaction: rules version and model, integration pins, active ledger rows, decision IDs, and the files to re-read before acting.

**Pin**: An exact commit or tree identifier tying a review, build, or test result to the checked source. A moving branch name is not a pin.

## Review and acceptance

**Review route**: The run's pinned rules for preparing and enforcing reviews. Legacy uses v1 gate files. V2 uses an independently configured coordinator policy and replays pinned evidence.

**Profile**: Required review coverage at a checkpoint. `ticket`, `sensitive`, `foundation` and `integration` have distinct [axes](../spec-review/README.md#assignment). An explicit audit supplements rather than replaces them.

**Exemption**: A `none` decision validated against the full candidate and permitted paths. It waives reviewer dispatch, not focused proof, verification or authorization.

**Attempt**: One execution, including a failed or cancelled one. Resume preserves its billing identity; a paid retry gets a distinct ID. A review round is a numbered export that can retain axes from earlier attempts.

**Budget hold**: A coordinator stop on new paid dispatch for one run. Unknown charges are not zero. Neither a hold nor a warning changes required coverage.

**Gate**: A condition required before a transition, such as focused checks before review or a full check before merge.

**Verdict**: A reviewer's assessment of evidence for a finding or repair. A confirmed finding is not automatically a blocker.

**Disposition**: A documented resolution of a decision finding. In v2, `dispose` cannot waive a technical blocker. `promote` makes a concern blocking. Each decision takes effect after its recorded round.

**Repair batch**: A set of fixes reviewed against the last reviewed revision and the original finding IDs.

**Escalation condition**: One of the three reasons a repair needs fresh full-range coverage in addition to bounded checks: files outside the previously reviewed diff's file set, a new public seam, or a base or integration change beneath the review. Root records which one applied.

**Convergence**: The point at which every blocker has an independently verified resolution and no new blocker remains. Required follow-ups and verification still apply.

**Verification window**: The reserved period in which the pinned candidate is checked and merged. A stale reservation must be reconciled before more checks or a merge.

**Verification evidence**: Immutable snapshots of logs and reports tied to a full revision. A snapshot records bytes and hashes; it does not replace the test verdict.

**Change-impact note**: A pre-edit note naming affected callers, interfaces, tests, and compatibility risks. Reviewers challenge it; it does not limit review scope.

**Shared repair cause**: A common defect or assumption behind multiple findings. Repair the cause once, then re-check every affected finding rather than applying example-specific patches.
