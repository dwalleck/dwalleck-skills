# implement-spec workflow

These terms describe an implementation run, not the product being built. The [skill instructions](SKILL.md#steps) define the sequence of work.

## Scope and dependencies

**Authorized scope**: The tickets the user has authorized for this run. A dependency outside the scope can block work without authorizing the orchestrator to implement it.

**Frontier**: The unassigned, unblocked tickets in scope that an agent can start now. The frontier can be empty while work is in progress or awaiting a decision.

**Foundation ticket**: An early prerequisite for multiple later tickets in this run, selected by the [foundation rule](SKILL.md#foundation-selection). It is a role in the run, not a tracker type, priority or permanent label.

**Foundation wave**: The set of foundation tickets identified at the start of a run. Unlike the frontier, it stays fixed as tickets merge and marks when to check their interactions.

**Foundation review**: A cross-ticket review of how foundation tickets work together, such as whether two components agree on the meaning of a missing value. Sharing a downstream ticket alone does not establish an interaction.

**Joint acceptance**: A requirement for evidence that two or more changes work together. A ticket can be merged but still open while that evidence is missing; joint acceptance does not by itself block either ticket from starting.

## Execution and recovery

**Orchestrator (root)**: The agent responsible for dispatch, tracker updates, independent reviews and acceptance decisions across the run.

**Lane**: A unit of work that can progress or pause independently, usually one ticket. A blocked lane need not stop other lanes.

**Track**: A division of responsibility within a ticket when verification spans hosts. The code track owns the changes; host tracks verify the same candidate on other systems.

**Run ledger**: The orchestrator’s record of decisions, active work, revisions and outstanding evidence across the run. The tracker remains authoritative for ticket ownership and closure.

**Handoff**: A worker’s dated account of its current worktree, checks, outstanding changes and next action. The ledger points to it so another session can resume the work.

**Pin**: An exact identifier, such as a commit or tree hash, tying a review, build or test result to what was checked. A movable branch name is not a pin.

## Review and acceptance

**Gate**: A condition that must be met before a particular transition. For example, passing focused tests can make a ticket ready for review without making it ready to merge.

**Verdict**: A reviewer’s assessment of the evidence for a finding or its repair. A confirmed finding is not necessarily a blocker.

**Disposition**: The orchestrator’s decision under project policy about what a finding requires, such as a fix before acceptance or a tracked follow-up.

**Repair batch**: A set of fixes submitted together for independent review against the last reviewed revision and the original findings.

**Convergence**: The point at which every blocker has an independently verified resolution and no new blocker remains. Required follow-ups and verification still apply.
