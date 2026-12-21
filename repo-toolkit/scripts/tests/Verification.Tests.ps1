# Read-only comparisons and host-local evidence. Real Git pins; synthetic inputs only.
function Test-VerificationMutationBaselineDistinguishesHistoricalFromRequiredAndChanged
{
    Import-IpeForTest
    $base = New-TempRepo
    $candidate = New-TempDir
    try
    {
        $null = New-TestConfig -Directory $base -FileName '.repo-toolkit.psd1'
        $dir = Join-Path $base '.scratch/legacy/mutations'
        Write-TestBytes "$base/src/Calc.cs" "other expression`n"
        $null = Write-MutationRecord $dir old (Get-CalcRecord -Id old -Replace 'other expression')
        $null = Write-MutationRecord $dir gone (Get-CalcRecord -Id gone -File 'src/Gone.cs')
        $null = Write-MutationRecord $dir good (Get-CalcRecord -Id good -Find 'other expression')
        New-TempCommit $base
        $pin = Invoke-TestGit $base @('rev-parse','HEAD')
        $null = Invoke-TestGit $base @('clone','-q','.', $candidate)
        Write-TestBytes "$candidate/unrelated" 'new work'
        New-TempCommit $candidate
        $params = @{Worktree=$candidate; Integration=$base; Base=$pin; Feature='current'}
        $r = Compare-MutationBaseline @params
        Assert-Equal 0 $r.ExitCode
        Assert-Equal @('legacy:gone','legacy:old') @($r.Historical | Sort-Object)
        Assert-Contains ($r.Report -join "`n") 'src/Gone.cs not found'
        Assert-Equal 1 (Compare-MutationBaseline @params -Required 'legacy:old').ExitCode
        Assert-Throws { Compare-MutationBaseline @params -Required 'legacy:typo' } -MessageLike '*legacy:typo*'
        $params.Feature = 'legacy'
        Assert-Equal 1 (Compare-MutationBaseline @params).ExitCode
        $params.Feature = 'current'
        Write-TestBytes "$candidate/src/Calc.cs" "other expression`nunrelated edit"
        New-TempCommit $candidate
        Assert-Equal 0 (Compare-MutationBaseline @params).ExitCode
        Assert-Equal 0 (Invoke-Mutations -Worktree $candidate -Feature legacy -ValidateOnly -Only good).ExitCode
        Assert-Equal 1 (Invoke-Mutations -Worktree $candidate -Feature legacy -ValidateOnly -Only gone).ExitCode
        Assert-Equal 0 (Invoke-Mutations -Worktree $candidate -Feature legacy -ValidateOnly -AffectedSince $pin).ExitCode
        Write-TestBytes "$candidate/src/Calc.cs" 'different expression'
        Assert-Throws { Compare-MutationBaseline @params } -MessageLike '*clean*'
        New-TempCommit $candidate
        $r = Compare-MutationBaseline @params
        Assert-Equal 1 $r.ExitCode
        Assert-Equal @('legacy:good','legacy:old') @($r.Blocking | Sort-Object)
        Assert-Equal @('legacy:gone') @($r.Historical)
        Write-TestBytes "$candidate/src/Calc.cs" 'other expression and a + b'
        $null = Write-MutationRecord "$candidate/.scratch/legacy/mutations" gone (Get-CalcRecord -Id gone -File 'src/NewMissing.cs')
        New-TempCommit $candidate
        $r = Compare-MutationBaseline @params
        Assert-Equal @('legacy:gone') @($r.Blocking)
        Assert-Contains ($r.Report -join "`n") 'restored legacy:old'
        $null = Write-MutationRecord "$candidate/.scratch/legacy/mutations" new (Get-CalcRecord -Id new -ExpectedMatches 3)
        Remove-Item "$candidate/.scratch/legacy/mutations/good.md"
        New-TempCommit $candidate
        $r = Compare-MutationBaseline @params
        Assert-Contains $r.Blocking 'legacy:good'
        Assert-Contains $r.Blocking 'legacy:new'
        $params.Base = '0' * 40
        Assert-Throws { Compare-MutationBaseline @params } -MessageLike '*pin*'
    }
    finally { Remove-TempDir $candidate; Remove-TempDir $base }
}

function New-VerificationTrx
{
    param([string[]]$Ids = @('a','b'))
    $results = foreach ($id in $Ids) { "<UnitTestResult testId='$id' testName='case-$id' outcome='Passed'/>" }
    $definitions = foreach ($id in $Ids) { "<UnitTest id='$id'><TestMethod className='Suite' name='Run'/></UnitTest>" }
    return "<TestRun xmlns='http://microsoft.com/schemas/VisualStudio/TeamTest/2010'><Results>$results</Results><TestDefinitions>$definitions</TestDefinitions><ResultSummary outcome='Completed'><Counters total='2' executed='2' passed='2'/></ResultSummary></TestRun>"
}

function Test-VerificationTrxComparesActualIdentitiesAndRejectsIncompleteResults
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $paths = @("$dir/a.trx", "$dir/b.trx")
        $original = New-VerificationTrx
        Write-TestBytes $paths[0] $original
        Write-TestBytes $paths[1] (New-VerificationTrx @('b','a'))
        $ok = Compare-TrxIdentity -Paths $paths
        Assert-Equal 0 $ok.ExitCode
        Assert-Equal 2 $ok.Count
        Assert-Equal 64 $ok.Sha256.Length
        Assert-Throws { Compare-TrxIdentity -Paths @($paths[0],$paths[0]) } -MessageLike '*distinct*'
        foreach ($different in @((New-VerificationTrx @('a','c')), $original.Replace('Suite','suite'),
                $original.Replace('case-b','case-B'), $original.Replace('Run''','Other''')))
        {
            Write-TestBytes $paths[1] $different
            Assert-Throws { Compare-TrxIdentity -Paths $paths } -MessageLike '*identities differ*'
        }
        foreach ($bad in @((New-VerificationTrx @('a','a')), $original.Replace("testId='b'", "testId='a'"),
                $original.Replace("testId='a'", "testId='z'"), $original.Replace('Passed','Failed'),
                $original.Replace('Completed','Failed'), $original.Replace("total='2'", "total='1'"),
                $original.Replace("name='Run'", "name=''"), '<TestRun/>'))
        {
            Write-TestBytes $paths[1] $bad
            Assert-Throws { Compare-TrxIdentity -Paths $paths } | Out-Null
        }
    }
    finally { Remove-TempDir $dir }
}

function Test-VerificationWorkflowArchivesIndependentGroupsAndComparesEachSuite
{
    Import-IpeForTest
    $run = New-TempDir
    try
    {
        $payload = "$run/payload"
        $repo = "$payload/repo"
        $null = Invoke-TestGit $run @('init','-q',$repo)
        Write-TestBytes "$repo/.gitignore" "proof/`n"
        New-TempCommit $repo
        $rev = Invoke-TestGit $repo @('rev-parse','HEAD')
        $tree = Invoke-TestGit $repo @('rev-parse','HEAD^{tree}')
        $plan = @{id='0123456789abcdef'; revision=$rev; tree=$tree; checks=@('check.ps1')}
        Write-TestBytes "$payload/plan.json" ($plan | ConvertTo-Json)
        Write-TestBytes "$payload/logs/push.json" '{}'
        Write-TestBytes "$payload/logs/pull_request.json" '{}'
        foreach ($name in 'lint','push','pull_request','check-0')
        {
            Write-TestBytes "$payload/logs/$name.log" 'output'
            Write-TestBytes "$payload/logs/$name.log.stderr" ''
        }
        foreach ($phase in 'before','after')
        {
            Write-TestBytes "$repo/proof/$phase/tests/unit-one.trx" (New-VerificationTrx)
            Write-TestBytes "$repo/proof/$phase/tests/second.trx" (New-VerificationTrx @('u','v'))
            Write-TestBytes "$repo/proof/$phase/metadata.txt" $phase
        }
        $params = @{Payload=$payload; Root=$run; PlanId=$plan.id; Revision=$rev; PhaseRoot='proof';
            Phases=@('before','after'); Files=@('metadata.txt','tests/unit-*.trx','tests/second.trx')}
        $logs = Save-WorkflowEvidence -Payload $payload -Root $run -Revision $rev -PlanId $plan.id
        Assert-Equal 0 $logs.ExitCode
        Assert-Equal 1 $logs.Manifests.Count
        $ok = Save-WorkflowEvidence @params
        Assert-Equal 0 $ok.ExitCode
        Assert-Equal 3 $ok.Manifests.Count
        Assert-Contains ($ok.Report -join "`n") '2 test identities'
        $saved = @(foreach ($path in $ok.Manifests) { Get-Content -Raw -LiteralPath $path | ConvertFrom-Json })
        Assert-Equal @(3,3,11) @($saved | ForEach-Object { $_.files.Count } | Sort-Object)
        Write-TestBytes "$repo/proof/after/tests/unit-one.trx" (New-VerificationTrx @('a','c'))
        $mismatch = Save-WorkflowEvidence @params
        Assert-Equal 1 $mismatch.ExitCode
        Assert-Contains ($mismatch.Report -join "`n") 'identities differ'
        Assert-Equal 3 $mismatch.Manifests.Count
        Remove-Item "$payload/logs/push.log"
        Write-TestBytes "$repo/proof/before/tests/unit-two.trx" (New-VerificationTrx)
        $partial = Save-WorkflowEvidence @params
        Assert-Equal 1 $partial.ExitCode
        Assert-Contains ($partial.Report -join "`n") 'push.log'
        Assert-Contains ($partial.Report -join "`n") 'unit-*.trx'
        Assert-Contains ($partial.Report -join "`n") 'after-'
        Assert-NotContains ($partial.Report -join "`n") 'unit-*.trx : 2 test identities'
        Assert-Contains ($partial.Report -join "`n") 'second.trx : 2 test identities'
        $params.Files = @('../outside')
        Assert-Throws { Save-WorkflowEvidence @params } -MessageLike '*relative*'
        $params.PlanId = 'aaaaaaaaaaaaaaaa'
        Assert-Throws { Save-WorkflowEvidence @params } -MessageLike '*pin*'
    }
    finally { Remove-TempDir $run }
}
