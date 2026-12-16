function Test-LocalWorkflowRejectsWrongPinAndDirtyTree
{
    Import-IpeForTest
    $dir = New-TempRepo
    try
    {
        Write-TestBytes (Join-Path $dir 'tracked') 'reviewed'
        New-TempCommit $dir
        $head = Invoke-TestGit $dir @('rev-parse','HEAD')
        $tree = Invoke-TestGit $dir @('rev-parse','HEAD^{tree}')
        $verify = {
            param($repo,$rev,$treeId)
            . (Join-Path $script:ModuleRoot 'LocalWorkflow.ps1')
            Assert-IpeWorkflowPin $repo $rev $treeId
        }
        Invoke-IpePrivate $verify @($dir,$head,$tree)
        Assert-Throws { Invoke-IpePrivate $verify @($dir,('0' * 40),$tree) } -MessageLike '*pin mismatch*'
        Assert-Throws { Invoke-IpePrivate $verify @($dir,$head,('0' * 40)) } -MessageLike '*pin mismatch*'
        Write-TestBytes (Join-Path $dir 'untracked') 'not reviewed'
        Assert-Throws { Invoke-IpePrivate $verify @($dir,$head,$tree) } -MessageLike '*clean checkout*'
    }
    finally { Remove-TempDir $dir }
}

function Test-LocalWorkflowRequiresRealJobAndNamedStepResults
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $file = Join-Path $dir 'act.jsonl'
        $read = {
            param($log)
            . (Join-Path $script:ModuleRoot 'LocalWorkflow.ps1')
            Read-IpeActResult $log test windows-latest @('Build','Test')
        }
        $build = '{"jobID":"test","matrix":{"os":"windows-latest"},"dryrun":false,"stage":"Main","step":"Build","stepResult":"success"}'
        $test = $build.Replace('Build','Test')
        $job = '{"jobID":"test","matrix":{"os":"windows-latest"},"dryrun":false,"jobResult":"success"}'
        $success = $build,$test,$job -join "`n"
        Write-TestBytes $file $success
        Assert-Equal @('Build','Test') @(Invoke-IpePrivate $read @($file))
        foreach ($bad in @('', $build, $success.Replace('"test"','"another"'), "$success`n$job"))
        {
            Write-TestBytes $file $bad
            Assert-Throws { Invoke-IpePrivate $read @($file) } -MessageLike '*one completed*'
        }
        foreach ($bad in @($success.Replace('windows-latest','macos-latest'), $success.Replace('false','true')))
        {
            Write-TestBytes $file $bad
            Assert-Throws { Invoke-IpePrivate $read @($file) } -MessageLike '*matrix or dry run*'
        }
        foreach ($bad in @($test.Replace('success','skipped'), $test.Replace('Main','Post'), $test.Replace('"stage":','"raw_output":true,"stage":')))
        {
            Write-TestBytes $file "$build`n$bad`n$job"
            Assert-Throws { Invoke-IpePrivate $read @($file) } -MessageLike "*No successful 'Test' step*"
        }
        Write-TestBytes $file $success.Replace('"jobResult":"success"','"jobResult":"failure"')
        Assert-Throws { Invoke-IpePrivate $read @($file) } -MessageLike '*Unsuccessful job*'
    }
    finally { Remove-TempDir $dir }
}
