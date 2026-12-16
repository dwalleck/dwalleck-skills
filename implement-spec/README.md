# implement-spec

Adapted from [Matt Pocock’s original `implement-spec` skill](https://github.com/mattpocock/skills/blob/main/skills/engineering/implement-spec/SKILL.md) ([MIT license](../THIRD_PARTY_NOTICES.md)). This version adds resumable Pi workflows, independent repair reviews, and verification through `repo-toolkit`.

## How it works

`implement-spec` picks up where planning ends. You supply a specification and a set of tickets, then choose how much to implement in this run. One agent coordinates the work, other agents implement and review individual changes, and the results come together on an integration branch. You decide whether to merge that branch into `main`.

1. **Work out what can start.** The coordinating agent reads the spec, checks the tickets against the existing code, and follows dependencies in the issue tracker. It brings unresolved requirements to you before work starts on the affected tickets. Independent work can continue while a decision is pending.

2. **Advance independent tickets in parallel through implementation, review and repair.** Each implementer works on a separate branch in its own Git worktree. It traces affected callers and behavior before editing, starts with a test that demonstrates the required behavior, writes the code to make it pass, and runs focused checks. Before requesting review, it brings its branch up to date with the integration branch.

3. **Review each change against its requirements.** Independent reviewers check whether the implementation meets the ticket’s acceptance criteria and whether the tests would catch incorrect behavior. The implementer fixes blocking findings, and another reviewer verifies the fixes. The full project checks run on the reviewed revision before it can merge.

4. **Verify the pieces together.** After each merge, the agent runs the project’s integration checks and revisits tickets that depended on the change. For example, a file exporter and importer might each pass their own tests but disagree on how to represent a missing value. If the spec requires a round trip, the tickets stay open until a file produced by one can be read correctly by the other.

5. **Hand back the result.** The coordinating agent checks the integrated changes against the requirements you selected, records the evidence in the issue tracker, and reports what was delivered, what was deferred, and anything still awaiting your decision. You can inspect the combined changes on one branch before approving a merge.

**If the run is interrupted**, a later session can pick up from the recorded branches, commits, test results, and open decisions. It checks those records against Git and the issue tracker before resuming work.

## Detailed workflow

**Ready for review** means the candidate builds and focused checks pass. **Ready to merge** means independent review is complete, blockers are resolved, and the full check passes on the reviewed revision. A single reviewer checks the fixes and challenges the affected guarantees across callers. The verification window serializes final checks and integration. The mutation comparison distinguishes unchanged, unrelated historical failures from blocking discrepancies. After two unsuccessful repair rounds, the orchestrator stops to reassess.

The diagram follows one ticket at a time. Independent tickets can run in parallel. Later reviews use the same repair and verification steps. A single-ticket run can reuse its review only when the orchestrator proves equivalent coverage; it still runs post-merge checks.

A **foundation review** checks how early prerequisites work together. For example, if a reader and a writer both support several later tickets, the review checks whether they agree on the stored format. A single-ticket run skips this review. See [how the foundation wave is selected](SKILL.md#foundation-selection).

[Workflow glossary](GLOSSARY.md) · [Mermaid source](implement-spec.mmd) · [Full instructions](SKILL.md) · [Pi setup](PI.md) · [Pause and resume](PAUSE-RESUME.md)

```mermaid
flowchart TD
    Start([Start implement-spec])

    subgraph Preparation["1. Preparation — Orchestrator"]
        A[Verify tools, skills and tracker]
        B[Read specification and resolve open questions]
        C[Pin scope and integration base in the run ledger]
    end

    subgraph Dispatch["2. Ticket Dispatch — Orchestrator"]
        D[Claim and start an eligible ticket]
        E[Create a worktree and launch the implementer]
    end

    subgraph Implementation["3. Implementation — Worker"]
        F[Implement with TDD and incorporate the integration tip]
        G[Build and run focused checks]
        H[Commit candidate and report ready for review]
    end

    subgraph TicketReview["4. Ticket Review — Max"]
        I[10 independent finders]
        J[Deduplicate, verify candidates and sweep for gaps]
        K{Blocking findings?}
        L{Two unsuccessful repair rounds?}
        M[Repair and repeat affected checks]
        N[One independent reviewer checks fixes and regressions]
        O[Record dispositions and required follow-ups]
    end

    subgraph Integration["5. Verification and Integration"]
        P[Full check on the reviewed candidate]
        Q{Passed?}
        R[Merge into the integration branch]
        S[Run post-merge checks and verify acceptance evidence]
        T{Ticket accepted?}
        U[Close ticket and refresh eligible work]
    end

    subgraph Foundation["6. Foundation Review — High"]
        V{Wave merged and interactions awaiting review?}
        W[Review interactions and resolve cross-ticket blockers]
        X{More eligible work in scope?}
    end

    subgraph FinalReview["7. Final Review — Max"]
        Y{Authorized scope complete?}
        Z{Single ticket with identical scope, base and reviewed tree?}
        AA[Reuse verified ticket review and repair evidence]
        AB[Review the full scope and resolve remaining blockers]
    end

    subgraph Completion["8. Reconciliation and Handoff"]
        AC[Verify final evidence and tracker follow-ups]
        AD[Report results and request approval before merging to main]
        AE[Preserve evidence and clean up worktrees]
    end

    Start --> A --> B --> C --> D --> E --> F --> G --> H
    H --> I --> J --> K
    K -->|Yes| L
    L -->|No| M --> N --> K
    L -->|Yes| Pause([Checkpoint and reassess])
    K -->|No| O --> P --> Q
    Q -->|Fix needed| M
    Q -->|Yes| R --> S --> T
    T -->|No| Pending[Keep ticket open and record missing evidence]
    T -->|Yes| U --> V
    Pending --> V
    V -->|Yes| W --> X
    V -->|No| X
    X -->|Yes| D
    X -->|No| Y
    Y -->|No| Pause
    Y -->|Yes| Z
    Z -->|Yes| AA --> AC
    Z -->|No| AB --> AC
    AC --> AD --> AE --> Finish([Complete])

    classDef review fill:#fff3cd,stroke:#b8860b,color:#333
    classDef repair fill:#f8d7da,stroke:#b02a37,color:#333
    classDef verify fill:#cfe2ff,stroke:#084298,color:#333
    classDef success fill:#d1e7dd,stroke:#146c43,color:#333

    class I,J,K,W,AB review
    class L,M,N,Pending,Pause repair
    class G,P,Q,S,AC verify
    class U,AA,Finish success
```
