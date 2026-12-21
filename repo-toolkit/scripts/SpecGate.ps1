# V2 evidence is replayed from the provider's artifacts. The coordinator, not a reviewer,
# owns PolicyRoot and pins the ordered gate digests for each ticket/checkpoint.
function Read-IpeV2Json($Path)
{
    $obj = Read-IpeJsonFile -Path $Path -ErrorId Ipe.ReviewGateInvalid
    if ($obj -isnot [pscustomobject] -or $obj -is [array]) { throw "Expected a JSON object: $Path" }
    return $obj
}

function Get-IpeDigest($Path)
{
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash
}

function Get-IpeV2Paths($Tree,$Base,$Head)
{
    return ,(Split-IpeNul (Invoke-Git -Worktree $Tree -Arguments @('diff','--no-renames','--ignore-submodules=none','--name-only','-z',$Base,$Head)).StdOut)
}

function ConvertTo-IpeV2Finding($Item,$Axis,$Id)
{
    # Only legacy audit findings use the finder file/line shape.
    if ($Axis -eq 'audit')
    {
        $Item = [pscustomobject]@{ category=$Item.category; verdict=$Item.verdict; location="$($Item.file):$($Item.line)"
            requirement=$Item.summary; scenario=$Item.failure_scenario; evidence=$Item.evidence }
    }
    Assert-SpecFields $Item category,verdict,location,requirement,scenario,evidence
    $category = $Item.category
    $verdict = $Item.verdict
    if ($Axis -eq 'repair' -and ($category -cnotin 'correctness','acceptance','scope','risk','evidence' -or $verdict -cnotin 'CONFIRMED','PLAUSIBLE')) { throw 'Invalid new repair finding' }
    $advisory = @('smell','test-coverage','conventions') + $script:ReviewCleanupCategories
    if ($category -cnotin ($advisory + @('correctness','acceptance','scope','evidence','standard','risk')) -or
        $verdict -cnotin 'CONFIRMED','PLAUSIBLE','ADVISORY') { throw "Unmapped finding $category/$verdict" }
    $gate = if ($category -in $advisory) { 'advisory' }
        elseif ($category -in 'risk','scope') { 'decide' }
        elseif ($verdict -eq 'CONFIRMED') { 'blocking' }
        else { 'advisory' }
    [ordered]@{ id=$Id; axis=$Axis; category=$category; verdict=$verdict; gate=$gate; location=$Item.location
        requirement=$Item.requirement; scenario=$Item.scenario; evidence=$Item.evidence }
}

function Get-IpeSpecCoverage($Dir)
{
    $r = Read-IpeV2Json (Join-Path $Dir 'spec-receipt.json')
    $path = Join-Path $Dir 'assignment.json'
    $a = Read-IpeV2Json $path
    if ($r.version -ne 2 -or $a.version -ne 2 -or (Get-IpeDigest $path) -ne $r.assignment_sha256 -or
        $r.assignment_id -cne $a.assignment_id -or $r.profile -cne $a.profile -or
        ($r.candidate | ConvertTo-Json -Compress) -cne ($a.candidate | ConvertTo-Json -Compress)) { throw 'Invalid assignment receipt' }
    foreach ($pin in $r.inputs)
    {
        if ((Get-IpeDigest $pin.path) -ne $pin.sha256) { throw "Stale input $($pin.path)" }
    }
    $policy = Read-IpeV2Json $r.policy_path
    if (($policy | ConvertTo-Json -Compress) -cne ($r.policy | ConvertTo-Json -Compress)) { throw 'Changed review decision' }
    $c = $a.candidate
    if ((Get-IpeDigest $a.patch_path) -ne $c.patch_sha256 -or
        (Invoke-Git -Worktree $a.repo_dir -Arguments @('rev-parse',"$($c.head_sha)^{tree}")).Lines[0] -cne $c.tree_sha) { throw 'Stale candidate or patch' }
    if ($a.profile -eq 'none' -and ($a.assigned_axes.Count -or $r.kept.Count)) { throw 'Invalid exemption request' }
    $paths = Get-IpeV2Paths $a.repo_dir $c.base_sha $c.head_sha
    if (!$paths.Count -or (Compare-Object -CaseSensitive $paths $r.changed_paths)) { throw 'Candidate paths changed' }
    $reason = if ($a.profile -eq 'none') { $policy.reason }
    $expected = @(Resolve-IpeSpecPolicy $policy $r.settings $a.profile $reason $paths $c.base_sha $c.head_sha)
    if (($expected -join ',') -cne ($r.required_axes -join ',') -or ($expected -join ',') -cne ($a.required_axes -join ',')) { throw 'Wrong review axes' }
    if ($a.profile -ne 'none') { Assert-SpecAssignment $a }
    $results = @{}
    $pins = @()
    foreach ($kept in $r.kept)
    {
        $old = Read-IpeV2Json (Join-Path (Split-Path -Parent $kept.path) 'assignment.json')
        if ($old.attempt_id -cne $kept.attempt_id -or $kept.axis -cin $a.assigned_axes -or $results.ContainsKey($kept.axis) -or
            (Get-IpeDigest $kept.path) -ne $kept.sha256) { throw 'Invalid retained axis' }
        foreach ($key in $a.PSObject.Properties.Name)
        {
            if ($key -notin 'attempt_id','assigned_axes' -and (ConvertTo-Json $old.$key -Depth 8 -Compress) -cne (ConvertTo-Json $a.$key -Depth 8 -Compress)) { throw "Retained assignment differs: $key" }
        }
        $results[$kept.axis] = Read-IpeV2Json $kept.path
        Assert-SpecResult $old $kept.axis $results[$kept.axis]
        $pins += $kept.path
    }
    foreach ($file in (Get-ChildItem -LiteralPath $Dir -Filter 'result-*.json' -File))
    {
        $axis = $file.BaseName.Substring(7)
        if ($results.ContainsKey($axis)) { throw "Duplicate axis: $axis" }
        $results[$axis] = Read-IpeV2Json $file.FullName
        Assert-SpecResult $a $axis $results[$axis]
        $pins += $file.FullName
    }
    if ($results.Count -ne $expected.Count) { throw 'Missing or unexpected review axes' }
    foreach ($axis in $expected) { if (!$results.ContainsKey($axis)) { throw "Missing $axis" } }
    [pscustomobject]@{ Receipt=$r; Assignment=$a; Results=$results; Files=$pins }
}

function Get-IpeRepairBinding($Dir,$Report,$Worktree,$Base,$Ids,$Evidence,$Config)
{
    $path = [IO.Path]::ChangeExtension($Report,'gate.json')
    $prior = Read-IpeV2Json $path
    if ($prior.version -ne 2 -or $prior.head -cne $Base -or !(Test-IpeSamePath $Dir $prior.run_dir) -or
        !(Test-IpeSamePath $Worktree $prior.source) -or (Get-IpeDigest $Report) -ne $prior.report_sha256) { throw 'Invalid prior v2 repair report' }
    if (!$Evidence.Count -or !$Ids.Count -or @($Ids | Sort-Object -Unique).Count -ne $Ids.Count) { throw 'Provide focused evidence and unique repair IDs' }
    $count = $prior.repair_count
    if ($count -ge 2)
    {
        $policy = Read-IpeV2Json (Join-Path $Config.Review.PolicyRoot "$($prior.ticket).json")
        $approval = @($policy.actions | Where-Object { $_.action -ceq 'reassess' -and $_.after_round -eq $prior.round -and $_.decision_id -cmatch '-D[0-9]+$' -and $_.reason })
        if ($approval.Count -ne 1 -or $policy.rounds.Count -ne $prior.round -or $policy.rounds[-1] -ne (Get-IpeDigest $path)) { throw 'Pause after two repairs for reassessment' }
        $count = 0
    }
    $reports = @()
    foreach ($id in $Ids)
    {
        if ($id -cnotmatch '^R([1-9][0-9]*)-[a-z]+-[1-9][0-9]*$' -or [int]$Matches[1] -gt $prior.round) { throw "Invalid repair ID $id" }
        $reportPath = Join-Path (Split-Path -Parent $Report) "$($Matches[1]).md"
        $origin = Read-IpeV2Json ([IO.Path]::ChangeExtension($reportPath,'gate.json'))
        if ($id -cnotin $origin.findings.id -or (Get-IpeDigest $reportPath) -ne $origin.report_sha256) { throw "Unknown or stale repair ID $id" }
        $reports += $reportPath
    }
    [ordered]@{ prior_gate=(Get-IpeDigest $path); reports=@(Get-IpeSpecInputs $reports); reviewed_files=$prior.reviewed_files; repair_count=1+$count
        evidence=@(Get-IpeSpecInputs $Evidence); ids=@($Ids); binding=$null }
}

function Get-IpeV2Round($Dir,$Number,$TicketId)
{
    . (Join-Path $script:ModuleRoot '../../spec-review/scripts/Contract.ps1')
    $g = [ordered]@{ version=2; ticket=$TicketId; round=$Number; run_dir=$Dir; findings=@(); checks=@(); repair_count=0; escalation=''; prior_gate=''; limited=$false }
    $sets = [ordered]@{}
    $spec = Join-Path $Dir 'spec-receipt.json'
    if (Test-Path -LiteralPath $spec)
    {
        $data = Get-IpeSpecCoverage $Dir
        $r = $data.Receipt
        $a = $data.Assignment
        $g.kind = 'spec'; $g.profile = $r.profile; $g.policy = $r.policy; $g.settings = $r.settings
        $g.base = $a.candidate.base_sha; $g.head = $a.candidate.head_sha; $g.source = $a.repo_dir
        $g.reviewed_files = $r.changed_paths
        $files = @($spec,(Join-Path $Dir 'assignment.json')) + $data.Files
        if ($r.PSObject.Properties['route_sha256']) {
            $route = Get-IpeExecutionRoute (Resolve-IpeConfig -Worktree $a.repo_dir -ConfigPath $r.config_path)
            if (!$route -or $route.digest -cne $r.route_sha256 -or $route.digest -cne $a.route_sha256 -or $r.policy.run_id -cne $route.run_id) { throw 'Foreign execution policy' }
            $g.route_sha256 = $route.digest
            foreach ($axis in $a.assigned_axes) { $files += @(Get-IpeReviewProof $Dir $axis $route) }
            foreach ($prior in $r.kept) { $files += @(Get-IpeReviewProof (Split-Path -Parent $prior.path) $prior.axis $route) }
        }
        foreach ($axis in $a.required_axes) { $sets[$axis] = $data.Results[$axis].findings }
    }
    else
    {
        $paramsPath = Join-Path $Dir 'params.json'
        $p = Read-IpeV2Json $paramsPath
        $g.base = $p.base_sha; $g.head = $p.head_sha; $g.source = $p.source_tree
        $files = @($paramsPath,$p.context_path)
        if ($p.target_kind -eq 'repair')
        {
            $bindingPath = Join-Path $Dir 'repair-v2.json'
            $b = Read-IpeV2Json $bindingPath
            $resultPath = Join-Path $Dir 'repair-result.json'
            $v = Read-IpeV2Json $resultPath
            $patch = $p.patch_path
            $files += $bindingPath,$resultPath,$p.prior_report,(Join-Path $Dir 'assignment.md')
            if (!$b.evidence.Count -or $v.checks -isnot [array] -or $v.findings -isnot [array] -or
                $v.checks.Count -ne $b.ids.Count -or !$v.checks.Count -or (Compare-Object $p.finding_ids $b.ids -CaseSensitive)) { throw 'Incomplete repair checks' }
            Assert-SpecFields $v regressionEvidence,negativeControlEvidence
            if ($b.reports -isnot [array] -or !$b.reports.Count) { throw 'Missing original finding reports' }
            foreach ($pin in $b.reports) { if ((Get-IpeDigest $pin.path) -ne $pin.sha256) { throw 'Stale finding report' } }
            Assert-SpecFields $v.binding attempt,base_sha,head_sha,patch_sha256
            foreach ($key in 'attempt','base_sha','head_sha','patch_sha256')
            {
                if ($v.binding.$key -cne $b.binding.$key -or ($key -ne 'attempt' -and $v.binding.$key -cne $p.$key)) { throw 'Stale repair binding' }
            }
            foreach ($pin in $b.evidence) { if ((Get-IpeDigest $pin.path) -ne $pin.sha256) { throw 'Stale repair evidence' } }
            foreach ($check in $v.checks)
            {
                Assert-SpecFields $check id,verdict,evidence
                if ($check.verdict -cnotin 'RESOLVED','OPEN','UNCERTAIN') { throw 'Invalid check verdict' }
                $g.checks += [ordered]@{ id=$check.id; verdict=$check.verdict; evidence=$check.evidence }
            }
            if (Compare-Object $b.ids $v.checks.id -CaseSensitive) { throw 'Duplicate, missing or foreign repair ID' }
            $g.kind='repair'; $g.profile='repair'; $g.prior_gate=$b.prior_gate; $g.repair_count=$b.repair_count
            $g.reviewed_files=$b.reviewed_files; $g.escalation=[string]$p.escalation; $g.limited=$p.patch_limited
            $g.regression=$v.regressionEvidence; $g.negative_control=$v.negativeControlEvidence; $sets.repair=$v.findings
        }
        elseif ($p.target_kind -eq 'branch')
        {
            $resultPath = Join-Path $Dir 'verified.json'
            $v = Read-IpeV2Json $resultPath
            if ($v.kept -isnot [array]) { throw 'Invalid audit results' }
            $files += $resultPath
            $patch = $p.diff.path
            $g.kind='audit'; $g.profile='audit'; $sets.audit=$v.kept
            $g.reviewed_files = Get-IpeV2Paths $g.source $g.base $g.head
        }
        else { throw 'Unexpected provider' }
        if ($p.PSObject.Properties['route_sha256']) {
            $route = Get-IpeExecutionRoute (Resolve-IpeConfig -Worktree $g.source -ConfigPath $p.config_path)
            if (!$route -or $route.digest -cne $p.route_sha256 -or $route.harness -cne $p.execution_harness) { throw 'Changed execution policy' }
            $g.route_sha256 = $route.digest
            if ($p.execution_ticket -cne $TicketId) { throw 'Foreign review ticket' }
            $files += @(Get-IpeReviewProof $Dir $g.profile $route)
            if ($route.harness -ceq 'pi' -and $g.profile -eq 'audit') {
                $launch = Read-IpeV2Json (Join-Path $Dir 'launch.json')
                Assert-IpePiAudit $v $p $launch.request
            }
        }
        if ((Get-IpeDigest $patch) -ne $p.patch_sha256) { throw 'Changed patch' }
    }
    $g.inputs = @(Get-IpeSpecInputs $files)
    foreach ($axis in $sets.Keys)
    {
        $n = 0
        foreach ($item in $sets[$axis])
        {
            $n++
            $g.findings += ConvertTo-IpeV2Finding $item $axis "R$Number-$axis-$n"
        }
    }
    return $g
}

function Export-IpeSpecRound($Dir,$Out,$Ticket)
{
    $reviewDir = Split-Path -Parent $Out
    $id = Split-Path -Leaf $reviewDir
    $reviews = Split-Path -Parent $reviewDir
    if ((Split-Path -Leaf $reviews) -ne 'reviews' -or ($Ticket -and $Ticket -cne $id) -or (Split-Path -Leaf $Out) -cnotmatch '^([1-9][0-9]*)\.md$') { throw 'Use <run>/reviews/<id>/<round>.md' }
    $g = Get-IpeV2Round $Dir ([int]$Matches[1]) $id
    if ($g.kind -eq 'spec' -and $g.policy.ticket_id -cne $id) { throw 'Wrong review directory for ticket' }
    $lines = @("# $id review $($g.round): $($g.profile)","- Run: $Dir","- Candidate: $($g.base)..$($g.head)")
    if ($g.profile -eq 'none') { $lines += "- Exemption: $($g.policy.decision_id) $($g.policy.reason)" }
    if ($g.kind -eq 'repair') { $lines += "- Regression evidence: $($g.regression)","- Negative control: $($g.negative_control)" }
    foreach ($c in $g.checks) { $lines += "- $($c.id) $($c.verdict): $($c.evidence)" }
    foreach ($f in $g.findings)
    {
        $lines += '',"## $($f.id) [$($f.gate)] $($f.location)",$f.requirement,$f.scenario,$f.evidence
    }
    $gate = [IO.Path]::ChangeExtension($Out,'gate.json')
    $root = Split-Path -Parent $reviews
    $null = [IO.Directory]::CreateDirectory($reviewDir)
    $lock = [IO.File]::Open((Join-Path $root 'advisory.lock'),'OpenOrCreate','ReadWrite','None')
    try
    {
        Write-IpeReviewFile $Out (($lines -join "`n") + "`n")
        $g.report_sha256 = Get-IpeDigest $Out
        Write-IpeReviewFile $gate ($g | ConvertTo-Json -Depth 12)
        $backlog = @('# Advisory findings','')
        foreach ($file in (Get-ChildItem -LiteralPath $reviews -Recurse -File -Filter '*.gate.json' | Sort-Object FullName))
        {
            $row = Read-IpeV2Json $file.FullName
            if ($row.version -ne 2) { continue }
            foreach ($item in $row.findings)
            {
                if ($item.gate -eq 'advisory') { $backlog += "- $($file.Directory.Name) $($item.id) $($item.location): $($item.scenario)" }
            }
        }
        Write-IpeReviewFile (Join-Path $root 'advisory-findings.md') (($backlog -join "`n") + "`n")
        $digest = Get-IpeDigest $gate
    }
    finally { $lock.Dispose() }
    [pscustomobject]@{ GatePath=$gate; Digest=$digest; Findings=$g.findings; Report=@("$gate SHA256=$digest",($lines -join "`n")) }
}
