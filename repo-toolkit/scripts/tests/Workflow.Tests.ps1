# Workflow: Commit-Change, Merge-Ticket, Resolve-Ticket, New-TicketWorktree, Update-Ledger, Export-ReviewFindings.
# Every git-mutating command runs only against throwaway repos under TEMP. Merge-Ticket's full check and mutation
# runner are replaced in module scope; their outcome comes from $global:IpeMergeTest.

function Test-ReusableDirtyPathsIgnoresConfiguredDeniedNamesOnly
{
    Import-IpeForTest
    $remaining = @(Invoke-IpePrivate -ScriptBlock {
            param($case)
            Get-IpeReusableDirtyPaths -Paths $case.Paths -Config @{ Commit = @{ DenyNames = $case.Patterns } }
        } -ArgumentList @(@{
            Paths = @('HANDOFF-01.md', 'docs/handoff-02.MD', 'src/ordinary.txt', 'notes/CODE-REVIEW-01.md')
            Patterns = @('HANDOFF*.md')
        }))
    Assert-Equal 2 $remaining.Count
    Assert-Contains $remaining 'src/ordinary.txt'
    Assert-Contains $remaining 'notes/CODE-REVIEW-01.md'
}

function Test-ReusableDirtyPathsKeepsOrdinaryUntrackedFiles
{
    Import-IpeForTest
    $remaining = @(Invoke-IpePrivate -ScriptBlock {
            param($case)
            Get-IpeReusableDirtyPaths -Paths $case.Paths -Config @{ Commit = @{ DenyNames = $case.Patterns } }
        } -ArgumentList @(@{
            Paths = @('tmp/untracked.txt')
            Patterns = @('HANDOFF*.md')
        }))
    Assert-Equal 1 $remaining.Count
    Assert-Equal 'tmp/untracked.txt' $remaining[0]
}

# The install fixtures use only shell redirection and exit codes.
$script:InstallShell = if ($IsWindows) { 'cmd.exe /d /c' } else { '/bin/sh -c' }

function New-WorkflowConfig
{
    param([Parameter(Mandatory)][string]$Directory, [string]$Letter = 'Z', [hashtable]$ConfigOverrides = @{})

    $overrides = @{
        DrivePool = "@('$Letter')"
        Commit = "@{ Types = @('feat', 'fix', 'chore'); DenyNames = @('HANDOFF.md', 'CODE-REVIEW.md'); DenySegments = @('.vs') }"
    }
    foreach ($key in $ConfigOverrides.Keys)
    {
        $overrides[$key] = $ConfigOverrides[$key]
    }

    if (!$IsWindows -and $overrides.ContainsKey('WorktreeSeed') -and $overrides.WorktreeSeed) {
        $overrides.WorktreeSeed = $overrides.WorktreeSeed.Replace("'cmd.exe', '/d', '/c'", "'/bin/sh', '-c'")
    }
    return New-TestConfig -Directory $Directory -Overrides $overrides
}

function Get-TestRevision
{
    param([Parameter(Mandatory)][string]$Repo, [string]$Revision = 'HEAD')

    return [string](Invoke-TestGit -Repo $Repo -Arguments @('rev-parse', $Revision))
}

function Get-TestCommitMessage
{
    # The stored message of a commit, byte for byte (git log would reformat it).
    param([Parameter(Mandatory)][string]$Repo, [string]$Revision = 'HEAD')

    $raw = (Invoke-Git -Worktree $Repo -Arguments @('cat-file', 'commit', $Revision)).StdOut
    return $raw.Substring($raw.IndexOf("`n`n", [System.StringComparison]::Ordinal) + 2)
}

function Get-TestCommitFiles
{
    param([Parameter(Mandatory)][string]$Repo)

    return , [string[]](Invoke-Git -Worktree $Repo -Arguments @('diff-tree', '--no-commit-id', '--name-only', '-r', 'HEAD')).Lines
}

function Get-TestStatus
{
    param([Parameter(Mandatory)][string]$Repo)

    return , [string[]](Invoke-Git -Worktree $Repo -Arguments @('status', '--porcelain', '--untracked-files=all')).Lines
}

function Get-TestTempMessageFiles
{
    return , [string[]]@(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter 'ipe-commit-*.txt' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
}

function Test-CommitChangeRefusesDeniedPathsBadMessagesAndStrayStaging
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    try
    {
        $config = New-WorkflowConfig -Directory $configDir
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n}`r`n"
        New-TempCommit -Repo $repo -Message 'base'
        $head = Get-TestRevision $repo
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n    int X;`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $repo '.vs\settings.json') -Text "{}`r`n"
        Write-TestBytes -Path (Join-Path $repo 'docs\HANDOFF.md') -Text "# handoff`r`n"
        Write-TestBytes -Path (Join-Path $repo 'docs\CODE-REVIEW.md') -Text "# review`r`n"
        Write-TestBytes -Path (Join-Path $repo '.ipe-logs\run.md') -Text "log`r`n"
        $cases = @(
            @{ Paths = @('src/a.cs', '.vs/settings.json'); Message = 'feat(01): change a'; Like = "*.vs/settings.json has a '.vs' path segment*" }
            @{ Paths = @('docs/HANDOFF.md'); Message = 'feat(01): add handoff'; Like = '*docs/HANDOFF.md is named HANDOFF.md*' }
            @{ Paths = @('docs\CODE-REVIEW.md'); Message = 'feat(01): add review'; Like = '*docs/CODE-REVIEW.md is named CODE-REVIEW.md*' }
            @{ Paths = @('.ipe-logs/run.md'); Message = 'feat(01): add log'; Like = '*.ipe-logs/run.md is under the log directory*' }
            @{ Paths = @('src/a.cs'); Message = 'change a'; Like = "*the first line 'change a' must be '<type>(01): <summary>'*" }
            @{ Paths = @('src/a.cs'); Message = 'docs(01): change a'; Like = "*the first line 'docs(01): change a' must be*feat, fix, chore*" }
            @{ Paths = @('src/a.cs'); Message = 'feat(01):change a'; Like = "*the first line 'feat(01):change a' must be*" }
            @{ Paths = @('src/a.cs'); Message = 'feat(02): change a'; Like = "*the first line names '02' but -Id is '01'*" }
            @{ Paths = @('src/a.cs', 'src/missing.cs'); Message = 'feat(01): change a'; Like = '*src/missing.cs is missing*' }
        )
        foreach ($case in $cases)
        {
            Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths $case.Paths -Message $case.Message -ConfigPath $config } -ErrorId 'Ipe.CommitRefused' -MessageLike $case.Like | Out-Null
        }

        Assert-Equal 0 @((Invoke-Git -Worktree $repo -Arguments @('diff', '--cached', '--name-only')).Lines).Count ' (a refusal staged something)'
        Write-TestBytes -Path (Join-Path $repo 'src\b.cs') -Text "class B`r`n{`r`n}`r`n"
        Invoke-TestGit -Repo $repo -Arguments @('add', 'src/b.cs') | Out-Null
        Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths @('src/a.cs') -Message 'feat(01): change a' -ConfigPath $config } -ErrorId 'Ipe.CommitRefused' -MessageLike '*already staged but not in -Paths: src/b.cs*' | Out-Null
        Assert-Equal @('src/b.cs') @((Invoke-Git -Worktree $repo -Arguments @('diff', '--cached', '--name-only')).Lines)
        Assert-Equal $head (Get-TestRevision $repo)
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-CommitChangeLineEndingRefusalKeepsPathsStagedAndPrintsExactFixCommand
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    try
    {
        $config = New-WorkflowConfig -Directory $configDir
        $path = Join-Path $repo 'src\a.cs'
        Write-TestBytes -Path $path -Text "class A`r`n{`r`n}`r`n"
        New-TempCommit -Repo $repo -Message 'base'
        Write-TestBytes -Path $path -Text "class A`r`n{`n    int X;`r`n}`r`n"
        $caught = Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths @($path) -Message 'feat(01): mixed endings' -ConfigPath $config } -ErrorId 'Ipe.CommitRefused' -MessageLike '*Test-LineEndings* -Fix*'
        Assert-Contains $caught.Exception.Message "-Path src/a.cs -Fix"
        Assert-Equal @('src/a.cs') @((Invoke-Git -Worktree $repo -Arguments @('diff', '--cached', '--name-only')).Lines)
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-CommitChangeCommitsExactlyThePathsWithTheExactMessage
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    try
    {
        $config = New-WorkflowConfig -Directory $configDir
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $repo 'src\other.cs') -Text "class Other`r`n{`r`n}`r`n"
        New-TempCommit -Repo $repo -Message 'base'
        $head = Get-TestRevision $repo
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n    int X;`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $repo 'src\new.cs') -Text "class New`r`n{`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $repo 'src\other.cs') -Text "class Other`r`n{`r`n    int Y;`r`n}`r`n"
        $messageFile = Join-Path $configDir 'message.txt'
        Write-TestBytes -Path $messageFile -Text "feat(01): change a and add new`r`n`r`nBody line.`r`n`r`n"
        $tempBefore = Get-TestTempMessageFiles
        $result = Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Commit-Change -Worktree $repo -Id '01' -Paths @('src/a.cs', (Join-Path $repo 'src\new.cs')) -MessageFile $messageFile -ConfigPath $config
        }
        Assert-Equal 0 $result.ExitCode
        Assert-Equal (Get-TestRevision $repo) $result.Commit
        Assert-Equal $head (Get-TestRevision $repo 'HEAD~1')
        Assert-Equal '2' ([string](Invoke-TestGit -Repo $repo -Arguments @('rev-list', '--count', 'HEAD')))
        Assert-Equal "feat(01): change a and add new`n`nBody line.`n" (Get-TestCommitMessage $repo)
        Assert-Equal @('src/a.cs', 'src/new.cs') (Get-TestCommitFiles $repo)
        Assert-Equal @(' M src/other.cs') (Get-TestStatus $repo)
        Assert-True (-not (Test-Path -LiteralPath $result.MessageFile)) 'the temporary message file was left behind'
        Assert-Equal $tempBefore (Get-TestTempMessageFiles)
        Assert-Contains $result.Report 'status:'
        Assert-Contains $result.Report ' M src/other.cs'
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-CommitChangeDenyNamesMatchesWildcardPatterns
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    $exactDir = New-TempDir
    try
    {
        $config = New-WorkflowConfig -Directory $configDir -ConfigOverrides @{ Commit = "@{ Types = @('feat', 'fix', 'chore'); DenyNames = @('HANDOFF*.md', 'CODE-REVIEW*.md'); DenySegments = @('.vs') }" }
        $exact = New-WorkflowConfig -Directory $exactDir
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n}`r`n"
        New-TempCommit -Repo $repo -Message 'base'
        foreach ($name in @('docs\CODE-REVIEW-fix-delta.md', 'docs\code-review.md', 'HANDOFF-2.md', 'docs\CODE-REVIEW.md', 'docs\MY-CODE-REVIEW.md'))
        {
            Write-TestBytes -Path (Join-Path $repo $name) -Text "# evidence`r`n"
        }

        foreach ($case in @(@{ Path = 'docs/CODE-REVIEW-fix-delta.md'; Name = 'CODE-REVIEW-fix-delta.md' }, @{ Path = 'docs/code-review.md'; Name = 'code-review.md' }, @{ Path = 'HANDOFF-2.md'; Name = 'HANDOFF-2.md' }))
        {
            Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths @($case.Path) -Message 'chore(01): add evidence' -ConfigPath $config } -ErrorId 'Ipe.CommitRefused' -MessageLike "*$($case.Path) is named $($case.Name)*" | Out-Null
        }

        Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths @('docs/CODE-REVIEW.md') -Message 'chore(01): add review' -ConfigPath $exact } -ErrorId 'Ipe.CommitRefused' -MessageLike '*docs/CODE-REVIEW.md is named CODE-REVIEW.md*' | Out-Null
        Assert-Equal 0 @((Invoke-Git -Worktree $repo -Arguments @('diff', '--cached', '--name-only')).Lines).Count ' (a refusal staged something)'
        $result = Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Commit-Change -Worktree $repo -Id '01' -Paths @('docs/MY-CODE-REVIEW.md') -Message 'chore(01): add my review' -ConfigPath $config
        }
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @('docs/MY-CODE-REVIEW.md') (Get-TestCommitFiles $repo)
        $result = Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Commit-Change -Worktree $repo -Id '01' -Paths @('docs/CODE-REVIEW-fix-delta.md') -Message 'chore(01): exact name only' -ConfigPath $exact
        }
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @('docs/CODE-REVIEW-fix-delta.md') (Get-TestCommitFiles $repo)
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $configDir
        Remove-TempDir $exactDir
    }
}

function Install-MergeSeams
{
    & (Get-Module ipe) {
        function script:Invoke-FullCheck
        {
            param([string]$Worktree, [string]$Base, [string]$Tag, [string]$Drive, [string]$ConfigPath)

            $state = $global:IpeMergeTest
            $state.Checks.Add([pscustomobject]@{ Worktree = $Worktree; Base = $Base; Tag = $Tag })
            return [pscustomobject]@{
                ExitCode = $state.CheckExit; Passed = ($state.CheckExit -eq 0); Failures = [string[]]@()
                SummaryPath = (Join-Path $Worktree ".ipe-logs\$Tag-summary.txt"); Report = [string[]]@("fake full check: exit $($state.CheckExit)")
            }
        }

        function script:Invoke-Mutations
        {
            param(
                [string]$Worktree, [string]$Feature, [string]$SpecDir, [string[]]$Only, [string]$Tag, [string]$Drive,
                [string]$ConfigPath, [switch]$AllowStaged, [switch]$NoFinalRebuild, [switch]$AppendVerdicts, [string]$VerdictLabel
            )

            $state = $global:IpeMergeTest
            $state.Mutations.Add([pscustomobject]@{ Only = $Only; SpecDir = $SpecDir; Tag = $Tag; AllowStaged = [bool]$AllowStaged; AppendVerdicts = [bool]$AppendVerdicts; VerdictLabel = $VerdictLabel })
            if ($AppendVerdicts)
            {
                foreach ($id in $Only)
                {
                    Add-IpeVerdictLine -Path (Join-Path $SpecDir "$id.md") -Line "- Verified 2026-01-01 at ${VerdictLabel}: red, 1 failed of 3 (Unit, filter none); restored."
                }
            }
            return [pscustomobject]@{ ExitCode = $state.MutationExit; Results = @(); Remnants = [string[]]@(); Report = [string[]]@("fake mutations: $($Only -join ', ')") }
        }
    }
}

function New-MergeState
{
    param([int]$CheckExit = 0, [int]$MutationExit = 0)

    $global:IpeMergeTest = @{
        Checks = [System.Collections.Generic.List[object]]::new()
        Mutations = [System.Collections.Generic.List[object]]::new()
        CheckExit = $CheckExit
        MutationExit = $MutationExit
    }
    return $global:IpeMergeTest
}

function Get-TestRecordPath
{
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Id)

    return Join-Path $Repo ".scratch\demo\mutations\$Id.md"
}

function Write-WorkflowRecord
{
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][string]$Find)

    $text = "---`r`nid: $Id`r`nstatus: active`r`nproject: Unit`r`nfile: $File`r`nexpectedMatches: 1`r`nfind: |-`r`n  $Find`r`nreplace: ''`r`n---`r`n# $Id`r`n"
    Write-TestBytes -Path (Join-Path $Repo ".scratch\demo\mutations\$Id.md") -Text $text
}

function New-MergeFixture
{
    # main holds src/Calc.cs, src/Other.cs and two mutation records; branch ticket/01 (a worktree outside the repo)
    # changes Calc.cs. -IntegrationMoves commits a change to Other.cs on main afterwards; -Conflict commits a
    # conflicting change to the same Calc.cs line. -WithWeb also commits web/package.json and a .gitignore for the
    # install marker web/installed.txt; -WebPackageChange (implies -WithWeb) makes the ticket commit rewrite
    # web/package.json. ConfigOverrides replace top-level config keys (data-file literals).
    param([switch]$IntegrationMoves, [switch]$Conflict, [switch]$WithWeb, [switch]$WebPackageChange, [hashtable]$ConfigOverrides = @{})

    $templateKey = if ($WithWeb -or $WebPackageChange) { 'merge-web' } else { 'merge' }
    $repo = Copy-CachedRepo -Key $templateKey -Create {
        $r = New-TempRepo
        Write-TestBytes -Path (Join-Path $r 'src\Calc.cs') -Text "class Calc`r`n{`r`n    int Add(int a, int b) => a + b;`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $r 'src\Other.cs') -Text "class Other`r`n{`r`n    int Twice(int a) => a * 2;`r`n}`r`n"
        Write-WorkflowRecord -Repo $r -Id 'm-calc' -File 'src/Calc.cs' -Find 'a + b'
        Write-WorkflowRecord -Repo $r -Id 'm-other' -File 'src/Other.cs' -Find 'a * 2'
        if ($templateKey -eq 'merge-web')
        {
            Write-TestBytes -Path (Join-Path $r 'web\package.json') -Text "{}`n"
            Write-TestBytes -Path (Join-Path $r '.gitignore') -Text "web/installed.txt`n"
        }
        New-TempCommit -Repo $r -Message 'base'
        return $r
    }
    $fixture = @{ Repo = $repo; ConfigDir = (New-TempDir); SourceParent = (New-TempDir); Letter = @(Get-FreeTestDriveLetter)[0] }
    $fixture.Source = Join-Path $fixture.SourceParent 'wt'
    $fixture.Config = New-WorkflowConfig -Directory $fixture.ConfigDir -Letter $fixture.Letter -ConfigOverrides $ConfigOverrides
    Invoke-TestGit -Repo $repo -Arguments @('worktree', 'add', '-q', '-b', 'ticket/01', $fixture.Source, 'main') | Out-Null
    Write-TestBytes -Path (Join-Path $fixture.Source 'src\Calc.cs') -Text "class Calc`r`n{`r`n    int Add(int a, int b) => a + b; // checked`r`n    int Sub(int a, int b) => a - b;`r`n}`r`n"
    if ($WebPackageChange)
    {
        Write-TestBytes -Path (Join-Path $fixture.Source 'web\package.json') -Text "{ `"name`": `"web`" }`n"
    }

    New-TempCommit -Repo $fixture.Source -Message 'feat(01): add Sub'
    if ($IntegrationMoves)
    {
        Write-TestBytes -Path (Join-Path $repo 'src\Other.cs') -Text "class Other`r`n{`r`n    int Twice(int a) => a * 2;`r`n    int Thrice(int a) => a * 3;`r`n}`r`n"
        New-TempCommit -Repo $repo -Message 'feat(00): add Thrice'
    }

    if ($Conflict)
    {
        Write-TestBytes -Path (Join-Path $repo 'src\Calc.cs') -Text "class Calc`r`n{`r`n    long Add(int a, int b) => a + b;`r`n}`r`n"
        New-TempCommit -Repo $repo -Message 'feat(00): widen Add'
    }

    $fixture.SourceHead = Get-TestRevision $fixture.Source
    $fixture.PreTip = Get-TestRevision $repo
    return $fixture
}

function Remove-MergeFixture
{
    param([hashtable]$Fixture)

    Remove-Variable -Name IpeMergeTest -Scope Global -ErrorAction SilentlyContinue
    if (-not $Fixture)
    {
        return
    }

    Remove-TestSubst -Letter $Fixture.Letter -Target $Fixture.Repo
    Remove-TempDir $Fixture.SourceParent
    Remove-TempDir $Fixture.Repo
    Remove-TempDir $Fixture.ConfigDir
}

function Write-ImplementerRecord
{
    param(
        [Parameter(Mandatory)][hashtable]$Fixture,
        [Parameter(Mandatory)][string]$Head,
        [string]$Result = 'pass',
        [string[]]$DirtyPaths = @()
    )

    $record = [ordered]@{
        result = $Result; head = $Head; tree = $Fixture.Source; dirtyPaths = $DirtyPaths
        summaryPath = (Join-Path $Fixture.Source '.ipe-logs\full-check-summary.txt'); finished = '2026-01-01T00:00:00.0000000+00:00'
    }
    Write-TestBytes -Path (Join-Path $Fixture.Source '.ipe-logs\last-full-check.json') -Text ($record | ConvertTo-Json -Depth 3)
    return $record.summaryPath
}

function Invoke-TestMerge
{
    param([Parameter(Mandatory)][hashtable]$Fixture, [switch]$Continue, [string]$ReviewDir, [string]$FollowUpTicket)

    $gate = Get-TestGateArguments -ReviewDir $ReviewDir -FollowUpTicket $FollowUpTicket
    return Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
        Merge-Ticket -Integration $Fixture.Repo -Source $Fixture.Source -Id '01' -Feature demo -Continue:$Continue -ConfigPath $Fixture.Config @gate
    }
}

function Get-TestGateArguments
{
    param([string]$ReviewDir, [string]$FollowUpTicket)

    $gate = @{}
    if ($ReviewDir)
    {
        $gate.ReviewDir = $ReviewDir
    }

    if ($FollowUpTicket)
    {
        $gate.FollowUpTicket = $FollowUpTicket
    }

    return $gate
}

function Test-MergeTicketTreeEqualWithImplementerRecordCommitsWithoutTheCheck
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $summaryPath = Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 0 $state.Checks.Count ' (full check calls)'
        Assert-Equal 0 $state.Mutations.Count ' (mutation runs)'
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo 'HEAD^1')
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
        $short = [string](Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', '--short', $fixture.SourceHead))
        $message = Get-TestCommitMessage $fixture.Repo
        Assert-Equal 'chore(01): merge ticket/01' ($message -split "`n")[0]
        Assert-Contains $message "`n`nVerification: verified by the implementer at $short (record "
        Assert-Contains $message "`nSummary: $summaryPath`n"
        Assert-Contains $result.Report 'line endings: pass'
        Assert-Equal @() (Get-TestStatus $fixture.Repo)
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketTreeEqualWithConfiguredDeniedHandoffReusesTheCheck
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -ConfigOverrides @{ Commit = "@{ Types = @('feat', 'fix', 'chore'); DenyNames = @('HANDOFF*.md'); DenySegments = @('.vs') }" }
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead -DirtyPaths @('docs/handoff-01.MD'))
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 0 $state.Checks.Count ' (full check calls)'
        Assert-Equal 0 $state.Mutations.Count ' (mutation runs)'
        Assert-Contains $result.Report 'line endings: pass'
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketTreeEqualWithUnconfiguredDirtyPathsRunsTheCheck
{
    Import-IpeForTest
    Install-MergeSeams
    $configOverrides = @{ Commit = "@{ Types = @('feat', 'fix', 'chore'); DenyNames = @('HANDOFF*.md'); DenySegments = @('.vs') }" }
    foreach ($dirtyPath in @('tmp/untracked.txt', 'docs/CODE-REVIEW-01.md'))
    {
        $fixture = $null
        try
        {
            $fixture = New-MergeFixture -ConfigOverrides $configOverrides
            $state = New-MergeState
            [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead -DirtyPaths @($dirtyPath))
            $result = Invoke-TestMerge -Fixture $fixture
            Assert-Equal 0 $result.ExitCode
            Assert-Equal 1 $state.Checks.Count " ($dirtyPath full check calls)"
            Assert-Contains $result.Report 'fake full check: exit 0'
        }
        finally
        {
            Remove-MergeFixture $fixture
        }
    }
}

function New-TestGateRound
{
    # Exports a synthetic review run (-Kept) or repair run (-Checks, -Findings) to <ReviewDir>\<Name>.md, so the gate
    # file is the one Export-ReviewFindings writes. The pins default to the caller's fixture: integration tip to source
    # head. -Base and -Head pin another range (a repair's base is the head the round before reviewed); -Exclude records
    # the review's excluded globs; -Escalation marks the run as one of an escalated repair's two; -PatchLimited records
    # whether Prepare-Review limited a bounded patch to some files (left out, as in a run prepared before the field).
    param([Parameter(Mandatory)][string]$ReviewDir, [Parameter(Mandatory)][string]$Name, [hashtable[]]$Kept = @(), [object[]]$Checks, [hashtable[]]$Findings = @(), [string]$Base, [string]$Head, [string[]]$Exclude = @(), [string]$Escalation, [Nullable[bool]]$PatchLimited)

    $runDir = Join-Path (Split-Path -Parent $ReviewDir) "runs\$Name"
    $run = if ($null -ne $Checks) { Write-TestReviewRun -RunDir $runDir -Checks $Checks -Findings $Findings } else { Write-TestReviewRun -RunDir $runDir -Kept $Kept }
    $fixtureVariable = Get-Variable -Name fixture -Scope 1 -ValueOnly -ErrorAction SilentlyContinue
    if ($fixtureVariable -and $fixtureVariable.Source -and $fixtureVariable.Repo)
    {
        $baseSha = if ($Base) { $Base } else { $fixtureVariable.PreTip }
        $headSha = if ($Head) { $Head } else { $fixtureVariable.SourceHead }
        $patch = Join-Path $runDir 'review.patch'
        $context = Join-Path $runDir 'context.md'
        Write-TestBytes -Path $patch -Text "review $Name`n"
        Write-TestBytes -Path $context -Text "base_sha: $baseSha`nhead_sha: $headSha`n"
        $pins = [ordered]@{
            target_kind = if ($null -ne $Checks) { 'repair' } else { 'branch' }
            repo_dir = $fixtureVariable.Source
            source_tree = $fixtureVariable.Source
            base_sha = $baseSha
            head_sha = $headSha
            context_path = $context
            patch_path = $patch
            patch_sha256 = (Get-FileHash -LiteralPath $patch -Algorithm SHA256).Hash.ToUpperInvariant()
            diff = [ordered]@{ path = $patch; exclude = [string[]]$Exclude }
            escalation = if ($Escalation) { $Escalation } else { $null }
        }
        if ($null -ne $PatchLimited)
        {
            $pins.patch_limited = [bool]$PatchLimited
        }

        [System.IO.File]::WriteAllText((Join-Path $run 'params.json'), ($pins | ConvertTo-Json -Depth 5))
    }

    return Export-ReviewFindings -RunDir $run -Out (Join-Path $ReviewDir "$Name.md")
}

function New-TestReviewDir
{
    param([Parameter(Mandatory)][string]$Root)

    $reviews = Join-Path $Root 'reviews\01'
    [void][System.IO.Directory]::CreateDirectory($reviews)
    return $reviews
}

function Assert-TestNothingMerged
{
    param([Parameter(Mandatory)][hashtable]$Fixture, [Parameter(Mandatory)][hashtable]$State)

    Assert-Equal $Fixture.PreTip (Get-TestRevision $Fixture.Repo)
    Assert-Equal $Fixture.SourceHead (Get-TestRevision $Fixture.Source)
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $Fixture.Repo '.git\MERGE_HEAD'))) 'MERGE_HEAD after a refused gate'
    Assert-Equal 0 $State.Checks.Count ' (full check calls)'
    Assert-Equal @() (Get-TestStatus $Fixture.Repo)
}

function Test-MergeTicketReviewGateStopsOnAnOpenBlockingFinding
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(
                @{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }
                @{ id = 'K02'; category = 'reuse'; verdict = 'CONFIRMED' }
            ))
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateOpen' -MessageLike '*1 open item(s) after round 1: K01 (blocking, 1.gate.json)*Nothing merged' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
        Assert-Throws { Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateOpen' -MessageLike '*K01 (blocking, 1.gate.json)*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateStopsOnAnUnresolvedDecideFinding
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'PLAUSIBLE' }))
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateOpen' -MessageLike '*1 open item(s) after round 1: K01 (decide, 1.gate.json)*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # The bounded repair reviewer could not confirm the disposition.
        [void](New-TestGateRound -ReviewDir $reviews -Name '2-repair' -Checks @([ordered]@{ id = 'K01'; verdict = 'UNCERTAIN'; evidence = 'the disposition is not provable' }))
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateOpen' -MessageLike '*1 open item(s) after round 2: K01 (check UNCERTAIN, 2-repair.gate.json)*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateStopsOnTestCoverageWithoutAFollowUp
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(
                @{ id = 'K01'; category = 'test-coverage'; verdict = 'CONFIRMED' }
                @{ id = 'K02'; category = 'reuse'; verdict = 'CONFIRMED' }
                @{ id = 'K03'; category = 'correctness'; verdict = 'CONFIRMED' }
            ))
        [void](New-TestGateRound -ReviewDir $reviews -Name '2-repair' -Checks @([ordered]@{ id = 'K03'; verdict = 'RESOLVED'; evidence = 'fixed' }))
        $output = & $script:PwshPath -NoProfile -File $script:IpeEntryPath Merge-Ticket -Integration $fixture.Repo -Source $fixture.Source -Id 01 -Feature demo -ConfigPath $fixture.Config -ReviewDir $reviews 2>&1
        Assert-Equal 1 $LASTEXITCODE
        $text = ($output | ForEach-Object { "$_" }) -join "`n"
        Assert-Contains $text 'test-coverage finding(s) K01 have no follow-up ticket'
        Assert-NotContains $text 'open item'
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateProceedsWhenSatisfied
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(
                @{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }
                @{ id = 'K02'; category = 'correctness'; verdict = 'PLAUSIBLE' }
                @{ id = 'K03'; category = 'test-coverage'; verdict = 'CONFIRMED' }
                @{ id = 'K04'; category = 'reuse'; verdict = 'CONFIRMED' }
                @{ id = 'K05'; category = 'conventions'; verdict = 'CONFIRMED' }
            ))
        [void](New-TestGateRound -ReviewDir $reviews -Name '2-repair' -Checks @(
                [ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'fixed' }
                [ordered]@{ id = 'K02'; verdict = 'RESOLVED'; evidence = 'the disposition holds' }
            ) -Findings @(@{ id = 'R1'; category = 'reuse'; verdict = 'CONFIRMED' }))
        [void](New-TestGateRound -ReviewDir $reviews -Name '2-full' -Kept @(
                @{ id = 'F01'; category = 'simplification'; verdict = 'PLAUSIBLE' }
                @{ id = 'F02'; category = 'conventions'; verdict = 'CONFIRMED' }
            ))
        # A file that is not a round's gate file is ignored.
        [System.IO.File]::WriteAllText((Join-Path $reviews 'notes.gate.json'), 'not json')

        Assert-Throws { Invoke-TestMerge -Fixture $fixture -FollowUpTicket 'issues/42' } -ErrorId 'Ipe.BadArguments' -MessageLike '-FollowUpTicket needs -ReviewDir*' | Out-Null
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews -FollowUpTicket "issues/42`nissues/43" } -ErrorId 'Ipe.BadArguments' -MessageLike '*single line*' | Out-Null
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir (Join-Path $dir 'missing') } -ErrorId 'Ipe.BadArguments' -MessageLike '*is not a directory' | Out-Null
        $empty = Join-Path $dir 'empty'
        [void][System.IO.Directory]::CreateDirectory($empty)
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $empty } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike 'no review gate file*' | Out-Null
        $bad = Join-Path $dir 'bad'
        [void][System.IO.Directory]::CreateDirectory($bad)
        [System.IO.File]::WriteAllText((Join-Path $bad '1.gate.json'), '{ "version": 2, "findings": [] }')
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $bad } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*is not a version 1 review gate file*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews -FollowUpTicket 'issues/42'
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'review gate: pass (round 2, 3 deferred, follow-up issues/42)' $result.Report[0]
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo 'HEAD^1')
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
        Assert-Equal 0 $state.Checks.Count ' (full check calls)'
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateRejectsPinsForAnotherHead
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $reviews = New-TestReviewDir -Root $dir
        $export = New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' })
        $gatePath = $export.GatePath
        $gate = [System.IO.File]::ReadAllText($gatePath) | ConvertFrom-Json
        $gate.review.head_sha = ('0' * 40)
        [System.IO.File]::WriteAllText($gatePath, ($gate | ConvertTo-Json -Depth 6))

        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*review.head_sha does not match params.json*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function New-TestTicketCommit
{
    # Commits -Text to -Path on the ticket branch, moves the fixture's SourceHead to the new commit and returns it.
    param([Parameter(Mandatory)][hashtable]$Fixture, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text, [string]$Message = 'fix(01): repair')

    Write-TestBytes -Path (Join-Path $Fixture.Source $Path) -Text $Text
    New-TempCommit -Repo $Fixture.Source -Message $Message
    $Fixture.SourceHead = Get-TestRevision $Fixture.Source
    return $Fixture.SourceHead
}

function Invoke-TestTicketSync
{
    # Brings the integration tip into the ticket branch with the real Sync-Integration and moves the fixture's SourceHead.
    param([Parameter(Mandatory)][hashtable]$Fixture)

    $result = Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
        Sync-Integration -Worktree $Fixture.Source -Integration $Fixture.Repo -ConfigPath $Fixture.Config
    }
    Assert-Equal 0 $result.ExitCode ' (Sync-Integration)'
    $Fixture.SourceHead = Get-TestRevision $Fixture.Source
    return $Fixture.SourceHead
}

$script:TestCalcRepaired = "class Calc`r`n{`r`n    int Add(int a, int b) => a + b; // checked`r`n    int Sub(int a, int b) => a - b; // repaired`r`n}`r`n"

function Test-MergeTicketReviewGateAcceptsARepairChainedToTheFullReview
{
    # Round 1 reviews the ticket in full; round 2 is the bounded repair review of the fix, whose base is the head round 1
    # reviewed and not the integration tip. Both merge modes accept that chain.
    Import-IpeForTest
    Install-MergeSeams
    foreach ($mode in @('merge', 'fast-forward'))
    {
        $fixture = $null
        $dir = New-TempDir
        try
        {
            $fixture = New-MergeFixture
            $state = New-MergeState
            $reviewed = $fixture.SourceHead
            $reviews = New-TestReviewDir -Root $dir
            [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }))
            $repaired = New-TestTicketCommit -Fixture $fixture -Path 'src\Calc.cs' -Text $script:TestCalcRepaired
            [void](New-TestGateRound -ReviewDir $reviews -Name '2-repair' -Base $reviewed -Head $repaired -Checks @([ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'fixed' }))
            [void](Write-ImplementerRecord -Fixture $fixture -Head $repaired)
            $result = if ($mode -eq 'merge') { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } else { Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews }
            Assert-Equal 0 $result.ExitCode " ($mode)"
            Assert-Equal 'review gate: pass (round 2, 0 deferred, follow-up none needed)' $result.Report[0] " ($mode)"
            Assert-Equal $repaired (Get-TestRevision $fixture.Repo $(if ($mode -eq 'merge') { 'HEAD^2' } else { 'HEAD' })) " ($mode)"
        }
        finally
        {
            Remove-MergeFixture $fixture
            Remove-TempDir $dir
        }
    }
}

function Test-MergeTicketReviewGateRefusesARepairThatDoesNotContinueTheLastReview
{
    # Round 1 reviewed head A; two commits later a bounded repair review covers only the second. The first is unreviewed.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        $unreviewed = New-TestTicketCommit -Fixture $fixture -Path 'src\Extra.cs' -Text "class Extra { }`r`n" -Message 'feat(01): add Extra'
        $repaired = New-TestTicketCommit -Fixture $fixture -Path 'src\Calc.cs' -Text $script:TestCalcRepaired
        [void](New-TestGateRound -ReviewDir $reviews -Name '2-repair' -Base $unreviewed -Head $repaired -Checks @([ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'fixed' }))
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*2-repair.gate.json reviews from $unreviewed, which is neither the head round 1 reviewed ($reviewed) nor on the integration branch*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
        Assert-Throws { Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*2-repair.gate.json reviews from*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateAcceptsASyncThatLeavesTheReviewedFilesAlone
{
    # RULES-BASE order: review, then Sync-Integration, then merge. The integration branch moved in a file the ticket does
    # not touch, so the review still covers what merges, although the branch head is now the sync merge commit.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $fork = Get-TestRevision $fixture.Repo 'main~1'
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $fork -Head $reviewed -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        $synced = Invoke-TestTicketSync -Fixture $fixture
        Assert-Equal @($reviewed, $fixture.PreTip) @((Get-TestRevision $fixture.Source 'HEAD^1'), (Get-TestRevision $fixture.Source 'HEAD^2'))
        [void](Write-ImplementerRecord -Fixture $fixture -Head $synced)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'review gate: pass (round 1, 1 deferred, follow-up none needed)' $result.Report[0]
        Assert-Equal @($fixture.PreTip, $synced) @((Get-TestRevision $fixture.Repo 'HEAD^1'), (Get-TestRevision $fixture.Repo 'HEAD^2'))
        Assert-Equal 0 $state.Checks.Count ' (the post-sync full-check record is reused)'
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateAcceptsAFastForwardOntoAMovedTip
{
    # The review was cut from the old tip; -FastForwardOnly rebases onto the new one. The moved commits touch no reviewed file.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState
        $fork = Get-TestRevision $fixture.Repo 'main~1'
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $fork -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        $result = Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'review gate: pass (round 1, 1 deferred, follow-up none needed)' $result.Report[0]
        Assert-Equal $fixture.SourceHead $result.RebasedFrom
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo 'HEAD~1')
        Assert-Equal (Get-TestRevision $fixture.Source) (Get-TestRevision $fixture.Repo)
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateRefusesWhenIntegrationChangedAReviewedFile
{
    # The integration branch changed src/Calc.cs, which the review covered. Unsynced, the merge would combine the two
    # changes unreviewed. Synced with the ticket's side kept, the file is as reviewed but now overwrites the other change.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture -Conflict
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $fork = Get-TestRevision $fixture.Repo 'main~1'
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $fork -Head $reviewed -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*the integration branch differs from where the review started in file(s) the ticket changes: src/Calc.cs*Sync-Integration*Prepare-Review -Base $($fixture.PreTip) -Head*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
        Assert-Throws { Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*the integration branch differs from where the review started in file(s) the ticket changes: src/Calc.cs*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', 'merge', '-q', '--no-ff', '--no-edit', '-X', 'ours', 'main') | Out-Null
        }
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        Assert-Equal @() @(Invoke-TestGit -Repo $fixture.Source -Arguments @('diff', '--name-only', $reviewed, 'HEAD', '--', 'src/Calc.cs')) ' (the sync kept the reviewed Calc.cs)'
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*the integration branch differs from where the review started in file(s) the ticket changes: src/Calc.cs*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # The remedy the message names: a full review of the synced branch, cut from the integration tip.
        [void](New-TestGateRound -ReviewDir $reviews -Name '2' -Kept @(@{ id = 'F01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'review gate: pass (round 2, 1 deferred, follow-up none needed)' $result.Report[0]
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateRefusesAFileInAFolderTheIntegrationBranchRenamed
{
    # The ticket added src/Billing/New.cs and was reviewed; the integration branch then renamed src/Billing to
    # src/Payments. No path list names New.cs on the integration side, yet git's merge stops on it (or, with
    # merge.directoryRenames=true, moves it to src/Payments), so it would land where or as no round showed it.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Billing\Old.cs') -Text "class Old { }`r`n"
        New-TempCommit -Repo $fixture.Repo -Message 'feat(00): billing'
        $start = Get-TestRevision $fixture.Repo
        [void](Invoke-TestTicketSync -Fixture $fixture)
        $reviewed = New-TestTicketCommit -Fixture $fixture -Path 'src\Billing\New.cs' -Text "class New { }`r`n" -Message 'feat(01): new billing class'
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $start -Head $reviewed -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        Invoke-TestGit -Repo $fixture.Repo -Arguments @('mv', 'src/Billing', 'src/Payments') | Out-Null
        New-TempCommit -Repo $fixture.Repo -Message 'refactor(00): billing is payments'
        $fixture.PreTip = Get-TestRevision $fixture.Repo
        $merge = Invoke-IpePrivate -ScriptBlock {
            param([string]$Tree, [string]$Ours, [string]$Theirs)
            Invoke-Git -Worktree $Tree -Arguments @('merge-tree', '--write-tree', '--name-only', '--no-messages', $Ours, $Theirs) -AllowExitCodes @(1)
        } -ArgumentList @($fixture.Repo, $fixture.PreTip, $reviewed)
        Assert-Equal @('src/Payments/New.cs') @($merge.Lines | Select-Object -Skip 1 | Where-Object { $_ }) ' (git stops on the file the rename would move)'

        $message = '*file(s) the ticket changes: src/Billing/New.cs; the integration branch removed or renamed the folder(s) src/Billing holding file(s) the ticket changes*With the integration tip merged into the ticket branch*the rounds need a full review*'
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike $message | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
        Assert-Throws { Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike $message | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # Synced with git moving the file cleanly: the move is still unreviewed, clean merge or not.
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', '-c', 'merge.directoryRenames=true', 'merge', '-q', '--no-ff', '--no-edit', 'main') | Out-Null
        }
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Source 'src\Payments\New.cs')) 'src\Payments\New.cs after the sync'
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike $message | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # The remedy the message names: a full review of the synced branch, cut from the integration tip.
        [void](New-TestGateRound -ReviewDir $reviews -Name '2' -Kept @())
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo 'src\Payments\New.cs')) 'src\Payments\New.cs after the merge'
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateRefusesAnIntegrationFileInAFolderTheTicketRenamed
{
    # The mirror of the test above: the ticket renamed src/Billing to src/Payments and was reviewed; the integration
    # branch then added src/Billing/Extra.cs. No path list of the ticket names Extra.cs, yet git's merge stops on it (or,
    # with merge.directoryRenames=true, moves it to src/Payments), so it would land where or as no round showed it.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Billing\Old.cs') -Text "class Old { }`r`n"
        New-TempCommit -Repo $fixture.Repo -Message 'feat(00): billing'
        $start = Get-TestRevision $fixture.Repo
        [void](Invoke-TestTicketSync -Fixture $fixture)
        Invoke-TestGit -Repo $fixture.Source -Arguments @('mv', 'src/Billing', 'src/Payments') | Out-Null
        New-TempCommit -Repo $fixture.Source -Message 'refactor(01): billing is payments'
        $reviewed = Get-TestRevision $fixture.Source
        $fixture.SourceHead = $reviewed
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $start -Head $reviewed -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Billing\Extra.cs') -Text "class Extra { }`r`n"
        New-TempCommit -Repo $fixture.Repo -Message 'feat(00): extra billing class'
        $fixture.PreTip = Get-TestRevision $fixture.Repo
        $merge = Invoke-IpePrivate -ScriptBlock {
            param([string]$Tree, [string]$Ours, [string]$Theirs)
            Invoke-Git -Worktree $Tree -Arguments @('merge-tree', '--write-tree', '--name-only', '--no-messages', $Ours, $Theirs) -AllowExitCodes @(1)
        } -ArgumentList @($fixture.Repo, $fixture.PreTip, $reviewed)
        Assert-Equal @('src/Payments/Extra.cs') @($merge.Lines | Select-Object -Skip 1 | Where-Object { $_ }) ' (git stops on the file the rename would move)'

        $message = '*file(s) the ticket changes: src/Billing/Extra.cs; the ticket removed or renamed the folder(s) src/Billing, and the integration branch added file(s) there*With the integration tip merged into the ticket branch*the rounds need a full review*'
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike $message | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
        Assert-Throws { Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike $message | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # Synced with git moving the file cleanly: the move is still unreviewed, clean merge or not.
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', '-c', 'merge.directoryRenames=true', 'merge', '-q', '--no-ff', '--no-edit', 'main') | Out-Null
        }
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Source 'src\Payments\Extra.cs')) 'src\Payments\Extra.cs after the sync'
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike $message | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # The remedy the message names: a full review of the synced branch, cut from the integration tip.
        [void](New-TestGateRound -ReviewDir $reviews -Name '2' -Kept @())
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo 'src\Payments\Extra.cs')) 'src\Payments\Extra.cs after the merge'
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-ReviewGateReadsPathsGitQuotes
{
    # git C-quotes a path holding a double quote even with core.quotepath=off. The gate reads its path lists
    # NUL-separated, so a file the review excluded keeps matching its exclude under such a name: a later commit to it does
    # not count as unreviewed, and a conflict in it does not stop a clean merge of the shared file beside it. NTFS cannot
    # hold the name, so the commits are built with git plumbing and the gate is called directly.
    Import-IpeForTest
    $repo = New-TempRepo
    $blobs = New-TempDir
    try
    {
        $lock = 'gen/a"b.lock'
        $shared = 'src/Shared.txt'
        $text = (1..9 | ForEach-Object { "line $_" }) -join "`n"
        $plumbing = @('-c', 'core.protectNTFS=false')
        $commit = {
            param([string]$From, [string[]]$Parents, [hashtable]$Files)

            $read = if ($From) { @('read-tree', $From) } else { @('read-tree', '--empty') }
            Invoke-TestGit -Repo $repo -Arguments ($plumbing + $read) | Out-Null
            foreach ($path in $Files.Keys)
            {
                $file = Join-Path $blobs ([guid]::NewGuid().ToString('N'))
                Write-TestBytes -Path $file -Text $Files[$path]
                $blob = [string](Invoke-TestGit -Repo $repo -Arguments @('hash-object', '-w', '--no-filters', $file))
                Invoke-TestGit -Repo $repo -Arguments ($plumbing + @('update-index', '--add', '--cacheinfo', "100644,$blob,$path")) | Out-Null
            }

            $tree = [string](Invoke-TestGit -Repo $repo -Arguments ($plumbing + @('write-tree')))
            $parentArguments = [string[]]@($Parents | ForEach-Object { '-p', $_ })
            return [string](Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
                    Invoke-TestGit -Repo $repo -Arguments (@('commit-tree', $tree) + $parentArguments + @('-m', 'plumbing'))
                })
        }
        $gate = {
            param([string]$Tip, [string]$Source)

            $record = [pscustomobject]@{ kind = 'full'; review = [pscustomobject]@{ head_sha = $reviewed; base_sha = $start; source_tree = $repo } }
            $rounds = @([pscustomobject]@{ Round = 1; Name = '1.gate.json'; Record = $record; Exclude = [string[]]@('*.lock'); PatchLimited = $false })
            Invoke-IpePrivate -ScriptBlock {
                param([object[]]$Rounds, [string]$Tree, [string]$IntegrationTip, [string]$SourceHead)
                Assert-IpeReviewCoversMerge -Rounds $Rounds -SourceTree $Tree -IntegrationTip $IntegrationTip -SourceHead $SourceHead
            } -ArgumentList @($rounds, $repo, $Tip, $Source)
        }

        $start = & $commit '' @() @{ $shared = "$text`n"; $lock = "v0`n" }
        $reviewed = & $commit $start @($start) @{ $shared = "$($text.Replace('line 1', 'line 1 ticket'))`n"; $lock = "v1`n" }
        Assert-Contains (@(Invoke-TestGit -Repo $repo -Arguments @('-c', 'core.quotepath=off', 'diff', '--name-only', $start, $reviewed)) -join '|') '"gen/a\"b.lock"' ' (git quotes the name)'

        # A commit after the review that changes only the excluded file.
        $relocked = & $commit $reviewed @($reviewed) @{ $lock = "v1b`n" }
        & $gate $start $relocked

        # The integration branch changes the other end of the shared file and the lock file; the sync merges the shared
        # file cleanly and resolves the lock file's conflict by hand.
        $tip = & $commit $start @($start) @{ $shared = "$($text.Replace('line 9', 'line 9 integration'))`n"; $lock = "v2`n" }
        $merged = $text.Replace('line 1', 'line 1 ticket').Replace('line 9', 'line 9 integration')
        $synced = & $commit $relocked @($relocked, $tip) @{ $shared = "$merged`n"; $lock = "v3`n" }
        & $gate $tip $synced

        # An edit of the shared file on top of the sync is still refused.
        $edited = & $commit $synced @($synced) @{ $shared = "$merged`nline 10`n" }
        Assert-Throws { & $gate $tip $edited } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*src/Shared.txt*' | Out-Null
    }
    finally
    {
        Remove-TempDir $blobs
        Remove-TempDir $repo
    }
}

function Test-MergeTicketReviewGateRefusesACommitAfterTheLastReview
{
    # A commit after the last reviewed head is unreviewed, unless every file it changes is one the review excluded.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Exclude @('*.lock') -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        [void](New-TestTicketCommit -Fixture $fixture -Path 'deps.lock' -Text "locked`n" -Message 'chore(01): lock')
        $late = New-TestTicketCommit -Fixture $fixture -Path 'src\Calc.cs' -Text $script:TestCalcRepaired
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*file(s) the ticket changes differ between the last reviewed head $reviewed and the source head: src/Calc.cs. *Prepare-Review -PriorRunDir*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
        Assert-Throws { Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*differ between the last reviewed head*src/Calc.cs*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # With the Calc.cs change reverted, only the excluded lock file differs from the reviewed head.
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', 'revert', '--no-edit', $late) | Out-Null
        }
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateRefusesAHandRebaseThatKeptTheTicketSide
{
    # The integration branch changed src/Calc.cs; the ticket is rebased by hand with the conflict resolved to its own
    # side. An escalated round then pins the old head as its base: its full patch still starts at the old fork point and
    # shows Calc.cs as the first round did, so no round saw the other change being overwritten.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture -Conflict
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $fork = Get-TestRevision $fixture.Repo 'main~1'
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $fork -Head $reviewed -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        Use-TestEnvironment -Variables (Get-TestFastForwardEnvironment) -ScriptBlock {
            Invoke-TestGit -Repo $fixture.Source -Arguments @('rebase', '-q', '-X', 'theirs', 'main') | Out-Null
        }
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Source 'HEAD~1') ' (the ticket sits on the integration tip)'
        Assert-Equal @() @(Invoke-TestGit -Repo $fixture.Source -Arguments @('diff', '--name-only', $reviewed, 'HEAD', '--', 'src/Calc.cs')) ' (the rebase kept the reviewed Calc.cs)'
        [void](New-TestGateRound -ReviewDir $reviews -Name '2-full' -Base $reviewed -Kept @())
        [void](New-TestGateRound -ReviewDir $reviews -Name '2-repair' -Base $reviewed -Checks @([ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'fixed' }))
        Assert-Throws { Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*the integration branch differs from where the review started in file(s) the ticket changes: src/Calc.cs*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*the integration branch differs from where the review started*src/Calc.cs*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateRefusesAReviewCutFromBeforeAChangeTheTicketUndoes
{
    # The ticket merged the integration tip, then put src/Other.cs back as it was before the tip changed it. A review
    # cut from the old fork point shows no change to Other.cs, yet merging would undo the integration branch's change.
    # A full review cut from the tip shows it and passes.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState
        $fork = Get-TestRevision $fixture.Repo 'main~1'
        [void](Invoke-TestTicketSync -Fixture $fixture)
        $head = New-TestTicketCommit -Fixture $fixture -Path 'src\Other.cs' -Text "class Other`r`n{`r`n    int Twice(int a) => a * 2;`r`n}`r`n" -Message 'fix(01): drop Thrice'
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $fork -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*the integration branch differs from where the review started in file(s) the ticket changes: src/Other.cs*Prepare-Review -Base $($fixture.PreTip) -Head*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        [void](New-TestGateRound -ReviewDir $reviews -Name '2' -Kept @(@{ id = 'F01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        [void](Write-ImplementerRecord -Fixture $fixture -Head $head)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $head (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateIgnoresExcludesOfRoundsBeforeTheAnchor
{
    # Round 1 excluded *.lock; round 2 is a fresh full review without excludes, so it alone decides what is covered.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Exclude @('*.lock') -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        [void](New-TestGateRound -ReviewDir $reviews -Name '2' -Kept @(@{ id = 'F01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        [void](New-TestTicketCommit -Fixture $fixture -Path 'deps.lock' -Text "locked`n" -Message 'chore(01): lock')
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*differ between the last reviewed head $reviewed and the source head: deps.lock*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # A recorded exclude that is not a wildcard pattern is refused as such, not as a PowerShell error.
        [void](New-TestGateRound -ReviewDir $reviews -Name '3' -Exclude @('src/[gen*') -Kept @())
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*the exclude 'src/[[]gen[*]', which is not a valid wildcard pattern*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateRefusesACrissCrossMerge
{
    # The integration branch merged the ticket commit and the ticket merged the older integration commit with -s ours:
    # two merge bases, so a three-dot review patch and the gate would each pick one and miss what the merge reverts.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState
        $moved = $fixture.PreTip
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $fixture.Repo -Arguments @('-c', 'commit.gpgsign=false', 'merge', '-q', '--no-ff', '--no-edit', 'ticket/01') | Out-Null
            Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', 'merge', '-q', '-s', 'ours', '--no-edit', $moved) | Out-Null
        }
        $fixture.PreTip = Get-TestRevision $fixture.Repo
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        Assert-Equal 2 @(Invoke-TestGit -Repo $fixture.Repo -Arguments @('merge-base', '--all', $fixture.PreTip, $fixture.SourceHead)).Count ' (merge bases)'
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*have 2 merge bases*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateDoesNotTrustTheBoundedRunOfAnEscalatedRepair
{
    # The ticket merged a branch that is not on the integration branch, then fixed a finding. The rounds below are
    # written as if that merge were a sync (Prepare-Review asks the -Integration tree and does not take it for one): the
    # bounded run's patch is limited to the fix's files (patch_limited) and the full run starts at the merged branch's
    # tip, so neither shows src/Foreign.cs. The limited bounded run must not carry the round, alone or as its anchor.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        Invoke-TestGit -Repo $fixture.Source -Arguments @('checkout', '-q', '-b', 'foreign', 'main') | Out-Null
        Write-TestBytes -Path (Join-Path $fixture.Source 'src\Foreign.cs') -Text "class Foreign { }`r`n"
        New-TempCommit -Repo $fixture.Source -Message 'feat(99): foreign work'
        $foreign = Get-TestRevision $fixture.Source
        Invoke-TestGit -Repo $fixture.Source -Arguments @('checkout', '-q', 'ticket/01') | Out-Null
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', 'merge', '-q', '--no-ff', '--no-edit', 'foreign') | Out-Null
        }
        $repaired = New-TestTicketCommit -Fixture $fixture -Path 'src\Calc.cs' -Text $script:TestCalcRepaired
        $resolved = @([ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'fixed' })

        # Only the bounded run was exported: it links to round 1, but its patch is not the whole range.
        $alone = New-TestReviewDir -Root (Join-Path $dir 'alone')
        [void](New-TestGateRound -ReviewDir $alone -Name '1' -Head $reviewed -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        [void](New-TestGateRound -ReviewDir $alone -Name '2-repair' -Base $reviewed -Escalation 'base-changed' -PatchLimited $true -Checks $resolved)
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $alone } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*2-repair.gate.json is a bounded repair review whose patch Prepare-Review limited to the repair's own files*export that run*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # Both runs, prepared from the fork: the bounded run's base is on the integration branch, yet it does not anchor,
        # and the full run starts at the foreign tip, which no round reviewed up to.
        $both = New-TestReviewDir -Root (Join-Path $dir 'both')
        [void](New-TestGateRound -ReviewDir $both -Name '1' -Head $reviewed -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        [void](New-TestGateRound -ReviewDir $both -Name '2-repair' -Escalation 'base-changed' -PatchLimited $true -Checks $resolved)
        [void](New-TestGateRound -ReviewDir $both -Name '2-full' -Base $foreign -Escalation 'base-changed' -Kept @())
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $both } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*2-full.gate.json reviews from $foreign, which is neither the head round 1 reviewed ($reviewed) nor on the integration branch*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # A full review cut from the tip shows src/Foreign.cs and carries the merge.
        [void](New-TestGateRound -ReviewDir $both -Name '3' -Kept @())
        [void](Write-ImplementerRecord -Fixture $fixture -Head $repaired)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $both
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $repaired (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateCountsABoundedRunWhosePatchIsComplete
{
    # The gate reads patch_limited from params.json instead of guessing from the escalation: the bounded run of an
    # outside-files escalation holds the whole repair range, so it links to round 1 on its own. A run prepared before
    # Prepare-Review recorded the field counts as limited when it belongs to an escalated repair.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $resolved = @([ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'fixed' })
        $repaired = New-TestTicketCommit -Fixture $fixture -Path 'src\Extra.cs' -Text "class Extra { }`r`n" -Message 'fix(01): add Extra'

        $legacy = New-TestReviewDir -Root (Join-Path $dir 'legacy')
        [void](New-TestGateRound -ReviewDir $legacy -Name '1' -Head $reviewed -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        [void](New-TestGateRound -ReviewDir $legacy -Name '2-repair' -Base $reviewed -Escalation 'outside-files' -Checks $resolved)
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $legacy } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*2-repair.gate.json is a bounded repair review whose patch Prepare-Review limited*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        $reviews = New-TestReviewDir -Root (Join-Path $dir 'complete')
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Head $reviewed -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        [void](New-TestGateRound -ReviewDir $reviews -Name '2-repair' -Base $reviewed -Escalation 'outside-files' -PatchLimited $false -Checks $resolved)
        [void](Write-ImplementerRecord -Fixture $fixture -Head $repaired)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'review gate: pass (round 2, 0 deferred, follow-up none needed)' $result.Report[0]
        Assert-Equal $repaired (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateAcceptsAnEscalatedRoundAfterARewrittenFix
{
    # Round 2 reviewed the fix; the fix commit was then amended, so the escalated round 3 pins the old fix as its base
    # and its full patch starts at the head round 1 reviewed. That continues round 1, and round 2 no longer matters. A
    # full run that starts where no round ended is refused.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $resolved = @([ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'fixed' })
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        $repaired = New-TestTicketCommit -Fixture $fixture -Path 'src\Calc.cs' -Text $script:TestCalcRepaired
        [void](New-TestGateRound -ReviewDir $reviews -Name '2' -Base $reviewed -Checks $resolved)
        Write-TestBytes -Path (Join-Path $fixture.Source 'src\Calc.cs') -Text $script:TestCalcRepaired.Replace('// repaired', '// repaired again')
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $fixture.Source -Arguments @('add', '-A') | Out-Null
            Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', 'commit', '-q', '--amend', '-m', 'fix(01): repair again') | Out-Null
        }
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        Assert-Equal $reviewed (Get-TestRevision $fixture.Source 'HEAD~1') ' (the amended fix sits on the reviewed head)'

        # The full run alone, from a base that is not the round before: its start is a head nobody reviewed up to.
        $stray = New-TestReviewDir -Root (Join-Path $dir 'stray')
        [void](New-TestGateRound -ReviewDir $stray -Name '1' -Base $repaired -Head $repaired -Checks $resolved)
        [void](New-TestGateRound -ReviewDir $stray -Name '2-full' -Base $repaired -Escalation 'base-changed' -Kept @())
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $stray } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*2-full.gate.json is a full review whose base $repaired is not an ancestor of the head it reviewed, so its patch starts at $reviewed, where no round ended*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        [void](New-TestGateRound -ReviewDir $reviews -Name '3-full' -Base $repaired -Escalation 'base-changed' -Kept @())
        [void](New-TestGateRound -ReviewDir $reviews -Name '3-repair' -Base $repaired -Escalation 'base-changed' -Checks $resolved)
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'review gate: pass (round 3, 0 deferred, follow-up none needed)' $result.Report[0]
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateAcceptsRealPrepareReviewRoundsThroughASync
{
    # The documented flow with no synthetic pins: Prepare-Review (full), export, fix, Prepare-Review (bounded repair),
    # export, Sync-Integration onto a moved tip, Merge-Ticket.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $fork = Get-TestRevision $fixture.Repo 'main~1'
        $reviews = New-TestReviewDir -Root $dir
        $review = @{ Repo = $fixture.Source; KiroHome = (Join-Path $dir 'kiro'); StateRoot = (Join-Path $dir 'state') }

        $full = Invoke-TestPrepareReview -Fixture $review -Arguments @{ Base = $fork; Head = $reviewed; Label = 't01'; Scope = 'ticket criteria' }
        [void](Write-TestReviewRun -RunDir $full.RunDir -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        $report = Join-Path $reviews '1.md'
        [void](Export-ReviewFindings -RunDir $full.RunDir -Out $report)

        $repaired = New-TestTicketCommit -Fixture $fixture -Path 'src\Calc.cs' -Text $script:TestCalcRepaired
        $repair = Invoke-TestPrepareReview -Fixture $review -Arguments @{
            Base = $reviewed; Head = $repaired; Label = 't01r'; Scope = 'repair IDs'; PriorRunDir = $full.RunDir; PriorReport = $report; FindingIds = @('K01')
        }
        [void](Write-TestReviewRun -RunDir $repair.RunDir -Checks @([ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'fixed' }))
        [void](Export-ReviewFindings -RunDir $repair.RunDir -Out (Join-Path $reviews '2.md'))
        $gate = [System.IO.File]::ReadAllText((Join-Path $reviews '2.gate.json')) | ConvertFrom-Json
        Assert-Equal @('repair', $reviewed, $repaired) @($gate.kind, $gate.review.base_sha, $gate.review.head_sha)

        $synced = Invoke-TestTicketSync -Fixture $fixture
        [void](Write-ImplementerRecord -Fixture $fixture -Head $synced)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'review gate: pass (round 2, 0 deferred, follow-up none needed)' $result.Report[0]
        Assert-Equal @($fixture.PreTip, $synced) @((Get-TestRevision $fixture.Repo 'HEAD^1'), (Get-TestRevision $fixture.Repo 'HEAD^2'))
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

$script:TestRoutes = (@('a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i') | ForEach-Object { "route $_;" }) -join "`r`n"

function New-TestSharedFileHistory
{
    # A file both sides change, far enough apart for git to merge it: main gains src/Routes.cs, the ticket syncs it in
    # and changes its first line (the head to review), then main changes its last line. Returns where the review starts
    # (Start) and the head it reviews (Reviewed); the fixture's PreTip and SourceHead follow the two branches.
    param([Parameter(Mandatory)][hashtable]$Fixture)

    Write-TestBytes -Path (Join-Path $Fixture.Repo 'src\Routes.cs') -Text "$script:TestRoutes`r`n"
    New-TempCommit -Repo $Fixture.Repo -Message 'feat(00): routes'
    $start = Get-TestRevision $Fixture.Repo
    [void](Invoke-TestTicketSync -Fixture $Fixture)
    $reviewed = New-TestTicketCommit -Fixture $Fixture -Path 'src\Routes.cs' -Text "$($script:TestRoutes.Replace('route a;', 'route a2;'))`r`n" -Message 'feat(01): route a2'
    Write-TestBytes -Path (Join-Path $Fixture.Repo 'src\Routes.cs') -Text "$($script:TestRoutes.Replace('route i;', 'route i2;'))`r`n"
    New-TempCommit -Repo $Fixture.Repo -Message 'feat(00): route i2'
    $Fixture.PreTip = Get-TestRevision $Fixture.Repo
    return @{ Start = $start; Reviewed = $reviewed }
}

function Test-MergeTicketReviewGateAcceptsACleanMergeInASharedFile
{
    # Another ticket changed a file this ticket changes too. Unsynced, the gate asks for the sync. Once the tip is in the
    # ticket branch and the file is exactly git's automatic merge of the reviewed head and the tip, no new review is
    # needed: by Sync-Integration for a merge, by a rebase onto the tip for a fast-forward.
    Import-IpeForTest
    Install-MergeSeams
    foreach ($mode in @('merge', 'fast-forward'))
    {
        $fixture = $null
        $dir = New-TempDir
        try
        {
            $fixture = New-MergeFixture
            $state = New-MergeState
            $history = New-TestSharedFileHistory -Fixture $fixture
            $reviews = New-TestReviewDir -Root $dir
            [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $history.Start -Head $history.Reviewed -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
            $refused = if ($mode -eq 'merge') { { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } } else { { Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews } }
            Assert-Throws $refused -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*the integration branch differs from where the review started in file(s) the ticket changes: src/Routes.cs. Merge the integration tip into the ticket branch (Sync-Integration*without a conflict*' | Out-Null
            Assert-TestNothingMerged -Fixture $fixture -State $state

            if ($mode -eq 'merge')
            {
                [void](Invoke-TestTicketSync -Fixture $fixture)
            }
            else
            {
                Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
                    Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', 'rebase', '-q', 'main') | Out-Null
                }
                $fixture.SourceHead = Get-TestRevision $fixture.Source
            }

            [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
            $result = if ($mode -eq 'merge') { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } else { Invoke-TestFastForward -Fixture $fixture -ReviewDir $reviews }
            Assert-Equal 0 $result.ExitCode " ($mode)"
            Assert-Equal 'review gate: pass (round 1, 1 deferred, follow-up none needed)' $result.Report[0] " ($mode)"
            Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo $(if ($mode -eq 'merge') { 'HEAD^2' } else { 'HEAD' })) " ($mode)"
            $landed = [System.IO.File]::ReadAllText((Join-Path $fixture.Repo 'src\Routes.cs'))
            Assert-Contains $landed 'route a2;' " ($mode)"
            Assert-Contains $landed 'route i2;' " ($mode)"
        }
        finally
        {
            Remove-MergeFixture $fixture
            Remove-TempDir $dir
        }
    }
}

function Test-MergeTicketReviewGateRefusesAnEditOnTopOfACleanMerge
{
    # The sync merged the shared file cleanly, but a later commit edited it again: the file is no longer git's
    # automatic merge, so it needs a review. A full review cut from the tip covers it.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $history = New-TestSharedFileHistory -Fixture $fixture
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $history.Start -Head $history.Reviewed -Kept @(@{ id = 'K01'; category = 'reuse'; verdict = 'CONFIRMED' }))
        [void](Invoke-TestTicketSync -Fixture $fixture)
        $merged = [System.IO.File]::ReadAllText((Join-Path $fixture.Source 'src\Routes.cs'))
        [void](New-TestTicketCommit -Fixture $fixture -Path 'src\Routes.cs' -Text $merged.Replace('route e;', 'route e2;') -Message 'fix(01): route e2')
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*file(s) the ticket changes: src/Routes.cs, and the source head does not hold git's automatic merge of the last reviewed head $($history.Reviewed) and $($fixture.PreTip) for them*Prepare-Review -Base $($fixture.PreTip) -Head*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        [void](New-TestGateRound -ReviewDir $reviews -Name '2' -Kept @())
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateKeepsTheLaterCommitMessageBesideACleanMerge
{
    # After a clean sync of the shared file, a commit changes another file of the ticket. The shared file is accepted;
    # the other file is a commit after the last review and is reported as that.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $history = New-TestSharedFileHistory -Fixture $fixture
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $history.Start -Head $history.Reviewed -Kept @())
        [void](Invoke-TestTicketSync -Fixture $fixture)
        [void](New-TestTicketCommit -Fixture $fixture -Path 'src\Calc.cs' -Text $script:TestCalcRepaired)
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*differ between the last reviewed head $($history.Reviewed) and the source head: src/Calc.cs. *" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateFollowsARenameThroughACleanMerge
{
    # The ticket renamed and edited the shared file; the integration branch edited it under its old name. Git's merge
    # carries that edit to the new name, which the integration branch itself never touched. That merge is accepted; a
    # later commit that puts the renamed file back as reviewed drops the integration change and is refused.
    Import-IpeForTest
    Install-MergeSeams
    foreach ($undo in @($false, $true))
    {
        $fixture = $null
        $dir = New-TempDir
        try
        {
            $fixture = New-MergeFixture
            $state = New-MergeState
            Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Routes.cs') -Text "$script:TestRoutes`r`n"
            New-TempCommit -Repo $fixture.Repo -Message 'feat(00): routes'
            $start = Get-TestRevision $fixture.Repo
            [void](Invoke-TestTicketSync -Fixture $fixture)
            Invoke-TestGit -Repo $fixture.Source -Arguments @('mv', 'src/Routes.cs', 'src/Paths.cs') | Out-Null
            $renamed = "$($script:TestRoutes.Replace('route a;', 'route a2;'))`r`n"
            $reviewed = New-TestTicketCommit -Fixture $fixture -Path 'src\Paths.cs' -Text $renamed -Message 'feat(01): paths'
            Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Routes.cs') -Text "$($script:TestRoutes.Replace('route i;', 'route i2;'))`r`n"
            New-TempCommit -Repo $fixture.Repo -Message 'feat(00): route i2'
            $fixture.PreTip = Get-TestRevision $fixture.Repo
            $reviews = New-TestReviewDir -Root $dir
            [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $start -Head $reviewed -Kept @())
            [void](Invoke-TestTicketSync -Fixture $fixture)
            Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $fixture.Source 'src\Paths.cs'))) 'route i2;' ' (the sync carried the integration edit to the new name)'
            if ($undo)
            {
                [void](New-TestTicketCommit -Fixture $fixture -Path 'src\Paths.cs' -Text $renamed -Message 'fix(01): paths as reviewed')
                Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*file(s) the ticket changes: src/Paths.cs, and the source head does not hold git's automatic merge*" | Out-Null
                Assert-TestNothingMerged -Fixture $fixture -State $state
                continue
            }

            [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
            $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
            Assert-Equal 0 $result.ExitCode
            Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo 'src\Routes.cs'))) 'src\Routes.cs after the merge'
        }
        finally
        {
            Remove-MergeFixture $fixture
            Remove-TempDir $dir
        }
    }
}

function Test-MergeTicketReviewGateKeepsACleanMergeWhenTheTipMovesOn
{
    # After the clean sync the integration branch moves again. In a file the ticket does not change, the accepted merge
    # stands and no second sync is needed. In the shared file, the new change is not in the ticket branch yet.
    Import-IpeForTest
    Install-MergeSeams
    foreach ($again in @('src\Other.cs', 'src\Routes.cs'))
    {
        $fixture = $null
        $dir = New-TempDir
        try
        {
            $fixture = New-MergeFixture
            $state = New-MergeState
            $history = New-TestSharedFileHistory -Fixture $fixture
            $reviews = New-TestReviewDir -Root $dir
            [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $history.Start -Head $history.Reviewed -Kept @())
            $synced = Invoke-TestTicketSync -Fixture $fixture
            $text = [System.IO.File]::ReadAllText((Join-Path $fixture.Repo $again))
            Write-TestBytes -Path (Join-Path $fixture.Repo $again) -Text $(if ($again -eq 'src\Routes.cs') { $text.Replace('route e;', 'route e2;') } else { "$text// later`r`n" })
            New-TempCommit -Repo $fixture.Repo -Message 'feat(02): later'
            $fixture.PreTip = Get-TestRevision $fixture.Repo
            if ($again -eq 'src\Routes.cs')
            {
                Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*file(s) the ticket changes: src/Routes.cs. Merge the integration tip into the ticket branch (Sync-Integration*' | Out-Null
                Assert-TestNothingMerged -Fixture $fixture -State $state
                continue
            }

            $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
            Assert-Equal 0 $result.ExitCode
            Assert-Equal @($fixture.PreTip, $synced) @((Get-TestRevision $fixture.Repo 'HEAD^1'), (Get-TestRevision $fixture.Repo 'HEAD^2'))
            $landed = [System.IO.File]::ReadAllText((Join-Path $fixture.Repo 'src\Routes.cs'))
            Assert-Contains $landed 'route a2;'
            Assert-Contains $landed 'route i2;'
        }
        finally
        {
            Remove-MergeFixture $fixture
            Remove-TempDir $dir
        }
    }
}

function Test-MergeTicketReviewGateRefusesAConflictResolvedToTheIntegrationSide
{
    # The shared file conflicted and the sync kept the integration branch's side, so part of the reviewed change is gone.
    # That is a resolution by hand, not git's automatic merge, whichever side it keeps.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture -Conflict
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $fork = Get-TestRevision $fixture.Repo 'main~1'
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $fork -Head $reviewed -Kept @())
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', 'merge', '-q', '--no-ff', '--no-edit', '-X', 'theirs', 'main') | Out-Null
        }
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*file(s) the ticket changes: src/Calc.cs, and the source head does not hold git's automatic merge*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # A sync commit that holds git's merge result with its conflict markers is the "automatic merge" byte for byte,
        # and still no clean merge.
        $tree = (Invoke-IpePrivate -ScriptBlock {
                param([string]$Tree, [string]$Ours, [string]$Theirs)
                Invoke-Git -Worktree $Tree -Arguments @('merge-tree', '--write-tree', '--no-messages', $Ours, $Theirs) -AllowExitCodes @(1)
            } -ArgumentList @($fixture.Source, $reviewed, $fixture.PreTip)).Lines[0].Trim()
        $marked = Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            @(Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', 'commit-tree', $tree, '-p', $reviewed, '-p', $fixture.PreTip, '-m', 'sync with markers'))[0]
        }
        Invoke-TestGit -Repo $fixture.Source -Arguments @('reset', '-q', '--hard', $marked) | Out-Null
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        Assert-Equal @() @(Invoke-TestGit -Repo $fixture.Source -Arguments @('diff', '--name-only', $tree, 'HEAD')) ' (the source head is the merge result itself)'
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*file(s) the ticket changes: src/Calc.cs, and the source head does not hold git's automatic merge*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateJudgesACleanMergeOnlyOnceTheTipIsMergedIn
{
    # The integration branch made the very change the ticket made, so git's merge of the two is already the ticket's
    # file. Without the tip in the ticket branch the gate still asks for the sync: only then is the source tree the tree
    # that lands. After the sync it passes.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $reviewed = $fixture.SourceHead
        $fork = $fixture.PreTip
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @())
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Calc.cs') -Text ([System.IO.File]::ReadAllText((Join-Path $fixture.Source 'src\Calc.cs')))
        New-TempCommit -Repo $fixture.Repo -Message 'feat(00): the same change'
        $fixture.PreTip = Get-TestRevision $fixture.Repo
        Assert-Equal @() @(Invoke-TestGit -Repo $fixture.Source -Arguments @('diff', '--name-only', $reviewed, $fixture.PreTip, '--', 'src/Calc.cs')) ' (both sides hold the same Calc.cs)'
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike '*file(s) the ticket changes: src/Calc.cs. Merge the integration tip into the ticket branch (Sync-Integration*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        $synced = Invoke-TestTicketSync -Fixture $fixture
        [void](Write-ImplementerRecord -Fixture $fixture -Head $synced)
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $synced (Get-TestRevision $fixture.Repo 'HEAD^2')
        Assert-Equal $fork (Get-TestRevision $fixture.Repo 'HEAD~2')
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateReviewsCleanMergesWhenConfigured
{
    # Review.ReviewCleanMerges brings the strict rule back: a file both sides changed needs a review even when git
    # merged it without a conflict.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture -ConfigOverrides @{ Review = '@{ ReviewCleanMerges = $true }' }
        $state = New-MergeState
        $history = New-TestSharedFileHistory -Fixture $fixture
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $history.Start -Head $history.Reviewed -Kept @())
        [void](Invoke-TestTicketSync -Fixture $fixture)
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*file(s) the ticket changes: src/Routes.cs. With the integration tip merged into the ticket branch*the rounds need a full review*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateSaysWhenGitCannotComputeTheCleanMerge
{
    # A git older than 2.38 has no merge-tree --write-tree (usage error, exit 129). The gate then accepts no shared
    # file, and its message names git as the reason instead of blaming a hand edit.
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        $history = New-TestSharedFileHistory -Fixture $fixture
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Base $history.Start -Head $history.Reviewed -Kept @())
        [void](Invoke-TestTicketSync -Fixture $fixture)
        & (Get-Module ipe) {
            $script:TestRealInvokeGit = ${function:Invoke-Git}
            function script:Invoke-Git
            {
                [CmdletBinding()]
                param([string]$Worktree, [string[]]$Arguments, [int]$TimeoutSeconds, [int[]]$AllowExitCodes = @(0), [switch]$Bytes, [hashtable]$Environment, [string]$ConfigPath)

                if ($Arguments -contains 'merge-tree')
                {
                    return [pscustomobject]@{ ExitCode = 129; Lines = [string[]]@(); StdOut = ''; StdErr = 'usage: git merge-tree <base-tree> <branch1> <branch2>' }
                }

                & $script:TestRealInvokeGit @PSBoundParameters
            }
        }
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateInvalid' -MessageLike "*file(s) the ticket changes: src/Routes.cs, and git could not compute its automatic merge of the last reviewed head $($history.Reviewed) and $($fixture.PreTip)*git 2.38 or later). With the integration tip merged into the ticket branch*" | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state
    }
    finally
    {
        & (Get-Module ipe) {
            if (Get-Variable -Name TestRealInvokeGit -Scope Script -ErrorAction SilentlyContinue)
            {
                Set-Item -Path function:script:Invoke-Git -Value $script:TestRealInvokeGit
                Remove-Variable -Name TestRealInvokeGit -Scope Script
            }
        }
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateCarriesOpenIdsForwardAndCanBeRequired
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture -ConfigOverrides @{ Review = '@{ RequireGate = $true }' }
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        Assert-Throws { Invoke-TestMerge -Fixture $fixture } -ErrorId 'Ipe.BadArguments' -MessageLike '*sets Review.RequireGate: pass -ReviewDir*Nothing merged' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(
                @{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }
                @{ id = 'K02'; category = 'correctness'; verdict = 'PLAUSIBLE' }
            ))
        # Round 2 leaves out K02: it stays open.
        [void](New-TestGateRound -ReviewDir $reviews -Name '2-repair' -Checks @([ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'fixed' }))
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateOpen' -MessageLike '*1 open item(s) after round 2: K02 (decide, 1.gate.json)*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        # Round 3 closes K02; its full run reuses K01 for a new finding, which round 2's RESOLVED check does not close.
        [void](New-TestGateRound -ReviewDir $reviews -Name '3-repair' -Checks @([ordered]@{ id = 'K02'; verdict = 'RESOLVED'; evidence = 'the disposition holds' }))
        [void](New-TestGateRound -ReviewDir $reviews -Name '3-full' -Kept @(@{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateOpen' -MessageLike '*1 open item(s) after round 3: K01 (blocking, 3-full.gate.json)*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        [void](New-TestGateRound -ReviewDir $reviews -Name '4' -Checks @([ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'fixed' }))
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'review gate: pass (round 4, 0 deferred, follow-up none needed)' $result.Report[0]
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketReviewGateMatchesQualifiedCheckIdsAndPairsReusedIds
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    $dir = New-TempDir
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $reviews = New-TestReviewDir -Root $dir
        [void](New-TestGateRound -ReviewDir $reviews -Name '1' -Kept @(@{ id = 'C01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        # A full run in round 2 reuses C01 for a new finding while round 1's C01 is still open.
        [void](New-TestGateRound -ReviewDir $reviews -Name '2-full' -Kept @(@{ id = 'C01'; category = 'correctness'; verdict = 'CONFIRMED' }))
        [void](New-TestGateRound -ReviewDir $reviews -Name '3-repair' -Checks @([ordered]@{ id = 'medium-1:C01'; verdict = 'RESOLVED'; evidence = 'fixed' }))
        # The qualified check closes round 2's C01 only; round 1's C01 is still open.
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews } -ErrorId 'Ipe.ReviewGateOpen' -MessageLike '*1 open item(s) after round 3: C01 (blocking, 1.gate.json)*' | Out-Null
        Assert-TestNothingMerged -Fixture $fixture -State $state

        [void](New-TestGateRound -ReviewDir $reviews -Name '4' -Checks @([ordered]@{ id = 'max-1:C01'; verdict = 'RESOLVED'; evidence = 'fixed' }))
        $result = Invoke-TestMerge -Fixture $fixture -ReviewDir $reviews
        Assert-Equal 0 $result.ExitCode
    }
    finally
    {
        Remove-MergeFixture $fixture
        Remove-TempDir $dir
    }
}

function Test-MergeTicketRecordForAnotherHeadRunsTheCheck
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.PreTip)
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 1 $state.Checks.Count ' (full check calls)'
        Assert-Equal $fixture.PreTip $state.Checks[0].Base
        Assert-Equal 'merge-01' $state.Checks[0].Tag
        Assert-Equal 0 $state.Mutations.Count ' (no file differs from the source tree, so no mutation is selected)'
        Assert-True (@($result.Report | Where-Object { $_ -like 'implementer record * does not cover *' }).Count -eq 1) 'the stale record is not reported'
        $message = Get-TestCommitMessage $fixture.Repo
        Assert-Equal 'chore(01): merge ticket/01' ($message -split "`n")[0]
        Assert-Contains $message 'passed (tag merge-01); mutations: none selected'
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketDifferentTreeRunsTheCheckAndOnlyTheAffectedMutation
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 1 $state.Checks.Count ' (full check calls)'
        Assert-Equal 1 $state.Mutations.Count ' (mutation runs)'
        Assert-Equal @('m-other') $state.Mutations[0].Only
        Assert-Equal $true $state.Mutations[0].AllowStaged
        Assert-Contains $result.Report "merged tree differs from the tree of $([string](Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', '--short', $fixture.SourceHead)))"
        Assert-Contains (Get-TestCommitMessage $fixture.Repo) 'mutations m-other as expected'
        Assert-Equal @($fixture.PreTip, $fixture.SourceHead) @((Get-TestRevision $fixture.Repo 'HEAD^1'), (Get-TestRevision $fixture.Repo 'HEAD^2'))
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketGateAppliesTheProjectFilter
{
    Import-IpeForTest
    Install-RunnerSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves -ConfigOverrides @{
            Toolchain = Get-VstestToolchainLiteral
            Warnings = "@{ Script = 'eng\check-warnings.ps1'; Baseline = 'eng\warnings-baseline.txt'; Enabled = `$false }"
            TestProjects = "@(@{ Name = 'Unit'; Path = 'tests\Unit\Unit.csproj'; Kind = 'xunit'; NeedsSql = `$false; AllowEmpty = `$false; Assembly = 'tests\Unit\bin\Release\Unit.dll'; AdapterPath = 'packages\xunit.runner.visualstudio\build\_common'; Filter = '$(Get-SlowExclusionFilter)' })"
        }
        $state = New-RunnerState -TestAction {
            param($Root, $Project, $Filter)
            $text = [System.IO.File]::ReadAllText((Join-Path $Root 'src\Other.cs'))
            if ($text.Contains('a * 2'))
            {
                return @{ Total = 3 }
            }

            return @{ Total = 3; Failed = 1; FailedNames = @('OtherTests.Twice') }
        }
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 2 $state.Tests.Count ' (test runs: full check, then mutation m-other)'
        Assert-Equal @((Get-SlowExclusionFilter), (Get-SlowExclusionFilter)) @($state.Tests | ForEach-Object { $_.Filter })
        Assert-Contains (Get-TestCommitMessage $fixture.Repo) 'mutations m-other as expected'
    }
    finally
    {
        Remove-Variable -Name IpeRunnerTest -Scope Global -ErrorAction SilentlyContinue
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketFailedCheckAbortsTheMerge
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState -CheckExit 1
        $calcBefore = [System.IO.File]::ReadAllBytes((Join-Path $fixture.Repo 'src\Calc.cs'))
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 1 $state.Checks.Count
        Assert-Equal 0 $state.Mutations.Count
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo)
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo '.git\MERGE_HEAD'))) 'the merge is still in progress'
        Assert-Equal @() (Get-TestStatus $fixture.Repo)
        Assert-Equal $calcBefore ([System.IO.File]::ReadAllBytes((Join-Path $fixture.Repo 'src\Calc.cs')))
        Assert-True (@($result.Report | Where-Object { $_ -like 'merge aborted; HEAD unchanged at *' }).Count -eq 1) 'the abort is not reported'
        Assert-True (@($result.Report | Where-Object { $_ -like 'merge: FAIL (full check against * failed)' }).Count -eq 1) 'the failure is not reported'
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketConflictExitsThreeAndContinueCommits
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -Conflict
        $state = New-MergeState
        $output = & $script:PwshPath -NoProfile -File $script:IpeEntryPath Merge-Ticket -Integration $fixture.Repo -Source $fixture.Source -Id 01 -Feature demo -ConfigPath $fixture.Config 2>&1
        Assert-Equal 3 $LASTEXITCODE
        Assert-Contains (($output | ForEach-Object { "$_" }) -join "`n") 'conflicts in: src/Calc.cs'
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo '.git\MERGE_HEAD')) 'MERGE_HEAD is missing after the conflict'
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo)
        Assert-Throws { Invoke-TestMerge -Fixture $fixture -Continue } -ErrorId 'Ipe.MergeConflict' -MessageLike 'still conflicted: src/Calc.cs*' | Out-Null
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Calc.cs') -Text "class Calc`r`n{`r`n    long Add(int a, int b) => a + b; // checked`r`n    int Sub(int a, int b) => a - b;`r`n}`r`n"
        Invoke-TestGit -Repo $fixture.Repo -Arguments @('add', 'src/Calc.cs') | Out-Null
        $result = Invoke-TestMerge -Fixture $fixture -Continue
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 1 $state.Checks.Count
        Assert-Equal @('m-calc') $state.Mutations[0].Only
        Assert-Equal @($fixture.PreTip, $fixture.SourceHead) @((Get-TestRevision $fixture.Repo 'HEAD^1'), (Get-TestRevision $fixture.Repo 'HEAD^2'))
        Assert-Equal 'chore(01): merge ticket/01' ((Get-TestCommitMessage $fixture.Repo) -split "`n")[0]
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo '.git\MERGE_HEAD'))) 'MERGE_HEAD is left after the commit'
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Get-TestInstallSeed
{
    # WorktreeSeed literal whose Install writes web/installed.txt (or runs ScriptText) through cmd.exe.
    param([string]$ScriptText = 'echo ok> installed.txt')

    return "@{ Install = @{ Command = @('cmd.exe', '/d', '/c', '$ScriptText'); WorkingDirectory = 'web' } }"
}

function Test-MergeTicketRunsInstallWhenTheMergeChangesPackageFiles
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -WebPackageChange -ConfigOverrides @{ WorktreeSeed = (Get-TestInstallSeed) }
        $state = New-MergeState
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo 'web\installed.txt')) 'the install command did not run in the integration tree'
        Assert-True (@($result.Report | Where-Object { $_ -like "install: ran '$script:InstallShell echo ok> installed.txt' in web (*s)" }).Count -eq 1) 'the install report line is missing or malformed'
        Assert-Equal @($fixture.PreTip, $fixture.SourceHead) @((Get-TestRevision $fixture.Repo 'HEAD^1'), (Get-TestRevision $fixture.Repo 'HEAD^2'))
        Assert-Equal @() (Get-TestStatus $fixture.Repo)
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketSkipsInstallWhenPackageFilesAreUnchanged
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -WithWeb -ConfigOverrides @{ WorktreeSeed = (Get-TestInstallSeed) }
        $state = New-MergeState
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo 'web\installed.txt'))) 'the install command ran although no package file changed'
        Assert-Contains $result.Report 'install: skipped (the merge changed no package.json or package-lock.json under web)'
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketHonoursCustomInstallTriggers
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        # Both entries replace the default triggers, so the ticket's web/package.json change runs neither of them;
        # only its new web/deps.txt runs the first.
        $seed = "@{ Install = @(@{ Command = @('cmd.exe', '/d', '/c', 'echo ok> installed.txt'); WorkingDirectory = 'web'; Triggers = @('deps.txt') }, @{ Command = @('cmd.exe', '/d', '/c', 'echo ok> locked.txt'); WorkingDirectory = 'web'; Triggers = @('lock.txt') }) }"
        $fixture = New-MergeFixture -WebPackageChange -ConfigOverrides @{ WorktreeSeed = $seed }
        Write-TestBytes -Path (Join-Path $fixture.Source 'web\deps.txt') -Text "deps`n"
        New-TempCommit -Repo $fixture.Source -Message 'feat(01): add deps'
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        $state = New-MergeState
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo 'web\installed.txt')) 'the deps.txt install did not run in the integration tree'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo 'web\locked.txt'))) 'the lock.txt install ran although the merge changed no lock.txt'
        Assert-True (@($result.Report | Where-Object { $_ -like "install: ran '$script:InstallShell echo ok> installed.txt' in web (*s)" }).Count -eq 1) 'the deps.txt install report line is missing or malformed'
        Assert-Contains $result.Report 'install: skipped (the merge changed no lock.txt under web)'
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo 'HEAD^2')
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketInstallFailureAbortsTheMerge
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -WebPackageChange -ConfigOverrides @{ WorktreeSeed = (Get-TestInstallSeed -ScriptText 'exit 3') }
        $state = New-MergeState
        Assert-Throws { Invoke-TestMerge -Fixture $fixture } -ErrorId 'Ipe.InstallFailed' -MessageLike '*exit code 3*merge is aborted*' | Out-Null
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo)
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo '.git\MERGE_HEAD'))) 'MERGE_HEAD is left after the install failure'
        Assert-Equal 0 $state.Checks.Count ' (the full check ran after the install failed)'
        Assert-Equal @() (Get-TestStatus $fixture.Repo)
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-ClaimTicketSubstitutesOnlyDocumentedPlaceholdersAndUsesCallerTimeout
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    $configDir = New-TempDir
    try
    {
        $config = New-TestConfig -Directory $configDir -Overrides @{ UseSubst = '$false' }
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new() }
        $result = Claim-Ticket -Ticket 'PAY-123' -Worktree $root -WorkingDirectory $root -Command @('claim.exe', '--ticket', '{ticket}', '--worktree', '{worktree}', '--literal', '$env:KEEP') -TimeoutSeconds 23 -ConfigPath $config
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @('claim.exe', '--ticket', 'PAY-123', '--worktree', $root, '--literal', '$env:KEEP') @($result.Command)
        Assert-Equal 'claim.exe' $global:IpeProcessTest.Calls[0].FilePath
        Assert-Equal @('--ticket', 'PAY-123', '--worktree', $root, '--literal', '$env:KEEP') $global:IpeProcessTest.Calls[0].Arguments
        Assert-Equal $root $global:IpeProcessTest.Calls[0].WorkingDirectory
        Assert-Equal 23 $global:IpeProcessTest.Calls[0].TimeoutSeconds
        Assert-Contains ($result.Report -join "`n") 'claim PAY-123: pass'
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
        Remove-TempDir $configDir
    }
}

function Test-ClaimTicketReportsFailureAndExitCodeOneOnANonZeroExit
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    $configDir = New-TempDir
    try
    {
        $config = New-TestConfig -Directory $configDir -Overrides @{ UseSubst = '$false' }
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new(); ExitCode = 2 }
        $result = Claim-Ticket -Ticket 'PAY-123' -Worktree $root -WorkingDirectory $root -Command @('claim.exe', '--ticket', '{ticket}') -TimeoutSeconds 23 -ConfigPath $config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 2 $result.Process.ExitCode
        Assert-Equal $false $result.Process.TimedOut
        Assert-Equal (Join-Path $root '.ipe-logs\claim-PAY-123.log') $result.LogPath
        Assert-Contains ($result.Report -join "`n") 'claim PAY-123: FAIL (exit 2)'
        Assert-Contains $result.Report "log: $(Join-Path $root '.ipe-logs\claim-PAY-123.log')"
        Assert-Contains $result.Report 'claim: FAIL (exit 2)'
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
        Remove-TempDir $configDir
    }
}

function Test-ClaimTicketReportsFailureAndExitCodeOneOnATimeout
{
    Import-IpeForTest
    Install-ProcessSeam
    $root = New-TempDir
    $configDir = New-TempDir
    try
    {
        $config = New-TestConfig -Directory $configDir -Overrides @{ UseSubst = '$false' }
        $global:IpeProcessTest = @{ Calls = [System.Collections.Generic.List[object]]::new(); TimedOut = $true }
        $result = Claim-Ticket -Ticket 'PAY-123' -Worktree $root -WorkingDirectory $root -Command @('claim.exe', '--ticket', '{ticket}') -TimeoutSeconds 23 -ConfigPath $config
        Assert-Equal 1 $result.ExitCode
        Assert-Equal $true $result.Process.TimedOut
        Assert-Equal (Join-Path $root '.ipe-logs\claim-PAY-123.log') $result.LogPath
        Assert-Contains ($result.Report -join "`n") 'claim PAY-123: FAIL (timed out after 23 s)'
        Assert-Contains $result.Report "log: $(Join-Path $root '.ipe-logs\claim-PAY-123.log')"
        Assert-Contains $result.Report 'claim: FAIL (timed out after 23 s)'
    }
    finally
    {
        Remove-Variable -Name IpeProcessTest -Scope Global -ErrorAction SilentlyContinue
        Remove-TempDir $root
        Remove-TempDir $configDir
    }
}

function New-SyncFixture
{
    # The main tree (branch main) is the integration tree: web/package.json, src/a.txt and a .gitignore for the install
    # marker. Branch ticket/01 is a worktree outside the repo with one commit. -Move commits on main afterwards:
    # 'package' rewrites web/package.json, 'other' adds src/other.txt, 'conflict' rewrites src/a.txt, which the ticket
    # also changes when -Move is 'conflict'. -WorktreeSeed replaces the default install seed (a data-file literal).
    param([ValidateSet('none', 'package', 'other', 'conflict')][string]$Move = 'none', [string]$InstallScript = 'echo ok> installed.txt', [string]$WorktreeSeed)

    if (-not $WorktreeSeed)
    {
        $WorktreeSeed = Get-TestInstallSeed -ScriptText $InstallScript
    }

    $fixture = @{ Repo = (New-TempRepo); ConfigDir = (New-TempDir); TicketParent = (New-TempDir) }
    $fixture.Ticket = Join-Path $fixture.TicketParent 'wt'
    $fixture.Config = New-WorkflowConfig -Directory $fixture.ConfigDir -ConfigOverrides @{ UseSubst = '$false'; WorktreeSeed = $WorktreeSeed }
    $repo = $fixture.Repo
    Write-TestBytes -Path (Join-Path $repo 'web\package.json') -Text "{}`n"
    Write-TestBytes -Path (Join-Path $repo 'src\a.txt') -Text "a`n"
    Write-TestBytes -Path (Join-Path $repo '.gitignore') -Text "web/installed.txt`n"
    New-TempCommit -Repo $repo -Message 'base'
    Invoke-TestGit -Repo $repo -Arguments @('worktree', 'add', '-q', '-b', 'ticket/01', $fixture.Ticket, 'main') | Out-Null
    if ($Move -eq 'conflict')
    {
        Write-TestBytes -Path (Join-Path $fixture.Ticket 'src\a.txt') -Text "a from the ticket`n"
    }
    else
    {
        Write-TestBytes -Path (Join-Path $fixture.Ticket 'src\ticket.txt') -Text "ticket`n"
    }

    New-TempCommit -Repo $fixture.Ticket -Message 'feat(01): ticket work'
    switch ($Move)
    {
        'package'
        {
            Write-TestBytes -Path (Join-Path $repo 'web\package.json') -Text "{ `"name`": `"web`" }`n"
            New-TempCommit -Repo $repo -Message 'chore(00): add a package'
        }
        'other'
        {
            Write-TestBytes -Path (Join-Path $repo 'src\other.txt') -Text "other`n"
            New-TempCommit -Repo $repo -Message 'feat(00): add other'
        }
        'conflict'
        {
            Write-TestBytes -Path (Join-Path $repo 'src\a.txt') -Text "a from main`n"
            New-TempCommit -Repo $repo -Message 'feat(00): change a'
        }
    }

    $fixture.TicketHead = Get-TestRevision $fixture.Ticket
    $fixture.Tip = Get-TestRevision $repo
    return $fixture
}

function Remove-SyncFixture
{
    param([hashtable]$Fixture)

    if (-not $Fixture)
    {
        return
    }

    Remove-TempDir $Fixture.TicketParent
    Remove-TempDir $Fixture.Repo
    Remove-TempDir $Fixture.ConfigDir
}

function Invoke-TestSync
{
    param([Parameter(Mandatory)][hashtable]$Fixture, [switch]$Continue)

    return Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
        Sync-Integration -Worktree $Fixture.Ticket -Integration $Fixture.Repo -Continue:$Continue -ConfigPath $Fixture.Config
    }
}

function Test-SyncIntegrationMergesTheTipAndRunsInstallOnPackageChange
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-SyncFixture -Move package
        $result = Invoke-TestSync -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal (Get-TestRevision $fixture.Ticket) $result.Commit
        Assert-Equal @($fixture.TicketHead, $fixture.Tip) @((Get-TestRevision $fixture.Ticket 'HEAD^1'), (Get-TestRevision $fixture.Ticket 'HEAD^2'))
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Ticket 'web\installed.txt')) 'the install command did not run in the ticket tree'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo 'web\installed.txt'))) 'the install command ran in the integration tree'
        Assert-True (@($result.Report | Where-Object { $_ -like "install: ran '$script:InstallShell echo ok> installed.txt' in web (*s)" }).Count -eq 1) 'the install report line is missing or malformed'
        Assert-Equal @() (Get-TestStatus $fixture.Ticket)
        Assert-Equal $fixture.Tip (Get-TestRevision $fixture.Repo) ' (the integration branch moved)'
    }
    finally
    {
        Remove-SyncFixture $fixture
    }
}

function Test-SyncIntegrationPreservesDeniedHandoffBytesAcrossMergeAndConflict
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-SyncFixture -Move package
        $handoff = Join-Path $fixture.Ticket 'HANDOFF.md'
        Write-TestBytes -Path $handoff -Text "# durable handoff`r`nbytes`n"
        $result = Invoke-TestSync -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal "# durable handoff`r`nbytes`n" ([System.IO.File]::ReadAllText($handoff))
        Assert-Contains $result.Report 'preserved denied handoff file(s): HANDOFF.md'
        Assert-Contains $result.Report 'restored denied handoff file(s): HANDOFF.md'
        Assert-Contains (Get-TestStatus $fixture.Ticket) '?? HANDOFF.md'

        Remove-SyncFixture $fixture
        $fixture = New-SyncFixture -Move conflict
        $handoff = Join-Path $fixture.Ticket 'HANDOFF.md'
        Write-TestBytes -Path $handoff -Text "# conflict handoff`n"
        $output = & $script:PwshPath -NoProfile -File $script:IpeEntryPath Sync-Integration -Worktree $fixture.Ticket -Integration $fixture.Repo -ConfigPath $fixture.Config 2>&1
        Assert-Equal 3 $LASTEXITCODE
        Assert-Equal "# conflict handoff`n" ([System.IO.File]::ReadAllText($handoff))
        Assert-Contains (($output | ForEach-Object { "$_" }) -join "`n") 'HANDOFF.md'
        Write-TestBytes -Path (Join-Path $fixture.Ticket 'src\a.txt') -Text "a from both`n"
        Invoke-TestGit -Repo $fixture.Ticket -Arguments @('add', 'src/a.txt') | Out-Null
        $continued = Invoke-TestSync -Fixture $fixture -Continue
        Assert-Equal 0 $continued.ExitCode
        Assert-Equal "# conflict handoff`n" ([System.IO.File]::ReadAllText($handoff))
        Assert-Contains $continued.Report 'restored denied handoff file(s): HANDOFF.md'
    }
    finally
    {
        Remove-SyncFixture $fixture
    }
}

function Test-SyncIntegrationReportsDeniedHandoffCollisionAndKeepsMergedVersionIndexed
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-SyncFixture
        $handoff = Join-Path $fixture.Ticket 'HANDOFF.md'
        Write-TestBytes -Path $handoff -Text "local handoff`n"
        Write-TestBytes -Path (Join-Path $fixture.Repo 'HANDOFF.md') -Text "integration handoff`n"
        New-TempCommit -Repo $fixture.Repo -Message 'chore(00): add handoff'

        $result = Invoke-TestSync -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal "local handoff`n" ([System.IO.File]::ReadAllText($handoff))
        Assert-Equal "integration handoff`n" ([string](Invoke-Git -Worktree $fixture.Ticket -Arguments @('show', ':HANDOFF.md')).StdOut)
        Assert-Equal @(' M HANDOFF.md') (Get-TestStatus $fixture.Ticket)
        Assert-Contains ($result.Report -join "`n") 'denied handoff collision(s): HANDOFF.md'
        Assert-Contains ($result.Report -join "`n") 'merged HEAD version remains indexed'
    }
    finally
    {
        Remove-SyncFixture $fixture
    }
}

function Test-SyncIntegrationPreservesMixedStagedDeniedHandoffState
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-SyncFixture -Move package
        $handoff = Join-Path $fixture.Ticket 'HANDOFF.md'
        Write-TestBytes -Path $handoff -Text "staged handoff`n"
        Invoke-TestGit -Repo $fixture.Ticket -Arguments @('add', 'HANDOFF.md') | Out-Null
        Write-TestBytes -Path $handoff -Text "worktree handoff`n"

        $result = Invoke-TestSync -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal "staged handoff`n" ([string](Invoke-Git -Worktree $fixture.Ticket -Arguments @('show', ':HANDOFF.md')).StdOut)
        Assert-Equal "worktree handoff`n" ([System.IO.File]::ReadAllText($handoff))
        Assert-Contains (Get-TestStatus $fixture.Ticket) 'AM HANDOFF.md'
    }
    finally
    {
        Remove-SyncFixture $fixture
    }
}

function Test-SyncIntegrationLeavesAnUnmergedDeniedHandoffUnresolved
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-SyncFixture
        $handoff = Join-Path $fixture.Ticket 'HANDOFF.md'
        Write-TestBytes -Path $handoff -Text "ticket handoff`n"
        New-TempCommit -Repo $fixture.Ticket -Message 'chore(01): add handoff'
        Write-TestBytes -Path (Join-Path $fixture.Repo 'HANDOFF.md') -Text "integration handoff`n"
        New-TempCommit -Repo $fixture.Repo -Message 'chore(00): add handoff'

        $output = & $script:PwshPath -NoProfile -File $script:IpeEntryPath Sync-Integration -Worktree $fixture.Ticket -Integration $fixture.Repo -ConfigPath $fixture.Config 2>&1
        Assert-Equal 3 $LASTEXITCODE
        Assert-Contains (($output | ForEach-Object { "$_" }) -join "`n") 'conflicts in: HANDOFF.md'
        Assert-Contains (Get-TestStatus $fixture.Ticket) 'AA HANDOFF.md'

        Assert-Throws { Invoke-TestSync -Fixture $fixture -Continue } -ErrorId 'Ipe.MergeConflict' -MessageLike '*still conflicted: HANDOFF.md*' | Out-Null
        Assert-Contains (Get-TestStatus $fixture.Ticket) 'AA HANDOFF.md'
        Assert-Equal 2 @((Invoke-Git -Worktree $fixture.Ticket -Arguments @('ls-files', '-u', '--', 'HANDOFF.md')).Lines).Count 'the denied path lost an index stage'

        Write-TestBytes -Path $handoff -Text "resolved handoff`n"
        Invoke-TestGit -Repo $fixture.Ticket -Arguments @('add', 'HANDOFF.md') | Out-Null
        $continued = Invoke-TestSync -Fixture $fixture -Continue
        Assert-Equal 0 $continued.ExitCode
        Assert-Contains (Get-TestStatus $fixture.Ticket) 'M  HANDOFF.md'
        Assert-Equal "resolved handoff`n" ([System.IO.File]::ReadAllText($handoff))
    }
    finally
    {
        Remove-SyncFixture $fixture
    }
}

function Test-SyncIntegrationRetainsDeniedBackupsAfterPartialRestoreFailure
{
    Import-IpeForTest
    $repo = New-TempRepo
    $holding = New-TempDir
    $originalGit = $null
    try
    {
        $one = Join-Path $repo 'one.md'
        $two = Join-Path $repo 'two.md'
        $bytesOne = [System.Text.Encoding]::UTF8.GetBytes('one`n')
        $bytesTwo = [System.Text.Encoding]::UTF8.GetBytes('two`n')
        $files = [System.Collections.Generic.List[object]]::new()
        $files.Add([pscustomobject]@{ RelativePath = 'one.md'; FullPath = $one; Exists = $true; Bytes = $bytesOne; IndexExists = $false; IndexState = ' '; HeadExists = $false })
        $files.Add([pscustomobject]@{ RelativePath = 'two.md'; FullPath = $two; Exists = $true; Bytes = $bytesTwo; IndexExists = $false; IndexState = ' '; HeadExists = $false })
        Write-TestBytes -Path (Join-Path $holding 'one.backup') -Text 'one backup'
        Write-TestBytes -Path (Join-Path $holding 'two.backup') -Text 'two backup'
        $held = [pscustomobject]@{ Root = $holding; Files = $files }
        $originalGit = & (Get-Module ipe) { (Get-Command Invoke-Git -CommandType Function).ScriptBlock }
        & (Get-Module ipe) {
            param($original)
            $script:RestoreOriginalGit = $original
            function script:Invoke-Git
            {
                param([string]$Worktree, [string[]]$Arguments, [int]$TimeoutSeconds, [int[]]$AllowExitCodes = @(0), [switch]$Bytes, [hashtable]$Environment, [string]$ConfigPath)
                if ($Arguments -contains 'two.md')
                {
                    throw 'simulated restore failure for two.md'
                }

                return & $script:RestoreOriginalGit @PSBoundParameters
            }
        } $originalGit

        Assert-Throws -ErrorId 'Ipe.SyncRestoreFailed' -MessageLike '*holding area retained*two.md*' -ScriptBlock {
            Invoke-IpePrivate -ScriptBlock { param($state, $tree) Restore-IpeDeniedSyncFiles -Held $state -Tree $tree } -ArgumentList @($held, $repo)
        } | Out-Null
        Assert-True (Test-Path -LiteralPath $holding -PathType Container) 'the holding area was deleted after a partial restore'
        Assert-True (Test-Path -LiteralPath $one -PathType Leaf) 'the first denied file was not restored'
        Assert-True (-not (Test-Path -LiteralPath $two -PathType Leaf)) 'the failed denied file was reported restored'
    }
    finally
    {
        if ($originalGit)
        {
            & (Get-Module ipe) { param($original) Set-Item -Path Function:\Invoke-Git -Value $original -Force } $originalGit
        }
        Remove-TempDir $repo
        Remove-TempDir $holding
    }
}
function Test-SyncIntegrationSkipsInstallWithoutPackageChange
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-SyncFixture -Move other
        $result = Invoke-TestSync -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $fixture.Tip (Get-TestRevision $fixture.Ticket 'HEAD^2')
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Ticket 'web\installed.txt'))) 'the install command ran although no package file changed'
        Assert-Contains $result.Report 'install: skipped (the merge changed no package.json or package-lock.json under web)'
        Assert-Equal @() (Get-TestStatus $fixture.Ticket)
    }
    finally
    {
        Remove-SyncFixture $fixture
    }
}

function Test-SyncIntegrationRerunsOnlyTheInstallWhoseTriggersChanged
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $seed = "@{ Install = @(@{ Command = @('cmd.exe', '/d', '/c', 'echo ok> installed.txt'); WorkingDirectory = 'web' }, @{ Command = @('cmd.exe', '/d', '/c', 'echo ok> installed.txt'); WorkingDirectory = 'e2e' }) }"
        $fixture = New-SyncFixture -WorktreeSeed $seed
        Write-TestBytes -Path (Join-Path $fixture.Repo 'e2e\package.json') -Text "{}`n"
        Write-TestBytes -Path (Join-Path $fixture.Repo '.gitignore') -Text "web/installed.txt`ne2e/installed.txt`n"
        New-TempCommit -Repo $fixture.Repo -Message 'chore(00): add e2e packages'
        $result = Invoke-TestSync -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal (Get-TestRevision $fixture.Repo) (Get-TestRevision $fixture.Ticket 'HEAD^2')
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Ticket 'web\installed.txt'))) 'the web install ran although the merge changed no web package file'
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Ticket 'e2e\installed.txt')) 'the e2e install did not run in the ticket tree'
        Assert-Contains $result.Report 'install: skipped (the merge changed no package.json or package-lock.json under web)'
        Assert-True (@($result.Report | Where-Object { $_ -like "install: ran '$script:InstallShell echo ok> installed.txt' in e2e (*s)" }).Count -eq 1) 'the e2e install report line is missing or malformed'
        Assert-Equal @() (Get-TestStatus $fixture.Ticket)
    }
    finally
    {
        Remove-SyncFixture $fixture
    }
}

function Test-SyncIntegrationNothingToMerge
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-SyncFixture
        $result = Invoke-TestSync -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $fixture.TicketHead (Get-TestRevision $fixture.Ticket)
        $short = [string](Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', '--short', $fixture.Tip))
        Assert-Equal @("nothing to merge: ticket/01 already contains main at $short") @($result.Report)
        Assert-Throws { Sync-Integration -Worktree $fixture.Ticket -Integration $fixture.Ticket -ConfigPath $fixture.Config } -ErrorId 'Ipe.BadArguments' -MessageLike '*are the same tree*' | Out-Null
        Assert-Throws { Invoke-TestSync -Fixture $fixture -Continue } -ErrorId 'Ipe.NoMergeInProgress' | Out-Null
    }
    finally
    {
        Remove-SyncFixture $fixture
    }
}

function Test-SyncIntegrationConflictExitsThreeAndContinueCommits
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-SyncFixture -Move conflict
        $output = & $script:PwshPath -NoProfile -File $script:IpeEntryPath Sync-Integration -Worktree $fixture.Ticket -Integration $fixture.Repo -ConfigPath $fixture.Config 2>&1
        Assert-Equal 3 $LASTEXITCODE
        Assert-Contains (($output | ForEach-Object { "$_" }) -join "`n") 'conflicts in: src/a.txt'
        $gitDir = [string](Invoke-TestGit -Repo $fixture.Ticket -Arguments @('rev-parse', '--absolute-git-dir'))
        Assert-True (Test-Path -LiteralPath (Join-Path $gitDir 'MERGE_HEAD')) 'MERGE_HEAD is missing after the conflict'
        Assert-Equal $fixture.TicketHead (Get-TestRevision $fixture.Ticket)
        Assert-Throws { Invoke-TestSync -Fixture $fixture -Continue } -ErrorId 'Ipe.MergeConflict' -MessageLike 'still conflicted: src/a.txt*' | Out-Null
        Write-TestBytes -Path (Join-Path $fixture.Ticket 'src\a.txt') -Text "a from both`n"
        Invoke-TestGit -Repo $fixture.Ticket -Arguments @('add', 'src/a.txt') | Out-Null
        $result = Invoke-TestSync -Fixture $fixture -Continue
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @($fixture.TicketHead, $fixture.Tip) @((Get-TestRevision $fixture.Ticket 'HEAD^1'), (Get-TestRevision $fixture.Ticket 'HEAD^2'))
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $gitDir 'MERGE_HEAD'))) 'MERGE_HEAD is left after the commit'
        Assert-Contains $result.Report 'install: skipped (the merge changed no package.json or package-lock.json under web)'
        Assert-Equal @() (Get-TestStatus $fixture.Ticket)
    }
    finally
    {
        Remove-SyncFixture $fixture
    }
}

function New-CheckpointFixture
{
    # A repo whose committed eng\<name>.ps1 check scripts print '<name> output', append
    # '<name> base=<Base> root=<RepoRoot> checkpoint=<Checkpoint>' to the git-ignored calls.txt, and exit with
    # ExitCodes[<name>] (default 0). eng\slow.ps1 sleeps 60 s. Checkpoint is the config's Checkpoint literal (none when empty).
    param([string]$Checkpoint, [string[]]$Scripts = @('a', 'b'), [hashtable]$ExitCodes = @{}, [switch]$Slow, [switch]$Tagger)

    $repo = New-TempRepo
    $configDir = New-TempDir
    $overrides = @{ UseSubst = '$false' }
    if ($Checkpoint)
    {
        $overrides.Checkpoint = $Checkpoint
    }

    $config = New-WorkflowConfig -Directory $configDir -ConfigOverrides $overrides
    Write-TestBytes -Path (Join-Path $repo '.gitignore') -Text "calls.txt`n.ipe-logs/`n"
    $check = @'
param([string]$Base, [string]$RepoRoot, [string]$Checkpoint)
$name = [System.IO.Path]::GetFileNameWithoutExtension($PSCommandPath)
"$name output"
Add-Content -LiteralPath (Join-Path $RepoRoot 'calls.txt') -Value "$name base=$Base root=$RepoRoot checkpoint=$Checkpoint"
exit ([int](Get-Content -LiteralPath (Join-Path $PSScriptRoot "$name-exit.txt")))
'@
    foreach ($name in $Scripts)
    {
        $code = if ($ExitCodes.ContainsKey($name)) { $ExitCodes[$name] } else { 0 }
        Write-TestBytes -Path (Join-Path $repo "eng\$name.ps1") -Text $check
        Write-TestBytes -Path (Join-Path $repo "eng\$name-exit.txt") -Text "$code"
    }

    if ($Slow)
    {
        Write-TestBytes -Path (Join-Path $repo 'eng\slow.ps1') -Text "param([string]`$Base, [string]`$RepoRoot, [string]`$Checkpoint)`nStart-Sleep -Seconds 60`n"
    }

    if ($Tagger)
    {
        # Creates the lightweight tag hop/<Checkpoint> while the checks run, so the final 'git tag -a' fails.
        Write-TestBytes -Path (Join-Path $repo 'eng\tagger.ps1') -Text "param([string]`$Base, [string]`$RepoRoot, [string]`$Checkpoint)`n& git -C `$RepoRoot tag `"hop/`$Checkpoint`"`nexit 0`n"
    }

    New-TempCommit -Repo $repo -Message 'base'
    return [pscustomobject]@{ Repo = $repo; ConfigDir = $configDir; Config = $config; Head = (Get-TestRevision $repo); Calls = (Join-Path $repo 'calls.txt') }
}

function Remove-CheckpointFixture
{
    param([AllowNull()][object]$Fixture)

    if ($null -eq $Fixture)
    {
        return
    }

    Remove-TempDir $Fixture.Repo
    Remove-TempDir $Fixture.ConfigDir
}

function Invoke-TestCheckpoint
{
    # Tags need a tagger identity, and tag.gpgSign=false through GIT_CONFIG_* (never git config). The parameter is not
    # called Name: Use-TestEnvironment's own $name would shadow it inside the block.
    param([Parameter(Mandatory)][object]$Fixture, [string]$CheckpointName = 'v1')

    $environment = (Get-TestGitIdentity) + @{ GIT_CONFIG_COUNT = '1'; GIT_CONFIG_KEY_0 = 'tag.gpgSign'; GIT_CONFIG_VALUE_0 = 'false'; IPE_CONFIG = $null }
    return Use-TestEnvironment -Variables $environment -ScriptBlock {
        Invoke-Checkpoint -Worktree $Fixture.Repo -Name $CheckpointName -ConfigPath $Fixture.Config
    }
}

function Get-TestTagNames
{
    param([Parameter(Mandatory)][string]$Repo)

    return , [string[]]@(Invoke-TestGit -Repo $Repo -Arguments @('tag', '--list'))
}

function Read-TestCheckpointRecord
{
    param([Parameter(Mandatory)][object]$Result)

    return ([System.IO.File]::ReadAllText($Result.RecordPath) | ConvertFrom-Json)
}

function Test-CheckpointTagsHeadWhenEveryCheckPasses
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-CheckpointFixture -Checkpoint "@{ TagPrefix = 'hop/'; Checks = @(@{ Name = 'a'; Script = 'eng\a.ps1' }, @{ Name = 'b'; Script = 'eng\b.ps1'; TimeoutSeconds = 60 }) }"
        $head = $fixture.Head
        $short = Get-TestShortSha -Repo $fixture.Repo -Revision $head
        $tempBefore = @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter 'ipe-tag-*.txt' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        $result = Invoke-TestCheckpoint $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $true $result.Tagged
        Assert-Equal 'hop/v1' $result.Tag
        Assert-Equal $head $result.Head
        Assert-Equal 'tag' ([string](Invoke-TestGit -Repo $fixture.Repo -Arguments @('cat-file', '-t', 'hop/v1')))
        Assert-Equal $head ([string](Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-parse', 'hop/v1^{commit}')))
        $raw = (Invoke-Git -Worktree $fixture.Repo -Arguments @('cat-file', 'tag', 'hop/v1')).StdOut
        $message = $raw.Substring($raw.IndexOf("`n`n", [System.StringComparison]::Ordinal) + 2)
        Assert-Equal "Checkpoint v1`n`nHEAD: $head`na: pass`nb: pass`n" $message
        $root = $fixture.Repo.TrimEnd('\')
        Assert-Equal @("a base=$head root=$root checkpoint=v1", "b base=$head root=$root checkpoint=v1") @(Get-Content -LiteralPath $fixture.Calls)
        $record = Read-TestCheckpointRecord $result
        Assert-Equal 'v1' $record.name
        Assert-Equal 'hop/v1' $record.tag
        Assert-Equal $head $record.head
        Assert-Equal 'pass' $record.result
        Assert-Equal $true $record.tagged
        Assert-Equal @('a', 'b') @($record.checks | ForEach-Object { $_.name })
        Assert-Equal @('eng\a.ps1', 'eng\b.ps1') @($record.checks | ForEach-Object { $_.script })
        Assert-Equal @('pass', 'pass') @($record.checks | ForEach-Object { $_.verdict })
        Assert-Equal @(0, 0) @($record.checks | ForEach-Object { $_.exitCode })
        Assert-Equal @($false, $false) @($record.checks | ForEach-Object { $_.timedOut })
        Assert-Equal @(300, 60) @($record.checks | ForEach-Object { $_.timeoutSeconds })
        Assert-Equal "checkpoint v1 at $short (hop/v1)" $result.Report[0]
        Assert-Contains $result.Report 'check a: pass'
        Assert-Contains $result.Report '  a output'
        Assert-Contains $result.Report "tag: created hop/v1 on $short"
        Assert-Contains $result.Report "summary: $($result.SummaryPath)"
        Assert-Contains $result.Report "record: $($result.RecordPath)"
        Assert-Equal 'checkpoint: pass' $result.Report[-1]
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary 'check b: pass'
        Assert-Equal 'checkpoint: pass' $summary[-1]
        $tempAfter = @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter 'ipe-tag-*.txt' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        Assert-Equal $tempBefore $tempAfter ' (a temporary tag message file was left behind)'
        Assert-Equal $head (Get-TestRevision $fixture.Repo)
    }
    finally
    {
        Remove-CheckpointFixture $fixture
    }
}

function Test-CheckpointFailingCheckLeavesNoTagAndRunsTheRest
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-CheckpointFixture -Checkpoint "@{ TagPrefix = 'hop/'; Checks = @(@{ Name = 'a'; Script = 'eng\a.ps1' }, @{ Name = 'b'; Script = 'eng\b.ps1' }) }" -ExitCodes @{ a = 1 }
        $result = Invoke-TestCheckpoint $fixture
        Assert-Equal 1 $result.ExitCode
        Assert-Equal $false $result.Tagged
        Assert-Equal @() (Get-TestTagNames $fixture.Repo)
        Assert-Equal @('a', 'b') @(Get-Content -LiteralPath $fixture.Calls | ForEach-Object { ($_ -split ' ')[0] })
        $record = Read-TestCheckpointRecord $result
        Assert-Equal 'fail' $record.result
        Assert-Equal $false $record.tagged
        Assert-Equal @('FAIL (exit 1)', 'pass') @($record.checks | ForEach-Object { $_.verdict })
        Assert-Equal @(1, 0) @($record.checks | ForEach-Object { $_.exitCode })
        Assert-Contains $result.Report 'check a: FAIL (exit 1)'
        Assert-Contains $result.Report 'tag: not created (failed: a)'
        Assert-Equal 'checkpoint: FAIL (a)' $result.Report[-1]
    }
    finally
    {
        Remove-CheckpointFixture $fixture
    }
}

function Test-CheckpointTagFailureAfterPassingChecksIsRecorded
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-CheckpointFixture -Checkpoint "@{ TagPrefix = 'hop/'; Checks = @(@{ Name = 'a'; Script = 'eng\a.ps1' }, @{ Name = 'tagger'; Script = 'eng\tagger.ps1' }) }" -Scripts @('a') -Tagger
        $result = Invoke-TestCheckpoint $fixture
        Assert-Equal 1 $result.ExitCode
        Assert-Equal $false $result.Tagged
        Assert-Equal 'commit' ([string](Invoke-TestGit -Repo $fixture.Repo -Arguments @('cat-file', '-t', 'hop/v1')))
        $record = Read-TestCheckpointRecord $result
        Assert-Equal 'fail' $record.result
        Assert-Equal $false $record.tagged
        Assert-Equal @('pass', 'pass') @($record.checks | ForEach-Object { $_.verdict })
        Assert-True (@($result.Report | Where-Object { $_ -like 'tag: not created (git tag failed: *' }).Count -eq 1) "the report does not record the git tag failure: $($result.Report -join ' | ')"
        Assert-Equal 'checkpoint: FAIL (git tag)' $result.Report[-1]
        $summary = [System.IO.File]::ReadAllLines($result.SummaryPath)
        Assert-Contains $summary 'check tagger: pass'
        Assert-Equal 'checkpoint: FAIL (git tag)' $summary[-1]
    }
    finally
    {
        Remove-CheckpointFixture $fixture
    }
}

function Test-CheckpointTimedOutCheckLeavesNoTag
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-CheckpointFixture -Checkpoint "@{ TagPrefix = 'hop/'; Checks = @(@{ Name = 'slow'; Script = 'eng\slow.ps1'; TimeoutSeconds = 1 }, @{ Name = 'a'; Script = 'eng\a.ps1' }) }" -Scripts @('a') -Slow
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Invoke-TestCheckpoint $fixture
        $watch.Stop()
        Assert-Equal 1 $result.ExitCode
        Assert-Equal @() (Get-TestTagNames $fixture.Repo)
        $record = Read-TestCheckpointRecord $result
        Assert-Equal 'fail' $record.result
        Assert-Equal $true $record.checks[0].timedOut
        Assert-Equal 'FAIL (timed out after 1 s)' $record.checks[0].verdict
        Assert-Equal 'pass' $record.checks[1].verdict
        Assert-Equal 1 @(Get-Content -LiteralPath $fixture.Calls).Count
        Assert-Equal 'checkpoint: FAIL (slow)' $result.Report[-1]
        Assert-True ($watch.Elapsed.TotalSeconds -lt 30) "the checkpoint took $($watch.Elapsed.TotalSeconds) s, so the 60 s script was not killed at its 1 s timeout"
    }
    finally
    {
        Remove-CheckpointFixture $fixture
    }
}

function Test-CheckpointMissingScriptFails
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-CheckpointFixture -Checkpoint "@{ TagPrefix = 'hop/'; Checks = @(@{ Name = 'gone'; Script = 'eng\missing.ps1' }, @{ Name = 'a'; Script = 'eng\a.ps1' }) }" -Scripts @('a')
        $result = Invoke-TestCheckpoint $fixture
        Assert-Equal 1 $result.ExitCode
        Assert-Equal @() (Get-TestTagNames $fixture.Repo)
        $record = Read-TestCheckpointRecord $result
        Assert-Equal 'fail' $record.result
        Assert-Equal "FAIL (script missing: $(Join-Path $fixture.Repo 'eng\missing.ps1'))" $record.checks[0].verdict
        Assert-Equal 'pass' $record.checks[1].verdict
        Assert-Equal 'checkpoint: FAIL (gone)' $result.Report[-1]
    }
    finally
    {
        Remove-CheckpointFixture $fixture
    }
}

function Test-CheckpointRefusesADirtyTree
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-CheckpointFixture -Checkpoint "@{ TagPrefix = 'hop/'; Checks = @(@{ Name = 'a'; Script = 'eng\a.ps1' }) }" -Scripts @('a')
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\new.txt') -Text "new`n"
        Assert-Throws { Invoke-TestCheckpoint $fixture } -ErrorId 'Ipe.DirtyTree' -MessageLike '*1 changed path(s): src/new.txt*' | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $fixture.Calls)) 'a check ran in a dirty tree'
        Assert-Equal @() (Get-TestTagNames $fixture.Repo)
    }
    finally
    {
        Remove-CheckpointFixture $fixture
    }
}

function Test-CheckpointRefusesAnExistingTag
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-CheckpointFixture -Checkpoint "@{ TagPrefix = 'hop/'; Checks = @(@{ Name = 'a'; Script = 'eng\a.ps1' }) }" -Scripts @('a')
        Invoke-TestGit -Repo $fixture.Repo -Arguments @('tag', 'hop/v1') | Out-Null
        Assert-Throws { Invoke-TestCheckpoint $fixture } -ErrorId 'Ipe.TagExists' -MessageLike '*tag hop/v1 already exists*' | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $fixture.Calls)) 'a check ran although the tag exists'
        Assert-Equal @('hop/v1') (Get-TestTagNames $fixture.Repo)
    }
    finally
    {
        Remove-CheckpointFixture $fixture
    }
}

function Test-CheckpointWithoutConfigSectionFails
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-CheckpointFixture -Scripts @('a')
        Assert-Throws { Invoke-TestCheckpoint $fixture } -ErrorId 'Ipe.ConfigInvalid' -MessageLike "config *$([System.IO.Path]::GetFileName($fixture.Config)) has no Checkpoint section" | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $fixture.Calls)) 'a check ran without a Checkpoint section'
        Assert-Equal @() (Get-TestTagNames $fixture.Repo)
    }
    finally
    {
        Remove-CheckpointFixture $fixture
    }
}

function Test-HelpListsInvokeCheckpoint
{
    Import-IpeForTest
    $help = @(& $script:PwshPath -NoProfile -File $script:IpeEntryPath help Invoke-Checkpoint)
    Assert-Equal 0 $LASTEXITCODE
    $nonBlank = @($help | Where-Object { $_.Trim() })
    Assert-True ($nonBlank.Count -ge 1) 'help Invoke-Checkpoint printed nothing'
    Assert-True (@($nonBlank | Where-Object { $_ -notlike 'Invoke-Checkpoint *' }).Count -eq 0) "help Invoke-Checkpoint printed other lines: $($nonBlank -join ' | ')"
    Assert-True (@($nonBlank | Where-Object { $_ -like '*-Worktree*<string>*-Name*<string>*' }).Count -ge 1) 'help Invoke-Checkpoint does not show -Worktree and -Name'
    $all = @(& $script:PwshPath -NoProfile -File $script:IpeEntryPath help)
    Assert-Equal 0 $LASTEXITCODE
    Assert-True (@($all | Where-Object { $_ -like 'Invoke-Checkpoint *' }).Count -eq 1) 'help does not list Invoke-Checkpoint'
}

function Get-TestFastForwardEnvironment
{
    # Rebases create commits: the test identity, and commit.gpgsign=false through GIT_CONFIG_* (never git config).
    return (Get-TestGitIdentity) + @{ GIT_CONFIG_COUNT = '1'; GIT_CONFIG_KEY_0 = 'commit.gpgsign'; GIT_CONFIG_VALUE_0 = 'false'; IPE_CONFIG = $null }
}

function Invoke-TestFastForward
{
    param([Parameter(Mandatory)][hashtable]$Fixture, [string]$ReviewDir, [string]$FollowUpTicket)

    $gate = Get-TestGateArguments -ReviewDir $ReviewDir -FollowUpTicket $FollowUpTicket
    return Use-TestEnvironment -Variables (Get-TestFastForwardEnvironment) -ScriptBlock {
        Merge-Ticket -Integration $Fixture.Repo -Source $Fixture.Source -Id '01' -Feature demo -FastForwardOnly -ConfigPath $Fixture.Config @gate
    }
}

function Get-TestShortSha
{
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Revision)

    return [string](Invoke-TestGit -Repo $Repo -Arguments @('rev-parse', '--short', $Revision))
}

function Get-TestBranch
{
    param([Parameter(Mandatory)][string]$Repo)

    return [string](Invoke-TestGit -Repo $Repo -Arguments @('symbolic-ref', '--short', 'HEAD'))
}

function Get-TestRebaseInProgress
{
    param([Parameter(Mandatory)][string]$Repo)

    foreach ($name in @('rebase-merge', 'rebase-apply'))
    {
        if (Test-Path -LiteralPath ([string](Invoke-TestGit -Repo $Repo -Arguments @('rev-parse', '--path-format=absolute', '--git-path', $name))))
        {
            return $true
        }
    }

    return $false
}

function Test-MergeTicketFastForwardRebasesChecksAndFastForwards
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $result = Invoke-TestFastForward -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        $newHead = Get-TestRevision $fixture.Source
        Assert-True ($newHead -ne $fixture.SourceHead) 'the source branch was not rebased'
        Assert-Equal 1 $state.Checks.Count ' (full check calls; a record for the original head does not cover the rebased one)'
        Assert-True ($state.Checks[0].Worktree -ieq $fixture.Source) "the check ran in $($state.Checks[0].Worktree), not the source tree"
        Assert-Equal $fixture.PreTip $state.Checks[0].Base
        Assert-Equal 'ff-01' $state.Checks[0].Tag
        Assert-Equal 1 $state.Mutations.Count ' (mutation runs)'
        Assert-Equal @('m-other') $state.Mutations[0].Only
        Assert-Equal 'ff-01-mutations' $state.Mutations[0].Tag
        Assert-Equal $newHead (Get-TestRevision $fixture.Repo)
        Assert-Equal $newHead $result.Commit
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo 'HEAD^')
        Assert-Equal 2 @(([string](Invoke-TestGit -Repo $fixture.Repo -Arguments @('rev-list', '--parents', '-n', '1', 'HEAD'))).Split(' ')).Count ' (HEAD has more than one parent)'
        Assert-Equal $fixture.SourceHead $result.RebasedFrom
        Assert-Equal 'ticket/01' (Get-TestBranch $fixture.Source)
        Assert-Equal 'main' (Get-TestBranch $fixture.Repo)
        $origShort = Get-TestShortSha $fixture.Repo $fixture.SourceHead
        $preShort = Get-TestShortSha $fixture.Repo $fixture.PreTip
        $newShort = Get-TestShortSha $fixture.Repo $newHead
        Assert-Contains $result.Report "rebased ticket/01 from $origShort onto ${preShort}: now $newShort"
        Assert-Contains $result.Report "fast-forwarded main from $preShort to $newShort"
        Assert-True (@($result.Report | Where-Object { $_ -like 'merge: pass (full check of * passed (tag ff-01); mutations m-other as expected)' }).Count -eq 1) 'the pass line is missing'
        Assert-Equal @() (Get-TestStatus $fixture.Repo)
        Assert-Equal @('?? .ipe-logs/last-full-check.json') (Get-TestStatus $fixture.Source)
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketFastForwardWithConfiguredDeniedHandoffReusesTheCheck
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -ConfigOverrides @{ Commit = "@{ Types = @('feat', 'fix', 'chore'); DenyNames = @('HANDOFF*.md'); DenySegments = @('.vs') }" }
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead -DirtyPaths @('handoff-ff-01.md'))
        $result = Invoke-TestFastForward -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 0 $state.Checks.Count ' (full check calls)'
        Assert-Equal 0 $state.Mutations.Count ' (mutation runs)'
        Assert-Equal $fixture.SourceHead $result.Commit
        Assert-Contains $result.Report 'line endings: pass'
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketFastForwardWithCoveringRecordSkipsTheCheck
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        [void](Write-ImplementerRecord -Fixture $fixture -Head $fixture.SourceHead)
        $result = Invoke-TestFastForward -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 0 $state.Checks.Count ' (full check calls)'
        Assert-Equal 0 $state.Mutations.Count ' (mutation runs)'
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Repo)
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Source)
        Assert-Equal $fixture.SourceHead $result.Commit
        Assert-Equal $null $result.RebasedFrom
        Assert-Contains $result.Report "already on top of $(Get-TestShortSha $fixture.Repo $fixture.PreTip): ticket/01 at $(Get-TestShortSha $fixture.Repo $fixture.SourceHead), no rebase"
        Assert-Contains $result.Report 'line endings: pass'
        Assert-True (@($result.Report | Where-Object { $_ -like 'merge: pass (verified by the implementer at *' }).Count -eq 1) 'the pass line is missing'
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketFastForwardRebaseConflictExitsThreeAndTouchesNothing
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -Conflict
        $output = Use-TestEnvironment -Variables (Get-TestFastForwardEnvironment) -ScriptBlock {
            & $script:PwshPath -NoProfile -File $script:IpeEntryPath Merge-Ticket -Integration $fixture.Repo -Source $fixture.Source -Id 01 -Feature demo -FastForwardOnly -ConfigPath $fixture.Config 2>&1
        }
        Assert-Equal 3 $LASTEXITCODE
        $text = ($output | ForEach-Object { "$_" }) -join "`n"
        Assert-Contains $text 'conflicted in: src/Calc.cs'
        Assert-Contains $text 'rebase aborted, both branches unchanged'
        Assert-Contains $text "git rebase $($fixture.PreTip)"
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Source)
        Assert-Equal 'ticket/01' (Get-TestBranch $fixture.Source)
        Assert-Equal $false (Get-TestRebaseInProgress $fixture.Source)
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo)
        Assert-Equal 'main' (Get-TestBranch $fixture.Repo)
        Assert-Equal @() (Get-TestStatus $fixture.Repo)
        Assert-Equal @() (Get-TestStatus $fixture.Source)
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketFastForwardRefusesWhenTheCheckFails
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState -CheckExit 1
        $result = Invoke-TestFastForward -Fixture $fixture
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 1 $state.Checks.Count ' (full check calls)'
        Assert-Equal 0 $state.Mutations.Count ' (mutation runs)'
        Assert-Equal $null $result.Commit
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo)
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Source 'HEAD^')
        Assert-Equal $fixture.SourceHead $result.RebasedFrom
        Assert-Equal 'ticket/01' (Get-TestBranch $fixture.Source)
        $origShort = Get-TestShortSha $fixture.Repo $fixture.SourceHead
        Assert-True (@($result.Report | Where-Object { $_ -like "main untouched at *; ticket/01 stays rebased at * (it was $origShort before the rebase: git reset --hard $($fixture.SourceHead) in *" }).Count -eq 1) 'the kept rebase and the original sha are not reported'
        Assert-True (@($result.Report | Where-Object { $_ -like 'merge: FAIL (full check of * against * failed)' }).Count -eq 1) 'the failure is not reported'
        Assert-Equal @() (Get-TestStatus $fixture.Repo)
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketFastForwardRejectsContinue
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        Assert-Throws { Merge-Ticket -Integration $dir -Source $dir -Id '01' -Feature demo -FastForwardOnly -Continue } -ErrorId 'Ipe.BadArguments' -MessageLike '-FastForwardOnly takes no -Continue*' | Out-Null
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-MergeTicketFastForwardRefusesMergeCommitsThatNeedARebase
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $fixture.Source -Arguments @('-c', 'commit.gpgsign=false', 'merge', '--no-ff', '--no-edit', 'main') | Out-Null
        }

        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\Third.cs') -Text "class Third`r`n{`r`n}`r`n"
        New-TempCommit -Repo $fixture.Repo -Message 'feat(00): add Third'
        $sourceHead = Get-TestRevision $fixture.Source
        $integrationHead = Get-TestRevision $fixture.Repo
        Assert-Throws { Invoke-TestFastForward -Fixture $fixture } -ErrorId 'Ipe.BadArguments' -MessageLike '*ticket/01 contains 1 merge commit(s) since *; a rebase would drop them*' | Out-Null
        Assert-Equal $sourceHead (Get-TestRevision $fixture.Source)
        Assert-Equal 'ticket/01' (Get-TestBranch $fixture.Source)
        Assert-Equal $integrationHead (Get-TestRevision $fixture.Repo)
        Assert-Equal $false (Get-TestRebaseInProgress $fixture.Source)
        Assert-Equal 0 $state.Checks.Count ' (full check calls)'
        Assert-Equal 0 $state.Mutations.Count ' (mutation runs)'
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketFastForwardNothingToMergeHasRebasedFrom
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture
        $state = New-MergeState
        Invoke-TestGit -Repo $fixture.Source -Arguments @('reset', '-q', '--hard', $fixture.PreTip) | Out-Null
        $result = Invoke-TestFastForward -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $null $result.RebasedFrom
        Assert-Equal $null $result.Commit
        Assert-True (@($result.Report | Where-Object { $_ -like 'nothing to merge: ticket/01 at * is already in main at *' }).Count -eq 1) 'nothing to merge is not reported'
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo)
        Assert-Equal 0 $state.Checks.Count ' (full check calls)'
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-RebaseStopClassification
{
    Import-IpeForTest
    $onto = 'a' * 40
    $conflict = Invoke-IpePrivate -ScriptBlock {
        param($sha)
        New-IpeRebaseStopError -Branch 'ticket/01' -Onto $sha -OntoShort 'aaaaaaa' -Source '<source tree>' -Unmerged @('src/Calc.cs', 'src/Other.cs') -Output 'CONFLICT (content)'
    } -ArgumentList @($onto)
    Assert-Equal 'Ipe.RebaseConflict' $conflict.Exception.Data['IpeErrorId']
    Assert-Contains $conflict.Exception.Message 'rebase of ticket/01 onto aaaaaaa conflicted in: src/Calc.cs, src/Other.cs; rebase aborted, both branches unchanged'
    Assert-Contains $conflict.Exception.Message "In <source tree>, run ``git rebase $onto``"
    $stopped = Invoke-IpePrivate -ScriptBlock {
        param($sha)
        New-IpeRebaseStopError -Branch 'ticket/01' -Onto $sha -OntoShort 'aaaaaaa' -Source '<source tree>' -Unmerged @() -Output 'error: The following untracked working tree files would be overwritten'
    } -ArgumentList @($onto)
    Assert-Equal 'Ipe.GitFailed' $stopped.Exception.Data['IpeErrorId']
    Assert-Equal 'rebase of ticket/01 onto aaaaaaa stopped without a conflict: error: The following untracked working tree files would be overwritten; rebase aborted, both branches unchanged' $stopped.Exception.Message
}

function Test-RebaseAbortRecoveryRestoresBothBranches
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -Conflict
        Use-TestEnvironment -Variables (Get-TestFastForwardEnvironment) -ScriptBlock {
            $rebase = Invoke-Git -Worktree $fixture.Source -Arguments @('rebase', $fixture.PreTip) -AllowExitCodes @(0, 1)
            Assert-Equal 1 $rebase.ExitCode ' (the hand-started rebase did not stop)'
        }

        Assert-Equal $true (Get-TestRebaseInProgress $fixture.Source)
        $config = Invoke-IpePrivate -ScriptBlock { param($p) Import-IpeConfig -ConfigPath $p } -ArgumentList @($fixture.Config)
        $stop = {
            param($source, $origHead, $integration, $preTip, $settings)
            Stop-IpeRebase -Source $source -Branch 'ticket/01' -OrigHead $origHead -Integration $integration -PreTip $preTip -Config $settings
        }
        $line = Invoke-IpePrivate -ScriptBlock $stop -ArgumentList @($fixture.Source, $fixture.SourceHead, $fixture.Repo, $fixture.PreTip, $config)
        Assert-Equal "rebase aborted; ticket/01 unchanged at $(Get-TestShortSha $fixture.Repo $fixture.SourceHead)" $line
        Assert-Equal $fixture.SourceHead (Get-TestRevision $fixture.Source)
        Assert-Equal 'ticket/01' (Get-TestBranch $fixture.Source)
        Assert-Equal $false (Get-TestRebaseInProgress $fixture.Source)
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo)
        Assert-Equal @() (Get-TestStatus $fixture.Source)

        Assert-Throws { Invoke-IpePrivate -ScriptBlock $stop -ArgumentList @($fixture.Source, $fixture.PreTip, $fixture.Repo, $fixture.PreTip, $config) } -ErrorId 'Ipe.RebaseAbortFailed' -MessageLike "*is on ticket/01 at $($fixture.SourceHead) (expected ticket/01 at $($fixture.PreTip))*" | Out-Null
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-ResolveTicketFlipsStatusTicksBoxesAppendsTheCommentAndCommitsOnlyTheTicket
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    try
    {
        $config = New-WorkflowConfig -Directory $configDir
        $ticket = Join-Path $repo '.scratch\demo\issues\01-demo.md'
        Write-TestBytes -Path $ticket -Bom -Text ("# 01 Demo`r`n`r`n**Status:** ready-for-agent`r`n`r`n## Acceptance criteria`r`n`r`n- [ ] First`r`n- [x] Second`r`n  - [ ] Nested`r`n`r`n" +
            "## Comments`r`n`r`n### Earlier`r`n`r`n- old comment`r`n")
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n}`r`n"
        New-TempCommit -Repo $repo -Message 'base'
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n    int X;`r`n}`r`n"
        $commentFile = Join-Path $configDir 'comment.md'
        Write-TestBytes -Path $commentFile -Text "### 2026-01-01 merged`n`n- Merge: abc1234`n"
        $result = Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Resolve-Ticket -Worktree $repo -TicketFile $ticket -Id '01' -CommentFile $commentFile -ConfigPath $config
        }
        Assert-Equal 0 $result.ExitCode
        $expected = "# 01 Demo`r`n`r`n**Status:** resolved`r`n`r`n## Acceptance criteria`r`n`r`n- [x] First`r`n- [x] Second`r`n  - [x] Nested`r`n`r`n" +
        "## Comments`r`n`r`n### Earlier`r`n`r`n- old comment`r`n`r`n### 2026-01-01 merged`r`n`r`n- Merge: abc1234`r`n"
        $expectedBytes = [byte[]](@(0xEF, 0xBB, 0xBF) + [System.Text.Encoding]::UTF8.GetBytes($expected))
        Assert-Equal $expectedBytes ([System.IO.File]::ReadAllBytes($ticket))
        Assert-Equal "chore(01): resolve ticket`n" (Get-TestCommitMessage $repo)
        Assert-Equal @('.scratch/demo/issues/01-demo.md') (Get-TestCommitFiles $repo)
        Assert-Equal @(' M src/a.cs') (Get-TestStatus $repo)

        $head = Get-TestRevision $repo
        $second = Join-Path $repo '.scratch\demo\issues\02-demo.md'
        Write-TestBytes -Path $second -Text "Status: needs-triage`n`n## Comments`n`n- first`n`n## Notes`n`nkeep`n"
        Write-TestBytes -Path $commentFile -Text "- second`r`n"
        $plain = Resolve-Ticket -Worktree $repo -TicketFile $second -Id '02' -CommentFile $commentFile -NoCommit -ConfigPath $config
        Assert-Equal 0 $plain.ExitCode
        Assert-Equal "Status: resolved`n`n## Comments`n`n- first`n`n- second`n`n## Notes`n`nkeep`n" ([System.IO.File]::ReadAllText($second))
        Assert-Equal $head (Get-TestRevision $repo)
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-NewTicketWorktreeCreatesBranchWorktreeDriveAndLedgerRow
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    $letter = @(Get-FreeTestDriveLetter)[0]
    $worktree = Join-Path $repo '.worktrees\03'
    try
    {
        $config = New-WorkflowConfig -Directory $configDir -Letter $letter
        Write-TestBytes -Path (Join-Path $repo 'base.txt') -Text "base`r`n"
        New-TempCommit -Repo $repo -Message 'base'
        $base = Get-TestRevision $repo
        $short = [string](Invoke-TestGit -Repo $repo -Arguments @('rev-parse', '--short', $base))
        $ledger = Join-Path $configDir 'ledger.md'
        Copy-Item -LiteralPath (Join-Path $script:FixturesRoot 'ledger.md') -Destination $ledger
        $result = New-TicketWorktree -RepoRoot $repo -Id '03' -Branch 'demo/03-third' -Base 'main' -LedgerPath $ledger -ConfigPath $config
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $base (Get-TestRevision $repo 'demo/03-third')
        Assert-Equal $base $result.Base
        Assert-True (Test-Path -LiteralPath (Join-Path $worktree 'base.txt')) 'the worktree was not checked out'
        Assert-Contains @(Invoke-TestGit -Repo $repo -Arguments @('worktree', 'list', '--porcelain')) 'branch refs/heads/demo/03-third'
        $mapping = 'no drive'
        if ($IsWindows) {
            Assert-Equal $letter $result.Drive
            Assert-True (Test-Path -LiteralPath "${letter}:\base.txt") 'the drive does not show the worktree'
            $mapping = "drive ${letter}:"
        } else { Assert-True (!$result.Drive) }
        $row = @([System.IO.File]::ReadAllLines($ledger) | Where-Object { $_.StartsWith('| 03 |') })
        Assert-Equal @("| 03 | active | 03 / demo/03-third | $short |  | $mapping |") $row
        Assert-Equal 0 @($result.Report | Where-Object { $_.StartsWith('seed') }).Count ' (no WorktreeSeed, no seed lines)'
        Assert-Throws { New-TicketWorktree -RepoRoot $repo -Id '04' -Branch 'demo/03-third' -Base 'main' -ConfigPath $config } -ErrorId 'Ipe.BranchExists' | Out-Null
        Assert-Throws { New-TicketWorktree -RepoRoot $repo -Id '03' -Branch 'demo/03-other' -Base 'main' -ConfigPath $config } -ErrorId 'Ipe.PathExists' | Out-Null
        Assert-Equal 1 @(Invoke-TestGit -Repo $repo -Arguments @('branch', '--list', 'demo/*')).Count ' (a refused call created a branch)'
    }
    finally
    {
        Remove-TestSubst -Letter $letter -Target $worktree
        if (Test-Path -LiteralPath $worktree)
        {
            Invoke-TestGit -Repo $repo -Arguments @('worktree', 'remove', '--force', $worktree) | Out-Null
        }

        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-NewTicketWorktreeSeedsCopiesAndSkipWorktree
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    $worktree = Join-Path $repo '.worktrees\05'
    try
    {
        $config = New-WorkflowConfig -Directory $configDir -ConfigOverrides @{ UseSubst = '$false'; WorktreeSeed = "@{ Copy = @('deps', 'vendor'); SkipWorktree = @('app.config') }" }
        Write-TestBytes -Path (Join-Path $repo '.gitignore') -Text "deps/`nvendor/*`n!vendor/keep.txt`n"
        Write-TestBytes -Path (Join-Path $repo 'app.config') -Text 'committed'
        Write-TestBytes -Path (Join-Path $repo 'vendor\keep.txt') -Text 'committed'
        New-TempCommit -Repo $repo -Message 'base'
        Write-TestBytes -Path (Join-Path $repo 'deps\a\b.txt') -Text 'deep'
        Write-TestBytes -Path (Join-Path $repo 'deps\c.txt') -Text 'top'
        Write-TestBytes -Path (Join-Path $repo 'vendor\pkg\lib.dll') -Text 'library'
        Write-TestBytes -Path (Join-Path $repo 'vendor\keep.txt') -Text 'main edit'
        $result = New-TicketWorktree -RepoRoot $repo -Id '05' -Branch 'demo/05-seed' -Base 'main' -ConfigPath $config
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 'deep' ([System.IO.File]::ReadAllText((Join-Path $worktree 'deps\a\b.txt')))
        Assert-Equal 'top' ([System.IO.File]::ReadAllText((Join-Path $worktree 'deps\c.txt')))
        Assert-Equal 'library' ([System.IO.File]::ReadAllText((Join-Path $worktree 'vendor\pkg\lib.dll')))
        Assert-Equal 'committed' ([System.IO.File]::ReadAllText((Join-Path $worktree 'vendor\keep.txt'))) ' (a tracked file was overwritten)'
        Assert-True ([string](Invoke-TestGit -Repo $worktree -Arguments @('ls-files', '-v', 'app.config'))).StartsWith('S ') 'app.config is not skip-worktree'
        Write-TestBytes -Path (Join-Path $worktree 'app.config') -Text 'rewritten by the build'
        Assert-Equal 0 @(Invoke-TestGit -Repo $worktree -Arguments @('status', '--porcelain', '--untracked-files=all')).Count ' (seeding left changes in git status)'
        Assert-Contains $result.Report 'seed: deps: copied 2 file(s), kept 0 already in the tree'
        Assert-Contains $result.Report 'seed: vendor: copied 1 file(s), kept 1 already in the tree'
        Assert-Contains $result.Report 'seed: skip-worktree app.config'
        Assert-Contains $result.Report "seed: remove this tree with 'git worktree remove --force $($result.Path)'"
    }
    finally
    {
        if (Test-Path -LiteralPath $worktree)
        {
            Invoke-TestGit -Repo $repo -Arguments @('worktree', 'remove', '--force', $worktree) | Out-Null
        }

        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-NewTicketWorktreeRunsInstallAfterSeeding
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    $worktree = Join-Path $repo '.worktrees\05i'
    try
    {
        $config = New-WorkflowConfig -Directory $configDir -ConfigOverrides @{ UseSubst = '$false'; WorktreeSeed = "@{ Copy = @('deps'); Install = @{ Command = @('cmd.exe', '/d', '/c', 'echo ok> installed.txt'); WorkingDirectory = 'web' } }" }
        Write-TestBytes -Path (Join-Path $repo '.gitignore') -Text "deps/`nweb/installed.txt`n"
        Write-TestBytes -Path (Join-Path $repo 'web\placeholder.txt') -Text 'committed'
        New-TempCommit -Repo $repo -Message 'base'
        Write-TestBytes -Path (Join-Path $repo 'deps\a.txt') -Text 'dep'
        $result = New-TicketWorktree -RepoRoot $repo -Id '05i' -Branch 'demo/05i-install' -Base 'main' -ConfigPath $config
        Assert-Equal 0 $result.ExitCode
        Assert-True (Test-Path -LiteralPath (Join-Path $worktree 'web\installed.txt')) 'the install command did not create its marker file'
        $seedIndex = [array]::FindIndex([string[]]$result.Report, [Predicate[string]] { param($line) $line -like 'seed: *' })
        $installIndex = [array]::FindIndex([string[]]$result.Report, [Predicate[string]] { param($line) $line -like 'install: ran *' })
        Assert-True ($installIndex -gt $seedIndex) 'the install report line does not follow the seed report lines'
        Assert-True (@($result.Report | Where-Object { $_ -like "install: ran '$script:InstallShell echo ok> installed.txt' in web (*s)" }).Count -eq 1) 'the install report line is missing or malformed'
    }
    finally
    {
        if (Test-Path -LiteralPath $worktree)
        {
            Invoke-TestGit -Repo $repo -Arguments @('worktree', 'remove', '--force', $worktree) | Out-Null
        }

        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-NewTicketWorktreeFailsWhenInstallFails
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    $worktree = Join-Path $repo '.worktrees\05f'
    try
    {
        $config = New-WorkflowConfig -Directory $configDir -ConfigOverrides @{ UseSubst = '$false'; WorktreeSeed = "@{ Install = @{ Command = @('cmd.exe', '/d', '/c', 'exit 3'); WorkingDirectory = 'web' } }" }
        Write-TestBytes -Path (Join-Path $repo 'web\placeholder.txt') -Text 'committed'
        New-TempCommit -Repo $repo -Message 'base'
        Assert-Throws { New-TicketWorktree -RepoRoot $repo -Id '05f' -Branch 'demo/05f-install' -Base 'main' -ConfigPath $config } -ErrorId 'Ipe.InstallFailed' -MessageLike '*exit code 3*git worktree remove --force*git branch -D*' | Out-Null
        Assert-True (Test-Path -LiteralPath $worktree) 'the tree named in the error does not exist'
    }
    finally
    {
        if (Test-Path -LiteralPath $worktree)
        {
            Invoke-TestGit -Repo $repo -Arguments @('worktree', 'remove', '--force', $worktree) | Out-Null
        }

        if (@(Invoke-TestGit -Repo $repo -Arguments @('branch', '--list', 'demo/05f-install')).Count -gt 0)
        {
            Invoke-TestGit -Repo $repo -Arguments @('branch', '-D', 'demo/05f-install') | Out-Null
        }

        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-NewTicketWorktreeRunsEveryInstallInOrder
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    $worktree = Join-Path $repo '.worktrees\05l'
    try
    {
        $seed = "@{ Install = @(@{ Command = @('cmd.exe', '/d', '/c', 'echo ok> first.txt'); WorkingDirectory = 'web' }, @{ Command = @('cmd.exe', '/d', '/c', 'echo ok> second.txt'); WorkingDirectory = 'e2e' }) }"
        $config = New-WorkflowConfig -Directory $configDir -ConfigOverrides @{ UseSubst = '$false'; WorktreeSeed = $seed }
        Write-TestBytes -Path (Join-Path $repo '.gitignore') -Text "web/first.txt`ne2e/second.txt`n"
        Write-TestBytes -Path (Join-Path $repo 'web\placeholder.txt') -Text 'committed'
        Write-TestBytes -Path (Join-Path $repo 'e2e\placeholder.txt') -Text 'committed'
        New-TempCommit -Repo $repo -Message 'base'
        $result = New-TicketWorktree -RepoRoot $repo -Id '05l' -Branch 'demo/05l-installs' -Base 'main' -ConfigPath $config
        Assert-Equal 0 $result.ExitCode
        Assert-True (Test-Path -LiteralPath (Join-Path $worktree 'web\first.txt')) 'the first install did not create its marker file'
        Assert-True (Test-Path -LiteralPath (Join-Path $worktree 'e2e\second.txt')) 'the second install did not create its marker file'
        $firstIndex = [array]::FindIndex([string[]]$result.Report, [Predicate[string]] { param($line) $line -like "install: ran '$script:InstallShell echo ok> first.txt' in web (*s)" })
        $secondIndex = [array]::FindIndex([string[]]$result.Report, [Predicate[string]] { param($line) $line -like "install: ran '$script:InstallShell echo ok> second.txt' in e2e (*s)" })
        Assert-True ($firstIndex -ge 0) 'the first install report line is missing or malformed'
        Assert-True ($secondIndex -gt $firstIndex) 'the second install report line does not follow the first'
    }
    finally
    {
        if (Test-Path -LiteralPath $worktree)
        {
            Invoke-TestGit -Repo $repo -Arguments @('worktree', 'remove', '--force', $worktree) | Out-Null
        }

        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-NewTicketWorktreeSkipsAMissingInstallDirectoryWhenAllowed
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    $worktree = Join-Path $repo '.worktrees\05m'
    try
    {
        $seed = "@{ Install = @(@{ Command = @('cmd.exe', '/d', '/c', 'exit 3'); WorkingDirectory = 'tests\e2e'; SkipWhenMissing = `$true }, @{ Command = @('cmd.exe', '/d', '/c', 'echo ok> installed.txt'); WorkingDirectory = 'web' }) }"
        $config = New-WorkflowConfig -Directory $configDir -ConfigOverrides @{ UseSubst = '$false'; WorktreeSeed = $seed }
        Write-TestBytes -Path (Join-Path $repo '.gitignore') -Text "web/installed.txt`n"
        Write-TestBytes -Path (Join-Path $repo 'web\placeholder.txt') -Text 'committed'
        New-TempCommit -Repo $repo -Message 'base'
        $result = New-TicketWorktree -RepoRoot $repo -Id '05m' -Branch 'demo/05m-skip' -Base 'main' -ConfigPath $config
        Assert-Equal 0 $result.ExitCode
        Assert-Contains $result.Report 'install: skipped (tests\e2e does not exist in this tree)'
        Assert-True (Test-Path -LiteralPath (Join-Path $worktree 'web\installed.txt')) 'the install after the skipped one did not run'
    }
    finally
    {
        if (Test-Path -LiteralPath $worktree)
        {
            Invoke-TestGit -Repo $repo -Arguments @('worktree', 'remove', '--force', $worktree) | Out-Null
        }

        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-NewTicketWorktreeRefusesABadSeedBeforeCreatingTheTree
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDirs = [System.Collections.Generic.List[string]]::new()
    try
    {
        Write-TestBytes -Path (Join-Path $repo 'base.txt') -Text 'base'
        Write-TestBytes -Path (Join-Path $repo 'lib\a.txt') -Text 'lib'
        New-TempCommit -Repo $repo -Message 'base'
        Write-TestBytes -Path (Join-Path $repo 'loose\a.txt') -Text 'not ignored'
        $cases = @(
            @{ Seed = "@{ Copy = @('absent') }"; ErrorId = 'Ipe.SeedSourceMissing' }
            @{ Seed = "@{ Copy = @('loose') }"; ErrorId = 'Ipe.SeedNotIgnored' }
            @{ Seed = "@{ SkipWorktree = @('nope.config') }"; ErrorId = 'Ipe.SeedNotTracked' }
            @{ Seed = "@{ SkipWorktree = @('lib') }"; ErrorId = 'Ipe.SeedNotTracked' }
        )
        foreach ($case in $cases)
        {
            $configDir = New-TempDir
            $configDirs.Add($configDir)
            $config = New-WorkflowConfig -Directory $configDir -ConfigOverrides @{ UseSubst = '$false'; WorktreeSeed = $case.Seed }
            Assert-Throws { New-TicketWorktree -RepoRoot $repo -Id '06' -Branch 'demo/06-bad' -Base 'main' -ConfigPath $config } -ErrorId $case.ErrorId | Out-Null
            Assert-Equal 0 @(Invoke-TestGit -Repo $repo -Arguments @('branch', '--list', 'demo/*')).Count " (a refused $($case.Seed) created a branch)"
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $repo '.worktrees\06'))) "a refused $($case.Seed) created the tree"
        }
    }
    finally
    {
        Remove-TempDir $repo
        foreach ($configDir in $configDirs)
        {
            Remove-TempDir $configDir
        }
    }
}

function Test-NewTicketWorktreeRefusesSeededFilesGitDoesNotIgnore
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    $worktree = Join-Path $repo '.worktrees\07'
    try
    {
        $config = New-WorkflowConfig -Directory $configDir -ConfigOverrides @{ UseSubst = '$false'; WorktreeSeed = "@{ Copy = @('deps') }" }
        Write-TestBytes -Path (Join-Path $repo '.gitignore') -Text "deps/*`n!deps/note.txt`n"
        Write-TestBytes -Path (Join-Path $repo 'base.txt') -Text 'base'
        New-TempCommit -Repo $repo -Message 'base'
        $first = Get-TestRevision $repo
        Write-TestBytes -Path (Join-Path $repo 'deps\note.txt') -Text 'tracked later'
        New-TempCommit -Repo $repo -Message 'note'
        Write-TestBytes -Path (Join-Path $repo 'deps\lib.dll') -Text 'ignored'
        Assert-Throws { New-TicketWorktree -RepoRoot $repo -Id '07' -Branch 'demo/07-loose' -Base $first -ConfigPath $config } -ErrorId 'Ipe.SeedNotIgnored' -MessageLike '*deps/note.txt*git worktree remove --force*' | Out-Null
        Assert-True (Test-Path -LiteralPath $worktree) 'the tree named in the error does not exist'
    }
    finally
    {
        if (Test-Path -LiteralPath $worktree)
        {
            Invoke-TestGit -Repo $repo -Arguments @('worktree', 'remove', '--force', $worktree) | Out-Null
        }

        if (@(Invoke-TestGit -Repo $repo -Arguments @('branch', '--list', 'demo/07-loose')).Count -gt 0)
        {
            Invoke-TestGit -Repo $repo -Arguments @('branch', '-D', 'demo/07-loose') | Out-Null
        }

        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Get-TestLedgerText
{
    # The fixture ledger as CRLF text, whatever the checkout's line endings.
    return [System.IO.File]::ReadAllText((Join-Path $script:FixturesRoot 'ledger.md')).Replace("`r`n", "`n").Replace("`n", "`r`n")
}

function Read-TestLedgerLines
{
    # Lines of a BOM + CRLF ledger; throws if the BOM is gone or a bare LF crept in.
    param([Parameter(Mandatory)][string]$Path)

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    Assert-True ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) 'the BOM was lost'
    $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
    Assert-True (-not $text.Replace("`r`n", '').Contains("`n")) 'a bare LF was written'
    return , [string[]]($text -split "`r`n")
}

function Test-UpdateLedgerEditsOnlyTheTargetedRow
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $path = Join-Path $dir 'ledger.md'
        Write-TestBytes -Path $path -Text (Get-TestLedgerText) -Bom
        $before = Read-TestLedgerLines $path
        $index = [array]::IndexOf($before, '| 02 | active | demo-02 / demo/02-second | 3333333c | impl wf_fedcba9876543210 | pipe \| inside |')
        Assert-True ($index -gt 0) 'fixture row 02 not found'
        $result = Update-Ledger -LedgerPath $path -Ticket '02' -State 'resolved' -Workflow 'wf_00112233445566aa' -WorkflowRole 'merger' -AppendNote 'merged'
        Assert-Equal 0 $result.ExitCode
        $after = Read-TestLedgerLines $path
        $expected = [string[]]$before.Clone()
        $expected[$index] = '| 02 | resolved | demo-02 / demo/02-second | 3333333c | impl wf_fedcba9876543210; merger wf_00112233445566aa | pipe \| inside; merged |'
        Assert-Equal $expected $after

        [void](Update-Ledger -LedgerPath $path -Ticket '02' -Workflow 'wf_00112233445566aa' -WorkflowRole 'merger')
        Assert-Equal $expected (Read-TestLedgerLines $path) ' (a repeated workflow id was appended twice)'

        [void](Update-Ledger -LedgerPath $path -Ticket '01' -SourceHead '9999999d')
        $ticketsRow = [array]::IndexOf($expected, '| 01 | resolved | demo-01 / demo/01-first | 1111111a | impl wf_0123456789abcdef | merge 2222222b |')
        $expected[$ticketsRow] = '| 01 | resolved | demo-01 / demo/01-first | 9999999d | impl wf_0123456789abcdef | merge 2222222b |'
        Assert-Equal $expected (Read-TestLedgerLines $path) ' (row 01 of the tickets table, not of the checks table, must change)'
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-UpdateLedgerRefusesUnconfirmedWorkflowIdsAndAppendsMissingRows
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $path = Join-Path $dir 'ledger.md'
        Write-TestBytes -Path $path -Text (Get-TestLedgerText) -Bom
        $bytes = [System.IO.File]::ReadAllBytes($path)
        foreach ($bad in @('wf_123', 'wf_0123456789abcdef?', 'unconfirmed', 'WF_0123456789ABCDEF'))
        {
            Assert-Throws { Update-Ledger -LedgerPath $path -Ticket '01' -Workflow $bad -WorkflowRole 'impl' } -ErrorId 'Ipe.BadWorkflowId' -MessageLike '*record ids only from the run_workflow result*' | Out-Null
        }

        Assert-Equal $bytes ([System.IO.File]::ReadAllBytes($path))
        & $script:PwshPath -NoProfile -File $script:IpeEntryPath Update-Ledger -LedgerPath $path -Ticket 01 -Workflow wf_bad -WorkflowRole impl 2>$null | Out-Null
        Assert-Equal 1 $LASTEXITCODE
        Assert-Throws { Update-Ledger -LedgerPath $path -Ticket '04' -Note 'new' } -ErrorId 'Ipe.BadArguments' -MessageLike "row '04' is not in the ledger*" | Out-Null
        Assert-Equal $bytes ([System.IO.File]::ReadAllBytes($path))

        $before = Read-TestLedgerLines $path
        $result = Update-Ledger -LedgerPath $path -Ticket '04' -State 'pending' -Note 'new'
        Assert-Equal $true $result.Appended
        $index = [array]::IndexOf($before, '| 03 | pending | | | | |')
        $expected = [System.Collections.Generic.List[string]]::new([string[]]$before)
        $expected.Insert($index + 1, '| 04 | pending |  |  |  | new |')
        Assert-Equal $expected.ToArray() (Read-TestLedgerLines $path)
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-UpdateLedgerWritesTheSessionsColumnWhenPresent
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $path = Join-Path $dir 'ledger.md'
        $text = @(
            '# Run ledger'
            ''
            '| # | State | Worktree / branch | Source HEAD | Workflows | Sessions | Notes |'
            '|---|---|---|---|---|---|---|'
            '| 01 | resolved | demo-01 / demo/01-first | 1111111a | impl wf_0123456789abcdef | sess_old | done |'
            '| 02 | active | demo-02 / demo/02-second | 3333333c | impl wf_fedcba9876543210 | - | working |'
            ''
        ) -join "`r`n"
        Write-TestBytes -Path $path -Text $text -Bom
        $before = Read-TestLedgerLines $path
        $first = Update-Ledger -LedgerPath $path -Ticket '02' -Session 'sess_a'
        Assert-Equal 0 $first.ExitCode
        $result = Update-Ledger -LedgerPath $path -Ticket '02' -Session 'sess_b'
        Assert-Equal 0 $result.ExitCode
        $expected = [string[]]$before.Clone()
        $expected[5] = '| 02 | active | demo-02 / demo/02-second | 3333333c | impl wf_fedcba9876543210 | sess_b | working |'
        Assert-Equal $expected (Read-TestLedgerLines $path)
        Assert-True (@($result.Report | Where-Object { $_ -like 'session not recorded*' }).Count -eq 0) 'a ledger with a Sessions column reported a skipped session'

        $fixture = Join-Path $dir 'fixture-ledger.md'
        Write-TestBytes -Path $fixture -Text (Get-TestLedgerText) -Bom
        $bytes = [System.IO.File]::ReadAllBytes($fixture)
        $skipped = Update-Ledger -LedgerPath $fixture -Ticket '03' -Session 'sess_x'
        Assert-Equal 0 $skipped.ExitCode
        Assert-Equal $bytes ([System.IO.File]::ReadAllBytes($fixture))
        Assert-Contains $skipped.Report "session not recorded: the ledger table has no 'Sessions' column"
        Assert-Throws { Update-Ledger -LedgerPath $path -Ticket '02' -Session "sess_a`nsess_b" } -ErrorId 'Ipe.BadArguments' -MessageLike '*-Session must be a single line*' | Out-Null
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ExportReviewFindingsListsEveryKeptFinding
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $run = Join-Path $dir 'run'
        [void][System.IO.Directory]::CreateDirectory($run)
        foreach ($name in @('verified.json', 'findings.json', 'params.json'))
        {
            Copy-Item -LiteralPath (Join-Path $script:FixturesRoot $name) -Destination $run
        }

        $out = Join-Path $dir 'out\findings.md'
        $result = Export-ReviewFindings -RunDir $run -Out $out
        Assert-Equal @(0, 12, 12, 2) @($result.ExitCode, $result.Count, $result.Kept, $result.Dropped)
        $text = [System.IO.File]::ReadAllText($out)
        Assert-Equal 12 ([regex]::Matches($text, '(?m)^## \d+\. ').Count)
        Assert-Contains $text "- Target: integration/contoso-demo @ 1234abcd vs main`n"
        Assert-Contains $text "- Counts: pooled 18, deduplicated 14, kept 12, dropped 2`n"
        Assert-Contains $text "## 1. K01: src/Contoso.Api/Controllers/OrderController.cs:41`n"
        Assert-Contains $text "## 12. K12: src/Contoso.Domain/Clients/ShippingClient.cs:120`n"
        Assert-Contains $text "Failure scenario: The caller disconnects during the lookup and the log shows OrderLookupFailed for an aborted request.`n"
        Assert-Contains $text "Failure scenario: Own scenario: 2.345 is billed as 2.34.`n"
        Assert-NotContains $text '2.345 becomes 2.34 instead of 2.35'
        Assert-Contains $text "- Angles: a-line-scan, spec`n"
        Assert-Contains $text "Evidence: No Timeout set and no token passed.`n"
        Assert-NotContains $text 'D01'

        $all = Export-ReviewFindings -RunDir $run -Out $out -IncludeDropped
        Assert-Equal 14 $all.Count
        $text = [System.IO.File]::ReadAllText($out)
        Assert-Equal 14 ([regex]::Matches($text, '(?m)^## \d+\. ').Count)
        Assert-Contains $text "## 13. D01 (dropped): src/Contoso.Data/Entities/Order.cs:8`n"

        # -Out is a prefix of the common parameters -OutVariable/-OutBuffer; the entry point must still pass it on.
        $entryOut = Join-Path $dir 'entry\findings.md'
        $output = & $script:PwshPath -NoProfile -File $script:IpeEntryPath Export-ReviewFindings -RunDir $run -Out $entryOut 2>&1
        Assert-Equal 0 $LASTEXITCODE
        Assert-Contains (($output | ForEach-Object { "$_" }) -join "`n") 'wrote 12 finding section(s)'
        Assert-Equal 12 ([regex]::Matches([System.IO.File]::ReadAllText($entryOut), '(?m)^## \d+\. ').Count)
    }
    finally
    {
        Remove-TempDir $dir
    }
}

$script:TestGateLines = @{
    'blocking/' = '- Gate: blocking (fix before merge)'
    'decide/' = "- Gate: decide (fix within the ticket's acceptance criteria, or record a disposition for the repair reviewer)"
    'deferred/cleanup' = '- Gate: deferred, cleanup (recorded in deferred-findings.md; fixed at the cross-ticket or final review)'
    'deferred/unverified' = '- Gate: deferred, unverified (recorded in deferred-findings.md; not blocking)'
    'deferred/conventions' = '- Gate: deferred, conventions (recorded in deferred-findings.md for /retro; never fixed in the run)'
    'follow-up/test-coverage' = '- Gate: follow-up, test-coverage (not blocking; root files one follow-up ticket for this ticket before merge)'
}

function New-TestFinding
{
    # A verified.json / repair-result.json finding; Spec holds id, category and verdict, and optionally summary.
    param([Parameter(Mandatory)][hashtable]$Spec)

    $finding = [ordered]@{}
    if ($Spec.ContainsKey('id'))
    {
        $finding.id = $Spec.id
    }

    $name = if ($Spec.ContainsKey('id')) { $Spec.id.ToLowerInvariant() } else { 'anon' }
    $finding.file = "src/$name.cs"
    $finding.line = 10
    $finding.summary = if ($Spec.ContainsKey('summary')) { $Spec.summary } else { "Summary of $name" }
    $finding.failure_scenario = "Scenario of $name"
    $finding.category = $Spec.category
    $finding.verdict = $Spec.verdict
    $finding.evidence = "Evidence of $name"
    return $finding
}

function Write-TestReviewRun
{
    # A code-review run folder: verified.json from Kept/Dropped specs, or repair-result.json when -Checks is given.
    param([Parameter(Mandatory)][string]$RunDir, [hashtable[]]$Kept = @(), [hashtable[]]$Dropped = @(), [object[]]$Checks, [hashtable[]]$Findings = @(), [string]$Regression = 'unit tests pass')

    [void][System.IO.Directory]::CreateDirectory($RunDir)
    if ($null -ne $Checks)
    {
        $record = [ordered]@{ checks = @($Checks); regressionEvidence = $Regression; findings = @($Findings | ForEach-Object { New-TestFinding $_ }) }
        $name = 'repair-result.json'
    }
    else
    {
        $record = [ordered]@{ pooled = $Kept.Count + $Dropped.Count; deduplicated = $Kept.Count + $Dropped.Count; kept = @($Kept | ForEach-Object { New-TestFinding $_ }); dropped = @($Dropped | ForEach-Object { New-TestFinding $_ }) }
        $name = 'verified.json'
    }

    [System.IO.File]::WriteAllText((Join-Path $RunDir $name), ($record | ConvertTo-Json -Depth 6))
    return $RunDir
}

function Get-TestFindingSection
{
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Id)

    $match = [regex]::Match($Text, "(?ms)^## \d+\. $([regex]::Escape($Id))(?: \(dropped\))?:.*?(?=^## |\z)")
    Assert-True $match.Success "no section for $Id"
    return $match.Value
}

function Test-ExportReviewFindingsGatesEveryCategoryAndVerdict
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $cases = @(
            @{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED'; gate = 'blocking'; handling = $null }
            @{ id = 'K02'; category = 'correctness'; verdict = 'CONFIRMED (self-check)'; gate = 'blocking'; handling = $null }
            @{ id = 'K03'; category = 'correctness'; verdict = 'PLAUSIBLE'; gate = 'decide'; handling = $null }
            @{ id = 'K04'; category = 'correctness'; verdict = 'unverified (sweep)'; gate = 'deferred'; handling = 'unverified' }
            @{ id = 'K05'; category = 'security'; verdict = 'PLAUSIBLE'; gate = 'decide'; handling = $null }
            @{ id = 'K06'; category = 'correctness'; verdict = ''; gate = 'decide'; handling = $null }
            @{ id = 'K07'; category = 'reuse'; verdict = 'CONFIRMED'; gate = 'deferred'; handling = 'cleanup' }
            @{ id = 'K08'; category = 'simplification'; verdict = 'CONFIRMED'; gate = 'deferred'; handling = 'cleanup' }
            @{ id = 'K09'; category = 'efficiency'; verdict = 'CONFIRMED'; gate = 'deferred'; handling = 'cleanup' }
            @{ id = 'K10'; category = 'altitude'; verdict = 'CONFIRMED'; gate = 'deferred'; handling = 'cleanup' }
            @{ id = 'K11'; category = 'conventions'; verdict = 'CONFIRMED'; gate = 'deferred'; handling = 'conventions' }
            @{ id = 'K12'; category = 'test-coverage'; verdict = 'CONFIRMED'; gate = 'follow-up'; handling = 'test-coverage' }
            @{ id = 'K13'; category = 'test-coverage'; verdict = 'unverified (sweep)'; gate = 'follow-up'; handling = 'test-coverage' }
            @{ id = 'K14'; category = ' Conventions '; verdict = 'PLAUSIBLE'; gate = 'deferred'; handling = 'conventions' }
            @{ id = 'K15'; category = 'Correctness'; verdict = 'confirmed'; gate = 'blocking'; handling = $null }
        )
        $run = Write-TestReviewRun -RunDir (Join-Path $dir 'run') -Kept $cases -Dropped @(@{ id = 'D01'; category = 'correctness'; verdict = 'CONFIRMED' })
        $out = Join-Path $dir 'reviews\01\1.md'
        $gatePath = Join-Path $dir 'reviews\01\1.gate.json'
        foreach ($includeDropped in @($false, $true))
        {
            $result = Export-ReviewFindings -RunDir $run -Out $out -IncludeDropped:$includeDropped
            Assert-Equal @(0, 3, 3, 2, 7, $gatePath, 0) @($result.ExitCode, $result.Blocking, $result.Decide, $result.FollowUp, $result.Deferred, $result.GatePath, $result.Appended)
            $text = [System.IO.File]::ReadAllText($out)
            Assert-Contains $text "- Listed: $(if ($includeDropped) { 16 } else { 15 })"
            Assert-Contains $text "`n- Gate: 3 blocking, 3 decide, 2 follow-up, 7 deferred (gate file $gatePath)`n"
            foreach ($case in $cases)
            {
                $section = Get-TestFindingSection -Text $text -Id $case.id
                Assert-Contains $section "- Verdict: $($case.verdict)`n$($script:TestGateLines["$($case.gate)/$($case.handling)"])`n"
            }

            $gateText = [System.IO.File]::ReadAllText($gatePath)
            Assert-NotContains $gateText "`r"
            $gate = $gateText | ConvertFrom-Json
            Assert-Equal @(1, 'review', $run, $out, $null) @($gate.version, $gate.kind, $gate.runDir, $gate.report, $gate.ticket)
            Assert-Equal @($cases | ForEach-Object { $_.id }) @($gate.findings | ForEach-Object { $_.id })
            Assert-Equal @($cases | ForEach-Object { $_.gate }) @($gate.findings | ForEach-Object { $_.gate })
            Assert-Equal @($cases | ForEach-Object { $_.handling }) @($gate.findings | ForEach-Object { $_.handling })
            Assert-Equal 'src/k01.cs:10' $gate.findings[0].location
            Assert-Equal 0 @($gate.checks).Count
            Assert-NotContains $gateText 'D01'
        }

        Assert-NotContains (Get-TestFindingSection -Text $text -Id 'D01') '- Gate:'
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ExportReviewFindingsReadsARepairResult
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $checks = @(
            [ordered]@{ id = 'K01'; verdict = 'RESOLVED'; evidence = 'the null check is in place' }
            [ordered]@{ id = 'K03'; verdict = 'OPEN'; evidence = 'the disposition does not hold' }
            [ordered]@{ id = 'K05'; verdict = 'UNCERTAIN'; evidence = 'not provable from the diff' }
        )
        $findings = @(
            @{ id = 'R1'; category = 'reuse'; verdict = 'CONFIRMED' }
            @{ id = 'R2'; category = 'correctness'; verdict = 'CONFIRMED' }
            @{ category = 'correctness'; verdict = 'PLAUSIBLE' }
        )
        $run = Write-TestReviewRun -RunDir (Join-Path $dir 'run') -Checks $checks -Findings $findings
        [System.IO.File]::WriteAllText((Join-Path $run 'params.json'), '{ "target_label": "r1 (aaaa..bbbb)" }')
        $out = Join-Path $dir 'reviews\01\2-repair.md'
        $result = Export-ReviewFindings -RunDir $run -Out $out
        Assert-Equal @(0, 3, 3, 0, 1, 1, 0, 1) @($result.ExitCode, $result.Count, $result.Kept, $result.Dropped, $result.Blocking, $result.Decide, $result.FollowUp, $result.Deferred)
        Assert-Equal (Join-Path $dir 'reviews\01\2-repair.gate.json') $result.GatePath
        $text = [System.IO.File]::ReadAllText($out)
        Assert-Contains $text "- Target: r1 (aaaa..bbbb)`n"
        Assert-Contains $text "- Counts: checks 3, new findings 3`n"
        Assert-Contains $text "`n## Checks`n`n- K01: RESOLVED: the null check is in place`n- K03: OPEN: the disposition does not hold`n- K05: UNCERTAIN: not provable from the diff`n`nRegression evidence: unit tests pass`n"
        Assert-Contains $text "`n## 3. R3: src/anon.cs:10`n"
        Assert-Contains (Get-TestFindingSection -Text $text -Id 'R1') $script:TestGateLines['deferred/cleanup']
        Assert-Contains (Get-TestFindingSection -Text $text -Id 'R2') $script:TestGateLines['blocking/']
        Assert-Contains (Get-TestFindingSection -Text $text -Id 'R3') $script:TestGateLines['decide/']
        $gate = [System.IO.File]::ReadAllText($result.GatePath) | ConvertFrom-Json
        Assert-Equal 'repair' $gate.kind
        Assert-Equal @('K01', 'K03', 'K05') @($gate.checks | ForEach-Object { $_.id })
        Assert-Equal @('RESOLVED', 'OPEN', 'UNCERTAIN') @($gate.checks | ForEach-Object { $_.verdict })
        Assert-Equal @('R1', 'R2', 'R3') @($gate.findings | ForEach-Object { $_.id })
        Assert-Equal @('deferred', 'blocking', 'decide') @($gate.findings | ForEach-Object { $_.gate })

        [System.IO.File]::WriteAllText((Join-Path $run 'repair-result.json'), '{ "findings": [] }')
        Assert-Throws { Export-ReviewFindings -RunDir $run -Out $out } -ErrorId 'Ipe.ReviewRunInvalid' -MessageLike "*has no 'checks' list" | Out-Null
        Remove-Item -LiteralPath (Join-Path $run 'repair-result.json')
        Assert-Throws { Export-ReviewFindings -RunDir $run -Out $out } -ErrorId 'Ipe.ReviewRunInvalid' -MessageLike 'no verified.json or repair-result.json in *' | Out-Null
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-ExportReviewFindingsAppendsDeferredFindingsBySection
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $runA = Write-TestReviewRun -RunDir (Join-Path $dir 'run-a') -Kept @(
            @{ id = 'K01'; category = 'correctness'; verdict = 'CONFIRMED' }
            @{ id = 'K02'; category = 'correctness'; verdict = 'PLAUSIBLE' }
            @{ id = 'K03'; category = 'reuse'; verdict = 'CONFIRMED'; summary = "Duplicate | split`nhelper" }
            @{ id = 'K04'; category = 'correctness'; verdict = 'unverified (sweep)' }
            @{ id = 'K05'; category = 'conventions'; verdict = 'CONFIRMED' }
            @{ id = 'K06'; category = 'test-coverage'; verdict = 'CONFIRMED' }
        )
        $runB = Write-TestReviewRun -RunDir (Join-Path $dir 'run-b') -Kept @(@{ id = 'K01'; category = 'simplification'; verdict = 'PLAUSIBLE' })
        $deferred = Join-Path $dir 'run\deferred-findings.md'
        $first = Export-ReviewFindings -RunDir $runA -Out (Join-Path $dir 'run\reviews\01\1.md') -Ticket '01' -DeferredFile $deferred
        Assert-Equal 3 $first.Appended
        Assert-Contains $first.Report "deferred findings: 3 new row(s) for 01 in $deferred"
        $gate = [System.IO.File]::ReadAllText($first.GatePath) | ConvertFrom-Json
        Assert-Equal '01' $gate.ticket
        Assert-Equal 1 (Export-ReviewFindings -RunDir $runB -Out (Join-Path $dir 'run\reviews\02\1.md') -Ticket '02' -DeferredFile $deferred).Appended
        Assert-Equal 0 (Export-ReviewFindings -RunDir $runA -Out (Join-Path $dir 'run\reviews\01\1.md') -Ticket '01' -DeferredFile $deferred).Appended
        $header = "| Ticket | Round | Finding | Location | Category | Summary |`n| --- | --- | --- | --- | --- | --- |`n"
        $expected = "# Deferred review findings`n`nWritten by Export-ReviewFindings. Never fixed in the ticket that found them.`n`n" +
            "## Cleanup`n`nFixed in one batch at the cross-ticket review (implement-spec step 7) or the final review (step 8).`n`n$header" +
            "| 01 | 1 | K03 | src/k03.cs:10 | reuse | Duplicate \| split helper |`n| 02 | 1 | K01 | src/k01.cs:10 | simplification | Summary of k01 |`n`n" +
            "## Unverified`n`nCorrectness findings no verifier checked (``unverified (sweep)``): recorded, not blocking.`n`n$header" +
            "| 01 | 1 | K04 | src/k04.cs:10 | correctness | Summary of k04 |`n`n" +
            "## Conventions`n`nFor /retro, which turns repeated ones into analyzer or .editorconfig rules. Never fixed in the run.`n`n$header" +
            "| 01 | 1 | K05 | src/k05.cs:10 | conventions | Summary of k05 |`n"
        Assert-Equal $expected ([System.IO.File]::ReadAllText($deferred))

        Assert-Throws { Export-ReviewFindings -RunDir $runA -Out (Join-Path $dir 'x.md') -Ticket '01' } -ErrorId 'Ipe.BadArguments' -MessageLike '*-Ticket and -DeferredFile go together*' | Out-Null
        Assert-Throws { Export-ReviewFindings -RunDir $runA -Out (Join-Path $dir 'x.md') -Ticket '01' -DeferredFile 'deferred.md' } -ErrorId 'Ipe.RelativePath' | Out-Null

        $output = & $script:PwshPath -NoProfile -File $script:IpeEntryPath Export-ReviewFindings -RunDir $runB -Out (Join-Path $dir 'run\reviews\03\1.md') -Ticket 03 -DeferredFile $deferred 2>&1
        Assert-Equal 0 $LASTEXITCODE
        Assert-Contains (($output | ForEach-Object { "$_" }) -join "`n") 'deferred findings: 1 new row(s) for 03'
        Assert-Contains ([System.IO.File]::ReadAllText($deferred)) "| 02 | 1 | K01 | src/k01.cs:10 | simplification | Summary of k01 |`n| 03 | 1 | K01 | src/k01.cs:10 | simplification | Summary of k01 |`n`n## Unverified"

        # A later round of the same ticket reuses an ID for a different finding: both rows stay.
        $runC = Write-TestReviewRun -RunDir (Join-Path $dir 'run-c') -Checks @() -Findings @(@{ id = 'K03'; category = 'efficiency'; verdict = 'CONFIRMED'; summary = 'Another finding' })
        Assert-Equal 1 (Export-ReviewFindings -RunDir $runC -Out (Join-Path $dir 'run\reviews\01\2-repair.md') -Ticket '01' -DeferredFile $deferred).Appended
        $text = [System.IO.File]::ReadAllText($deferred)
        Assert-Contains $text "| 01 | 1 | K03 | src/k03.cs:10 | reuse | Duplicate \| split helper |`n"
        Assert-Contains $text "| 03 | 1 | K01 | src/k01.cs:10 | simplification | Summary of k01 |`n| 01 | 2-repair | K03 | src/k03.cs:10 | efficiency | Another finding |`n`n## Unverified"
        Assert-Equal 0 (Export-ReviewFindings -RunDir $runC -Out (Join-Path $dir 'run\reviews\01\2-repair.md') -Ticket '01' -DeferredFile $deferred).Appended
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Get-TestTreeSnapshot
{
    # HEAD, status, the index bytes and the SHA-256 of every file outside .git. The index is read first, and every git
    # call runs with GIT_OPTIONAL_LOCKS=0, so taking the snapshot cannot itself rewrite the index.
    param([Parameter(Mandatory)][string]$Repo)

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('index ' + [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.IO.File]::ReadAllBytes((Join-Path $Repo '.git\index')))))
    Use-TestEnvironment -Variables @{ GIT_OPTIONAL_LOCKS = '0' } -ScriptBlock {
        $lines.Add('head ' + (Get-TestRevision $Repo))
        foreach ($entry in @(Get-TestStatus $Repo))
        {
            $lines.Add("status $entry")
        }
    }

    $gitDirectory = Join-Path $Repo '.git'
    foreach ($file in @(Get-ChildItem -LiteralPath $Repo -Recurse -File -Force | Where-Object { -not $_.FullName.StartsWith($gitDirectory, [System.StringComparison]::OrdinalIgnoreCase) } | Sort-Object FullName))
    {
        $lines.Add("file $($file.FullName.Substring($Repo.Length)) " + [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.IO.File]::ReadAllBytes($file.FullName))))
    }

    return , $lines.ToArray()
}

function Get-TestDirectorySnapshot
{
    # Names and hashes of every file under Path, or '<missing>'.
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path))
    {
        return , [string[]]@('<missing>')
    }

    if (Test-Path -LiteralPath $Path -PathType Leaf)
    {
        return , [string[]]@('file ' + [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.IO.File]::ReadAllBytes($Path))))
    }

    return , [string[]]@(Get-ChildItem -LiteralPath $Path -Recurse -Force | Sort-Object FullName | ForEach-Object {
            if ($_.PSIsContainer) { "dir $($_.Name)" } else { "file $($_.Name) " + [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.IO.File]::ReadAllBytes($_.FullName))) }
        })
}

function Get-TestBundleEnvironment
{
    # The test identity, IPE_CONFIG cleared, and core.autocrlf=false through GIT_CONFIG_* (never git config), so the
    # committed blobs keep the fixture's bytes whatever the machine's global autocrlf is.
    return (Get-TestGitIdentity) + @{ GIT_CONFIG_COUNT = '1'; GIT_CONFIG_KEY_0 = 'core.autocrlf'; GIT_CONFIG_VALUE_0 = 'false'; IPE_CONFIG = $null }
}

function Test-ReviewBundleWritesEveryPartAndLeavesTheTreeUntouched
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    $outParent = New-TempDir
    try
    {
        $config = New-WorkflowConfig -Directory $configDir
        $out = Join-Path $outParent 'bundle'
        Use-TestEnvironment -Variables (Get-TestBundleEnvironment) -ScriptBlock {
            Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n}`r`n" -Bom
            New-TempCommit -Repo $repo -Message 'base'
            Invoke-TestGit -Repo $repo -Arguments @('checkout', '-q', '-b', 'feature') | Out-Null
            Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n}`r`n"
            New-TempCommit -Repo $repo -Message 'feat: drop the bom'
            Write-TestBytes -Path (Join-Path $repo 'docs\b.md') -Text "caf$([char]0xE9)`r`nline two`nline three`r`n"
            New-TempCommit -Repo $repo -Message 'docs: add b'
            Write-TestBytes -Path (Join-Path $repo '.vs\x.json') -Text "{}`n"
            Write-TestBytes -Path (Join-Path $repo 'docs\HANDOFF.md') -Text "# handoff`n"
            New-TempCommit -Repo $repo -Message 'chore: add denied files'
            $mergeBase = Get-TestRevision $repo 'main'
            $head = Get-TestRevision $repo
            Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n    int X;`r`n}`r`n"
            Write-TestBytes -Path (Join-Path $repo '.ipe-logs\t-summary.txt') -Text "summary`n"
            Write-TestBytes -Path (Join-Path $repo '.ipe-logs\last-full-check.json') -Text "{ `"result`": `"pass`", `"head`": `"$head`", `"dirtyPaths`": [] }`n"
            Invoke-TestGit -Repo $repo -Arguments @('status') | Out-Null
            $before = Get-TestTreeSnapshot $repo

            $output = & $script:PwshPath -NoProfile -File $script:IpeEntryPath ReviewBundle -Worktree $repo -Base main -Out $out -ConfigPath $config 2>&1
            $exit = $LASTEXITCODE
            Assert-Equal $before (Get-TestTreeSnapshot $repo) ' (the tree changed)'
            Assert-Equal 0 $exit " (output: $(($output | ForEach-Object { "$_" }) -join ' / '))"
            $text = ($output | ForEach-Object { "$_" }) -join "`n"
            Assert-Contains $text "bundle: $(Join-Path $out 'index.md')"

            $log = [System.IO.File]::ReadAllText((Join-Path $out 'log.txt'))
            foreach ($subject in @('feat: drop the bom', 'docs: add b', 'chore: add denied files'))
            {
                Assert-Contains $log $subject
            }

            Assert-NotContains $log '    base'
            Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $out 'diffstat.txt'))) 'src/a.cs'
            $expectedPatch = Use-TestEnvironment -Variables @{ GIT_OPTIONAL_LOCKS = '0' } -ScriptBlock {
                (Invoke-Git -Worktree $repo -Arguments @('-c', 'core.quotepath=false', 'diff', '--no-color', '--no-ext-diff', '--no-textconv', '-M', $mergeBase, 'HEAD') -Bytes).Bytes
            }
            $patch = [System.IO.File]::ReadAllBytes((Join-Path $out 'diff.patch'))
            Assert-True ($patch.Length -gt 0) 'diff.patch is empty'
            Assert-True ([System.Linq.Enumerable]::SequenceEqual([byte[]]$expectedPatch, [byte[]]$patch)) 'diff.patch differs from git diff byte for byte'
            Assert-Contains ([System.Text.Encoding]::UTF8.GetString($patch)) "+caf$([char]0xE9)`r"

            $files = [System.IO.File]::ReadAllLines((Join-Path $out 'files.md'))
            $aRow = @($files | Where-Object { $_.StartsWith('| src/a.cs |') })
            Assert-Equal 1 $aRow.Count ' (rows for src/a.cs)'
            Assert-Equal '| src/a.cs | M | BOM | no BOM | CRLF (3) | CRLF (3) | BOM removed |' $aRow[0]
            $bRow = @($files | Where-Object { $_.StartsWith('| docs/b.md |') })
            Assert-Equal '| docs/b.md | A | - | no BOM | - | mixed (CRLF 2, LF 1) | mixed |' $bRow[0]

            $denied = [System.IO.File]::ReadAllText((Join-Path $out 'denied-paths.txt'))
            Assert-Contains $denied ".vs/x.json: .vs/x.json has a '.vs' path segment"
            Assert-Contains $denied 'docs/HANDOFF.md: docs/HANDOFF.md is named HANDOFF.md'
            Assert-NotContains $denied 'src/a.cs'
            Assert-Equal "src/a.cs`n" ([System.IO.File]::ReadAllText((Join-Path $out 'status.txt')))
            foreach ($name in @('t-summary.txt', 'last-full-check.json'))
            {
                Assert-Equal ([System.IO.File]::ReadAllBytes((Join-Path $repo ".ipe-logs\$name"))) ([System.IO.File]::ReadAllBytes((Join-Path $out "full-check\$name")))
            }

            $index = [System.IO.File]::ReadAllText((Join-Path $out 'index.md'))
            Assert-True ($index.StartsWith("# Review bundle review`n", [System.StringComparison]::Ordinal)) 'index.md does not start with the bundle title'
            foreach ($name in @('log.txt', 'diffstat.txt', 'diff.patch', 'files.md', 'denied-paths.txt', 'status.txt', 'full-check/'))
            {
                Assert-Contains $index "| ``$name`` |"
            }

            Assert-Contains $index '| Line-ending flags | 2 (BOM added 0, BOM removed 1, mixed 1) |'
            Assert-Contains $index '| Denied paths | 2 |'
            Assert-Contains $index '| Full-check record | result pass, head equals HEAD, 0 dirty path(s) |'
            foreach ($file in @(Get-ChildItem -LiteralPath $out -Recurse -File | Where-Object { $_.Name -ne 'diff.patch' -and $_.DirectoryName -eq $out }))
            {
                $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
                Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) "$($file.Name) has a BOM"
                Assert-True (-not [System.Text.Encoding]::Latin1.GetString($bytes).Contains("`r`n")) "$($file.Name) has CRLF"
            }
        }
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $configDir
        Remove-TempDir $outParent
    }
}

function Test-ReviewBundleRerunsIntoAPreviousBundle
{
    Import-IpeForTest
    $repo = New-TempRepo
    try
    {
        $out = Join-Path $repo '.agents\bundle'
        Use-TestEnvironment -Variables (Get-TestBundleEnvironment) -ScriptBlock {
            Write-TestBytes -Path (Join-Path $repo '.gitignore') -Text ".agents/`n.ipe-logs/`n"
            Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n}`r`n"
            New-TempCommit -Repo $repo -Message 'base'
            $base = Get-TestRevision $repo
            Write-TestBytes -Path (Join-Path $repo 'src\b.cs') -Text "class B`r`n{`r`n}`r`n"
            New-TempCommit -Repo $repo -Message 'feat: first'
            Write-TestBytes -Path (Join-Path $repo '.ipe-logs\old-summary.txt') -Text "old`n"
            [void][System.IO.Directory]::CreateDirectory((Join-Path $repo '.agents'))

            $first = ReviewBundle -Worktree $repo -Base $base -Out $out -Tag 'round-1'
            Assert-Equal 0 $first.ExitCode
            Assert-True (Test-Path -LiteralPath (Join-Path $out 'full-check\old-summary.txt')) 'the first bundle lacks the summary copy'
            Assert-Equal "clean`n" ([System.IO.File]::ReadAllText((Join-Path $out 'status.txt')))

            Remove-Item -LiteralPath (Join-Path $repo '.ipe-logs\old-summary.txt')
            Write-TestBytes -Path (Join-Path $repo 'src\c.cs') -Text "class C`r`n{`r`n}`r`n"
            New-TempCommit -Repo $repo -Message 'feat: second'
            $second = ReviewBundle -Worktree $repo -Base $base -Out $out -Tag 'round-2'
            Assert-Equal 0 $second.ExitCode
            Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $out 'log.txt'))) 'feat: second'
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $out 'full-check'))) 'the stale full-check copies are still there'
            Assert-True ([System.IO.File]::ReadAllText((Join-Path $out 'index.md')).StartsWith("# Review bundle round-2`n", [System.StringComparison]::Ordinal)) 'index.md was not rewritten'
            Assert-Equal @('denied-paths.txt', 'diff.patch', 'diffstat.txt', 'files.md', 'index.md', 'log.txt', 'status.txt' | Sort-Object) @(Get-ChildItem -LiteralPath $out -Force | ForEach-Object { $_.Name } | Sort-Object)

            $empty = ReviewBundle -Worktree $repo -Base 'HEAD' -Out $out
            Assert-Equal 0 $empty.ExitCode
            Assert-Equal "# Changed files ($((Get-TestRevision $repo).Substring(0, 12))..$((Get-TestRevision $repo).Substring(0, 12)))`n`nno changes`n" ([System.IO.File]::ReadAllText((Join-Path $out 'files.md')))
            Assert-Equal "no commits`n" ([System.IO.File]::ReadAllText((Join-Path $out 'log.txt')))
            Assert-Equal 0 ([System.IO.File]::ReadAllBytes((Join-Path $out 'diff.patch'))).Length
        }
    }
    finally
    {
        Remove-TempDir $repo
    }
}

function Test-ReviewBundleRefusesBadOutAndBase
{
    Import-IpeForTest
    $repo = New-TempRepo
    $parent = New-TempDir
    try
    {
        Use-TestEnvironment -Variables (Get-TestBundleEnvironment) -ScriptBlock {
            Write-TestBytes -Path (Join-Path $repo '.gitignore') -Text ".agents/`n"
            Write-TestBytes -Path (Join-Path $repo 'docs\readme.md') -Text "readme`n"
            New-TempCommit -Repo $repo -Message 'base'
            $base = Get-TestRevision $repo
            Write-TestBytes -Path (Join-Path $repo 'docs\more.md') -Text "more`n"
            New-TempCommit -Repo $repo -Message 'feat: more'

            $foreign = Join-Path $parent 'foreign'
            Write-TestBytes -Path (Join-Path $foreign 'notes.txt') -Text "mine`n"
            $foreignWithIndex = Join-Path $parent 'foreign-index'
            Write-TestBytes -Path (Join-Path $foreignWithIndex 'index.md') -Text "# Review bundle old`n"
            Write-TestBytes -Path (Join-Path $foreignWithIndex 'notes.txt') -Text "mine`n"
            $docs = Join-Path $parent 'docs'
            Write-TestBytes -Path (Join-Path $docs 'index.md') -Text "# Docs`n"
            $file = Join-Path $parent 'file.txt'
            Write-TestBytes -Path $file -Text "file`n"
            $cases = @(
                @{ Out = $foreign; Like = '*holds files that are not a review bundle: notes.txt; pass a new or empty directory' }
                @{ Out = $foreignWithIndex; Like = '*holds files that are not a review bundle: notes.txt;*' }
                @{ Out = $docs; Like = '*holds files that are not a review bundle: index.md;*' }
                @{ Out = $file; Like = '*is a file' }
                @{ Out = $repo; Like = '*is inside * and not ignored; it would change the tree' }
                @{ Out = (Join-Path $repo '.git'); Like = '*is inside the git directory*' }
                @{ Out = (Join-Path $repo '.git\bundle'); Like = '*is inside the git directory*' }
                @{ Out = (Join-Path $repo 'docs\bundle'); Like = '*is inside * and not ignored*' }
            )
            $tree = Get-TestTreeSnapshot $repo
            foreach ($case in $cases)
            {
                $outBefore = Get-TestDirectorySnapshot $case.Out
                Assert-Throws { ReviewBundle -Worktree $repo -Base $base -Out $case.Out } -ErrorId 'Ipe.BadArguments' -MessageLike $case.Like | Out-Null
                if ($case.Out -ine $repo)
                {
                    Assert-Equal $outBefore (Get-TestDirectorySnapshot $case.Out) " (-Out $($case.Out) changed)"
                }
            }

            $fresh = Join-Path $parent 'fresh'
            Assert-Throws { ReviewBundle -Worktree $repo -Base 'no-such-ref' -Out $fresh } -ErrorId 'Ipe.BadArguments' -MessageLike "-Base 'no-such-ref' is not a commit in *" | Out-Null
            Assert-Throws { ReviewBundle -Worktree $repo -Base '--all' -Out $fresh } -ErrorId 'Ipe.BadArguments' -MessageLike "-Base '--all' is not a commit in *" | Out-Null
            Assert-True (-not (Test-Path -LiteralPath $fresh)) 'a refused run created -Out'
            Assert-Equal $tree (Get-TestTreeSnapshot $repo) ' (the tree changed)'
        }
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $parent
    }
}


function Test-MergeTicketWritesTheVerdictLinesIntoTheMergeCommit
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 0 $result.ExitCode
        $sourceShort = Get-TestShortSha $fixture.Repo $fixture.SourceHead
        $preShort = Get-TestShortSha $fixture.Repo $fixture.PreTip
        Assert-Equal @($true, "merge of $sourceShort into $preShort") @($state.Mutations[0].AppendVerdicts, $state.Mutations[0].VerdictLabel)
        Assert-Contains $result.Report 'mutation records match the merged tree (validated 2 edit(s) in 2 record(s): 0 failed, 0 stale)'
        Assert-Contains $result.Report 'verdicts: written to 1 record(s) and staged for the merge commit'
        # One commit, the merge, and it carries the verdict line of the record that ran and of no other.
        Assert-Equal @($fixture.PreTip, $fixture.SourceHead) @((Get-TestRevision $fixture.Repo 'HEAD^1'), (Get-TestRevision $fixture.Repo 'HEAD^2'))
        $committed = (Invoke-Git -Worktree $fixture.Repo -Arguments @('show', 'HEAD:.scratch/demo/mutations/m-other.md')).StdOut
        Assert-Contains $committed "- Verified 2026-01-01 at merge of $sourceShort into ${preShort}: red, 1 failed of 3 (Unit, filter none); restored."
        Assert-Equal @() @((Invoke-Git -Worktree $fixture.Repo -Arguments @('diff', '--name-only', 'HEAD^1', 'HEAD', '--', '.scratch/demo/mutations/m-calc.md')).Lines)
        Assert-Equal @() (Get-TestStatus $fixture.Repo)
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketFailedMutationsPutTheRecordsBackAndAbort
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture -IntegrationMoves
        $state = New-MergeState -MutationExit 1
        $record = Get-TestRecordPath $fixture.Repo 'm-other'
        $before = [System.IO.File]::ReadAllBytes($record)
        $result = Invoke-TestMerge -Fixture $fixture
        Assert-Equal 1 $result.ExitCode
        Assert-Equal 1 $state.Mutations.Count
        Assert-Equal 'merge: FAIL (mutations m-other failed)' $result.Report[-1]
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo)
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo '.git\MERGE_HEAD'))) 'the merge is still in progress'
        Assert-Equal $before ([System.IO.File]::ReadAllBytes($record))
        Assert-Equal @() (Get-TestStatus $fixture.Repo)
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-MergeTicketRecordThatNoLongerMatchesExitsThreeAndContinueValidatesAgain
{
    Import-IpeForTest
    Install-MergeSeams
    $fixture = $null
    try
    {
        # The ticket rewrites the line 'a + b' and re-points its own record; meanwhile main gained a record on that line.
        $fixture = New-MergeFixture
        $state = New-MergeState
        Write-TestBytes -Path (Join-Path $fixture.Source 'src\Calc.cs') -Text "class Calc`r`n{`r`n    int Add(int a, int b) => b + a;`r`n    int Sub(int a, int b) => a - b;`r`n}`r`n"
        Write-WorkflowRecord -Repo $fixture.Source -Id 'm-calc' -File 'src/Calc.cs' -Find 'b + a'
        New-TempCommit -Repo $fixture.Source -Message 'feat(01): swap the operands'
        Write-WorkflowRecord -Repo $fixture.Repo -Id 'm-late' -File 'src/Calc.cs' -Find 'a + b'
        New-TempCommit -Repo $fixture.Repo -Message 'test(00): a record on Add'
        $fixture.SourceHead = Get-TestRevision $fixture.Source
        $fixture.PreTip = Get-TestRevision $fixture.Repo

        $output = & $script:PwshPath -NoProfile -NonInteractive -File $script:IpeEntryPath Merge-Ticket -Integration $fixture.Repo -Source $fixture.Source -Id 01 -Feature demo -ConfigPath $fixture.Config 2>&1
        Assert-Equal 3 $LASTEXITCODE
        $text = ($output | ForEach-Object { "$_" }) -join "`n"
        Assert-Contains $text 'no longer match the merged tree:'
        Assert-Contains $text 'FAIL m-late: src/Calc.cs matches 0, expected 1'
        Assert-Contains $text 'validated 3 edit(s) in 3 record(s): 1 failed, 0 stale'
        Assert-Contains $text 'merge: STOPPED, left in progress. Re-point each record named above'
        Assert-NotContains $text 'm-calc'
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo '.git\MERGE_HEAD')) 'MERGE_HEAD is missing after the stop'
        Assert-Equal $fixture.PreTip (Get-TestRevision $fixture.Repo)

        # -Continue validates again: nothing was re-pointed, so it stops again and runs no check.
        $again = Invoke-TestMerge -Fixture $fixture -Continue
        Assert-Equal 3 $again.ExitCode
        Assert-Contains $again.Report 'FAIL m-late: src/Calc.cs matches 0, expected 1'
        Assert-Equal 0 $state.Checks.Count
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo '.git\MERGE_HEAD')) 'MERGE_HEAD is missing after the second stop'

        # A record that cannot be read stops the same way and keeps the merge.
        Write-TestBytes -Path (Get-TestRecordPath $fixture.Repo 'm-late') -Text "# no front matter`r`n"
        Invoke-TestGit -Repo $fixture.Repo -Arguments @('add', '.scratch/demo/mutations/m-late.md') | Out-Null
        $unreadable = Invoke-TestMerge -Fixture $fixture -Continue
        Assert-Equal 3 $unreadable.ExitCode
        Assert-True (@($unreadable.Report | Where-Object { $_ -like 'FAIL *m-late.md: no front matter*' }).Count -eq 1) 'the unreadable record is not named'

        Write-WorkflowRecord -Repo $fixture.Repo -Id 'm-late' -File 'src/Calc.cs' -Find 'b + a'
        Invoke-TestGit -Repo $fixture.Repo -Arguments @('add', '.scratch/demo/mutations/m-late.md') | Out-Null
        $result = Invoke-TestMerge -Fixture $fixture -Continue
        Assert-Equal 0 $result.ExitCode
        Assert-Contains $result.Report 'mutation records match the merged tree (validated 3 edit(s) in 3 record(s): 0 failed, 0 stale)'
        Assert-Equal 1 $state.Checks.Count
        # The re-pointed record differs from both parents, so it is the one that runs again.
        Assert-Equal @('m-late') $state.Mutations[0].Only
        Assert-Equal @($fixture.PreTip, $fixture.SourceHead) @((Get-TestRevision $fixture.Repo 'HEAD^1'), (Get-TestRevision $fixture.Repo 'HEAD^2'))
        Assert-Contains (Invoke-Git -Worktree $fixture.Repo -Arguments @('show', 'HEAD:.scratch/demo/mutations/m-late.md')).StdOut '  b + a'
        Assert-Equal @() (Get-TestStatus $fixture.Repo)
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}

function Test-VerificationEvidenceKeepsEachAttemptWhenMergeLogIsReused
{
    Import-IpeForTest
    $root = New-TempDir
    try
    {
        $log = Join-Path $root 'merge.log'
        $revision = 'a' * 40
        Write-TestBytes -Path $log -Text "reconciliation`r`n"
        $first = Save-VerificationEvidence -Root $root -Stage candidate -Revision $revision -Paths $log
        $manifest = [System.IO.File]::ReadAllText($first.Manifest)
        $record = $manifest | ConvertFrom-Json
        Assert-Equal $revision $record.revision
        Assert-Equal 'candidate' $record.stage
        Assert-Equal 'merge.log' $record.files[0].name
        Assert-Equal (Get-FileHash -LiteralPath $log).Hash $record.files[0].sha256

        Write-TestBytes -Path $log -Text 'retry'
        $retry = Save-VerificationEvidence -Root $root -Stage candidate -Revision $revision -Paths $log
        Assert-True ($first.Directory -ne $retry.Directory)
        Write-TestBytes -Path $log -Text 'integration'
        $merged = Save-VerificationEvidence -Root $root -Stage integration -Revision ('b' * 40) -Paths $log
        Assert-Equal 'integration' ([System.IO.File]::ReadAllText((Join-Path $merged.Directory 'merge.log')))
        Assert-Equal 'retry' ([System.IO.File]::ReadAllText((Join-Path $retry.Directory 'merge.log')))
        Assert-Equal "reconciliation`r`n" ([System.IO.File]::ReadAllText((Join-Path $first.Directory 'merge.log')))
        Assert-Equal $manifest ([System.IO.File]::ReadAllText($first.Manifest))
    }
    finally { Remove-TempDir $root }
}

function Test-VerificationEvidenceCliArchivesMultipleFilesOnlyOutsideGit
{
    Import-IpeForTest
    $root = New-TempDir
    $repo = New-TempRepo
    try
    {
        $log = Join-Path $repo 'workflow run.log'
        Write-TestBytes -Path $log -Text 'test passed'
        Write-TestBytes -Path "$log.stderr" -Text ''
        $revision = 'c' * 40
        Assert-Throws { Save-VerificationEvidence -Root $repo -Stage candidate -Revision $revision -Paths $log } -ErrorId 'Ipe.BadArguments' | Out-Null

        $manifest = & $script:PwshPath -NoProfile -File $script:IpeEntryPath Save-VerificationEvidence -Root $root -Stage native-windows -Revision $revision -Paths "$log,$log.stderr"
        Assert-Equal 0 $LASTEXITCODE
        $record = [System.IO.File]::ReadAllText($manifest) | ConvertFrom-Json
        Assert-Equal @('workflow run.log', 'workflow run.log.stderr') @($record.files.name)
        Assert-Equal (Get-FileHash -LiteralPath "$log.stderr").Hash $record.files[1].sha256
        Assert-Throws { Save-VerificationEvidence -Root (Split-Path -Parent $manifest) -Stage integration -Revision $revision -Paths $log } -ErrorId 'Ipe.BadArguments' | Out-Null
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $root
    }
}

function Test-VerificationEvidenceRejectsMissingAndConflictingInputsBeforeSaving
{
    Import-IpeForTest
    $root = New-TempDir
    try
    {
        $argsForSave = @{ Root = $root; Stage = 'candidate'; Revision = 'a' * 40 }
        $log = Join-Path $root 'merge.log'
        Write-TestBytes -Path $log -Text 'original'
        foreach ($relative in 'other/merge.log', 'manifest.json')
        {
            $other = Join-Path $root $relative
            Write-TestBytes -Path $other -Text 'conflict'
            Assert-Throws { Save-VerificationEvidence @argsForSave -Paths $log,$other } -ErrorId 'Ipe.BadArguments' | Out-Null
        }
        Assert-Throws { Save-VerificationEvidence @argsForSave -Paths $log,(Join-Path $root 'missing.log') } -ErrorId 'Ipe.BadArguments' | Out-Null
        Assert-Equal @('other') @(Get-ChildItem -LiteralPath $root -Directory -Name)
    }
    finally { Remove-TempDir $root }
}

function Test-CommitChangeRootAnchoredDenyNameRefusesOnlyThatPath
{
    # '/HANDOFF.md' denies the file at the repo root and nothing else; a bare name still denies it in any directory.
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    try
    {
        $config = New-TestConfig -Directory $configDir -Overrides @{
            Commit = "@{ Types = @('feat', 'fix', 'chore'); DenyNames = @('/HANDOFF.md', 'CODE-REVIEW.md'); DenySegments = @('.vs') }"
        }
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n}`r`n"
        New-TempCommit -Repo $repo -Message 'base'
        Write-TestBytes -Path (Join-Path $repo 'HANDOFF.md') -Text "# working notes`r`n"
        Write-TestBytes -Path (Join-Path $repo 'docs\context\handoff.md') -Text "# project handoff`r`n"
        Write-TestBytes -Path (Join-Path $repo 'docs\CODE-REVIEW.md') -Text "# review`r`n"
        Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths @('HANDOFF.md') -Message 'feat(01): add notes' -ConfigPath $config } -ErrorId 'Ipe.CommitRefused' -MessageLike '*HANDOFF.md is never committed*' | Out-Null
        Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths @('handoff.md') -Message 'feat(01): add notes' -ConfigPath $config } -ErrorId 'Ipe.CommitRefused' -MessageLike '*is never committed*' | Out-Null
        Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths @('docs/CODE-REVIEW.md') -Message 'feat(01): add review' -ConfigPath $config } -ErrorId 'Ipe.CommitRefused' -MessageLike '*docs/CODE-REVIEW.md is named CODE-REVIEW.md*' | Out-Null
        $result = Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Commit-Change -Worktree $repo -Id '01' -Paths @('docs/context/handoff.md') -Message 'feat(01): add the project handoff' -ConfigPath $config
        }
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @('docs/context/handoff.md') (Get-TestCommitFiles $repo)
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-CommitChangeTakesADirectoryAsItsChangedFiles
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    try
    {
        $config = New-WorkflowConfig -Directory $configDir
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $repo 'src\old.cs') -Text "class Old`r`n{`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $repo 'src\keep.cs') -Text "class Keep`r`n{`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $repo 'lib\same.cs') -Text "class Same`r`n{`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $repo 'other.cs') -Text "class Other`r`n{`r`n}`r`n"
        New-TempCommit -Repo $repo -Message 'base'
        $head = Get-TestRevision $repo
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n    int X;`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $repo 'src\sub\new.cs') -Text "class New`r`n{`r`n}`r`n"
        Remove-Item -LiteralPath (Join-Path $repo 'src\old.cs')
        Write-TestBytes -Path (Join-Path $repo 'other.cs') -Text "class Other`r`n{`r`n    int Y;`r`n}`r`n"

        Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths @('lib') -Message 'feat(01): nothing' -ConfigPath $config } -ErrorId 'Ipe.CommitRefused' -MessageLike '*lib is a directory with no changes*' | Out-Null
        Write-TestBytes -Path (Join-Path $repo 'src\HANDOFF.md') -Text "# handoff`r`n"
        Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths @('src') -Message 'feat(01): change src' -ConfigPath $config } -ErrorId 'Ipe.CommitRefused' -MessageLike '*src/HANDOFF.md is named HANDOFF.md*' | Out-Null
        Assert-Equal 0 @((Invoke-Git -Worktree $repo -Arguments @('diff', '--cached', '--name-only')).Lines).Count ' (a refusal staged something)'
        Remove-Item -LiteralPath (Join-Path $repo 'src\HANDOFF.md')

        $result = Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Commit-Change -Worktree $repo -Id '01' -Paths @('src') -Message 'feat(01): change src' -ConfigPath $config
        }
        Assert-Equal 0 $result.ExitCode
        Assert-Equal $head (Get-TestRevision $repo 'HEAD~1')
        Assert-Equal @('src/a.cs', 'src/old.cs', 'src/sub/new.cs') @((Get-TestCommitFiles $repo) | Sort-Object)
        Assert-Equal @('src/a.cs', 'src/old.cs', 'src/sub/new.cs') @($result.Paths | Sort-Object)
        Assert-Equal @(' M other.cs') (Get-TestStatus $repo)
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-CommitChangeAcceptsADeletionStagedWithGitRm
{
    Import-IpeForTest
    $repo = New-TempRepo
    $configDir = New-TempDir
    try
    {
        $config = New-WorkflowConfig -Directory $configDir
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n}`r`n"
        Write-TestBytes -Path (Join-Path $repo 'src\gone.cs') -Text "class Gone`r`n{`r`n}`r`n"
        New-TempCommit -Repo $repo -Message 'base'
        Invoke-TestGit -Repo $repo -Arguments @('rm', '-q', 'src/gone.cs') | Out-Null
        Write-TestBytes -Path (Join-Path $repo 'src\a.cs') -Text "class A`r`n{`r`n    int X;`r`n}`r`n"
        Assert-Throws { Commit-Change -Worktree $repo -Id '01' -Paths @('src/a.cs', 'src/never.cs') -Message 'feat(01): change a' -ConfigPath $config } -ErrorId 'Ipe.CommitRefused' -MessageLike '*src/never.cs is missing*' | Out-Null
        $result = Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Commit-Change -Worktree $repo -Id '01' -Paths @('src/a.cs', 'src/gone.cs') -Message 'feat(01): change a and remove gone' -ConfigPath $config
        }
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @('src/a.cs', 'src/gone.cs') @((Get-TestCommitFiles $repo) | Sort-Object)
        Assert-Equal 0 (Get-TestStatus $repo).Count
    }
    finally
    {
        Remove-TempDir $repo
        Remove-TempDir $configDir
    }
}

function Test-MergeRecordCheckCountsAMissingFileAsAFailedRecord
{
    Import-IpeForTest
    $fixture = $null
    try
    {
        $fixture = New-MergeFixture
        Write-WorkflowRecord -Repo $fixture.Repo -Id 'm-gone' -File 'src/Gone.cs' -Find 'x'
        $check = Invoke-IpePrivate -ScriptBlock {
            param($Directory, $Tree, $ConfigPath)
            Test-IpeMergeRecords -Directory $Directory -Tree $Tree -Config (Import-IpeConfig -ConfigPath $ConfigPath)
        } -ArgumentList @((Join-Path $fixture.Repo '.scratch\demo\mutations'), $fixture.Repo, $fixture.Config)
        Assert-Equal $false $check.Passed
        Assert-Equal @('FAIL m-gone: src/Gone.cs not found', 'validated 3 edit(s) in 3 record(s): 1 failed, 0 stale') $check.Report
        $none = Invoke-IpePrivate -ScriptBlock {
            param($Directory, $Tree, $ConfigPath)
            Test-IpeMergeRecords -Directory $Directory -Tree $Tree -Config (Import-IpeConfig -ConfigPath $ConfigPath)
        } -ArgumentList @((Join-Path $fixture.Repo '.scratch\other\mutations'), $fixture.Repo, $fixture.Config)
        Assert-Equal $true $none.Passed
    }
    finally
    {
        Remove-MergeFixture $fixture
    }
}
