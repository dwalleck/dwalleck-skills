function New-TestPiFixture($Kind='ticket')
{
    $f = New-V2Fixture $Kind -SkipPreparation
    try {
        $models = @{ default=@{model='local/glimmer'; effort='high'; endpoint='splash'; billing='local'} }
        Set-TestExecution $f pi subagents $models
        $f.Preflight.Coordinator = 'splash=local/glimmer:high'
        $f.Preflight.Available = @($f.Preflight.Coordinator)
        $pre = $f.Preflight
        $null = Test-ExecutionRoute @pre
        $f.Check.ConfigPath = $f.Merge.ConfigPath = $f.Options.ConfigPath
        $null = $f.Options.Remove('KiroHome')
        $o = $f.Options
        $f.Run = (Prepare-Review @o).RunDir
        Assert-True (!(Test-Path (Join-Path $f.KiroHome 'workflows')))
        return $f
    } catch { Remove-SpecFixture $f; throw }
}

function Set-TestPiEvent($f,$axis,$state,$result)
{
    $launch = Read-TestJson (Join-Path $f.Run 'launch.json')
    $job = $launch.args.jobs | Where-Object key -eq $axis
    Assert-Equal 'pi-local.workflow.js' (Split-Path -Leaf $launch.workflow)
    Assert-True ((Read-TestJson $job.request_path).inputs.path -contains $launch.workflow)
    $opt = $f.Runtime + @{AssignmentPath=$job.request_path;State=$state}
    if ($state -eq 'completed') {
        $opt.Artifact = Join-Path $f.Run $result
        $opt.ObservedTarget = $f.Preflight.Coordinator
        $opt.Receipt = "test/$axis"
    }
    $null = Add-ExecutionEvent @opt
}

function Test-PiReviewProfiles
{
    foreach ($kind in 'none','ticket','sensitive','integration','foundation') {
        $f = New-TestPiFixture $kind
        try {
            $a = Read-TestJson (Join-Path $f.Run 'assignment.json')
            if ($kind -eq 'none') { Assert-True (!(Test-Path (Join-Path $f.Run 'launch.json'))) }
            foreach ($axis in $a.required_axes) {
                Set-TestPiEvent $f $axis pending
                Write-SpecResult $f.Run $axis
                Set-TestPiEvent $f $axis completed "result-$axis.json"
            }
            $export = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
            if ($kind -eq 'integration') { $f.Check.Checkpoint = 'final' }
            if ($kind -eq 'foundation') { $f.Check.Checkpoint = 'foundation' }
            Set-V2Policy $f $export.Digest
            $check = $f.Check
            Assert-Equal 0 (Test-ReviewGate @check).ExitCode
            if ($kind -eq 'ticket') {
                Add-Content (Join-Path $f.Run 'result-ticket.json') ' '
                Assert-V2Refusal $f
            }
        } finally { Remove-SpecFixture $f }
    }
}

function Test-PiReviewRepair
{
    $f = New-TestPiFixture
    try {
        Set-TestPiEvent $f ticket pending
        Write-V2Finding $f.Run
        Set-TestPiEvent $f ticket completed 'result-ticket.json'
        $out = Join-Path $f.Reviews '1.md'
        $first = Export-ReviewFindings $f.Run $out
        Set-V2Policy $f $first.Digest
        Assert-V2Refusal $f Ipe.ReviewGateOpen
        Write-TestBytes (Join-Path $f.Source 'src/a.txt') "fixed`n"
        New-TempCommit $f.Source 'fix'
        $opt = $f.Runtime
        $r = Prepare-Review @opt -Base $f.Head -Head (Get-TestRevision $f.Source) -Label fix -Scope fix -PriorRunDir $f.Run -PriorReport $out -FindingIds 'R1-ticket-1' -Evidence $f.Evidence
        $f.Run = $r.RunDir
        Set-TestPiEvent $f repair pending
        Write-V2Check $f.Run R1-ticket-1 RESOLVED
        Set-TestPiEvent $f repair completed 'repair-result.json'
        $fix = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '2.md')
        Set-V2Policy $f @($first.Digest,$fix.Digest)
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
    } finally { Remove-SpecFixture $f }
}

function Test-PiReviewAudit
{
    $f = New-TestPiFixture
    try {
        Set-TestPiEvent $f ticket pending
        Write-SpecResult $f.Run ticket
        Set-TestPiEvent $f ticket completed 'result-ticket.json'
        $first = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        $opt = $f.Runtime
        $audit = Prepare-Review @opt -Profile audit -ExecutionTicket 07 -Label audit -Level max -Scope extra -Base $f.Base -Head $f.Head
        $f.Run = $audit.RunDir
        $launch = Read-TestJson $audit.LaunchPath
        Assert-Equal 10 $launch.args.angles.Count
        Set-TestPiEvent $f audit pending
        $find = @($launch.args.angles | ForEach-Object { @{key=$_;data=@{findings=@()}} })
        $result = @{attempt=$launch.request; find=$find; verify=@(); sweep=@(); kept=@()}
        $file = Join-Path $f.Run 'verified.json'
        $result | ConvertTo-Json -Depth 8 | Set-Content $file
        Assert-Throws { Invoke-IpePrivate {param($p,$a) Assert-IpePiAudit (Read-IpeV2Json $p) @{level='max'} $a} -ArgumentList @($file,$launch.request) } -MessageLike '*Incomplete Pi audit graph*'
        $result.sweep = @(@{ key='sweep';data=@{findings=@()} })
        $result | ConvertTo-Json -Depth 8 | Set-Content $file
        Set-TestPiEvent $f audit completed 'verified.json'
        $second = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '2.md') -V2Audit
        Set-V2Policy $f @($first.Digest,$second.Digest)
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
    } finally { Remove-SpecFixture $f }
}

function Test-PiReviewRecovery
{
    $f = New-TestPiFixture sensitive
    try {
        Set-TestPiEvent $f ticket pending
        Set-TestPiEvent $f correctness pending
        Write-SpecResult $f.Run ticket
        Set-TestPiEvent $f ticket completed 'result-ticket.json'
        Assert-Throws { Prepare-Review -ResumeRunDir $f.Run } -MessageLike '*unverified*'
        Set-TestPiEvent $f correctness failed
        $retry = Prepare-Review -ResumeRunDir $f.Run
        Assert-Equal @('correctness') @($retry.Launch.args.jobs.key)
        $f.Run = $retry.RunDir
        Set-TestPiEvent $f correctness pending
        Write-V2Finding $f.Run correctness CONFIRMED correctness
        Set-TestPiEvent $f correctness completed 'result-correctness.json'
        $export = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        Set-V2Policy $f $export.Digest
        Assert-V2Refusal $f Ipe.ReviewGateOpen
    } finally { Remove-SpecFixture $f }
}
