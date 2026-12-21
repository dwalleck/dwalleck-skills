# Focused specification reviews

This is the lightweight provider for [implement-spec v2](../implement-spec/README.md). It adapts [Matt Pocock's two-axis review](../THIRD_PARTY_NOTICES.md) to preselected inputs. It does not issue merge permits. Use the existing `code-review` skill for comprehensive audits and bounded repair checks.

## Assignment

One immutable `assignment.json` per attempt. See the [integration example](tests/fixtures/integration.json) for exact JSON types and field names. Its paths and pins are fictitious, not a runnable review. Use UTF-8, absolute file paths and full lowercase Git object IDs. The preparer must generate the committed candidate patch, scope the inputs and preserve them unchanged. `Get-Launch.ps1` checks the supplied digest and commit/tree identity; it does not establish whether the preparer chose the right diff, scope or review policy.

| `profile` | `required_axes` in order | Additional input |
| --- | --- | --- |
| `ticket` | `["ticket"]` | Ticket acceptance and focused evidence |
| `sensitive` | `["ticket", "correctness"]` | Same candidate, two independent perspectives |
| `foundation` | `["foundation"]` | Nonempty `downstream` list of remaining dependent ticket paths |
| `integration` | `["spec", "standards"]` | All scoped tickets, `standards` path list and `tooling` coverage note path |

- `version`: integer 2. Stable `assignment_id` and unique `attempt_id` are nonempty strings allocated before workflow dispatch, not runtime workflow IDs. `scope` describes the authorized work.
- `repo_dir` is an absolute checkout path. `candidate` contains `base_sha`, `head_sha`, `tree_sha` (head's Git tree, not the source directory) and `patch_sha256` over the exact `patch_path` bytes. Supply the scoped `spec` and `impact_note` files and nonempty `tickets` and `evidence` path lists. `decisions` and applicable `standards` are explicit arrays, empty only when none exist. Use snapshots rather than live handoffs.
- Initially `assigned_axes` equals `required_axes`. A retry uses a fresh attempt directory and ID with just the missing axis assigned. Keep the full required list, assignment ID and candidate. Never rewrite or copy the previous worker's result into the new attempt. A single retry result cannot prove dual coverage by itself.

## Pi Durable

When the run explicitly pins Pi, follow [dispatch and reconciliation](../implement-spec/HARNESSES.md#dispatch-and-reconcile). Submit the exact workflow path from the prepared launch: `scripts/pi-durable.js` for hosted reviewers, or the attempt-specific `pi-local.workflow.js` for local reviewers. Each read-only worker returns a separate structured report; root persists it. A missing or inaccessible axis is incomplete. Do not install recipes or call the Kiro launcher. Keep the assignment, receipt, immutable result files, execution request IDs and the coordinator journal for replay.

## Launch

For coordinated runs, root uses [Prepare-Review](../repo-toolkit/scripts/README.md#opt-in-specification-review-preparation), including `-ResumeRunDir` for stopped partial attempts. Export the latest completed attempt and authorize through the [v2 gate](../repo-toolkit/scripts/README.md#v2-review-gate-opt-in). The manual instructions below are for standalone assignments only.

To review a supplied assignment without the coordinator, install the shipped `assets/agents/spec-review-worker.json` and both `assets/workflows/*.workflow.json` into the corresponding `agents/` and `workflows/` directories of the active Kiro home. Use PowerShell 7.2+ and Git. Put the supplied assignment in a fresh directory immediately below `~/.local/state/kiro-code-review/runs/` (the worker's output permission). From this skill directory:

```powershell
$run = Join-Path $HOME '.local/state/kiro-code-review/runs/example-01'
./scripts/Get-Launch.ps1 -RunDir $run
```

The command prints a `run_workflow` request **without launching it**. It checks `-KiroHome`, defaulting to `KIRO_HOME` then `~/.kiro`. Errors mean preparation is incomplete: fix the inputs rather than treating a missing artifact as success. For a live review, pass that JSON unchanged to Kiro's `run_workflow`. Record the returned workflow ID. Only the live launch spends model credits. `allSettled` preserves partial results; it does not certify completion.

## Results

Each worker writes `result-<axis>.json` beside the assignment. The result has exactly nine top-level keys: `version`, `assignment_id`, `attempt_id`, `profile`, `candidate`, `axis`, `status`, `reason`, `findings`. `required_axes` and `assigned_axes` belong only to the assignment. If the gate rejects extra metadata, preserve the original result. Never edit it to pass validation or count it as completed coverage. See [worker instructions](references/worker.md) for the fields and [result fixtures](tests/fixtures/results.json) for individual objects. Use `defect` and `smell` together for a dual review, or `defect` and `incomplete` for a partial one. `clean` and `mismatched` are alternate spec results. The containing fixture object is not a worker output.

```powershell
. ./scripts/Contract.ps1
$a = Get-Content -Raw (Join-Path $run 'assignment.json') | ConvertFrom-Json -NoEnumerate
Assert-SpecAssignment $a
foreach ($axis in $a.assigned_axes) {
    $result = Get-Content -Raw (Join-Path $run "result-$axis.json") -ErrorAction Stop | ConvertFrom-Json -NoEnumerate
    Assert-SpecResult $a $axis $result
}
```

These assertions throw on invalid or incomplete evidence. A valid result may contain defects. The caller must compare assignments with independent policy, verify still-current pins and all required axes across attempts, classify findings and enforce any merge gate. No gate is inferred from a successful assertion.

## Offline checks

Run `pwsh -NoProfile -File ./tests/Test-Provider.ps1`. It creates a disposable local Git history and checks the hand-authored recipes, bindings, partial retry and refusal cases without installing assets or contacting Kiro.
