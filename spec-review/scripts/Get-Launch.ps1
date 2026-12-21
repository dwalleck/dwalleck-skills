#Requires -Version 7.2
# Prepare a single standalone launch, never execute a workflow or decide coverage.
param([Parameter(Mandatory)][string]$RunDir, [string]$KiroHome = $env:KIRO_HOME)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Contract.ps1')
$root = Join-Path $HOME '.local/state/kiro-code-review/runs'
$dir = Get-Item -LiteralPath $RunDir
if (!$dir.PSIsContainer -or $dir.Parent.FullName -ne $root -or $dir.LinkType) { throw "Use a fresh directory directly under $root" }
$a = Get-Content -LiteralPath (Join-Path $dir.FullName 'assignment.json') -Raw | ConvertFrom-Json -NoEnumerate
Assert-SpecAssignment $a
$files = @($a.spec,$a.impact_note,$a.patch_path) + $a.tickets + $a.decisions + $a.evidence
if ($a.profile -eq 'integration') { $files += $a.standards; $files += $a.tooling }
if ($a.profile -eq 'foundation') { $files += $a.downstream }
foreach ($path in $files)
{
    if (![IO.Path]::IsPathFullyQualified($path) -or !(Test-Path -LiteralPath $path -PathType Leaf) -or !(Get-Item -LiteralPath $path).Length)
    {
        throw "Missing, relative or empty input: $path"
    }
}
if (![IO.Path]::IsPathFullyQualified($a.repo_dir)) { throw 'Expected an absolute repository path' }
if ((Get-FileHash -LiteralPath $a.patch_path -Algorithm SHA256).Hash -ne $a.candidate.patch_sha256) { throw 'Patch digest mismatch' }
foreach ($sha in $a.candidate.base_sha,$a.candidate.head_sha)
{
    $commit = git -C $a.repo_dir rev-parse --verify "$sha^{commit}"
    if ($LASTEXITCODE -or $commit -cne $sha) { throw "Missing pinned commit $sha" }
}
$tree = git -C $a.repo_dir rev-parse --verify "$($a.candidate.head_sha)^{tree}"
if ($LASTEXITCODE -or $tree -cne $a.candidate.tree_sha) { throw 'Candidate tree mismatch' }
foreach ($axis in $a.assigned_axes)
{
    if (Test-Path -LiteralPath (Join-Path $dir.FullName "result-$axis.json")) { throw "Output already exists for $axis" }
}
$inputs = [ordered]@{ skill_dir = Split-Path -Parent $PSScriptRoot; run_dir = $dir.FullName; axis = $a.assigned_axes[0] }
$recipe = 'spec-review-single'
if ($a.assigned_axes.Count -eq 2)
{
    $inputs.second_axis = $a.assigned_axes[1]
    $recipe = 'spec-review-dual'
}
if (!$KiroHome) { $KiroHome = Join-Path $HOME '.kiro' }
$workflow = Join-Path $KiroHome "workflows/$recipe.workflow.json"
foreach ($asset in "workflows/$recipe.workflow.json",'agents/spec-review-worker.json')
{
    $installed = Join-Path $KiroHome $asset
    $shipped = Join-Path $inputs.skill_dir "assets/$asset"
    if (!(Test-Path -LiteralPath $installed -PathType Leaf) -or (Get-FileHash -LiteralPath $installed).Hash -ne (Get-FileHash -LiteralPath $shipped).Hash)
    {
        throw "Install the shipped asset: $asset"
    }
}
[ordered]@{ workflowPath = (Get-Item -LiteralPath $workflow).FullName; inputs = $inputs } | ConvertTo-Json -Depth 3
