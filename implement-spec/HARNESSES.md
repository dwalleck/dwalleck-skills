# Execution routes for new v2 runs

Select one harness before the first claim. Changing the harness or engine requires a new run context at an approved boundary. A provider change is not a recovery strategy. Root owns decisions, leases and merge authorization on both routes. Use the ordinary [review policy](RULES-BASE.md#reviews) and [checkpoint order](SKILL.md#steps).

## Kiro

Existing installations need no new setting, Pi package, Node runtime or local server. Keep the original config, pinned skills, ledger and provider paths for active runs. Without `Review.ExecutionSha256` the toolkit uses the existing Kiro commands and single-model selection. Run `Prepare-Review`, submit the printed `run_workflow` payload unchanged, persist the returned ID and inspect it before retrying. A missing Kiro tool never selects Pi.

For a fresh Kiro CLI V3 installation, check `kiro-cli settings chat.enableWorkflows` in the same `KIRO_HOME` you will launch from. If unset or disabled, enable it with `kiro-cli settings chat.enableWorkflows true`, restart the interactive CLI and verify `/workflow` plus `run_workflow` and `inspect_workflow`. An isolated home does not inherit your usual settings. Keep the default review state directory; the shipped agents scope result writes there. Confirm each approval targets the assigned checkout or result path. A successful login or model listing alone does not establish workflow support.

For an explicitly routed new Kiro run, use the preflight below with `harness: kiro`, `engine: run_workflow`, `billing: kiro` and exact Kiro `modelId` values. Do not set `effort`: the workflow launcher does not guarantee that setting. For single-model Kiro with `ExecutionSha256`, copy the rules’ `Model:` into `"models": {"default": {"model": "gpt-5.6-luna", "endpoint": "kiro", "billing": "kiro"}}` (replace the example ID). Pass `-Coordinator 'kiro=gpt-5.6-luna'` and the matching `-Available` identity after verifying the session. No role overrides are needed. Existing Kiro runs without `ExecutionSha256` keep their original rules and payloads. `Test-ExecutionRoute` requires the complete sibling installation including `tdd`.

## Pi

Install the complete `implement-spec`, `repo-toolkit`, `spec-review`, `code-review` and `tdd` trees together. Use PowerShell 7.2+, Git, your repository's build prerequisites, Pi and **pi-durable-subagents** (`subagents`, plural). Verify the actual worker and reviewer definitions and tool permissions. The singular `subagent` engine remains available to the standalone legacy review skill, not routed v2. Pi does not need a Kiro home, recipes, sign-in or hooks. Use [PI.md](PI.md) instead of Kiro session registration, workflow watching, sign-in, compaction hooks or session-specific recovery steps.

### First-time Pi setup

1. Copy the five complete sibling directories above to `~/.agents/skills/` (or another Pi-discovered skills root). Keep the previous installation at its original path for active runs. Include `repo-toolkit/scripts/PiLocalReport.js` and both workflow templates (`spec-review/scripts/pi-durable.js` and `code-review/scripts/pi-routed.js`). They are workflow bodies, not standalone Node entry points.
2. Run `pi install npm:pi-durable-subagents` if missing. Restart Pi, verify the plural `subagents` tool can list `worker` and `reviewer`, and verify a reviewer can read pinned inputs and call `report`. Tested with Pi 1.10.0 and Durable 1.8.1. Do not install a second extension that registers the same tool name.
3. For a custom server, configure a distinct provider alias in `~/.pi/agent/models.json` per Pi's provider documentation. Reload Pi with `/reload` or restart, then confirm `pi --list-models` and the server agree. A changed server model does not update an existing alias. Keep the coordinator separately pinned.
4. Before a full run, exercise a disposable read-only review and check the **workflow result**, not just child status. Set operator-approved workflow and per-call budgets before dispatch. Token usage can cross a threshold during the last turn. Record stopped attempts and reconcile before requesting a retry; never promote a partial report.

Start the operator-approved inference server separately. Match its advertised model to Pi's configured provider and actual model list, including any quantization suffix. Validate effort support in the server **and** Pi; do not infer it from a model name. A local OpenAI-compatible proxy is not proof of local billing. A Pi cloud provider requires its own credentials, permission and spend approval. Never put secrets or endpoint URLs in the execution file. Local services such as Splash or Radiance are optional, not hard-coded dependencies.

## Pin and preflight

In a fresh private `Review.PolicyRoot` outside Git, save `execution.json`. This illustrative map uses aliases; replace them with observed values. A role override replaces the full default entry. Allowed roles: `coordinator`, `implementer`, `reviewer`, `repair-writer`, `repair-reviewer`, `merger`. Use a concrete provider/model, not a pool. For a local-only run remove the reviewer override. A cloud reviewer does not automatically make the repair reviewer cloud-based.

```json
{
  "version": 1, "run_id": "demo", "delegation": true,
  "harness": "pi", "engine": "subagents",
  "models": {
    "default": {"model":"local/glimmer", "endpoint":"splash", "billing":"local", "effort":"high"},
    "reviewer": {"model":"provider/review", "endpoint":"hosted", "billing":"api"}
  }
}
```

Only record `delegation: true` after actual approval. Set `Review.ExecutionSha256` in the trusted base `.psd1` to the literal SHA256 from `Get-FileHash <root>/execution.json`. Pin config, rule version, provider snapshot, runtime home, endpoint aliases and approval in the ledger. Pass the same explicit `-ConfigPath` everywhere. Verify the skills, tracker, isolated worktrees, current coordinator, runtime permissions and recovery access first. The toolkit checks **operator-observed** capabilities and targets; it cannot query a host session or authorize delegation. With the toolkit module imported:

```powershell
$run = @{ Worktree=$tree; ConfigPath=$config }
Test-ExecutionRoute @run -RunId demo -Harness pi -Engine subagents `
  -Capabilities writer,independent-review,resume,structured-results,model-pin `
  -Coordinator 'splash=local/glimmer:high' `
  -Available 'splash=local/glimmer:high','hosted=provider/review'
```

Stop on a missing capability, unrecognized target, changed pin or conflicting override. Do not invent capability flags to make preflight pass. No preflight consumes inference. For an authorized model change finish outstanding attempts first, archive the old rules/config, record the numbered decision and new version and use a fresh pinned execution root for the prospective scope. Do not replay old rounds under changed settings.

## Dispatch and reconcile

1. Check the budget and required leases. For a writer or merger create the worktree first and set `$run.Worktree` to that checkout. `New-ExecutionRequest @run -Role implementer -Ticket 07 -Brief $absoluteBrief -Inputs $spec,$rules -Base $base -Head $head` writes an immutable request and returns its path. Use the authorized role, exact Git pins and all input paths. Pass `Request.model.target` to Pi as `model` or to Kiro as `modelId`; use the pinned rules model on the original single-model route. Root alone controls when a merger acts.
2. For Pi reviews **use `Prepare-Review` instead**, with the same trusted config and profile inputs as Kiro but no `-KiroHome` or `-StateRoot`. Use `-ExecutionTicket 07` on explicit Pi audits. `none` creates no launch or reviewer. For other profiles read `launch.json`. Check the candidate and pinned inputs, keep tracked source clean and frozen, compare every `args.jobs[].request_path` with the prepared assignment and model. Do not read untracked source as evidence.
   For a Pi reviewer pinned to `billing: local`, the launch points to the attempt's `pi-local.workflow.js`. Submit that exact pinned workflow, not the installed template or a direct reviewer call. It accepts an object or a single JSON encoding of that object from Durable, then enforces the original review schema before returning any coverage. Never export raw child output. Hosted Pi and Kiro do not use this decoder.
3. Before submission journal `Add-ExecutionEvent @run -AssignmentPath $path -State pending` for each request. Only `new submission` permits an initial launch. Pi review jobs share **one** `subagents({action:"run",workflow,request,args})` call using the three fields from `launch.json`. No per-axis relaunch of that batch. For writers use the [implementation call](PI.md#implementation-call) with the generated request ID and target. For routed Kiro, `Prepare-Review` writes `kiro-requests.json` beside `launch.json` (except `none`). Journal `pending` for every `jobs[].request_path` before submitting **one** unchanged `launch.json`. Record the same `wf_…` receipt for all axes of that launch, then `completed` with each axis’s own `result-<axis>.json`, or `repair-result.json` / `verified.json` for repair / audit, and `-ObservedTarget 'kiro=<modelId>'`. Never backfill a submission after a result exists.
4. Save returned external IDs and keys in the ledger and journal `running -Receipt <id/key>`, `waiting`, `unknown`, `failed` or `cancelled` via `-State`. Keep submission and workflow IDs separately. Reconcile unknown or pending outcomes in the **same** runtime home before any retry. No duplicate submission on a missing notice. A new paid retry gets a new attempt. Keep runtime prompts and raw results private.
5. Verify actual worker identity, model and effort from runtime evidence. **Root** saves each completed report without editing it or overwriting an artifact. For focused Pi reviews check the returned `key`, `request_id` and `complete`; save only `data` to `result-<axis>.json`. Save a bounded repair object to `repair-result.json`, or the complete explicit audit object including stage outputs to `verified.json`. Record `-State completed -Receipt <id/key> -Artifact <absolute path> -ObservedTarget <alias=provider/id:effort>` per completed request. Quarantine mismatches; record their usage. Never convert missing evidence to an empty pass.
6. For a stopped routed spec review reconcile each job, preserve valid completed results and journal terminal failures before `Prepare-Review -ResumeRunDir <latest>`. The new attempt includes only missing axes. For an interrupted explicit audit or repair reattach to the original Kiro workflow or Pi durable workflow and stage keys. A lost graph blocks approval; do not fall back to Kiro or an inline reviewer. Use the usual `Export-ReviewFindings` (`-V2Audit` only on an explicit audit), `Test-ReviewGate` and `Merge-Ticket`. A completion event alone grants no authority.

On pause or rollback preserve the old config, execution file, event history, worker IDs, metrics, review snapshots and policy. Follow [recovery](PAUSE-RESUME.md) with the pinned engine. Restore old installed skills only after affected workers stop, and use the old route solely for its original scope or a separately approved new run.
