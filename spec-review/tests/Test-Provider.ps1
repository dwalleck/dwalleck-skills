#Requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$skill = Split-Path -Parent $PSScriptRoot
. (Join-Path $skill 'scripts/Contract.ps1')
$launch = Join-Path $skill 'scripts/Get-Launch.ps1'
function Read-Fixture($Name) { Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot "fixtures/$Name.json") | ConvertFrom-Json }
function Expect-Failure([scriptblock]$Action, $Pattern)
{
    try { $null = & $Action }
    catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw "Expected failure: $Pattern"
}

$a = Read-Fixture integration
$r = Read-Fixture results
Assert-SpecResult $a spec $r.clean
Assert-SpecResult $a spec $r.defect
# A live Kiro reviewer echoed assignment-only axes alongside a valid finding.
$extra = (Read-Fixture results).defect
$extra | Add-Member -NotePropertyMembers @{required_axes=$a.required_axes; assigned_axes=$a.assigned_axes}
Expect-Failure { Assert-SpecResult $a spec $extra } 'Unexpected result metadata'
Assert-SpecResult $a standards $r.smell
Expect-Failure { Assert-SpecResult $a standards $r.incomplete } 'Incomplete'
Expect-Failure { Assert-SpecResult $a spec $r.mismatched } 'head_sha'
Expect-Failure { Assert-SpecResult $a standards $r.clean } 'axis'
$r.smell.findings[0].verdict = 'CONFIRMED'
Expect-Failure { Assert-SpecResult $a standards $r.smell } 'smell'
$r.defect.findings[0].scenario = ''
Expect-Failure { Assert-SpecResult $a spec $r.defect } 'scenario'
$r.clean.findings = $null
Expect-Failure { Assert-SpecResult $a spec $r.clean } 'array'
Write-Output 'PASS bound clean, defective, advisory, incomplete, stale and malformed results'

$dir = Join-Path $HOME ".local/state/kiro-code-review/runs/spec-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $dir
try
{
    $repo = Join-Path $dir 'test repo'
    git init --quiet $repo
    $note = Join-Path $repo 'note.md'
    foreach ($text in 'before','after')
    {
        Set-Content -LiteralPath $note -Value $text
        git -C $repo add note.md
        git -C $repo -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false commit --quiet -m $text
        if ($LASTEXITCODE) { throw 'Fixture commit failed' }
    }
    $a.repo_dir = $repo
    $a.spec = $a.tooling = $a.impact_note = $note
    $a.tickets = $a.standards = $a.evidence = @($note)
    $a.patch_path = Join-Path $dir 'change.patch'
    $a.candidate.base_sha = git -C $repo rev-parse HEAD~1
    $a.candidate.head_sha = git -C $repo rev-parse HEAD
    $a.candidate.tree_sha = git -C $repo rev-parse 'HEAD^{tree}'
    git -C $repo diff HEAD~1 HEAD | Set-Content -LiteralPath $a.patch_path
    $a.candidate.patch_sha256 = (Get-FileHash $a.patch_path).Hash.ToLowerInvariant()
    $assignment = Join-Path $dir 'assignment.json'
    $assets = Join-Path $skill 'assets'
    $worker = Get-Content -Raw (Join-Path $assets 'agents/spec-review-worker.json') | ConvertFrom-Json
    $matrix = [ordered]@{ ticket = @('ticket'); sensitive = @('ticket','correctness'); foundation = @('foundation'); integration = @('spec','standards') }
    foreach ($key in $matrix.Keys)
    {
        $a.profile = $key
        $a.required_axes = $a.assigned_axes = $matrix[$key]
        if ($key -eq 'foundation')
        {
            Add-Member -InputObject $a -NotePropertyName downstream -NotePropertyValue @()
            Expect-Failure { Assert-SpecAssignment $a } 'downstream'
            $a.downstream = @($note)
        }
        $a | ConvertTo-Json -Depth 6 | Set-Content $assignment
        $call = & $launch $dir $assets | ConvertFrom-Json
        $recipe = Get-Content -Raw $call.workflowPath | ConvertFrom-Json
        if ($recipe.injectOriginalUserRequest -or $recipe.steps.Count -ne 1) { throw 'Unexpected workflow context or steps' }
        if (Compare-Object $recipe.inputs.PSObject.Properties.Name $call.inputs.PSObject.Properties.Name) { throw 'Input mismatch' }
        $node = $recipe.steps[0]
        if ($matrix[$key].Count -eq 2)
        {
            if ($node.type -ne 'parallel' -or $node.joinPolicy -ne 'allSettled') { throw 'Expected independent parallel workers' }
            $steps = $node.branches
        }
        else { $steps = @($node) }
        if ($steps.Count -ne $matrix[$key].Count) { throw 'Incorrect worker count' }
        for ($i = 0; $i -lt $steps.Count; $i++)
        {
            $step = $steps[$i]
            if ($step.type -ne 'step' -or $step.agent -ne $worker.name -or @($step.artifacts.PSObject.Properties).Count -ne 1) { throw 'Invalid worker' }
            $prompt = $step.prompt
            $output = $step.artifacts.PSObject.Properties.Value
            foreach ($arg in $call.inputs.PSObject.Properties)
            {
                $prompt = $prompt.Replace("{{$($arg.Name)}}", $arg.Value)
                $output = $output.Replace("{{$($arg.Name)}}", $arg.Value)
            }
            $axis = $matrix[$key][$i]
            if ($prompt.Contains('{{') -or !$prompt.Contains($output) -or $output -cne "$dir/result-$axis.json") { throw "Incorrect output for $axis" }
            if (!(Select-String -LiteralPath (Join-Path $skill 'references/axes.md') -Pattern "^## $axis$")) { throw "No role for $axis" }
        }
        Write-Output "PASS $key launch, inputs, roles and independent artifacts"
    }
    $a.assigned_axes = @('standards')
    $a.attempt_id = 'retry'
    $a | ConvertTo-Json -Depth 6 | Set-Content $assignment
    $retry = & $launch $dir $assets | ConvertFrom-Json
    if ($retry.inputs.axis -ne 'standards' -or $retry.workflowPath -notlike '*spec-review-single.workflow.json') { throw 'Wrong retry' }
    Expect-Failure { Assert-SpecResult $a standards (Read-Fixture results).smell } 'attempt_id'
    Set-Content (Join-Path $dir 'result-standards.json') '{}'
    Expect-Failure { & $launch $dir $assets } 'already exists'
    Add-Content $a.patch_path 'changed'
    Expect-Failure { & $launch $dir $assets } 'digest mismatch'
    Remove-Item $note
    Expect-Failure { & $launch $dir $assets } 'empty input'
    Write-Output 'PASS partial retry, replay, patch mutation and missing input'
}
finally { Remove-Item -LiteralPath $dir -Recurse -Force }
