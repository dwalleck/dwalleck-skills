function New-V2Fixture($Kind='ticket',[switch]$SkipPreparation)
{
    $f = New-SpecFixture
    $o = $f.Options
    $f.Source = [string](Invoke-TestGit $f.Repo @('rev-parse','--show-toplevel'))
    $f.Source = [IO.Path]::GetFullPath($f.Source)
    $o.Worktree = $f.Source
    Add-Content (Join-Path $f.Source '.git/info/exclude') "`n.ipe-logs/"
    $f.Target = Join-Path $f.Dir 'integration'
    $f.Reviews = Join-Path $f.Dir 'reviews/07'
    $f.Policy = Join-Path $f.Dir '07.json'
    $o.ConfigPath = New-TestConfig $f.Dir -Overrides @{ Review = "@{ PolicyRoot = '$($f.Dir)' }" }
    if ($Kind -eq 'none')
    {
        $o.Base = $o.Head
        Write-TestBytes (Join-Path $f.Source 'docs/note.md') "note`n"
        New-TempCommit $f.Source 'documentation'
        $o.Head = Get-TestRevision $f.Source
        $o.Reason = 'DocumentationOnly'
        Set-SpecDecision $o none DocumentationOnly
    }
    else { Set-SpecDecision $o $Kind }
    if ($Kind -eq 'foundation') { $o.Downstream = @($f.Report) }
    if ($Kind -eq 'integration') { $o.Tooling = $f.Report }
    $null = Invoke-TestGit $f.Source @('worktree','add','-qb','integration',$f.Target,$o.Base)
    if (!$SkipPreparation) { $f.Run = (Prepare-Review @o).RunDir }
    $f.Merge = @{ Source=$f.Source; Integration=$f.Target; Feature='demo'; Id='07'; ConfigPath=$o.ConfigPath }
    $f.Check = @{ Worktree=$f.Source; Id='07'; ConfigPath=$o.ConfigPath; Base=$o.Base; Head=$o.Head; Checkpoint='ticket'; ReviewDir=$f.Reviews }
    return $f
}

function Set-V2Policy($Fixture,$Rounds,$Actions=@(),$Result='pass')
{
    $f = $Fixture
    $p = Read-TestJson $f.Options.PolicyPath
    $p.head_sha = Get-TestRevision $f.Source
    $f.Check.Head = $p.head_sha
    $null = Write-ImplementerRecord -Fixture $f -Head $p.head_sha -Result $Result
    $proof = Save-VerificationEvidence -Root $f.Dir -Stage final -Revision $p.head_sha -Paths (Join-Path $f.Source '.ipe-logs/last-full-check.json')
    $p | Add-Member -NotePropertyMembers @{ rounds=@($Rounds); actions=@($Actions); checkpoint=$f.Check.Checkpoint; require_follow_up=$false; require_sensitive=$false
        manifest=$proof.Manifest; manifest_sha256=(Get-FileHash $proof.Manifest).Hash }
    $p | ConvertTo-Json -Depth 8 | Set-Content $f.Policy
}

function Write-V2Finding($Dir,$Category='correctness',$Verdict='CONFIRMED',$Axis='ticket')
{
    Write-SpecResult $Dir $Axis
    $file = Join-Path $Dir "result-$Axis.json"
    $r = Read-TestJson $file
    $r.findings = @(@{ category=$Category; verdict=$Verdict; requirement='AC1'; scenario='missing guard'; location='src/a.txt:1'; evidence='negative case' })
    $r | ConvertTo-Json -Depth 6 | Set-Content $file
}

function Assert-V2Refusal($Fixture,$ErrorId='Ipe.ReviewGateInvalid',[switch]$Continue)
{
    $argsForMerge = $Fixture.Merge
    Assert-Throws { Merge-Ticket @argsForMerge -ReviewDir $Fixture.Reviews -Continue:$Continue } -ErrorId $ErrorId
    Assert-Equal $Fixture.Options.Base (Get-TestRevision $Fixture.Target)
}

function Test-V2GateCleanMerge
{
    $f = New-V2Fixture
    try
    {
        Write-SpecResult $f.Run ticket
        $export = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        Set-V2Policy $f $export.Digest
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
        $merge = $f.Merge
        Assert-Throws { Merge-Ticket @merge } -ErrorId Ipe.ReviewGateInvalid
        Assert-Throws { Merge-Ticket @merge -Continue } -ErrorId Ipe.ReviewGateInvalid
        Assert-Throws { Merge-Ticket @merge -FastForwardOnly } -ErrorId Ipe.ReviewGateInvalid
        Assert-Equal $f.Options.Base (Get-TestRevision $f.Target)
        Install-MergeSeams
        $state = New-MergeState
        $result = Use-TestEnvironment (Get-TestGitIdentity) { Merge-Ticket @merge -ReviewDir $f.Reviews }
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 0 $state.Checks.Count
        Assert-Equal $f.Options.Head (Get-TestRevision $f.Target 'HEAD^2')
    }
    finally { Remove-SpecFixture $f }
}

function Test-V2GateExemptionAndContinue
{
    $f = New-V2Fixture none
    try
    {
        $e = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        Set-V2Policy $f $e.Digest -Result fail
        Assert-V2Refusal $f
        Set-V2Policy $f $e.Digest
        $check = $f.Check
        Assert-True ((Test-ReviewGate @check).Report -like '*exemption*')
        $null = Use-TestEnvironment (Get-TestGitIdentity) { Invoke-TestGit $f.Target @('merge','--no-ff','--no-commit',$f.Options.Head) }
        Write-TestBytes (Join-Path $f.Target 'extra.txt') 'unreviewed resolution'
        $null = Invoke-TestGit $f.Target @('add','extra.txt')
        Assert-V2Refusal $f -Continue
    }
    finally { Remove-SpecFixture $f }
}

function Test-V2GateDualAndAdvisory
{
    $f = New-V2Fixture sensitive
    try
    {
        $out = Join-Path $f.Reviews '1.md'
        Write-V2Finding $f.Run correctness PLAUSIBLE
        Assert-Throws { Export-ReviewFindings $f.Run $out } -MessageLike '*axes*'
        Write-SpecResult $f.Run correctness
        $e = Export-ReviewFindings $f.Run $out
        Assert-Equal $e.Digest (Export-ReviewFindings $f.Run $out).Digest
        Assert-Equal 1 @(Select-String -Path (Join-Path $f.Dir 'advisory-findings.md') -Pattern R1-ticket-1).Count
        Set-V2Policy $f $e.Digest
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
        Set-V2Policy $f $e.Digest @(@{ id='R1-ticket-1'; action='promote'; after_round=1; decision_id='D2'; reason='material' })
        Assert-V2Refusal $f Ipe.ReviewGateOpen
        Remove-Item (Join-Path $f.Run 'result-correctness.json')
        Assert-V2Refusal $f
        Set-Content $e.GatePath '{"version":1,"findings":[]}'
        Set-V2Policy $f (Get-FileHash $e.GatePath).Hash
        Assert-V2Refusal $f
    }
    finally { Remove-SpecFixture $f }
}

function New-V2Repair($Fixture,$Round,$Id,$Prior,$Escalation)
{
    $f = $Fixture
    $base = Get-TestRevision $f.Source
    $file = if ($Escalation -eq 'outside-files') { 'extra.txt' } else { 'src/a.txt' }
    Write-TestBytes (Join-Path $f.Source $file) "repair $Round`n"
    New-TempCommit $f.Source "repair $Round"
    $argsForRepair = @{ Worktree=$f.Source; Base=$base; Head=(Get-TestRevision $f.Source); Label="repair$Round"; Scope='fix'
        KiroHome=$f.KiroHome; StateRoot=$f.StateRoot; PriorRunDir=$Prior; PriorReport=(Join-Path $f.Reviews "$($Round-1).md")
        FindingIds=@($Id); Evidence=@($f.Evidence); ConfigPath=$f.Options.ConfigPath }
    if ($Escalation)
    {
        $argsForRepair.Full = $true
        $argsForRepair.Escalation = $Escalation
        $argsForRepair.EscalationNote = 'changed API'
    }
    $repair = Prepare-Review @argsForRepair
    Assert-Equal 'code-review-repair' $repair.Recipe
    return $repair.RunDir
}

function Write-V2Check($Dir,$Id,$Verdict)
{
    $b = Read-TestJson (Join-Path $Dir 'repair-v2.json')
    @{ binding=$b.binding; checks=@(@{ id=$Id; verdict=$Verdict; evidence='checked assertions' }); regressionEvidence='callers still pass'; negativeControlEvidence='negative control passes'; findings=@() } |
        ConvertTo-Json -Depth 8 | Set-Content (Join-Path $Dir 'repair-result.json')
}

function Test-V2GateRepairs
{
    $f = New-V2Fixture
    try
    {
        Write-V2Finding $f.Run
        $first = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        Set-V2Policy $f $first.Digest
        Assert-V2Refusal $f Ipe.ReviewGateOpen
        $dir = New-V2Repair $f 2 R1-ticket-1 $f.Run
        $out = Join-Path $f.Reviews '2.md'
        Write-V2Check $dir foreign RESOLVED
        Assert-Throws { Export-ReviewFindings $dir $out } -MessageLike '*foreign*'
        Write-V2Check $dir R1-ticket-1 UNCERTAIN
        $second = Export-ReviewFindings $dir $out
        Set-V2Policy $f @($first.Digest,$second.Digest)
        Assert-V2Refusal $f Ipe.ReviewGateOpen
        $next = New-V2Repair $f 3 R1-ticket-1 $dir
        Write-V2Check $next R1-ticket-1 OPEN
        $third = Export-ReviewFindings $next (Join-Path $f.Reviews '3.md')
        Set-V2Policy $f @($first.Digest,$second.Digest,$third.Digest)
        $check = $f.Check
        Assert-Throws { Test-ReviewGate @check } -ErrorId Ipe.ReviewGateOpen -MessageLike '*reassessment*'
        $decision = @(@{ action='reassess'; after_round=3; decision_id='run-D3'; reason='approved changed approach' })
        Set-V2Policy $f @($first.Digest,$second.Digest,$third.Digest) $decision
        Assert-Throws { Test-ReviewGate @check } -ErrorId Ipe.ReviewGateOpen -MessageLike '*R1-ticket-1*'
        $last = New-V2Repair $f 4 R1-ticket-1 $next
        Write-V2Check $last R1-ticket-1 RESOLVED
        $fourth = Export-ReviewFindings $last (Join-Path $f.Reviews '4.md')
        $history = @($first.Digest,$second.Digest,$third.Digest,$fourth.Digest)
        Set-V2Policy $f $history
        Assert-V2Refusal $f
        Set-V2Policy $f $history $decision
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
    }
    finally { Remove-SpecFixture $f }
}

function Test-V2GateEscalation
{
    $f = New-V2Fixture
    try
    {
        Write-V2Finding $f.Run
        $first = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        $repair = New-V2Repair $f 2 R1-ticket-1 $f.Run new-seam
        Write-V2Check $repair R1-ticket-1 RESOLVED
        $second = Export-ReviewFindings $repair (Join-Path $f.Reviews '2.md')
        Set-V2Policy $f @($first.Digest,$second.Digest)
        Assert-V2Refusal $f
        $o = $f.Options.Clone()
        $o.Head = Get-TestRevision $f.Source
        $o.PolicyPath = Join-Path $f.Dir 'updated.json'
        Set-SpecDecision $o sensitive
        $fresh = (Prepare-Review @o).RunDir
        Write-V2Finding $fresh
        Write-SpecResult $fresh correctness
        $third = Export-ReviewFindings $fresh (Join-Path $f.Reviews '3.md')
        Set-V2Policy $f @($first.Digest,$second.Digest,$third.Digest)
        $check = $f.Check
        Assert-Throws { Test-ReviewGate @check } -ErrorId Ipe.ReviewGateOpen -MessageLike '*R3-ticket-1*'
        Write-SpecResult $fresh ticket
        $third = Export-ReviewFindings $fresh (Join-Path $f.Reviews '3.md')
        Set-V2Policy $f @($first.Digest,$second.Digest,$third.Digest)
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
    }
    finally { Remove-SpecFixture $f }
}

function Test-V2GateCheckpoints
{
    foreach ($kind in 'foundation','integration')
    {
        $f = New-V2Fixture $kind
        try
        {
            $check = $f.Check
            if ($kind -eq 'foundation') { $check.Checkpoint='foundation'; Write-SpecResult $f.Run foundation }
            else { $check.Checkpoint='final'; Write-SpecResult $f.Run spec; Write-SpecResult $f.Run standards }
            $e = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
            Set-V2Policy $f $e.Digest
            Assert-Equal 0 (Test-ReviewGate @check).ExitCode
            Assert-V2Refusal $f
            if ($kind -eq 'integration')
            {
                Add-Content (Read-TestJson $f.Policy).manifest ' '
                Assert-Throws { Test-ReviewGate @check } -ErrorId Ipe.ReviewGateInvalid -MessageLike '*manifest*'
            }
        }
        finally { Remove-SpecFixture $f }
    }
}

function Test-V2GateAuditAndTracker
{
    $f = New-V2Fixture
    try
    {
        Write-SpecResult $f.Run ticket
        $e = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        $audit = Prepare-Review -Profile audit -Label extra -Worktree $f.Source -Scope audit -Base $f.Base -Head $f.Head -StateRoot $f.StateRoot -KiroHome $f.KiroHome
        $item = New-TestFinding @{ category='test-coverage'; verdict='CONFIRMED'; id='C1' }
        @{ kept=@($item) } | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $audit.RunDir 'verified.json')
        $other = Export-ReviewFindings $audit.RunDir (Join-Path $f.Reviews '2.md') -V2Audit
        Set-V2Policy $f @($e.Digest,$other.Digest)
        $p = Read-TestJson $f.Policy
        $p.require_follow_up = $true
        $p | ConvertTo-Json -Depth 6 | Set-Content $f.Policy
        Assert-V2Refusal $f Ipe.ReviewGateOpen
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check -FollowUpTicket 'tracker-91').ExitCode
        $item.category = 'unknown'
        @{ kept=@($item) } | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $audit.RunDir 'verified.json')
        Assert-Throws { Export-ReviewFindings $audit.RunDir (Join-Path $f.Reviews '2.md') -V2Audit } -MessageLike '*unmapped*'
    }
    finally { Remove-SpecFixture $f }
}

function Test-V2GateRetainedAxisAndStalePolicy
{
    $f = New-V2Fixture sensitive
    try
    {
        Write-SpecResult $f.Run ticket
        $retry = Prepare-Review -ResumeRunDir $f.Run -KiroHome $f.KiroHome
        Write-SpecResult $retry.RunDir correctness
        $e = Export-ReviewFindings $retry.RunDir (Join-Path $f.Reviews '1.md')
        Set-V2Policy $f $e.Digest
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
        Write-SpecResult $retry.RunDir ticket
        Assert-V2Refusal $f
        Remove-Item (Join-Path $retry.RunDir 'result-ticket.json')
        Write-TestBytes (Join-Path $f.Target 'other') 'moved integration'
        New-TempCommit $f.Target 'advance integration'
        $tip = Get-TestRevision $f.Target
        $merge = $f.Merge
        Assert-Throws { Merge-Ticket @merge -ReviewDir $f.Reviews } -ErrorId Ipe.ReviewGateInvalid
        Assert-Equal $tip (Get-TestRevision $f.Target)
    }
    finally { Remove-SpecFixture $f }
}

function Test-V2GateDisposition
{
    $f = New-V2Fixture
    try
    {
        Write-V2Finding $f.Run risk PLAUSIBLE
        $e = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        Set-V2Policy $f $e.Digest
        Assert-V2Refusal $f Ipe.ReviewGateOpen
        $actions = @(@{ id='R1-ticket-1'; action='dispose'; after_round=1; decision_id='D2'; reason='accepted by owner' })
        Set-V2Policy $f $e.Digest $actions
        $check = $f.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
        Write-V2Finding $f.Run
        $e = Export-ReviewFindings $f.Run (Join-Path $f.Reviews '1.md')
        Set-V2Policy $f $e.Digest $actions
        Assert-V2Refusal $f
    }
    finally { Remove-SpecFixture $f }
}
