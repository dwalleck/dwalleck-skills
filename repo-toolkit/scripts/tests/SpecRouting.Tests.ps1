# Real provider recipes, disposable Git candidates, no workflow launch.
function New-SpecFixture
{
    Import-IpeForTest
    $f = New-ReviewFixture
    $f.Options = @{ Label = "fixture-$([guid]::NewGuid().ToString('N'))"; Scope = 'acceptance'; Worktree = $f.Repo
        Base = $f.Base; Head = $f.Head; Spec = $f.Report; Ticket = $f.Report; ImpactNote = $f.Impact; Rules = $f.Rules
        Evidence = @($f.Evidence); KiroHome = $f.KiroHome; PolicyPath = Join-Path $f.Dir 'policy.json' }
    $f.Root = Join-Path $HOME '.local/state/kiro-code-review/runs'
    return $f
}

function Set-SpecDecision($Options, $Kind, $Reason = 'risk assessment')
{
    $Options.Profile = $Kind
    @{ version = 2; run_id = 'run'; ticket_id = '07'; decision_id = 'run-D1'; minimum_profile = $Kind; reason = $Reason
        base_sha = $Options.Base; head_sha = $Options.Head } | ConvertTo-Json | Set-Content -LiteralPath $Options.PolicyPath
}

function Remove-SpecFixture($Fixture)
{
    foreach ($dir in (Get-ChildItem -LiteralPath $Fixture.Root -Directory -Filter "spec-$($Fixture.Options.Label)-*" -ErrorAction SilentlyContinue))
    {
        $file = Join-Path $dir.FullName 'assignment.json'
        if (Test-Path $file)
        {
            $id = (Read-TestJson $file).assignment_id
            if ($id -match '^[0-9a-f]{32}$') { Remove-Item -LiteralPath (Join-Path $Fixture.Root "inputs-$id") -Recurse -Force -ErrorAction SilentlyContinue }
        }
        Remove-TempDir $dir.FullName
    }
    Remove-ReviewFixture $Fixture
}

function Write-SpecResult($Directory, $Axis, $Status = 'complete')
{
    $a = Read-TestJson (Join-Path $Directory 'assignment.json')
    $reason = if ($Status -eq 'incomplete') { 'interrupted' } else { '' }
    @{ version = 2; profile = $a.profile; assignment_id = $a.assignment_id; attempt_id = $a.attempt_id
        candidate = $a.candidate; axis = $Axis; status = $Status; reason = $reason; findings = @() } |
        ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $Directory "result-$Axis.json")
}

function Test-SpecRoutingProfiles
{
    $f = New-SpecFixture
    try
    {
        foreach ($kind in 'ticket','sensitive','foundation','integration')
        {
            $o = $f.Options.Clone()
            Set-SpecDecision $o $kind
            if ($kind -eq 'foundation') { $o.Downstream = @($f.Report) }
            if ($kind -eq 'integration') { $o.Tooling = $f.Report; $o.AdditionalTickets = @($f.Rules) }
            $s = Prepare-Review @o
            $shape = if ($kind -in 'ticket','foundation') { 'single' } else { 'dual' }
            Assert-True ($s.Launch.workflowPath -like "*spec-review-$shape.workflow.json")
            Assert-Equal 'claude-test-model' $s.Launch.modelId
            Assert-Equal $kind $s.Profile
            $receipt = Read-TestJson (Join-Path $s.RunDir 'spec-receipt.json')
            Assert-Equal $f.Head $receipt.candidate.head_sha
            Assert-Equal 'run-D1' $receipt.policy.decision_id
            Assert-True (!(Test-Path (Join-Path $s.RunDir 'params.json')))
            Assert-True (!(Test-Path (Join-Path $f.KiroHome 'workflows/code-review-8.workflow.json')))
        }
        $audit = Invoke-TestPrepareReview $f @{ Base=$f.Base; Head=$f.Head; Label='audit'; Scope='explicit'; Profile='audit'; Level='high' }
        Assert-True ((Read-TestJson (Join-Path $audit.RunDir 'launch.json')).workflowPath -like '*code-review-8.workflow.json')
    }
    finally { Remove-SpecFixture $f }
}

function Test-SpecRoutingPolicyRefusals
{
    $f = New-SpecFixture
    try
    {
        $o = $f.Options
        Set-SpecDecision $o sensitive
        $o.Profile = 'ticket'
        Assert-Throws { Prepare-Review @o } -MessageLike '*cannot satisfy*'
        Set-SpecDecision $o ticket
        Assert-Throws { Prepare-Review @o -Level medium } -MessageLike '*incompatible*'
        Assert-Throws { Prepare-Review @o -SkillDir $f.Dir } -MessageLike '*review input*'
        $o.ConfigPath = New-TestConfig -Directory $f.Dir -Overrides @{ Review = "@{ SensitivePaths = @('src/*') }" }
        Assert-Throws { Prepare-Review @o } -MessageLike '*Protected path*'
        $o.Profile = 'sensitive'
        Assert-Equal 'sensitive' (Prepare-Review @o).Profile
        Set-Content $o.PolicyPath '{"version":1}'
        Assert-Throws { Prepare-Review @o } -MessageLike '*policy*'
    }
    finally { Remove-SpecFixture $f }
}

function Test-SpecRoutingExemption
{
    $f = New-SpecFixture
    try
    {
        $o = $f.Options
        $o.Reason = 'DocumentationOnly'
        $o.Base = $o.Head
        Write-TestBytes -Path (Join-Path $f.Repo 'docs/note.md') -Text 'wording'
        New-TempCommit $f.Repo 'docs'
        $o.Head = @(Invoke-TestGit $f.Repo @('rev-parse','HEAD'))[0]
        Set-SpecDecision $o none $o.Reason
        $s = Prepare-Review @o
        Assert-True ($null -eq $s.Launch)
        Assert-True (!(Test-Path (Join-Path $s.RunDir 'launch.json')))
        Assert-True (!(Test-Path (Join-Path $s.RunDir '*.gate.json')))
        Assert-Throws { Invoke-IpePrivate { param($path) Test-IpeReviewGate -ReviewDir $path } @($s.RunDir) } -MessageLike '*no review gate file*'
        $o.Base = $f.Base
        Set-SpecDecision $o none $o.Reason
        Assert-Throws { Prepare-Review @o } -MessageLike '*not eligible*'
        $o.Base = $o.Head
        Move-Item (Join-Path $f.Repo 'src/a.txt') (Join-Path $f.Repo 'docs/moved.md')
        New-TempCommit $f.Repo 'move protected path'
        $o.Head = @(Invoke-TestGit $f.Repo @('rev-parse','HEAD'))[0]
        $o.ConfigPath = New-TestConfig -Directory $f.Dir -Overrides @{ Review = "@{ SensitivePaths = @('src/*'); Exclude = @('src/*') }" }
        Set-SpecDecision $o none $o.Reason
        Assert-Throws { Prepare-Review @o } -MessageLike '*Protected path*'
    }
    finally { Remove-SpecFixture $f }
}

function Test-SpecRoutingExactApprovals
{
    $f = New-SpecFixture
    try
    {
        $o = $f.Options
        $o.Base = $f.Head
        Write-TestBytes -Path (Join-Path $f.Repo 'generated/manifest.json') -Text '{}'
        New-TempCommit $f.Repo 'generated'
        $o.Head = @(Invoke-TestGit $f.Repo @('rev-parse','HEAD'))[0]
        Set-SpecDecision $o none GeneratedMetadata
        Assert-Throws { Prepare-Review @o -Reason Formatting } -MessageLike '*approved reason*'
        Assert-Throws { Prepare-Review @o -Reason GeneratedMetadata } -MessageLike '*not eligible*'
        $o.ConfigPath = New-TestConfig -Directory $f.Dir -Overrides @{ Review = "@{ ExemptPaths = @('generated/*') }" }
        Assert-Throws { Prepare-Review @o -Reason GeneratedMetadata } -MessageLike '*exact repository-relative*'
        $o.ConfigPath = New-TestConfig -Directory $f.Dir -Overrides @{ Review = "@{ ExemptPaths = @('generated/manifest.json') }" }
        Assert-Equal 'none' (Prepare-Review @o -Reason GeneratedMetadata).Profile
        $o.Profile = 'ticket'
        $s = Prepare-Review @o
        $null = New-TestConfig -Directory $f.Dir -Overrides @{ Review = "@{ SensitivePaths = @('generated/*') }" }
        Assert-Throws { Prepare-Review -ResumeRunDir $s.RunDir -KiroHome $f.KiroHome } -MessageLike '*configuration changed*'
    }
    finally { Remove-SpecFixture $f }
}

function Test-SpecRoutingResume
{
    $f = New-SpecFixture
    try
    {
        $o = $f.Options
        Set-SpecDecision $o sensitive
        $s = Prepare-Review @o
        Write-SpecResult $s.RunDir ticket
        Write-SpecResult $s.RunDir correctness incomplete
        $retry = Prepare-Review -ResumeRunDir $s.RunDir -KiroHome $f.KiroHome
        Assert-Equal 'correctness' $retry.Launch.inputs.axis
        Assert-True ($retry.Launch.workflowPath -like '*spec-review-single.workflow.json')
        Assert-Equal 'ticket' $retry.Kept[0].axis
        Assert-Throws { Prepare-Review -ResumeRunDir $s.RunDir -KiroHome $f.KiroHome } -MessageLike '*already resumed*'
        Write-SpecResult $retry.RunDir correctness
        $done = Prepare-Review -ResumeRunDir $retry.RunDir -KiroHome $f.KiroHome
        Assert-True ($null -eq $done.Launch)
        Assert-Equal 2 $done.Kept.Count
        Add-Content (Join-Path $s.RunDir 'result-ticket.json') ' '
        Assert-Throws { Prepare-Review -ResumeRunDir $retry.RunDir -KiroHome $f.KiroHome } -MessageLike '*Retained result changed*'
    }
    finally { Remove-SpecFixture $f }
}

function Test-SpecRoutingStale
{
    $f = New-SpecFixture
    try
    {
        $o = $f.Options
        Set-SpecDecision $o ticket
        $s = Prepare-Review @o
        Write-SpecResult $s.RunDir standards
        Assert-Throws { Prepare-Review -ResumeRunDir $s.RunDir -KiroHome $f.KiroHome } -MessageLike '*mismatched axis*'
        Add-Content $f.Evidence 'changed'
        Assert-Throws { Prepare-Review -ResumeRunDir $s.RunDir -KiroHome $f.KiroHome } -MessageLike '*changed input*'
        $s = Prepare-Review @o
        Write-TestBytes -Path (Join-Path $f.Repo 'extra.md') -Text 'changed'
        New-TempCommit $f.Repo 'change head'
        Assert-Throws { Prepare-Review -ResumeRunDir $s.RunDir -KiroHome $f.KiroHome } -MessageLike '*Stale review head*'
    }
    finally { Remove-SpecFixture $f }
}
