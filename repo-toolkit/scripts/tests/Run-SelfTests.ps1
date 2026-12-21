#Requires -Version 7.2
# Runs every Test-* function defined in the *.Tests.ps1 files next to this script.
# Usage: pwsh -NoProfile -File Run-SelfTests.ps1 [-Name <wildcard>] [-Sequential]   (exit 0 = all selected tests passed)
# By default, test files run in parallel (one pwsh process per file). Pass -Sequential to run all tests in a single
# process, which is easier to debug. When -Name matches tests in only one file, that file runs in-process regardless.
param([string]$Name = '*', [switch]$Sequential, [string]$_WorkerFile, [int]$_WorkerIndex = 0, [int]$_WorkerCount = 1)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'SelfTest.Assertions.ps1')

# --- Worker mode: run tests from a single file and exit. ---
if ($_WorkerFile)
{
    # Give this worker a disjoint band of drive letters (see Get-FreeTestDriveLetter) so parallel workers never
    # choose the same subst letter.
    $env:IPE_SELFTEST_DRIVE_INDEX = $_WorkerIndex
    $env:IPE_SELFTEST_DRIVE_COUNT = $_WorkerCount
    foreach ($f in (Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.Tests.ps1'))
    {
        . $f.FullName
    }
    $tests = @(Get-ChildItem Function:\Test-* |
            Where-Object { $_.ScriptBlock.File -eq $_WorkerFile -and $_.Name -like $Name } |
            Sort-Object { $_.ScriptBlock.StartPosition.StartLine })

    if ($tests.Count -eq 0)
    {
        exit 0
    }

    $passed = 0
    $failed = [System.Collections.Generic.List[string]]::new()
    foreach ($test in $tests)
    {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $err = $null
        try
        {
            $null = & $test.Name
        }
        catch
        {
            $err = $_
        }
        $secs = $watch.Elapsed.TotalSeconds.ToString('N1')
        if ($err)
        {
            $failed.Add($test.Name)
            $where = ($err.ScriptStackTrace -split "`n")[0]
            [Console]::Out.WriteLine("FAIL $($test.Name) ($($secs)s): $($err.Exception.Message)")
            [Console]::Out.WriteLine("     at $where")
        }
        else
        {
            $passed++
            [Console]::Out.WriteLine("PASS $($test.Name) ($($secs)s)")
        }
    }

    Remove-AllTemplates
    [Console]::Out.WriteLine("file-total $($tests.Count) $passed $($failed.Count)")
    exit ([int]($failed.Count -gt 0))
}

# --- Orchestrator mode ---
$testFiles = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.Tests.ps1' | Sort-Object Name)
foreach ($testFile in $testFiles)
{
    . $testFile.FullName
}

# Pre-build the cleanup app so the first Invoke-CleanupApp test does not pay the cold-compile cost.
Import-IpeForTest
$cleanupApp = Invoke-IpePrivate -ScriptBlock { Get-IpeCleanupAppPath }
$warmup = & dotnet run --file $cleanupApp -- --env IPE_WARMUP_NONEXISTENT --server 127.0.0.1,1 --pattern '^x$' 2>&1
if ($LASTEXITCODE -ne 2)
{
    Write-Output "warning: cleanup app warm-up exited $LASTEXITCODE (expected 2)"
}

$filePaths = @($testFiles | ForEach-Object { $_.FullName })
$tests = @(Get-ChildItem Function:\Test-* |
        Where-Object { $_.ScriptBlock.File -in $filePaths -and $_.Name -like $Name } |
        Sort-Object { $filePaths.IndexOf($_.ScriptBlock.File) }, { $_.ScriptBlock.StartPosition.StartLine })

if ($tests.Count -eq 0)
{
    Write-Output "no tests match '$Name'"
    exit 1
}

# Group tests by source file and decide whether to parallelise.
$filesWithTests = @($filePaths | Where-Object { $path = $_; @($tests | Where-Object { $_.ScriptBlock.File -eq $path }).Count -gt 0 })

if ($Sequential -or $filesWithTests.Count -le 1)
{
    # Sequential: same behaviour as before.
    $passed = 0
    $failed = [System.Collections.Generic.List[string]]::new()
    $total = [System.Diagnostics.Stopwatch]::StartNew()
    foreach ($test in $tests)
    {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $err = $null
        try
        {
            $null = & $test.Name
        }
        catch
        {
            $err = $_
        }
        $secs = $watch.Elapsed.TotalSeconds.ToString('N1')
        if ($err)
        {
            $failed.Add($test.Name)
            $where = ($err.ScriptStackTrace -split "`n")[0]
            Write-Output "FAIL $($test.Name) ($($secs)s): $($err.Exception.Message)"
            Write-Output "     at $where"
        }
        else
        {
            $passed++
            Write-Output "PASS $($test.Name) ($($secs)s)"
        }
    }

    Remove-AllTemplates
    Write-Output ('total {0}, passed {1}, failed {2} ({3:N0}s)' -f $tests.Count, $passed, $failed.Count, $total.Elapsed.TotalSeconds)
    if ($failed.Count -gt 0)
    {
        Write-Output "failed: $($failed -join ', ')"
        exit 1
    }

    exit 0
}

# Parallel: one pwsh process per test file.
$selfPath = $MyInvocation.MyCommand.Path
$pwsh = (Get-Process -Id $PID).Path
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "ipe-selftest-parallel-$([guid]::NewGuid().ToString('N'))"
[void][System.IO.Directory]::CreateDirectory($tempDir)
$total = [System.Diagnostics.Stopwatch]::StartNew()
Write-Output ('parallel: {0} file(s), {1} test(s)' -f $filesWithTests.Count, $tests.Count)

$workers = [System.Collections.Generic.List[object]]::new()
$workerIndex = 0
foreach ($file in $filesWithTests)
{
    $label = [System.IO.Path]::GetFileNameWithoutExtension($file) -replace '\.Tests$', ''
    $outFile = Join-Path $tempDir "$label.out"
    $errFile = Join-Path $tempDir "$label.err"
    $arguments = @('-NoProfile', '-File', $selfPath, '-Name', $Name, '-_WorkerFile', $file,
        '-_WorkerIndex', $workerIndex, '-_WorkerCount', $filesWithTests.Count)
    $processOptions = Get-TestStartProcessOptions
    $proc = Start-Process -FilePath $pwsh -ArgumentList $arguments -PassThru @processOptions `
        -RedirectStandardOutput $outFile -RedirectStandardError $errFile
    $workers.Add([pscustomobject]@{ Label = $label; File = $file; Process = $proc; OutFile = $outFile; ErrFile = $errFile; Watch = [System.Diagnostics.Stopwatch]::StartNew() })
    $workerIndex++
}

# Wait for all workers to finish.
foreach ($worker in $workers)
{
    if (-not $worker.Process.WaitForExit(1800000))
    {
        try { $worker.Process.Kill($true) } catch {}
        Write-Output "TIMEOUT $($worker.Label) (30 m)"
    }

    $worker.Watch.Stop()
}

# Collect and print results in file order.
$allPassed = 0
$allFailed = [System.Collections.Generic.List[string]]::new()
$allTotal = 0
foreach ($worker in $workers)
{
    $output = if (Test-Path -LiteralPath $worker.OutFile) { @(Get-Content -LiteralPath $worker.OutFile) } else { @() }
    $stderr = if (Test-Path -LiteralPath $worker.ErrFile) { (Get-Content -LiteralPath $worker.ErrFile -Raw) } else { '' }

    # Parse the file-total line (last output line from the worker).
    $fileTotalLine = $output | Where-Object { $_ -like 'file-total *' } | Select-Object -Last 1
    $fileTests = 0
    $filePassed = 0
    $fileFailed = 0
    if ($fileTotalLine -match '^file-total (\d+) (\d+) (\d+)$')
    {
        $fileTests = [int]$Matches[1]
        $filePassed = [int]$Matches[2]
        $fileFailed = [int]$Matches[3]
    }

    # Print test lines (everything except the file-total marker).
    $testLines = @($output | Where-Object { $_ -notlike 'file-total *' })
    if ($testLines.Count -gt 0)
    {
        Write-Output "--- $($worker.Label) ($($worker.Watch.Elapsed.TotalSeconds.ToString('N0'))s) ---"
        foreach ($line in $testLines)
        {
            Write-Output $line
        }
    }

    # Print any stderr (warnings from the test, not assertion failures).
    if ($stderr -and $stderr.Trim())
    {
        foreach ($errLine in ($stderr.Trim() -split '\r?\n'))
        {
            Write-Output "  $errLine"
        }
    }

    $allTotal += $fileTests
    $allPassed += $filePassed
    $allFailed.AddRange([string[]]@($testLines | Where-Object { $_ -like 'FAIL *' } | ForEach-Object {
                if ($_ -match '^FAIL (Test-\S+) ')
                {
                    $Matches[1]
                }
            } | Where-Object { $_ }))

    if ($worker.Process.ExitCode -ne 0 -and $fileFailed -eq 0)
    {
        Write-Output "ERROR $($worker.Label): worker exited $($worker.Process.ExitCode) without reporting failures"
        $allFailed.Add("$($worker.Label):worker-error")
    }
}

$total.Stop()
Write-Output ('total {0}, passed {1}, failed {2} ({3:N0}s wall, parallel)' -f $allTotal, $allPassed, $allFailed.Count, $total.Elapsed.TotalSeconds)
if ($allFailed.Count -gt 0)
{
    Write-Output "failed: $($allFailed -join ', ')"
}

# Clean up temp directory and cached templates.
Remove-AllTemplates
try { Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue } catch {}

exit ([int]($allFailed.Count -gt 0))
