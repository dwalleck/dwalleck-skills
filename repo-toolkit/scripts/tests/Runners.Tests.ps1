# Runners: front matter, test filters, Invoke-Mutations, Invoke-FullCheck, Invoke-Focused, Repeat-Tests.
# The build/test seams are replaced in module scope; their behaviour comes from $global:IpeRunnerTest.

function Install-RunnerSeams
{
    & (Get-Module ipe) {
        function script:Invoke-IpeBuild
        {
            param([string]$Root, [string]$Target, [string]$LogPath, [int]$TimeoutSeconds, [switch]$NoIncremental, [string]$FileLogPath, [string[]]$ExtraArguments, [hashtable]$Config)

            $state = $global:IpeRunnerTest
            $state.Builds.Add([pscustomobject]@{ Root = $Root; Target = $Target; NoIncremental = [bool]$NoIncremental; FileLogPath = $FileLogPath })
            $exitCode = if ($state.BuildAction) { [int](& $state.BuildAction $Root $Target) } else { 0 }
            [System.IO.File]::WriteAllText($LogPath, "fake build`n")
            return [pscustomobject]@{
                ExitCode = $exitCode; TimedOut = $false; ElapsedSeconds = 0.1; LogPath = $LogPath; FileLogPath = $FileLogPath
                Summary = [pscustomobject]@{ Errors = $(if ($exitCode -eq 0) { 0 } else { 1 }); Warnings = 0 }
            }
        }

        function script:Invoke-IpeTestProject
        {
            param(
                [string]$Root, [hashtable]$Project, [hashtable]$Config, [string]$LogPath, [string]$Filter, [switch]$NoBuild,
                [int]$TimeoutSeconds, [string]$InnerTimeout, [string]$TrxPath, [hashtable]$Environment
            )

            $state = $global:IpeRunnerTest
            $state.Tests.Add([pscustomobject]@{
                    Root = $Root; Project = $Project.Name; Filter = $Filter; NoBuild = [bool]$NoBuild; TimeoutSeconds = $TimeoutSeconds
                    InnerTimeout = $InnerTimeout; TrxPath = $TrxPath; Environment = $Environment; SqlSet = [bool]$env:IPE_SELFTEST_SQL
                })
            $outcome = & $state.TestAction $Root $Project $Filter
            $total = [int]$outcome['Total']
            $failed = [int]$outcome['Failed']
            $skipped = [int]$outcome['Skipped']
            $zero = [bool]$outcome['ZeroTests']
            $exitCode = if ($outcome.ContainsKey('ExitCode')) { [int]$outcome['ExitCode'] } elseif ($failed -gt 0) { 2 } else { 0 }
            $logText = if ($outcome['Log']) { [string]$outcome['Log'] } else { "fake test run`n" }
            [System.IO.File]::WriteAllText($LogPath, $logText)
            if ($TrxPath -and $outcome['Trx'])
            {
                $rows = foreach ($entry in $outcome['Trx'])
                {
                    "<UnitTestResult testName=`"$($entry.Name)`" outcome=`"Passed`" duration=`"$([System.TimeSpan]::FromSeconds($entry.Seconds).ToString('c'))`" />"
                }

                $xml = '<?xml version="1.0" encoding="utf-8"?><TestRun xmlns="http://microsoft.com/schemas/VisualStudio/TeamTest/2010"><Results>' + ($rows -join '') + '</Results></TestRun>'
                [System.IO.File]::WriteAllText($TrxPath, $xml)
            }

            return [pscustomobject]@{
                Project = $Project.Name; ExitCode = $exitCode; TimedOut = [bool]$outcome['TimedOut']; ElapsedSeconds = 0.2; LogPath = $LogPath
                Summary = [pscustomobject]@{
                    Kind = $Project.Kind; Found = $true; Total = $total; Failed = $failed; Succeeded = $total - $failed - $skipped; Skipped = $skipped
                    FailedNames = [string[]]@($outcome['FailedNames'] | Where-Object { $_ }); ZeroTests = $zero; Warnings = 0; Errors = 0; BuildFailed = $false
                }
            }
        }

        function script:Remove-LeakedTestDatabases
        {
            param([switch]$List, [switch]$Drop, [string]$Worktree, [string]$ConfigPath)

            return [pscustomobject]@{ ExitCode = 0; Leaked = [string[]]@(); Dropped = [string[]]@(); Report = [string[]]@('leaked databases: 0 (listed only)') }
        }
    }
}

function Install-ProcessSeam
{
    # $global:IpeProcessTest.ExitCode/TimedOut select the returned outcome; absent, the process succeeds (ExitCode 0,
    # TimedOut $false), matching every caller that does not set them.
    & (Get-Module ipe) {
        function script:Invoke-IpeProcess
        {
            param(
                [string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory, [int]$TimeoutSeconds,
                [string]$LogPath, [hashtable]$Environment, [switch]$CaptureBytes
            )

            $call = [pscustomobject]@{ FilePath = $FilePath; Arguments = [string[]]$ArgumentList; WorkingDirectory = $WorkingDirectory; LogPath = $LogPath; TimeoutSeconds = $TimeoutSeconds }
            $global:IpeProcessTest.Calls.Add($call)
            if ($LogPath)
            {
                $text = if ($FilePath -like '*vstest*') {
                    "Total tests: 3, Passed: 2, Failed: 0, Skipped: 1`nTest Run Successful."
                } elseif ($FilePath -like '*MSBuild*') {
                    "Build succeeded.`n    0 Warning(s)`n    0 Error(s)"
                } else {
                    'NuGet restore completed.'
                }
                [System.IO.File]::WriteAllText($LogPath, $text)
            }

            $timedOut = if ($global:IpeProcessTest.ContainsKey('TimedOut')) { [bool]$global:IpeProcessTest.TimedOut } else { $false }
            $exitCode = if ($global:IpeProcessTest.ContainsKey('ExitCode')) { [int]$global:IpeProcessTest.ExitCode } elseif ($timedOut) { -1 } else { 0 }
            return [pscustomobject]@{ ExitCode = $exitCode; TimedOut = $timedOut; ElapsedSeconds = 0.1; LogPath = $LogPath; StdOut = ''; StdErr = '' }
        }
    }
}

function New-RunnerState
{
    param([scriptblock]$TestAction = { param($Root, $Project, $Filter) @{ Total = 3 } }, [scriptblock]$BuildAction)

    $global:IpeRunnerTest = @{
        Builds = [System.Collections.Generic.List[object]]::new()
        Tests = [System.Collections.Generic.List[object]]::new()
        TestAction = $TestAction
        BuildAction = $BuildAction
    }
    return $global:IpeRunnerTest
}

function New-RunnerTree
{
    # A throwaway repo (src/Calc.cs, a fake warnings script) and a config outside it whose drive pool is one free
    # letter. -FullCheck configures three projects (Alpha xunit, Beta tunit NeedsSql, Gamma tunit AllowEmpty) and a
    # loopback listener standing in for SQL Server. ConfigOverrides replace top-level config keys (data-file literals).
    param([switch]$FullCheck, [hashtable]$ConfigOverrides = @{})

    $letter = @(Get-FreeTestDriveLetter)[0]
    $repo = Copy-CachedRepo -Key 'runner' -Create {
        $r = New-TempRepo
        Write-TestBytes -Path (Join-Path $r 'src\Calc.cs') -Text "class Calc`r`n{`r`n    int Add(int a, int b) => a + b;`r`n}`r`n"
        $w = "param([string]`$BuildLog, [string]`$Baseline, [string]`$RepoRoot)`n'fake warnings: compared'`nexit ([int](Get-Content -LiteralPath (Join-Path `$PSScriptRoot 'exit.txt')))"
        Write-TestBytes -Path (Join-Path $r 'eng\check-warnings.ps1') -Text $w
        Write-TestBytes -Path (Join-Path $r 'eng\exit.txt') -Text '0'
        New-TempCommit -Repo $r -Message 'base'
        return $r
    }
    $configDir = New-TempDir
    $overrides = @{ DrivePool = "@('$letter')" }
    $sqlOverrides = @{}
    $listener = $null
    if ($FullCheck)
    {
        $overrides.TestProjects = "@(@{ Name = 'Alpha'; Path = 'tests\Alpha\Alpha.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false }, " +
        "@{ Name = 'Beta'; Path = 'tests\Beta\Beta.csproj'; Kind = 'tunit'; NeedsSql = `$true; AllowEmpty = `$false }, " +
        "@{ Name = 'Gamma'; Path = 'tests\Gamma\Gamma.csproj'; Kind = 'tunit'; NeedsSql = `$false; AllowEmpty = `$true })"
        $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $listener.Start()
        $sqlOverrides.Server = "'127.0.0.1,$(([System.Net.IPEndPoint]$listener.LocalEndpoint).Port)'"
        Write-TestBytes -Path (Join-Path $configDir 'connection.txt') -Text "PLACEHOLDER-SECRET`n"
    }

    foreach ($key in $ConfigOverrides.Keys)
    {
        $overrides[$key] = $ConfigOverrides[$key]
    }

    $config = New-TestConfig -Directory $configDir -Overrides $overrides -SqlOverrides $sqlOverrides
    return @{ Repo = $repo; ConfigDir = $configDir; Config = $config; Letter = $letter; Listener = $listener; Records = (Join-Path $repo '.scratch\demo\mutations') }
}

function Remove-RunnerTree
{
    param([hashtable]$Fixture)

    Remove-Variable -Name IpeRunnerTest -Scope Global -ErrorAction SilentlyContinue
    if (-not $Fixture)
    {
        return
    }

    if ($Fixture.Listener)
    {
        $Fixture.Listener.Stop()
    }

    Remove-TestSubst -Letter $Fixture.Letter -Target $Fixture.Repo
    Remove-TempDir $Fixture.Repo
    Remove-TempDir $Fixture.ConfigDir
}

function Write-MutationRecord
{
    param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$FrontMatter, [switch]$Bom)

    $body = "---`n" + $FrontMatter.Replace("`r`n", "`n").Trim("`n") + "`n---`n# $Name`n`n- Prose stays.`n"
    $path = Join-Path $Directory "$Name.md"
    Write-TestBytes -Path $path -Text $body.Replace("`n", "`r`n") -Bom:$Bom
    return $path
}

function Get-CalcRecord
{
    param([string]$Id = 'm1', [string]$Status = 'active', [string]$Replace = 'a - b', [int]$ExpectedMatches = 1, [string]$File = 'src/Calc.cs', [string]$Find = 'a + b', [string]$Filter = '/*/*/CalcTests/*')

    return @"
id: $Id
status: $Status
project: Unit
filter: '$Filter'
file: $File
expectedMatches: $ExpectedMatches
find: |-
  $Find
replace: |-
  $Replace
"@
}

function Get-RedWhenMutated
{
    # Tests fail while src/Calc.cs no longer adds, which proves the mutation was applied when the tests ran.
    return {
        param($Root, $Project, $Filter)
        $text = [System.IO.File]::ReadAllText((Join-Path $Root 'src\Calc.cs'))
        if ($text.Contains('a + b'))
        {
            return @{ Total = 3 }
        }

        return @{ Total = 3; Failed = 1; FailedNames = @('CalcTests.Add') }
    }
}

function Get-CalcBytes
{
    param([hashtable]$Fixture)

    return , [System.IO.File]::ReadAllBytes((Join-Path $Fixture.Repo 'src\Calc.cs'))
}

function Get-VstestToolchainLiteral
{
    return "@{ BuildMode = 'msbuild'; BuildCommand = 'MSBuild.exe'; RestoreMode = 'nuget'; RestoreCommand = 'nuget.exe'; TestMode = 'vstest'; TestCommand = 'vstest.console.exe'; FormatMode = 'disabled'; Configuration = 'Release'; Platform = 'Any CPU'; RestoreConfig = 'NuGet.config' }"
}

function Get-SlowExclusionFilter
{
    return 'FullyQualifiedName!~Contoso.Slow.'
}

function Get-FilteredProjectsLiteral
{
    # Alpha carries the project Filter; Beta has none.
    return "@(@{ Name = 'Alpha'; Path = 'tests\Alpha\Alpha.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Alpha\bin\Release\Alpha.dll'; AdapterPath = 'packages\xunit.runner.visualstudio\build\_common'; Filter = '$(Get-SlowExclusionFilter)' }, " +
    "@{ Name = 'Beta'; Path = 'tests\Beta\Beta.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Beta\bin\Release\Beta.dll'; AdapterPath = 'packages\xunit.runner.visualstudio\build\_common' })"
}

function Test-RunnerClassicBuildUsesNugetThenMsbuildArguments
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    try
    {
        $configPath = New-TestConfig -Directory $root -FileName 'classic.psd1' -Overrides @{
            Toolchain = "@{ BuildMode = 'msbuild'; BuildCommand = 'MSBuild.exe'; RestoreMode = 'nuget'; RestoreCommand = 'nuget.exe'; TestMode = 'vstest'; TestCommand = 'vstest.console.exe'; FormatMode = 'disabled'; Configuration = 'Release'; Platform = 'Any CPU'; RestoreConfig = 'NuGet.config' }"
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Unit\Unit.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Unit\bin\Release\Unit.dll'; AdapterPath = 'src\packages\xunit.runner.visualstudio\build\_common' })"
        }
        $config = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($configPath)
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new() }
        $result = Invoke-IpePrivate -ScriptBlock {
            param($root, $config)
            Invoke-IpeBuild -Root $root -Target 'src\Contoso.sln' -LogPath (Join-Path $root 'build.log') -TimeoutSeconds 60 -NoIncremental -FileLogPath (Join-Path $root 'build.binlog') -ExtraArguments @('/p:Custom=true') -Config $config
        } -ArgumentList @($root, $config)

        Assert-Equal @('nuget.exe', 'MSBuild.exe') @($global:IpeProcessTest.Calls | ForEach-Object { $_.FilePath })
        Assert-Contains $global:IpeProcessTest.Calls[0].Arguments "$(Join-Path $root 'src\Contoso.sln')"
        Assert-Contains $global:IpeProcessTest.Calls[0].Arguments '-ConfigFile'
        Assert-Contains $global:IpeProcessTest.Calls[1].Arguments '/t:Rebuild'
        Assert-Contains $global:IpeProcessTest.Calls[1].Arguments '/p:Configuration=Release'
        Assert-Contains $global:IpeProcessTest.Calls[1].Arguments '/p:Platform=Any CPU'
        Assert-Contains $global:IpeProcessTest.Calls[1].Arguments '/p:Custom=true'
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 0 $result.Summary.Errors
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
    }
}

function Test-RunnerClassicVstestUsesAssemblyAdapterFilterAndTrxWithoutBuild
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    try
    {
        $configPath = New-TestConfig -Directory $root -FileName 'classic.psd1' -Overrides @{
            Toolchain = "@{ BuildMode = 'msbuild'; BuildCommand = 'MSBuild.exe'; RestoreMode = 'nuget'; RestoreCommand = 'nuget.exe'; TestMode = 'vstest'; TestCommand = 'vstest.console.exe'; FormatMode = 'disabled'; Configuration = 'Release'; Platform = 'Any CPU'; RestoreConfig = 'NuGet.config' }"
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Unit\Unit.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Unit\bin\Release\Unit.dll'; AdapterPath = 'src\packages\xunit.runner.visualstudio\build\_common' })"
        }
        $config = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($configPath)
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new() }
        $trx = Join-Path $root 'results\focused.trx'
        $run = Invoke-IpePrivate -ScriptBlock {
            param($root, $project, $config, $trx)
            Invoke-IpeTestProject -Root $root -Project $project -Config $config -LogPath (Join-Path $root 'test.log') -Filter 'FullyQualifiedName~UnitTests' -NoBuild -TrxPath $trx
        } -ArgumentList @($root, $config.TestProjects[0], $config, $trx)

        Assert-Equal 1 $global:IpeProcessTest.Calls.Count
        Assert-Equal 'vstest.console.exe' $global:IpeProcessTest.Calls[0].FilePath
        Assert-Contains $global:IpeProcessTest.Calls[0].Arguments "$(Join-Path $root 'tests\Unit\bin\Release\Unit.dll')"
        Assert-Contains $global:IpeProcessTest.Calls[0].Arguments "/TestAdapterPath:$(Join-Path $root 'src\packages\xunit.runner.visualstudio\build\_common')"
        Assert-Contains $global:IpeProcessTest.Calls[0].Arguments '/TestCaseFilter:FullyQualifiedName~UnitTests'
        Assert-Contains $global:IpeProcessTest.Calls[0].Arguments '/Logger:trx;LogFileName=focused.trx'
        Assert-Contains $global:IpeProcessTest.Calls[0].Arguments "/ResultsDirectory:$(Join-Path $root 'results')"
        Assert-Equal 3 $run.Summary.Total
        Assert-Equal 2 $run.Summary.Succeeded
        Assert-Equal 1 $run.Summary.Skipped
        Assert-Equal 0 $run.Summary.Failed
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
    }
}

function Test-RunnerSdkDefaultsStillUseDotnetCommands
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    try
    {
        $configPath = New-TestConfig -Directory $root -FileName 'sdk.psd1' -Overrides @{
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Unit\Unit.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false })"
        }
        $config = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($configPath)
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new() }
        [void](Invoke-IpePrivate -ScriptBlock {
                param($root, $config)
                Invoke-IpeBuild -Root $root -Target 'src\Contoso.sln' -LogPath (Join-Path $root 'build.log') -TimeoutSeconds 60 -Config $config
            } -ArgumentList @($root, $config))
        [void](Invoke-IpePrivate -ScriptBlock {
                param($root, $project, $config)
                Invoke-IpeTestProject -Root $root -Project $project -Config $config -LogPath (Join-Path $root 'test.log') -NoBuild
            } -ArgumentList @($root, $config.TestProjects[0], $config))
        Assert-Equal @('dotnet', 'dotnet') @($global:IpeProcessTest.Calls | ForEach-Object { $_.FilePath })
        Assert-Contains $global:IpeProcessTest.Calls[0].Arguments 'build'
        Assert-Contains $global:IpeProcessTest.Calls[1].Arguments 'test'
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
    }
}

function Test-RunnerDisabledFormatDoesNotStartDotnet
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    try
    {
        $configPath = New-TestConfig -Directory $root -FileName 'classic.psd1' -Overrides @{
            Toolchain = "@{ BuildMode = 'msbuild'; BuildCommand = 'MSBuild.exe'; RestoreMode = 'nuget'; RestoreCommand = 'nuget.exe'; TestMode = 'vstest'; TestCommand = 'vstest.console.exe'; FormatMode = 'disabled'; Configuration = 'Release'; Platform = 'Any CPU'; RestoreConfig = 'NuGet.config' }"
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Unit\Unit.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Unit\bin\Release\Unit.dll'; AdapterPath = 'src\packages\xunit.runner.visualstudio\build\_common' })"
        }
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new() }
        $result = Invoke-Format -Worktree $root -Base HEAD -ConfigPath $configPath
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @('format: skipped (disabled by Toolchain.FormatMode)') $result.Report
        Assert-Equal 0 $global:IpeProcessTest.Calls.Count
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
    }
}

function Test-FrontMatterParsesScalarsBlocksAndEdits
{
    Import-IpeForTest
    $text = @'
---
# a comment
id: 03-M4
status: 'it''s'
note: "say \"hi\" \\ there"
count: 3
negative: -2
empty:
find: |-
  @"^[\x20-\x5D]{1,17}\z" and "quotes" and 'single'

  second paragraph
keep: |
  one line
indented: |2-
      leading spaces kept
  back to two
edits:
  - file: src/A.cs
    expectedMatches: 1
    find: |-
      a + b
    replace: ''
  - file: src/B.cs
    occurrence: 2
---
# body
'@
    $parsed = Invoke-IpePrivate -ScriptBlock { param($t) ConvertFrom-IpeFrontMatter -Text $t -Path 'demo.md' } -ArgumentList @($text)
    $data = $parsed.Data
    Assert-Equal @('id', 'status', 'note', 'count', 'negative', 'empty', 'find', 'keep', 'indented', 'edits') @($data.Keys)
    Assert-Equal '03-M4' $data['id']
    Assert-Equal "it's" $data['status']
    Assert-Equal 'say "hi" \ there' $data['note']
    Assert-True ($data['count'] -is [int] -and $data['count'] -eq 3) 'count is not the integer 3'
    Assert-True ($data['negative'] -is [int] -and $data['negative'] -eq -2) 'negative is not the integer -2'
    Assert-Equal '' $data['empty']
    Assert-Equal ('@"^[\x20-\x5D]{1,17}\z" and "quotes" and ''single''' + "`n`n" + 'second paragraph') $data['find']
    Assert-Equal "one line`n" $data['keep']
    Assert-Equal "    leading spaces kept`nback to two" $data['indented']
    $edits = @($data['edits'])
    Assert-Equal 2 $edits.Count
    Assert-Equal 'src/A.cs' $edits[0]['file']
    Assert-Equal 1 $edits[0]['expectedMatches']
    Assert-Equal 'a + b' $edits[0]['find']
    Assert-Equal '' $edits[0]['replace']
    Assert-Equal @('file', 'occurrence') @($edits[1].Keys)
    Assert-True ($edits[1]['occurrence'] -is [int] -and $edits[1]['occurrence'] -eq 2) 'occurrence is not the integer 2'
    Assert-Equal 27 $parsed.BodyLine
}

function Test-FrontMatterBadLinesNameTheLineNumber
{
    Import-IpeForTest
    $cases = @(
        @{ Text = "---`nid: a`n  stray: b`n---`n"; Like = '*line 3: unexpected indentation*' }
        @{ Text = "---`nid: a`nlist: [a, b]`n---`n"; Like = '*line 3: unsupported value*' }
        @{ Text = "---`nid: a`nnot a key`n---`n"; Like = '*line 3: expected ''key: value''*' }
        @{ Text = "---`nid: a`nid: b`n---`n"; Like = '*line 3: duplicate key ''id''*' }
        @{ Text = "---`nedits:`n  - file: a`n    more:`n      - x: 1`n---`n"; Like = '*line 5: nested sequences are not supported*' }
        @{ Text = "---`nid: `"open`n---`n"; Like = '*line 2: unterminated double-quoted value*' }
        @{ Text = "---`nid: a`n"; Like = '*never closed*' }
    )
    foreach ($case in $cases)
    {
        Assert-Throws { Invoke-IpePrivate -ScriptBlock { param($t) ConvertFrom-IpeFrontMatter -Text $t -Path 'bad.md' } -ArgumentList @($case.Text) } -ErrorId 'Ipe.FrontMatterInvalid' -MessageLike "bad.md: *$($case.Like)" | Out-Null
    }
}

function Test-FrontMatterMissingIsAnError
{
    Import-IpeForTest
    Assert-Throws { Invoke-IpePrivate -ScriptBlock { ConvertFrom-IpeFrontMatter -Text "# title`n`nprose`n" -Path 'plain.md' } } -ErrorId 'Ipe.FrontMatterMissing' -MessageLike 'plain.md: no front matter*' | Out-Null
}

function Test-TestFilterForOneAndTwoClasses
{
    Import-IpeForTest
    $filters = Invoke-IpePrivate -ScriptBlock {
        @(
            (New-IpeTestFilter -Kind tunit -Classes @('CalcTests'))
            (New-IpeTestFilter -Kind tunit -Classes @('CalcTests', 'MathTests'))
            (New-IpeTestFilter -Kind xunit -Classes @('CalcTests'))
            (New-IpeTestFilter -Kind xunit -Classes @('CalcTests', 'Contoso.MathTests'))
        )
    }
    Assert-Equal @('/*/*/CalcTests/*', '/*/*/(CalcTests|MathTests)/*', 'FullyQualifiedName~CalcTests', 'FullyQualifiedName~CalcTests|FullyQualifiedName~Contoso.MathTests') $filters
    Assert-Throws { Invoke-IpePrivate -ScriptBlock { New-IpeTestFilter -Kind tunit -Classes @('Calc*') } } -ErrorId 'Ipe.BadArguments' | Out-Null
    Assert-Throws { Invoke-IpePrivate -ScriptBlock { Resolve-IpeTestFilter -Kind tunit -Classes @('A') -Filter '/*/*/B/*' } } -ErrorId 'Ipe.BadArguments' | Out-Null
}

function Test-JoinTestFilterAndsProjectAndCommandFilters
{
    Import-IpeForTest
    $plain = @{ Name = 'Unit' }
    $filtered = @{ Name = 'Unit'; Filter = 'FullyQualifiedName!~Contoso.Slow.' }
    $join = { param($project, $filter) Join-IpeTestFilter -Project $project -Filter $filter }
    Assert-Equal $null (Invoke-IpePrivate -ScriptBlock $join -ArgumentList @($plain, $null))
    Assert-Equal 'FullyQualifiedName~CalcTests' (Invoke-IpePrivate -ScriptBlock $join -ArgumentList @($plain, 'FullyQualifiedName~CalcTests'))
    Assert-Equal 'FullyQualifiedName!~Contoso.Slow.' (Invoke-IpePrivate -ScriptBlock $join -ArgumentList @($filtered, $null))
    Assert-Equal '(FullyQualifiedName!~Contoso.Slow.)&(FullyQualifiedName~A|FullyQualifiedName~B)' (Invoke-IpePrivate -ScriptBlock $join -ArgumentList @($filtered, 'FullyQualifiedName~A|FullyQualifiedName~B'))
}

function Test-ProjectVerdictNamesTheProjectFilterOnZeroTests
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $log = Join-Path $dir 'test.log'
        Write-TestBytes -Path $log -Text "No test matches the given testcase filter ``x`` in C:\t\Unit.dll`r`n"
        $verdicts = Invoke-IpePrivate -ScriptBlock {
            param($log)
            $plain = @{ Name = 'Unit'; Kind = 'xunit'; NeedsSql = $false }
            $filtered = @{ Name = 'Unit'; Kind = 'xunit'; NeedsSql = $false; Filter = 'FullyQualifiedName!~Contoso.Slow.' }
            $noMatch = [pscustomobject]@{ ExitCode = 0; TimedOut = $false; LogPath = $log; Summary = [pscustomobject]@{ Found = $false; Total = 0; Failed = 0; Skipped = 0; ZeroTests = $false } }
            $empty = [pscustomobject]@{ ExitCode = 0; TimedOut = $false; LogPath = $log; Summary = [pscustomobject]@{ Found = $true; Total = 0; Failed = 0; Skipped = 0; ZeroTests = $false } }
            @(
                (Get-IpeProjectVerdict -Project $filtered -Run $noMatch)
                (Get-IpeProjectVerdict -Project $plain -Run $noMatch)
                (Get-IpeProjectVerdict -Project $filtered -Run $empty)
                (Get-IpeProjectVerdict -Project $filtered -Run $noMatch -AllowEmpty $true)
            )
        } -ArgumentList @($log)
        $note = "zero tests ran; project 'Unit' Filter 'FullyQualifiedName!~Contoso.Slow.' may have excluded the requested tests"
        Assert-Equal @($false, $note) @($verdicts[0].Passed, $verdicts[0].Reason)
        Assert-Equal @($false, 'no test summary in the log (exit 0)') @($verdicts[1].Passed, $verdicts[1].Reason)
        Assert-Equal @($false, $note) @($verdicts[2].Passed, $verdicts[2].Reason)
        Assert-Equal @($true, 'zero tests (AllowEmpty)') @($verdicts[3].Passed, $verdicts[3].Reason)
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-MutationsRefuseADirtySourceTree
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        $state = New-RunnerState -TestAction (Get-RedWhenMutated)
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Calc.cs') -Text "class Calc { }`r`n"
        Assert-Throws { Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ConfigPath $fixture.Config } -ErrorId 'Ipe.DirtyTree' -MessageLike '*src/Calc.cs*' | Out-Null
        Assert-Equal 0 $state.Builds.Count
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsRecordWithoutFrontMatterIsAnErrorNamingIt
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        [void](New-RunnerState)
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        Write-TestBytes -Path (Join-Path $fixture.Records 'plain.md') -Text "# prose only`r`n"
        Assert-Throws { Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ValidateOnly -ConfigPath $fixture.Config } -ErrorId 'Ipe.FrontMatterMissing' -MessageLike '*plain.md: no front matter*' | Out-Null
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsValidateOnlyChecksCountsWithoutTouchingFiles
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        $state = New-RunnerState
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm2' -FrontMatter (Get-CalcRecord -Id 'm2' -ExpectedMatches 2))
        $before = Get-CalcBytes $fixture
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ValidateOnly -ListAll -ConfigPath $fixture.Config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal "records: 2 parsed in $($fixture.Records), 2 selected (2 active, 0 control, 0 stale)" $result.Report[0]
        Assert-Contains $result.Report 'ok   m1: src/Calc.cs matches 1 (expected 1)'
        Assert-Contains $result.Report 'FAIL m2: src/Calc.cs matches 1, expected 2'
        Assert-Contains $result.Report 'validate: FAIL'
        Assert-Equal $before (Get-CalcBytes $fixture)
        Assert-Equal 0 $state.Builds.Count
        $only = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ValidateOnly -ListAll -Only @('M1') -ConfigPath $fixture.Config
        Assert-Equal 0 $only.ExitCode
        Assert-Contains $only.Report 'validate: pass'
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsMatchCountMismatchIsApplyFailedAndLeavesBytes
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        $state = New-RunnerState -TestAction (Get-RedWhenMutated)
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord -ExpectedMatches 2))
        $before = Get-CalcBytes $fixture
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ConfigPath $fixture.Config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 'apply-failed' $result.Results[0].Verdict
        Assert-Contains $result.Results[0].Detail 'expected 2 match(es), found 1'
        Assert-Equal $before (Get-CalcBytes $fixture)
        Assert-Equal 0 $state.Builds.Count
        Assert-Equal 0 $state.Tests.Count
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsBuildFailureIsBuildFailedNotRed
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        $state = New-RunnerState -TestAction (Get-RedWhenMutated) -BuildAction { param($Root, $Target) 1 }
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        $before = Get-CalcBytes $fixture
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -NoFinalRebuild -ConfigPath $fixture.Config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 'build-failed' $result.Results[0].Verdict
        Assert-Equal 0 $state.Tests.Count
        Assert-Equal $before (Get-CalcBytes $fixture)
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsFailingTestsAreRedAndRestored
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        $state = New-RunnerState -TestAction (Get-RedWhenMutated)
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        $before = Get-CalcBytes $fixture
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ConfigPath $fixture.Config
        Assert-Equal 0 $result.ExitCode
        $only = $result.Results[0]
        Assert-Equal @('m1', 'red', 'red', $true, 1, 3) @($only.Id, $only.Verdict, $only.Expected, $only.AsExpected, $only.Failed, $only.Total)
        Assert-Equal $before (Get-CalcBytes $fixture)
        Assert-Equal $(if ($IsWindows) { "$($fixture.Letter):\" } else { $fixture.Repo }) $state.Tests[0].Root
        Assert-Equal '/*/*/CalcTests/*' $state.Tests[0].Filter
        Assert-Equal '30s' $state.Tests[0].InnerTimeout
        Assert-Equal 90 $state.Tests[0].TimeoutSeconds
        Assert-Equal $true $state.Tests[0].NoBuild
        Assert-Equal @('tests\Contoso.Tests\Contoso.Tests.csproj', 'tests\Contoso.Tests\Contoso.Tests.csproj') @($state.Builds | ForEach-Object { $_.Target })
        Assert-Contains $result.Report 'final rebuild: pass (Unit)'
        Assert-Contains $result.Report 'tree: clean (src, tests)'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo '.ipe-logs\mutation-journal.json'))) 'the journal was left behind'
        Assert-True (-not ((Get-TestSubstLines) -join "`n").Contains("$($fixture.Letter):\")) 'the drive is still mapped'
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Add-ScriptChecks
{
    # Commits eng\check.ps1 (records its -Filter in the ignored eng\filter.txt and exits 1 while src\Calc.cs no
    # longer adds), eng\pass.ps1 (always exits 0) and eng\hang.ps1 (sleeps 60 s).
    param([Parameter(Mandatory)][hashtable]$Fixture)

    $check = @'
param([string]$Filter)
[System.IO.File]::WriteAllText((Join-Path $PSScriptRoot 'filter.txt'), $Filter)
$text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\src\Calc.cs'))
if ($text.Contains('a + b'))
{
    exit 0
}

'check: Calc no longer adds'
exit 1
'@
    Write-TestBytes -Path (Join-Path $Fixture.Repo 'eng\check.ps1') -Text $check
    Write-TestBytes -Path (Join-Path $Fixture.Repo 'eng\pass.ps1') -Text "param([string]`$Filter)`r`nexit 0`r`n"
    Write-TestBytes -Path (Join-Path $Fixture.Repo 'eng\hang.ps1') -Text "param([string]`$Filter)`r`nStart-Sleep -Seconds 60`r`nexit 0`r`n"
    Write-TestBytes -Path (Join-Path $Fixture.Repo '.gitignore') -Text "eng/filter.txt`n.ipe-logs/`n"
    New-TempCommit -Repo $Fixture.Repo -Message 'script checks'
}

function Get-ScriptRecord
{
    param([string]$Id = 'm1', [string]$Script = 'eng/check.ps1')

    return @"
id: $Id
status: active
script: $Script
filter: 'Calc adds'
file: src/Calc.cs
expectedMatches: 1
find: |-
  a + b
replace: |-
  a - b
"@
}

function Test-MutationsScriptRecordIsRedAndRestored
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        $state = New-RunnerState -TestAction (Get-RedWhenMutated)
        Add-ScriptChecks $fixture
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-ScriptRecord))
        $before = Get-CalcBytes $fixture
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ConfigPath $fixture.Config
        Assert-Equal 0 $result.ExitCode
        $only = $result.Results[0]
        Assert-Equal @('m1', 'eng/check.ps1', 'red', 'red', $true, 0, 0, 'exit 1') @($only.Id, $only.Project, $only.Verdict, $only.Expected, $only.AsExpected, $only.Failed, $only.Total, $only.Detail)
        Assert-Equal $before (Get-CalcBytes $fixture)
        Assert-Equal 'Calc adds' ([System.IO.File]::ReadAllText((Join-Path $fixture.Repo 'eng\filter.txt')))
        Assert-Equal 0 $state.Builds.Count
        Assert-Equal 0 $state.Tests.Count
        Assert-Equal (Join-Path $fixture.Repo '.ipe-logs\mutations-m1-script.log') $only.LogPath
        Assert-True ([System.IO.File]::ReadAllText($only.LogPath).Contains('check: Calc no longer adds')) 'the script output is not in its log'
        Assert-Contains $result.Report 'tree: clean (src, tests)'
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsScriptRecordThatExitsZeroSurvives
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        [void](New-RunnerState)
        Add-ScriptChecks $fixture
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-ScriptRecord -Script 'eng/pass.ps1'))
        $before = Get-CalcBytes $fixture
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -NoFinalRebuild -ConfigPath $fixture.Config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal @('survived', $false) @($result.Results[0].Verdict, $result.Results[0].AsExpected)
        Assert-Equal $before (Get-CalcBytes $fixture)
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsScriptRecordHangIsKilled
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        [void](New-RunnerState)
        Add-ScriptChecks $fixture
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-ScriptRecord -Script 'eng/hang.ps1'))
        $before = Get-CalcBytes $fixture
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -HangSeconds 1 -NoFinalRebuild -ConfigPath $fixture.Config
        $watch.Stop()
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 'hang-killed' $result.Results[0].Verdict
        Assert-True ($result.Results[0].Detail -like 'no result within 1 s*') "unexpected detail: $($result.Results[0].Detail)"
        Assert-True ($watch.Elapsed.TotalSeconds -lt 30) "the run took $($watch.Elapsed.TotalSeconds) s"
        Assert-Equal $before (Get-CalcBytes $fixture)
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsScriptRecordValidation
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        [void](New-RunnerState)
        Add-ScriptChecks $fixture
        $edit = "file: src/Calc.cs`nexpectedMatches: 1`nfind: |-`n  a + b`nreplace: |-`n  a - b"
        $cases = @(
            @{ Head = "script: eng/check.ps1`nproject: Unit"; Like = "*m1.md: use either 'project' or 'script', not both" }
            @{ Head = ''; Like = "*m1.md: 'project' must name a configured test project, or 'script' a repo-relative .ps1" }
            @{ Head = "script: 'C:/eng/check.ps1'"; Like = "*m1.md: 'script' must be a .ps1 path relative to the tree root*" }
            @{ Head = "script: '../eng/check.ps1'"; Like = "*m1.md: 'script' must be a .ps1 path relative to the tree root*" }
            @{ Head = 'script: eng/check.txt'; Like = "*m1.md: 'script' must be a .ps1 path relative to the tree root*" }
            @{ Head = 'script: eng/none.ps1'; Like = '*m1.md: script not found: eng/none.ps1' }
        )
        foreach ($case in $cases)
        {
            $frontMatter = (@('id: m1', 'status: active', $case.Head, $edit) | Where-Object { $_ }) -join "`n"
            [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter $frontMatter)
            Assert-Throws { Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ValidateOnly -ConfigPath $fixture.Config } -ErrorId 'Ipe.RecordInvalid' -MessageLike $case.Like | Out-Null
        }

        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-ScriptRecord))
        $valid = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ValidateOnly -ConfigPath $fixture.Config
        Assert-Equal 0 $valid.ExitCode
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsSurvivorFailsTheRunAndAControlPasses
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        [void](New-RunnerState)
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'c1' -FrontMatter (Get-CalcRecord -Id 'c1' -Status 'control' -Replace 'b + a'))
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -NoFinalRebuild -ConfigPath $fixture.Config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal @('c1', 'm1') @($result.Results | ForEach-Object { $_.Id })
        Assert-Equal @('survived', 'survived') @($result.Results | ForEach-Object { $_.Verdict })
        Assert-Equal @($true, $false) @($result.Results | ForEach-Object { $_.AsExpected })
        Assert-Contains $result.Report 'mutations: FAIL (1 as expected, 1 not)'
        $control = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -Only @('c1') -NoFinalRebuild -ConfigPath $fixture.Config
        Assert-Equal 0 $control.ExitCode
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsSeamThatThrowsStillRestoresBytes
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        [void](New-RunnerState -TestAction { param($Root, $Project, $Filter) throw 'test host crashed' })
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        $before = Get-CalcBytes $fixture
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -NoFinalRebuild -ConfigPath $fixture.Config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 'error' $result.Results[0].Verdict
        Assert-Equal 'test host crashed' $result.Results[0].Detail
        Assert-Equal $before (Get-CalcBytes $fixture)
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo '.ipe-logs\mutation-journal.json'))) 'the journal was left behind'
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsRemnantFailsTheRun
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        [void](New-RunnerState -TestAction (Get-RedWhenMutated) -BuildAction {
                param($Root, $Target)
                [System.IO.File]::WriteAllText((Join-Path $Root 'src\Extra.cs'), "class Extra { }`r`n")
                0
            })
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -NoFinalRebuild -ConfigPath $fixture.Config
        Assert-Equal 'red' $result.Results[0].Verdict
        Assert-Equal 1 $result.ExitCode
        Assert-Equal @('src/Extra.cs') $result.Remnants
        Assert-Contains $result.Report 'tree: FAIL, left changed: src/Extra.cs'
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsRestoreAJournalLeftByAnInterruptedRun
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        [void](New-RunnerState -TestAction (Get-RedWhenMutated))
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        $before = Get-CalcBytes $fixture
        $journal = Join-Path $fixture.Repo '.ipe-logs\mutation-journal.json'
        Invoke-IpePrivate -ScriptBlock { param($path, $bytes) Write-IpeMutationJournal -Path $path -Id 'm0' -Originals ([ordered]@{ 'src/Calc.cs' = $bytes }) } -ArgumentList @($journal, $before)
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Calc.cs') -Text "class Calc { int Add(int a, int b) => 0; }`r`n"
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -NoFinalRebuild -ConfigPath $fixture.Config
        Assert-Equal 'restored 1 file(s) left mutated by an interrupted run of m0: src/Calc.cs' $result.Report[0]
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'red' $result.Results[0].Verdict
        Assert-Equal $before (Get-CalcBytes $fixture)
        Assert-True (-not (Test-Path -LiteralPath $journal)) 'the journal was left behind'

        Invoke-IpePrivate -ScriptBlock { param($path, $bytes) Write-IpeMutationJournal -Path $path -Id 'm0' -Originals ([ordered]@{ 'src/Calc.cs' = $bytes }) } -ArgumentList @($journal, $before)
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Calc.cs') -Text "mutated`r`n"
        $restore = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -RestoreOnly -ConfigPath $fixture.Config
        Assert-Equal 0 $restore.ExitCode
        Assert-Equal $before (Get-CalcBytes $fixture)
        $nothing = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -RestoreOnly -ConfigPath $fixture.Config
        Assert-Equal @('restore: nothing to restore') $nothing.Report
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsAppendVerdictsKeepsCrlfAndBom
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        [void](New-RunnerState -TestAction (Get-RedWhenMutated))
        $record = Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord) -Bom
        $original = [System.IO.File]::ReadAllBytes($record)
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -AppendVerdicts -NoFinalRebuild -ConfigPath $fixture.Config
        Assert-Equal 0 $result.ExitCode
        $short = (Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', '--short', 'HEAD')).Trim()
        $date = [System.DateTime]::Now.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
        $line = "- Verified $date at ${short}: red, 1 failed of 3 (Unit, filter /*/*/CalcTests/*); restored.`r`n"
        $expected = [byte[]]($original + [System.Text.UTF8Encoding]::new($false).GetBytes($line))
        Assert-Equal $expected ([System.IO.File]::ReadAllBytes($record))
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsSkipAStaleRecordWithItsReason
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        $state = New-RunnerState
        $stale = @'
id: s1
status: stale
staleReason: the mutated logic was removed
project: Unit
file: src/Gone.cs
expectedMatches: 1
find: |-
  x
replace: ''
'@
        [void](Write-MutationRecord -Directory $fixture.Records -Name 's1' -FrontMatter $stale)
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ConfigPath $fixture.Config
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'stale' $result.Results[0].Verdict
        Assert-Contains $result.Report '  the mutated logic was removed'
        Assert-Equal 0 $state.Builds.Count
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Get-FullCheckAction
{
    param([hashtable]$Overrides = @{})

    $defaults = @{ Alpha = @{ Total = 5 }; Beta = @{ Total = 3 }; Gamma = @{ Total = 0; ZeroTests = $true; ExitCode = 8 } }
    foreach ($key in $Overrides.Keys)
    {
        $defaults[$key] = $Overrides[$key]
    }

    return { param($Root, $Project, $Filter) $defaults[$Project.Name] }.GetNewClosure()
}

function Invoke-TestFullCheck
{
    param([hashtable]$Fixture)

    return Use-TestEnvironment -Variables @{ IPE_SELFTEST_SQL = $null; IPE_CONFIG = $null } -ScriptBlock {
        Invoke-FullCheck -Worktree $Fixture.Repo -Base HEAD -ConfigPath $Fixture.Config
    }
}

function Test-FullCheckPassesAndWritesSummaryAndRecord
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck
        $state = New-RunnerState -TestAction (Get-FullCheckAction)
        $head = (Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', 'HEAD')).Trim()
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 0 $result.ExitCode
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary "head: $head"
        Assert-Contains $summary 'warnings: pass'
        Assert-Contains $summary 'project Alpha (xunit): passed 5, failed 0, skipped 0, total 5, exit 0, 0.2 s - pass'
        Assert-Contains $summary 'project Beta (tunit): passed 3, failed 0, skipped 0, total 3, exit 0, 0.2 s - pass'
        Assert-Contains $summary 'project Gamma (tunit): passed 0, failed 0, skipped 0, total 0, exit 8, 0.2 s - zero tests (AllowEmpty)'
        Assert-Contains $summary 'format: nothing to format'
        Assert-Contains $summary 'line endings: pass'
        Assert-Contains $summary 'leaked databases: 0 (listed only)'
        Assert-Equal 'overall: pass' $summary[-1]

        $record = Get-Content -LiteralPath $result.RecordPath -Raw | ConvertFrom-Json
        Assert-Equal @('result', 'head', 'tree', 'dirtyPaths', 'summaryPath', 'finished') @($record.PSObject.Properties.Name)
        Assert-Equal 'pass' $record.result
        Assert-Equal $head $record.head
        Assert-Equal $fixture.Repo $record.tree
        Assert-Equal 0 @($record.dirtyPaths).Count
        Assert-Equal $result.SummaryPath $record.summaryPath
        Assert-True ([System.DateTimeOffset]::Parse($record.finished, [System.Globalization.CultureInfo]::InvariantCulture) -le [System.DateTimeOffset]::UtcNow) 'finished is not a past timestamp'
        Assert-Equal (Get-Content -LiteralPath $result.RecordPath -Raw) (Get-Content -LiteralPath (Join-Path $fixture.Repo '.ipe-logs\last-full-check.json') -Raw)

        Assert-Equal 1 $state.Builds.Count
        Assert-Equal @('src\Contoso.sln', $true, (Join-Path $fixture.Repo '.ipe-logs\full-check-build.log')) @($state.Builds[0].Target, $state.Builds[0].NoIncremental, $state.Builds[0].FileLogPath)
        Assert-Equal @('Alpha', 'Beta', 'Gamma') @($state.Tests | ForEach-Object { $_.Project })
        Assert-Equal @($true, $true, $true) @($state.Tests | ForEach-Object { $_.NoBuild })
        Assert-Equal @($true, $true, $true) @($state.Tests | ForEach-Object { $_.SqlSet })
        Assert-Equal $head (Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', 'HEAD')).Trim()
        Assert-True (-not ((Get-TestSubstLines) -join "`n").Contains("$($fixture.Letter):\")) 'the drive is still mapped'
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FullCheckFailsOnSkippedTestsInASqlProject
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck
        [void](New-RunnerState -TestAction (Get-FullCheckAction -Overrides @{ Beta = @{ Total = 3; Skipped = 1 } }))
        Write-TestBytes -Path (Join-Path $fixture.Repo 'docs\notes.md') -Text "notes`n"
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 1 $result.ExitCode
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary 'project Beta (tunit): passed 2, failed 0, skipped 1, total 3, exit 0, 0.2 s - FAIL (1 skipped in a project that needs SQL)'
        Assert-Equal 'overall: FAIL (project Beta)' $summary[-1]
        $record = Get-Content -LiteralPath $result.RecordPath -Raw | ConvertFrom-Json
        Assert-Equal 'fail' $record.result
        Assert-Equal @('docs/notes.md') @($record.dirtyPaths)
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FullCheckAllowEmptyAppliesOnlyToItsProject
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck
        [void](New-RunnerState -TestAction (Get-FullCheckAction -Overrides @{ Alpha = @{ Total = 0; ZeroTests = $true } }))
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 1 $result.ExitCode
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary 'project Alpha (xunit): passed 0, failed 0, skipped 0, total 0, exit 0, 0.2 s - FAIL (zero tests ran)'
        Assert-Contains $summary 'project Gamma (tunit): passed 0, failed 0, skipped 0, total 0, exit 8, 0.2 s - zero tests (AllowEmpty)'
        Assert-Equal 'overall: FAIL (project Alpha)' $summary[-1]
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FullCheckFailsWhenTheWarningsScriptFails
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck
        [void](New-RunnerState -TestAction (Get-FullCheckAction))
        Write-TestBytes -Path (Join-Path $fixture.Repo 'eng\exit.txt') -Text '1'
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 1 $result.ExitCode
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary 'warnings: FAIL (exit 1)'
        Assert-Contains $summary '  fake warnings: compared'
        Assert-Equal 'overall: FAIL (warnings)' $summary[-1]
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FullCheckFailsWhenTheWarningsScriptIsMissing
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck
        $state = New-RunnerState -TestAction (Get-FullCheckAction)
        Remove-Item -LiteralPath (Join-Path $fixture.Repo 'eng\check-warnings.ps1')
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 1 $result.ExitCode
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary "warnings: FAIL (script missing: $(Join-Path $fixture.Repo 'eng\check-warnings.ps1'))"
        Assert-Equal 3 $state.Tests.Count
        Assert-Equal 'overall: FAIL (warnings)' $summary[-1]
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FullCheckRunsExtraChecksAndFailsOnTheirExit
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck -ConfigOverrides @{ ExtraChecks = "@(@{ Name = 'hygiene'; Script = 'eng\extra.ps1' })" }
        $extra = @'
param([string]$Base, [string]$RepoRoot)
"extra base: $Base"
exit ([int](Get-Content -LiteralPath (Join-Path $PSScriptRoot 'extra-exit.txt')))
'@
        Write-TestBytes -Path (Join-Path $fixture.Repo 'eng\extra.ps1') -Text $extra
        Write-TestBytes -Path (Join-Path $fixture.Repo 'eng\extra-exit.txt') -Text '0'
        New-TempCommit -Repo $fixture.Repo -Message 'extra check'
        [void](New-RunnerState -TestAction (Get-FullCheckAction))
        $head = (Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', 'HEAD')).Trim()
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 0 $result.ExitCode
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary 'extra check hygiene: pass'
        Assert-Contains $summary "  extra base: $head"
        Assert-Equal 'overall: pass' $summary[-1]

        Write-TestBytes -Path (Join-Path $fixture.Repo 'eng\extra-exit.txt') -Text '1'
        New-TempCommit -Repo $fixture.Repo -Message 'extra check fails'
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 1 $result.ExitCode
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary 'extra check hygiene: FAIL (exit 1)'
        Assert-Equal 'overall: FAIL (extra check hygiene)' $summary[-1]
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FullCheckFailsWhenAnExtraCheckScriptIsMissing
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck -ConfigOverrides @{ ExtraChecks = "@(@{ Name = 'hygiene'; Script = 'eng\missing.ps1' })" }
        $state = New-RunnerState -TestAction (Get-FullCheckAction)
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 1 $result.ExitCode
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary "extra check hygiene: FAIL (script missing: $(Join-Path $fixture.Repo 'eng\missing.ps1'))"
        Assert-Equal 3 $state.Tests.Count
        Assert-Equal 'overall: FAIL (extra check hygiene)' $summary[-1]
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FullCheckFailsWhenAnExtraCheckTimesOut
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck -ConfigOverrides @{ ExtraChecks = "@(@{ Name = 'slow'; Script = 'eng\slow.ps1'; TimeoutSeconds = 1 })" }
        Write-TestBytes -Path (Join-Path $fixture.Repo 'eng\slow.ps1') -Text "param([string]`$Base, [string]`$RepoRoot)`nStart-Sleep -Seconds 60`n"
        New-TempCommit -Repo $fixture.Repo -Message 'slow check'
        [void](New-RunnerState -TestAction (Get-FullCheckAction))
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Invoke-TestFullCheck $fixture
        $watch.Stop()
        Assert-Equal 1 $result.ExitCode
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary 'extra check slow: FAIL (timed out after 1 s)'
        Assert-Equal 'overall: FAIL (extra check slow)' $summary[-1]
        Assert-True ($watch.Elapsed.TotalSeconds -lt 30) "the full check took $($watch.Elapsed.TotalSeconds) s, so the 60 s script was not killed at its 1 s timeout"
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FullCheckFailsOnAFormatFailure
{
    Import-IpeForTest
    Install-RunnerSeams
    & (Get-Module ipe) {
        function script:Invoke-Format
        {
            param([string]$Worktree, [string]$Base, [string[]]$Paths, [string]$Drive, [string]$Tag, [string]$ConfigPath)

            return [pscustomobject]@{ ExitCode = 1; Report = [string[]]@('format whitespace: FAIL (1 change(s))', '  src/Calc.cs:3 WHITESPACE Fix whitespace', 'format: FAIL') }
        }
    }
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck
        [void](New-RunnerState -TestAction (Get-FullCheckAction))
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 1 $result.ExitCode
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary 'format: FAIL'
        Assert-Contains $summary '  src/Calc.cs:3 WHITESPACE Fix whitespace'
        Assert-Equal 'overall: FAIL (format)' $summary[-1]
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FullCheckBuildErrorStopsBeforeTests
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck
        $state = New-RunnerState -TestAction (Get-FullCheckAction) -BuildAction { param($Root, $Target) 1 }
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 0 $state.Tests.Count
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary 'project Alpha (xunit): not run'
        Assert-Contains $summary 'warnings: not run'
        Assert-Equal 'overall: FAIL (build)' $summary[-1]
        Assert-Equal 'fail' (Get-Content -LiteralPath $result.RecordPath -Raw | ConvertFrom-Json).result
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-PlaywrightUsesThePowerShellContractAndConfiguredProcessSeam
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    $configDir = New-TempDir
    try
    {
        $scriptPath = Join-Path $root 'Run-WebE2E.ps1'
        Write-TestBytes -Path $scriptPath -Text "param([string]`$Filter)`n"
        $config = New-TestConfig -Directory $configDir -Overrides @{ UseSubst = '$false' }
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new() }
        $result = Invoke-Playwright -Worktree $root -Script $scriptPath -Filter 'smoke' -WorkingDirectory $root -TimeoutSeconds 17 -Tag 'pw' -ConfigPath $config
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 1 $global:IpeProcessTest.Calls.Count
        Assert-Equal $script:PwshPath $global:IpeProcessTest.Calls[0].FilePath
        Assert-Equal @('-NoProfile', '-File', $scriptPath, '-Filter', 'smoke') $global:IpeProcessTest.Calls[0].Arguments
        Assert-Equal 17 $global:IpeProcessTest.Calls[0].TimeoutSeconds
        Assert-Equal (Join-Path $root '.ipe-logs\pw-playwright.log') $global:IpeProcessTest.Calls[0].LogPath
        Assert-Contains ($result.Report -join "`n") "playwright $scriptPath filter 'smoke'"
        Assert-Contains $result.Report "log: $(Join-Path $root '.ipe-logs\pw-playwright.log')"
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
        Remove-TempDir $configDir
    }
}

function Test-PlaywrightReportsFailureAndExitCodeOneOnANonZeroExit
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    $configDir = New-TempDir
    try
    {
        $scriptPath = Join-Path $root 'Run-WebE2E.ps1'
        Write-TestBytes -Path $scriptPath -Text "param([string]`$Filter)`n"
        $config = New-TestConfig -Directory $configDir -Overrides @{ UseSubst = '$false' }
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new(); ExitCode = 3 }
        $result = Invoke-Playwright -Worktree $root -Script $scriptPath -Filter 'smoke' -WorkingDirectory $root -TimeoutSeconds 17 -Tag 'pw' -ConfigPath $config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 3 $result.Process.ExitCode
        Assert-Equal $false $result.Process.TimedOut
        Assert-Contains ($result.Report -join "`n") "playwright $scriptPath filter 'smoke' in ${root}: FAIL (exit 3)"
        Assert-Contains $result.Report "log: $(Join-Path $root '.ipe-logs\pw-playwright.log')"
        Assert-Contains $result.Report 'playwright: FAIL (exit 3)'
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
        Remove-TempDir $configDir
    }
}

function Test-PlaywrightReportsFailureAndExitCodeOneOnATimeout
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    $configDir = New-TempDir
    try
    {
        $scriptPath = Join-Path $root 'Run-WebE2E.ps1'
        Write-TestBytes -Path $scriptPath -Text "param([string]`$Filter)`n"
        $config = New-TestConfig -Directory $configDir -Overrides @{ UseSubst = '$false' }
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new(); TimedOut = $true }
        $result = Invoke-Playwright -Worktree $root -Script $scriptPath -Filter 'smoke' -WorkingDirectory $root -TimeoutSeconds 17 -Tag 'pw' -ConfigPath $config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal $true $result.Process.TimedOut
        Assert-Contains ($result.Report -join "`n") "playwright $scriptPath filter 'smoke' in ${root}: FAIL (timed out after 17 s)"
        Assert-Contains $result.Report "log: $(Join-Path $root '.ipe-logs\pw-playwright.log')"
        Assert-Contains $result.Report 'playwright: FAIL (timed out after 17 s)'
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
        Remove-TempDir $configDir
    }
}

function Test-FocusedFailsOnSkippedSqlTestsUnlessAllowed
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck
        $state = New-RunnerState -TestAction (Get-FullCheckAction -Overrides @{ Beta = @{ Total = 3; Skipped = 1 } })
        Use-TestEnvironment -Variables @{ IPE_SELFTEST_SQL = $null; IPE_CONFIG = $null } -ScriptBlock {
            $failed = Invoke-Focused -Worktree $fixture.Repo -Project beta -Classes @('A', 'B') -ConfigPath $fixture.Config
            Assert-Equal 1 $failed.ExitCode
            Assert-Equal 'focused: FAIL (1 skipped in a project that needs SQL)' $failed.Report[-1]
            Assert-Contains $failed.Report[0] 'focused Beta (tunit) filter /*/*/(A|B)/*: total 3, passed 2, failed 0, skipped 1, exit 0'
            $allowed = Invoke-Focused -Worktree $fixture.Repo -Project Beta -Classes @('A', 'B') -AllowSkip -ConfigPath $fixture.Config
            Assert-Equal 0 $allowed.ExitCode
        }

        Assert-Equal @('/*/*/(A|B)/*', '/*/*/(A|B)/*') @($state.Tests | ForEach-Object { $_.Filter })
        Assert-Equal @($true, $true) @($state.Tests | ForEach-Object { $_.SqlSet })
        Assert-Equal @('tests\Beta\Beta.csproj', 'tests\Beta\Beta.csproj') @($state.Builds | ForEach-Object { $_.Target })
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-RepeatTestsCapsThreadsAndListsTheSlowest
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck
        $state = New-RunnerState -TestAction {
            param($Root, $Project, $Filter)
            if ($global:IpeRunnerTest.Tests.Count -eq 1)
            {
                return @{ Total = 2; Trx = @(@{ Name = 'A'; Seconds = 0.5 }, @{ Name = 'B'; Seconds = 1.5 }) }
            }

            return @{ Total = 3; Failed = 1; FailedNames = @('C'); Trx = @(@{ Name = 'A'; Seconds = 2 }, @{ Name = 'B'; Seconds = 0.1 }, @{ Name = 'C'; Seconds = 0.3 }) }
        }
        $result = Use-TestEnvironment -Variables @{ IPE_CONFIG = $null } -ScriptBlock {
            Repeat-Tests -Worktree $fixture.Repo -Project Alpha -Runs 2 -MaxThreads 12 -MinThreads 4 -Slowest 2 -ConfigPath $fixture.Config
        }
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 1 $state.Builds.Count
        Assert-Equal @('C', '4') @($state.Tests[0].Environment['DOTNET_ThreadPool_ForceMaxWorkerThreads'], $state.Tests[0].Environment['DOTNET_ThreadPool_ForceMinWorkerThreads'])
        Assert-Contains $result.Report 'run 1/2 exit 0 wall 0.2s total 2 failed 0 skipped 0'
        Assert-Contains $result.Report 'run 2/2 exit 2 wall 0.2s total 3 failed 1 skipped 0 [C]'
        Assert-Equal @('slowest: 2.000 s  A (run 2)', 'slowest: 1.500 s  B (run 1)') @($result.Report | Where-Object { $_.StartsWith('slowest:') })
        Assert-Equal 'repeat: FAIL (1 of 2 runs failed)' $result.Report[-1]
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FullCheckAppliesTheProjectFilterInVstestMode
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck -ConfigOverrides @{ Toolchain = Get-VstestToolchainLiteral; TestProjects = Get-FilteredProjectsLiteral }
        $state = New-RunnerState -TestAction (Get-FullCheckAction)
        $result = Invoke-TestFullCheck $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @('Alpha', 'Beta') @($state.Tests | ForEach-Object { $_.Project })
        Assert-Equal (Get-SlowExclusionFilter) $state.Tests[0].Filter
        Assert-True ([string]::IsNullOrEmpty($state.Tests[1].Filter)) "Beta ran with filter '$($state.Tests[1].Filter)'"
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        $alpha = [array]::IndexOf($summary, 'project Alpha (xunit): passed 5, failed 0, skipped 0, total 5, exit 0, 0.2 s - pass')
        Assert-True ($alpha -ge 0) 'the Alpha project line is missing'
        Assert-Equal "  filter: $(Get-SlowExclusionFilter)" $summary[$alpha + 1]
        Assert-Equal 1 @($summary | Where-Object { $_ -like '  filter: *' }).Count
        Assert-Contains $summary 'project Beta (xunit): passed 3, failed 0, skipped 0, total 3, exit 0, 0.2 s - pass'
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FocusedAndRepeatAndTheProjectFilterWithTheCommandFilter
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck -ConfigOverrides @{ Toolchain = Get-VstestToolchainLiteral; TestProjects = Get-FilteredProjectsLiteral }
        $state = New-RunnerState -TestAction (Get-FullCheckAction)
        $slow = Get-SlowExclusionFilter
        Use-TestEnvironment -Variables @{ IPE_SELFTEST_SQL = $null; IPE_CONFIG = $null } -ScriptBlock {
            $focused = Invoke-Focused -Worktree $fixture.Repo -Project Alpha -Filter 'FullyQualifiedName~CalcTests' -ConfigPath $fixture.Config
            Assert-Equal 0 $focused.ExitCode
            Assert-Equal "($slow)&(FullyQualifiedName~CalcTests)" $focused.Filter
            Assert-Contains $focused.Report[0] "focused Alpha (xunit) filter ($slow)&(FullyQualifiedName~CalcTests): total 5"
            [void](Invoke-Focused -Worktree $fixture.Repo -Project Alpha -Classes @('CalcTests', 'MathTests') -ConfigPath $fixture.Config)
            [void](Invoke-Focused -Worktree $fixture.Repo -Project Alpha -ConfigPath $fixture.Config)
            [void](Invoke-Focused -Worktree $fixture.Repo -Project Beta -Filter 'FullyQualifiedName~CalcTests' -ConfigPath $fixture.Config)
            $repeat = Repeat-Tests -Worktree $fixture.Repo -Project Alpha -Runs 2 -Filter 'FullyQualifiedName~CalcTests' -ConfigPath $fixture.Config
            Assert-Equal 0 $repeat.ExitCode
            Assert-Contains $repeat.Report "repeat Alpha (xunit) filter ($slow)&(FullyQualifiedName~CalcTests): 2 run(s)"
        }

        Assert-Equal @(
            "($slow)&(FullyQualifiedName~CalcTests)"
            "($slow)&(FullyQualifiedName~CalcTests|FullyQualifiedName~MathTests)"
            $slow
            'FullyQualifiedName~CalcTests'
            "($slow)&(FullyQualifiedName~CalcTests)"
            "($slow)&(FullyQualifiedName~CalcTests)"
        ) @($state.Tests | ForEach-Object { $_.Filter })
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FocusedZeroTestsNamesTheProjectFilter
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck -ConfigOverrides @{ Toolchain = Get-VstestToolchainLiteral; TestProjects = Get-FilteredProjectsLiteral }
        [void](New-RunnerState -TestAction (Get-FullCheckAction -Overrides @{ Alpha = @{ Total = 0; ZeroTests = $true } }))
        $result = Use-TestEnvironment -Variables @{ IPE_SELFTEST_SQL = $null; IPE_CONFIG = $null } -ScriptBlock {
            Invoke-Focused -Worktree $fixture.Repo -Project Alpha -Filter 'FullyQualifiedName~Missing' -ConfigPath $fixture.Config
        }
        Assert-Equal 1 $result.ExitCode
        Assert-Equal "focused: FAIL (zero tests ran; project 'Alpha' Filter '$(Get-SlowExclusionFilter)' may have excluded the requested tests)" $result.Report[-1]
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-FocusedPassesTheCombinedFilterToVstestAsOneArgument
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    $configDir = New-TempDir
    try
    {
        $configPath = New-TestConfig -Directory $configDir -FileName 'classic.psd1' -Overrides @{
            UseSubst = '$false'
            Toolchain = Get-VstestToolchainLiteral
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Unit\Unit.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Unit\bin\Release\Unit.dll'; AdapterPath = 'src\packages\xunit.runner.visualstudio\build\_common'; Filter = '$(Get-SlowExclusionFilter)' })"
        }
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new() }
        $result = Use-TestEnvironment -Variables @{ IPE_SELFTEST_SQL = $null; IPE_CONFIG = $null } -ScriptBlock {
            Invoke-Focused -Worktree $root -Project Unit -NoBuild -Filter 'FullyQualifiedName~CalcTests' -ConfigPath $configPath
        }
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 1 $global:IpeProcessTest.Calls.Count
        Assert-Equal 'vstest.console.exe' $global:IpeProcessTest.Calls[0].FilePath
        Assert-Contains $global:IpeProcessTest.Calls[0].Arguments "/TestCaseFilter:($(Get-SlowExclusionFilter))&(FullyQualifiedName~CalcTests)"
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
        Remove-TempDir $configDir
    }
}

function Test-MutationsAndTheProjectFilterAndNameItOnNoTests
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -ConfigOverrides @{
            Toolchain = Get-VstestToolchainLiteral
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Contoso.Tests\Contoso.Tests.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Contoso.Tests\bin\Release\Contoso.Tests.dll'; AdapterPath = 'packages\xunit.runner.visualstudio\build\_common'; Filter = '$(Get-SlowExclusionFilter)' })"
        }
        $state = New-RunnerState -TestAction (Get-RedWhenMutated)
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        $before = Get-CalcBytes $fixture
        $red = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ConfigPath $fixture.Config
        Assert-Equal 0 $red.ExitCode
        Assert-Equal 'red' $red.Results[0].Verdict
        Assert-Equal "($(Get-SlowExclusionFilter))&(/*/*/CalcTests/*)" $state.Tests[0].Filter
        Assert-Equal $before (Get-CalcBytes $fixture)

        $state.TestAction = { param($Root, $Project, $Filter) @{ Total = 0; ZeroTests = $true } }
        $none = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ConfigPath $fixture.Config
        $note = "project 'Unit' Filter '$(Get-SlowExclusionFilter)' may have excluded the requested tests"
        Assert-Equal 'no-tests' $none.Results[0].Verdict
        Assert-Equal $note $none.Results[0].Detail
        Assert-Contains $none.Report "  $note"
        Assert-Equal $before (Get-CalcBytes $fixture)
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}


function New-AffectedFixture
{
    # Six committed records over src/Calc.cs and src/Other.cs, then one commit that: rewrites the line m1 mutates,
    # deletes the line m3 mutates, adds only a verdict line to m2's record, changes the prose of m5's record and adds
    # the record m6. m4 mutates a line the commit leaves alone. Returns the fixture with Base (the sha before the commit).
    $fixture = New-RunnerTree
    $repo = $fixture.Repo
    Write-TestBytes -Path (Join-Path $repo 'src\Other.cs') -Text "class Other`r`n{`r`n    int Twice(int a) => a * 2;`r`n    int Half(int a) => a / 2;`r`n}`r`n"
    [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
    $m2 = Write-MutationRecord -Directory $fixture.Records -Name 'm2' -FrontMatter (Get-CalcRecord -Id 'm2' -File 'src/Other.cs' -Find 'a * 2' -Replace 'a * 3')
    [void](Write-MutationRecord -Directory $fixture.Records -Name 'm3' -FrontMatter (Get-CalcRecord -Id 'm3' -File 'src/Other.cs' -Find 'int Half(int a) => a / 2;' -Replace 'int Half(int a) => a;'))
    [void](Write-MutationRecord -Directory $fixture.Records -Name 'm4' -FrontMatter (Get-CalcRecord -Id 'm4' -Find 'class Calc' -Replace 'class Calc2'))
    $m5 = Write-MutationRecord -Directory $fixture.Records -Name 'm5' -FrontMatter (Get-CalcRecord -Id 'm5' -File 'src/Other.cs' -Find 'class Other' -Replace 'class Other2')
    New-TempCommit -Repo $repo -Message 'records'
    $fixture.Base = (Invoke-TestGit -Repo $repo -Arguments @('rev-parse', 'HEAD')).Trim()
    Write-TestBytes -Path (Join-Path $repo 'src\Calc.cs') -Text "class Calc`r`n{`r`n    int Add(int a, int b) => a + b; // checked`r`n}`r`n"
    Write-TestBytes -Path (Join-Path $repo 'src\Other.cs') -Text "class Other`r`n{`r`n    int Twice(int a) => a * 2;`r`n}`r`n"
    [System.IO.File]::AppendAllText($m2, "- Verified 2026-01-01 at abc1234: red, 1 failed of 3 (Unit, filter /*/*/CalcTests/*); restored.`r`n")
    [System.IO.File]::AppendAllText($m5, "- A note that is not a verdict.`r`n")
    [void](Write-MutationRecord -Directory $fixture.Records -Name 'm6' -FrontMatter (Get-CalcRecord -Id 'm6' -File 'src/Other.cs' -Find 'int Twice' -Replace 'int Thrice'))
    New-TempCommit -Repo $repo -Message 'change'
    return $fixture
}

function Test-MutationsValidateOnlyPrintsOnlyTheFailuresAndOneCountLine
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        $state = New-RunnerState
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm2' -FrontMatter (Get-CalcRecord -Id 'm2' -ExpectedMatches 2))
        $stale = "id: s1`nstatus: stale`nstaleReason: the mutated logic was removed`nproject: Unit`nfile: src/Gone.cs`nexpectedMatches: 1`nfind: |-`n  x`nreplace: ''"
        [void](Write-MutationRecord -Directory $fixture.Records -Name 's1' -FrontMatter $stale)
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ValidateOnly -ConfigPath $fixture.Config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal @('FAIL m2: src/Calc.cs matches 1, expected 2', 'validated 2 edit(s) in 2 record(s): 1 failed, 1 stale') $result.Report
        Assert-Equal @('m2') $result.FailedIds
        Assert-Equal 0 $state.Builds.Count
        $only = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ValidateOnly -Only @('M1') -ConfigPath $fixture.Config
        Assert-Equal 0 $only.ExitCode
        Assert-Equal @('validated 1 edit(s) in 1 record(s): 0 failed, 0 stale') $only.Report
        Assert-Throws { Invoke-Mutations -Worktree $fixture.Repo -Feature demo -ListAll -ConfigPath $fixture.Config } -ErrorId 'Ipe.BadArguments' -MessageLike '*-ListAll needs -ValidateOnly*' | Out-Null
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsAffectedSinceSelectsByHunkRemovedLineAndRecordChange
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-AffectedFixture
        $state = New-RunnerState
        $short = (Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', '--short', $fixture.Base)).Trim()
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -AffectedSince $fixture.Base -ValidateOnly -ConfigPath $fixture.Config
        Assert-Equal @(
            "affected since $($fixture.Base) ($short): 4 of 6 record(s) selected, 2 skipped"
            '  m1: find at line 3 of src/Calc.cs is inside a hunk changed since the ref (+3,1)'
            '  m3: a hunk of src/Other.cs removed a line equal to its find: int Half(int a) => a / 2;'
            '  m5: its record file changed since the ref'
            '  m6: its record file was added since the ref'
            'FAIL m3: src/Other.cs matches 0, expected 1'
            'validated 4 edit(s) in 4 record(s): 1 failed, 0 stale'
        ) $result.Report
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 0 $state.Builds.Count

        $none = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -AffectedSince HEAD -NoFinalRebuild -ConfigPath $fixture.Config
        Assert-Equal 0 $none.ExitCode
        Assert-Contains $none.Report[0] ': 0 of 6 record(s) selected, 6 skipped'
        Assert-Equal 'mutations: pass (no record is affected, nothing run)' $none.Report[-1]
        Assert-Equal 0 $state.Builds.Count

        Assert-Throws { Invoke-Mutations -Worktree $fixture.Repo -Feature demo -AffectedSince 'no-such-ref' -ValidateOnly -ConfigPath $fixture.Config } -ErrorId 'Ipe.GitFailed' | Out-Null
        Assert-Throws { Invoke-Mutations -Worktree $fixture.Repo -Feature demo -AffectedSince HEAD -RestoreOnly -ConfigPath $fixture.Config } -ErrorId 'Ipe.BadArguments' -MessageLike '*-AffectedSince cannot be combined with -RestoreOnly*' | Out-Null
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsAffectedSinceNarrowsOnlyAndRunsWhatIsLeft
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-AffectedFixture
        $state = New-RunnerState -TestAction (Get-RedWhenMutated)
        $result = Invoke-Mutations -Worktree $fixture.Repo -Feature demo -Only @('m1', 'm4') -AffectedSince $fixture.Base -NoFinalRebuild -ConfigPath $fixture.Config
        Assert-Equal 0 $result.ExitCode
        Assert-Contains $result.Report[0] ': 1 of 2 record(s) selected, 1 skipped'
        Assert-Equal @('m1') @($result.Results | ForEach-Object { $_.Id })
        Assert-Equal 'red' $result.Results[0].Verdict
        Assert-Equal 1 $state.Tests.Count
        Assert-Equal 'mutations: pass (1 as expected)' $result.Report[-1]
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-DiffHunksKeepRemovedLinesThatLookLikeFileHeaders
{
    Import-IpeForTest
    $repo = $null
    try
    {
        $repo = New-TempRepo
        Write-TestBytes -Path (Join-Path $repo 'notes with space.md') -Text "one`n-- two`nthree`n"
        New-TempCommit -Repo $repo -Message 'base'
        Write-TestBytes -Path (Join-Path $repo 'notes with space.md') -Text "one`n++ four`nfive`nthree`n"
        Write-TestBytes -Path (Join-Path $repo 'new.md') -Text "a`n"
        New-TempCommit -Repo $repo -Message 'change'
        $files = Invoke-IpePrivate -ScriptBlock { param($Tree) Get-IpeDiffHunks -Worktree $Tree -From 'HEAD~1' } -ArgumentList @($repo)
        Assert-Equal @('new.md', 'notes with space.md') @($files.Keys | Sort-Object)
        Assert-Equal $true $files['new.md'].Added
        $entry = $files['notes with space.md']
        Assert-Equal $false $entry.Added
        Assert-Equal 1 $entry.Hunks.Count
        Assert-Equal @(2, 2) @($entry.Hunks[0].NewStart, $entry.Hunks[0].NewCount)
        Assert-Equal @('-- two') @($entry.Hunks[0].Removed)
        Assert-Equal @('++ four', 'five') @($entry.Hunks[0].Added)
    }
    finally
    {
        Remove-TempDir $repo
    }
}

function Test-FirstFailureReadsTheMessageUnderTheFirstFailedTest
{
    Import-IpeForTest
    $read = {
        param([string]$Fixture, [string]$Kind, [int]$Max = 20)
        Invoke-IpePrivate -ScriptBlock { param($Path, $LogKind, $Limit) Get-IpeFirstFailure -Path $Path -Kind $LogKind -MaxLines $Limit } -ArgumentList @((Join-Path $script:FixturesRoot $Fixture), $Kind, $Max)
    }
    $tunit = & $read 'tunit-fail.txt' 'tunit'
    Assert-Equal 'Create_RejectsEmptyName' $tunit.Name
    Assert-Equal @('AssertionException: Expected to be false', 'but found true', '  at Contoso.Tests.Orders.OrderTests.Create_RejectsEmptyName()') $tunit.Lines
    Assert-Equal 0 $tunit.More

    # The shape TUnit 1.x writes under Microsoft.Testing.Platform: a blank line inside the message, then the stack.
    $long = & $read 'tunit-fail-long.txt' 'tunit'
    Assert-Equal 'Total_AddsEveryLine(order-0001, 3)' $long.Name
    Assert-Equal 20 $long.Lines.Count
    Assert-Equal @('TUnit.Engine.Exceptions.TestFailedException: [Test Failure] AssertionException: Expected to be equal to "30.00"', 'but received "20.00"', '', 'at Assert.That(order.Total()).IsEqualTo(expected)') @($long.Lines | Select-Object -First 4)
    Assert-Equal 4 $long.More
    Assert-Equal @(2, 22) @((& $read 'tunit-fail-long.txt' 'tunit' 2).Lines.Count, (& $read 'tunit-fail-long.txt' 'tunit' 2).More)

    $xunit = & $read 'xunit-fail.txt' 'xunit'
    Assert-Equal 'Contoso.Unit.Tests.InvoiceTests.Total_IncludesTax' $xunit.Name
    Assert-Equal @('Error Message:', ' Assert.Equal() Failure: Values differ', 'Stack Trace:', '   at Contoso.Unit.Tests.InvoiceTests.Total_IncludesTax()') $xunit.Lines

    Assert-Equal $null (& $read 'tunit-pass.txt' 'tunit')
    Assert-Equal $null (& $read 'no-such-log.txt' 'tunit')
}

function Test-FocusedPrintsTheFirstFailureMessageAndTheLogPath
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -FullCheck
        $log = [System.IO.File]::ReadAllText((Join-Path $script:FixturesRoot 'tunit-fail-long.txt'))
        [void](New-RunnerState -TestAction (Get-FullCheckAction -Overrides @{ Gamma = @{ Total = 8; Failed = 2; FailedNames = @('Total_AddsEveryLine(order-0001, 3)', 'Create_RejectsEmptyName'); Log = $log } }))
        $result = Use-TestEnvironment -Variables @{ IPE_CONFIG = $null } -ScriptBlock {
            Invoke-Focused -Worktree $fixture.Repo -Project Gamma -Classes @('OrderTests') -ConfigPath $fixture.Config
        }
        Assert-Equal 1 $result.ExitCode
        $report = @($result.Report)
        Assert-Equal 26 $report.Count
        Assert-Equal 'failed: Total_AddsEveryLine(order-0001, 3)' $report[1]
        Assert-Equal '  TUnit.Engine.Exceptions.TestFailedException: [Test Failure] AssertionException: Expected to be equal to "30.00"' $report[2]
        Assert-Equal '  but received "20.00"' $report[3]
        Assert-Equal '  at Assert.That(order.Total()).IsEqualTo(expected)' $report[5]
        Assert-Equal '  ... 4 more line(s) in the log' $report[22]
        Assert-Equal 'failed: Create_RejectsEmptyName' $report[23]
        Assert-Equal "log: $(Join-Path $fixture.Repo '.ipe-logs\focused-Gamma.log')" $report[24]
        Assert-Equal 'focused: FAIL (2 failed)' $report[-1]
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsCommitVerdictsCommitsTheRecordsAlone
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree -ConfigOverrides @{ Commit = "@{ Types = @('feat', 'fix', 'chore'); DenyNames = @('HANDOFF.md'); DenySegments = @('.vs') }" }
        [void](New-RunnerState -TestAction (Get-RedWhenMutated))
        $record = Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord)
        Write-TestBytes -Path (Join-Path $fixture.Repo 'notes.txt') -Text "not part of the run`r`n"
        $before = (Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', 'HEAD')).Trim()
        $short = (Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', '--short', 'HEAD')).Trim()
        $result = Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-Mutations -Worktree $fixture.Repo -Feature demo -CommitVerdicts '07' -VerdictTrailer 'Co-Authored-By: Someone <someone@example.invalid>' -NoFinalRebuild -ConfigPath $fixture.Config
        }
        Assert-Equal 0 $result.ExitCode
        $after = (Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', 'HEAD')).Trim()
        Assert-Equal $after $result.VerdictCommit
        Assert-Equal $before ((Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', 'HEAD~1')).Trim())
        $raw = (Invoke-Git -Worktree $fixture.Repo -Arguments @('cat-file', 'commit', 'HEAD')).StdOut
        Assert-Equal "chore(07): mutation verdicts at $short`n`nCo-Authored-By: Someone <someone@example.invalid>`n" $raw.Substring($raw.IndexOf("`n`n", [System.StringComparison]::Ordinal) + 2)
        Assert-Equal @('.scratch/demo/mutations/m1.md') @((Invoke-Git -Worktree $fixture.Repo -Arguments @('diff-tree', '--no-commit-id', '--name-only', '-r', 'HEAD')).Lines)
        Assert-Equal @('?? notes.txt') @((Invoke-Git -Worktree $fixture.Repo -Arguments @('status', '--porcelain', '--untracked-files=all')).Lines | Where-Object { $_ -notlike '?? .ipe-logs/*' })
        Assert-Contains $result.Report "verdicts: committed 1 record(s) as $after"
        Assert-True ((Get-Content -LiteralPath $record -Raw).Contains("at ${short}: red")) 'the committed record has no verdict line'
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-MutationsCommitVerdictsRefusesBadCombinationsBeforeRunning
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-RunnerTree
        [void](New-RunnerState -TestAction (Get-RedWhenMutated))
        [void](Write-MutationRecord -Directory $fixture.Records -Name 'm1' -FrontMatter (Get-CalcRecord))
        Assert-Throws { Invoke-Mutations -Worktree $fixture.Repo -Feature demo -CommitVerdicts '07' -NoFinalRebuild -ConfigPath $fixture.Config } -ErrorId 'Ipe.BadArguments' -MessageLike "*commits as 'chore'*" | Out-Null
        Assert-Throws { Invoke-Mutations -Worktree $fixture.Repo -Feature demo -CommitVerdicts '07' -ValidateOnly -ConfigPath $fixture.Config } -ErrorId 'Ipe.BadArguments' -MessageLike '*-CommitVerdicts cannot be combined*' | Out-Null
        Assert-Throws { Invoke-Mutations -Worktree $fixture.Repo -Feature demo -VerdictTrailer 'x' -NoFinalRebuild -ConfigPath $fixture.Config } -ErrorId 'Ipe.BadArguments' -MessageLike '*-VerdictTrailer needs -CommitVerdicts*' | Out-Null
        Assert-Equal @('?? .scratch/demo/mutations/m1.md') @((Invoke-Git -Worktree $fixture.Repo -Arguments @('status', '--porcelain', '--untracked-files=all')).Lines)
    }
    finally
    {
        Remove-RunnerTree $fixture
    }
}

function Test-PublishProjectRefusesAnOutputInsideAnyWorktree
{
    Import-IpeForTest
    Install-RunnerSeams
    & (Get-Module ipe) {
        function script:Invoke-IpePublish
        {
            param([string]$Root, [string]$ProjectPath, [string]$Output, [string]$Configuration, [string]$LogPath, [int]$TimeoutSeconds)

            $state = $global:IpeRunnerTest
            $state.Publishes.Add([pscustomobject]@{ Root = $Root; ProjectPath = $ProjectPath; Output = $Output; Configuration = $Configuration; TimeoutSeconds = $TimeoutSeconds })
            [System.IO.File]::WriteAllText($LogPath, "fake publish`n")
            return [pscustomobject]@{
                ExitCode = $state.PublishExit; TimedOut = $false; ElapsedSeconds = 0.3; LogPath = $LogPath
                Summary = [pscustomobject]@{ Errors = $state.PublishExit; Warnings = 0 }
            }
        }
    }
    $fixture = $null
    $outside = $null
    try
    {
        $fixture = New-RunnerTree
        $outside = New-TempDir
        $state = New-RunnerState
        $state.Publishes = [System.Collections.Generic.List[object]]::new()
        $state.PublishExit = 0
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\App\App.csproj') -Text "<Project />`n"
        $linked = Join-Path $outside 'wt'
        Invoke-TestGit -Repo $fixture.Repo -Arguments @('worktree', 'add', '-q', '-b', 'other', $linked, 'main') | Out-Null
        $publish = {
            param([string]$Output, [string]$Project = 'src/App/App.csproj', [string]$Configuration)
            $arguments = @{ Worktree = $fixture.Repo; Project = $Project; Output = $Output; ConfigPath = $fixture.Config }
            if ($Configuration)
            {
                $arguments.Configuration = $Configuration
            }

            Use-TestEnvironment -Variables @{ IPE_CONFIG = $null } -ScriptBlock { Publish-Project @arguments }
        }
        foreach ($inside in @($fixture.Repo, (Join-Path $fixture.Repo 'out'), (Join-Path $fixture.Repo 'src\App\bin\publish'), $linked, (Join-Path $linked 'out')))
        {
            Assert-Throws { & $publish $inside } -ErrorId 'Ipe.BadArguments' -MessageLike '*is inside the git worktree*' | Out-Null
        }

        Assert-Throws { & $publish (Join-Path $outside 'app') 'src/App/Missing.csproj' } -ErrorId 'Ipe.BadArguments' -MessageLike '*is not a project file in*' | Out-Null
        Assert-Throws { & $publish 'relative/out' } -ErrorId 'Ipe.RelativePath' | Out-Null
        Assert-Equal 0 $state.Publishes.Count

        $target = Join-Path $outside 'app'
        $result = & $publish $target
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @(
            'publish src/App/App.csproj (Release): pass, 0 error(s), 0 warning(s), 0.3 s'
            "output: $target"
            "log: $(Join-Path $fixture.Repo '.ipe-logs\publish-App.log')"
        ) $result.Report
        Assert-Equal @('Release', $target, 60) @($state.Publishes[0].Configuration, $state.Publishes[0].Output, $state.Publishes[0].TimeoutSeconds)
        Assert-True ($state.Publishes[0].ProjectPath.Replace('\', '/').EndsWith('/src/App/App.csproj')) 'the project path is not under the root'
        Assert-True (-not ((Get-TestSubstLines) -join "`n").Contains("$($fixture.Letter):\")) 'the drive is still mapped'

        $state.PublishExit = 1
        $failed = & $publish $target 'src/App/App.csproj' 'Debug'
        Assert-Equal 1 $failed.ExitCode
        Assert-Equal 'publish src/App/App.csproj (Debug): FAIL (exit 1), 1 error(s), 0 warning(s), 0.3 s' $failed.Report[0]
    }
    finally
    {
        Remove-RunnerTree $fixture
        Remove-TempDir $outside
    }
}
