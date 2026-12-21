# Opt-in specification provider. A routing receipt is not a gate or a legacy review report.
function Get-IpeSpecSettings
{
    param($Config)
    $settings = [ordered]@{ sensitive = @(); exempt = @(); exclusions = @(); instructions = @(); require_gate = $false }
    if ($Config)
    {
        $settings.sensitive = $Config.Review.SensitivePaths
        $settings.exempt = $Config.Review.ExemptPaths
        $settings.exclusions = $Config.Review.Exclude
        $settings.instructions = $Config.Review.Instructions
        $settings.require_gate = $Config.Review.RequireGate
    }
    foreach ($pattern in ($settings.sensitive + $settings.exempt))
    {
        if ([string]::IsNullOrWhiteSpace($pattern) -or $pattern.Contains('\')) { throw 'Use nonempty slash-separated review path patterns' }
    }
    foreach ($path in $settings.exempt)
    {
        if ([WildcardPattern]::ContainsWildcardCharacters($path) -or $path -match '(^/|(^|/)\.\.?(/|$))') { throw 'ExemptPaths must be exact repository-relative paths' }
    }
    return $settings
}

function Resolve-IpeSpecPolicy
{
    param($Policy, $Settings, $Kind, $Reason, $Paths, $Base, $Head)
    $keys = 'version','run_id','ticket_id','minimum_profile','decision_id','reason','base_sha','head_sha'
    if ($Policy -isnot [pscustomobject] -or $Policy.version -isnot [long] -or $Policy.version -ne 2 -or
        @($Policy.PSObject.Properties).Count -ne $keys.Count) { throw 'Invalid v2 policy fields or version' }
    foreach ($key in $keys[1..7])
    {
        if ($Policy.$key -isnot [string] -or [string]::IsNullOrWhiteSpace($Policy.$key)) { throw "Invalid policy field: $key" }
    }
    if ($Policy.base_sha -cne $Base -or $Policy.head_sha -cne $Head) { throw 'Policy does not cover these commits' }
    $minimum = $Policy.minimum_profile
    $allowed = switch -CaseSensitive ($minimum)
    {
        'none' { 'none','ticket','sensitive' }
        'ticket' { 'ticket','sensitive' }
        'sensitive' { 'sensitive' }
        'foundation' { 'foundation' }
        'integration' { 'integration' }
        default { throw 'Unknown policy minimum_profile' }
    }
    if ($allowed -cnotcontains $Kind) { throw "Profile $Kind cannot satisfy $minimum" }
    if ($Kind -ne 'none' -and $Reason) { throw '-Reason is only for an exemption' }
    if ($Kind -eq 'none' -and ($Reason -cne $Policy.reason -or $Reason -cnotin 'DocumentationOnly','GeneratedMetadata','Formatting','ReportingHelper'))
    {
        throw 'Exemption needs the exact approved reason'
    }
    foreach ($path in $Paths)
    {
        if (Test-IpeReviewExcluded $path $Settings.sensitive)
        {
            if ($Kind -in 'ticket','none') { throw "Protected path $path requires sensitive review" }
        }
        if ($Kind -ne 'none') { continue }
        $docs = $path -cmatch '^(docs/.+\.md|README\.md|CHANGELOG\.md)$'
        if ($Reason -eq 'DocumentationOnly' -and $docs) { continue }
        if ($Reason -eq 'DocumentationOnly' -or $docs -or $Settings.exempt -cnotcontains $path)
        {
            throw "Path not eligible for $Reason exemption: $path"
        }
    }
    switch ($Kind)
    {
        'ticket' { 'ticket' }
        'sensitive' { 'ticket'; 'correctness' }
        'integration' { 'spec'; 'standards' }
        'foundation' { 'foundation' }
    }
}

function Get-IpeSpecInputs
{
    param($Paths)
    foreach ($path in ($Paths | Sort-Object -Unique -CaseSensitive))
    {
        if (!$path -or ![IO.Path]::IsPathFullyQualified($path) -or !(Test-Path -LiteralPath $path -PathType Leaf) -or !(Get-Item -LiteralPath $path).Length)
        {
            throw "Missing, relative or empty review input: $path"
        }
        [ordered]@{ path = $path; sha256 = (Get-FileHash -LiteralPath $path).Hash }
    }
}

function New-IpeSpecAttempt
{
    param($Receipt, $Assignment, $SkillDir, $KiroHome, $Route)
    $dir = Join-Path $Receipt.state_root "spec-$($Receipt.label)-$($Assignment.attempt_id)"
    $null = New-Item -ItemType Directory -Path $dir -ErrorAction Stop
    $assignmentPath = Join-Path $dir 'assignment.json'
    Write-IpeReviewFile $assignmentPath ($Assignment | ConvertTo-Json -Depth 10)
    $Receipt.assignment_sha256 = (Get-FileHash -LiteralPath $assignmentPath).Hash
    $report = @("$($Receipt.policy.ticket_id): $($Receipt.profile) ($($Receipt.policy.reason); minimum $($Receipt.policy.minimum_profile))", "run_dir=$dir")
    $launch = $null
    if ($Receipt.profile -ne 'none' -and $Route -and $Route.harness -ceq 'pi') {
        $launch = New-IpePiSpecLaunch $Route $Receipt $dir $SkillDir
        $json = $launch | ConvertTo-Json -Depth 12
        Write-IpeReviewFile (Join-Path $dir 'launch.json') $json
        $report += 'Pi Durable: journal each job before submitting the pinned workflow:', $json
    }
    elseif ($Receipt.profile -ne 'none')
    {
        $null = Install-IpeReviewAssets -SkillDir $SkillDir -KiroHome $KiroHome -SpecReview
        $launch = & (Join-Path $SkillDir 'scripts/Get-Launch.ps1') -RunDir $dir -KiroHome $KiroHome | ConvertFrom-Json -AsHashtable
        $launch.runLabel = $Receipt.label
        if ($Receipt.model) { $launch.modelId = $Receipt.model }
        $json = ConvertTo-Json $launch -Depth 6
        Write-IpeReviewFile (Join-Path $dir 'launch.json') $json
        if ($Route) {
            New-IpeKiroReviewRequests $dir $Receipt $Assignment
            $report += "Journal each request in $(Join-Path $dir 'kiro-requests.json') before one submission."
        }
        $report += 'run_workflow call (pass unchanged):', $json
    }
    else { $report += 'Exemption requested only; no workflow or merge authorization.' }
    Write-IpeReviewFile (Join-Path $dir 'spec-receipt.json') ($Receipt | ConvertTo-Json -Depth 12)
    [pscustomobject]@{ RunDir = $dir; Launch = $launch; Report = $report; Profile = $Receipt.profile; Kept = $Receipt.kept }
}

function New-IpeSpecReview
{
    param($Worktree,$Base,$Head,$Label,$Scope,$Kind,$PolicyPath,$Reason,$Model,$SkillDir,$KiroHome,$StateRoot,$Config,$ConfigPath,$Inputs,$Rules,$Route)
    if (!$PolicyPath) { throw 'A v2 review requires -PolicyPath to the coordinator decision' }
    $pi = $Route -and $Route.harness -ceq 'pi'
    if (!$pi -and $StateRoot -ne (Join-Path $HOME '.local/state/kiro-code-review/runs')) { throw 'Use the default -StateRoot for spec-review worker permissions' }
    if ($Kind -ne 'integration' -and ($Inputs.tooling -or $Inputs.standards.Count)) { throw 'Only integration accepts tooling and standards' }
    if ($Kind -ne 'foundation' -and $Inputs.downstream.Count) { throw 'Only foundation accepts downstream tickets' }
    if ($Kind -eq 'foundation' -and !$Inputs.downstream.Count) { throw 'Supply -Downstream for foundation' }
    if ($Kind -eq 'integration' -and !$Inputs.tooling) { throw 'Supply -Tooling for integration' }
    if (!$Inputs.tickets[0] -or !$Inputs.spec -or !$Inputs.impact_note -or !$Inputs.evidence.Count) { throw 'Supply -Ticket, -Spec, -ImpactNote and -Evidence' }
    $files = @($PolicyPath,$Inputs.spec,$Inputs.impact_note) + $Inputs.tickets + $Inputs.decisions + $Inputs.evidence + $Inputs.standards + $Inputs.downstream
    if ($Inputs.tooling) { $files += $Inputs.tooling }
    if ($Rules) { $files += $Rules }
    if ($Kind -ne 'none')
    {
        $assets = @('scripts/Contract.ps1','references/worker.md','references/axes.md')
        if ($pi) { $assets += 'scripts/pi-durable.js' }
        else { $assets += 'scripts/Get-Launch.ps1','assets/agents/spec-review-worker.json','assets/workflows/spec-review-single.workflow.json','assets/workflows/spec-review-dual.workflow.json' }
        foreach ($asset in $assets)
        {
            $files += Join-Path $SkillDir $asset
        }
    }
    $pins = @(Get-IpeSpecInputs $files)
    $policy = Get-Content -LiteralPath $PolicyPath -Raw | ConvertFrom-Json -NoEnumerate
    $settings = Get-IpeSpecSettings $Config
    $tip = (Invoke-Git -Worktree $Worktree -Arguments @('rev-parse','HEAD')).Lines[0]
    if ($tip -cne $Head) { throw 'Review head is not the current committed candidate' }
    $ancestor = (Invoke-Git -Worktree $Worktree -Arguments @('merge-base',$Base,$Head)).Lines[0]
    if ($ancestor -cne $Base) { throw 'Supply the merge base as -Base' }
    $paths = Split-IpeNul (Invoke-Git -Worktree $Worktree -Arguments @('diff','--no-renames','--ignore-submodules=none','--name-only','-z',$Base,$Head)).StdOut
    if (!$paths.Count) { throw 'Empty review diff' }
    $axes = @(Resolve-IpeSpecPolicy $policy $settings $Kind $Reason $paths $Base $Head)
    $id = [guid]::NewGuid().ToString('N')
    $context = Join-Path $StateRoot "inputs-$id"
    $null = New-Item -ItemType Directory -Path $context -ErrorAction Stop
    $patch = Join-Path $context 'diff.patch'
    $null = Invoke-Git -Worktree $Worktree -Arguments @('diff','--no-ext-diff','--no-textconv','--no-color','--ignore-submodules=none',"--output=$patch",$Base,$Head)
    $candidate = [ordered]@{ base_sha = $Base; head_sha = $Head; tree_sha = (Invoke-Git -Worktree $Worktree -Arguments @('rev-parse',"$Head^{tree}")).Lines[0]
        patch_sha256 = (Get-FileHash -LiteralPath $patch).Hash.ToLowerInvariant() }
    $assignment = [ordered]@{ version = 2; assignment_id = $id; attempt_id = [guid]::NewGuid().ToString('N'); profile = $Kind
        required_axes = $axes; assigned_axes = $axes; candidate = $candidate; scope = $Scope; repo_dir = $Worktree; patch_path = $patch
        instructions = $settings.instructions } + $Inputs
    $receipt = [ordered]@{ version = 2; policy = $policy; policy_path = $PolicyPath; config_path = $ConfigPath; settings = $settings
        profile = $Kind; required_axes = $axes; assignment_id = $id; candidate = $candidate; scope = $Scope; changed_paths = $paths
        excluded = @(); inputs = $pins; model = $Model; label = $Label; state_root = $StateRoot; skill_dir = $SkillDir
        kept = @(); assignment_sha256 = '' }
    if ($Route) {
        if ($policy.run_id -cne $Route.run_id) { throw 'Foreign review run' }
        $receipt.route_sha256 = $Route.digest
        $assignment.route_sha256 = $Route.digest
    }
    New-IpeSpecAttempt $receipt $assignment $SkillDir $KiroHome $Route
}

function Resume-IpeSpecReview
{
    param($RunDir,$SkillDir,$KiroHome)
    $receipt = Get-Content -LiteralPath (Join-Path $RunDir 'spec-receipt.json') -Raw | ConvertFrom-Json -NoEnumerate
    if ($receipt.version -ne 2 -or $receipt.profile -eq 'none') { throw 'No resumable v2 assignment' }
    if ($receipt.skill_dir -ne $SkillDir -or $receipt.state_root -ne (Split-Path -Parent $RunDir)) { throw 'Review provider or run root changed' }
    $next = Join-Path $RunDir 'next-attempt.txt'
    if (Test-Path -LiteralPath $next) { throw "Already resumed; use $(Get-Content -LiteralPath $next -Raw)" }
    $path = Join-Path $RunDir 'assignment.json'
    if ((Get-FileHash -LiteralPath $path).Hash -ne $receipt.assignment_sha256) { throw 'Assignment changed' }
    $a = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -NoEnumerate
    foreach ($pin in $receipt.inputs)
    {
        if ((Get-FileHash -LiteralPath $pin.path -ErrorAction Stop).Hash -ne $pin.sha256) { throw "Changed input: $($pin.path)" }
    }
    $sourcePolicy = Get-Content -LiteralPath $receipt.policy_path -Raw | ConvertFrom-Json -NoEnumerate
    if (($sourcePolicy | ConvertTo-Json -Compress) -cne ($receipt.policy | ConvertTo-Json -Compress) -or
        $receipt.profile -cne $a.profile -or $receipt.assignment_id -cne $a.assignment_id -or
        ($receipt.required_axes -join ',') -cne ($a.required_axes -join ',') -or
        ($receipt.candidate | ConvertTo-Json -Compress) -cne ($a.candidate | ConvertTo-Json -Compress)) { throw 'Receipt does not match assignment or policy' }
    $config = Resolve-IpeConfig -Worktree $a.repo_dir -ConfigPath $receipt.config_path -Optional
    $route = Get-IpeExecutionRoute $config
    if ($route -or $receipt.PSObject.Properties['route_sha256']) {
        if (!$route -or $route.digest -cne $receipt.route_sha256 -or $route.digest -cne $a.route_sha256) { throw 'Changed execution route' }
        Assert-IpePreflight $route
        foreach ($axis in $a.assigned_axes) { $null = Get-IpeReviewProof $RunDir $axis $route -Reconcile }
    }
    $settings = Get-IpeSpecSettings $config
    if (($settings | ConvertTo-Json -Compress) -cne ($receipt.settings | ConvertTo-Json -Compress)) { throw 'Review configuration changed' }
    if ((Invoke-Git -Worktree $a.repo_dir -Arguments @('rev-parse','HEAD')).Lines[0] -cne $a.candidate.head_sha) { throw 'Stale review head' }
    if ((Get-FileHash -LiteralPath $a.patch_path).Hash -ne $a.candidate.patch_sha256) { throw 'Stale patch' }
    . (Join-Path $SkillDir 'scripts/Contract.ps1')
    Assert-SpecAssignment $a
    foreach ($prior in $receipt.kept)
    {
        if ($prior.axis -cnotin $a.required_axes -or $prior.axis -cin $a.assigned_axes -or (Get-FileHash -LiteralPath $prior.path).Hash -ne $prior.sha256) { throw "Retained result changed: $($prior.axis)" }
        $original = Get-Content -LiteralPath (Join-Path (Split-Path -Parent $prior.path) 'assignment.json') -Raw | ConvertFrom-Json -NoEnumerate
        if ($original.assignment_id -cne $a.assignment_id -or $original.attempt_id -cne $prior.attempt_id -or
            $original.profile -cne $a.profile -or ($original.candidate | ConvertTo-Json -Compress) -cne ($a.candidate | ConvertTo-Json -Compress)) { throw 'Retained assignment changed' }
        Assert-SpecResult $original $prior.axis (Get-Content -LiteralPath $prior.path -Raw | ConvertFrom-Json -NoEnumerate)
    }
    foreach ($file in (Get-ChildItem -LiteralPath $RunDir -Filter 'result-*.json'))
    {
        $axis = $file.BaseName.Substring(7)
        $result = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -NoEnumerate
        if ((Assert-SpecResult $a $axis $result -ClassifyIncomplete) -eq 'incomplete') { continue }
        $receipt.kept += [pscustomobject]@{ axis = $axis; attempt_id = $a.attempt_id; path = $file.FullName; sha256 = (Get-FileHash -LiteralPath $file.FullName).Hash }
    }
    $done = @($receipt.kept | ForEach-Object { $_.axis })
    $missing = @($a.required_axes | Where-Object { $_ -cnotin $done })
    if (!$missing.Count) { return [pscustomobject]@{ RunDir = $RunDir; Launch = $null; Kept = $receipt.kept; Report = @('All required axes complete; no launch.') } }
    $a.assigned_axes = $missing
    $a.attempt_id = [guid]::NewGuid().ToString('N')
    $retry = New-IpeSpecAttempt $receipt $a $SkillDir $KiroHome $route
    $null = New-Item -ItemType File -Path $next -Value $retry.RunDir -ErrorAction Stop
    return $retry
}
