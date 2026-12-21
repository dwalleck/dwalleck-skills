# Core: process and git primitives, search, file editing, log parsing, config, dispatch, drive, SQL scope, host killing.

function Test-ProcessCapturesOutputExitCodeAndChildEnvironment
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $result = Invoke-IpePrivate -ScriptBlock {
            param($pwsh, $cwd)
            Invoke-IpeProcess -FilePath $pwsh -ArgumentList @('-NoProfile', '-Command', 'Write-Output (''out|'' + $env:NO_COLOR + ''|'' + $env:MSBUILDTERMINALLOGGER + ''|'' + $env:IPE_SELFTEST_EXTRA); [Console]::Error.WriteLine(''err-line''); exit 7') -WorkingDirectory $cwd -TimeoutSeconds 60 -Environment @{ IPE_SELFTEST_EXTRA = 'extra' }
        } -ArgumentList @($script:PwshPath, $dir)

        Assert-Equal 7 $result.ExitCode
        Assert-Equal $false $result.TimedOut
        Assert-Equal 'out|1|off|extra' $result.StdOut.Trim()
        Assert-Equal 'err-line' $result.StdErr.Trim()
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ProcessTimeoutKillsChildAndGrandchild
{
    Import-IpeForTest
    $dir = New-TempDir
    $pidFile = Join-Path $dir 'pids.txt'
    $childScript = Join-Path $dir 'child.ps1'
    $body = @"
`$grandchild = Start-Process -FilePath '$($script:PwshPath)' -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Seconds 120' -PassThru$(if ($IsWindows) { ' -WindowStyle Hidden' })
Set-Content -LiteralPath '$pidFile' -Value "`$PID`n`$(`$grandchild.Id)"
Start-Sleep -Seconds 120
"@
    Write-TestBytes -Path $childScript -Text $body
    $pids = @()
    try
    {
        $result = Invoke-IpePrivate -ScriptBlock {
            param($pwsh, $script, $cwd)
            Invoke-IpeProcess -FilePath $pwsh -ArgumentList @('-NoProfile', '-File', $script) -WorkingDirectory $cwd -TimeoutSeconds 4
        } -ArgumentList @($script:PwshPath, $childScript, $dir)

        Assert-Equal $true $result.TimedOut
        Assert-Equal (-1) $result.ExitCode
        Assert-True (Test-Path -LiteralPath $pidFile) 'the child never wrote its PIDs before the timeout'
        $pids = @(Get-Content -LiteralPath $pidFile | Where-Object { $_ } | ForEach-Object { [int]$_ })
        Assert-Equal 2 $pids.Count
        $deadline = [System.Diagnostics.Stopwatch]::StartNew()
        while ($deadline.Elapsed.TotalSeconds -lt 10 -and @($pids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }).Count -gt 0)
        {
            Start-Sleep -Milliseconds 250
        }

        foreach ($id in $pids)
        {
            Assert-True ($null -eq (Get-Process -Id $id -ErrorAction SilentlyContinue)) "process $id is still running"
        }
    }
    finally
    {
        foreach ($id in $pids)
        {
            Stop-Process -Id $id -Force -ErrorAction SilentlyContinue
        }

        Remove-TempDir $dir
    }
}

function Test-GitAlwaysPassesLongPaths
{
    Import-IpeForTest
    $repo = New-TempRepo
    try
    {
        $result = Invoke-Git -Worktree $repo -Arguments @('config', '--get', 'core.longpaths')
        Assert-Equal 'true' $result.Lines[0]
        Assert-Throws { Invoke-Git -Worktree $repo -Arguments @('rev-parse', 'no-such-ref') } -ErrorId 'Ipe.GitFailed' | Out-Null
        Assert-Throws { Invoke-Git -Worktree 'relative\path' -Arguments @('status') } -ErrorId 'Ipe.RelativePath' | Out-Null
    }
    finally
    {
        Remove-TempDir $repo
    }
}

function New-SearchRepo
{
    $repo = New-TempRepo
    Write-TestBytes -Path (Join-Path $repo 'tracked.txt') -Text "alpha line`n"
    New-TempCommit -Repo $repo -Message 'base'
    Write-TestBytes -Path (Join-Path $repo 'untracked.txt') -Text "first`nbeta needle`n"
    return $repo
}

function Test-SearchWorktreeFindsUntrackedFile
{
    Import-IpeForTest
    $repo = New-SearchRepo
    try
    {
        $result = Search-Worktree -Worktree $repo -Pattern 'needle'
        Assert-Equal 1 $result.Hits.Count
        Assert-Equal 'untracked.txt' $result.Hits[0].Path
        Assert-Equal 2 $result.Hits[0].Line
        Assert-Equal 'beta needle' $result.Hits[0].Text
    }
    finally
    {
        Remove-TempDir $repo
    }
}

function Test-SearchWorktreeHandlesAlternationAndNoMatch
{
    Import-IpeForTest
    $repo = New-SearchRepo
    try
    {
        $result = Search-Worktree -Worktree $repo -Pattern 'alpha|needle'
        Assert-Equal @('tracked.txt', 'untracked.txt') @($result.Hits | ForEach-Object { $_.Path })
        $none = Search-Worktree -Worktree $repo -Pattern 'absent-text'
        Assert-Equal 0 $none.ExitCode
        Assert-Equal 0 $none.Hits.Count
        Assert-Contains $none.Report 'no matches'
    }
    finally
    {
        Remove-TempDir $repo
    }
}

function Test-ShowFilesPrintsEachFileUnderAHeaderAndGoesOnPastAMissingOne
{
    Import-IpeForTest
    $directory = $null
    try
    {
        $directory = New-TempDir
        $first = Join-Path $directory 'a.txt'
        $empty = Join-Path $directory 'b.txt'
        $missing = Join-Path $directory 'c.txt'
        Write-TestBytes -Path $first -Text "one`r`ntwo`r`n`r`nfour`r`n" -Bom
        Write-TestBytes -Path $empty -Text ''
        $all = Show-Files -Paths @($first, $missing, $empty, $directory)
        Assert-Equal 0 $all.ExitCode
        Assert-Equal @("--- $first (4 lines)", 'one', 'two', '', 'four', "--- $missing (missing)", "--- $empty (0 lines)", "--- $directory (a directory, not shown)") $all.Report
        Assert-Equal @($missing, $directory) $all.Missing
        $head = Show-Files -Paths @($first, $empty) -Head 2
        Assert-Equal @("--- $first (4 lines, first 2 shown)", 'one', 'two', "--- $empty (0 lines)") $head.Report

        # Through the entry point, from a directory with no repo and no config: a comma list, one path relative.
        $output = Use-TestEnvironment -Variables @{ IPE_CONFIG = $null } -ScriptBlock {
            Push-Location -LiteralPath $directory
            try
            {
                @(& $script:PwshPath -NoProfile -NonInteractive -File $script:IpeEntryPath Show-Files -Paths "a.txt,$missing" -Head 1 2>&1 | ForEach-Object { "$_" })
                Assert-Equal 0 $LASTEXITCODE
            }
            finally
            {
                Pop-Location
            }
        }
        Assert-Equal @('--- a.txt (4 lines, first 1 shown)', 'one', "--- $missing (missing)") $output
    }
    finally
    {
        Remove-TempDir $directory
    }
}

function Test-EditFileKeepsBomAndCrlf
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $path = Join-Path $dir 'Bom.cs'
        Write-TestBytes -Path $path -Text "class A`r`n{`r`n    int x = 1;`r`n}`r`n" -Bom
        $result = Edit-File -Path $path -Find 'int x = 1;' -Replace 'int x = 2;' -ExpectCount 1
        Assert-Equal 1 $result.Matches
        $bytes = [System.IO.File]::ReadAllBytes($path)
        Assert-Equal @(0xEF, 0xBB, 0xBF) @($bytes[0..2])
        Assert-Equal "class A`r`n{`r`n    int x = 2;`r`n}`r`n" ([System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3))
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-EditFileKeepsLfAndNoBom
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $path = Join-Path $dir 'Lf.cs'
        Write-TestBytes -Path $path -Text "a`nb`nc`n"
        [void](Edit-File -Path $path -Find "b`r`nc" -Replace "B`r`nC" -ExpectCount 1)
        Assert-Equal "a`nB`nC`n" ([System.IO.File]::ReadAllText($path))
        Assert-Equal ([byte][char]'a') ([System.IO.File]::ReadAllBytes($path)[0])
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-EditFileNormalisesLfFindAgainstCrlfFile
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $path = Join-Path $dir 'Crlf.cs'
        Write-TestBytes -Path $path -Text "first`r`nsecond`r`nthird`r`n"
        [void](Edit-File -Path $path -Find "first`nsecond" -Replace "one`ntwo`nextra" -ExpectCount 1)
        Assert-Equal "one`r`ntwo`r`nextra`r`nthird`r`n" ([System.IO.File]::ReadAllText($path))
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-EditFileHonoursOccurrence
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $path = Join-Path $dir 'Many.cs'
        Write-TestBytes -Path $path -Text "x = 1;`nx = 1;`nx = 1;`n"
        $result = Edit-File -Path $path -Find 'x = 1;' -Replace 'x = 9;' -ExpectCount 3 -Occurrence 2
        Assert-Equal 3 $result.Matches
        Assert-Equal 1 $result.Replaced
        Assert-Equal "x = 1;`nx = 9;`nx = 1;`n" ([System.IO.File]::ReadAllText($path))
        [void](Edit-File -Path $path -Find 'x = 1;' -Replace 'y;' -ExpectCount 2)
        Assert-Equal "y;`nx = 9;`ny;`n" ([System.IO.File]::ReadAllText($path))
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-EditFileMatchCountMismatchLeavesBytesUnchanged
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $path = Join-Path $dir 'Mismatch.cs'
        Write-TestBytes -Path $path -Text "same`r`nsame`r`n" -Bom
        $before = [System.IO.File]::ReadAllBytes($path)
        Assert-Throws { Edit-File -Path $path -Find 'same' -Replace 'other' -ExpectCount 1 } -ErrorId 'Ipe.MatchCount' -MessageLike '*expected 1 match(es), found 2*' | Out-Null
        Assert-Throws { Edit-File -Path $path -Find 'missing' -Replace 'other' -ExpectCount 1 } -ErrorId 'Ipe.MatchCount' | Out-Null
        $after = [System.IO.File]::ReadAllBytes($path)
        Assert-Equal ([Convert]::ToBase64String($before)) ([Convert]::ToBase64String($after))
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Assert-Summary
{
    param([Parameter(Mandatory)][string]$Fixture, [Parameter(Mandatory)][hashtable]$Expected)

    $summary = Get-RunSummary -Path (Join-Path $script:FixturesRoot $Fixture)
    foreach ($key in $Expected.Keys)
    {
        Assert-Equal $Expected[$key] $summary.$key " ($Fixture $key)"
    }
}

function Test-RunSummaryTunitPass
{
    Import-IpeForTest
    Assert-Summary -Fixture 'tunit-pass.txt' -Expected @{ Kind = 'tunit'; Found = $true; Total = 42; Failed = 0; Succeeded = 41; Skipped = 1; FailedNames = @(); ZeroTests = $false }
}

function Test-RunSummaryTunitFail
{
    Import-IpeForTest
    Assert-Summary -Fixture 'tunit-fail.txt' -Expected @{
        Kind = 'tunit'; Found = $true; Total = 10; Failed = 2; Succeeded = 7; Skipped = 1; ZeroTests = $false
        FailedNames = @('Create_RejectsEmptyName', 'Total_RoundsToCents(1.005)')
    }
}

function Test-RunSummaryTunitZero
{
    Import-IpeForTest
    Assert-Summary -Fixture 'tunit-zero.txt' -Expected @{ Kind = 'tunit'; Found = $true; Total = 0; Failed = 0; ZeroTests = $true; FailedNames = @() }
}

function Test-RunSummaryXunitPass
{
    Import-IpeForTest
    Assert-Summary -Fixture 'xunit-pass.txt' -Expected @{ Kind = 'xunit'; Found = $true; Total = 123; Failed = 0; Succeeded = 120; Skipped = 3; FailedNames = @(); ZeroTests = $false }
}

function Test-RunSummaryXunitVstestPass
{
    Import-IpeForTest
    Assert-Summary -Fixture 'xunit-vstest-pass.txt' -Expected @{ Kind = 'xunit'; Found = $true; Total = 3; Failed = 0; Succeeded = 2; Skipped = 1; FailedNames = @(); ZeroTests = $false }
}

function Test-RunSummaryXunitFail
{
    Import-IpeForTest
    Assert-Summary -Fixture 'xunit-fail.txt' -Expected @{
        Kind = 'xunit'; Found = $true; Total = 100; Failed = 1; Succeeded = 99; Skipped = 0
        FailedNames = @('Contoso.Unit.Tests.InvoiceTests.Total_IncludesTax')
    }
}

function Test-RunSummaryXunitAllSkipped
{
    Import-IpeForTest
    Assert-Summary -Fixture 'xunit-skipped.txt' -Expected @{ Kind = 'xunit'; Found = $true; Total = 1; Failed = 0; Succeeded = 0; Skipped = 1; FailedNames = @(); ZeroTests = $false }
}

function Test-RunSummaryMsbuildOk
{
    Import-IpeForTest
    Assert-Summary -Fixture 'msbuild-ok.txt' -Expected @{ Kind = 'msbuild'; Found = $true; Warnings = 1; Errors = 0; BuildFailed = $false }
}

function Test-RunSummaryMsbuildFail
{
    Import-IpeForTest
    Assert-Summary -Fixture 'msbuild-fail.txt' -Expected @{ Kind = 'msbuild'; Found = $true; Warnings = 0; Errors = 1; BuildFailed = $true }
}

function Test-ConfigLoadsAndExpandsConnectionFile
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $path = New-TestConfig -Directory $dir -SqlOverrides @{ ConnectionFile = "'%IPE_SELFTEST_ROOT%\secret\connection.txt'" }
        $config = Use-TestEnvironment -Variables @{ IPE_SELFTEST_ROOT = $dir } -ScriptBlock {
            Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($path)
        }

        Assert-Equal (Join-Path $dir 'secret\connection.txt') $config.Sql.ConnectionFile
        Assert-Equal @('Z') $config.DrivePool
        Assert-Equal 'Unit' $config.TestProjects[0].Name
        $relative = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @((New-TestConfig -Directory $dir))
        Assert-Equal (Join-Path $dir 'connection.txt') $relative.Sql.ConnectionFile
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ConfigValidationNamesTheBadKey
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $missing = New-TestConfig -Directory $dir -Omit @('LogDir')
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($missing) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike "*missing key 'LogDir'*" | Out-Null
        $nested = New-TestConfig -Directory $dir -Overrides @{ TestProjects = "@(@{ Name = 'Unit'; Path = 'u.csproj'; NeedsSql = `$false; AllowEmpty = `$false })" }
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($nested) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike '*missing key ''TestProjects`[0`].Kind''*' | Out-Null
        $wrongType = New-TestConfig -Directory $dir -Overrides @{ SchemaVersion = "'one'" }
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($wrongType) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike "*'SchemaVersion' must be int*" | Out-Null
        $unknown = New-TestConfig -Directory $dir -Overrides @{ Typo = "'x'" }
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($unknown) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike "*unknown key 'Typo'*" | Out-Null
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ConfigClassicToolchainDefaultsAndValidation
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $defaultPath = New-TestConfig -Directory $dir
        $default = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($defaultPath)
        Assert-Equal 'dotnet' $default.Toolchain.BuildMode
        Assert-Equal 'none' $default.Toolchain.RestoreMode
        Assert-Equal 'dotnet' $default.Toolchain.TestCommand
        Assert-Equal 'dotnet' $default.Toolchain.FormatMode
        Assert-Equal $true $default.Warnings.Enabled

        $classic = New-TestConfig -Directory $dir -FileName 'classic.psd1' -Overrides @{
            Toolchain = "@{ BuildMode = 'msbuild'; BuildCommand = 'MSBuild.exe'; RestoreMode = 'nuget'; RestoreCommand = 'nuget.exe'; TestMode = 'vstest'; TestCommand = 'vstest.console.exe'; FormatMode = 'disabled'; Configuration = 'Release'; Platform = 'Any CPU'; RestoreConfig = 'NuGet.config' }"
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Unit\Unit.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Unit\bin\Release\Unit.dll'; AdapterPath = 'src\packages\xunit.runner.visualstudio\build\_common' })"
            Warnings = "@{ Script = 'eng\check-warnings.ps1'; Baseline = 'eng\warnings-baseline.txt'; Enabled = `$false }"
        }
        $loaded = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($classic)
        Assert-Equal 'msbuild' $loaded.Toolchain.BuildMode
        Assert-Equal 'vstest' $loaded.Toolchain.TestMode
        Assert-Equal 'disabled' $loaded.Toolchain.FormatMode
        Assert-Equal $false $loaded.Warnings.Enabled

        $missing = New-TestConfig -Directory $dir -FileName 'missing-classic.psd1' -Overrides @{
            Toolchain = "@{ BuildMode = 'msbuild'; BuildCommand = 'MSBuild.exe'; RestoreMode = 'nuget'; RestoreCommand = 'nuget.exe'; TestMode = 'vstest'; TestCommand = 'vstest.console.exe'; FormatMode = 'disabled'; Configuration = 'Release'; Platform = 'Any CPU'; RestoreConfig = 'NuGet.config' }"
        }
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($missing) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike '*missing key ''TestProjects[[]0[]].Assembly'' required when Toolchain.TestMode is vstest*' | Out-Null
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ConfigProjectFilterIsVstestOnly
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $vstest = "@{ BuildMode = 'msbuild'; BuildCommand = 'MSBuild.exe'; RestoreMode = 'nuget'; RestoreCommand = 'nuget.exe'; TestMode = 'vstest'; TestCommand = 'vstest.console.exe'; FormatMode = 'disabled'; Configuration = 'Release'; Platform = 'Any CPU'; RestoreConfig = 'NuGet.config' }"
        $filtered = New-TestConfig -Directory $dir -FileName 'filtered.psd1' -Overrides @{
            Toolchain = $vstest
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Unit\Unit.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Unit\bin\Release\Unit.dll'; AdapterPath = 'src\packages\xunit.runner.visualstudio\build\_common'; Filter = 'FullyQualifiedName!~Contoso.Slow.' }, " +
            "@{ Name = 'Other'; Path = 'tests\Other\Other.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Other\bin\Release\Other.dll'; AdapterPath = 'src\packages\xunit.runner.visualstudio\build\_common' })"
        }
        $loaded = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($filtered)
        Assert-Equal 'FullyQualifiedName!~Contoso.Slow.' $loaded.TestProjects[0].Filter
        Assert-Equal $false $loaded.TestProjects[1].ContainsKey('Filter')

        $sdk = New-TestConfig -Directory $dir -FileName 'sdk-filter.psd1' -Overrides @{
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Unit\Unit.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Filter = 'FullyQualifiedName!~Contoso.Slow.' })"
        }
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($sdk) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike '*key ''TestProjects[[]0[]].Filter'' is supported only when Toolchain.TestMode is vstest*' | Out-Null

        $blank = New-TestConfig -Directory $dir -FileName 'blank-filter.psd1' -Overrides @{
            Toolchain = $vstest
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Unit\Unit.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Unit\bin\Release\Unit.dll'; AdapterPath = 'src\packages\xunit.runner.visualstudio\build\_common'; Filter = '  ' })"
        }
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($blank) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike '*key ''TestProjects[[]0[]].Filter'' must be string*' | Out-Null
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ConfigExtraChecksIsOptionalAndValidated
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $absent = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @((New-TestConfig -Directory $dir))
        Assert-Equal 0 @($absent.ExtraChecks).Count
        $valid = New-TestConfig -Directory $dir -Overrides @{ ExtraChecks = "@(@{ Name = 'hygiene'; Script = 'eng\hygiene.ps1' }, @{ Name = 'docs'; Script = 'eng\docs.ps1'; TimeoutSeconds = 30 })" }
        $loaded = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($valid)
        Assert-Equal @('hygiene', 'docs') @($loaded.ExtraChecks | ForEach-Object { $_.Name })
        Assert-Equal @('eng\hygiene.ps1', 'eng\docs.ps1') @($loaded.ExtraChecks | ForEach-Object { $_.Script })
        Assert-Equal @(300, 30) @($loaded.ExtraChecks | ForEach-Object { $_.TimeoutSeconds })
        $noScript = New-TestConfig -Directory $dir -Overrides @{ ExtraChecks = "@(@{ Name = 'hygiene' })" }
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($noScript) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike '*missing key ''ExtraChecks`[0`].Script''*' | Out-Null
        $duplicate = New-TestConfig -Directory $dir -Overrides @{ ExtraChecks = "@(@{ Name = 'hygiene'; Script = 'a.ps1' }, @{ Name = 'Hygiene'; Script = 'b.ps1' })" }
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($duplicate) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike '*''ExtraChecks`[1`].Name'' duplicates ''Hygiene''*' | Out-Null
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ConfigCheckpointIsOptionalAndValidated
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $absent = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @((New-TestConfig -Directory $dir))
        Assert-True ($null -eq $absent.Checkpoint) 'absent Checkpoint yields $null'
        $valid = New-TestConfig -Directory $dir -Overrides @{ Checkpoint = "@{ TagPrefix = 'upgrade/'; Checks = @(@{ Name = 'live'; Script = 'eng\live.ps1' }, @{ Name = 'audit'; Script = 'eng\audit.ps1'; TimeoutSeconds = 30 }) }" }
        $loaded = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($valid)
        Assert-Equal 'upgrade/' $loaded.Checkpoint.TagPrefix
        Assert-Equal @('live', 'audit') @($loaded.Checkpoint.Checks | ForEach-Object { $_.Name })
        Assert-Equal @('eng\live.ps1', 'eng\audit.ps1') @($loaded.Checkpoint.Checks | ForEach-Object { $_.Script })
        Assert-Equal @(300, 30) @($loaded.Checkpoint.Checks | ForEach-Object { $_.TimeoutSeconds })
        $cases = @(
            @{ Value = "@{ Checks = @(@{ Name = 'a'; Script = 'a.ps1' }) }"; Like = '*missing key ''Checkpoint.TagPrefix''*' }
            @{ Value = "@{ TagPrefix = 'v/'; Checks = @() }"; Like = '*key ''Checkpoint.Checks'' must be table`[`] (non-empty)*' }
            @{ Value = "@{ TagPrefix = 'v/'; Checks = @(@{ Name = 'a' }) }"; Like = '*missing key ''Checkpoint.Checks`[0`].Script''*' }
            @{ Value = "@{ TagPrefix = 'v/'; Checks = @(@{ Name = 'a'; Script = 'a.ps1' }, @{ Name = 'A'; Script = 'b.ps1' }) }"; Like = '*''Checkpoint.Checks`[1`].Name'' duplicates ''A''*' }
            @{ Value = "@{ TagPrefix = 'v/'; Checks = @(@{ Name = 'a'; Script = 'a.ps1'; TimeoutSeconds = 0 }) }"; Like = '*key ''Checkpoint.Checks`[0`].TimeoutSeconds'' must be at least 1, found 0*' }
            @{ Value = "@{ TagPrefix = 'v/'; Checks = @(@{ Name = 'a'; Script = 'a.ps1' }); Push = `$true }"; Like = '*unknown key ''Checkpoint.Push''*' }
            @{ Value = "@{ TagPrefix = 'v/'; Checks = @(@{ Name = 'a'; Script = 'a.ps1'; Args = 'x' }) }"; Like = '*unknown key ''Checkpoint.Checks`[0`].Args''*' }
        )
        foreach ($case in $cases)
        {
            $bad = New-TestConfig -Directory $dir -Overrides @{ Checkpoint = $case.Value }
            Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($bad) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike $case.Like | Out-Null
        }
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ConfigWorktreeSeedIsOptionalAndValidated
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $absent = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @((New-TestConfig -Directory $dir))
        Assert-Equal 0 @($absent.WorktreeSeed.Copy).Count
        Assert-Equal 0 @($absent.WorktreeSeed.SkipWorktree).Count
        $valid = New-TestConfig -Directory $dir -Overrides @{ WorktreeSeed = "@{ Copy = @('deps', 'out\Debug') ; SkipWorktree = @('app.config') }" }
        $loaded = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($valid)
        Assert-Equal @('deps', 'out\Debug') @($loaded.WorktreeSeed.Copy)
        Assert-Equal @('app.config') @($loaded.WorktreeSeed.SkipWorktree)
        $copyOnly = New-TestConfig -Directory $dir -Overrides @{ WorktreeSeed = "@{ Copy = @('deps') }" }
        $loaded = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($copyOnly)
        Assert-Equal @('deps') @($loaded.WorktreeSeed.Copy)
        Assert-Equal 0 @($loaded.WorktreeSeed.SkipWorktree).Count
        Assert-True ($null -eq $absent.WorktreeSeed.Install) 'absent WorktreeSeed yields a null Install'
        Assert-True ($null -eq $loaded.WorktreeSeed.Install) 'WorktreeSeed without Install yields a null Install'
        $withInstall = New-TestConfig -Directory $dir -Overrides @{ WorktreeSeed = "@{ Copy = @('deps'); Install = @{ Command = @('cmd.exe', '/d', '/c', 'npm', 'ci'); WorkingDirectory = 'web' } }" }
        $loaded = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($withInstall)
        Assert-Equal @('cmd.exe', '/d', '/c', 'npm', 'ci') @($loaded.WorktreeSeed.Install.Command)
        Assert-Equal 'web' $loaded.WorktreeSeed.Install.WorkingDirectory
        Assert-Equal 1 @($loaded.WorktreeSeed.Install).Count
        Assert-Equal @('package.json', 'package-lock.json') @($loaded.WorktreeSeed.Install[0].Triggers)
        Assert-Equal $false $loaded.WorktreeSeed.Install[0].SkipWhenMissing
        $listInstall = New-TestConfig -Directory $dir -Overrides @{ WorktreeSeed = "@{ Install = @(@{ Command = @('npm', 'ci'); WorkingDirectory = 'web' }, @{ Command = @('npm', 'install'); WorkingDirectory = 'tests\e2e'; Triggers = @('deps.txt'); SkipWhenMissing = `$true }) }" }
        $loaded = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($listInstall)
        $entries = @($loaded.WorktreeSeed.Install)
        Assert-Equal 2 $entries.Count
        Assert-Equal @('npm', 'ci') @($entries[0].Command)
        Assert-Equal 'web' $entries[0].WorkingDirectory
        Assert-Equal @('package.json', 'package-lock.json') @($entries[0].Triggers)
        Assert-Equal $false $entries[0].SkipWhenMissing
        Assert-Equal @('npm', 'install') @($entries[1].Command)
        Assert-Equal 'tests\e2e' $entries[1].WorkingDirectory
        Assert-Equal @('deps.txt') @($entries[1].Triggers)
        Assert-Equal $true $entries[1].SkipWhenMissing
        $cases = @(
            @{ Value = "@{ Copy = @('deps'); Link = @('x') }"; Like = '*unknown key ''WorktreeSeed.Link''*' }
            @{ Value = "'deps'"; Like = '*key ''WorktreeSeed'' must be table*' }
            @{ Value = '@{ Copy = @(1) }'; Like = '*key ''WorktreeSeed.Copy'' must be string`[`]*' }
            @{ Value = "@{ Copy = @('deps', 'C:\x') }"; Like = '*key ''WorktreeSeed.Copy`[1`]'' must be a repo-relative path*''C:\x''*' }
            @{ Value = "@{ SkipWorktree = @('..\x') }"; Like = '*key ''WorktreeSeed.SkipWorktree`[0`]'' must be a repo-relative path*''..\x''*' }
            @{ Value = "@{ Copy = @('.') }"; Like = '*key ''WorktreeSeed.Copy`[0`]'' must be a repo-relative path*' }
            @{ Value = "@{ Copy = @('deps'); Install = @{ WorkingDirectory = 'web' } }"; Like = '*missing key ''WorktreeSeed.Install.Command''*' }
            @{ Value = "@{ Install = @{ Command = @(); WorkingDirectory = 'web' } }"; Like = '*key ''WorktreeSeed.Install.Command'' must be string`[`] (non-empty)*' }
            @{ Value = "@{ Install = @{ Command = @('npm') } }"; Like = '*missing key ''WorktreeSeed.Install.WorkingDirectory''*' }
            @{ Value = "@{ Install = @{ Command = @('npm'); WorkingDirectory = 'C:\web' } }"; Like = '*key ''WorktreeSeed.Install.WorkingDirectory'' must be a repo-relative path*''C:\web''*' }
            @{ Value = "@{ Install = @{ Command = @('npm'); WorkingDirectory = '..\web' } }"; Like = '*key ''WorktreeSeed.Install.WorkingDirectory'' must be a repo-relative path*''..\web''*' }
            @{ Value = '@{ Install = @() }'; Like = '*key ''WorktreeSeed.Install'' must be table`[`] (non-empty)*' }
            @{ Value = "@{ Install = @(@{ Command = @('npm'); WorkingDirectory = 'web'; Triggers = @('a/b') }) }"; Like = '*key ''WorktreeSeed.Install`[0`].Triggers`[0`]'' must be a file name*''a/b''*' }
            @{ Value = "@{ Install = @{ Command = @('npm'); WorkingDirectory = 'web'; Triggers = @('package.json', '..') } }"; Like = '*key ''WorktreeSeed.Install.Triggers`[1`]'' must be a file name*' }
            @{ Value = "@{ Install = @(@{ Command = @('npm'); WorkingDirectory = 'web'; Triggers = @() }) }"; Like = '*key ''WorktreeSeed.Install`[0`].Triggers'' must be string`[`] (non-empty)*' }
            @{ Value = "@{ Install = @(@{ Command = @('npm'); WorkingDirectory = 'web'; SkipWhenMissing = 'yes' }) }"; Like = '*key ''WorktreeSeed.Install`[0`].SkipWhenMissing'' must be bool*' }
            @{ Value = "@{ Install = @(@{ Command = @('npm'); WorkingDirectory = 'web' }, @{ Command = @('npm'); WorkingDirectory = 'e2e'; Trigger = @('x') }) }"; Like = '*unknown key ''WorktreeSeed.Install`[1`].Trigger''*' }
            @{ Value = "@{ Install = @(@{ Command = @('npm'); WorkingDirectory = 'web' }, @{ Command = @('npm'); WorkingDirectory = 'C:\e2e' }) }"; Like = '*key ''WorktreeSeed.Install`[1`].WorkingDirectory'' must be a repo-relative path*''C:\e2e''*' }
            @{ Value = "@{ Install = @('npm') }"; Like = '*key ''WorktreeSeed.Install'' must be table`[`] (non-empty)*' }
        )
        foreach ($case in $cases)
        {
            $bad = New-TestConfig -Directory $dir -Overrides @{ WorktreeSeed = $case.Value }
            Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($bad) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike $case.Like | Out-Null
        }
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ConfigResolvesFromMainCheckoutOfAWorktree
{
    Import-IpeForTest
    $repo = New-TempRepo
    $worktree = "$repo-wt"
    $outside = $null
    try
    {
        Write-TestBytes -Path (Join-Path $repo 'readme.md') -Text "x`n"
        New-TempCommit -Repo $repo -Message 'base'
        [void][System.IO.Directory]::CreateDirectory((Join-Path $repo '.kiro'))
        [void](New-TestConfig -Directory (Join-Path $repo '.kiro'))
        Invoke-TestGit -Repo $repo -Arguments @('worktree', 'add', '-q', '-b', 'feature', $worktree) | Out-Null
        $config = Use-TestEnvironment -Variables @{ IPE_CONFIG = $null } -ScriptBlock {
            Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($worktree)
        }

        $expectedPath = Join-Path $repo '.kiro\implement-spec.psd1'
        Assert-True ($config.ConfigPath -ieq $expectedPath) "resolved $($config.ConfigPath), expected $expectedPath"
        $outside = New-TempDir
        Use-TestEnvironment -Variables @{ IPE_CONFIG = $null } -ScriptBlock {
            Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($outside) } -ErrorId 'Ipe.ConfigNotFound' | Out-Null
        }
    }
    finally
    {
        if ($outside)
        {
            Remove-TempDir $outside
        }

        Remove-TempDir $worktree
        Remove-TempDir $repo
    }
}

function Test-ConfigOverlayMergesMachineValuesPerKey
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $base = New-TestConfig -Directory $dir
        $plain = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($base)
        Assert-Equal $null $plain.OverlayPath
        Assert-Equal $true $plain.UseSubst
        $overlay = New-TestOverlay -BasePath $base -Text "@{ UseSubst = `$false; DrivePool = @('q'); Sql = @{ Server = '127.0.0.1,2' }; Timeouts = @{ BuildSeconds = 7 } }"
        $config = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($base)
        Assert-Equal $false $config.UseSubst
        Assert-Equal @('Q') $config.DrivePool
        Assert-Equal '127.0.0.1,2' $config.Sql.Server
        Assert-Equal 'IPE_SELFTEST_SQL' $config.Sql.EnvVar
        Assert-Equal @('pwsh', '-NoProfile', '-Command', 'exit 0') $config.Sql.StartCommand
        Assert-Equal (Join-Path $dir 'connection.txt') $config.Sql.ConnectionFile
        Assert-Equal 7 $config.Timeouts.BuildSeconds
        Assert-Equal 60 $config.Timeouts.GitSeconds
        Assert-True ($config.OverlayPath -ieq $overlay) "OverlayPath $($config.OverlayPath), expected $overlay"
        Assert-True ($config.ConfigPath -ieq $base) "ConfigPath $($config.ConfigPath), expected $base"
        [void](New-TestOverlay -BasePath $base -Text "@{ Sql = @{ ConnectionFile = 'machine\other.txt' } }")
        $relative = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($base)
        Assert-Equal (Join-Path $dir 'machine\other.txt') $relative.Sql.ConnectionFile
        Assert-Equal '127.0.0.1,1' $relative.Sql.Server
        [void](New-TestOverlay -BasePath $base -Text '@{}')
        $empty = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($base)
        Assert-Equal $true $empty.UseSubst
        Assert-Equal @('Z') $empty.DrivePool
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ConfigOverlayRejectsRepoAndUnknownKeys
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $base = New-TestConfig -Directory $dir
        $cases = [ordered]@{
            'Solution' = "@{ Solution = 'src\Other.sln' }"
            'TestProjects' = '@{ TestProjects = @() }'
            'Sql.EnvVar' = "@{ Sql = @{ EnvVar = 'OTHER' } }"
            'Sql.LeakedDatabasePattern' = "@{ Sql = @{ LeakedDatabasePattern = '^x$' } }"
            'Timeouts.Bogus' = '@{ Timeouts = @{ Bogus = 1 } }'
            'Bogus' = '@{ Bogus = 1 }'
            'UseSubst' = "@{ UseSubst = 'yes' }"
            'Sql' = "@{ Sql = 'x' }"
            'Timeouts.BuildSeconds' = "@{ Timeouts = @{ BuildSeconds = 'x' } }"
        }
        foreach ($name in $cases.Keys)
        {
            [void](New-TestOverlay -BasePath $base -Text $cases[$name])
            Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($base) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike "config overlay *key '$name'*" | Out-Null
        }

        [void](New-TestOverlay -BasePath $base -Text "@{ Solution = 'src\Other.sln' }")
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($base) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike "*may not be set in a local overlay (allowed: UseSubst, DrivePool, Sql.ConnectionFile, Sql.Server, Sql.StartCommand, Timeouts.``*)" | Out-Null
        [void](New-TestOverlay -BasePath $base -Text "@{ DrivePool = @('QQ') }")
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($base) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike "*(with overlay *): key 'DrivePool' entries must be single letters*" | Out-Null
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ConfigOverlayAppliesThroughConfigPathAndEnvVar
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $base = New-TestConfig -Directory $dir -FileName 'custom.psd1'
        $overlay = New-TestOverlay -BasePath $base -Text '@{ UseSubst = $false }'
        Assert-Equal (Join-Path $dir 'custom.local.psd1') $overlay
        Use-TestEnvironment -Variables @{ IPE_CONFIG = $null } -ScriptBlock {
            $viaPath = Invoke-IpePrivate -ScriptBlock { param($p) Resolve-IpeConfig -ConfigPath $p } -ArgumentList @($base)
            Assert-Equal $false $viaPath.UseSubst
            Assert-True ($viaPath.OverlayPath -ieq $overlay) "OverlayPath $($viaPath.OverlayPath)"
        }

        Use-TestEnvironment -Variables @{ IPE_CONFIG = $base } -ScriptBlock {
            $viaEnv = Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($dir)
            Assert-Equal $false $viaEnv.UseSubst
            Assert-True ($viaEnv.OverlayPath -ieq $overlay) "OverlayPath $($viaEnv.OverlayPath)"
        }

        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($overlay) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike '*is a local overlay; pass the base config*' | Out-Null
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ConfigResolvesNewNameFirstAndRefusesBothNames
{
    Import-IpeForTest
    $repo = New-TempRepo
    $worktree = "$repo-wt"
    try
    {
        Write-TestBytes -Path (Join-Path $repo 'readme.md') -Text "x`n"
        New-TempCommit -Repo $repo -Message 'base'
        $kiro = Join-Path $repo '.kiro'
        [void][System.IO.Directory]::CreateDirectory($kiro)
        $new = New-TestConfig -Directory $kiro -FileName 'repo-toolkit.psd1'
        Invoke-TestGit -Repo $repo -Arguments @('worktree', 'add', '-q', '-b', 'feature', $worktree) | Out-Null
        Use-TestEnvironment -Variables @{ IPE_CONFIG = $null } -ScriptBlock {
            $config = Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($worktree)
            Assert-True ($config.ConfigPath -ieq $new) "resolved $($config.ConfigPath), expected $new"
            Assert-Equal $null $config.OverlayPath
            $overlay = New-TestOverlay -BasePath $new -Text '@{ UseSubst = $false }'
            $overlaid = Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($worktree)
            Assert-Equal $false $overlaid.UseSubst
            Assert-True ($overlaid.OverlayPath -ieq $overlay) "OverlayPath $($overlaid.OverlayPath), expected $overlay"
            $old = New-TestConfig -Directory $kiro
            Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($worktree) } -ErrorId 'Ipe.ConfigAmbiguous' -MessageLike '*repo-toolkit.psd1*implement-spec.psd1*delete one*' | Out-Null
            Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w -Optional } -ArgumentList @($worktree) } -ErrorId 'Ipe.ConfigAmbiguous' | Out-Null
            Remove-Item -LiteralPath $new, $old, $overlay
            Assert-Equal $null (Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w -Optional } -ArgumentList @($worktree))
            Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($worktree) } -ErrorId 'Ipe.ConfigNotFound' -MessageLike '*repo-toolkit.psd1*implement-spec.psd1*' | Out-Null
        }
    }
    finally
    {
        Remove-TempDir $worktree
        Remove-TempDir $repo
    }
}

function Test-ConfigResolvesNeutralLocationBeforeKiro
{
    Import-IpeForTest
    $repo = New-TempRepo
    try
    {
        Write-TestBytes -Path (Join-Path $repo 'readme.md') -Text "x`n"
        New-TempCommit -Repo $repo -Message 'base'
        $neutral = New-TestConfig -Directory $repo -FileName '.repo-toolkit.psd1'
        Use-TestEnvironment -Variables @{ IPE_CONFIG = $null } -ScriptBlock {
            $config = Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($repo)
            Assert-True ($config.ConfigPath -ieq $neutral) "resolved $($config.ConfigPath), expected $neutral"
            $overlay = Join-Path $repo '.repo-toolkit.local.psd1'
            Write-TestBytes -Path $overlay -Text '@{ UseSubst = $false }'
            $overlaid = Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($repo)
            Assert-Equal $false $overlaid.UseSubst
            Assert-True ($overlaid.OverlayPath -ieq $overlay) "OverlayPath $($overlaid.OverlayPath), expected $overlay"
            $kiro = Join-Path $repo '.kiro'
            [void][System.IO.Directory]::CreateDirectory($kiro)
            $fallback = New-TestConfig -Directory $kiro -FileName 'repo-toolkit.psd1'
            Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($repo) } -ErrorId 'Ipe.ConfigAmbiguous' -MessageLike '*.repo-toolkit.psd1*.kiro*repo-toolkit.psd1*delete one*' | Out-Null
            Remove-Item -LiteralPath $neutral, $overlay -Force
            $config = Invoke-IpePrivate -ScriptBlock { param($w) Resolve-IpeConfig -Worktree $w } -ArgumentList @($repo)
            Assert-True ($config.ConfigPath -ieq $fallback) "resolved $($config.ConfigPath), expected $fallback"
        }
    }
    finally
    {
        Remove-TempDir $repo
    }
}

function Test-ConfigOverlayOverMalformedBaseSectionReportsTheBaseKey
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $base = New-TestConfig -Directory $dir -Omit @('Sql')
        [void](New-TestOverlay -BasePath $base -Text "@{ Sql = @{ Server = '127.0.0.1,3' } }")
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($base) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike "*(with overlay *): missing key 'Sql'*" | Out-Null
        $base = New-TestConfig -Directory $dir -Overrides @{ Timeouts = "'x'" }
        [void](New-TestOverlay -BasePath $base -Text '@{ Timeouts = @{ BuildSeconds = 5 } }')
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($base) } -ErrorId 'Ipe.ConfigInvalid' -MessageLike "*(with overlay *): key 'Timeouts' must be table*" | Out-Null
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-DispatchSplitsCommaListsAndCoercesTypes
{
    Import-IpeForTest
    function global:Invoke-IpeDispatchProbe
    {
        param([string[]]$Only, [switch]$Fix, [switch]$Quiet, [int]$Count, [string]$Name)
    }

    try
    {
        $command = Get-Command Invoke-IpeDispatchProbe
        $splat = Invoke-IpePrivate -ScriptBlock { param($c, $a) ConvertTo-IpeSplat -Command $c -Arguments $a } -ArgumentList @($command, @('-Only', 'a,b', '-Fix', '-Count', '3', '-quiet', $false, '-Name', 'x,y'))
        Assert-Equal @('a', 'b') $splat['Only']
        Assert-True ($splat['Only'] -is [string[]]) 'Only is not a string[]'
        Assert-Equal $true $splat['Fix']
        Assert-Equal $false $splat['Quiet']
        Assert-Equal 3 $splat['Count']
        Assert-True ($splat['Count'] -is [int]) 'Count is not an int'
        Assert-Equal 'x,y' $splat['Name']
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($c, $a) ConvertTo-IpeSplat -Command $c -Arguments $a } -ArgumentList @($command, @('-Bogus', '1')) } -ErrorId 'Ipe.BadArguments' -MessageLike '*unknown parameter -Bogus*' | Out-Null
    }
    finally
    {
        Remove-Item Function:\Invoke-IpeDispatchProbe -ErrorAction SilentlyContinue
    }
}

function Test-DispatchThroughPwshFileSplitsCommaList
{
    Import-IpeForTest
    $repo = New-TempRepo
    try
    {
        Write-TestBytes -Path (Join-Path $repo 'a.txt') -Text "needle a`n"
        Write-TestBytes -Path (Join-Path $repo 'b.txt') -Text "needle b`n"
        Write-TestBytes -Path (Join-Path $repo 'c.txt') -Text "needle c`n"
        $output = & $script:PwshPath -NoProfile -File $script:IpeEntryPath Search-Worktree -Worktree $repo -Pattern 'needle' -Path 'a.txt,b.txt'
        Assert-Equal 0 $LASTEXITCODE
        Assert-Equal @('a.txt:1:needle a', 'b.txt:1:needle b', 'matches: 2') @($output)
        $output = & $script:PwshPath -NoProfile -File $script:IpeEntryPath Search-Worktree -Worktree $repo -Pattern 'needle' -Path a.txt,b.txt
        Assert-Equal 0 $LASTEXITCODE
        Assert-Equal @('a.txt:1:needle a', 'b.txt:1:needle b', 'matches: 2') @($output)
        $help = & $script:PwshPath -NoProfile -File $script:IpeEntryPath help
        Assert-Equal 0 $LASTEXITCODE
        Assert-True (@($help | Where-Object { $_ -like 'Use-Drive*' }).Count -ge 1) 'help does not list Use-Drive'
        & $script:PwshPath -NoProfile -File $script:IpeEntryPath Search-Worktree -Worktree $repo -Bogus x 2>$null | Out-Null
        Assert-Equal 1 $LASTEXITCODE
    }
    finally
    {
        Remove-TempDir $repo
    }
}

function Test-HelpForOneCommandPrintsOnlyItsSyntax
{
    Import-IpeForTest
    $help = @(& $script:PwshPath -NoProfile -File $script:IpeEntryPath help Commit-Change)
    Assert-Equal 0 $LASTEXITCODE
    $nonBlank = @($help | Where-Object { $_.Trim() })
    Assert-True ($nonBlank.Count -ge 1) 'help Commit-Change printed nothing'
    Assert-True (@($nonBlank | Where-Object { $_ -notlike 'Commit-Change *' }).Count -eq 0) "help Commit-Change printed other lines: $($nonBlank -join ' | ')"
    Assert-True (@($nonBlank | Where-Object { $_ -like '*-Paths <string`[`]>*' }).Count -ge 1) 'help Commit-Change does not show -Paths <string[]>'
    Assert-True (@($help | Where-Object { $_ -like 'Use-Drive*' }).Count -eq 0) 'help Commit-Change lists Use-Drive'
    $lower = @(& $script:PwshPath -NoProfile -File $script:IpeEntryPath help commit-change)
    Assert-Equal 0 $LASTEXITCODE
    Assert-Equal $help $lower
    $err = & $script:PwshPath -NoProfile -File $script:IpeEntryPath help Bogus-Command 2>&1
    Assert-Equal 1 $LASTEXITCODE
    Assert-True ((@($err) -join "`n") -like "*unknown command 'Bogus-Command'*") "unexpected error output: $err"
}

function Test-HelpIncludesMetadataForEfficiencyCommandsWithoutDuplicateEntries
{
    Import-IpeForTest
    foreach ($name in @('Get-RunActivity', 'Prepare-Review', 'Sync-Integration', 'Invoke-Playwright', 'Claim-Ticket', 'Commit-Change', 'Test-LineEndings'))
    {
        $help = @(& $script:PwshPath -NoProfile -File $script:IpeEntryPath help $name)
        Assert-Equal 0 $LASTEXITCODE "help $name"
        $text = $help -join "`n"
        Assert-Contains $text '# synopsis:' " ($name has no synopsis)"
        Assert-Contains $text 'example:' " ($name has no example)"
        Assert-Equal 1 @($help | Where-Object { $_ -like "$name *# synopsis:*" }).Count " ($name metadata duplicated)"
    }
}

function Test-UseDriveMapsReusesConflictsAndUnmaps
{
    Import-IpeForTest
    $letter = @(Get-FreeTestDriveLetter)[0]
    $first = New-TempDir
    $second = New-TempDir
    try
    {
        $config = New-TestConfig -Directory $first -Overrides @{ DrivePool = "@('$letter')" }
        $mapped = Use-Drive -Worktree $first -ConfigPath $config
        if (-not $IsWindows)
        {
            # No drive mapping off Windows: the tree comes back unchanged, and -Unmap has nothing to remove.
            Assert-Equal $null $mapped.Drive
            Assert-Equal $first $mapped.Root
            Assert-Equal $false $mapped.Created
            Assert-Equal 0 (Use-Drive -Worktree $first -Unmap -ConfigPath $config).ExitCode
            return
        }

        Assert-Equal $letter $mapped.Drive
        Assert-Equal "${letter}:\" $mapped.Root
        Assert-Equal $true $mapped.Created
        Assert-True (Test-Path -LiteralPath "${letter}:\implement-spec.psd1") 'the mapped drive does not show the tree'
        $again = Use-Drive -Worktree $first -ConfigPath $config
        Assert-Equal $letter $again.Drive
        Assert-Equal $false $again.Created
        Assert-Throws { Use-Drive -Worktree $second -Drive $letter -ConfigPath $config } -ErrorId 'Ipe.DriveConflict' | Out-Null
        & $script:PwshPath -NoProfile -File $script:IpeEntryPath Use-Drive -Worktree $second -Drive $letter -ConfigPath $config 2>$null | Out-Null
        Assert-Equal 2 $LASTEXITCODE
        [void](Use-Drive -Worktree $second -Unmap -ConfigPath $config)
        Assert-True (Test-Path -LiteralPath "${letter}:\") 'unmapping another tree removed this mapping'
        [void](Use-Drive -Worktree $first -Unmap -ConfigPath $config)
        Assert-True (-not (Test-Path -LiteralPath "${letter}:\")) 'the mapping is still present after -Unmap'
    }
    finally
    {
        Remove-TestSubst -Letter $letter -Target $first
        Remove-TempDir $first
        Remove-TempDir $second
    }
}

function Test-UseDriveReturnsTheTreeWhenUseSubstIsOff
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $config = New-TestConfig -Directory $dir -Overrides @{ UseSubst = '$false' }
        $before = @(Get-TestSubstLines)
        $mapped = Use-Drive -Worktree $dir -ConfigPath $config
        Assert-Equal $null $mapped.Drive
        Assert-Equal (Get-Item -LiteralPath $dir).FullName.TrimEnd('\') $mapped.Root.TrimEnd('\')
        Assert-Equal $false $mapped.Created
        Assert-Equal $before @(Get-TestSubstLines)
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-UseSqlScopesTheVariableAndNeverPrintsIt
{
    Import-IpeForTest
    $dir = New-TempDir
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try
    {
        $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
        Write-TestBytes -Path (Join-Path $dir 'connection.txt') -Text "PLACEHOLDER-SECRET`n"
        $config = New-TestConfig -Directory $dir -SqlOverrides @{ Server = "'127.0.0.1,$port'" }
        Use-TestEnvironment -Variables @{ IPE_SELFTEST_SQL = $null } -ScriptBlock {
            $probe = @{}
            $output = Use-Sql -ConfigPath $config -ScriptBlock { $probe.Value = $env:IPE_SELFTEST_SQL; 'block ran' } *>&1
            Assert-True ($probe.Value -ceq 'PLACEHOLDER-SECRET') 'the block did not see the connection string'
            Assert-Equal $null ([System.Environment]::GetEnvironmentVariable('IPE_SELFTEST_SQL'))
            $text = $output | Out-String
            Assert-Contains $text 'block ran'
            Assert-NotContains $text 'PLACEHOLDER-SECRET'

            $caught = Assert-Throws { Use-Sql -ConfigPath $config -ScriptBlock { throw 'boom' } } -MessageLike 'boom'
            Assert-Equal $null ([System.Environment]::GetEnvironmentVariable('IPE_SELFTEST_SQL'))
            Assert-NotContains ($caught | Out-String) 'PLACEHOLDER-SECRET'

            $check = Use-Sql -Check -ConfigPath $config *>&1
            $checkText = $check | Out-String
            Assert-Equal @('sql: ready') @($check | ForEach-Object { $_.Report })
            Assert-NotContains $checkText 'PLACEHOLDER-SECRET'
            Assert-Equal $null ([System.Environment]::GetEnvironmentVariable('IPE_SELFTEST_SQL'))

            $missing = New-TestConfig -Directory $dir -SqlOverrides @{ Server = "'127.0.0.1,$port'"; ConnectionFile = "'absent.txt'" }
            Assert-Throws { Use-Sql -Check -ConfigPath $missing } -ErrorId 'Ipe.SqlConnectionFileMissing' | Out-Null
        }
    }
    finally
    {
        $listener.Stop()
        Remove-TempDir $dir
    }
}

function Test-StopTestHostsKillsProcessesOnTheDrive
{
    Import-IpeForTest
    $letter = @(Get-FreeTestDriveLetter)[0]
    $dir = New-TempDir
    $process = $null
    try
    {
        Write-TestBytes -Path (Join-Path $dir 'sleep.ps1') -Text "Start-Sleep -Seconds 120`n"
        $config = New-TestConfig -Directory $dir -Overrides @{ DrivePool = "@('$letter')" }
        [void](Use-Drive -Worktree $dir -ConfigPath $config)
        # Windows finds the processes by the mapped drive; elsewhere there is no drive, so by the tree's path.
        $root = if ($IsWindows) { "${letter}:\" } else { $dir }
        $target = if ($IsWindows) { @{ Drive = $letter } } else { @{ Path = $dir } }
        $options = Get-TestStartProcessOptions
        $process = Start-Process -FilePath $script:PwshPath -ArgumentList @('-NoProfile', '-File', (Join-Path $root 'sleep.ps1')) -PassThru @options
        $listed = Stop-TestHosts @target -ListOnly
        Assert-Contains @($listed.Processes | ForEach-Object { $_.ProcessId }) $process.Id
        Assert-Equal 0 $listed.Killed
        Start-Sleep -Milliseconds 500
        Assert-True (-not $process.HasExited) '-ListOnly killed the process'
        $stopped = Stop-TestHosts @target
        if (-not $IsWindows)
        {
            Assert-Throws { Stop-TestHosts -Drive $letter } -MessageLike '*Windows only*' | Out-Null
        }

        Assert-True ($stopped.Killed -ge 1) 'nothing was killed'
        Assert-True ($process.WaitForExit(15000)) 'the process is still running'
    }
    finally
    {
        if ($process -and -not $process.HasExited)
        {
            $process.Kill($true)
            [void]$process.WaitForExit(10000)
        }

        Remove-TestSubst -Letter $letter -Target $dir
        Remove-TempDir $dir
    }
}
