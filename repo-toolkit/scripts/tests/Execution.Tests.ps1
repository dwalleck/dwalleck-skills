function Set-TestExecution($Fixture,$Harness='kiro',$Engine='run_workflow',$Models)
{
    $f = $Fixture
    $pin = @{ version=1; run_id='run'; harness=$Harness; engine=$Engine; delegation=$true }
    if ($Models) { $pin.models = $Models }
    $path = Join-Path $f.Dir 'execution.json'
    $pin | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
    $hash = (Get-FileHash -LiteralPath $path).Hash
    $f.Options.ConfigPath = New-TestConfig $f.Dir -Overrides @{ Review="@{ PolicyRoot = '$($f.Dir)'; ExecutionSha256 = '$hash' }" }
    $f.Runtime = @{ Worktree=$f.Options.Worktree; ConfigPath=$f.Options.ConfigPath }
    $f.Preflight = $f.Runtime + @{ RunId='run'; Harness=$Harness; Engine=$Engine; Capabilities=@('writer','independent-review','resume','structured-results','model-pin') }
}

function Test-ExecutionPreflight
{
    $f = New-SpecFixture
    try {
        Set-TestExecution $f
        $options = $f.Preflight
        Assert-Throws { Test-ExecutionRoute @options } -MessageLike '*explicit model*'
        Set-TestExecution $f kiro run_workflow @{default=@{model='base';endpoint='kiro';billing='kiro'}}
        $options = $f.Preflight
        $options.Available = @('kiro=base')
        $options.Coordinator = 'kiro=base'
        Assert-Equal 0 (Test-ExecutionRoute @options).ExitCode
        $options.Harness = 'pi'
        Assert-Throws { Test-ExecutionRoute @options } -MessageLike '*differs*'
        $options.Harness = 'kiro'
        $options.Capabilities = @('writer')
        Assert-Throws { Test-ExecutionRoute @options } -MessageLike '*Missing runtime*'
        Add-Content (Join-Path $f.Dir 'execution.json') ' '
        Assert-Throws { Test-ExecutionRoute @options } -MessageLike '*policy changed*'
        Set-TestExecution $f pi subagent
        $options = $f.Preflight
        Assert-Throws { Test-ExecutionRoute @options } -MessageLike '*Unsupported engine*'
    } finally { Remove-SpecFixture $f }
}

function Test-ExecutionModels
{
    $f = New-SpecFixture
    try {
        $models = @{ default=@{model='local/glimmer';effort='high';endpoint='splash';billing='local'}
            reviewer=@{model='cloud/reviewer';endpoint='hosted';billing='api'} }
        Set-TestExecution $f pi subagents $models
        $opt = $f.Preflight
        $opt.Coordinator='splash=local/glimmer:high'
        $opt.Available=@($opt.Coordinator)
        Assert-Throws { Test-ExecutionRoute @opt } -MessageLike '*Unavailable target*'
        $opt.Available += 'hosted=cloud/reviewer'
        $opt.Remove('Coordinator')
        Assert-Throws { Test-ExecutionRoute @opt } -MessageLike '*Coordinator session*'
        $opt.Coordinator='splash=local/glimmer:high'
        $null = Test-ExecutionRoute @opt
        $request = $f.Runtime + @{ Ticket='07'; Brief=$f.Report; Base=$f.Base; Head=$f.Head }
        $r = New-ExecutionRequest @request -Role reviewer
        Assert-Equal 'cloud/reviewer' $r.Request.model.target
        Assert-Equal 'local/glimmer:high' (New-ExecutionRequest @request -Role implementer).Request.model.target
        $event = $f.Runtime + @{AssignmentPath=$r.Path}
        $null = Add-ExecutionEvent @event -State pending
        Assert-Throws { Add-ExecutionEvent @event -State completed -Receipt a -ObservedTarget 'other=cloud/reviewer' -Artifact $f.Report } -MessageLike '*Quarantine*'
        $models.default.model='pool'
        Set-TestExecution $f pi subagents $models
        Assert-Throws { Test-ExecutionRoute @opt } -MessageLike '*concrete provider*'
        $models.default.model='local/glimmer'
        $models.default.effort='unsupported'
        Set-TestExecution $f pi subagents $models
        Assert-Throws { Test-ExecutionRoute @opt } -MessageLike '*Invalid Pi effort*'
    } finally { Remove-SpecFixture $f }
}

function Test-ExecutionKiroOverride
{
    $f = New-SpecFixture
    try {
        $models = @{ default=@{model='base';endpoint='kiro';billing='kiro'};reviewer=@{model='independent';endpoint='kiro';billing='kiro'} }
        Set-TestExecution $f kiro run_workflow $models
        $opt = $f.Preflight
        $null = Test-ExecutionRoute @opt -Available 'kiro=base','kiro=independent' -Coordinator 'kiro=base'
        $o = $f.Options
        Set-SpecDecision $o ticket
        Assert-Throws { Prepare-Review @o -Model 'base' } -MessageLike '*conflicts*'
        Assert-Equal 'independent' (Prepare-Review @o).Launch.modelId
    } finally { Remove-SpecFixture $f }
}

function Test-ExecutionKiroProof
{
    $f = New-V2Fixture sensitive -SkipPreparation
    try {
        Set-TestExecution $f kiro run_workflow @{default=@{model='base';endpoint='kiro';billing='kiro'}}
        $pre = $f.Preflight
        $null = Test-ExecutionRoute @pre -Available 'kiro=base' -Coordinator 'kiro=base'
        $f.Check.ConfigPath = $f.Options.ConfigPath
        $o = $f.Options
        $f.Run = (Prepare-Review @o).RunDir
        $jobs = (Read-TestJson (Join-Path $f.Run 'kiro-requests.json')).jobs
        Assert-Equal 2 $jobs.Count
        $out = Join-Path $f.Reviews '1.md'
        foreach ($job in $jobs) { Write-SpecResult $f.Run $job.key }
        Assert-Throws { Export-ReviewFindings $f.Run $out }
        foreach ($job in $jobs) {
            $params = $f.Runtime + @{AssignmentPath=$job.request_path}
            $artifact = Join-Path $f.Run "result-$($job.key).json"
            Assert-Throws { Add-ExecutionEvent @params -State pending } -MessageLike '*predates*'
            Remove-Item -LiteralPath $artifact
            $null = Add-ExecutionEvent @params -State pending
            Assert-Throws { Add-ExecutionEvent @params -State running -Receipt 'pi-id' } -MessageLike '*Invalid Kiro*'
            $null = Add-ExecutionEvent @params -State running -Receipt wf_0123456789abcdef
            Write-SpecResult $f.Run $job.key
            Assert-Throws { Add-ExecutionEvent @params -State completed -Receipt wf_0123456789abcdee -Artifact $artifact -ObservedTarget 'kiro=base' } -MessageLike '*Changed Kiro*'
            $null = Add-ExecutionEvent @params -State completed -Artifact $artifact -ObservedTarget 'kiro=base'
        }
        $export = Export-ReviewFindings $f.Run $out
        Set-V2Policy $f $export.Digest
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
        Add-Content (Join-Path $f.Run 'launch.json') ' '
        Assert-V2Refusal $f
    } finally { Remove-SpecFixture $f }
}

function Test-ExecutionKiroCodeProof
{
    foreach ($kind in 'repair','audit') {
        $f = New-V2Fixture ticket -SkipPreparation
        try {
            Set-TestExecution $f kiro run_workflow @{default=@{model='base';endpoint='kiro';billing='kiro'}}
            $pre = $f.Preflight
            $null = Test-ExecutionRoute @pre -Available 'kiro=base' -Coordinator 'kiro=base'
            $f.Check.ConfigPath = $f.Options.ConfigPath
            $o = $f.Options
            $f.Run = (Prepare-Review @o).RunDir
            $job = (Read-TestJson (Join-Path $f.Run 'kiro-requests.json')).jobs[0]
            $params = $f.Runtime + @{AssignmentPath=$job.request_path}
            $null = Add-ExecutionEvent @params -State pending
            if ($kind -eq 'repair') { Write-V2Finding $f.Run } else { Write-SpecResult $f.Run ticket }
            $null = Add-ExecutionEvent @params -State completed -Artifact (Join-Path $f.Run 'result-ticket.json') -Receipt wf_0123456789abcdef -ObservedTarget 'kiro=base'
            $first = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
            if ($kind -eq 'repair') { $dir = New-V2Repair $f 2 R1-ticket-1 $f.Run } else {
                $opt = $f.Runtime
                # Only this audit reads the external evidence; the earlier ticket cannot mask a missing pin.
                $auditEvidence = Join-Path $f.Dir 'audit-only.txt'
                Write-TestBytes $auditEvidence "original proof`n"
                $dir = (Prepare-Review @opt -KiroHome $f.KiroHome -StateRoot $f.StateRoot -Profile audit -ExecutionTicket 07 -Label audit -Level max -Scope extra -Base $f.Base -Head $f.Head -Evidence $auditEvidence).RunDir
            }
            $job = (Read-TestJson (Join-Path $dir 'kiro-requests.json')).jobs[0]
            Assert-Equal $kind $job.key
            $params = $f.Runtime + @{AssignmentPath=$job.request_path}
            $null = Add-ExecutionEvent @params -State pending
            if ($kind -eq 'repair') {
                Write-V2Check $dir R1-ticket-1 RESOLVED
                $artifact = Join-Path $dir 'repair-result.json'
            } else {
                $artifact = Join-Path $dir 'verified.json'
                Write-TestBytes $artifact '{"kept":[]}'
            }
            $out = Join-Path $f.Reviews '2.md'
            Assert-Throws { Export-ReviewFindings $dir $out -V2Audit:($kind -eq 'audit') } -MessageLike '*unverified*'
            $null = Add-ExecutionEvent @params -State completed -Artifact $artifact -Receipt wf_abcdef0123456789 -ObservedTarget 'kiro=base'
            $second = Export-ReviewFindings $dir $out -V2Audit:($kind -eq 'audit')
            Set-V2Policy $f @($first.Digest,$second.Digest)
            $check = $f.Check
            Assert-Equal 0 (Test-ReviewGate @check).ExitCode
            if ($kind -eq 'audit') {
                Add-Content -LiteralPath $auditEvidence 'changed after review'
                Assert-Throws { Test-ReviewGate @check } -ErrorId Ipe.ReviewGateInvalid
            }
        } finally { Remove-SpecFixture $f }
    }
}

function Test-ExecutionRecovery
{
    $f = New-SpecFixture
    try {
        Set-TestExecution $f kiro run_workflow @{default=@{model='base';endpoint='kiro';billing='kiro'}}
        $options = $f.Preflight
        $null = Test-ExecutionRoute @options -Available 'kiro=base' -Coordinator 'kiro=base'
        $request = $f.Runtime + @{ Role='implementer'; Ticket='07'; Brief=$f.Impact; Base=$f.Base; Head=$f.Head }
        $r = New-ExecutionRequest @request
        $event = $f.Runtime + @{AssignmentPath=$r.Path}
        Assert-Throws { Add-ExecutionEvent @event -State running } -MessageLike '*pending*'
        Assert-Equal 'new submission' (Add-ExecutionEvent @event -State pending).Action
        Assert-Equal 'duplicate; do not dispatch' (Add-ExecutionEvent @event -State pending).Action
        $null = Add-ExecutionEvent @event -State unknown
        Assert-Throws { Add-ExecutionEvent @event -State pending } -MessageLike '*restart*'
        $null = Add-ExecutionEvent @event -State running -Receipt 'external-id'
        $null = Add-ExecutionEvent @event -State waiting
        Assert-Throws { Add-ExecutionEvent @event -State completed } -MessageLike '*artifact*'
        Assert-Equal 'base' $r.Request.model.target
        Assert-Throws { Add-ExecutionEvent @event -State completed -Artifact $f.Report } -MessageLike '*Quarantine*'
        Assert-Throws { Add-ExecutionEvent @event -State completed -Artifact $f.Report -ObservedTarget 'kiro=other' } -MessageLike '*Quarantine*'
        $null = Add-ExecutionEvent @event -State completed -Artifact $f.Report -ObservedTarget 'kiro=base'
        Assert-Equal 'duplicate; do not dispatch' (Add-ExecutionEvent @event -State completed -Artifact $f.Report -ObservedTarget 'kiro=base').Action
        Assert-Throws { Add-ExecutionEvent @event -State failed } -MessageLike '*restart*'
        Add-Content $r.Path ' '
        Assert-Throws { Add-ExecutionEvent @event -State completed -Artifact $f.Report } -MessageLike '*changed assignment*'
    } finally { Remove-SpecFixture $f }
}
