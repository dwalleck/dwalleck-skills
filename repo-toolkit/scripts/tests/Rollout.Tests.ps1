# Offline provider artifacts, actual preparation/export/replay, Git and isolated run state.
function Test-RolloutExemptMerge
{
    $f = New-V2Fixture none
    try
    {
        Assert-True (!(Test-Path (Join-Path $f.Run 'launch.json')))
        $e = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        Set-V2Policy $f $e.Digest
        $m = $f.Merge
        $result = Use-TestEnvironment (Get-TestGitIdentity) { Merge-Ticket @m -ReviewDir $f.Reviews -FastForwardOnly }
        Assert-Equal $f.Options.Head $result.Commit
        Assert-Equal $f.Options.Head (Get-TestRevision $f.Target)
        Assert-Equal 0 (Get-RunSummary -RunDir $f.Dir).Rows.Count
    }
    finally { Remove-SpecFixture $f }
}

function Test-RolloutRepairMergeAndBilling
{
    $f = New-V2Fixture
    try
    {
        Write-V2Finding $f.Run
        $first = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        Add-RunMetric $f.Dir rev Review Running -Ticket 07
        Add-RunMetric $f.Dir rev Review Passed -Ticket 07 -Profile ticket -Workers 1 -GatePath $first.GatePath -Credits 3 -Revision 1
        $dir = New-V2Repair $f 2 R1-ticket-1 $f.Run
        Write-V2Check $dir R1-ticket-1 RESOLVED
        $second = Export-ReviewFindings $dir (Join-Path $f.Reviews '2.md')
        Add-RunMetric $f.Dir fix RepairReview Passed -Ticket 07 -Workers 1 -GatePath $second.GatePath -Credits 2
        $summary = Get-RunSummary -RunDir $f.Dir
        Assert-Equal 5 $summary.Credits
        Assert-Equal 1 ($summary.Rows | Where-Object Operation -eq Review).Blocking
        Assert-Equal 1 @(Get-ChildItem $f.StateRoot -Directory).Count
        Assert-True ((Read-TestJson (Join-Path $dir 'launch.json')).workflowPath -like '*code-review-repair.workflow.json')
        Set-V2Policy $f @($first.Digest,$second.Digest)
        $m = $f.Merge
        $result = Use-TestEnvironment (Get-TestGitIdentity) { Merge-Ticket @m -ReviewDir $f.Reviews }
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $f.Check.Head (Get-TestRevision $f.Target 'HEAD^2')
    }
    finally { Remove-SpecFixture $f }
}

function Test-RolloutResumeBudgetIsolation
{
    $f = New-V2Fixture sensitive
    $other = New-TempDir
    try
    {
        Set-Content (Join-Path $f.Dir 'cost.json') '{"BudgetCredits":5}'
        $module = $script:IpeModulePath
        @($f.Dir,$other) | ForEach-Object -Parallel {
            Import-Module $using:module -DisableNameChecking
            Add-RunMetric $_ review Review Running -Ticket 07
            Add-RunMetric $_ review Review Failed -Ticket 07 -Credits 4 -Revision 1
        } -ThrottleLimit 2
        Write-SpecResult $f.Run ticket
        $retry = Prepare-Review -ResumeRunDir $f.Run -KiroHome $f.KiroHome
        Assert-Equal 'correctness' $retry.Launch.inputs.axis
        Write-V2Finding $retry.RunDir correctness PLAUSIBLE correctness
        $e = Export-ReviewFindings $retry.RunDir (Join-Path $f.Reviews '1.md')
        Set-V2Policy $f $e.Digest
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
        Add-RunMetric $f.Dir retry Review Running -Ticket 07
        $partial = Get-RunSummary -RunDir $f.Dir
        Assert-Equal 'partial' $partial.Coverage
        Assert-True ($partial.Warnings.Count -gt 0)
        1..2 | ForEach-Object { Add-RunMetric $f.Dir retry Review Passed -Ticket 07 -Credits 1 -Revision 1 -Workers 1 -GatePath $e.GatePath }
        $s = Get-RunSummary -RunDir $f.Dir
        Assert-Equal 5 $s.Credits
        Assert-Equal 2 $s.Rows.Count
        Assert-True $s.Pause
        Assert-Equal 4 (Get-RunSummary -RunDir $other).Credits
        Assert-True (!(Get-RunSummary -RunDir $other).Pause)
        Assert-Equal 9 (Get-RunSummary -RunDir $f.Dir,$other).Credits
    }
    finally { Remove-SpecFixture $f; Remove-TempDir $other }
}

function Test-RolloutFastForwardMoved
{
    $f = New-V2Fixture
    try
    {
        Write-SpecResult $f.Run ticket
        $e = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        Set-V2Policy $f $e.Digest
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
        Write-TestBytes (Join-Path $f.Source 'extra.txt') 'late'
        New-TempCommit $f.Source 'after authorization'
        Assert-Throws {
            & (Get-Module ipe) { param($fixture)
                $cfg = Resolve-IpeConfig -Worktree $fixture.Target -ConfigPath $fixture.Options.ConfigPath
                Invoke-IpeFastForwardMerge -Integration $fixture.Target -Source $fixture.Source -Branch main -Id 07 -Feature demo -Config $cfg -AuthorizedBase $fixture.Base -AuthorizedHead $fixture.Head
            } $f
        } -ErrorId Ipe.ReviewGateInvalid -MessageLike '*pins moved*'
        Assert-Equal $f.Base (Get-TestRevision $f.Target)
    }
    finally { Remove-SpecFixture $f }
}

function Test-RolloutMixedFinal
{
    $f = New-V2Fixture integration
    try
    {
        $check = $f.Check
        $check.Checkpoint = 'final'
        Write-SpecResult $f.Run spec
        Write-SpecResult $f.Run standards
        $one = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        $o = $f.Options.Clone()
        $o.Remove('Tooling')
        $o.PolicyPath = Join-Path $f.Dir 'sensitive.json'
        Set-SpecDecision $o sensitive
        $s = Prepare-Review @o
        Write-SpecResult $s.RunDir ticket
        Write-SpecResult $s.RunDir correctness
        $two = Export-ReviewFindings $s.RunDir (Join-Path $f.Reviews '2.md')
        $history = @($one.Digest)
        foreach ($n in 1..4)
        {
            if ($n -eq 2) { $history += $two.Digest }
            if ($n -ge 3)
            {
                $o = $f.Options.Clone()
                if ($n -eq 4)
                {
                    Write-TestBytes (Join-Path $f.Source 'src/a.txt') 'new'
                    New-TempCommit $f.Source 'later final'
                    $o.Head = Get-TestRevision $f.Source
                    $o.PolicyPath = Join-Path $f.Dir 'new.json'
                    Set-SpecDecision $o integration
                }
                $fresh = Prepare-Review @o
                Write-SpecResult $fresh.RunDir spec
                Write-SpecResult $fresh.RunDir standards
                $history += (Export-ReviewFindings $fresh.RunDir (Join-Path $f.Reviews "$n.md")).Digest
            }
            Set-V2Policy $f $history
            $p = Read-TestJson $f.Policy
            $p.require_sensitive = $true
            $p | ConvertTo-Json -Depth 6 | Set-Content $f.Policy
            if ($n -eq 3) { Assert-Equal 0 (Test-ReviewGate @check).ExitCode }
            else { Assert-Throws { Test-ReviewGate @check } -ErrorId Ipe.ReviewGateInvalid }
        }
    }
    finally { Remove-SpecFixture $f }
}

function Test-RolloutLatePromotion
{
    $f = New-V2Fixture sensitive
    try
    {
        Write-V2Finding $f.Run
        Write-V2Finding $f.Run correctness PLAUSIBLE correctness
        $first = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        $dir = New-V2Repair $f 2 R1-ticket-1 $f.Run
        Write-V2Check $dir R1-ticket-1 RESOLVED
        $second = Export-ReviewFindings $dir (Join-Path $f.Reviews '2.md')
        $history = @($first.Digest,$second.Digest)
        $action = @(@{ action='promote'; after_round=2; decision_id='run-D8'; reason='new evidence'; id='R1-correctness-1' })
        Set-V2Policy $f $history $action
        Assert-V2Refusal $f Ipe.ReviewGateOpen
        $last = New-V2Repair $f 3 R1-correctness-1 $dir
        Write-V2Check $last R1-correctness-1 RESOLVED
        $third = Export-ReviewFindings $last (Join-Path $f.Reviews '3.md')
        Set-V2Policy $f ($history + $third.Digest) $action
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
    }
    finally { Remove-SpecFixture $f }
}
