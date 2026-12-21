# Run with a pristine archive of the old release and a separate candidate checkout.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Baseline,
      [string]$Candidate = (Resolve-Path "$PSScriptRoot/../.."))
$ErrorActionPreference = 'Stop'
$tests = Join-Path (Resolve-Path $Baseline) 'repo-toolkit/scripts/tests'
. "$tests/SelfTest.Assertions.ps1"
foreach ($file in Get-ChildItem $tests -Filter '*.Tests.ps1') { . $file.FullName }
Import-IpeForTest
$fixtures = @()
try {
    $legacy = New-ReviewFixture
    $old = Invoke-TestPrepareReview -Fixture $legacy -Arguments @{ Base=$legacy.Base; Head=$legacy.Head; Label='compat'; Scope='ticket' }
    Write-TestBytes (Join-Path $old.RunDir 'candidates/a-line-scan.json') "[]`n"
    $dual = New-V2Fixture sensitive
    $fixtures += $dual
    Write-SpecResult $dual.Run ticket
    Add-RunMetric $dual.Dir review Review Running -Ticket 07
    $exempt = New-V2Fixture none
    $fixtures += $exempt
    $receipt = Export-ReviewFindings $exempt.Run (Join-Path $exempt.Reviews '1.md')
    Set-V2Policy $exempt $receipt.Digest
    $repair = New-V2Fixture
    $fixtures += $repair
    Write-V2Finding $repair.Run
    $one = Export-ReviewFindings $repair.Run (Join-Path $repair.Reviews '1.md')
    $dir = New-V2Repair $repair 2 R1-ticket-1 $repair.Run
    Write-V2Check $dir R1-ticket-1 RESOLVED
    $two = Export-ReviewFindings $dir (Join-Path $repair.Reviews '2.md')
    Set-V2Policy $repair @($one.Digest,$two.Digest)

    # Do not regenerate any policies or receipts after switching readers.
    Remove-Module ipe
    $script:IpeModulePath = Join-Path $Candidate 'repo-toolkit/scripts/ipe.psm1'
    $script:IpeEntryPath = Join-Path $Candidate 'repo-toolkit/scripts/ipe.ps1'
    Import-IpeForTest
    $resume = Prepare-Review -ResumeRunDir $old.RunDir -SkillDir (Join-Path $Candidate 'code-review') -KiroHome $legacy.KiroHome
    Assert-Equal @('a-line-scan') @($resume.Kept)
    # Existing runs retain their original provider snapshot and its absolute path.
    $retry = Prepare-Review -ResumeRunDir $dual.Run -SkillDir (Join-Path $Baseline 'spec-review') -KiroHome $dual.KiroHome
    Assert-Equal 'correctness' $retry.Launch.inputs.axis
    Assert-Equal 1 (Get-RunSummary -RunDir $dual.Dir).Rows.Count
    foreach ($fixture in $exempt,$repair) {
        $check = $fixture.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
    }
    if ($IsWindows) {
        Test-MergeTicketReviewGateAcceptsARepairChainedToTheFullReview
        'PASS legacy merge (Windows subst)'
    }
    'PASS Kiro upgrade: legacy resume, dual resume, partial usage, exemption and repair replay'

    # Roll the reader back, not the run. Leave the old producer's evidence in place.
    Remove-Module ipe
    $script:IpeModulePath = Join-Path $Baseline 'repo-toolkit/scripts/ipe.psm1'
    $script:IpeEntryPath = Join-Path $Baseline 'repo-toolkit/scripts/ipe.ps1'
    Import-IpeForTest
    $back = Prepare-Review -ResumeRunDir $old.RunDir -SkillDir (Join-Path $Baseline 'code-review') -KiroHome $legacy.KiroHome
    Assert-Equal @('a-line-scan') @($back.Kept)
    Assert-Equal 1 (Get-RunSummary -RunDir $dual.Dir).Rows.Count
    foreach ($fixture in $exempt,$repair) {
        $check = $fixture.Check
        Assert-Equal 0 (Test-ReviewGate @check).ExitCode
    }
    'PASS Kiro rollback: legacy resume, partial usage, exemption and repair replay'
} finally {
    foreach ($fixture in $fixtures) { Remove-SpecFixture $fixture }
    if ($legacy) { Remove-ReviewFixture $legacy }
    Remove-AllTemplates
}
