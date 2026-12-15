# implement-spec

Adapted from [Matt Pocock’s original `implement-spec` skill](https://github.com/mattpocock/skills/blob/main/skills/engineering/implement-spec/SKILL.md) ([MIT license](../THIRD_PARTY_NOTICES.md)). This version adds resumable Pi workflows, independent repair reviews, and verification through `repo-toolkit`.

`implement-spec` takes a specification and its tickets through implementation, independent review, and verification on an integration branch. You choose the scope: one ticket, a whole specification, or a coordinated set. The orchestrator claims eligible tickets, assigns each worker a separate Git worktree, and keeps a ledger so interrupted work can resume.

**Ready for review** means the candidate builds and focused checks pass. **Ready to merge** means independent review is complete, blockers are resolved, and the full check passes on the reviewed revision. A single reviewer checks bounded repairs. After two unsuccessful repair rounds, the orchestrator stops to reassess.

## Workflow

The diagram follows one ticket at a time. Independent tickets can run in parallel. Later reviews use the same repair and verification steps. A single-ticket run can reuse its review only when the orchestrator proves equivalent coverage; it still runs post-merge checks.

[Mermaid source](implement-spec.mmd) · [Full instructions](SKILL.md) · [Pi setup](PI.md) · [Pause and resume](PAUSE-RESUME.md)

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
        O[Track outstanding non-blocking findings]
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
        V{Interacting foundation tickets ready for review?}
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
