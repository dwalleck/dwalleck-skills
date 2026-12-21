# Pi execution and recovery

## Before a claim

For routed v2, use [preflight and launch instructions](HARNESSES.md) with Durable only. Include the sibling `spec-review` skill. Submit the prepared Pi workflow for each required profile, not the standalone level matrix. References below to selecting singular `subagent`, changing a writer through follow-up or running legacy level reviews apply only to compatible existing routes. A changed repair-writer target requires a fresh authorized writer, not a continuation on the wrong model.

Start with `/skill:implement-spec` and the approved scope. Confirm authorization to delegate implementation and independent reviews. Resolve `tdd`, `repo-toolkit`, `code-review` and the project's required skills to absolute paths. Give workers those paths; do not assume skill inheritance. Preflight the tracker, verification tools, worker and both independent review routes (full and single-reviewer repair). If a required route is missing, stop before claiming.

Choose **one** engine for the run. Prefer `pi-durable-subagents` when its `subagents` tool (plural) is actually available. `subagent` (singular) is a different engine; `subagents_enable` only exposes that one. If Durable was requested but isn't visible, ask the user to reload Pi or open a fresh session before dispatch. Never change engines to get around a failed launch.

Pin the engine, runtime state location, integration start SHA, authorized scope, tracker root, owner and review route in the ledger/rules. Keep existing project gates. Root alone coordinates claims, decisions, merge authority and closure. Use `Update-Ledger -AppendNote` for Pi receipts (ticket, role, ID and key); `-Workflow` validates Kiro IDs. Keep handoffs and evidence outside runtime-only storage.

## Durable Subagents

- Use a dedicated `DSA_HOME` when a global hold would interfere with other work. Set it **before starting Pi** and reuse it on recovery. Each home has its own `config.json`; use `{"exactCapture":false}` when the parent payload must not be copied. Use fresh contexts, never an exact fork. Do not move an active run into a new home.
- Root allocates worktrees with `New-TicketWorktree`. Launch one writer per existing tree using the [implementation call](#implementation-call). The brief explicitly permits scoped toolkit commits, names the integration base and tells the agent to checkpoint and ask on ambiguity. Allow time for the full verification. `once` makes an interrupted, unconfirmed tool effect unknown; it does not make external writes transactional.
- Save the precise submission and returned `wid` or pending `submitted.rid`. A pending receipt is not permission to relaunch. Use the same `request` and unchanged inputs only for a retry of that submission. Each new action needs a distinct ID. Use `subagents({action:"status",wid,full:true})` to reconcile; address individual calls as `<wid>/<key>`. Wait for completion/question notices instead of polling.
- A worker asks via `ask`. Record `wid`, key, question ID and revision. Only after an authorized decision, use `subagents({action:"send",to:"<wid>/<key>",kind:"answer",qid,rev,message:"<numbered decision>"})`. Verify delivery. `steer` can interrupt an open question. For review repairs on a finished writer use `send` with `kind:"follow-up"` and record the new generation. A follow-up is a new action, not a replay of the original gate.
- Root invokes the [Pi review route](../code-review/references/pi-route.md) for level reviews and [repair mode](../code-review/references/repair-review.md) for bounded fixes. A repair reviewer is a fresh read-only call, not a follow-up on the writer. Check the actual deliverables: correct source pin, complete review reports, required test records, and handoff. A successful run with just an acknowledgment is **incomplete**. Do not automate merge or tracker closure from a runtime completion event.

### Implementation call

When pi-lens is installed for the worker, request navigation on the initial writer call so it is available for repair follow-ups. `tools` replaces the worker's list: preserve its authorized tools (stock worker shown), never broaden a restricted role. Without Lens, omit `tools` and use the worker defaults. Keep the [reviewer allow-list](../code-review/references/pi-route.md#pin-the-evidence) separate.

```js
subagents({action:"run", request:"<request_id>", key:"impl", agent:"worker", model:"<pinned provider/id[:effort]>",
  cwd:"<absolute ticket tree>", isolation:"none", writer:true, once:true,
  tools:["read","grep","find","ls","bash","edit","write","ask","report",
    "pi_lens_activate_tools","lsp_navigation","symbol_search","read_symbol","read_enclosing","module_report"],
  task:"<filled brief>"})
```

Add this implementation guidance under **Change impact** in the run rules when Lens is available:

> In the assigned worktree use `lsp_navigation` with `operation:"references"`, the declaration's absolute `path`, `line` and `symbol`. If unlisted, try `pi_lens_activate_tools({tools:["lsp_navigation"]})`. Use `implementation` or call hierarchy where supported. Use only read operations for exploration. `symbol_search`, `read_symbol` and `read_enclosing` narrow source reads; `module_report` blast radius is supplementary. Respect project trust and use the text fallback if blocked or incomplete.

### Hold and resume

1. Follow [PAUSE-RESUME](PAUSE-RESUME.md). Stop issuing work, including follow-ups. `subagents({action:"drain"})` holds **all existing workflows in the state home**, not just a supplied ID. It lets active calls finish and does not hold later submissions. If unrelated work exists, do not drain without permission: finish at safe points and record any still-running workflows. `stop` is terminal, not a pause. Quitting normally pauses the session's work by default; a crash can leave workers running.
2. Verify held or settled state, released resources and handoffs. Record pending questions without inventing an answer. After a crash allow recovery to finish: a restarted host can initially report running with zero questions. Confirm the expected question and revision or a recorded answer before proceeding. If state stays unclear, preserve the claim and report it.
3. After the checklist's reconciliation, release only verified held IDs with `subagents({action:"resume",wid})`. Never resume everything indiscriminately. Reattach to live work; inspect `unknown` effects on disk, including in-progress merges and interrupted mutations. Verify the source is in the integration history, the full-check record matches the exact tested revision and clean tree, and the tracker still needs the proposed update. Re-run missing checks, not completed side effects. Record the next safe action before resuming dispatch.

## pi-subagents (when selected before dispatch)

Read the installed `pi-subagents` skill. Use explicit toolkit `cwd` and `worktree:false`, a fresh `worker` per track, and a runtime deadline long enough for its checks. Record returned run/mission IDs and artifact references. Children ask via `contact_supervisor`. Use native completion notifications. Inspect `mission.show` and run `status` after interruption; a workflow may already have relaunched. Steer active agents to checkpoint; `stop` (even with drain) is not a reversible hold. Resume only eligible retained children, recording each new run ID. Reconcile replayed host commands and revision pins before accepting results. For an infrastructure failure, report the run and tree state; no silent retry through another engine or CLI.
