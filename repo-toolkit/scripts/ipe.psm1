#Requires -Version 7.2
# repo-toolkit: one module for a repo's build, test, check and git chores.
# Every external process goes through Invoke-IpeProcess and every git call through Invoke-Git. Repo-specific values
# come only from the repo's config file (see Import-IpeConfig); nothing here names a repo or a machine.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ModuleRoot = $PSScriptRoot
$script:AnsiPattern = '\x1b\[[0-9;?]*[ -/]*[@-~]'
$script:DefaultGitSeconds = 120
$script:DefaultLogDir = '.ipe-logs'
$script:StreamDrainMilliseconds = 30000
$script:ChildEnvironment = [ordered]@{
    MSBUILDTERMINALLOGGER = 'off'
    NO_COLOR = '1'
    DOTNET_NOLOGO = '1'
}
$script:TextExtensions = @(
    '.cs', '.csproj', '.props', '.targets', '.sln', '.json', '.md', '.yml', '.yaml',
    '.ps1', '.psm1', '.psd1', '.xml', '.config', '.editorconfig'
)
$script:TunitSummaryFields = @{ total = 'Total'; failed = 'Failed'; succeeded = 'Succeeded'; skipped = 'Skipped' }

# Config schema: key -> type. 'string[]+' and 'table[]+' must be non-empty; a trailing '?' marks an optional key.
$script:ConfigSchema = [ordered]@{
    SchemaVersion = 'int'
    Solution = 'string'
    SourcePaths = 'string[]+'
    LogDir = 'string'
    WorktreeDir = 'string'
    DrivePool = 'string[]+'
    MutationSpecDir = 'string'
    UseSubst = 'bool'
    TestProjects = 'table[]+'
    Sql = 'table'
    FormatExclusions = 'table[]'
    Warnings = 'table'
    Commit = 'table'
    Timeouts = 'table'
    ExtraChecks = 'table[]?'
    Toolchain = 'table?'
    WorktreeSeed = 'table?'
    Checkpoint = 'table?'
    Review = 'table?'
}
$script:TestProjectSchema = [ordered]@{ Name = 'string'; Path = 'string'; Kind = 'string'; NeedsSql = 'bool'; AllowEmpty = 'bool'; Assembly = 'string?'; AdapterPath = 'string?'; Filter = 'string?' }
$script:SqlSchema = [ordered]@{ EnvVar = 'string'; ConnectionFile = 'string'; Server = 'string'; StartCommand = 'string[]+'; LeakedDatabasePattern = 'string' }
$script:FormatExclusionSchema = [ordered]@{ Path = 'string'; Code = 'string' }
$script:WarningsSchema = [ordered]@{ Script = 'string'; Baseline = 'string'; Enabled = 'bool?' }
$script:ToolchainSchema = [ordered]@{
    BuildMode = 'string'; BuildCommand = 'string'; RestoreMode = 'string'; RestoreCommand = 'string'
    TestMode = 'string'; TestCommand = 'string'; FormatMode = 'string'; Configuration = 'string'; Platform = 'string'; RestoreConfig = 'string'
}
$script:CommitSchema = [ordered]@{ Types = 'string[]+'; DenyNames = 'string[]'; DenySegments = 'string[]' }
$script:ExtraCheckSchema = [ordered]@{ Name = 'string'; Script = 'string'; TimeoutSeconds = 'int?' }
$script:CheckpointSchema = [ordered]@{ TagPrefix = 'string'; Checks = 'table[]+' }
$script:ReviewSchema = [ordered]@{ ExecutionSha256 = 'string?'; PolicyRoot = 'string?'; SensitivePaths = 'string[]?'; ExemptPaths = 'string[]?'; Exclude = 'string[]?'; Instructions = 'string[]?'; RequireGate = 'bool?'; ReviewCleanMerges = 'bool?' }
$script:WorktreeSeedSchema = [ordered]@{ Copy = 'string[]?'; SkipWorktree = 'string[]?'; Install = 'table[]+?' }
$script:WorktreeSeedInstallSchema = [ordered]@{ Command = 'string[]+'; WorkingDirectory = 'string'; Triggers = 'string[]+?'; SkipWhenMissing = 'bool?' }
$script:DefaultExtraCheckSeconds = 300
$script:DefaultInstallSeconds = 1800
$script:TimeoutsSchema = [ordered]@{
    BuildSeconds = 'int'; XunitSeconds = 'int'; TunitSeconds = 'int'; TunitInner = 'string'; FormatSeconds = 'int'
    GitSeconds = 'int'; SubstSeconds = 'int'; SqlStartSeconds = 'int'; SqlProbeSeconds = 'int'; CleanupSeconds = 'int'
    FocusedSeconds = 'int'; MutationHangSeconds = 'int'; InstallSeconds = 'int?'; ReviewFilterSeconds = 'int?'
}
# Default config files under <main repo root>, in lookup order: the neutral location, then the .kiro fallbacks
# (the last is the pre-repo-toolkit name).
$script:ConfigFileNames = @('.repo-toolkit.psd1', '.kiro/repo-toolkit.psd1', '.kiro/implement-spec.psd1')
# A base config's local overlay is its sibling <stem>.local.psd1. It may set only these machine keys: a $null value
# is a top-level key typed by $script:ConfigSchema, a schema is a section whose listed keys may be set.
$script:OverlaySuffix = '.local.psd1'
$script:OverlayKeys = [ordered]@{
    UseSubst = $null
    DrivePool = $null
    Sql = [ordered]@{ ConnectionFile = $script:SqlSchema.ConnectionFile; Server = $script:SqlSchema.Server; StartCommand = $script:SqlSchema.StartCommand }
    Timeouts = $script:TimeoutsSchema
}

# Private helpers ---------------------------------------------------------------------------------------------------

function New-IpeErrorRecord
{
    param(
        [Parameter(Mandatory)][string]$ErrorId,
        [Parameter(Mandatory)][string]$Message,
        [System.Management.Automation.ErrorCategory]$Category = [System.Management.Automation.ErrorCategory]::InvalidOperation,
        [object]$Target
    )

    $exception = [System.InvalidOperationException]::new($Message)
    $exception.Data['IpeErrorId'] = $ErrorId
    return [System.Management.Automation.ErrorRecord]::new($exception, $ErrorId, $Category, $Target)
}

function Get-IpeErrorId
{
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord)

    $id = $ErrorRecord.Exception.Data['IpeErrorId']
    if ($id)
    {
        return [string]$id
    }

    return ($ErrorRecord.FullyQualifiedErrorId -split ',')[0]
}

function Assert-IpeAbsolutePath
{
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )

    if ([string]::IsNullOrWhiteSpace($Path) -or -not [System.IO.Path]::IsPathFullyQualified($Path))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.RelativePath' -Message "-$Name must be an absolute path: '$Path'" -Category InvalidArgument)
    }
}

function Resolve-IpeLinks
{
    # Off Windows a tree is often reached through a symlink (/var is /private/var on macOS) while git reports the
    # resolved path. Resolves every link in the path, so both spellings compare equal. Parts that do not exist stay
    # as given.
    param([Parameter(Mandatory)][string]$Path)

    $pending = $Path
    for ($hop = 0; $hop -lt 40; $hop++)
    {
        $root = [System.IO.Path]::GetPathRoot($pending)
        $parts = $pending.Substring($root.Length).Split([char[]]@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)
        $current = $root
        $target = $null
        for ($i = 0; $i -lt $parts.Count; $i++)
        {
            $current = [System.IO.Path]::Combine($current, $parts[$i])
            try
            {
                $link = [System.IO.DirectoryInfo]::new($current).ResolveLinkTarget($true)
            }
            catch [System.IO.IOException], [System.UnauthorizedAccessException]
            {
                return $pending
            }

            if ($null -ne $link)
            {
                $rest = if ($i + 1 -lt $parts.Count) { $parts[($i + 1)..($parts.Count - 1)] -join '/' } else { '' }
                $target = if ($rest) { [System.IO.Path]::Combine($link.FullName, $rest) } else { $link.FullName }
                break
            }
        }

        if ($null -eq $target)
        {
            return $pending
        }

        $pending = [System.IO.Path]::GetFullPath($target)
    }

    return $pending
}

function Get-IpeNormalPath
{
    param([Parameter(Mandatory)][string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path)
    if (-not $IsWindows)
    {
        $full = Resolve-IpeLinks -Path $full
    }

    $root = [System.IO.Path]::GetPathRoot($full)
    if ($full.Length -gt $root.Length)
    {
        $full = $full.TrimEnd([char[]]@('\', '/'))
    }

    return $full
}

function Test-IpeSamePath
{
    param([string]$Left, [string]$Right)

    if (-not $Left -or -not $Right)
    {
        return $false
    }

    return [string]::Equals((Get-IpeNormalPath $Left), (Get-IpeNormalPath $Right), [System.StringComparison]::OrdinalIgnoreCase)
}

function Split-IpeLines
{
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text))
    {
        return , [string[]]@()
    }

    $lines = [string[]]($Text -split "`r?`n")
    if ($lines.Count -gt 0 -and $lines[-1] -eq '')
    {
        $lines = [string[]]($lines | Select-Object -SkipLast 1)
    }

    return , $lines
}

function Split-IpeNul
{
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text))
    {
        return , [string[]]@()
    }

    return , [string[]]@($Text.Split([char]0) | Where-Object { $_ -ne '' })
}

function Join-IpeTreePath
{
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Relative)

    if ([System.IO.Path]::IsPathFullyQualified($Relative))
    {
        return $Relative
    }

    $native = $Relative.Replace('/', [System.IO.Path]::DirectorySeparatorChar).Replace('\', [System.IO.Path]::DirectorySeparatorChar)
    return [System.IO.Path]::Combine($Root, $native)
}

function Invoke-IpeProcess
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [AllowEmptyCollection()][string[]]$ArgumentList = @(),
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [Parameter(Mandatory)][ValidateRange(1, 86400)][int]$TimeoutSeconds,
        [string]$LogPath,
        [hashtable]$Environment,
        [switch]$CaptureBytes
    )

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new($FilePath)
    foreach ($argument in $ArgumentList)
    {
        $startInfo.ArgumentList.Add($argument)
    }

    $startInfo.WorkingDirectory = $WorkingDirectory
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    foreach ($key in $script:ChildEnvironment.Keys)
    {
        $startInfo.Environment[$key] = $script:ChildEnvironment[$key]
    }

    if ($Environment)
    {
        foreach ($key in $Environment.Keys)
        {
            if ($null -eq $Environment[$key])
            {
                [void]$startInfo.Environment.Remove($key)
            }
            else
            {
                $startInfo.Environment[$key] = [string]$Environment[$key]
            }
        }
    }

    if ($LogPath)
    {
        $logDirectory = [System.IO.Path]::GetDirectoryName($LogPath)
        if ($logDirectory)
        {
            [void][System.IO.Directory]::CreateDirectory($logDirectory)
        }

        $outStream = [System.IO.FileStream]::new($LogPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
        $errStream = [System.IO.FileStream]::new("$LogPath.stderr", [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
    }
    else
    {
        $outStream = [System.IO.MemoryStream]::new()
        $errStream = [System.IO.MemoryStream]::new()
    }

    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    try
    {
        try
        {
            [void]$process.Start()
        }
        catch [System.ComponentModel.Win32Exception]
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ProcessStartFailed' -Message "could not start '$FilePath': $($_.Exception.Message)" -Category ObjectNotFound)
        }

        $process.StandardInput.Close()
        $outTask = $process.StandardOutput.BaseStream.CopyToAsync($outStream)
        $errTask = $process.StandardError.BaseStream.CopyToAsync($errStream)
        $timedOut = -not $process.WaitForExit($TimeoutSeconds * 1000)
        if ($timedOut)
        {
            try
            {
                $process.Kill($true)
            }
            catch [System.InvalidOperationException], [System.ComponentModel.Win32Exception], [System.AggregateException]
            {
                Write-Verbose "kill after timeout: $($_.Exception.Message)"
            }

            [void]$process.WaitForExit(30000)
        }

        try
        {
            [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($outTask, $errTask), $script:StreamDrainMilliseconds)
        }
        catch [System.AggregateException]
        {
            Write-Verbose "output copy ended early: $($_.Exception.Message)"
        }

        $exitCode = if ($timedOut) { -1 } else { $process.ExitCode }
        $stopwatch.Stop()
        $stdOut = $null
        $stdErr = $null
        $bytes = $null
        if (-not $LogPath)
        {
            $outBytes = $outStream.ToArray()
            $stdOut = [System.Text.Encoding]::UTF8.GetString($outBytes)
            $stdErr = [System.Text.Encoding]::UTF8.GetString($errStream.ToArray())
            if ($CaptureBytes)
            {
                $bytes = $outBytes
            }
        }

        return [pscustomobject]@{
            ExitCode = $exitCode
            TimedOut = $timedOut
            ElapsedSeconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 1)
            LogPath = if ($LogPath) { $LogPath } else { $null }
            StdOut = $stdOut
            StdErr = $stdErr
            Bytes = $bytes
        }
    }
    finally
    {
        $process.Dispose()
        $outStream.Dispose()
        $errStream.Dispose()
    }
}

function Test-IpeConfigValue
{
    param([object]$Value, [string]$Type)

    $required = $Type.TrimEnd('?')
    $nonEmpty = $required.EndsWith('+')
    $baseType = $required.TrimEnd('+')
    switch ($baseType)
    {
        'int'
        {
            return ($Value -is [int])
        }
        'bool'
        {
            return ($Value -is [bool])
        }
        'string'
        {
            return ($Value -is [string] -and -not [string]::IsNullOrWhiteSpace($Value))
        }
        'table'
        {
            return ($Value -is [hashtable])
        }
        'string[]'
        {
            $items = @($Value)
            if ($nonEmpty -and $items.Count -eq 0)
            {
                return $false
            }

            foreach ($item in $items)
            {
                if ($item -isnot [string] -or [string]::IsNullOrWhiteSpace($item))
                {
                    return $false
                }
            }

            return $true
        }
        'table[]'
        {
            $items = @($Value)
            if ($nonEmpty -and $items.Count -eq 0)
            {
                return $false
            }

            foreach ($item in $items)
            {
                if ($item -isnot [hashtable])
                {
                    return $false
                }
            }

            return $true
        }
    }

    throw [System.Diagnostics.UnreachableException]::new("unknown schema type $Type")
}

function Assert-IpeConfigSection
{
    param(
        [Parameter(Mandatory)][hashtable]$Table,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Schema,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Prefix,
        [Parameter(Mandatory)][string]$ConfigPath
    )

    foreach ($key in $Schema.Keys)
    {
        if (-not $Table.ContainsKey($key))
        {
            if ($Schema[$key].EndsWith('?'))
            {
                continue
            }

            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${ConfigPath}: missing key '$Prefix$key'" -Category InvalidData)
        }

        if (-not (Test-IpeConfigValue -Value $Table[$key] -Type $Schema[$key]))
        {
            $expected = $Schema[$key].TrimEnd('?').Replace('+', ' (non-empty)')
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${ConfigPath}: key '$Prefix$key' must be $expected" -Category InvalidData)
        }
    }

    foreach ($key in $Table.Keys)
    {
        if (-not $Schema.Contains($key))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${ConfigPath}: unknown key '$Prefix$key'" -Category InvalidData)
        }
    }
}

function Assert-IpeOverlay
{
    # A local overlay may set only machine values: the keys in $script:OverlayKeys, each with its base schema type.
    param([Parameter(Mandatory)][hashtable]$Overlay, [Parameter(Mandatory)][string]$OverlayPath)

    foreach ($key in $Overlay.Keys)
    {
        if (-not $script:OverlayKeys.Contains($key))
        {
            throw (New-IpeOverlayKeyError -OverlayPath $OverlayPath -Key $key)
        }

        $value = $Overlay[$key]
        $sectionSchema = $script:OverlayKeys[$key]
        if ($null -eq $sectionSchema)
        {
            Assert-IpeOverlayValue -OverlayPath $OverlayPath -Key $key -Value $value -Type $script:ConfigSchema[$key]
            continue
        }

        if ($value -isnot [hashtable])
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config overlay ${OverlayPath}: key '$key' must be table" -Category InvalidData)
        }

        foreach ($innerKey in $value.Keys)
        {
            if (-not $sectionSchema.Contains($innerKey))
            {
                throw (New-IpeOverlayKeyError -OverlayPath $OverlayPath -Key "$key.$innerKey")
            }

            Assert-IpeOverlayValue -OverlayPath $OverlayPath -Key "$key.$innerKey" -Value $value[$innerKey] -Type $sectionSchema[$innerKey]
        }
    }
}

function New-IpeOverlayKeyError
{
    param([Parameter(Mandatory)][string]$OverlayPath, [Parameter(Mandatory)][string]$Key)

    $allowed = 'UseSubst, DrivePool, Sql.ConnectionFile, Sql.Server, Sql.StartCommand, Timeouts.*'
    return (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config overlay ${OverlayPath}: key '$Key' may not be set in a local overlay (allowed: $allowed)" -Category InvalidData)
}

function Assert-IpeOverlayValue
{
    param([Parameter(Mandatory)][string]$OverlayPath, [Parameter(Mandatory)][string]$Key, [object]$Value, [Parameter(Mandatory)][string]$Type)

    if (-not (Test-IpeConfigValue -Value $Value -Type $Type))
    {
        $expected = $Type.TrimEnd('?').Replace('+', ' (non-empty)')
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config overlay ${OverlayPath}: key '$Key' must be $expected" -Category InvalidData)
    }
}

function Merge-IpeOverlay
{
    # Top-level overlay keys replace the base value; Sql and Timeouts merge per key, but only over a base section that
    # is a table, so the base validation still reports a missing or malformed section by its own key.
    param([Parameter(Mandatory)][hashtable]$Base, [Parameter(Mandatory)][hashtable]$Overlay)

    $merged = @{} + $Base
    foreach ($key in $Overlay.Keys)
    {
        if ($null -eq $script:OverlayKeys[$key])
        {
            $merged[$key] = $Overlay[$key]
            continue
        }

        if ($merged.ContainsKey($key) -and $merged[$key] -is [hashtable])
        {
            $section = @{} + $merged[$key]
            foreach ($innerKey in $Overlay[$key].Keys)
            {
                $section[$innerKey] = $Overlay[$key][$innerKey]
            }

            $merged[$key] = $section
        }
    }

    return $merged
}

function Import-IpeConfig
{
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigPath)

    Assert-IpeAbsolutePath -Path $ConfigPath -Name 'ConfigPath'
    if ($ConfigPath.EndsWith($script:OverlaySuffix, [System.StringComparison]::OrdinalIgnoreCase))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config $ConfigPath is a local overlay; pass the base config" -Category InvalidArgument)
    }

    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigNotFound' -Message "config file not found: $ConfigPath" -Category ObjectNotFound)
    }

    $data = Import-PowerShellDataFile -LiteralPath $ConfigPath
    $label = $ConfigPath
    $overlayPath = Get-IpeNormalPath ([System.IO.Path]::ChangeExtension($ConfigPath, $script:OverlaySuffix))
    if (Test-Path -LiteralPath $overlayPath -PathType Leaf)
    {
        $overlay = Import-PowerShellDataFile -LiteralPath $overlayPath
        Assert-IpeOverlay -Overlay $overlay -OverlayPath $overlayPath
        $data = Merge-IpeOverlay -Base $data -Overlay $overlay
        $label = "$ConfigPath (with overlay $overlayPath)"
    }
    else
    {
        $overlayPath = $null
    }

    Assert-IpeConfigSection -Table $data -Schema $script:ConfigSchema -Prefix '' -ConfigPath $label
    if ($data.SchemaVersion -ne 1)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'SchemaVersion' must be 1, found $($data.SchemaVersion)" -Category InvalidData)
    }

    $toolchain = if ($data.ContainsKey('Toolchain')) {
        Assert-IpeConfigSection -Table $data.Toolchain -Schema $script:ToolchainSchema -Prefix 'Toolchain.' -ConfigPath $label
        @{} + $data.Toolchain
    } else {
        @{
            BuildMode = 'dotnet'; BuildCommand = 'dotnet'; RestoreMode = 'none'; RestoreCommand = 'nuget'
            TestMode = 'dotnet'; TestCommand = 'dotnet'; FormatMode = 'dotnet'; Configuration = 'Debug'; Platform = 'Any CPU'; RestoreConfig = 'NuGet.config'
        }
    }

    foreach ($choice in @(
            @{ Key = 'BuildMode'; Values = @('dotnet', 'msbuild') }
            @{ Key = 'RestoreMode'; Values = @('none', 'nuget') }
            @{ Key = 'TestMode'; Values = @('dotnet', 'vstest') }
            @{ Key = 'FormatMode'; Values = @('dotnet', 'disabled') }))
    {
        if ($toolchain[$choice.Key] -notin $choice.Values)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'Toolchain.$($choice.Key)' must be one of '$($choice.Values -join "', '")', found '$($toolchain[$choice.Key])'" -Category InvalidData)
        }
    }

    $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $index = 0
    foreach ($project in @($data.TestProjects))
    {
        Assert-IpeConfigSection -Table $project -Schema $script:TestProjectSchema -Prefix "TestProjects[$index]." -ConfigPath $label
        if ($toolchain.TestMode -eq 'vstest')
        {
            foreach ($key in @('Assembly', 'AdapterPath'))
            {
                if (-not $project.ContainsKey($key))
                {
                    throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: missing key 'TestProjects[$index].$key' required when Toolchain.TestMode is vstest" -Category InvalidData)
                }
            }
        }

        if ($project.ContainsKey('Filter') -and $toolchain.TestMode -ne 'vstest')
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'TestProjects[$index].Filter' is supported only when Toolchain.TestMode is vstest" -Category InvalidData)
        }

        if ($project.Kind -notin @('xunit', 'tunit'))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'TestProjects[$index].Kind' must be 'xunit' or 'tunit', found '$($project.Kind)'" -Category InvalidData)
        }

        if (-not $names.Add($project.Name))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'TestProjects[$index].Name' duplicates '$($project.Name)'" -Category InvalidData)
        }

        $index++
    }

    foreach ($letter in @($data.DrivePool))
    {
        if ($letter -notmatch '^[A-Za-z]$')
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'DrivePool' entries must be single letters, found '$letter'" -Category InvalidData)
        }
    }

    Assert-IpeConfigSection -Table $data.Sql -Schema $script:SqlSchema -Prefix 'Sql.' -ConfigPath $label
    if ($data.Sql.Server -notmatch '^[^,]+,\d+$')
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'Sql.Server' must be 'host,port', found '$($data.Sql.Server)'" -Category InvalidData)
    }

    try
    {
        [void][regex]::new($data.Sql.LeakedDatabasePattern)
    }
    catch [System.ArgumentException]
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'Sql.LeakedDatabasePattern' is not a valid regex" -Category InvalidData)
    }

    $index = 0
    foreach ($exclusion in @($data.FormatExclusions))
    {
        Assert-IpeConfigSection -Table $exclusion -Schema $script:FormatExclusionSchema -Prefix "FormatExclusions[$index]." -ConfigPath $label
        $index++
    }

    Assert-IpeConfigSection -Table $data.Warnings -Schema $script:WarningsSchema -Prefix 'Warnings.' -ConfigPath $label
    $warnings = @{} + $data.Warnings
    $warnings.Enabled = if ($data.Warnings.ContainsKey('Enabled')) { $data.Warnings.Enabled } else { $true }
    Assert-IpeConfigSection -Table $data.Commit -Schema $script:CommitSchema -Prefix 'Commit.' -ConfigPath $label
    Assert-IpeConfigSection -Table $data.Timeouts -Schema $script:TimeoutsSchema -Prefix 'Timeouts.' -ConfigPath $label

    $extraChecks = [System.Collections.Generic.List[hashtable]]::new()
    $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $index = 0
    $declaredChecks = if ($data.ContainsKey('ExtraChecks')) { @($data.ExtraChecks) } else { @() }
    foreach ($check in $declaredChecks)
    {
        Assert-IpeConfigSection -Table $check -Schema $script:ExtraCheckSchema -Prefix "ExtraChecks[$index]." -ConfigPath $label
        if (-not $names.Add($check.Name))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'ExtraChecks[$index].Name' duplicates '$($check.Name)'" -Category InvalidData)
        }

        $timeout = if ($check.ContainsKey('TimeoutSeconds')) { $check.TimeoutSeconds } else { $script:DefaultExtraCheckSeconds }
        if ($timeout -lt 1)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'ExtraChecks[$index].TimeoutSeconds' must be at least 1, found $timeout" -Category InvalidData)
        }

        $extraChecks.Add(@{ Name = $check.Name; Script = $check.Script; TimeoutSeconds = $timeout })
        $index++
    }

    $checkpoint = $null
    if ($data.ContainsKey('Checkpoint'))
    {
        Assert-IpeConfigSection -Table $data.Checkpoint -Schema $script:CheckpointSchema -Prefix 'Checkpoint.' -ConfigPath $label
        $checkpointChecks = [System.Collections.Generic.List[hashtable]]::new()
        $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $index = 0
        foreach ($check in @($data.Checkpoint.Checks))
        {
            Assert-IpeConfigSection -Table $check -Schema $script:ExtraCheckSchema -Prefix "Checkpoint.Checks[$index]." -ConfigPath $label
            if (-not $names.Add($check.Name))
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'Checkpoint.Checks[$index].Name' duplicates '$($check.Name)'" -Category InvalidData)
            }

            $timeout = if ($check.ContainsKey('TimeoutSeconds')) { $check.TimeoutSeconds } else { $script:DefaultExtraCheckSeconds }
            if ($timeout -lt 1)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'Checkpoint.Checks[$index].TimeoutSeconds' must be at least 1, found $timeout" -Category InvalidData)
            }

            $checkpointChecks.Add(@{ Name = $check.Name; Script = $check.Script; TimeoutSeconds = $timeout })
            $index++
        }

        $checkpoint = @{ TagPrefix = $data.Checkpoint.TagPrefix; Checks = $checkpointChecks.ToArray() }
    }

    $review = @{ PolicyRoot = $null; SensitivePaths = [string[]]@(); ExemptPaths = [string[]]@(); Exclude = [string[]]@(); Instructions = [string[]]@(); RequireGate = $false; ReviewCleanMerges = $false }
    if ($data.ContainsKey('Review'))
    {
        Assert-IpeConfigSection -Table $data.Review -Schema $script:ReviewSchema -Prefix 'Review.' -ConfigPath $label
        if ($data.Review.ContainsKey('PolicyRoot'))
        {
            Assert-IpeAbsolutePath -Path $data.Review.PolicyRoot -Name 'Review.PolicyRoot'
            $review.PolicyRoot = Get-IpeNormalPath $data.Review.PolicyRoot
        }
        if ($data.Review.ContainsKey('ExecutionSha256'))
        {
            if (!$review.PolicyRoot -or $data.Review.ExecutionSha256 -notmatch '^[a-f0-9]{64}\z') { throw 'Review.ExecutionSha256 requires a SHA256 and PolicyRoot' }
            $review.ExecutionSha256 = $data.Review.ExecutionSha256
        }
        foreach ($reviewKey in @('Exclude', 'Instructions', 'SensitivePaths', 'ExemptPaths'))
        {
            if ($data.Review.ContainsKey($reviewKey))
            {
                $review[$reviewKey] = [string[]]@($data.Review[$reviewKey])
            }
        }

        foreach ($reviewKey in @('RequireGate', 'ReviewCleanMerges'))
        {
            if ($data.Review.ContainsKey($reviewKey))
            {
                $review[$reviewKey] = $data.Review[$reviewKey]
            }
        }
    }

    $seed = @{ Copy = [string[]]@(); SkipWorktree = [string[]]@(); Install = $null }
    if ($data.ContainsKey('WorktreeSeed'))
    {
        Assert-IpeConfigSection -Table $data.WorktreeSeed -Schema $script:WorktreeSeedSchema -Prefix 'WorktreeSeed.' -ConfigPath $label
        foreach ($seedKey in @('Copy', 'SkipWorktree'))
        {
            if (-not $data.WorktreeSeed.ContainsKey($seedKey))
            {
                continue
            }

            $seed[$seedKey] = [string[]]@($data.WorktreeSeed[$seedKey])
            $index = 0
            foreach ($entry in $seed[$seedKey])
            {
                # Seed paths stay under the tree root: no rooted paths and no '.' or '..' segments.
                $segments = $entry.Split([char[]]@('\', '/'))
                if ($entry -match '^(?:[a-z]:|[\\/])' -or $segments -contains '.' -or $segments -contains '..')
                {
                    throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key 'WorktreeSeed.${seedKey}[$index]' must be a repo-relative path without '.' or '..' segments, found '$entry'" -Category InvalidData)
                }

                $index++
            }
        }

        if ($data.WorktreeSeed.ContainsKey('Install'))
        {
            # Install is one hashtable or a list of them. A single hashtable keeps the 'WorktreeSeed.Install.' prefix.
            $isSingleInstall = $data.WorktreeSeed.Install -is [hashtable]
            $installs = [System.Collections.Generic.List[hashtable]]::new()
            $index = 0
            foreach ($install in @($data.WorktreeSeed.Install))
            {
                $installPrefix = if ($isSingleInstall) { 'WorktreeSeed.Install.' } else { "WorktreeSeed.Install[$index]." }
                Assert-IpeConfigSection -Table $install -Schema $script:WorktreeSeedInstallSchema -Prefix $installPrefix -ConfigPath $label
                $installDir = $install.WorkingDirectory
                # The install step runs inside the new tree, so its working directory stays repo-relative.
                $installSegments = $installDir.Split([char[]]@('\', '/'))
                if ($installDir -match '^(?:[a-z]:|[\\/])' -or $installSegments -contains '.' -or $installSegments -contains '..')
                {
                    throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key '${installPrefix}WorkingDirectory' must be a repo-relative path without '.' or '..' segments, found '$installDir'" -Category InvalidData)
                }

                $triggers = if ($install.ContainsKey('Triggers')) { [string[]]@($install.Triggers) } else { [string[]]@($script:InstallInputNames) }
                $triggerIndex = 0
                foreach ($trigger in $triggers)
                {
                    # Triggers match the last segment of a changed path, so each one is a bare file name.
                    if ($trigger.IndexOfAny([char[]]@('\', '/')) -ge 0 -or $trigger -eq '.' -or $trigger -eq '..')
                    {
                        throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config ${label}: key '${installPrefix}Triggers[$triggerIndex]' must be a file name without '\' or '/', found '$trigger'" -Category InvalidData)
                    }

                    $triggerIndex++
                }

                $skipWhenMissing = if ($install.ContainsKey('SkipWhenMissing')) { $install.SkipWhenMissing } else { $false }
                $installs.Add(@{ Command = [string[]]@($install.Command); WorkingDirectory = $installDir; Triggers = $triggers; SkipWhenMissing = $skipWhenMissing })
                $index++
            }

            $seed.Install = $installs.ToArray()
        }
    }

    $configDirectory = [System.IO.Path]::GetDirectoryName((Get-IpeNormalPath $ConfigPath))
    $connectionFile = [System.Environment]::ExpandEnvironmentVariables($data.Sql.ConnectionFile)
    if (-not $IsWindows)
    {
        # A config written on Windows separates with backslashes, like every other path in it.
        $connectionFile = $connectionFile.Replace('\', '/')
    }

    if (-not [System.IO.Path]::IsPathFullyQualified($connectionFile))
    {
        $connectionFile = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($configDirectory, $connectionFile))
    }

    $sql = @{} + $data.Sql
    $sql.ConnectionFile = $connectionFile
    $sql.StartCommand = [string[]]@($data.Sql.StartCommand)

    $config = @{} + $data
    $config.SourcePaths = [string[]]@($data.SourcePaths)
    $config.DrivePool = [string[]]@($data.DrivePool | ForEach-Object { $_.ToUpperInvariant() })
    $config.TestProjects = @($data.TestProjects)
    $config.FormatExclusions = @($data.FormatExclusions)
    $config.ExtraChecks = $extraChecks.ToArray()
    $config.Checkpoint = $checkpoint
    $config.Review = $review
    $config.WorktreeSeed = $seed
    $config.Sql = $sql
    $config.Warnings = $warnings
    $config.Toolchain = $toolchain
    $config.ConfigPath = Get-IpeNormalPath $ConfigPath
    $config.ConfigDirectory = $configDirectory
    $config.OverlayPath = $overlayPath
    return $config
}

function Get-IpeMainRepoRoot
{
    param([Parameter(Mandatory)][string]$Worktree)

    if (-not (Test-Path -LiteralPath $Worktree -PathType Container))
    {
        return $null
    }

    $result = Invoke-Git -Worktree $Worktree -Arguments @('rev-parse', '--path-format=absolute', '--git-common-dir') -AllowExitCodes @(0, 128)
    if ($result.ExitCode -ne 0 -or $result.Lines.Count -eq 0)
    {
        return $null
    }

    $commonDir = Get-IpeNormalPath $result.Lines[0]
    return [System.IO.Path]::GetDirectoryName($commonDir)
}

function Resolve-IpeConfig
{
    param([string]$Worktree, [string]$ConfigPath, [switch]$Optional)

    if ($ConfigPath)
    {
        return Import-IpeConfig -ConfigPath $ConfigPath
    }

    if ($env:IPE_CONFIG)
    {
        return Import-IpeConfig -ConfigPath $env:IPE_CONFIG
    }

    $candidates = @()
    if ($Worktree)
    {
        $root = Get-IpeMainRepoRoot -Worktree $Worktree
        if ($root)
        {
            $candidates = @($script:ConfigFileNames | ForEach-Object { Join-IpeTreePath -Root $root -Relative $_ })
            $found = @($candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
            if ($found.Count -gt 1)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigAmbiguous' -Message "both $($found[0]) and $($found[1]) exist; delete one" -Category InvalidData)
            }

            if ($found.Count -eq 1)
            {
                return Import-IpeConfig -ConfigPath $found[0]
            }
        }
    }

    if ($Optional)
    {
        return $null
    }

    $looked = if ($candidates.Count -gt 0) { " (looked for $($candidates -join ' and '))" } else { '' }
    throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigNotFound' -Message "no config: pass -ConfigPath, set IPE_CONFIG, or create <main repo root>/.repo-toolkit.psd1 (or the fallbacks <main repo root>/.kiro/repo-toolkit.psd1 and <main repo root>/.kiro/implement-spec.psd1)$looked" -Category ObjectNotFound)
}

function ConvertFrom-IpeBytes
{
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes, [Parameter(Mandatory)][string]$Path)

    if (($Bytes.Length -ge 2 -and (($Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) -or ($Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF))) -or
        ($Bytes.Length -ge 4 -and $Bytes[0] -eq 0 -and $Bytes[1] -eq 0 -and $Bytes[2] -eq 0xFE -and $Bytes[3] -eq 0xFF))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.UnsupportedEncoding' -Message "$Path has a UTF-16 or UTF-32 byte order mark; only UTF-8 files are supported" -Category InvalidData)
    }

    $hasBom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
    $offset = if ($hasBom) { 3 } else { 0 }
    $strict = [System.Text.UTF8Encoding]::new($false, $true)
    try
    {
        $text = $strict.GetString($Bytes, $offset, $Bytes.Length - $offset)
    }
    catch [System.Text.DecoderFallbackException]
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.UnsupportedEncoding' -Message "$Path is not valid UTF-8" -Category InvalidData)
    }

    $lf = $text.Length - $text.Replace("`n", '').Length
    $crlf = ($text.Length - $text.Replace("`r`n", '').Length) / 2
    $bareLf = $lf - $crlf
    $newline = if ($bareLf -gt $crlf) { "`n" } elseif ($crlf -gt 0) { "`r`n" } else { [System.Environment]::NewLine }
    return [pscustomobject]@{
        Path = $Path
        Bytes = $Bytes
        HasBom = $hasBom
        Text = $text
        Newline = $newline
        CrlfCount = [int]$crlf
        LfCount = [int]$bareLf
        IsMixed = ($crlf -gt 0 -and $bareLf -gt 0)
    }
}

function Read-IpeText
{
    param([Parameter(Mandatory)][string]$Path)

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    return ConvertFrom-IpeBytes -Bytes $bytes -Path $Path
}

function Write-IpeText
{
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][bool]$HasBom
    )

    $body = [System.Text.UTF8Encoding]::new($false).GetBytes($Text)
    if ($HasBom)
    {
        $body = [byte[]](@(0xEF, 0xBB, 0xBF) + $body)
    }

    [System.IO.File]::WriteAllBytes($Path, [byte[]]$body)
}

function ConvertTo-IpeNewline
{
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [Parameter(Mandatory)][string]$Newline)

    $normal = $Text.Replace("`r`n", "`n")
    if ($Newline -eq "`n")
    {
        return $normal
    }

    return $normal.Replace("`n", $Newline)
}

function ConvertTo-IpeDriveLetter
{
    param([Parameter(Mandatory)][string]$Drive)

    if ($Drive -notmatch '^([A-Za-z])(:\\?)?$')
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadDrive' -Message "not a drive letter: '$Drive'" -Category InvalidArgument)
    }

    return $Matches[1].ToUpperInvariant()
}

function Get-IpeSubstMap
{
    param([int]$TimeoutSeconds = 30)

    $result = Invoke-IpeProcess -FilePath 'subst' -WorkingDirectory ([System.IO.Path]::GetTempPath()) -TimeoutSeconds $TimeoutSeconds
    if ($result.TimedOut -or $result.ExitCode -ne 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.SubstFailed' -Message "subst failed (exit $($result.ExitCode)): $($result.StdErr)")
    }

    $map = @{}
    foreach ($line in (Split-IpeLines $result.StdOut))
    {
        if ($line -match '^([A-Za-z]):\\: => (.+)$')
        {
            $map[$Matches[1].ToUpperInvariant()] = $Matches[2].Trim()
        }
    }

    return $map
}

function Get-IpeUsedDriveLetters
{
    $used = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($drive in [System.IO.DriveInfo]::GetDrives())
    {
        [void]$used.Add($drive.Name.Substring(0, 1))
    }

    foreach ($psDrive in Get-PSDrive -PSProvider FileSystem)
    {
        if ($psDrive.Name.Length -eq 1)
        {
            [void]$used.Add($psDrive.Name)
        }
    }

    return , $used
}

function Get-IpeDriveForTree
{
    param([Parameter(Mandatory)][string]$Worktree, [int]$TimeoutSeconds = 30)

    if (-not $IsWindows)
    {
        return $null
    }

    $map = Get-IpeSubstMap -TimeoutSeconds $TimeoutSeconds
    foreach ($letter in ($map.Keys | Sort-Object))
    {
        if (Test-IpeSamePath $map[$letter] $Worktree)
        {
            return $letter
        }
    }

    return $null
}

function Invoke-IpeSubst
{
    param([Parameter(Mandatory)][string[]]$Arguments, [int]$TimeoutSeconds = 30)

    $result = Invoke-IpeProcess -FilePath 'subst' -ArgumentList $Arguments -WorkingDirectory ([System.IO.Path]::GetTempPath()) -TimeoutSeconds $TimeoutSeconds
    if ($result.TimedOut -or $result.ExitCode -ne 0)
    {
        $detail = ("$($result.StdOut) $($result.StdErr)").Trim()
        throw (New-IpeErrorRecord -ErrorId 'Ipe.SubstFailed' -Message "subst $($Arguments -join ' ') failed (exit $($result.ExitCode)): $detail")
    }
}

function Get-IpeSqlEndpoint
{
    param([Parameter(Mandatory)][string]$Server)

    $comma = $Server.LastIndexOf(',')
    return [pscustomobject]@{
        Host = $Server.Substring(0, $comma).Trim()
        Port = [int]::Parse($Server.Substring($comma + 1), [System.Globalization.CultureInfo]::InvariantCulture)
    }
}

function Test-IpeTcpPort
{
    param([Parameter(Mandatory)][string]$HostName, [Parameter(Mandatory)][int]$Port, [int]$TimeoutMilliseconds = 2000)

    $client = [System.Net.Sockets.TcpClient]::new()
    try
    {
        $task = $client.ConnectAsync($HostName, $Port)
        return ($task.Wait($TimeoutMilliseconds) -and $client.Connected)
    }
    catch [System.AggregateException], [System.Net.Sockets.SocketException]
    {
        return $false
    }
    finally
    {
        $client.Dispose()
    }
}

function Start-IpeSqlServer
{
    param([Parameter(Mandatory)][hashtable]$Config)

    $command = [string[]]$Config.Sql.StartCommand
    $arguments = [string[]]@($command | Select-Object -Skip 1)
    try
    {
        return Invoke-IpeProcess -FilePath $command[0] -ArgumentList $arguments -WorkingDirectory ([System.IO.Path]::GetTempPath()) -TimeoutSeconds $Config.Timeouts.SqlStartSeconds
    }
    catch
    {
        if ((Get-IpeErrorId $_) -ne 'Ipe.ProcessStartFailed')
        {
            throw
        }

        return [pscustomobject]@{ ExitCode = -1; TimedOut = $false; StdOut = ''; StdErr = $_.Exception.Message }
    }
}

# Build and test seams: the composite commands build and test only through these two functions, and the self-tests
# replace them in module scope. Invoke-IpeBuild builds a solution or project (Target, relative to Root) with the
# console log to LogPath and, with FileLogPath, a minimal MSBuild file log for the warnings check.
function Invoke-IpeBuild
{
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][string]$LogPath,
        [Parameter(Mandatory)][int]$TimeoutSeconds,
        [switch]$NoIncremental,
        [string]$FileLogPath,
        [string[]]$ExtraArguments = @(),
        [hashtable]$Config
    )

    if (-not $Config)
    {
        $Config = Resolve-IpeConfig -Worktree $Root
    }

    $toolchain = $Config.Toolchain
    $targetPath = Join-IpeTreePath -Root $Root -Relative $Target
    $restoreLogPath = $null
    if ($toolchain.RestoreMode -eq 'nuget')
    {
        $restoreLogPath = "$LogPath.restore"
        $restoreArguments = [System.Collections.Generic.List[string]]@('restore', $targetPath)
        if ($toolchain.RestoreConfig)
        {
            $restoreArguments.Add('-ConfigFile')
            $restoreArguments.Add((Join-IpeTreePath -Root $Root -Relative $toolchain.RestoreConfig))
        }

        $restoreArguments.Add('-SolutionDirectory')
        $restoreArguments.Add([System.IO.Path]::GetDirectoryName((Join-IpeTreePath -Root $Root -Relative $Config.Solution)))

        $restore = Invoke-IpeProcess -FilePath $toolchain.RestoreCommand -ArgumentList $restoreArguments.ToArray() -WorkingDirectory $Root -TimeoutSeconds $TimeoutSeconds -LogPath $restoreLogPath
        if ($restore.TimedOut -or $restore.ExitCode -ne 0)
        {
            return [pscustomobject]@{
                ExitCode = $restore.ExitCode; TimedOut = $restore.TimedOut; ElapsedSeconds = $restore.ElapsedSeconds
                LogPath = $LogPath; RestoreLogPath = $restoreLogPath; FileLogPath = if ($FileLogPath) { $FileLogPath } else { $null }
                RestoreExitCode = $restore.ExitCode; Summary = Get-RunSummary -Path $restoreLogPath -Kind msbuild
            }
        }
    }

    if ($toolchain.BuildMode -eq 'msbuild')
    {
        $arguments = [System.Collections.Generic.List[string]]@($targetPath, '/nologo', '/nodeReuse:false')
        $arguments.Add("/p:Configuration=$($toolchain.Configuration)")
        $buildPlatform = if ($toolchain.Platform -eq 'Any CPU' -and $targetPath.EndsWith('.csproj', [System.StringComparison]::OrdinalIgnoreCase)) { 'AnyCPU' } else { $toolchain.Platform }
        $arguments.Add("/p:Platform=$buildPlatform")
        if ($NoIncremental)
        {
            $arguments.Add('/t:Rebuild')
        }

        if ($FileLogPath)
        {
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($FileLogPath))
            $arguments.Add("/flp:LogFile=$FileLogPath;Verbosity=minimal")
        }
    }
    else
    {
        # -nodeReuse:false so a killed build leaves no MSBuild node processes behind.
        $arguments = [System.Collections.Generic.List[string]]@('build', $targetPath, '-nodeReuse:false')
        if ($NoIncremental)
        {
            $arguments.Add('--no-incremental')
        }

        if ($FileLogPath)
        {
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($FileLogPath))
            $arguments.Add("-flp:LogFile=$FileLogPath;Verbosity=minimal")
        }
    }

    $arguments.AddRange([string[]]$ExtraArguments)
    $process = Invoke-IpeProcess -FilePath $toolchain.BuildCommand -ArgumentList $arguments.ToArray() -WorkingDirectory $Root -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
    return [pscustomobject]@{
        ExitCode = $process.ExitCode
        TimedOut = $process.TimedOut
        ElapsedSeconds = $process.ElapsedSeconds
        LogPath = $LogPath
        RestoreLogPath = $restoreLogPath
        RestoreExitCode = if ($restoreLogPath) { 0 } else { $null }
        FileLogPath = if ($FileLogPath) { $FileLogPath } else { $null }
        Summary = Get-RunSummary -Path $LogPath -Kind msbuild
    }
}

# Runs one configured test project (a TestProjects row) and returns its run summary merged with the process result.
# InnerTimeout overrides the TUnit --timeout value; TrxPath asks for a TRX file at that path; Environment adds child
# environment variables.
function Invoke-IpeTestProject
{
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][hashtable]$Project,
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][string]$LogPath,
        [string]$Filter,
        [switch]$NoBuild,
        [int]$TimeoutSeconds,
        [string]$InnerTimeout,
        [string]$TrxPath,
        [hashtable]$Environment
    )

    $toolchain = $Config.Toolchain
    $projectPath = Join-IpeTreePath -Root $Root -Relative $Project.Path
    $trxDirectory = if ($TrxPath) { [System.IO.Path]::GetDirectoryName($TrxPath) } else { $null }
    $trxName = if ($TrxPath) { [System.IO.Path]::GetFileName($TrxPath) } else { $null }
    if ($toolchain.TestMode -eq 'vstest')
    {
        $assemblyPath = Join-IpeTreePath -Root $Root -Relative $Project.Assembly
        $adapterPath = Join-IpeTreePath -Root $Root -Relative $Project.AdapterPath
        $arguments = [System.Collections.Generic.List[string]]@($assemblyPath, "/TestAdapterPath:$adapterPath")
        if ($Filter)
        {
            $arguments.Add("/TestCaseFilter:$Filter")
        }

        if ($TrxPath)
        {
            $arguments.Add("/Logger:trx;LogFileName=$trxName")
            $arguments.Add("/ResultsDirectory:$trxDirectory")
        }

        if (-not $TimeoutSeconds)
        {
            $TimeoutSeconds = $Config.Timeouts.XunitSeconds
        }
    }
    elseif ($Project.Kind -eq 'xunit')
    {
        $arguments = [System.Collections.Generic.List[string]]@('test', $projectPath)
        if ($NoBuild)
        {
            $arguments.Add('--no-build')
        }

        if ($Filter)
        {
            $arguments.AddRange([string[]]@('--filter', $Filter))
        }

        if ($TrxPath)
        {
            $arguments.AddRange([string[]]@('--logger', "trx;LogFileName=$trxName", '--results-directory', $trxDirectory))
        }

        if (-not $TimeoutSeconds)
        {
            $TimeoutSeconds = $Config.Timeouts.XunitSeconds
        }
    }
    else
    {
        $arguments = [System.Collections.Generic.List[string]]@('run', '--project', $projectPath)
        if ($NoBuild)
        {
            $arguments.Add('--no-build')
        }

        $inner = if ($InnerTimeout) { $InnerTimeout } else { $Config.Timeouts.TunitInner }
        $arguments.AddRange([string[]]@('--', '--no-ansi', '--no-progress', '--timeout', $inner))
        if ($Filter)
        {
            $arguments.AddRange([string[]]@('--treenode-filter', $Filter))
        }

        if ($TrxPath)
        {
            $arguments.AddRange([string[]]@('--report-trx', '--report-trx-filename', $trxName, '--results-directory', $trxDirectory))
        }

        if (-not $TimeoutSeconds)
        {
            $TimeoutSeconds = $Config.Timeouts.TunitSeconds
        }
    }

    $command = $toolchain.TestCommand
    $process = Invoke-IpeProcess -FilePath $command -ArgumentList $arguments.ToArray() -WorkingDirectory $Root -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath -Environment $Environment
    $summary = Get-RunSummary -Path $LogPath -Kind $Project.Kind
    return [pscustomobject]@{
        Project = $Project.Name
        ExitCode = $process.ExitCode
        TimedOut = $process.TimedOut
        ElapsedSeconds = $process.ElapsedSeconds
        LogPath = $LogPath
        Summary = $summary
    }
}

function Get-IpeCleanupAppPath
{
    $source = Join-Path $script:ModuleRoot 'cleanup-test-databases.cs'
    # Run from a directory with no Directory.Build.props or central package management above it, so the
    # file-based app builds the same way whichever repo the toolkit was copied into.
    $directory = Join-Path ([System.IO.Path]::GetTempPath()) 'ipe-cleanup-test-databases'
    [void][System.IO.Directory]::CreateDirectory($directory)
    $target = Join-Path $directory 'cleanup-test-databases.cs'
    $sourceBytes = [System.IO.File]::ReadAllBytes($source)
    $same = $false
    if (Test-Path -LiteralPath $target -PathType Leaf)
    {
        $targetBytes = [System.IO.File]::ReadAllBytes($target)
        $same = [System.Linq.Enumerable]::SequenceEqual($sourceBytes, $targetBytes)
    }

    if (-not $same)
    {
        [System.IO.File]::WriteAllBytes($target, $sourceBytes)
    }

    return $target
}

function Select-IpeFormatChanges
{
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Report,
        [AllowEmptyCollection()][object[]]$Exclusions = @()
    )

    $remaining = [System.Collections.Generic.List[object]]::new()
    foreach ($document in $Report)
    {
        $filePath = [string]$document.FilePath
        $normalFile = $filePath.Replace('\', '/')
        foreach ($change in @($document.FileChanges))
        {
            $excluded = $false
            foreach ($exclusion in $Exclusions)
            {
                $suffix = ([string]$exclusion.Path).Replace('\', '/')
                if ($normalFile.EndsWith($suffix, [System.StringComparison]::OrdinalIgnoreCase) -and
                    [string]::Equals([string]$change.DiagnosticId, [string]$exclusion.Code, [System.StringComparison]::OrdinalIgnoreCase))
                {
                    $excluded = $true
                    break
                }
            }

            if (-not $excluded)
            {
                $remaining.Add([pscustomobject]@{
                        FilePath = $filePath
                        Line = $change.LineNumber
                        DiagnosticId = $change.DiagnosticId
                        Description = $change.FormatDescription
                    })
            }
        }
    }

    return , $remaining.ToArray()
}

function Get-IpeChangedFiles
{
    # Files added or modified since Base (working tree vs Base) plus untracked files, as repo-relative paths.
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Base,
        [string[]]$Pathspec = @()
    )

    $tail = [System.Collections.Generic.List[string]]::new()
    if ($Pathspec.Count -gt 0)
    {
        $tail.Add('--')
        $tail.AddRange([string[]]@($Pathspec | ForEach-Object { $_.Replace('\', '/') }))
    }

    $diffArguments = [System.Collections.Generic.List[string]]@('diff', '--name-status', '--no-renames', '--diff-filter=AM', '-z', $Base)
    $diffArguments.AddRange($tail)
    $diff = Invoke-Git -Worktree $Worktree -Arguments $diffArguments.ToArray()
    $tokens = Split-IpeNul $diff.StdOut
    $files = [System.Collections.Generic.List[object]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    for ($i = 0; $i + 1 -lt $tokens.Count; $i += 2)
    {
        if ($seen.Add($tokens[$i + 1]))
        {
            $files.Add([pscustomobject]@{ Path = $tokens[$i + 1]; State = if ($tokens[$i] -eq 'M') { 'modified' } else { 'added' } })
        }
    }

    $untrackedArguments = [System.Collections.Generic.List[string]]@('ls-files', '--others', '--exclude-standard', '--full-name', '-z')
    $untrackedArguments.AddRange($tail)
    $untracked = Invoke-Git -Worktree $Worktree -Arguments $untrackedArguments.ToArray()
    foreach ($path in (Split-IpeNul $untracked.StdOut))
    {
        if ($seen.Add($path))
        {
            $files.Add([pscustomobject]@{ Path = $path; State = 'untracked' })
        }
    }

    # Unrolled on purpose: callers pipe the result, so each file must be its own pipeline object.
    return $files.ToArray()
}

function Get-IpeTopLevel
{
    param([Parameter(Mandatory)][string]$Worktree)

    $result = Invoke-Git -Worktree $Worktree -Arguments @('rev-parse', '--show-toplevel')
    return Get-IpeNormalPath $result.Lines[0]
}

function ConvertTo-IpeArgumentValue
{
    param([Parameter(Mandatory)][type]$Type, [AllowNull()][object]$Value, [Parameter(Mandatory)][string]$Name)

    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $text = [string]$Value
    if ($Type -eq [string[]])
    {
        return , [string[]]@($text.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    }

    if ($Type -eq [int[]])
    {
        return , [int[]]@($text.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' } | ForEach-Object { [int]::Parse($_, $invariant) })
    }

    if ($Type -eq [int])
    {
        return [int]::Parse($text, $invariant)
    }

    if ($Type -eq [bool])
    {
        if ($Value -is [bool])
        {
            return $Value
        }

        return [bool]::Parse($text.TrimStart('$'))
    }

    if ($Type -eq [string])
    {
        return $text
    }

    throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-$Name of type $($Type.Name) cannot be passed on the command line" -Category InvalidArgument)
}

# Turns 'ipe.ps1 <Command> -Name value -Switch' arguments into a splat for the command. pwsh -File hands a comma list
# over as one string, so every [string[]] / [int[]] parameter value is split on commas here.
function ConvertTo-IpeSplat
{
    param(
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$Command,
        [AllowNull()][AllowEmptyCollection()][object[]]$Arguments = @()
    )

    $splat = @{}
    if ($null -eq $Arguments)
    {
        return $splat
    }

    $i = 0
    while ($i -lt $Arguments.Count)
    {
        $token = $Arguments[$i]
        if ($token -isnot [string] -or $token -notmatch '^-([A-Za-z][A-Za-z0-9]*)(?::(.*))?$')
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "unexpected argument '$token' for $($Command.Name): pass -Name value pairs" -Category InvalidArgument)
        }

        $name = $Matches[1]
        $inline = if ($Matches.ContainsKey(2) -and $Matches[2] -ne '') { $Matches[2] } else { $null }
        $key = $Command.Parameters.Keys | Where-Object { $_ -ieq $name } | Select-Object -First 1
        if (-not $key)
        {
            $valid = ($Command.Parameters.Keys | Where-Object { $_ -notin [System.Management.Automation.PSCmdlet]::CommonParameters } | ForEach-Object { "-$_" }) -join ' '
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "unknown parameter -$name for $($Command.Name); valid: $valid" -Category InvalidArgument)
        }

        $type = $Command.Parameters[$key].ParameterType
        $i++
        if ($type -eq [switch])
        {
            if ($null -ne $inline)
            {
                $splat[$key] = [bool]::Parse($inline.TrimStart('$'))
            }
            elseif ($i -lt $Arguments.Count -and $Arguments[$i] -is [bool])
            {
                $splat[$key] = $Arguments[$i]
                $i++
            }
            else
            {
                $splat[$key] = $true
            }

            continue
        }

        if ($null -ne $inline)
        {
            $value = $inline
        }
        elseif ($i -lt $Arguments.Count)
        {
            $value = $Arguments[$i]
            $i++
        }
        else
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-$key needs a value" -Category InvalidArgument)
        }

        $splat[$key] = ConvertTo-IpeArgumentValue -Type $type -Value $value -Name $key
    }

    return $splat
}

$script:IpeHelpMetadata = [ordered]@{
    'Add-RunMetric' = @{ Synopsis = 'Record one attempt or a higher revision of it.'; Parameters = 'Use a stable AttemptId. Omit Credits when unknown.'; Example = 'Add-RunMetric -RunDir C:\run -AttemptId w1 -Operation Review -Ticket 07 -Outcome Passed -Credits 12.4' }
    'Get-RunSummary' = @{ Synopsis = 'Parse a log or summarize recorded credits.'; Parameters = 'Use Path for a log or RunDir for one or more runs.'; Example = 'Get-RunSummary -RunDir C:\run' }
    'Export-RunReport' = @{ Synopsis = 'Write cost-report.md beside metrics.jsonl.'; Parameters = 'RunDir is required.'; Example = 'Export-RunReport -RunDir C:\run' }
    'Test-ReviewGate' = @{ Synopsis = 'Validate v2 coverage and release evidence without merging.'; Parameters = 'Use the configured Review.PolicyRoot and the full base/head pins. Checkpoint: ticket, foundation or final.'; Example = 'Test-ReviewGate -Worktree C:\repo -ReviewDir C:\run\reviews\final -Id final -Base <sha> -Head <sha> -Checkpoint final' }
    'Get-RunActivity' = @{ Synopsis = 'Read workflow ledger and transcript activity without writing files.'; Parameters = 'LedgerPath is required; ActivityPath or TranscriptPath is optional; missing data is reported as unknown.'; Example = 'Get-RunActivity -LedgerPath C:\run\ledger.md -TranscriptPath C:\run\transcript.log' }
    'Test-ExecutionRoute' = @{ Synopsis = 'Preflight an explicitly pinned run before claiming work.'; Parameters = 'Report only capabilities observed in this session.'; Example = 'Test-ExecutionRoute -Worktree . -ConfigPath /run/config.psd1 -RunId demo -Harness pi -Engine subagents -Capabilities writer,independent-review,resume,structured-results,model-pin' }
    'Add-ExecutionEvent' = @{ Synopsis = 'Journal an execution request before dispatch and reconcile its receipt.'; Parameters = 'Use the same immutable assignment for each event.'; Example = 'Add-ExecutionEvent -Worktree . -ConfigPath /run/config.psd1 -AssignmentPath /run/request.json -State pending' }
    'Prepare-Review' = @{ Synopsis = 'Prepare a pinned full, bounded repair, escalated, or resumable code review.'; Parameters = 'V2: use -Profile ticket|sensitive|foundation|integration|none and -PolicyPath; none requires -Reason. Set Review.PolicyRoot in the trusted run config for enforcement. For legacy audits omit -Profile or use audit. Review paths and pins are absolute; use -ReviewFilterSeconds to own the diff-filter timeout. A repair range that merges a commit not already in -Base needs -Integration <integration worktree>.'; Example = 'Prepare-Review -Worktree C:\repo -Base <sha> -Head <sha> -Label ticket -Scope criteria' }
    'Sync-Integration' = @{ Synopsis = 'Merge an integration tip and restore denied handoff files automatically.'; Parameters = 'Only the configured Commit.DenyNames files are held aside; ordinary dirty source files still refuse the merge.'; Example = 'Sync-Integration -Worktree C:\ticket -Integration C:\integration' }
    'Invoke-Playwright' = @{ Synopsis = 'Run a focused PowerShell Playwright script through the configured process timeout.'; Parameters = 'Script, Worktree, WorkingDirectory and Filter identify the run; TimeoutSeconds overrides FocusedSeconds.'; Example = 'Invoke-Playwright -Worktree C:\repo -Script C:\repo\eng\Run-WebE2E.ps1 -Filter smoke' }
    'Claim-Ticket' = @{ Synopsis = 'Run a configured ticket-claim command without product-specific assumptions.'; Parameters = 'Command accepts only the {ticket} and {worktree} placeholders; timeout and working directory are caller-owned.'; Example = 'Claim-Ticket -Ticket PAY-123 -Worktree C:\ticket -WorkingDirectory C:\ticket -Command pwsh,-File,C:\claim.ps1,-Ticket,{ticket}' }
    'Commit-Change' = @{ Synopsis = 'Validate, stage and commit exactly the requested paths.'; Parameters = 'On a line-ending refusal, the requested paths remain staged for Test-LineEndings -Fix.'; Example = 'Commit-Change -Worktree C:\repo -Id PAY-123 -Paths C:\repo\src\File.cs -Message "fix(PAY-123): summary"' }
    'Test-LineEndings' = @{ Synopsis = 'Check changed text files for BOM and line-ending drift.'; Parameters = 'Use -Fix to normalize mixed endings while preserving each file BOM.'; Example = 'Test-LineEndings -Worktree C:\repo -Base HEAD -Path src\File.cs -Fix' }
}

# With -Name, returns only that command's syntax lines, so a caller can check one command's parameters.
function Get-IpeHelp
{
    param([string]$Name)

    $commands = @(Get-Command -Module $ExecutionContext.SessionState.Module.Name -CommandType Function | Sort-Object Name)
    $lines = [System.Collections.Generic.List[string]]::new()
    if ($Name)
    {
        $commands = @($commands | Where-Object { $_.Name -ieq $Name })
        if ($commands.Count -eq 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "unknown command '$Name'; run 'ipe.ps1 help'" -Category InvalidArgument)
        }
    }
    else
    {
        $lines.Add('usage: pwsh -NoProfile -File ipe.ps1 <Command> -Name value [-Switch] ...')
        $lines.Add('comma lists are split for [string[]] parameters; exit 0 pass, 1 fail, 2 drive conflict, 3 merge conflict (merge left in progress) or rebase conflict (rebase aborted, branches unchanged)')
        $lines.Add('ipe.ps1 help <Command> prints that command''s parameters')
        $lines.Add('')
    }

    foreach ($command in $commands)
    {
        $syntaxLines = [System.Collections.Generic.List[string]]::new()
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($syntax in (Split-IpeLines (Get-Command $command.Name -Syntax | Out-String)))
        {
            $clean = $syntax.Trim().Replace(' [<CommonParameters>]', '')
            if ($clean -and $seen.Add($clean))
            {
                $syntaxLines.Add($clean)
            }
        }

        $metadata = if ($script:IpeHelpMetadata.Contains($command.Name)) { $script:IpeHelpMetadata[$command.Name] } else { $null }
        for ($index = 0; $index -lt $syntaxLines.Count; $index++)
        {
            $line = $syntaxLines[$index]
            if ($metadata -and $index -eq 0)
            {
                $line += "  # synopsis: $($metadata.Synopsis) parameters: $($metadata.Parameters) example: $($metadata.Example)"
            }

            $lines.Add($line)
        }

        $lines.Add('')
    }

    return , $lines.ToArray()
}

# Public commands ---------------------------------------------------------------------------------------------------

function Invoke-Git
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$TimeoutSeconds,
        [int[]]$AllowExitCodes = @(0),
        [switch]$Bytes,
        [hashtable]$Environment,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    if (-not $PSBoundParameters.ContainsKey('TimeoutSeconds'))
    {
        $TimeoutSeconds = if ($ConfigPath) { (Import-IpeConfig -ConfigPath $ConfigPath).Timeouts.GitSeconds } else { $script:DefaultGitSeconds }
    }

    $gitEnvironment = @{ GIT_TERMINAL_PROMPT = '0' }
    if ($Environment)
    {
        foreach ($key in $Environment.Keys)
        {
            $gitEnvironment[$key] = $Environment[$key]
        }
    }

    $allArguments = [string[]](@('-c', 'core.longpaths=true', '-C', $Worktree) + $Arguments)
    $result = Invoke-IpeProcess -FilePath 'git' -ArgumentList $allArguments -WorkingDirectory $Worktree -TimeoutSeconds $TimeoutSeconds -Environment $gitEnvironment -CaptureBytes:$Bytes
    if ($result.TimedOut)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.GitTimeout' -Message "git $($Arguments -join ' ') timed out after $TimeoutSeconds s in $Worktree" -Category OperationTimeout)
    }

    if ($result.ExitCode -notin $AllowExitCodes)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.GitFailed' -Message "git $($Arguments -join ' ') exited $($result.ExitCode) in ${Worktree}: $($result.StdErr.Trim())")
    }

    $lines = Split-IpeLines $result.StdOut
    return [pscustomobject]@{
        ExitCode = $result.ExitCode
        StdOut = $result.StdOut
        StdErr = $result.StdErr
        Lines = $lines
        Bytes = $result.Bytes
        Report = $lines
    }
}

function Search-Worktree
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Pattern,
        [string[]]$Path = @(),
        [switch]$Fixed,
        [switch]$IgnoreCase,
        [string]$ConfigPath
    )

    $arguments = [System.Collections.Generic.List[string]]@('grep', '-n', '-I', '--untracked', '--no-color')
    $arguments.Add($(if ($Fixed) { '-F' } else { '-E' }))
    if ($IgnoreCase)
    {
        $arguments.Add('-i')
    }

    $arguments.AddRange([string[]]@('-e', $Pattern))
    if ($Path.Count -gt 0)
    {
        $arguments.Add('--')
        $arguments.AddRange($Path)
    }

    $result = Invoke-Git -Worktree $Worktree -Arguments $arguments.ToArray() -AllowExitCodes @(0, 1)
    $hits = [System.Collections.Generic.List[object]]::new()
    foreach ($line in $result.Lines)
    {
        if ($line -match '^(.*?):(\d+):(.*)$')
        {
            $hits.Add([pscustomobject]@{ Path = $Matches[1]; Line = [int]$Matches[2]; Text = $Matches[3] })
        }
    }

    $report = [System.Collections.Generic.List[string]]::new()
    $report.AddRange([string[]]$result.Lines)
    $report.Add($(if ($hits.Count -eq 0) { 'no matches' } else { "matches: $($hits.Count)" }))
    return [pscustomobject]@{
        ExitCode = 0
        Hits = $hits.ToArray()
        Report = $report.ToArray()
    }
}

function Show-Files
{
    # Prints each file under a one-line header, so nobody writes shell separators between cat calls. Needs no config;
    # -ConfigPath is accepted like on every command and ignored. A relative path resolves against the current directory.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Paths,
        [ValidateRange(1, 2147483647)][int]$Head,
        [string]$ConfigPath
    )

    $base = (Get-Location -PSProvider FileSystem).ProviderPath
    $report = [System.Collections.Generic.List[string]]::new()
    $missing = [System.Collections.Generic.List[string]]::new()
    foreach ($path in $Paths)
    {
        $full = [System.IO.Path]::GetFullPath($path, $base)
        if (Test-Path -LiteralPath $full -PathType Container)
        {
            $missing.Add($path)
            $report.Add("--- $path (a directory, not shown)")
            continue
        }

        if (-not (Test-Path -LiteralPath $full -PathType Leaf))
        {
            $missing.Add($path)
            $report.Add("--- $path (missing)")
            continue
        }

        try
        {
            $lines = Split-IpeLines ([System.IO.File]::ReadAllText($full))
        }
        catch [System.IO.IOException], [System.UnauthorizedAccessException]
        {
            $missing.Add($path)
            $report.Add("--- $path (unreadable: $($_.Exception.Message))")
            continue
        }

        if ($Head -gt 0 -and $lines.Count -gt $Head)
        {
            $report.Add("--- $path ($($lines.Count) lines, first $Head shown)")
            $report.AddRange([string[]]@($lines | Select-Object -First $Head))
        }
        else
        {
            $report.Add("--- $path ($($lines.Count) lines)")
            $report.AddRange([string[]]$lines)
        }
    }

    return [pscustomobject]@{ ExitCode = 0; Shown = $Paths.Count - $missing.Count; Missing = $missing.ToArray(); Report = $report.ToArray() }
}

function Edit-File
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Find,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Replace,
        [Parameter(Mandatory)][int]$ExpectCount,
        [int]$Occurrence,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Path -Name 'Path'
    if ($ExpectCount -lt 1)
    {
        throw [System.ArgumentOutOfRangeException]::new('ExpectCount', $ExpectCount, 'ExpectCount must be at least 1.')
    }

    $hasOccurrence = $PSBoundParameters.ContainsKey('Occurrence')
    if ($hasOccurrence -and ($Occurrence -lt 1 -or $Occurrence -gt $ExpectCount))
    {
        throw [System.ArgumentOutOfRangeException]::new('Occurrence', $Occurrence, "Occurrence must be between 1 and ExpectCount ($ExpectCount).")
    }

    $info = Read-IpeText -Path $Path
    $findText = ConvertTo-IpeNewline -Text $Find -Newline $info.Newline
    $replaceText = ConvertTo-IpeNewline -Text $Replace -Newline $info.Newline
    $text = $info.Text
    $positions = [System.Collections.Generic.List[int]]::new()
    $index = 0
    while (($index = $text.IndexOf($findText, $index, [System.StringComparison]::Ordinal)) -ge 0)
    {
        $positions.Add($index)
        $index += $findText.Length
    }

    if ($positions.Count -ne $ExpectCount)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.MatchCount' -Message "Edit-File ${Path}: expected $ExpectCount match(es), found $($positions.Count); file left unchanged" -Category InvalidData -Target $Path)
    }

    $selected = if ($hasOccurrence) { [int[]]@($positions[$Occurrence - 1]) } else { $positions.ToArray() }
    $selected = [int[]]@($selected)
    $builder = [System.Text.StringBuilder]::new($text.Length)
    $cursor = 0
    foreach ($position in $selected)
    {
        [void]$builder.Append($text, $cursor, $position - $cursor)
        [void]$builder.Append($replaceText)
        $cursor = $position + $findText.Length
    }

    [void]$builder.Append($text, $cursor, $text.Length - $cursor)
    Write-IpeText -Path $Path -Text $builder.ToString() -HasBom $info.HasBom
    return [pscustomobject]@{
        ExitCode = 0
        Path = $Path
        OriginalBytes = $info.Bytes
        Matches = $positions.Count
        Replaced = $selected.Count
        Report = [string[]]@("edited ${Path}: replaced $($selected.Count) of $($positions.Count) match(es)")
    }
}

. (Join-Path $PSScriptRoot 'RunMetrics.ps1')

function Get-RunSummary
{
    [CmdletBinding(DefaultParameterSetName = 'Log')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Log')][string]$Path,
        [Parameter(ParameterSetName = 'Log')][ValidateSet('auto', 'tunit', 'xunit', 'msbuild')][string]$Kind = 'auto',
        [Parameter(ParameterSetName = 'Log')][string]$ConfigPath,
        [Parameter(Mandatory, ParameterSetName = 'Cost')][string[]]$RunDir
    )
    if ($PSCmdlet.ParameterSetName -eq 'Cost')
    {
        return Get-IpeCostSummary -RunDir $RunDir
    }

    $text = [regex]::Replace([System.IO.File]::ReadAllText($Path), $script:AnsiPattern, '')
    $lines = Split-IpeLines $text
    $xunitPattern = '(Passed|Failed|Skipped)!\s+-\s+Failed:\s+(\d+),\s+Passed:\s+(\d+),\s+Skipped:\s+(\d+),\s+Total:\s+(\d+)'
    $xunitVstestPattern = 'Total tests:\s*(\d+)(?:,\s*|\s+)Passed:\s*(\d+)(?:,\s*|\s+)Failed:\s*(\d+)(?:,\s*|\s+)Skipped:\s*(\d+)'
    if ($Kind -eq 'auto')
    {
        $Kind = if ($text -match '(?m)^Test run summary:' -or $text.Contains('Zero tests ran')) { 'tunit' }
        elseif ($text -match $xunitPattern -or $text -match $xunitVstestPattern -or $text.Contains('No test is available')) { 'xunit' }
        elseif ($text -match '(?m)^\s*\d+ (Warning|Error)\(s\)' -or $text -match '(?m)^\s*Build (FAILED|succeeded)') { 'msbuild' }
        else { 'unknown' }
    }

    $summary = [ordered]@{
        Kind = $Kind; Found = $false; Total = 0; Failed = 0; Succeeded = 0; Skipped = 0
        FailedNames = [string[]]@(); ZeroTests = $false; Warnings = 0; Errors = 0; BuildFailed = $false
    }
    $names = [System.Collections.Generic.List[string]]::new()
    switch ($Kind)
    {
        'tunit'
        {
            $last = -1
            for ($i = 0; $i -lt $lines.Count; $i++)
            {
                if ($lines[$i].StartsWith('Test run summary:', [System.StringComparison]::Ordinal))
                {
                    $last = $i
                }
            }

            if ($last -ge 0)
            {
                $summary.Found = $true
                for ($i = $last + 1; $i -lt $lines.Count; $i++)
                {
                    if ($lines[$i] -match '^\s+(total|failed|succeeded|skipped):\s*(\d+)')
                    {
                        $field = $script:TunitSummaryFields[$Matches[1]]
                        $summary[$field] = [int]$Matches[2]
                    }
                    elseif ($lines[$i] -notmatch '^\s')
                    {
                        break
                    }
                }
            }

            foreach ($line in $lines)
            {
                if ($line -match '^failed (.+) \(([^()]*)\)\s*$' -and -not $names.Contains($Matches[1]))
                {
                    $names.Add($Matches[1])
                }
            }

            if ($text.Contains('Zero tests ran'))
            {
                $summary.ZeroTests = $true
                $summary.Found = $true
            }
        }
        'xunit'
        {
            foreach ($line in $lines)
            {
                if ($line -match $xunitPattern)
                {
                    $summary.Found = $true
                    $summary.Failed += [int]$Matches[2]
                    $summary.Succeeded += [int]$Matches[3]
                    $summary.Skipped += [int]$Matches[4]
                    $summary.Total += [int]$Matches[5]
                }
                elseif ($line -match $xunitVstestPattern)
                {
                    $summary.Found = $true
                    $summary.Total = [int]$Matches[1]
                    $summary.Succeeded = [int]$Matches[2]
                    $summary.Failed = [int]$Matches[3]
                    $summary.Skipped = [int]$Matches[4]
                }
                elseif ($line -match '^\s*Failed\s+(.+?)\s+\[' -and -not $names.Contains($Matches[1]))
                {
                    $names.Add($Matches[1])
                }
            }

            $totalMatch = [regex]::Match($text, '(?m)^\s*Total tests:\s*(\d+)\s*$')
            $passedMatch = [regex]::Match($text, '(?m)^\s*Passed:\s*(\d+)\s*$')
            if (-not $summary.Found -and $totalMatch.Success -and $passedMatch.Success)
            {
                $failedMatch = [regex]::Match($text, '(?m)^\s*Failed:\s*(\d+)\s*$')
                $skippedMatch = [regex]::Match($text, '(?m)^\s*Skipped:\s*(\d+)\s*$')
                $summary.Found = $true
                $summary.Total = [int]$totalMatch.Groups[1].Value
                $summary.Succeeded = [int]$passedMatch.Groups[1].Value
                $summary.Failed = if ($failedMatch.Success) { [int]$failedMatch.Groups[1].Value } else { 0 }
                $summary.Skipped = if ($skippedMatch.Success) { [int]$skippedMatch.Groups[1].Value } else { 0 }
            }

            if ($text.Contains('No test is available'))
            {
                $summary.ZeroTests = $true
                $summary.Found = $true
            }
        }
        'msbuild'
        {
            foreach ($line in $lines)
            {
                if ($line -match '^\s*(\d+) Warning\(s\)')
                {
                    $summary.Found = $true
                    $summary.Warnings = [int]$Matches[1]
                }
                elseif ($line -match '^\s*(\d+) Error\(s\)')
                {
                    $summary.Found = $true
                    $summary.Errors = [int]$Matches[1]
                }
                elseif ($line -match '^\s*Build FAILED')
                {
                    $summary.Found = $true
                    $summary.BuildFailed = $true
                }
            }
        }
    }

    $summary.FailedNames = $names.ToArray()
    return [pscustomobject]$summary
}

function Use-Drive
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [string]$Drive,
        [switch]$Unmap,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    $tree = Get-IpeNormalPath $Worktree
    if (-not $IsWindows)
    {
        return [pscustomobject]@{ ExitCode = 0; Drive = $null; Root = $tree; Created = $false; Report = [string[]]@("no drive mapping on this OS; using $tree") }
    }

    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    if (-not $config.UseSubst -and -not $Unmap)
    {
        # A tree at a short path builds in place; UseSubst = $false turns the mapping off.
        return [pscustomobject]@{ ExitCode = 0; Drive = $null; Root = $tree; Created = $false; Report = [string[]]@("UseSubst is off; using $tree") }
    }

    $timeout = $config.Timeouts.SubstSeconds
    $map = Get-IpeSubstMap -TimeoutSeconds $timeout
    $requested = if ($Drive) { ConvertTo-IpeDriveLetter $Drive } else { $null }
    $mine = @($map.Keys | Where-Object { Test-IpeSamePath $map[$_] $tree } | Sort-Object)

    if ($Unmap)
    {
        $targets = @($mine | Where-Object { -not $requested -or $_ -eq $requested })
        foreach ($letter in $targets)
        {
            Invoke-IpeSubst -Arguments @("${letter}:", '/d') -TimeoutSeconds $timeout
        }

        $removed = if ($targets.Count -gt 0) { "removed $(($targets | ForEach-Object { "${_}:" }) -join ', ')" } else { 'nothing mapped to this tree' }
        return [pscustomobject]@{ ExitCode = 0; Drive = $null; Root = $tree; Created = $false; Report = [string[]]@("unmap ${tree}: $removed") }
    }

    if ($requested)
    {
        if ($map.ContainsKey($requested))
        {
            if (Test-IpeSamePath $map[$requested] $tree)
            {
                return [pscustomobject]@{ ExitCode = 0; Drive = $requested; Root = "${requested}:\"; Created = $false; Report = [string[]]@("drive ${requested}: -> $tree (reused)") }
            }

            throw (New-IpeErrorRecord -ErrorId 'Ipe.DriveConflict' -Message "drive ${requested}: already maps $($map[$requested]), not $tree" -Category ResourceExists)
        }

        if ((Get-IpeUsedDriveLetters).Contains($requested))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.DriveConflict' -Message "drive ${requested}: is a real or mapped drive, not a subst mapping" -Category ResourceExists)
        }

        $letter = $requested
    }
    else
    {
        if ($mine.Count -gt 0)
        {
            return [pscustomobject]@{ ExitCode = 0; Drive = $mine[0]; Root = "$($mine[0]):\"; Created = $false; Report = [string[]]@("drive $($mine[0]): -> $tree (reused)") }
        }

        $used = Get-IpeUsedDriveLetters
        $letter = $config.DrivePool | Where-Object { -not $map.ContainsKey($_) -and -not $used.Contains($_) } | Select-Object -First 1
        if (-not $letter)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.NoFreeDrive' -Message "no free drive letter in DrivePool ($($config.DrivePool -join ' '))" -Category ResourceUnavailable)
        }
    }

    Invoke-IpeSubst -Arguments @("${letter}:", $tree) -TimeoutSeconds $timeout
    $after = Get-IpeSubstMap -TimeoutSeconds $timeout
    if (-not ($after.ContainsKey($letter) -and (Test-IpeSamePath $after[$letter] $tree)))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.SubstFailed' -Message "subst ${letter}: $tree did not take effect")
    }

    return [pscustomobject]@{ ExitCode = 0; Drive = $letter; Root = "${letter}:\"; Created = $true; Report = [string[]]@("drive ${letter}: -> $tree (created)") }
}

function Use-Sql
{
    [CmdletBinding(DefaultParameterSetName = 'Block')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Block')][scriptblock]$ScriptBlock,
        [Parameter(Mandatory, ParameterSetName = 'Check')][switch]$Check,
        [string]$Worktree,
        [string]$ConfigPath
    )

    $config = Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath
    $sql = $config.Sql
    $start = Start-IpeSqlServer -Config $config
    $endpoint = Get-IpeSqlEndpoint -Server $sql.Server
    $deadline = [System.Diagnostics.Stopwatch]::StartNew()
    $ready = $false
    while (-not $ready)
    {
        $ready = Test-IpeTcpPort -HostName $endpoint.Host -Port $endpoint.Port
        if ($ready -or $deadline.Elapsed.TotalSeconds -ge $config.Timeouts.SqlProbeSeconds)
        {
            break
        }

        Start-Sleep -Milliseconds 500
    }

    if (-not $ready)
    {
        $startNote = "start command exited $($start.ExitCode)"
        throw (New-IpeErrorRecord -ErrorId 'Ipe.SqlUnavailable' -Message "SQL Server $($sql.Server) did not accept connections within $($config.Timeouts.SqlProbeSeconds) s ($startNote)" -Category ConnectionError)
    }

    if (-not (Test-Path -LiteralPath $sql.ConnectionFile -PathType Leaf))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.SqlConnectionFileMissing' -Message "connection file not found: $($sql.ConnectionFile)" -Category ObjectNotFound)
    }

    $previous = [System.Environment]::GetEnvironmentVariable($sql.EnvVar, 'Process')
    $value = [System.IO.File]::ReadAllText($sql.ConnectionFile).Trim()
    if (-not $value)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.SqlConnectionFileMissing' -Message "connection file is empty: $($sql.ConnectionFile)" -Category InvalidData)
    }

    try
    {
        [System.Environment]::SetEnvironmentVariable($sql.EnvVar, $value, 'Process')
        $value = $null
        if ($Check)
        {
            return [pscustomobject]@{ ExitCode = 0; Report = [string[]]@('sql: ready') }
        }

        & $ScriptBlock
    }
    finally
    {
        # Restore rather than clear, so a nested scope does not strip the variable from an enclosing one.
        if ([string]::IsNullOrEmpty($previous))
        {
            Remove-Item -LiteralPath "Env:$($sql.EnvVar)" -ErrorAction SilentlyContinue
        }
        else
        {
            [System.Environment]::SetEnvironmentVariable($sql.EnvVar, $previous, 'Process')
        }

        $previous = $null
    }
}

function Get-IpeProcessTable
{
    # Every process as ProcessId, ParentProcessId, Name, CommandLine, ExecutablePath: Win32_Process on Windows, ps
    # elsewhere (where the command line starts with the executable, so ExecutablePath stays empty).
    if ($IsWindows)
    {
        return @(Get-CimInstance -ClassName Win32_Process | ForEach-Object {
                [pscustomobject]@{
                    ProcessId = [int]$_.ProcessId; ParentProcessId = [int]$_.ParentProcessId; Name = [string]$_.Name
                    CommandLine = [string]$_.CommandLine; ExecutablePath = [string]$_.ExecutablePath
                }
            })
    }

    $result = Invoke-IpeProcess -FilePath 'ps' -ArgumentList @('-axww', '-o', 'pid=,ppid=,args=') -WorkingDirectory ([System.IO.Path]::GetTempPath()) -TimeoutSeconds 30
    if ($result.TimedOut -or $result.ExitCode -ne 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ProcessListFailed' -Message "ps failed (exit $($result.ExitCode)): $($result.StdErr)")
    }

    return @(foreach ($line in (Split-IpeLines $result.StdOut))
        {
            if ($line -match '^\s*(\d+)\s+(\d+)\s+(.*)$')
            {
                $commandLine = $Matches[3]
                [pscustomobject]@{
                    ProcessId = [int]$Matches[1]; ParentProcessId = [int]$Matches[2]
                    Name = [System.IO.Path]::GetFileName(($commandLine -split '\s+', 2)[0]); CommandLine = $commandLine; ExecutablePath = ''
                }
            }
        })
}

function Stop-TestHosts
{
    [CmdletBinding(DefaultParameterSetName = 'Drive')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Drive')][string]$Drive,
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
        [switch]$ListOnly,
        [string]$ConfigPath
    )

    if ($PSCmdlet.ParameterSetName -eq 'Drive')
    {
        if (-not $IsWindows)
        {
            throw [System.PlatformNotSupportedException]::new('Stop-TestHosts -Drive runs on Windows only; pass -Path <tree>')
        }

        $needle = "$(ConvertTo-IpeDriveLetter $Drive):\"
        $needles = @($needle)
    }
    else
    {
        Assert-IpeAbsolutePath -Path $Path -Name 'Path'
        $needle = Get-IpeNormalPath $Path
        # A process may have been started through the unresolved spelling of a symlinked path.
        $given = [System.IO.Path]::GetFullPath($Path).TrimEnd([char[]]@('\', '/'))
        $needles = @(@($needle, $given) | Where-Object { $_ } | Select-Object -Unique)
    }

    $all = @(Get-IpeProcessTable)
    $byId = @{}
    foreach ($process in $all)
    {
        $byId[[int]$process.ProcessId] = $process
    }

    $protected = [System.Collections.Generic.HashSet[int]]::new()
    $current = $PID
    while ($current -and $byId.ContainsKey($current) -and $protected.Add($current))
    {
        $current = [int]$byId[$current].ParentProcessId
    }

    [void]$protected.Add($PID)
    $matched = @(foreach ($process in $all)
        {
            if ($protected.Contains([int]$process.ProcessId))
            {
                continue
            }

            foreach ($candidate in $needles)
            {
                if (($process.CommandLine -and $process.CommandLine.IndexOf($candidate, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
                    ($process.ExecutablePath -and $process.ExecutablePath.IndexOf($candidate, [System.StringComparison]::OrdinalIgnoreCase) -ge 0))
                {
                    $process
                    break
                }
            }
        })

    $report = [System.Collections.Generic.List[string]]::new()
    $found = [System.Collections.Generic.List[object]]::new()
    $killed = 0
    foreach ($process in $matched)
    {
        $commandLine = [string]$process.CommandLine
        $head = if ($commandLine.Length -gt 160) { $commandLine.Substring(0, 160) + '...' } else { $commandLine }
        $found.Add([pscustomobject]@{ ProcessId = [int]$process.ProcessId; Name = $process.Name; CommandLine = $head })
        $report.Add("pid $($process.ProcessId) $($process.Name) $head")
        if (-not $ListOnly)
        {
            try
            {
                [System.Diagnostics.Process]::GetProcessById([int]$process.ProcessId).Kill($true)
                $killed++
            }
            catch [System.ArgumentException], [System.InvalidOperationException], [System.ComponentModel.Win32Exception], [System.AggregateException]
            {
                $report.Add("pid $($process.ProcessId) already gone or not killable: $($_.Exception.Message)")
            }
        }
    }

    $report.Add($(if ($ListOnly) { "listed $($found.Count) process(es) using $needle; none killed" } else { "killed $killed of $($found.Count) process(es) using $needle" }))
    return [pscustomobject]@{ ExitCode = 0; Processes = $found.ToArray(); Killed = $killed; Report = $report.ToArray() }
}

function Get-IpeTextShape
{
    # BOM and newline counts of a file's bytes. Latin-1 maps every byte to one char, so counting never alters bytes.
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)

    $utf16 = $Bytes.Length -ge 2 -and (($Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) -or ($Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF))
    $latin = [System.Text.Encoding]::Latin1.GetString($Bytes)
    $bom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
    $lf = $latin.Length - $latin.Replace("`n", '').Length
    $crlf = [int](($latin.Length - $latin.Replace("`r`n", '').Length) / 2)
    $bareLf = $lf - $crlf
    $style = if ($crlf -gt 0 -and $bareLf -gt 0) { 'mixed' } elseif ($crlf -gt 0) { 'CRLF' } elseif ($bareLf -gt 0) { 'LF' } else { 'none' }
    return [pscustomobject]@{ Utf16 = $utf16; Bom = $bom; Crlf = $crlf; Lf = $bareLf; Style = $style }
}

function Test-LineEndings
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Base,
        [switch]$Fix,
        [string[]]$Path = @(),
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    $config = Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath -Optional
    $logDir = if ($config) { $config.LogDir } else { $script:DefaultLogDir }
    $logPrefix = $logDir.Replace('\', '/').TrimEnd('/') + '/'
    $top = Get-IpeTopLevel -Worktree $Worktree
    $autocrlfResult = Invoke-Git -Worktree $top -Arguments @('config', '--get', 'core.autocrlf') -AllowExitCodes @(0, 1)
    $autocrlf = ($autocrlfResult.Lines.Count -gt 0 -and $autocrlfResult.Lines[0].Trim() -ieq 'true')

    $candidates = @(Get-IpeChangedFiles -Worktree $top -Base $Base -Pathspec $Path | Where-Object {
            $extension = [System.IO.Path]::GetExtension($_.Path)
            $script:TextExtensions -contains $extension.ToLowerInvariant() -and
            -not $_.Path.StartsWith($logPrefix, [System.StringComparison]::OrdinalIgnoreCase)
        })

    $numstat = @{}
    $numstatResult = Invoke-Git -Worktree $top -Arguments @('diff', '--numstat', '--no-renames', '-z', $Base)
    foreach ($entry in (Split-IpeNul $numstatResult.StdOut))
    {
        $parts = $entry.Split("`t", 3)
        if ($parts.Count -eq 3 -and $parts[1] -match '^\d+$')
        {
            $numstat[$parts[2]] = [int]$parts[1]
        }
    }

    $files = [System.Collections.Generic.List[object]]::new()
    $report = [System.Collections.Generic.List[string]]::new()
    $failures = 0
    $warnings = 0
    foreach ($candidate in $candidates)
    {
        $full = Join-IpeTreePath -Root $top -Relative $candidate.Path
        if (-not (Test-Path -LiteralPath $full -PathType Leaf))
        {
            continue
        }

        $bytes = [System.IO.File]::ReadAllBytes($full)
        $shape = Get-IpeTextShape -Bytes $bytes
        if ($shape.Utf16)
        {
            $report.Add("skip $($candidate.Path): UTF-16 file, not checked")
            continue
        }

        $hasBom = $shape.Bom
        $crlf = $shape.Crlf
        $bareLf = $shape.Lf
        $style = $shape.Style
        $problems = [System.Collections.Generic.List[string]]::new()
        $notes = [System.Collections.Generic.List[string]]::new()
        $baseBom = $null
        if ($candidate.State -eq 'modified')
        {
            $blob = Invoke-Git -Worktree $top -Arguments @('cat-file', 'blob', "${Base}:$($candidate.Path)") -Bytes
            $baseBytes = $blob.Bytes
            $baseBom = $baseBytes.Length -ge 3 -and $baseBytes[0] -eq 0xEF -and $baseBytes[1] -eq 0xBB -and $baseBytes[2] -eq 0xBF
            if ($baseBom -and -not $hasBom)
            {
                $problems.Add('BOM removed (the base blob has a UTF-8 BOM)')
            }
            elseif ($hasBom -and -not $baseBom)
            {
                $problems.Add('BOM added (the base blob has none)')
            }

            $baseText = [System.Text.Encoding]::Latin1.GetString($baseBytes)
            $baseLines = $baseText.Length - $baseText.Replace("`n", '').Length
            if ($baseText.Length -gt 0 -and -not $baseText.EndsWith("`n"))
            {
                $baseLines++
            }

            if ($numstat.ContainsKey($candidate.Path) -and $baseLines -ge 20 -and $numstat[$candidate.Path] -ge [math]::Ceiling($baseLines * 0.9))
            {
                $notes.Add("whole-file rewrite (deleted $($numstat[$candidate.Path]) of $baseLines base lines)")
            }
        }

        $fixed = $false
        if ($style -eq 'mixed')
        {
            if ($Fix)
            {
                # Latin-1 maps every byte to one char, so converting newlines never alters other bytes.
                $latin = [System.Text.Encoding]::Latin1.GetString($bytes)
                $target = if ($autocrlf -or $crlf -ge $bareLf) { "`r`n" } else { "`n" }
                $converted = ConvertTo-IpeNewline -Text $latin -Newline $target
                [System.IO.File]::WriteAllBytes($full, [System.Text.Encoding]::Latin1.GetBytes($converted))
                $fixed = $true
                $style = if ($target -eq "`r`n") { 'CRLF' } else { 'LF' }
            }
            else
            {
                $problems.Add("mixed line endings (CRLF $crlf, LF $bareLf)")
            }
        }

        $bomText = if ($hasBom) { 'BOM' } else { 'no BOM' }
        $label = if ($candidate.State -eq 'modified') { 'ok  ' } else { 'new ' }
        if ($fixed)
        {
            $report.Add("fixed $($candidate.Path): converted to $style, $bomText kept")
        }

        if ($problems.Count -gt 0)
        {
            $failures += $problems.Count
            foreach ($problem in $problems)
            {
                $report.Add("FAIL $($candidate.Path): $problem")
            }
        }
        elseif (-not $fixed)
        {
            $report.Add("$label $($candidate.Path) ($style, $bomText)")
        }

        foreach ($note in $notes)
        {
            $warnings++
            $report.Add("warn $($candidate.Path): $note")
        }

        $files.Add([pscustomobject]@{
                Path = $candidate.Path; State = $candidate.State; Style = $style; Bom = $hasBom; BaseBom = $baseBom
                Crlf = $crlf; Lf = $bareLf; Problems = $problems.ToArray(); Warnings = $notes.ToArray(); Fixed = $fixed
            })
    }

    $report.Insert(0, "line endings: $($files.Count) changed or untracked text file(s) checked against $Base")
    if ($autocrlf)
    {
        $report.Add('note: core.autocrlf=true, so blobs are committed as LF: a mixed working file still commits as LF, and only BOM changes and whole-file rewrites reach a commit')
    }

    $verdict = if ($failures -eq 0) { 'line endings: pass' } else { "line endings: FAIL ($failures problem(s))" }
    $report.Add($verdict)
    return [pscustomobject]@{
        ExitCode = if ($failures -eq 0) { 0 } else { 1 }
        Files = $files.ToArray()
        Failures = $failures
        Warnings = $warnings
        AutoCrlf = $autocrlf
        Report = $report.ToArray()
    }
}

function Invoke-Format
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Base,
        [string[]]$Paths = @(),
        [string]$Drive,
        [string]$Tag = 'format',
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    $tree = Get-IpeNormalPath $Worktree
    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    if ($config.Toolchain.FormatMode -eq 'disabled')
    {
        return [pscustomobject]@{
            ExitCode = 0; Files = [string[]]@(); Passes = @()
            Report = [string[]]@('format: skipped (disabled by Toolchain.FormatMode)')
        }
    }

    if ($Paths.Count -gt 0)
    {
        $files = @($Paths | ForEach-Object {
                $relative = if ([System.IO.Path]::IsPathFullyQualified($_)) { [System.IO.Path]::GetRelativePath($tree, $_) } else { $_ }
                $relative.Replace('\', '/')
            })
    }
    else
    {
        $files = @(Get-IpeChangedFiles -Worktree $tree -Base $Base -Pathspec @('*.cs') | ForEach-Object { $_.Path })
    }

    $files = @($files | Where-Object { Test-Path -LiteralPath (Join-IpeTreePath -Root $tree -Relative $_) -PathType Leaf } | Sort-Object -Unique)
    if ($files.Count -eq 0)
    {
        return [pscustomobject]@{ ExitCode = 0; Files = [string[]]@(); Passes = @(); Report = [string[]]@('format: nothing to format') }
    }

    $driveArguments = @{ Worktree = $tree; ConfigPath = $config.ConfigPath }
    if ($Drive)
    {
        $driveArguments.Drive = $Drive
    }

    $mapping = Use-Drive @driveArguments
    $report = [System.Collections.Generic.List[string]]::new()
    $passes = [System.Collections.Generic.List[object]]::new()
    $failed = $false
    try
    {
        $root = $mapping.Root
        $logDirectory = Join-IpeTreePath -Root $root -Relative $config.LogDir
        $report.Add("format: $($files.Count) file(s) from $root")
        foreach ($pass in @('whitespace', 'style'))
        {
            $reportDirectory = Join-Path $logDirectory "$Tag-$pass-report"
            if (Test-Path -LiteralPath $reportDirectory)
            {
                Remove-Item -LiteralPath $reportDirectory -Recurse -Force
            }

            $arguments = [string[]](@('format', $pass, $config.Solution, '--verify-no-changes', '--no-restore', '--report', $reportDirectory, '--include') + $files)
            $logPath = Join-Path $logDirectory "$Tag-$pass.log"
            $process = Invoke-IpeProcess -FilePath 'dotnet' -ArgumentList $arguments -WorkingDirectory $root -TimeoutSeconds $config.Timeouts.FormatSeconds -LogPath $logPath -Environment @{ DOTNET_CLI_UI_LANGUAGE = 'en-US' }
            $verdict = 'pass'
            $remaining = @()
            if ($process.TimedOut)
            {
                $verdict = "FAIL (timed out after $($config.Timeouts.FormatSeconds) s)"
            }
            elseif (Select-String -LiteralPath "$logPath.stderr" -SimpleMatch 'Required references did not load' -Quiet -ErrorAction Stop)
            {
                $verdict = "FAIL (required references did not load; see $logPath.stderr)"
            }
            elseif ($process.ExitCode -ne 0)
            {
                $reportFile = Join-Path $reportDirectory 'format-report.json'
                $parsed = $null
                if (Test-Path -LiteralPath $reportFile -PathType Leaf)
                {
                    try
                    {
                        $parsed = @(Get-Content -LiteralPath $reportFile -Raw | ConvertFrom-Json)
                    }
                    catch
                    {
                        # An unparsable report with a non-zero exit is a failure, handled below.
                        $parsed = $null
                    }
                }

                $total = if ($parsed) { @($parsed | ForEach-Object { @($_.FileChanges) }).Count } else { 0 }
                if (-not $parsed -or $total -eq 0)
                {
                    $verdict = "FAIL (exit $($process.ExitCode), no usable report; see $logPath)"
                }
                else
                {
                    $remaining = Select-IpeFormatChanges -Report $parsed -Exclusions $config.FormatExclusions
                    $verdict = if ($remaining.Count -eq 0) { "pass ($total change(s), all excluded by FormatExclusions)" } else { "FAIL ($($remaining.Count) change(s))" }
                }
            }

            if ($verdict.StartsWith('FAIL'))
            {
                $failed = $true
            }

            $report.Add("format ${pass}: $verdict")
            foreach ($change in $remaining)
            {
                $report.Add("  $($change.FilePath):$($change.Line) $($change.DiagnosticId) $($change.Description)")
            }

            $passes.Add([pscustomobject]@{ Pass = $pass; ExitCode = $process.ExitCode; Verdict = $verdict; LogPath = $logPath; Changes = $remaining })
        }
    }
    finally
    {
        if ($mapping.Created)
        {
            [void](Use-Drive -Worktree $tree -Drive $mapping.Drive -Unmap -ConfigPath $config.ConfigPath)
        }
    }

    $report.Add($(if ($failed) { 'format: FAIL' } else { 'format: pass' }))
    return [pscustomobject]@{ ExitCode = if ($failed) { 1 } else { 0 }; Files = [string[]]$files; Passes = $passes.ToArray(); Report = $report.ToArray() }
}

function Compare-Warnings
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$BuildLog,
        [string]$RepoRoot,
        [int]$TimeoutSeconds = 300,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    Assert-IpeAbsolutePath -Path $BuildLog -Name 'BuildLog'
    $tree = Get-IpeNormalPath $Worktree
    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    $script = Join-IpeTreePath -Root $tree -Relative $config.Warnings.Script
    if (-not (Test-Path -LiteralPath $script -PathType Leaf))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.WarningsScriptMissing' -Message "warnings script not found: $script" -Category ObjectNotFound)
    }

    if (-not $RepoRoot)
    {
        $letter = Get-IpeDriveForTree -Worktree $tree -TimeoutSeconds $config.Timeouts.SubstSeconds
        $RepoRoot = if ($letter) { "${letter}:\" } else { $tree }
    }

    $baseline = Join-IpeTreePath -Root $tree -Relative $config.Warnings.Baseline
    $pwsh = (Get-Process -Id $PID).Path
    $arguments = [string[]]@('-NoProfile', '-File', $script, '-BuildLog', $BuildLog, '-Baseline', $baseline, '-RepoRoot', $RepoRoot)
    $process = Invoke-IpeProcess -FilePath $pwsh -ArgumentList $arguments -WorkingDirectory $tree -TimeoutSeconds $TimeoutSeconds
    $report = [System.Collections.Generic.List[string]]::new()
    foreach ($line in (Split-IpeLines $process.StdOut))
    {
        $report.Add($line)
    }

    foreach ($line in (Split-IpeLines $process.StdErr))
    {
        $report.Add($line)
    }

    $passed = -not $process.TimedOut -and $process.ExitCode -eq 0
    $report.Add($(if ($passed) { 'warnings: pass' } elseif ($process.TimedOut) { "warnings: FAIL (timed out after $TimeoutSeconds s)" } else { "warnings: FAIL (exit $($process.ExitCode))" }))
    return [pscustomobject]@{
        ExitCode = if ($passed) { 0 } else { 1 }
        ScriptExitCode = $process.ExitCode
        Script = $script
        Report = $report.ToArray()
    }
}

function Remove-LeakedTestDatabases
{
    [CmdletBinding()]
    param(
        [switch]$List,
        [switch]$Drop,
        [string]$Worktree,
        [string]$ConfigPath
    )

    if ($List -and $Drop)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message 'pass -List or -Drop, not both' -Category InvalidArgument)
    }

    $config = Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath
    $app = Get-IpeCleanupAppPath
    $arguments = [System.Collections.Generic.List[string]]@('run', '--file', $app, '--', '--env', $config.Sql.EnvVar, '--server', $config.Sql.Server, '--pattern', $config.Sql.LeakedDatabasePattern)
    if ($Drop)
    {
        $arguments.Add('--drop')
    }

    # Run from the tree so its global.json picks the SDK; the app file itself sits outside any repo.
    $workingDirectory = if ($Worktree) { $Worktree } else { [System.IO.Path]::GetDirectoryName($app) }
    $timeout = $config.Timeouts.CleanupSeconds
    $useSqlArguments = @{ ConfigPath = $config.ConfigPath }
    if ($Worktree)
    {
        $useSqlArguments.Worktree = $Worktree
    }

    $process = Use-Sql @useSqlArguments -ScriptBlock {
        Invoke-IpeProcess -FilePath 'dotnet' -ArgumentList $arguments.ToArray() -WorkingDirectory $workingDirectory -TimeoutSeconds $timeout
    }

    $leaked = [System.Collections.Generic.List[string]]::new()
    $dropped = [System.Collections.Generic.List[string]]::new()
    $count = $null
    $report = [System.Collections.Generic.List[string]]::new()
    foreach ($line in (Split-IpeLines $process.StdOut))
    {
        if ($line -match '^leaked (.+)$')
        {
            $leaked.Add($Matches[1])
            $report.Add($line)
        }
        elseif ($line -match '^dropped (.+)$')
        {
            $dropped.Add($Matches[1])
            $report.Add($line)
        }
        elseif ($line -match '^count=(\d+)$')
        {
            $count = [int]$Matches[1]
        }
        elseif ($line.StartsWith('refusing:', [System.StringComparison]::Ordinal))
        {
            $report.Add($line)
        }
    }

    $ok = -not $process.TimedOut -and $process.ExitCode -eq 0 -and $null -ne $count
    if ($ok)
    {
        $action = if ($Drop) { "dropped $($dropped.Count)" } else { 'listed only' }
        $report.Add("leaked databases: $count ($action)")
    }
    else
    {
        foreach ($line in (Split-IpeLines $process.StdErr))
        {
            $report.Add($line)
        }

        $why = if ($process.TimedOut) { "timed out after $timeout s" } else { "exit $($process.ExitCode)" }
        $report.Add("leaked databases: FAIL ($why)")
    }

    return [pscustomobject]@{
        ExitCode = if ($ok) { 0 } else { 1 }
        Leaked = $leaked.ToArray()
        Dropped = $dropped.ToArray()
        Report = $report.ToArray()
    }
}

# Runners (test runs, full check, mutations) -------------------------------------------------------------------------

$script:NamePattern = '^[A-Za-z0-9][A-Za-z0-9._-]*$'
$script:MutationStatuses = @('active', 'control', 'stale')
$script:VerdictLinePattern = '^- Verified \d{4}-\d{2}-\d{2} at .+: .+; restored\.\s*$'
$script:MutationRecordKeys = @('id', 'status', 'staleReason', 'project', 'script', 'filter', 'file', 'find', 'replace', 'expectedMatches', 'occurrence', 'edits')
$script:MutationEditKeys = @('file', 'find', 'replace', 'expectedMatches', 'occurrence')
$script:MutationJournalName = 'mutation-journal.json'
# A verdict line as -AppendVerdicts writes it. A record that only gained such lines has not changed.
$script:VerdictLinePattern = '^- Verified \d{4}-\d{2}-\d{2} at .+: .+; restored\.\s*$'

function Assert-IpeName
{
    # Tags, ids and feature slugs end up in file names, so they are restricted to a safe character set.
    param([AllowEmptyString()][string]$Value, [Parameter(Mandatory)][string]$Name)

    if ($Value -notmatch $script:NamePattern)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-$Name '$Value' must match $($script:NamePattern)" -Category InvalidArgument)
    }
}

function Get-IpeLogDirectory
{
    param([Parameter(Mandatory)][string]$Tree, [Parameter(Mandatory)][hashtable]$Config)

    $directory = Join-IpeTreePath -Root $Tree -Relative $Config.LogDir
    [void][System.IO.Directory]::CreateDirectory($directory)
    return $directory
}

function Get-IpeTestProjectConfig
{
    param([Parameter(Mandatory)][hashtable]$Config, [Parameter(Mandatory)][string]$Name)

    foreach ($project in $Config.TestProjects)
    {
        if ([string]::Equals($project.Name, $Name, [System.StringComparison]::OrdinalIgnoreCase))
        {
            return $project
        }
    }

    $names = ($Config.TestProjects | ForEach-Object { $_.Name }) -join ', '
    throw (New-IpeErrorRecord -ErrorId 'Ipe.UnknownProject' -Message "unknown test project '$Name'; configured: $names" -Category ObjectNotFound)
}

function New-IpeTestFilter
{
    # TUnit tree-node filters take (A|B) alternation but no character classes; xUnit takes VSTest filter syntax.
    param([Parameter(Mandatory)][ValidateSet('xunit', 'tunit')][string]$Kind, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Classes)

    $names = @($Classes | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    if ($names.Count -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-Classes needs at least one class name' -Category InvalidArgument)
    }

    $pattern = if ($Kind -eq 'tunit') { '^[A-Za-z_][A-Za-z0-9_]*$' } else { '^[A-Za-z_][A-Za-z0-9_.]*$' }
    foreach ($name in $names)
    {
        if ($name -notmatch $pattern)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "class name '$name' is not valid in a $Kind filter" -Category InvalidArgument)
        }
    }

    if ($Kind -eq 'tunit')
    {
        if ($names.Count -eq 1)
        {
            return "/*/*/$($names[0])/*"
        }

        return "/*/*/($($names -join '|'))/*"
    }

    return (($names | ForEach-Object { "FullyQualifiedName~$_" }) -join '|')
}

function Resolve-IpeTestFilter
{
    param([Parameter(Mandatory)][string]$Kind, [string[]]$Classes = @(), [string]$Filter)

    if ($Filter -and $Classes.Count -gt 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message 'pass -Classes or -Filter, not both' -Category InvalidArgument)
    }

    if ($Filter)
    {
        return $Filter
    }

    if ($Classes.Count -gt 0)
    {
        return New-IpeTestFilter -Kind $Kind -Classes $Classes
    }

    return $null
}

function Join-IpeTestFilter
{
    # A project's Filter narrows every run of that project, so it is ANDed with the command or record filter rather
    # than replaced by it. Filter is VSTest syntax; Import-IpeConfig rejects it outside Toolchain.TestMode vstest.
    param([Parameter(Mandatory)][hashtable]$Project, [string]$Filter)

    $projectFilter = if ($Project.ContainsKey('Filter')) { $Project.Filter } else { $null }
    if ($projectFilter -and $Filter)
    {
        return "($projectFilter)&($Filter)"
    }

    if ($projectFilter)
    {
        return $projectFilter
    }

    if ($Filter)
    {
        return $Filter
    }

    return $null
}

function Get-IpeFilterExclusionNote
{
    param([Parameter(Mandatory)][hashtable]$Project)

    if (-not $Project.ContainsKey('Filter'))
    {
        return $null
    }

    return "project '$($Project.Name)' Filter '$($Project.Filter)' may have excluded the requested tests"
}

function Test-IpeFilterMatchedNothing
{
    # VSTest prints this line and exits 0 without a test summary when a filter matches nothing. Only projects with a
    # Filter read it, so runs of other projects keep their existing verdicts.
    param([Parameter(Mandatory)][hashtable]$Project, [Parameter(Mandatory)][object]$Run)

    if (-not $Project.ContainsKey('Filter') -or $Run.TimedOut -or $Run.ExitCode -ne 0 -or $Run.Summary.Found)
    {
        return $false
    }

    if (-not $Run.LogPath -or -not (Test-Path -LiteralPath $Run.LogPath -PathType Leaf))
    {
        return $false
    }

    $text = [System.IO.File]::ReadAllText($Run.LogPath)
    return $text.Contains('No test matches the given testcase filter', [System.StringComparison]::Ordinal)
}

function Get-IpeHead
{
    param([Parameter(Mandatory)][string]$Worktree, [switch]$Short)

    $arguments = if ($Short) { @('rev-parse', '--short', 'HEAD') } else { @('rev-parse', 'HEAD') }
    return (Invoke-Git -Worktree $Worktree -Arguments $arguments).Lines[0].Trim()
}

function Get-IpeDirtyPaths
{
    # Changed, staged and untracked paths (repo-relative, '/'), without the tree's own log directory. UnstagedOnly
    # leaves out changes that are only staged (a merge waiting for its commit), keeping working-tree and untracked ones.
    # NoOptionalLocks stops git status from refreshing the index's stat cache, for callers that must not touch the tree.
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][hashtable]$Config, [string[]]$Pathspec = @(), [switch]$UnstagedOnly, [switch]$NoOptionalLocks)

    $arguments = [System.Collections.Generic.List[string]]@('status', '--porcelain=v1', '-z', '--untracked-files=all', '--no-renames')
    if ($Pathspec.Count -gt 0)
    {
        $arguments.Add('--')
        $arguments.AddRange([string[]]@($Pathspec | ForEach-Object { $_.Replace('\', '/') }))
    }

    $environment = if ($NoOptionalLocks) { @{ GIT_OPTIONAL_LOCKS = '0' } } else { $null }
    $result = Invoke-Git -Worktree $Worktree -Arguments $arguments.ToArray() -Environment $environment
    $logPrefix = $Config.LogDir.Replace('\', '/').TrimEnd('/') + '/'
    $paths = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in (Split-IpeNul $result.StdOut))
    {
        if ($entry.Length -gt 3 -and -not ($UnstagedOnly -and $entry[1] -eq ' '))
        {
            $path = $entry.Substring(3)
            if (-not $path.StartsWith($logPrefix, [System.StringComparison]::OrdinalIgnoreCase))
            {
                $paths.Add($path)
            }
        }
    }

    return , $paths.ToArray()
}

function Invoke-IpeSqlScope
{
    # Runs SqlBody inside Use-Sql when SqlNeeded, else directly. The parameter names are unusual on purpose: the body
    # reads its caller's variables through PowerShell's dynamic scoping, and these must not shadow them.
    param([Parameter(Mandatory)][bool]$SqlNeeded, [Parameter(Mandatory)][hashtable]$SqlConfig, [Parameter(Mandatory)][string]$SqlTree, [Parameter(Mandatory)][scriptblock]$SqlBody)

    if (-not $SqlNeeded)
    {
        return & $SqlBody
    }

    return Use-Sql -Worktree $SqlTree -ConfigPath $SqlConfig.ConfigPath -ScriptBlock $SqlBody
}

function Get-IpeProjectVerdict
{
    # Pass/fail of one test run: timeouts, crashes, failures and zero tests fail; AllowEmpty accepts zero tests (TUnit
    # exit 8); skipped tests fail a project that needs SQL unless AllowSkip. For a project with a Filter, VSTest's
    # no-match line also counts as zero tests, and the reason names the Filter.
    param(
        [Parameter(Mandatory)][hashtable]$Project,
        [Parameter(Mandatory)][object]$Run,
        [bool]$AllowEmpty,
        [bool]$AllowSkip
    )

    $summary = $Run.Summary
    $zero = $summary.ZeroTests -or ($summary.Found -and $summary.Total -eq 0) -or (Test-IpeFilterMatchedNothing -Project $Project -Run $Run)
    $reason = $null
    if ($Run.TimedOut)
    {
        $reason = 'timed out'
    }
    elseif ($zero -and $AllowEmpty -and ($Run.ExitCode -eq 0 -or ($Project.Kind -eq 'tunit' -and $Run.ExitCode -eq 8)))
    {
        return [pscustomobject]@{ Passed = $true; Reason = 'zero tests (AllowEmpty)' }
    }
    elseif ($summary.Failed -gt 0)
    {
        $reason = "$($summary.Failed) failed"
    }
    elseif ($zero)
    {
        $note = Get-IpeFilterExclusionNote -Project $Project
        $reason = if ($note) { "zero tests ran; $note" } else { 'zero tests ran' }
    }
    elseif (-not $summary.Found)
    {
        $reason = "no test summary in the log (exit $($Run.ExitCode))"
    }
    elseif ($Run.ExitCode -ne 0)
    {
        $reason = "exit $($Run.ExitCode)"
    }
    elseif ($Project.NeedsSql -and $summary.Skipped -gt 0 -and -not $AllowSkip)
    {
        $reason = "$($summary.Skipped) skipped in a project that needs SQL"
    }

    if ($reason)
    {
        return [pscustomobject]@{ Passed = $false; Reason = $reason }
    }

    return [pscustomobject]@{ Passed = $true; Reason = 'pass' }
}

function Format-IpeRunCounts
{
    param([Parameter(Mandatory)][object]$Run)

    $summary = $Run.Summary
    return "total $($summary.Total), passed $($summary.Succeeded), failed $($summary.Failed), skipped $($summary.Skipped), exit $($Run.ExitCode)"
}

function Read-IpeTrx
{
    param([Parameter(Mandatory)][string]$Path)

    $settings = [System.Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $reader = [System.Xml.XmlReader]::Create($Path, $settings)
    $document = [System.Xml.XmlDocument]::new()
    try
    {
        $document.Load($reader)
    }
    finally
    {
        $reader.Dispose()
    }

    return $document
}

function Get-IpeTrxResults
{
    param([Parameter(Mandatory)][string]$Path)

    $document = Read-IpeTrx $Path
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($node in $document.GetElementsByTagName('UnitTestResult'))
    {
        $duration = [System.TimeSpan]::Zero
        [void][System.TimeSpan]::TryParse($node.GetAttribute('duration'), [System.Globalization.CultureInfo]::InvariantCulture, [ref]$duration)
        $results.Add([pscustomobject]@{ Name = $node.GetAttribute('testName'); Outcome = $node.GetAttribute('outcome'); Duration = $duration })
    }

    return , $results.ToArray()
}

# Front matter: a YAML subset. Scalars (plain, 'single', "double"), integers, | and |- block literals (with an
# optional indentation indicator, |2-, for text that starts with spaces) and one level of a sequence of mappings.
# Anything else throws Ipe.FrontMatterInvalid naming the line.

function New-IpeFrontMatterError
{
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][int]$Number, [Parameter(Mandatory)][string]$Problem)

    return New-IpeErrorRecord -ErrorId 'Ipe.FrontMatterInvalid' -Message "$($State.Path): front matter line ${Number}: $Problem" -Category InvalidData
}

function Test-IpeYamlSkippable
{
    param([AllowEmptyString()][string]$Line)

    return ([string]::IsNullOrWhiteSpace($Line) -or $Line.TrimStart().StartsWith('#'))
}

function Get-IpeYamlIndent
{
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][int]$Index)

    $line = $State.Lines[$Index]
    $count = 0
    while ($count -lt $line.Length -and $line[$count] -eq [char]' ')
    {
        $count++
    }

    if ($count -lt $line.Length -and $line[$count] -eq [char]"`t")
    {
        throw (New-IpeFrontMatterError -State $State -Number ($Index + 1) -Problem 'tabs are not allowed in indentation')
    }

    return $count
}

function Read-IpeYamlMapping
{
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][int]$Indent, [switch]$AllowSequence)

    $map = [ordered]@{}
    while ($State.Index -lt $State.End)
    {
        $line = $State.Lines[$State.Index]
        if (Test-IpeYamlSkippable $line)
        {
            $State.Index++
            continue
        }

        $number = $State.Index + 1
        $lineIndent = Get-IpeYamlIndent -State $State -Index $State.Index
        if ($lineIndent -lt $Indent)
        {
            break
        }

        if ($lineIndent -gt $Indent)
        {
            throw (New-IpeFrontMatterError -State $State -Number $number -Problem 'unexpected indentation')
        }

        $content = $line.Substring($lineIndent)
        if ($content -notmatch '^([A-Za-z_][A-Za-z0-9_]*):(?: (.*))?$')
        {
            throw (New-IpeFrontMatterError -State $State -Number $number -Problem "expected 'key: value', found '$content'")
        }

        $key = $Matches[1]
        $raw = if ($null -ne $Matches[2]) { $Matches[2].Trim() } else { '' }
        if ($map.Contains($key))
        {
            throw (New-IpeFrontMatterError -State $State -Number $number -Problem "duplicate key '$key'")
        }

        $State.Index++
        $map[$key] = Read-IpeYamlValue -State $State -Raw $raw -Indent $Indent -Number $number -AllowSequence:$AllowSequence
    }

    return $map
}

function Read-IpeYamlValue
{
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Raw,
        [Parameter(Mandatory)][int]$Indent,
        [Parameter(Mandatory)][int]$Number,
        [switch]$AllowSequence
    )

    if ($Raw -eq '')
    {
        $next = $State.Index
        while ($next -lt $State.End -and (Test-IpeYamlSkippable $State.Lines[$next]))
        {
            $next++
        }

        if ($next -lt $State.End)
        {
            $nextIndent = Get-IpeYamlIndent -State $State -Index $next
            $nextContent = $State.Lines[$next].Substring($nextIndent)
            if ($nextIndent -gt $Indent -and ($nextContent -eq '-' -or $nextContent.StartsWith('- ')))
            {
                if (-not $AllowSequence)
                {
                    throw (New-IpeFrontMatterError -State $State -Number ($next + 1) -Problem 'nested sequences are not supported')
                }

                $State.Index = $next
                return , (Read-IpeYamlSequence -State $State -Indent $nextIndent)
            }
        }

        return ''
    }

    if ($Raw -match '^\|(?<i>[1-9])?(?<c>-)?$' -or $Raw -match '^\|(?<c>-)(?<i>[1-9])$')
    {
        $explicit = if ($Matches['i']) { [int]$Matches['i'] } else { 0 }
        return Read-IpeYamlBlock -State $State -Indent $Indent -Explicit $explicit -Strip ([bool]$Matches['c'])
    }

    if ($Raw.StartsWith("'"))
    {
        $inner = if ($Raw.Length -ge 2 -and $Raw.EndsWith("'")) { $Raw.Substring(1, $Raw.Length - 2) } else { $null }
        if ($null -eq $inner -or $inner.Replace("''", '').Contains("'"))
        {
            throw (New-IpeFrontMatterError -State $State -Number $Number -Problem 'unterminated or malformed single-quoted value')
        }

        return $inner.Replace("''", "'")
    }

    if ($Raw.StartsWith('"'))
    {
        return ConvertFrom-IpeYamlDoubleQuoted -State $State -Raw $Raw -Number $Number
    }

    if ($Raw -match '^-?[0-9]+$')
    {
        # Not $number: PowerShell names are case-insensitive, so that would overwrite the $Number line parameter.
        $parsedInteger = 0
        if (-not [int]::TryParse($Raw, [System.Globalization.NumberStyles]::AllowLeadingSign, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedInteger))
        {
            throw (New-IpeFrontMatterError -State $State -Number $Number -Problem "integer out of range: $Raw")
        }

        return $parsedInteger
    }

    if ($Raw[0] -in @('[', ']', '{', '}', '>', '|', '&', '*', '!', '%', '@', '`', '#') -or $Raw.StartsWith('- ') -or $Raw.Contains(': ') -or $Raw.Contains(' #'))
    {
        throw (New-IpeFrontMatterError -State $State -Number $Number -Problem "unsupported value '$Raw' (quote it, or use a |- block)")
    }

    return $Raw
}

function ConvertFrom-IpeYamlDoubleQuoted
{
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][string]$Raw, [Parameter(Mandatory)][int]$Number)

    if ($Raw.Length -lt 2 -or -not $Raw.EndsWith('"'))
    {
        throw (New-IpeFrontMatterError -State $State -Number $Number -Problem 'unterminated double-quoted value')
    }

    $inner = $Raw.Substring(1, $Raw.Length - 2)
    $builder = [System.Text.StringBuilder]::new()
    for ($i = 0; $i -lt $inner.Length; $i++)
    {
        $c = $inner[$i]
        if ($c -eq [char]'"')
        {
            throw (New-IpeFrontMatterError -State $State -Number $Number -Problem 'unescaped " inside a double-quoted value')
        }

        if ($c -ne [char]'\')
        {
            [void]$builder.Append($c)
            continue
        }

        $i++
        if ($i -ge $inner.Length)
        {
            throw (New-IpeFrontMatterError -State $State -Number $Number -Problem 'unfinished escape at the end of a double-quoted value')
        }

        $escaped = switch -CaseSensitive ([string]$inner[$i])
        {
            '\' { '\' }
            '"' { '"' }
            '/' { '/' }
            'n' { "`n" }
            'r' { "`r" }
            't' { "`t" }
            default { $null }
        }

        if ($null -eq $escaped)
        {
            throw (New-IpeFrontMatterError -State $State -Number $Number -Problem "unsupported escape '\$($inner[$i])'")
        }

        [void]$builder.Append($escaped)
    }

    return $builder.ToString()
}

function Read-IpeYamlBlock
{
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][int]$Indent, [int]$Explicit, [bool]$Strip)

    $blockIndent = if ($Explicit -gt 0) { $Indent + $Explicit } else { -1 }
    $collected = [System.Collections.Generic.List[string]]::new()
    while ($State.Index -lt $State.End)
    {
        $line = $State.Lines[$State.Index]
        if ([string]::IsNullOrWhiteSpace($line))
        {
            $collected.Add($(if ($blockIndent -ge 0 -and $line.Length -gt $blockIndent) { $line.Substring($blockIndent) } else { '' }))
            $State.Index++
            continue
        }

        $lineIndent = Get-IpeYamlIndent -State $State -Index $State.Index
        if ($blockIndent -lt 0)
        {
            if ($lineIndent -le $Indent)
            {
                break
            }

            $blockIndent = $lineIndent
        }

        if ($lineIndent -lt $blockIndent)
        {
            if ($lineIndent -gt $Indent)
            {
                throw (New-IpeFrontMatterError -State $State -Number ($State.Index + 1) -Problem 'block line indented less than the block')
            }

            break
        }

        $collected.Add($line.Substring($blockIndent))
        $State.Index++
    }

    while ($collected.Count -gt 0 -and $collected[$collected.Count - 1] -eq '')
    {
        $collected.RemoveAt($collected.Count - 1)
    }

    $text = $collected -join "`n"
    if (-not $Strip -and $text -ne '')
    {
        $text += "`n"
    }

    return $text
}

function Read-IpeYamlSequence
{
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][int]$Indent)

    $items = [System.Collections.Generic.List[object]]::new()
    while ($State.Index -lt $State.End)
    {
        $line = $State.Lines[$State.Index]
        if (Test-IpeYamlSkippable $line)
        {
            $State.Index++
            continue
        }

        $number = $State.Index + 1
        $lineIndent = Get-IpeYamlIndent -State $State -Index $State.Index
        if ($lineIndent -lt $Indent)
        {
            break
        }

        if ($lineIndent -gt $Indent)
        {
            throw (New-IpeFrontMatterError -State $State -Number $number -Problem 'unexpected indentation')
        }

        if ($line.Substring($lineIndent) -notmatch '^-( +)(\S.*)$')
        {
            throw (New-IpeFrontMatterError -State $State -Number $number -Problem "expected a '- key: value' sequence item")
        }

        # The item's first key is read as if the '-' were a space, so the item is a mapping at that column.
        $itemIndent = $Indent + 1 + $Matches[1].Length
        $State.Lines[$State.Index] = (' ' * $itemIndent) + $Matches[2]
        $items.Add((Read-IpeYamlMapping -State $State -Indent $itemIndent))
    }

    return , $items.ToArray()
}

function ConvertFrom-IpeFrontMatter
{
    # Parses the front matter at the top of Text (between a first '---' line and the next '---' line). Returns
    # {Data (ordered dictionary), BodyLine (1-based line after the closing '---')}.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [string]$Path = 'text')

    $lines = $Text.Replace("`r`n", "`n").Split("`n")
    if ($lines[0].TrimEnd() -ne '---')
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.FrontMatterMissing' -Message "${Path}: no front matter (line 1 must be '---')" -Category InvalidData)
    }

    $end = -1
    for ($i = 1; $i -lt $lines.Count; $i++)
    {
        if ($lines[$i].TrimEnd() -eq '---')
        {
            $end = $i
            break
        }
    }

    if ($end -lt 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.FrontMatterInvalid' -Message "${Path}: front matter opened on line 1 is never closed with '---'" -Category InvalidData)
    }

    $state = @{ Lines = $lines; End = $end; Path = $Path; Index = 1 }
    $data = Read-IpeYamlMapping -State $state -Indent 0 -AllowSequence
    return [pscustomobject]@{ Data = $data; BodyLine = $end + 2 }
}

# Mutation records ---------------------------------------------------------------------------------------------------

function New-IpeRecordError
{
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Problem)

    return New-IpeErrorRecord -ErrorId 'Ipe.RecordInvalid' -Message "${Path}: $Problem" -Category InvalidData
}

function ConvertTo-IpeMutationEdit
{
    # Stale skips the check that the edited file exists (a stale record's file may be gone; Merge-Ticket also passes it
    # to report a missing file as a failed record and not as an error).
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Data, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Tree, [bool]$Stale, [string]$Where = '')

    foreach ($key in $Data.Keys)
    {
        if ($key -notin $script:MutationEditKeys)
        {
            throw (New-IpeRecordError -Path $Path -Problem "unknown edit key '$key'$Where")
        }
    }

    $file = $Data['file']
    if ($file -isnot [string] -or $file -eq '' -or $file -match '^(?:[a-z]:|[\\/])' -or @($file -split '[\\/]') -contains '..')
    {
        throw (New-IpeRecordError -Path $Path -Problem "'file'$Where must be a path relative to the tree root, without '..'")
    }

    $find = $Data['find']
    if ($find -isnot [string] -or $find -eq '')
    {
        throw (New-IpeRecordError -Path $Path -Problem "'find'$Where must be a non-empty string (use a |- block)")
    }

    $replace = if ($Data.Contains('replace')) { $Data['replace'] } else { $null }
    if ($replace -isnot [string])
    {
        throw (New-IpeRecordError -Path $Path -Problem "'replace'$Where must be a string (use '' to delete the find text)")
    }

    $expected = $Data['expectedMatches']
    if ($expected -isnot [int] -or $expected -lt 1)
    {
        throw (New-IpeRecordError -Path $Path -Problem "'expectedMatches'$Where must be an integer of at least 1")
    }

    $occurrence = $null
    if ($Data.Contains('occurrence'))
    {
        $occurrence = $Data['occurrence']
        if ($occurrence -isnot [int] -or $occurrence -lt 1 -or $occurrence -gt $expected)
        {
            throw (New-IpeRecordError -Path $Path -Problem "'occurrence'$Where must be an integer from 1 to expectedMatches ($expected)")
        }
    }

    $full = Join-IpeTreePath -Root $Tree -Relative $file
    if (-not $Stale -and -not (Test-Path -LiteralPath $full -PathType Leaf))
    {
        throw (New-IpeRecordError -Path $Path -Problem "file$Where not found: $file")
    }

    return [pscustomobject]@{ File = $file.Replace('\', '/'); Path = $full; Find = $find; Replace = $replace; ExpectedMatches = $expected; Occurrence = $occurrence }
}

function ConvertTo-IpeMutationRecord
{
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Data, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Tree, [Parameter(Mandatory)][hashtable]$Config, [switch]$AllowMissingFiles)

    foreach ($key in $Data.Keys)
    {
        if ($key -notin $script:MutationRecordKeys)
        {
            throw (New-IpeRecordError -Path $Path -Problem "unknown key '$key'")
        }
    }

    $id = $Data['id']
    if ($id -isnot [string] -or $id -notmatch $script:NamePattern)
    {
        throw (New-IpeRecordError -Path $Path -Problem "'id' must be a string matching $($script:NamePattern)")
    }

    $status = $Data['status']
    if ($status -notin $script:MutationStatuses)
    {
        throw (New-IpeRecordError -Path $Path -Problem "'status' must be one of $($script:MutationStatuses -join ', ')")
    }

    $staleReason = $null
    if ($status -eq 'stale')
    {
        $staleReason = $Data['staleReason']
        if ($staleReason -isnot [string] -or $staleReason -eq '')
        {
            throw (New-IpeRecordError -Path $Path -Problem "a stale record needs 'staleReason'")
        }
    }

    if ($Data.Contains('project') -and $Data.Contains('script'))
    {
        throw (New-IpeRecordError -Path $Path -Problem "use either 'project' or 'script', not both")
    }

    $project = $null
    $scriptPath = $null
    if ($Data.Contains('script'))
    {
        # A script record runs a repo script (for example a browser test wrapper) instead of a configured test project.
        $scriptName = $Data['script']
        if ($scriptName -isnot [string] -or $scriptName -eq '' -or -not $scriptName.EndsWith('.ps1', [System.StringComparison]::OrdinalIgnoreCase) -or
            $scriptName -match '^(?:[a-z]:|[\\/])' -or @($scriptName -split '[\\/]' | Where-Object { $_ -eq '.' -or $_ -eq '..' }).Count -gt 0)
        {
            throw (New-IpeRecordError -Path $Path -Problem "'script' must be a .ps1 path relative to the tree root, without '.' or '..' segments")
        }

        $scriptPath = Join-IpeTreePath -Root $Tree -Relative $scriptName
        if ($status -ne 'stale' -and -not (Test-Path -LiteralPath $scriptPath -PathType Leaf))
        {
            throw (New-IpeRecordError -Path $Path -Problem "script not found: $scriptName")
        }

        $projectName = $scriptName.Replace('\', '/')
    }
    else
    {
        $projectName = $Data['project']
        if (-not $Data.Contains('project'))
        {
            throw (New-IpeRecordError -Path $Path -Problem "'project' must name a configured test project, or 'script' a repo-relative .ps1")
        }

        if ($projectName -isnot [string] -or $projectName -eq '')
        {
            throw (New-IpeRecordError -Path $Path -Problem "'project' must name a configured test project")
        }

        try
        {
            $project = Get-IpeTestProjectConfig -Config $Config -Name $projectName
        }
        catch
        {
            throw (New-IpeRecordError -Path $Path -Problem $_.Exception.Message)
        }

        $projectName = $project.Name
    }

    $filter = if ($Data.Contains('filter')) { $Data['filter'] } else { $null }
    if ($null -ne $filter -and ($filter -isnot [string] -or $filter -eq ''))
    {
        throw (New-IpeRecordError -Path $Path -Problem "'filter' must be a non-empty string")
    }

    $stale = $status -eq 'stale'
    $skipFileCheck = $stale -or $AllowMissingFiles
    $edits = [System.Collections.Generic.List[object]]::new()
    if ($Data.Contains('edits'))
    {
        foreach ($key in @('file', 'find', 'replace', 'expectedMatches', 'occurrence'))
        {
            if ($Data.Contains($key))
            {
                throw (New-IpeRecordError -Path $Path -Problem "use either 'edits' or top-level '$key', not both")
            }
        }

        $items = @($Data['edits'])
        if ($items.Count -eq 0 -or @($items | Where-Object { $_ -isnot [System.Collections.IDictionary] }).Count -gt 0)
        {
            throw (New-IpeRecordError -Path $Path -Problem "'edits' must be a sequence of mappings")
        }

        for ($i = 0; $i -lt $items.Count; $i++)
        {
            $edits.Add((ConvertTo-IpeMutationEdit -Data $items[$i] -Path $Path -Tree $Tree -Stale $skipFileCheck -Where " (edit $($i + 1))"))
        }
    }
    else
    {
        $single = [ordered]@{}
        foreach ($key in $script:MutationEditKeys)
        {
            if ($Data.Contains($key))
            {
                $single[$key] = $Data[$key]
            }
        }

        $edits.Add((ConvertTo-IpeMutationEdit -Data $single -Path $Path -Tree $Tree -Stale $skipFileCheck))
    }

    return [pscustomobject]@{
        Id = $id
        Status = $status
        StaleReason = $staleReason
        Project = $project
        ProjectName = $projectName
        Script = $scriptPath
        Filter = $filter
        Edits = $edits.ToArray()
        RecordPath = $Path
        Expected = if ($status -eq 'control') { 'survived' } elseif ($stale) { 'stale' } else { 'red' }
    }
}

function Read-IpeMutationRecords
{
    param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string]$Tree, [Parameter(Mandatory)][hashtable]$Config, [switch]$AllowMissingFiles)

    if (-not (Test-Path -LiteralPath $Directory -PathType Container))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.SpecDirMissing' -Message "mutation record directory not found: $Directory" -Category ObjectNotFound)
    }

    $files = @(Get-ChildItem -LiteralPath $Directory -Filter '*.md' -File | Sort-Object Name)
    if ($files.Count -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.RecordInvalid' -Message "no *.md mutation records in $Directory" -Category ObjectNotFound)
    }

    $records = [System.Collections.Generic.List[object]]::new()
    $ids = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($file in $files)
    {
        $info = Read-IpeText -Path $file.FullName
        $parsed = ConvertFrom-IpeFrontMatter -Text $info.Text -Path $file.FullName
        $record = ConvertTo-IpeMutationRecord -Data $parsed.Data -Path $file.FullName -Tree $Tree -Config $Config -AllowMissingFiles:$AllowMissingFiles
        if (-not $ids.Add($record.Id))
        {
            throw (New-IpeRecordError -Path $file.FullName -Problem "duplicate id '$($record.Id)'")
        }

        $records.Add($record)
    }

    return , $records.ToArray()
}

function Select-IpeMutationRecords
{
    param([Parameter(Mandatory)][object[]]$Records, [string[]]$Only = @())

    if ($Only.Count -eq 0)
    {
        return , $Records
    }

    $wanted = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($id in $Only)
    {
        if (@($Records | Where-Object { $_.Id -ieq $id }).Count -eq 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.UnknownMutation' -Message "unknown mutation id '$id'; known: $(($Records | ForEach-Object { $_.Id }) -join ', ')" -Category ObjectNotFound)
        }

        [void]$wanted.Add($id)
    }

    return , [object[]]@($Records | Where-Object { $wanted.Contains($_.Id) })
}

function Get-IpeMatchCount
{
    # Counts ordinal, non-overlapping matches the way Edit-File does (Find normalised to the file's newline).
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Find)

    $info = Read-IpeText -Path $Path
    $needle = ConvertTo-IpeNewline -Text $Find -Newline $info.Newline
    $count = 0
    $index = 0
    while (($index = $info.Text.IndexOf($needle, $index, [System.StringComparison]::Ordinal)) -ge 0)
    {
        $count++
        $index += $needle.Length
    }

    return $count
}

function Write-IpeMutationJournal
{
    # Original bytes of every file a mutation edits, written before the first edit so an interrupted run can be
    # restored by the next one.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][System.Collections.IDictionary]$Originals)

    $files = @(foreach ($key in $Originals.Keys)
        {
            [ordered]@{ path = $key; bytes = [System.Convert]::ToBase64String([byte[]]$Originals[$key]) }
        })
    $journal = [ordered]@{
        id = $Id
        written = [System.DateTimeOffset]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
        files = $files
    }
    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
    $temporary = "$Path.tmp"
    [System.IO.File]::WriteAllText($temporary, ($journal | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temporary -Destination $Path -Force
}

function Restore-IpeOriginals
{
    param([Parameter(Mandatory)][string]$Tree, [Parameter(Mandatory)][System.Collections.IDictionary]$Originals)

    foreach ($key in $Originals.Keys)
    {
        $full = Join-IpeTreePath -Root $Tree -Relative $key
        $bytes = [byte[]]$Originals[$key]
        [System.IO.File]::WriteAllBytes($full, $bytes)
        $back = [System.IO.File]::ReadAllBytes($full)
        if (-not [System.Linq.Enumerable]::SequenceEqual($bytes, $back))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.RestoreFailed' -Message "restoring $full did not reproduce the original bytes; the journal is kept" -Category WriteError -Target $full)
        }
    }
}

function Restore-IpeMutationJournal
{
    # Restores and deletes a journal left by an interrupted run. Returns $null when there is none.
    param([Parameter(Mandatory)][string]$Tree, [Parameter(Mandatory)][string]$JournalPath)

    if (-not (Test-Path -LiteralPath $JournalPath -PathType Leaf))
    {
        return $null
    }

    $journal = Get-Content -LiteralPath $JournalPath -Raw | ConvertFrom-Json
    $originals = [ordered]@{}
    foreach ($file in @($journal.files))
    {
        $originals[[string]$file.path] = [System.Convert]::FromBase64String([string]$file.bytes)
    }

    Restore-IpeOriginals -Tree $Tree -Originals $originals
    Remove-Item -LiteralPath $JournalPath -Force
    return [pscustomobject]@{ Id = [string]$journal.id; Files = [string[]]@($originals.Keys) }
}

function Add-IpeVerdictLine
{
    # Appends one line at the end of a record, in the record's newline style and BOM.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Line)

    $info = Read-IpeText -Path $Path
    $text = $info.Text.TrimEnd([char[]]@("`r", "`n"))
    Write-IpeText -Path $Path -Text ($text + $info.Newline + $Line + $info.Newline) -HasBom $info.HasBom
}

function Test-IpeMutationRecords
{
    # -ValidateOnly: every selected record's edits must match exactly expectedMatches times in the current code. The
    # report names only the edits that fail, then one count line; ListAll gives the older form with one line per edit
    # and per stale record. Merge-Ticket runs the same check on a merged tree.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Records,
        [Parameter(Mandatory)][int]$Parsed,
        [Parameter(Mandatory)][string]$Directory,
        [switch]$ListAll
    )

    $all = [System.Collections.Generic.List[string]]::new()
    $failLines = [System.Collections.Generic.List[string]]::new()
    $failedIds = [System.Collections.Generic.List[string]]::new()
    $failures = @{}
    $checked = 0
    $mismatched = 0
    $validated = 0
    $staleCount = 0
    foreach ($record in $Records)
    {
        if ($record.Status -eq 'stale')
        {
            $staleCount++
            $all.Add("stale $($record.Id): $($record.StaleReason)")
            continue
        }

        $validated++
        $index = 0
        foreach ($edit in $record.Edits)
        {
            $index++
            $checked++
            $label = if ($record.Edits.Count -gt 1) { "$($record.Id) edit $index" } else { $record.Id }
            if (-not (Test-Path -LiteralPath $edit.Path -PathType Leaf))
            {
                $line = "FAIL ${label}: $($edit.File) not found"
            }
            else
            {
                $count = Get-IpeMatchCount -Path $edit.Path -Find $edit.Find
                if ($count -eq $edit.ExpectedMatches)
                {
                    $all.Add("ok   ${label}: $($edit.File) matches $count (expected $($edit.ExpectedMatches))")
                    continue
                }

                $line = "FAIL ${label}: $($edit.File) matches $count, expected $($edit.ExpectedMatches)"
            }

            $mismatched++
            $all.Add($line)
            $failLines.Add($line)
            if (-not $failedIds.Contains($record.Id))
            {
                $failedIds.Add($record.Id)
                $failures[$record.Id] = [System.Collections.Generic.List[string]]::new()
            }
            $failures[$record.Id].Add($line)
        }
    }

    $countLine = "validated $checked edit(s) in $validated record(s): $($failedIds.Count) failed, $staleCount stale"
    $report = [System.Collections.Generic.List[string]]::new()
    if ($ListAll)
    {
        $counts = foreach ($status in $script:MutationStatuses) { "$(@($Records | Where-Object { $_.Status -eq $status }).Count) $status" }
        $report.Add("records: $Parsed parsed in $Directory, $($Records.Count) selected ($($counts -join ', '))")
        $report.AddRange($all)
        $report.Add("edits: $checked checked, $($checked - $mismatched) match expectedMatches, $mismatched do not")
        $report.Add($(if ($mismatched -eq 0) { 'validate: pass' } else { 'validate: FAIL' }))
    }
    else
    {
        $report.AddRange($failLines)
        $report.Add($countLine)
    }

    return [pscustomobject]@{
        ExitCode = if ($mismatched -eq 0) { 0 } else { 1 }; Records = $Records; Checked = $checked; Mismatched = $mismatched
        FailedIds = $failedIds.ToArray(); Failures = $failures; FailLines = $failLines.ToArray(); CountLine = $countLine; Report = $report.ToArray()
    }
}

function Get-IpeMutationInventory
{
    param($Tree, $Config)

    $template = $Config.MutationSpecDir.Replace('\','/').TrimEnd('/')
    if (!$template.Contains('{feature}')) { throw 'Mutation comparison requires a {feature} directory template' }
    $pattern = '^' + [regex]::Escape($template).Replace([regex]::Escape('{feature}'), '([^/]+)') + '/[^/]+\.md$'
    $paths = Split-IpeNul (Invoke-Git $Tree @('ls-files','-z','--cached')).StdOut
    $features = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($path in $paths)
    {
        if ($path -match $pattern) { [void]$features.Add($Matches[1]) }
    }

    $inventory = [ordered]@{}
    foreach ($slug in $features)
    {
        Assert-IpeName $slug Feature
        $dir = Join-IpeTreePath $Tree $template.Replace('{feature}', $slug)
        # A missing target is a per-edit failure, not a reason to stop reading the feature.
        $records = Read-IpeMutationRecords -Directory $dir -Tree $Tree -Config $Config -AllowMissingFiles
        $check = Test-IpeMutationRecords -Records $records -Parsed $records.Count -Directory $dir
        foreach ($record in $records)
        {
            $key = "${slug}:$($record.Id)"
            $inventory.Add($key, [pscustomobject]@{
                Feature = $slug; Record = $record; Failure = $check.Failures[$record.Id] -join '; '
            })
        }
    }
    return $inventory
}

function Compare-MutationBaseline
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Integration,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}\z')][string]$Base,
        [Parameter(Mandatory)][string[]]$Feature,
        [string[]]$Required = @(),
        [string]$ConfigPath
    )

    foreach ($slug in $Feature) { Assert-IpeName $slug Feature }
    Assert-IpeAbsolutePath $Worktree Worktree
    Assert-IpeAbsolutePath $Integration Integration
    $config = Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath
    $head = Get-IpeHead $Worktree
    $checkPins = {
        if ((Get-IpeHead $Integration) -cne $Base -or (Get-IpeHead $Worktree) -cne $head) { throw 'Mutation comparison pin mismatch' }
        foreach ($tree in $Integration, $Worktree)
        {
            $journal = Join-Path (Join-IpeTreePath $tree $config.LogDir) $script:MutationJournalName
            if (Test-Path -LiteralPath $journal) { throw 'Restore the interrupted mutation before comparison' }
            if ((Get-IpeDirtyPaths -Worktree $tree -Config $config -NoOptionalLocks).Count) { throw 'Mutation comparison requires clean checkouts' }
        }
    }
    & $checkPins
    $null = Invoke-Git $Worktree @('merge-base','--is-ancestor',$Base,$head)
    $before = Get-IpeMutationInventory $Integration $config
    $after = Get-IpeMutationInventory $Worktree $config
    foreach ($key in $Required)
    {
        if (!$after.Contains($key) -or $after[$key].Record.Status -eq 'stale') { throw "Missing or stale required mutation: $key" }
    }
    $report = [System.Collections.Generic.List[string]]::new()
    $report.Add("mutation applicability: $Base ($($before.Count) records) -> $head ($($after.Count) records)")
    $historical = [System.Collections.Generic.List[string]]::new()
    $blocking = [System.Collections.Generic.List[string]]::new()
    foreach ($key in $before.Keys)
    {
        if (!$after.Contains($key))
        {
            $blocking.Add($key)
            $report.Add("BLOCK $key removed; retain the record with its retirement reason")
        }
        elseif ($after[$key].Record.Status -eq 'stale')
        {
            if ($before[$key].Record.Status -ne 'stale') { $report.Add("retired $key (review staleReason)") }
        }
        elseif ($before[$key].Failure -and !$after[$key].Failure) { $report.Add("restored $key") }
    }
    # Reuse the execution selector's hunk rules. Editing an unrelated function in the same file is not enough.
    $targets = @($after.Values | Where-Object Failure | ForEach-Object { $_.Record.Edits.File } | Sort-Object -Unique)
    if ($targets.Count) { $changes = Get-IpeDiffHunks -Worktree $Worktree -From $Base -Pathspec $targets }
    $blobs = @{}
    foreach ($key in $after.Keys)
    {
        $item = $after[$key]
        if (!$item.Failure) { continue }
        $record = $item.Record
        if ($item.Feature -notin $Feature -and $key -notin $Required -and $before.Contains($key) -and
            $before[$key].Failure -ceq $item.Failure -and
            [IO.Path]::GetFileName($before[$key].Record.RecordPath) -ceq [IO.Path]::GetFileName($record.RecordPath) -and
            (Get-FileHash -LiteralPath $before[$key].Record.RecordPath).Hash -ceq (Get-FileHash -LiteralPath $record.RecordPath).Hash -and
            !(Get-IpeAffectedReason -Record $record -Tree $Worktree -Files $changes -Blobs $blobs))
        {
            $historical.Add($key)
            $report.Add("HISTORICAL $key $($item.Failure)")
        }
        else
        {
            $blocking.Add($key)
            $report.Add("BLOCK $key $($item.Failure)")
        }
    }
    & $checkPins
    $report.Add("$($blocking.Count) blocking; $($historical.Count) historical failures (not passes); no mutations executed")
    return [pscustomobject]@{ ExitCode = [int]($blocking.Count -gt 0); Historical = $historical.ToArray()
        Blocking = $blocking.ToArray(); Report = $report.ToArray() }
}

function Get-IpeDiffHunks
{
    # The hunks of `git diff -U0 <From> HEAD`, by path relative to Worktree ('/' form). Each entry has Path, Added (the
    # file is new), Deleted and Hunks; a hunk has NewStart and NewCount (its line range at HEAD) and the Removed and
    # Added line texts. Pathspec entries are literal paths relative to Worktree.
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$From, [string[]]$Pathspec = @())

    $arguments = [System.Collections.Generic.List[string]]@(
        '--literal-pathspecs', '-c', 'core.quotepath=false', 'diff', '-U0', '--no-color', '--no-ext-diff', '--no-textconv', '--no-renames', '--relative', '--src-prefix=a/', '--dst-prefix=b/', $From, 'HEAD')
    if ($Pathspec.Count -gt 0)
    {
        $arguments.Add('--')
        $arguments.AddRange([string[]]@($Pathspec | ForEach-Object { $_.Replace('\', '/') }))
    }

    $files = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $current = $null
    $hunk = $null
    $oldPath = $null
    $oldLeft = 0
    $newLeft = 0
    $pathOf = {
        param([string]$Text)
        $name = $Text.TrimEnd("`t")
        if ($name -eq '/dev/null')
        {
            return $null
        }

        return $name.Trim('"').Substring(2)
    }
    foreach ($line in (Split-IpeLines (Invoke-Git -Worktree $Worktree -Arguments $arguments.ToArray()).StdOut))
    {
        # Inside a hunk the counts in its header say how many '-' and '+' lines follow, so a removed line that itself
        # starts with '-- ' is not taken for a file header.
        if ($oldLeft -gt 0 -and $line.StartsWith('-', [System.StringComparison]::Ordinal))
        {
            $hunk.Removed.Add($line.Substring(1))
            $oldLeft--
        }
        elseif ($newLeft -gt 0 -and $line.StartsWith('+', [System.StringComparison]::Ordinal))
        {
            $hunk.Added.Add($line.Substring(1))
            $newLeft--
        }
        elseif ($line.StartsWith('diff --git ', [System.StringComparison]::Ordinal))
        {
            $current = $null
            $oldPath = $null
            $oldLeft = 0
            $newLeft = 0
        }
        elseif ($line.StartsWith('--- ', [System.StringComparison]::Ordinal))
        {
            $oldPath = & $pathOf $line.Substring(4)
        }
        elseif ($line.StartsWith('+++ ', [System.StringComparison]::Ordinal))
        {
            $newPath = & $pathOf $line.Substring(4)
            $path = if ($null -ne $newPath) { $newPath } else { $oldPath }
            if ($null -ne $path)
            {
                $current = [pscustomobject]@{ Path = $path; Added = ($null -eq $oldPath); Deleted = ($null -eq $newPath); Hunks = [System.Collections.Generic.List[object]]::new() }
                $files[$path] = $current
            }
        }
        elseif ($null -ne $current -and $line -match '^@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@')
        {
            $oldLeft = if ($Matches.ContainsKey(1)) { [int]$Matches[1] } else { 1 }
            $newLeft = if ($Matches.ContainsKey(3)) { [int]$Matches[3] } else { 1 }
            $hunk = [pscustomobject]@{
                NewStart = [int]$Matches[2]; NewCount = $newLeft
                Removed = [System.Collections.Generic.List[string]]::new(); Added = [System.Collections.Generic.List[string]]::new()
            }
            $current.Hunks.Add($hunk)
        }
    }

    return $files
}

function Get-IpeAffectedReason
{
    # Why a change (Files, from Get-IpeDiffHunks) affects Record, or $null when it does not: (a) an edit's find text, as it
    # stands at HEAD, lies in an added or rewritten hunk of its file, or a hunk of that file removed a line equal to a
    # line of its find or of its replace (leading and trailing blanks apart); (b) the record's own file was added or
    # changed, verdict lines apart.
    param(
        [Parameter(Mandatory)][object]$Record,
        [Parameter(Mandatory)][string]$Tree,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.Dictionary[string, object]]$Files,
        [Parameter(Mandatory)][AllowEmptyCollection()][hashtable]$Blobs
    )

    if ($Record.Status -ne 'stale')
    {
        foreach ($edit in $Record.Edits)
        {
            $entry = $null
            if (-not $Files.TryGetValue($edit.File, [ref]$entry))
            {
                continue
            }

            if ($entry.Added)
            {
                return "$($edit.File) was added since the ref"
            }

            if (-not $Blobs.ContainsKey($edit.File))
            {
                $bytes = (Invoke-Git -Worktree $Tree -Arguments @('cat-file', 'blob', "HEAD:./$($edit.File)") -Bytes).Bytes
                $Blobs[$edit.File] = ConvertFrom-IpeBytes -Bytes ([byte[]]$bytes) -Path $edit.File
            }

            $info = $Blobs[$edit.File]
            $needle = ConvertTo-IpeNewline -Text $edit.Find -Newline $info.Newline
            $span = $needle.Length - $needle.Replace("`n", '').Length
            $index = 0
            while (($index = $info.Text.IndexOf($needle, $index, [System.StringComparison]::Ordinal)) -ge 0)
            {
                $before = $info.Text.Substring(0, $index)
                $first = 1 + $before.Length - $before.Replace("`n", '').Length
                foreach ($hunk in $entry.Hunks)
                {
                    if ($hunk.NewCount -gt 0 -and $first -le $hunk.NewStart + $hunk.NewCount - 1 -and $first + $span -ge $hunk.NewStart)
                    {
                        return "find at line $first of $($edit.File) is inside a hunk changed since the ref (+$($hunk.NewStart),$($hunk.NewCount))"
                    }
                }

                $index += $needle.Length
            }

            foreach ($side in @('Find', 'Replace'))
            {
                $wanted = [string[]]@(Split-IpeLines $edit.$side | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
                foreach ($hunk in $entry.Hunks)
                {
                    foreach ($removed in $hunk.Removed)
                    {
                        if ($wanted -ccontains $removed.Trim())
                        {
                            return "a hunk of $($edit.File) removed a line equal to its $($side.ToLowerInvariant()): $($removed.Trim())"
                        }
                    }
                }
            }
        }
    }

    $recordPath = ConvertTo-IpeRepoPath -Roots @($Tree) -Path $Record.RecordPath
    $entry = $null
    if ($null -ne $recordPath -and $Files.TryGetValue($recordPath, [ref]$entry))
    {
        if ($entry.Added)
        {
            return 'its record file was added since the ref'
        }

        foreach ($hunk in $entry.Hunks)
        {
            foreach ($line in @($hunk.Removed) + @($hunk.Added))
            {
                if ($line.Trim() -ne '' -and $line -notmatch $script:VerdictLinePattern)
                {
                    return 'its record file changed since the ref'
                }
            }
        }
    }

    return $null
}

function Select-IpeAffectedRecords
{
    # -AffectedSince: the records of Records that the change <Since>..HEAD affects, with one report line for each.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Records,
        [Parameter(Mandatory)][string]$Tree,
        [Parameter(Mandatory)][string]$Since,
        [Parameter(Mandatory)][string]$Directory
    )

    $sha = (Invoke-Git -Worktree $Tree -Arguments @('rev-parse', '--verify', "$Since^{commit}")).Lines[0].Trim()
    $short = Get-IpeShortSha -Worktree $Tree -Revision $sha
    $pathspec = [System.Collections.Generic.List[string]]::new()
    foreach ($record in $Records)
    {
        if ($record.Status -eq 'stale')
        {
            continue
        }

        foreach ($edit in $record.Edits)
        {
            if (-not $pathspec.Contains($edit.File))
            {
                $pathspec.Add($edit.File)
            }
        }
    }

    $directoryPath = ConvertTo-IpeRepoPath -Roots @($Tree) -Path $Directory
    if ($null -ne $directoryPath)
    {
        $pathspec.Add($directoryPath)
    }

    $selected = [System.Collections.Generic.List[object]]::new()
    $reasons = [System.Collections.Generic.List[string]]::new()
    if ($pathspec.Count -gt 0)
    {
        $files = Get-IpeDiffHunks -Worktree $Tree -From $sha -Pathspec $pathspec.ToArray()
        $blobs = @{}
        foreach ($record in $Records)
        {
            $reason = Get-IpeAffectedReason -Record $record -Tree $Tree -Files $files -Blobs $blobs
            if ($reason)
            {
                $selected.Add($record)
                $reasons.Add("  $($record.Id): $reason")
            }
        }
    }

    $report = [System.Collections.Generic.List[string]]::new()
    $report.Add("affected since $Since ($short): $($selected.Count) of $($Records.Count) record(s) selected, $($Records.Count - $selected.Count) skipped")
    $report.AddRange($reasons)
    if ($null -eq $directoryPath)
    {
        $report.Add("  note: $Directory is outside $Tree, so changes to the record files themselves are not looked at")
    }

    return [pscustomobject]@{ Records = $selected.ToArray(); Sha = $sha; Report = $report.ToArray() }
}

function Invoke-IpeMutation
{
    # One mutation: journal, apply, build, test, then restore and prove the bytes are back in finally.
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][object]$Record)

    $cfg = $State.Config
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $originals = [ordered]@{}
    foreach ($edit in $Record.Edits)
    {
        if (-not $originals.Contains($edit.File))
        {
            $originals[$edit.File] = [System.IO.File]::ReadAllBytes($edit.Path)
        }
    }

    $verdict = $null
    $detail = ''
    $failed = 0
    $total = 0
    $logPath = $null
    Write-IpeMutationJournal -Path $State.JournalPath -Id $Record.Id -Originals $originals
    try
    {
        try
        {
            foreach ($edit in $Record.Edits)
            {
                $editArguments = @{ Path = $edit.Path; Find = $edit.Find; Replace = $edit.Replace; ExpectCount = $edit.ExpectedMatches }
                if ($edit.Occurrence)
                {
                    $editArguments.Occurrence = $edit.Occurrence
                }

                [void](Edit-File @editArguments)
            }
        }
        catch
        {
            if ((Get-IpeErrorId $_) -ne 'Ipe.MatchCount')
            {
                throw
            }

            $verdict = 'apply-failed'
            $detail = $_.Exception.Message
        }

        if (-not $verdict -and $Record.Script)
        {
            # A script record has no build step: the script builds whatever it needs and its exit code is the verdict.
            $logPath = Join-Path $State.LogDirectory "$($State.Tag)-$($Record.Id)-script.log"
            $scriptArguments = [System.Collections.Generic.List[string]]::new()
            $scriptArguments.AddRange([string[]]@('-NoProfile', '-File', $Record.Script))
            if ($Record.Filter)
            {
                $scriptArguments.AddRange([string[]]@('-Filter', $Record.Filter))
            }

            $process = Invoke-IpeProcess -FilePath (Get-Process -Id $PID).Path -ArgumentList $scriptArguments.ToArray() -WorkingDirectory $State.Root -TimeoutSeconds $State.HangSeconds
            [System.IO.File]::WriteAllText($logPath, "$($process.StdOut)$($process.StdErr)")
            if ($process.TimedOut)
            {
                $verdict = 'hang-killed'
                $detail = "no result within $($State.HangSeconds) s"
                if ($State.Drive)
                {
                    $stopped = Stop-TestHosts -Drive $State.Drive
                    $detail += "; killed $($stopped.Killed) leftover process(es)"
                }
            }
            elseif ($process.ExitCode -eq 0)
            {
                $verdict = 'survived'
            }
            else
            {
                $verdict = 'red'
                $detail = "exit $($process.ExitCode)"
            }
        }

        if (-not $verdict)
        {
            $buildLog = Join-Path $State.LogDirectory "$($State.Tag)-$($Record.Id)-build.log"
            [void]$State.Built.Add($Record.ProjectName)
            $build = Invoke-IpeBuild -Root $State.Root -Target $Record.Project.Path -LogPath $buildLog -TimeoutSeconds $cfg.Timeouts.BuildSeconds -Config $cfg
            if ($build.TimedOut -or $build.ExitCode -ne 0)
            {
                $verdict = 'build-failed'
                $why = if ($build.TimedOut) { 'timed out' } else { "exit $($build.ExitCode), $($build.Summary.Errors) error(s)" }
                $detail = "$why; log $buildLog"
                $logPath = $buildLog
            }
        }

        if (-not $verdict)
        {
            $logPath = Join-Path $State.LogDirectory "$($State.Tag)-$($Record.Id)-test.log"
            $testArguments = @{
                Root = $State.Root; Project = $Record.Project; Config = $cfg; LogPath = $logPath; NoBuild = $true
                TimeoutSeconds = $State.HangSeconds + 60; InnerTimeout = "$($State.HangSeconds)s"
            }
            $testFilter = Join-IpeTestFilter -Project $Record.Project -Filter $Record.Filter
            if ($testFilter)
            {
                $testArguments.Filter = $testFilter
            }

            $run = Invoke-IpeTestProject @testArguments
            $summary = $run.Summary
            $failed = $summary.Failed
            $total = $summary.Total
            if ($run.TimedOut)
            {
                $verdict = 'hang-killed'
                $detail = "no result within $($State.HangSeconds + 60) s"
                if ($State.Drive)
                {
                    $stopped = Stop-TestHosts -Drive $State.Drive
                    $detail += "; killed $($stopped.Killed) leftover process(es)"
                }
            }
            elseif ($summary.Failed -gt 0)
            {
                $verdict = 'red'
            }
            elseif ($summary.ZeroTests -or ($summary.Found -and $summary.Total -eq 0) -or (Test-IpeFilterMatchedNothing -Project $Record.Project -Run $run))
            {
                $verdict = 'no-tests'
                $note = Get-IpeFilterExclusionNote -Project $Record.Project
                if ($note)
                {
                    $detail = $note
                }
            }
            elseif ($run.ExitCode -eq 0 -and $summary.Found)
            {
                $verdict = 'survived'
            }
            else
            {
                $verdict = 'error'
                $detail = "exit $($run.ExitCode) without failed tests in the log"
            }
        }
    }
    catch
    {
        $verdict = 'error'
        $detail = $_.Exception.Message
    }
    finally
    {
        Restore-IpeOriginals -Tree $State.Tree -Originals $originals
        Remove-Item -LiteralPath $State.JournalPath -Force -ErrorAction SilentlyContinue
    }

    return [pscustomobject]@{
        Id = $Record.Id
        Project = $Record.ProjectName
        Filter = $Record.Filter
        Verdict = $verdict
        Expected = $Record.Expected
        AsExpected = ($verdict -eq $Record.Expected)
        Failed = $failed
        Total = $total
        ElapsedSeconds = [math]::Round($watch.Elapsed.TotalSeconds, 1)
        Detail = $detail
        LogPath = $logPath
    }
}







function Invoke-IpeMutationLoop
{
    param([Parameter(Mandatory)][hashtable]$State)

    $cfg = $State.Config
    foreach ($record in $State.Records)
    {
        if ($record.Status -eq 'stale')
        {
            $State.Results.Add([pscustomobject]@{
                    Id = $record.Id; Project = $record.ProjectName; Filter = $record.Filter; Verdict = 'stale'; Expected = 'stale'; AsExpected = $true
                    Failed = 0; Total = 0; ElapsedSeconds = 0; Detail = $record.StaleReason; LogPath = $null
                })
            continue
        }

        $result = Invoke-IpeMutation -State $State -Record $record
        $State.Results.Add($result)
        if ($State.AppendVerdicts)
        {
            $filterText = if ($record.Filter) { $record.Filter } else { 'none' }
            $date = [System.DateTime]::Now.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
            $line = "- Verified $date at $($State.VerdictAt): $($result.Verdict), $($result.Failed) failed of $($result.Total) ($($record.ProjectName), filter $filterText); restored."
            Add-IpeVerdictLine -Path $record.RecordPath -Line $line
        }
    }

    $State.Remnants = Get-IpeDirtyPaths -Worktree $State.Tree -Config $cfg -Pathspec $cfg.SourcePaths -UnstagedOnly:$State.UnstagedOnly
    if ($State.FinalRebuild)
    {
        foreach ($name in ($State.Built | Sort-Object))
        {
            $project = Get-IpeTestProjectConfig -Config $cfg -Name $name
            $log = Join-Path $State.LogDirectory "$($State.Tag)-final-$name.log"
            $build = Invoke-IpeBuild -Root $State.Root -Target $project.Path -LogPath $log -TimeoutSeconds $cfg.Timeouts.BuildSeconds -Config $cfg
            $State.Rebuilds.Add([pscustomobject]@{ Project = $name; Passed = (-not $build.TimedOut -and $build.ExitCode -eq 0); LogPath = $log })
        }
    }

    if ($State.SqlUsed)
    {
        try
        {
            $State.Leaked = Remove-LeakedTestDatabases -List -Worktree $State.Tree -ConfigPath $cfg.ConfigPath
        }
        catch
        {
            $State.LeakedError = $_.Exception.Message
        }
    }
}

function Invoke-IpeExtraCheck
{
    # Runs one configured ExtraChecks script as `pwsh -File <script> -Base <sha> -RepoRoot <root>`, followed by any
    # ExtraArguments; it passes only on exit 0.
    param([Parameter(Mandatory)][hashtable]$Check, [Parameter(Mandatory)][string]$Tree, [Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$BaseSha, [string[]]$ExtraArguments = @())

    $script = Join-IpeTreePath -Root $Tree -Relative $Check.Script
    $result = [ordered]@{
        Name = $Check.Name; Script = $script; TimeoutSeconds = $Check.TimeoutSeconds; Missing = $false
        ExitCode = $null; TimedOut = $false; Lines = [string[]]@(); Passed = $false
    }
    if (-not (Test-Path -LiteralPath $script -PathType Leaf))
    {
        $result.Missing = $true
        return [pscustomobject]$result
    }

    $pwsh = (Get-Process -Id $PID).Path
    $arguments = [string[]](@('-NoProfile', '-File', $script, '-Base', $BaseSha, '-RepoRoot', $Root) + @($ExtraArguments))
    $process = Invoke-IpeProcess -FilePath $pwsh -ArgumentList $arguments -WorkingDirectory $Tree -TimeoutSeconds $Check.TimeoutSeconds
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($line in @(Split-IpeLines $process.StdOut) + @(Split-IpeLines $process.StdErr))
    {
        $lines.Add($line)
    }

    $result.ExitCode = $process.ExitCode
    $result.TimedOut = $process.TimedOut
    $result.Lines = $lines.ToArray()
    $result.Passed = -not $process.TimedOut -and $process.ExitCode -eq 0
    return [pscustomobject]$result
}

function Invoke-IpeFullCheckSteps
{
    param([Parameter(Mandatory)][hashtable]$State)

    $cfg = $State.Config
    $consoleLog = Join-Path $State.LogDirectory "$($State.Tag)-build.console.log"
    $fileLog = Join-Path $State.LogDirectory "$($State.Tag)-build.log"
    foreach ($stale in @($consoleLog, $fileLog))
    {
        Remove-Item -LiteralPath $stale -Force -ErrorAction SilentlyContinue
    }

    $build = Invoke-IpeBuild -Root $State.Root -Target $cfg.Solution -LogPath $consoleLog -TimeoutSeconds $cfg.Timeouts.BuildSeconds -Config $cfg -NoIncremental -FileLogPath $fileLog
    $State.Build = $build
    if ($build.TimedOut -or $build.ExitCode -ne 0)
    {
        $State.Failures.Add('build')
        return
    }

    if (-not $cfg.Warnings.Enabled)
    {
        $State.WarningsVerdict = 'warnings: skipped (disabled by configuration)'
        $State.WarningsDetail = [string[]]@()
    }
    else
    {
        try
        {
            $warnings = Compare-Warnings -Worktree $State.Tree -BuildLog $fileLog -RepoRoot $State.Root -ConfigPath $cfg.ConfigPath
            $State.WarningsVerdict = $warnings.Report[-1]
            $State.WarningsDetail = [string[]]@($warnings.Report | Select-Object -SkipLast 1)
            if ($warnings.ExitCode -ne 0)
            {
                $State.Failures.Add('warnings')
            }
        }
        catch
        {
            if ((Get-IpeErrorId $_) -ne 'Ipe.WarningsScriptMissing')
            {
                throw
            }

            $State.WarningsVerdict = "warnings: FAIL (script missing: $(Join-IpeTreePath -Root $State.Tree -Relative $cfg.Warnings.Script))"
            $State.Failures.Add('warnings')
        }
    }

    foreach ($project in $cfg.TestProjects)
    {
        $log = Join-Path $State.LogDirectory "$($State.Tag)-$($project.Name).log"
        $testArguments = @{ Root = $State.Root; Project = $project; Config = $cfg; LogPath = $log; NoBuild = $true }
        $projectFilter = Join-IpeTestFilter -Project $project
        if ($projectFilter)
        {
            $testArguments.Filter = $projectFilter
        }

        $run = Invoke-IpeTestProject @testArguments
        $verdict = Get-IpeProjectVerdict -Project $project -Run $run -AllowEmpty $project.AllowEmpty
        $State.Projects[$project.Name] = [pscustomobject]@{ Run = $run; Verdict = $verdict }
        if (-not $verdict.Passed)
        {
            $State.Failures.Add("project $($project.Name)")
        }
    }

    $formatArguments = @{ Worktree = $State.Tree; Base = $State.Base; Tag = $State.Tag; ConfigPath = $cfg.ConfigPath }
    if ($State.Drive)
    {
        $formatArguments.Drive = $State.Drive
    }

    $State.Format = Invoke-Format @formatArguments
    if ($State.Format.ExitCode -ne 0)
    {
        $State.Failures.Add('format')
    }

    $State.LineEndings = Test-LineEndings -Worktree $State.Tree -Base $State.Base -ConfigPath $cfg.ConfigPath
    if ($State.LineEndings.ExitCode -ne 0)
    {
        $State.Failures.Add('line endings')
    }

    foreach ($check in @($cfg.ExtraChecks))
    {
        $result = Invoke-IpeExtraCheck -Check $check -Tree $State.Tree -Root $State.Root -BaseSha $State.BaseSha
        $State.ExtraChecks.Add($result)
        if (-not $result.Passed)
        {
            $State.Failures.Add("extra check $($check.Name)")
        }
    }

    if ($State.SqlUsed)
    {
        try
        {
            $State.Leaked = Remove-LeakedTestDatabases -List -Worktree $State.Tree -ConfigPath $cfg.ConfigPath
        }
        catch
        {
            $State.LeakedError = $_.Exception.Message
        }
    }
}

function Get-IpeExtraCheckVerdict
{
    # The verdict text for one Invoke-IpeExtraCheck result, or 'not run' when there is none.
    param([AllowNull()][object]$Entry)

    if ($null -eq $Entry)
    {
        return 'not run'
    }

    if ($Entry.Missing)
    {
        return "FAIL (script missing: $($Entry.Script))"
    }

    if ($Entry.TimedOut)
    {
        return "FAIL (timed out after $($Entry.TimeoutSeconds) s)"
    }

    if ($Entry.ExitCode -ne 0)
    {
        return "FAIL (exit $($Entry.ExitCode))"
    }

    return 'pass'
}

function Get-IpeFullCheckSummary
{
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][bool]$Passed)

    $cfg = $State.Config
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("full check: $($State.Tag)")
    $lines.Add("head: $($State.Head)")
    $lines.Add("tree: $($State.Tree)")
    $lines.Add("base: $($State.Base) ($($State.BaseSha))")
    $lines.Add("root: $($State.Root)")
    $dirtyText = if ($State.DirtyPaths.Count -eq 0) { 'none' } else { $State.DirtyPaths -join ', ' }
    $lines.Add("dirty paths: $dirtyText")
    $build = $State.Build
    if ($null -eq $build)
    {
        $lines.Add('build (non-incremental): not run')
    }
    else
    {
        $buildVerdict = if ($build.TimedOut) { 'FAIL (timed out)' } elseif ($build.ExitCode -ne 0) { "FAIL (exit $($build.ExitCode))" } else { 'pass' }
        $lines.Add("build (non-incremental): $buildVerdict, $($build.Summary.Errors) error(s), $($build.Summary.Warnings) warning(s), $($build.ElapsedSeconds) s; log $($build.LogPath)")
    }

    $lines.Add($(if ($State.WarningsVerdict) { $State.WarningsVerdict } else { 'warnings: not run' }))
    foreach ($line in $State.WarningsDetail)
    {
        $lines.Add("  $line")
    }

    foreach ($project in $cfg.TestProjects)
    {
        if (-not $State.Projects.Contains($project.Name))
        {
            $lines.Add("project $($project.Name) ($($project.Kind)): not run")
            continue
        }

        $entry = $State.Projects[$project.Name]
        $summary = $entry.Run.Summary
        $verdict = if ($entry.Verdict.Passed) { $entry.Verdict.Reason } else { "FAIL ($($entry.Verdict.Reason))" }
        $lines.Add("project $($project.Name) ($($project.Kind)): passed $($summary.Succeeded), failed $($summary.Failed), skipped $($summary.Skipped), total $($summary.Total), exit $($entry.Run.ExitCode), $($entry.Run.ElapsedSeconds) s - $verdict")
        if ($project.ContainsKey('Filter'))
        {
            $lines.Add("  filter: $($project.Filter)")
        }

        foreach ($name in $summary.FailedNames)
        {
            $lines.Add("  failed: $name")
        }
    }

    $lines.Add($(if ($State.Format) { $State.Format.Report[-1] } else { 'format: not run' }))
    if ($State.Format)
    {
        foreach ($line in @($State.Format.Report | Where-Object { $_ -like 'format *: FAIL*' -or $_ -like '  *' }))
        {
            $lines.Add("  $($line.Trim())")
        }
    }

    $lines.Add($(if ($State.LineEndings) { $State.LineEndings.Report[-1] } else { 'line endings: not run' }))
    if ($State.LineEndings)
    {
        foreach ($line in @($State.LineEndings.Report | Where-Object { $_.StartsWith('FAIL ') }))
        {
            $lines.Add("  $line")
        }
    }

    foreach ($check in @($cfg.ExtraChecks))
    {
        $entry = @($State.ExtraChecks | Where-Object { $_.Name -eq $check.Name }) | Select-Object -First 1
        $verdict = Get-IpeExtraCheckVerdict -Entry $entry
        $lines.Add("extra check $($check.Name): $verdict")
        if ($null -ne $entry)
        {
            foreach ($line in $entry.Lines)
            {
                $lines.Add("  $line")
            }
        }
    }

    if ($State.LeakedError)
    {
        $lines.Add("leaked databases: not listed ($($State.LeakedError))")
    }
    elseif ($State.Leaked)
    {
        $lines.Add($State.Leaked.Report[-1])
        foreach ($name in $State.Leaked.Leaked)
        {
            $lines.Add("  leaked $name")
        }
    }
    else
    {
        $lines.Add('leaked databases: not listed (no project needs SQL)')
    }

    $overall = if ($Passed) { 'overall: pass' } else { "overall: FAIL ($($State.Failures -join ', '))" }
    $lines.Add($overall)
    return , $lines.ToArray()
}

function Get-IpeFirstFailure
{
    # Returns the first failed test and a bounded, de-indented message from a TUnit or xUnit log.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Kind, [int]$MaxLines = 20)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf))
    {
        return $null
    }

    $header = if ($Kind -eq 'xunit') { '^\s+Failed (\S+) \[' } else { '^failed (.+) \(([^()]*)\)\s*$' }
    $lines = Split-IpeLines ([regex]::Replace([System.IO.File]::ReadAllText($Path), $script:AnsiPattern, ''))
    for ($i = 0; $i -lt $lines.Count; $i++)
    {
        if ($lines[$i] -notmatch $header)
        {
            continue
        }

        $name = $Matches[1]
        $body = [System.Collections.Generic.List[string]]::new()
        for ($j = $i + 1; $j -lt $lines.Count -and (($lines[$j] -eq '') -or $lines[$j] -match '^\s') -and $lines[$j] -notmatch $header; $j++)
        {
            $body.Add($lines[$j].TrimEnd())
        }

        while ($body.Count -gt 0 -and $body[$body.Count - 1] -eq '')
        {
            $body.RemoveAt($body.Count - 1)
        }

        $indent = [int]::MaxValue
        foreach ($line in $body)
        {
            if ($line -ne '')
            {
                $indent = [math]::Min($indent, $line.Length - $line.TrimStart().Length)
            }
        }

        $shown = [string[]]@($body | Select-Object -First $MaxLines | ForEach-Object { if ($_ -eq '') { '' } else { $_.Substring($indent) } })
        return [pscustomobject]@{ Name = $name; Lines = $shown; More = [math]::Max(0, $body.Count - $MaxLines) }
    }

    return $null
}

function Invoke-Focused
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Project,
        [string[]]$Classes = @(),
        [string]$Filter,
        [switch]$NoBuild,
        [int]$TimeoutSeconds,
        [switch]$Trx,
        [string]$Tag,
        [switch]$AllowSkip,
        [string]$Drive,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    $tree = Get-IpeNormalPath $Worktree
    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    $row = Get-IpeTestProjectConfig -Config $config -Name $Project
    $testFilter = Join-IpeTestFilter -Project $row -Filter (Resolve-IpeTestFilter -Kind $row.Kind -Classes $Classes -Filter $Filter)
    if (-not $Tag)
    {
        $Tag = "focused-$($row.Name)"
    }

    Assert-IpeName -Value $Tag -Name 'Tag'
    if (-not $TimeoutSeconds)
    {
        $TimeoutSeconds = $config.Timeouts.FocusedSeconds
    }

    $logDirectory = Get-IpeLogDirectory -Tree $tree -Config $config
    $driveArguments = @{ Worktree = $tree; ConfigPath = $config.ConfigPath }
    if ($Drive)
    {
        $driveArguments.Drive = $Drive
    }

    $report = [System.Collections.Generic.List[string]]::new()
    $filterText = if ($testFilter) { $testFilter } else { 'none' }
    $mapping = Use-Drive @driveArguments
    try
    {
        if (-not $NoBuild)
        {
            $buildLog = Join-Path $logDirectory "$Tag-build.log"
            $build = Invoke-IpeBuild -Root $mapping.Root -Target $row.Path -LogPath $buildLog -TimeoutSeconds $config.Timeouts.BuildSeconds -Config $config
            if ($build.TimedOut -or $build.ExitCode -ne 0)
            {
                $report.Add("build $($row.Path): FAIL (exit $($build.ExitCode), $($build.Summary.Errors) error(s)); log $buildLog")
                $report.Add('focused: FAIL (build)')
                return [pscustomobject]@{ ExitCode = 1; Run = $null; Filter = $testFilter; Report = $report.ToArray() }
            }
        }

        $focusedArguments = @{
            Root = $mapping.Root; Project = $row; Config = $config; LogPath = (Join-Path $logDirectory "$Tag.log")
            NoBuild = $true; TimeoutSeconds = $TimeoutSeconds
        }
        if ($testFilter)
        {
            $focusedArguments.Filter = $testFilter
        }

        if ($Trx)
        {
            $focusedArguments.TrxPath = Join-Path $logDirectory "$Tag.trx"
        }

        $focusedRun = Invoke-IpeSqlScope -SqlNeeded $row.NeedsSql -SqlConfig $config -SqlTree $tree -SqlBody { Invoke-IpeTestProject @focusedArguments }
    }
    finally
    {
        if ($mapping.Created)
        {
            [void](Use-Drive -Worktree $tree -Drive $mapping.Drive -Unmap -ConfigPath $config.ConfigPath)
        }
    }

    $verdict = Get-IpeProjectVerdict -Project $row -Run $focusedRun -AllowEmpty $false -AllowSkip ([bool]$AllowSkip)
    $report.Add("focused $($row.Name) ($($row.Kind)) filter ${filterText}: $(Format-IpeRunCounts -Run $focusedRun), $($focusedRun.ElapsedSeconds) s")
    $firstFailure = if ($focusedRun.Summary.FailedNames.Count -gt 0) { Get-IpeFirstFailure -Path $focusedRun.LogPath -Kind $row.Kind } else { $null }
    foreach ($name in $focusedRun.Summary.FailedNames)
    {
        $report.Add("failed: $name")
        if ($null -ne $firstFailure -and $firstFailure.Name -ceq $name)
        {
            foreach ($line in $firstFailure.Lines)
            {
                $report.Add("  $line")
            }

            if ($firstFailure.More -gt 0)
            {
                $report.Add("  ... $($firstFailure.More) more line(s) in the log")
            }

            $firstFailure = $null
        }
    }

    $report.Add("log: $($focusedRun.LogPath)")
    if ($Trx)
    {
        $report.Add("trx: $($focusedArguments.TrxPath)")
    }

    $report.Add($(if ($verdict.Passed) { "focused: pass ($($verdict.Reason))" } else { "focused: FAIL ($($verdict.Reason))" }))
    return [pscustomobject]@{ ExitCode = if ($verdict.Passed) { 0 } else { 1 }; Run = $focusedRun; Filter = $testFilter; Report = $report.ToArray() }
}

function Invoke-Playwright
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Script,
        [string]$Filter = '*',
        [string]$WorkingDirectory,
        [int]$TimeoutSeconds,
        [string]$Tag = 'playwright',
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    Assert-IpeAbsolutePath -Path $Script -Name 'Script'
    $tree = Get-IpeNormalPath $Worktree
    $scriptPath = Get-IpeNormalPath $Script
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Script $scriptPath does not exist" -Category ObjectNotFound)
    }

    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    if (-not $WorkingDirectory)
    {
        $WorkingDirectory = $tree
    }
    Assert-IpeAbsolutePath -Path $WorkingDirectory -Name 'WorkingDirectory'
    $working = Get-IpeNormalPath $WorkingDirectory
    if (-not (Test-Path -LiteralPath $working -PathType Container))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-WorkingDirectory $working does not exist" -Category ObjectNotFound)
    }

    Assert-IpeName -Value $Tag -Name 'Tag'
    if (-not $PSBoundParameters.ContainsKey('TimeoutSeconds'))
    {
        $TimeoutSeconds = $config.Timeouts.FocusedSeconds
    }

    $logDirectory = Get-IpeLogDirectory -Tree $tree -Config $config
    $logPath = Join-Path $logDirectory "$Tag-playwright.log"
    $pwsh = (Get-Process -Id $PID).Path
    $arguments = [string[]]@('-NoProfile', '-File', $scriptPath, '-Filter', $Filter)
    $process = Invoke-IpeProcess -FilePath $pwsh -ArgumentList $arguments -WorkingDirectory $working -TimeoutSeconds $TimeoutSeconds -LogPath $logPath
    $report = [System.Collections.Generic.List[string]]::new()
    $status = if ($process.TimedOut) { "FAIL (timed out after $TimeoutSeconds s)" } elseif ($process.ExitCode -ne 0) { "FAIL (exit $($process.ExitCode))" } else { 'pass' }
    $report.Add("playwright $scriptPath filter '$Filter' in ${working}: $status, $($process.ElapsedSeconds) s")
    $report.Add("log: $logPath")
    $report.Add("playwright: $status")
    return [pscustomobject]@{ ExitCode = if ($process.TimedOut -or $process.ExitCode -ne 0) { 1 } else { 0 }; Script = $scriptPath; Filter = $Filter; WorkingDirectory = $working; TimeoutSeconds = $TimeoutSeconds; LogPath = $logPath; Process = $process; Report = $report.ToArray() }
}

function Claim-Ticket
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Ticket,
        [Parameter(Mandatory)][string]$Worktree,
        [string]$WorkingDirectory,
        [Parameter(Mandatory)][string[]]$Command,
        [int]$TimeoutSeconds,
        [string]$Tag,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    $tree = Get-IpeNormalPath $Worktree
    if (-not $WorkingDirectory)
    {
        $WorkingDirectory = $tree
    }
    Assert-IpeAbsolutePath -Path $WorkingDirectory -Name 'WorkingDirectory'
    $working = Get-IpeNormalPath $WorkingDirectory
    if (-not (Test-Path -LiteralPath $working -PathType Container))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-WorkingDirectory $working does not exist" -Category ObjectNotFound)
    }

    if ($Command.Count -eq 0 -or [string]::IsNullOrWhiteSpace($Command[0]))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-Command must contain an executable' -Category InvalidArgument)
    }

    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    if (-not $PSBoundParameters.ContainsKey('TimeoutSeconds'))
    {
        $TimeoutSeconds = $config.Timeouts.FocusedSeconds
    }

    $expanded = [System.Collections.Generic.List[string]]::new()
    foreach ($part in $Command)
    {
        $value = ([string]$part).Replace('{ticket}', $Ticket, [System.StringComparison]::Ordinal)
        $value = $value.Replace('{worktree}', $tree, [System.StringComparison]::Ordinal)
        $expanded.Add($value)
    }

    if (-not $Tag)
    {
        $Tag = "claim-$Ticket"
    }
    $Tag = $Tag -replace '[^A-Za-z0-9._-]', '_'
    if ($Tag.Length -gt 80)
    {
        $Tag = $Tag.Substring(0, 80)
    }
    Assert-IpeName -Value $Tag -Name 'Tag'
    $logDirectory = Get-IpeLogDirectory -Tree $tree -Config $config
    $logPath = Join-Path $logDirectory "$Tag.log"
    $arguments = if ($expanded.Count -gt 1) { [string[]]$expanded.ToArray()[1..($expanded.Count - 1)] } else { [string[]]@() }
    $process = Invoke-IpeProcess -FilePath $expanded[0] -ArgumentList $arguments -WorkingDirectory $working -TimeoutSeconds $TimeoutSeconds -LogPath $logPath
    $status = if ($process.TimedOut) { "FAIL (timed out after $TimeoutSeconds s)" } elseif ($process.ExitCode -ne 0) { "FAIL (exit $($process.ExitCode))" } else { 'pass' }
    $report = [System.Collections.Generic.List[string]]::new()
    $report.Add("claim ${Ticket}: $status in $working")
    $report.Add("command: $($expanded -join ' ')")
    $report.Add("log: $logPath")
    $report.Add("claim: $status")
    return [pscustomobject]@{ ExitCode = if ($process.TimedOut -or $process.ExitCode -ne 0) { 1 } else { 0 }; Ticket = $Ticket; Worktree = $tree; WorkingDirectory = $working; Command = $expanded.ToArray(); TimeoutSeconds = $TimeoutSeconds; LogPath = $logPath; Process = $process; Report = $report.ToArray() }
}

function Repeat-Tests
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Project,
        [string[]]$Classes = @(),
        [string]$Filter,
        [Parameter(Mandatory)][ValidateRange(1, 1000)][int]$Runs,
        [int]$TimeoutSeconds,
        [int]$MaxThreads,
        [int]$MinThreads,
        [switch]$Trx,
        [switch]$NoBuild,
        [int]$Slowest,
        [string]$Tag,
        [string]$Drive,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    $tree = Get-IpeNormalPath $Worktree
    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    $row = Get-IpeTestProjectConfig -Config $config -Name $Project
    $testFilter = Join-IpeTestFilter -Project $row -Filter (Resolve-IpeTestFilter -Kind $row.Kind -Classes $Classes -Filter $Filter)
    if (-not $Tag)
    {
        $Tag = "repeat-$($row.Name)"
    }

    Assert-IpeName -Value $Tag -Name 'Tag'
    if (-not $TimeoutSeconds)
    {
        $TimeoutSeconds = $config.Timeouts.FocusedSeconds
    }

    # The runtime reads DOTNET_ thread-pool knobs as hexadecimal numbers.
    $threadEnvironment = @{}
    if ($MaxThreads -gt 0)
    {
        $threadEnvironment['DOTNET_ThreadPool_ForceMaxWorkerThreads'] = $MaxThreads.ToString('X', [System.Globalization.CultureInfo]::InvariantCulture)
    }

    if ($MinThreads -gt 0)
    {
        $threadEnvironment['DOTNET_ThreadPool_ForceMinWorkerThreads'] = $MinThreads.ToString('X', [System.Globalization.CultureInfo]::InvariantCulture)
    }

    $wantTrx = $Trx -or $Slowest -gt 0
    $logDirectory = Get-IpeLogDirectory -Tree $tree -Config $config
    $driveArguments = @{ Worktree = $tree; ConfigPath = $config.ConfigPath }
    if ($Drive)
    {
        $driveArguments.Drive = $Drive
    }

    $report = [System.Collections.Generic.List[string]]::new()
    $repeatRuns = [System.Collections.Generic.List[object]]::new()
    $mapping = Use-Drive @driveArguments
    try
    {
        if (-not $NoBuild)
        {
            $buildLog = Join-Path $logDirectory "$Tag-build.log"
            $build = Invoke-IpeBuild -Root $mapping.Root -Target $row.Path -LogPath $buildLog -TimeoutSeconds $config.Timeouts.BuildSeconds -Config $config
            if ($build.TimedOut -or $build.ExitCode -ne 0)
            {
                $report.Add("build $($row.Path): FAIL (exit $($build.ExitCode), $($build.Summary.Errors) error(s)); log $buildLog")
                $report.Add('repeat: FAIL (build)')
                return [pscustomobject]@{ ExitCode = 1; Runs = @(); Report = $report.ToArray() }
            }
        }

        $repeatSettings = @{ Root = $mapping.Root; Row = $row; Config = $config; Filter = $testFilter; Timeout = $TimeoutSeconds; Environment = $threadEnvironment; Count = $Runs; Directory = $logDirectory; Tag = $Tag; Trx = $wantTrx }
        [void](Invoke-IpeSqlScope -SqlNeeded $row.NeedsSql -SqlConfig $config -SqlTree $tree -SqlBody {
                for ($repeatIndex = 1; $repeatIndex -le $repeatSettings.Count; $repeatIndex++)
                {
                    $runArguments = @{
                        Root = $repeatSettings.Root; Project = $repeatSettings.Row; Config = $repeatSettings.Config; NoBuild = $true
                        LogPath = (Join-Path $repeatSettings.Directory "$($repeatSettings.Tag)-run$repeatIndex.log"); TimeoutSeconds = $repeatSettings.Timeout
                        Environment = $repeatSettings.Environment
                    }
                    if ($repeatSettings.Filter)
                    {
                        $runArguments.Filter = $repeatSettings.Filter
                    }

                    if ($repeatSettings.Trx)
                    {
                        $runArguments.TrxPath = Join-Path $repeatSettings.Directory "$($repeatSettings.Tag)-run$repeatIndex.trx"
                    }

                    $repeatRuns.Add([pscustomobject]@{ Index = $repeatIndex; Run = (Invoke-IpeTestProject @runArguments); TrxPath = $runArguments['TrxPath'] })
                }
            })
    }
    finally
    {
        if ($mapping.Created)
        {
            [void](Use-Drive -Worktree $tree -Drive $mapping.Drive -Unmap -ConfigPath $config.ConfigPath)
        }
    }

    $failedRuns = 0
    $filterText = if ($testFilter) { $testFilter } else { 'none' }
    $report.Add("repeat $($row.Name) ($($row.Kind)) filter ${filterText}: $Runs run(s)$(if ($threadEnvironment.Count) { ', ' + (($threadEnvironment.Keys | Sort-Object | ForEach-Object { "$_=0x$($threadEnvironment[$_])" }) -join ' ') })")
    foreach ($entry in $repeatRuns)
    {
        $run = $entry.Run
        $verdict = Get-IpeProjectVerdict -Project $row -Run $run -AllowEmpty $false -AllowSkip $true
        if (-not $verdict.Passed)
        {
            $failedRuns++
        }

        $names = if ($run.Summary.FailedNames.Count -gt 0) { ' [' + ($run.Summary.FailedNames -join ', ') + ']' } else { '' }
        $timedOut = if ($run.TimedOut) { ' timed-out' } else { '' }
        $report.Add("run $($entry.Index)/$Runs exit $($run.ExitCode)$timedOut wall $($run.ElapsedSeconds)s total $($run.Summary.Total) failed $($run.Summary.Failed) skipped $($run.Summary.Skipped)$names")
    }

    if ($Slowest -gt 0)
    {
        $byName = @{}
        foreach ($entry in $repeatRuns)
        {
            if (-not $entry.TrxPath -or -not (Test-Path -LiteralPath $entry.TrxPath -PathType Leaf))
            {
                $report.Add("run $($entry.Index): no TRX file at $($entry.TrxPath)")
                continue
            }

            foreach ($result in (Get-IpeTrxResults -Path $entry.TrxPath))
            {
                if (-not $byName.ContainsKey($result.Name) -or $byName[$result.Name].Duration -lt $result.Duration)
                {
                    $byName[$result.Name] = [pscustomobject]@{ Name = $result.Name; Duration = $result.Duration; Run = $entry.Index }
                }
            }
        }

        foreach ($item in @($byName.Values | Sort-Object -Property @{ Expression = { $_.Duration }; Descending = $true }, Name | Select-Object -First $Slowest))
        {
            $report.Add(('slowest: {0} s  {1} (run {2})' -f $item.Duration.TotalSeconds.ToString('F3', [System.Globalization.CultureInfo]::InvariantCulture), $item.Name, $item.Run))
        }
    }

    $report.Add($(if ($failedRuns -eq 0) { "repeat: pass ($Runs of $Runs runs passed)" } else { "repeat: FAIL ($failedRuns of $Runs runs failed)" }))
    return [pscustomobject]@{ ExitCode = if ($failedRuns -eq 0) { 0 } else { 1 }; Runs = $repeatRuns.ToArray(); Report = $report.ToArray() }
}

function Invoke-FullCheck
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Base,
        [string]$Tag = 'full-check',
        [string]$Drive,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    Assert-IpeName -Value $Tag -Name 'Tag'
    $tree = Get-IpeNormalPath $Worktree
    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    $baseSha = (Invoke-Git -Worktree $tree -Arguments @('rev-parse', '--verify', "$Base^{commit}")).Lines[0].Trim()
    $logDirectory = Get-IpeLogDirectory -Tree $tree -Config $config
    $fullCheckState = @{
        Config = $config; Tree = $tree; Base = $Base; BaseSha = $baseSha; Tag = $Tag; LogDirectory = $logDirectory
        Head = Get-IpeHead -Worktree $tree; DirtyPaths = (Get-IpeDirtyPaths -Worktree $tree -Config $config)
        SqlUsed = (@($config.TestProjects | Where-Object { $_.NeedsSql }).Count -gt 0)
        Root = $null; Drive = $null; Build = $null; WarningsVerdict = $null; WarningsDetail = [string[]]@()
        Projects = [ordered]@{}; Format = $null; LineEndings = $null; Leaked = $null; LeakedError = $null
        ExtraChecks = [System.Collections.Generic.List[object]]::new()
        Failures = [System.Collections.Generic.List[string]]::new()
    }

    $driveArguments = @{ Worktree = $tree; ConfigPath = $config.ConfigPath }
    if ($Drive)
    {
        $driveArguments.Drive = $Drive
    }

    $mapping = Use-Drive @driveArguments
    try
    {
        $fullCheckState.Root = $mapping.Root
        $fullCheckState.Drive = $mapping.Drive
        [void](Invoke-IpeSqlScope -SqlNeeded $fullCheckState.SqlUsed -SqlConfig $config -SqlTree $tree -SqlBody { Invoke-IpeFullCheckSteps -State $fullCheckState })
    }
    finally
    {
        if ($mapping.Created)
        {
            [void](Use-Drive -Worktree $tree -Drive $mapping.Drive -Unmap -ConfigPath $config.ConfigPath)
        }
    }

    $headAfter = Get-IpeHead -Worktree $tree
    if ($headAfter -ne $fullCheckState.Head)
    {
        $fullCheckState.Failures.Add("HEAD moved from $($fullCheckState.Head) to $headAfter")
    }

    $passed = $fullCheckState.Failures.Count -eq 0
    $summaryPath = Join-Path $logDirectory "$Tag-summary.txt"
    $lines = Get-IpeFullCheckSummary -State $fullCheckState -Passed $passed
    [System.IO.File]::WriteAllText($summaryPath, ($lines -join [System.Environment]::NewLine) + [System.Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
    $record = [ordered]@{
        result = if ($passed) { 'pass' } else { 'fail' }
        head = $fullCheckState.Head
        tree = $tree
        dirtyPaths = [string[]]$fullCheckState.DirtyPaths
        summaryPath = $summaryPath
        finished = [System.DateTimeOffset]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    $recordPath = Join-Path $logDirectory "$Tag-record.json"
    $json = $record | ConvertTo-Json -Depth 3
    [System.IO.File]::WriteAllText($recordPath, $json, [System.Text.UTF8Encoding]::new($false))
    Copy-Item -LiteralPath $recordPath -Destination (Join-Path $logDirectory 'last-full-check.json') -Force

    $report = [System.Collections.Generic.List[string]]::new()
    $report.AddRange([string[]]$lines)
    $report.Add("summary: $summaryPath")
    $report.Add("record: $recordPath")
    return [pscustomobject]@{
        ExitCode = if ($passed) { 0 } else { 1 }
        Passed = $passed
        Failures = $fullCheckState.Failures.ToArray()
        SummaryPath = $summaryPath
        RecordPath = $recordPath
        Projects = $fullCheckState.Projects
        Report = $report.ToArray()
    }
}

function Invoke-Mutations
{
    [CmdletBinding(DefaultParameterSetName = 'Feature')]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory, ParameterSetName = 'Feature')][string]$Feature,
        [Parameter(Mandatory, ParameterSetName = 'SpecDir')][string]$SpecDir,
        [string[]]$Only = @(),
        [int]$HangSeconds,
        [switch]$AppendVerdicts,
        [string]$CommitVerdicts,
        [string]$VerdictTrailer,
        [switch]$RestoreOnly,
        [switch]$ValidateOnly,
        [switch]$ListAll,
        [string]$AffectedSince,
        [switch]$NoFinalRebuild,
        [switch]$AllowStaged,
        [string]$VerdictLabel,
        [string]$Tag = 'mutations',
        [string]$Drive,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    Assert-IpeName -Value $Tag -Name 'Tag'
    if ($ListAll -and -not $ValidateOnly)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-ListAll needs -ValidateOnly' -Category InvalidArgument)
    }

    if ($AffectedSince -and $RestoreOnly)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-AffectedSince cannot be combined with -RestoreOnly' -Category InvalidArgument)
    }

    if ($VerdictLabel -and ($VerdictLabel -match '[\r\n]' -or -not ($AppendVerdicts -or $CommitVerdicts)))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-VerdictLabel is one line and needs -AppendVerdicts or -CommitVerdicts' -Category InvalidArgument)
    }

    if ($CommitVerdicts)
    {
        Assert-IpeName -Value $CommitVerdicts -Name 'CommitVerdicts'
        $AppendVerdicts = $true
    }
    elseif ($VerdictTrailer)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-VerdictTrailer needs -CommitVerdicts' -Category InvalidArgument)
    }

    if (($ValidateOnly -or $RestoreOnly) -and $CommitVerdicts)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-CommitVerdicts cannot be combined with -ValidateOnly or -RestoreOnly' -Category InvalidArgument)
    }

    if ($ValidateOnly -and ($RestoreOnly -or $AppendVerdicts))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-ValidateOnly cannot be combined with -RestoreOnly or -AppendVerdicts' -Category InvalidArgument)
    }

    $tree = Get-IpeNormalPath $Worktree
    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    if ($CommitVerdicts -and @($config.Commit.Types) -cnotcontains 'chore')
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-CommitVerdicts commits as 'chore', which is not one of the config's Commit.Types" -Category InvalidArgument)
    }
    $logDirectory = Get-IpeLogDirectory -Tree $tree -Config $config
    $journalPath = Join-Path $logDirectory $script:MutationJournalName
    $report = [System.Collections.Generic.List[string]]::new()
    if ($ValidateOnly)
    {
        if (Test-Path -LiteralPath $journalPath -PathType Leaf)
        {
            return [pscustomobject]@{ ExitCode = 1; Report = [string[]]@("a restore journal from an interrupted run exists ($journalPath): run Invoke-Mutations -RestoreOnly first", 'validate: FAIL') }
        }
    }
    else
    {
        $restored = Restore-IpeMutationJournal -Tree $tree -JournalPath $journalPath
        if ($restored)
        {
            $report.Add("restored $($restored.Files.Count) file(s) left mutated by an interrupted run of $($restored.Id): $($restored.Files -join ', ')")
        }

        if ($RestoreOnly)
        {
            if (-not $restored)
            {
                $report.Add('restore: nothing to restore')
            }

            return [pscustomobject]@{ ExitCode = 0; Results = @(); Report = $report.ToArray() }
        }
    }

    if ($PSCmdlet.ParameterSetName -eq 'Feature')
    {
        Assert-IpeName -Value $Feature -Name 'Feature'
        $specDirectory = Join-IpeTreePath -Root $tree -Relative $config.MutationSpecDir.Replace('{feature}', $Feature)
    }
    else
    {
        Assert-IpeAbsolutePath -Path $SpecDir -Name 'SpecDir'
        $specDirectory = Get-IpeNormalPath $SpecDir
    }

    if (-not $ValidateOnly)
    {
        # AllowStaged: Merge-Ticket mutates a merge that is staged but not yet committed; only unstaged changes count.
        $dirty = Get-IpeDirtyPaths -Worktree $tree -Config $config -Pathspec $config.SourcePaths -UnstagedOnly:$AllowStaged
        if ($dirty.Count -gt 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.DirtyTree' -Message "refusing to mutate a tree with $($dirty.Count) changed path(s) under $($config.SourcePaths -join ', '): $($dirty -join ', ')" -Category InvalidOperation)
        }
    }

    # Unselected historical targets may no longer exist. Still parse every record and validate selected targets.
    $records = Read-IpeMutationRecords -Directory $specDirectory -Tree $tree -Config $config -AllowMissingFiles:($Only.Count -gt 0 -or !!$AffectedSince)
    $selected = Select-IpeMutationRecords -Records $records -Only $Only
    if ($AffectedSince)
    {
        $affected = Select-IpeAffectedRecords -Records $selected -Tree $tree -Since $AffectedSince -Directory $specDirectory
        $report.AddRange([string[]]$affected.Report)
        $selected = [object[]]$affected.Records
    }

    if ($ValidateOnly)
    {
        $validation = Test-IpeMutationRecords -Records $selected -Parsed $records.Count -Directory $specDirectory -ListAll:$ListAll
        if ($report.Count -gt 0)
        {
            $validation.Report = [string[]](@($report) + @($validation.Report))
        }

        return $validation
    }

    if ($AffectedSince -and $selected.Count -eq 0)
    {
        $report.Add('mutations: pass (no record is affected, nothing run)')
        return [pscustomobject]@{ ExitCode = 0; Results = @(); Remnants = [string[]]@(); VerdictCommit = $null; Report = $report.ToArray() }
    }

    if (-not $HangSeconds)
    {
        $HangSeconds = $config.Timeouts.MutationHangSeconds
    }

    $runnable = @($selected | Where-Object { $_.Status -ne 'stale' })
    $mutationState = @{
        Config = $config; Tree = $tree; Records = $selected; JournalPath = $journalPath; LogDirectory = $logDirectory; Tag = $Tag
        HangSeconds = $HangSeconds; AppendVerdicts = [bool]$AppendVerdicts; FinalRebuild = -not $NoFinalRebuild; UnstagedOnly = [bool]$AllowStaged
        SqlUsed = (@($runnable | Where-Object { $null -ne $_.Project -and $_.Project.NeedsSql }).Count -gt 0)
        ShortHead = Get-IpeHead -Worktree $tree -Short; VerdictAt = $null; Root = $tree; Drive = $null
        Results = [System.Collections.Generic.List[object]]::new()
        Built = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        Rebuilds = [System.Collections.Generic.List[object]]::new()
        Remnants = [string[]]@(); Leaked = $null; LeakedError = $null
    }
    $mutationState.VerdictAt = if ($VerdictLabel) { $VerdictLabel } else { $mutationState.ShortHead }

    $mapping = $null
    if ($runnable.Count -gt 0)
    {
        $driveArguments = @{ Worktree = $tree; ConfigPath = $config.ConfigPath }
        if ($Drive)
        {
            $driveArguments.Drive = $Drive
        }

        $mapping = Use-Drive @driveArguments
    }

    try
    {
        if ($mapping)
        {
            $mutationState.Root = $mapping.Root
            $mutationState.Drive = $mapping.Drive
        }

        [void](Invoke-IpeSqlScope -SqlNeeded $mutationState.SqlUsed -SqlConfig $config -SqlTree $tree -SqlBody { Invoke-IpeMutationLoop -State $mutationState })
    }
    finally
    {
        if ($mapping -and $mapping.Created)
        {
            [void](Use-Drive -Worktree $tree -Drive $mapping.Drive -Unmap -ConfigPath $config.ConfigPath)
        }
    }

    $results = $mutationState.Results.ToArray()
    $unexpected = @($results | Where-Object { -not $_.AsExpected })
    $failedRebuilds = @($mutationState.Rebuilds | Where-Object { -not $_.Passed })
    $report.Add("mutations: $($selected.Count) of $($records.Count) record(s) from $specDirectory at $($mutationState.ShortHead), hang limit $HangSeconds s")
    $report.Add(('{0,-10} {1,-34} {2,-13} {3,-9} {4,-13} {5}' -f 'id', 'project', 'verdict', 'expected', 'failed/total', 'seconds'))
    foreach ($result in $results)
    {
        $report.Add(('{0,-10} {1,-34} {2,-13} {3,-9} {4,-13} {5}' -f $result.Id, $result.Project, $result.Verdict, $result.Expected, "$($result.Failed)/$($result.Total)", $result.ElapsedSeconds))
        if ($result.Detail -and -not $result.AsExpected -or $result.Verdict -eq 'stale')
        {
            $report.Add("  $($result.Detail)")
        }
    }

    $remnants = [string[]]$mutationState.Remnants
    $report.Add($(if ($remnants.Count -eq 0) { "tree: clean ($($config.SourcePaths -join ', '))" } else { "tree: FAIL, left changed: $($remnants -join ', ')" }))
    if ($mutationState.FinalRebuild)
    {
        $rebuildText = if ($mutationState.Rebuilds.Count -eq 0) { 'nothing built' } elseif ($failedRebuilds.Count -eq 0) { "pass ($(($mutationState.Rebuilds | ForEach-Object { $_.Project }) -join ', '))" } else { "FAIL ($(($failedRebuilds | ForEach-Object { "$($_.Project), log $($_.LogPath)" }) -join '; '))" }
        $report.Add("final rebuild: $rebuildText")
    }

    if ($mutationState.LeakedError)
    {
        $report.Add("leaked databases: not listed ($($mutationState.LeakedError))")
    }
    elseif ($mutationState.Leaked)
    {
        $report.Add($mutationState.Leaked.Report[-1])
    }

    $verdictCommit = $null
    if ($CommitVerdicts)
    {
        $verdictPaths = [string[]]@($selected | Where-Object { $_.Status -ne 'stale' } | ForEach-Object { $_.RecordPath })
        if ($remnants.Count -gt 0)
        {
            $report.Add('verdicts: not committed, the tree was left changed')
        }
        elseif ($verdictPaths.Count -eq 0)
        {
            $report.Add('verdicts: nothing to commit, no record ran')
        }
        else
        {
            $verdictMessage = "chore($CommitVerdicts): mutation verdicts at $($mutationState.ShortHead)"
            if ($VerdictTrailer)
            {
                $verdictMessage += "`n`n$VerdictTrailer"
            }

            $verdictCommit = (Commit-Change -Worktree $tree -Id $CommitVerdicts -Paths $verdictPaths -Message $verdictMessage -ConfigPath $config.ConfigPath).Commit
            $report.Add("verdicts: committed $($verdictPaths.Count) record(s) as $verdictCommit")
        }
    }

    $passed = $unexpected.Count -eq 0 -and $remnants.Count -eq 0 -and $failedRebuilds.Count -eq 0
    $asExpected = $results.Count - $unexpected.Count
    $report.Add($(if ($passed) { "mutations: pass ($asExpected as expected)" } else { "mutations: FAIL ($asExpected as expected, $($unexpected.Count) not)" }))
    return [pscustomobject]@{
        ExitCode = if ($passed) { 0 } else { 1 }
        Results = $results
        Remnants = $remnants
        VerdictCommit = $verdictCommit
        Report = $report.ToArray()
    }
}

function Invoke-IpePublish
{
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$Output,
        [Parameter(Mandatory)][string]$Configuration,
        [Parameter(Mandatory)][string]$LogPath,
        [Parameter(Mandatory)][int]$TimeoutSeconds
    )

    # -nodeReuse:false so a killed publish leaves no MSBuild node processes behind.
    $arguments = [string[]]@('publish', $ProjectPath, '--configuration', $Configuration, '--output', $Output, '-nodeReuse:false')
    $process = Invoke-IpeProcess -FilePath 'dotnet' -ArgumentList $arguments -WorkingDirectory $Root -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
    return [pscustomobject]@{
        ExitCode = $process.ExitCode
        TimedOut = $process.TimedOut
        ElapsedSeconds = $process.ElapsedSeconds
        LogPath = $LogPath
        Summary = Get-RunSummary -Path $LogPath -Kind msbuild
    }
}

function Get-IpeWorktreeRoots
{
    # Every worktree of the repository that Worktree belongs to (the main checkout and the linked ones).
    param([Parameter(Mandatory)][string]$Worktree)

    $roots = [System.Collections.Generic.List[string]]::new()
    foreach ($line in (Invoke-Git -Worktree $Worktree -Arguments @('worktree', 'list', '--porcelain')).Lines)
    {
        if ($line.StartsWith('worktree ', [System.StringComparison]::Ordinal))
        {
            $roots.Add((Get-IpeNormalPath $line.Substring(9)))
        }
    }

    return , $roots.ToArray()
}

function Publish-Project
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$Output,
        [string]$Configuration = 'Release',
        [int]$TimeoutSeconds,
        [string]$Tag,
        [string]$Drive,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    Assert-IpeAbsolutePath -Path $Output -Name 'Output'
    Assert-IpeName -Value $Configuration -Name 'Configuration'
    $tree = Get-IpeNormalPath $Worktree
    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    $projectPath = Get-IpeNormalPath (Join-IpeTreePath -Root $tree -Relative $Project)
    $projectRelative = ConvertTo-IpeRepoPath -Roots @($tree) -Path $projectPath
    if ($null -eq $projectRelative -or -not (Test-Path -LiteralPath $projectPath -PathType Leaf))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Project '$Project' is not a project file in $tree" -Category InvalidArgument)
    }

    # Published files inside a worktree would show up as untracked files there, or be committed by accident.
    $outputPath = Get-IpeNormalPath $Output
    if (Test-Path -LiteralPath $outputPath -PathType Leaf)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Output $outputPath is a file" -Category InvalidArgument)
    }

    foreach ($root in (Get-IpeWorktreeRoots -Worktree $tree))
    {
        if ((Test-IpeSamePath $root $outputPath) -or $null -ne (ConvertTo-IpeRepoPath -Roots @($root) -Path $outputPath))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Output $outputPath is inside the git worktree $root; publish to a directory outside every worktree of the repository" -Category InvalidArgument)
        }
    }

    if (-not $Tag)
    {
        $Tag = "publish-$([System.IO.Path]::GetFileNameWithoutExtension($projectPath))"
    }

    Assert-IpeName -Value $Tag -Name 'Tag'
    if (-not $TimeoutSeconds)
    {
        $TimeoutSeconds = $config.Timeouts.BuildSeconds
    }

    $logPath = Join-Path (Get-IpeLogDirectory -Tree $tree -Config $config) "$Tag.log"
    $driveArguments = @{ Worktree = $tree; ConfigPath = $config.ConfigPath }
    if ($Drive)
    {
        $driveArguments.Drive = $Drive
    }

    $mapping = Use-Drive @driveArguments
    try
    {
        $publish = Invoke-IpePublish -Root $mapping.Root -ProjectPath (Join-IpeTreePath -Root $mapping.Root -Relative $projectRelative) -Output $outputPath -Configuration $Configuration -LogPath $logPath -TimeoutSeconds $TimeoutSeconds
    }
    finally
    {
        if ($mapping.Created)
        {
            [void](Use-Drive -Worktree $tree -Drive $mapping.Drive -Unmap -ConfigPath $config.ConfigPath)
        }
    }

    $passed = -not $publish.TimedOut -and $publish.ExitCode -eq 0
    $verdict = if ($publish.TimedOut) { "FAIL (timed out after $TimeoutSeconds s)" } elseif ($publish.ExitCode -ne 0) { "FAIL (exit $($publish.ExitCode))" } else { 'pass' }
    $report = [string[]]@(
        "publish $projectRelative ($Configuration): $verdict, $($publish.Summary.Errors) error(s), $($publish.Summary.Warnings) warning(s), $($publish.ElapsedSeconds) s"
        "output: $outputPath"
        "log: $logPath"
    )
    return [pscustomobject]@{ ExitCode = if ($passed) { 0 } else { 1 }; Output = $outputPath; LogPath = $logPath; Report = $report }
}

# Workflow: commits, merges, tickets, worktrees, the run ledger and review findings ----------------------------------

$script:WorkflowIdPattern = '^wf_[0-9a-f]{16}\z'
$script:LedgerHeaderPattern = '^\s*\|\s*#\s*\|\s*State\s*\|'
# Ledger column for each Update-Ledger parameter, by header name.
$script:LedgerColumns = [ordered]@{
    State = @('State')
    Worktree = @('Worktree / branch', 'Worktree')
    SourceHead = @('Source HEAD')
    Workflow = @('Workflows')
    Session = @('Sessions')
    OpenFindings = @('Open findings')
    Note = @('Notes')
}

function ConvertTo-IpeRepoPath
{
    # Repo-relative '/' form of Path (absolute, or relative to the first root); $null when it is under none of Roots.
    # Several roots because a caller may spell the tree differently from git (a short 8.3 TEMP path, for example).
    param([Parameter(Mandatory)][string[]]$Roots, [Parameter(Mandatory)][string]$Path)

    $full = if ([System.IO.Path]::IsPathFullyQualified($Path)) { [System.IO.Path]::GetFullPath($Path) } else { [System.IO.Path]::GetFullPath((Join-IpeTreePath -Root $Roots[0] -Relative $Path)) }
    foreach ($root in $Roots)
    {
        $relative = [System.IO.Path]::GetRelativePath($root, $full)
        $outside = $relative -eq '.' -or $relative -eq '..' -or [System.IO.Path]::IsPathRooted($relative) -or
            $relative.StartsWith('..' + [System.IO.Path]::DirectorySeparatorChar) -or $relative.StartsWith('../')
        if (-not $outside)
        {
            return $relative.Replace('\', '/')
        }
    }

    return $null
}

function Get-IpeShortSha
{
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$Revision)

    return (Invoke-Git -Worktree $Worktree -Arguments @('rev-parse', '--short', $Revision)).Lines[0].Trim()
}

function Get-IpeMergeHead
{
    param([Parameter(Mandatory)][string]$Worktree)

    $result = Invoke-Git -Worktree $Worktree -Arguments @('rev-parse', '-q', '--verify', 'MERGE_HEAD') -AllowExitCodes @(0, 1)
    if ($result.ExitCode -ne 0 -or $result.Lines.Count -eq 0)
    {
        return $null
    }

    return $result.Lines[0].Trim()
}

function Get-IpeStagedPaths
{
    # Paths staged in the index (vs HEAD, or vs Against).
    param([Parameter(Mandatory)][string]$Worktree, [string]$Against)

    $arguments = [System.Collections.Generic.List[string]]@('diff', '--cached', '--name-only', '--no-renames', '-z')
    if ($Against)
    {
        $arguments.Add($Against)
    }

    return , (Split-IpeNul (Invoke-Git -Worktree $Worktree -Arguments $arguments.ToArray()).StdOut)
}

function Get-IpeUnmergedPaths
{
    param([Parameter(Mandatory)][string]$Worktree)

    return , (Split-IpeNul (Invoke-Git -Worktree $Worktree -Arguments @('diff', '--name-only', '--diff-filter=U', '-z')).StdOut)
}

function Invoke-IpeCommitMessage
{
    # Commits the index with Message through a temporary UTF-8 (no BOM) file and git commit -F; the file is deleted in
    # finally. Returns the new HEAD and the temporary path (gone by then).
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$Message, [Parameter(Mandatory)][int]$TimeoutSeconds)

    $messageFile = Join-Path ([System.IO.Path]::GetTempPath()) "ipe-commit-$([guid]::NewGuid().ToString('N')).txt"
    try
    {
        [System.IO.File]::WriteAllText($messageFile, $Message, [System.Text.UTF8Encoding]::new($false))
        [void](Invoke-Git -Worktree $Worktree -Arguments @('commit', '-q', '-F', $messageFile) -TimeoutSeconds $TimeoutSeconds)
    }
    finally
    {
        Remove-Item -LiteralPath $messageFile -Force -ErrorAction SilentlyContinue
    }

    return [pscustomobject]@{ Sha = (Get-IpeHead -Worktree $Worktree); MessageFile = $messageFile }
}

function Get-IpeJsonValue
{
    # A property of a ConvertFrom-Json object, or $null when it is absent (strict mode throws on a missing property).
    param([AllowNull()][object]$Object, [Parameter(Mandatory)][string]$Name)

    if ($null -eq $Object)
    {
        return $null
    }

    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property)
    {
        return $null
    }

    return $property.Value
}

function Read-IpeJsonFile
{
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$ErrorId)

    try
    {
        return , ([System.IO.File]::ReadAllText($Path) | ConvertFrom-Json -NoEnumerate)
    }
    catch [System.ArgumentException]
    {
        throw (New-IpeErrorRecord -ErrorId $ErrorId -Message "$Path is not valid JSON: $($_.Exception.Message)" -Category InvalidData)
    }
}

function Split-IpeLineSegments
{
    # Lines with their own terminators ('', LF or CRLF), so a file can be rebuilt byte for byte around one edit.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $segments = [System.Collections.Generic.List[object]]::new()
    foreach ($match in [regex]::Matches($Text, '[^\n]*\n|[^\n]+$'))
    {
        $value = $match.Value
        $terminator = if ($value.EndsWith("`r`n")) { "`r`n" } elseif ($value.EndsWith("`n")) { "`n" } else { '' }
        $segments.Add([pscustomobject]@{ Content = $value.Substring(0, $value.Length - $terminator.Length); Terminator = $terminator })
    }

    return , $segments
}

function Split-IpeTableCells
{
    # Cells of a Markdown table row, trimmed, with escaped pipes ('\|') kept as written.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Line)

    $body = $Line.Trim()
    if ($body.StartsWith('|'))
    {
        $body = $body.Substring(1)
    }

    if ($body.EndsWith('|') -and -not $body.EndsWith('\|'))
    {
        $body = $body.Substring(0, $body.Length - 1)
    }

    return , [string[]]@([regex]::Split($body, '(?<!\\)\|') | ForEach-Object { $_.Trim() })
}

function ConvertTo-IpeTableValue
{
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)

    return $Value.Trim().Replace('|', '\|')
}

function Find-IpeLedgerTable
{
    # The run ledger's ticket table: the first '| # | State |' header row followed by a separator row. Returns the
    # text's line segments, the header row index and cells, each $script:LedgerColumns key found (by header name) with
    # its cell index, and the data rows as FirstRow..End-1.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [Parameter(Mandatory)][string]$LedgerPath)

    $segments = Split-IpeLineSegments -Text $Text
    $headerIndex = -1
    for ($i = 0; $i -lt $segments.Count; $i++)
    {
        if ($segments[$i].Content -match $script:LedgerHeaderPattern)
        {
            $headerIndex = $i
            break
        }
    }

    if ($headerIndex -lt 0 -or $headerIndex + 1 -ge $segments.Count -or $segments[$headerIndex + 1].Content -notmatch '^\s*\|?\s*:?-{3,}')
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.LedgerInvalid' -Message "no table with a header row starting '| # | State' and a separator row in $LedgerPath" -Category InvalidData)
    }

    $header = Split-IpeTableCells -Line $segments[$headerIndex].Content
    $columns = @{}
    foreach ($key in $script:LedgerColumns.Keys)
    {
        for ($j = 0; $j -lt $header.Count; $j++)
        {
            if (@($script:LedgerColumns[$key]) -icontains $header[$j])
            {
                $columns[$key] = $j
                break
            }
        }
    }

    $end = $headerIndex + 2
    while ($end -lt $segments.Count -and $segments[$end].Content.TrimStart().StartsWith('|'))
    {
        $end++
    }

    return [pscustomobject]@{ Segments = $segments; HeaderIndex = $headerIndex; Header = $header; Columns = $columns; FirstRow = $headerIndex + 2; End = $end }
}

function Get-IpeMergeMutationRecords
{
    # The non-stale records that edit one of Files, or whose own file is in RecordFiles.
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$Tree,
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Files,
        [string[]]$RecordFiles = @()
    )

    if (($Files.Count -eq 0 -and $RecordFiles.Count -eq 0) -or -not (Test-Path -LiteralPath $Directory -PathType Container) -or
        @(Get-ChildItem -LiteralPath $Directory -Filter '*.md' -File).Count -eq 0)
    {
        return , [object[]]@()
    }

    $changed = [System.Collections.Generic.HashSet[string]]::new([string[]]$Files, [System.StringComparer]::OrdinalIgnoreCase)
    $changedRecords = [System.Collections.Generic.HashSet[string]]::new([string[]]$RecordFiles, [System.StringComparer]::OrdinalIgnoreCase)
    $records = Read-IpeMutationRecords -Directory $Directory -Tree $Tree -Config $Config
    $selected = [System.Collections.Generic.List[object]]::new()
    foreach ($record in $records)
    {
        if ($record.Status -eq 'stale') { continue }
        $recordPath = ConvertTo-IpeRepoPath -Roots @($Tree) -Path $record.RecordPath
        if ($null -ne $recordPath -and $changedRecords.Contains($recordPath))
        {
            $selected.Add($record)
            continue
        }
        foreach ($edit in $record.Edits)
        {
            if ($changed.Contains($edit.File)) { $selected.Add($record); break }
        }
    }
    return , $selected.ToArray()
}

function Get-IpeMergeMutationIds
{
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$Tree,
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Files
    )
    return , [string[]]@(Get-IpeMergeMutationRecords -Directory $Directory -Tree $Tree -Config $Config -Files $Files | ForEach-Object { $_.Id })
}

function Test-IpeMergeRecords
{
    param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string]$Tree, [Parameter(Mandatory)][hashtable]$Config)
    if (-not (Test-Path -LiteralPath $Directory -PathType Container) -or @(Get-ChildItem -LiteralPath $Directory -Filter '*.md' -File).Count -eq 0)
    {
        return [pscustomobject]@{ Passed = $true; Line = "mutation records: none in $Directory"; Report = [string[]]@() }
    }
    try
    {
        $records = Read-IpeMutationRecords -Directory $Directory -Tree $Tree -Config $Config -AllowMissingFiles
    }
    catch
    {
        if ((Get-IpeErrorId $_) -notin @('Ipe.RecordInvalid', 'Ipe.FrontMatterInvalid', 'Ipe.FrontMatterMissing')) { throw }
        return [pscustomobject]@{ Passed = $false; Line = $null; Report = [string[]]@("FAIL $($_.Exception.Message)") }
    }
    $check = Test-IpeMutationRecords -Records $records -Parsed $records.Count -Directory $Directory
    return [pscustomobject]@{
        Passed = ($check.ExitCode -eq 0)
        Line = "mutation records match the merged tree ($($check.CountLine))"
        Report = [string[]]$check.Report
    }
}

function Undo-IpeMerge
{
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$PreTip)

    [void](Invoke-Git -Worktree $Worktree -Arguments @('merge', '--abort'))
    $head = Get-IpeHead -Worktree $Worktree
    if ($head -ne $PreTip)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.MergeAbortFailed' -Message "after git merge --abort HEAD is $head, expected $PreTip" -Category InvalidResult)
    }

    return "merge aborted; HEAD unchanged at $(Get-IpeShortSha -Worktree $Worktree -Revision $PreTip)"
}

function Invoke-IpeMergeVerification
{
    # Verifies a staged, uncommitted merge. A merged tree equal to the source tree that the implementer's full-check
    # record covers needs only the line-ending check; anything else gets a full check and the affected mutations.
    param(
        [Parameter(Mandatory)][string]$Integration,
        [Parameter(Mandatory)][string]$SourceTree,
        [Parameter(Mandatory)][string]$SourceHead,
        [Parameter(Mandatory)][string]$PreTip,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$SpecDirectory,
        [Parameter(Mandatory)][hashtable]$Config,
        [string]$Drive
    )

    $report = [System.Collections.Generic.List[string]]::new()
    $preShort = Get-IpeShortSha -Worktree $Integration -Revision $PreTip
    $sourceShort = Get-IpeShortSha -Worktree $Integration -Revision $SourceHead
    $mergedTree = (Invoke-Git -Worktree $Integration -Arguments @('write-tree')).Lines[0].Trim()
    $sourceTreeHash = (Invoke-Git -Worktree $Integration -Arguments @('rev-parse', "$SourceHead^{tree}")).Lines[0].Trim()
    $treeEqual = $mergedTree -eq $sourceTreeHash
    $report.Add($(if ($treeEqual) { "merged tree equals the tree of $sourceShort" } else { "merged tree differs from the tree of $sourceShort" }))

    $recordPath = Join-Path (Join-IpeTreePath -Root $SourceTree -Relative $Config.LogDir) 'last-full-check.json'
    $record = $null
    $verified = $false
    if ($treeEqual)
    {
        if (Test-Path -LiteralPath $recordPath -PathType Leaf)
        {
            try
            {
                $record = Read-IpeJsonFile -Path $recordPath -ErrorId 'Ipe.RecordInvalid'
            }
            catch
            {
                if ((Get-IpeErrorId $_) -ne 'Ipe.RecordInvalid')
                {
                    throw
                }

                $report.Add("implementer record ${recordPath}: $($_.Exception.Message)")
            }

            if ($record)
            {
                $result = [string](Get-IpeJsonValue $record 'result')
                $head = [string](Get-IpeJsonValue $record 'head')
                $dirtyCount = @(Get-IpeReusableDirtyPaths -Paths @(@(Get-IpeJsonValue $record 'dirtyPaths') | Where-Object { $_ }) -Config $Config).Count
                $verified = $result -eq 'pass' -and $head -eq $SourceHead -and $dirtyCount -eq 0
                if (-not $verified)
                {
                    $report.Add("implementer record $recordPath does not cover ${sourceShort}: result '$result', head '$head', $dirtyCount dirty path(s)")
                }
            }
        }
        else
        {
            $report.Add("no implementer record at $recordPath")
        }
    }

    if ($verified)
    {
        $lineEndings = Test-LineEndings -Worktree $Integration -Base $PreTip -ConfigPath $Config.ConfigPath
        $report.AddRange([string[]](Get-IpeLineEndingDigest -Report $lineEndings.Report))
        return [pscustomobject]@{
            Passed = ($lineEndings.ExitCode -eq 0)
            Line = "verified by the implementer at $sourceShort (record $recordPath); line endings checked against $preShort"
            SummaryPath = [string](Get-IpeJsonValue $record 'summaryPath')
            Report = $report.ToArray()
        }
    }

    $checkArguments = @{ Worktree = $Integration; Base = $PreTip; Tag = "merge-$Id"; ConfigPath = $Config.ConfigPath }
    if ($Drive)
    {
        $checkArguments.Drive = $Drive
    }

    $check = Invoke-FullCheck @checkArguments
    $report.AddRange([string[]]$check.Report)
    if ($check.ExitCode -ne 0)
    {
        return [pscustomobject]@{ Passed = $false; Line = "full check against $preShort failed"; SummaryPath = $check.SummaryPath; Report = $report.ToArray() }
    }

    # A record file that differs from both parents was edited in the merge itself (re-pointed), so it runs again too.
    $changed = Get-IpeStagedPaths -Worktree $Integration -Against $SourceHead
    $fromTip = Get-IpeStagedPaths -Worktree $Integration -Against $PreTip
    $editedInMerge = [string[]]@($changed | Where-Object { $fromTip -contains $_ })
    $records = Get-IpeMergeMutationRecords -Directory $SpecDirectory -Tree $Integration -Config $Config -Files $changed -RecordFiles $editedInMerge
    $ids = [string[]]@($records | ForEach-Object { $_.Id })
    if ($ids.Count -eq 0)
    {
        $report.Add("mutations: none selected ($($changed.Count) file(s) differ from $sourceShort and no record edits them)")
        $mutationText = 'mutations: none selected'
    }
    else
    {
        $mutationArguments = @{ Worktree = $Integration; SpecDir = $SpecDirectory; Only = $ids; Tag = "merge-$Id-mutations"; AllowStaged = $true; ConfigPath = $Config.ConfigPath }
        if ($Drive)
        {
            $mutationArguments.Drive = $Drive
        }

        # The verdict lines go into the records and into the merge commit. That needs every record to be a tracked file
        # of this tree; a failed run puts the records back, because git merge --abort refuses a file changed after staging.
        $recordPaths = @($records | ForEach-Object { ConvertTo-IpeRepoPath -Roots @($Integration) -Path $_.RecordPath })
        $writeVerdicts = @($recordPaths | Where-Object { $null -eq $_ }).Count -eq 0
        if ($writeVerdicts)
        {
            $tracked = Split-IpeNul (Invoke-Git -Worktree $Integration -Arguments (@('--literal-pathspecs', 'ls-files', '-z', '--') + $recordPaths)).StdOut
            $writeVerdicts = $tracked.Count -eq $recordPaths.Count
        }

        $originals = @{}
        if ($writeVerdicts)
        {
            foreach ($record in $records)
            {
                $originals[$record.RecordPath] = [System.IO.File]::ReadAllBytes($record.RecordPath)
            }

            $mutationArguments.AppendVerdicts = $true
            $mutationArguments.VerdictLabel = "merge of $sourceShort into $preShort"
        }

        $staged = $false
        try
        {
            $mutations = Invoke-Mutations @mutationArguments
            $report.AddRange([string[]]$mutations.Report)
            if ($mutations.ExitCode -eq 0 -and $writeVerdicts)
            {
                [void](Invoke-Git -Worktree $Integration -Arguments (@('--literal-pathspecs', 'add', '--') + $recordPaths))
                $staged = $true
                $report.Add("verdicts: written to $($recordPaths.Count) record(s) and staged for the merge commit")
            }
            elseif ($mutations.ExitCode -eq 0)
            {
                $report.Add("verdicts: not written (the records are not tracked files of $Integration)")
            }
        }
        finally
        {
            if (-not $staged)
            {
                foreach ($path in $originals.Keys)
                {
                    [System.IO.File]::WriteAllBytes($path, [byte[]]$originals[$path])
                }
            }
        }

        if ($mutations.ExitCode -ne 0)
        {
            return [pscustomobject]@{ Passed = $false; Line = "mutations $($ids -join ', ') failed"; SummaryPath = $check.SummaryPath; Report = $report.ToArray() }
        }

        $mutationText = "mutations $($ids -join ', ') as expected"
    }

    return [pscustomobject]@{
        Passed = $true
        Line = "full check against $preShort passed (tag merge-$Id); $mutationText"
        SummaryPath = $check.SummaryPath
        Report = $report.ToArray()
    }
}

function Get-IpeLineEndingDigest
{
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Report)
    return , [string[]]@($Report | Where-Object { -not ($_.StartsWith('ok  ') -or $_.StartsWith('new ')) })
}

function Get-IpeReusableDirtyPaths
{
    # Full-check records may include intentionally untracked files whose names are excluded from commits.
    # Only configured Commit.DenyNames are ignored for reuse; denied segments and ordinary untracked files remain dirty.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Paths, [Parameter(Mandatory)][hashtable]$Config)

    return [string[]]@($Paths | Where-Object { -not (Test-IpeDeniedFileName -RelativePath $_ -Config $Config) })
}

function Get-IpeChangedPathsUnder
{
    # Repo-relative '/' paths of every file under a directory that differs from HEAD or is untracked and not ignored.
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$Relative)

    $paths = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $listings = @(
        @('diff', '--name-only', '--no-renames', '-z', 'HEAD', '--', $Relative),
        @('ls-files', '--others', '--exclude-standard', '-z', '--', $Relative)
    )
    foreach ($arguments in $listings)
    {
        foreach ($path in (Split-IpeNul (Invoke-Git -Worktree $Worktree -Arguments ([string[]]$arguments)).StdOut))
        {
            if ($path -and $seen.Add($path))
            {
                $paths.Add($path)
            }
        }
    }

    return , $paths.ToArray()
}

function Get-IpeDeniedPathReasons
{
    # Why a repo-relative '/' path is never committed: a denied path segment, a denied file name, or the log directory.
    param([Parameter(Mandatory)][string]$RelativePath, [Parameter(Mandatory)][hashtable]$Config)

    $reasons = [System.Collections.Generic.List[string]]::new()
    $segments = $RelativePath.Split('/')
    foreach ($deny in @($Config.Commit.DenySegments))
    {
        if (@($segments | Where-Object { $_ -ieq $deny }).Count -gt 0)
        {
            $reasons.Add("$RelativePath has a '$deny' path segment, which is never committed")
        }
    }

    if (Test-IpeDeniedFileName -RelativePath $RelativePath -Config $Config)
    {
        if ($Config.Commit.DenyNames -contains "/$RelativePath") { $reasons.Add("$RelativePath is never committed") }
        else { $reasons.Add("$RelativePath is named $($segments[-1]), which is never committed") }
    }

    $logPrefix = $Config.LogDir.Replace('\', '/').Trim('/') + '/'
    if ($RelativePath.StartsWith($logPrefix, [System.StringComparison]::OrdinalIgnoreCase))
    {
        $reasons.Add("$RelativePath is under the log directory $($Config.LogDir)")
    }

    return , $reasons.ToArray()
}

function Commit-Change
{
    [CmdletBinding(DefaultParameterSetName = 'Message')]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string[]]$Paths,
        [Parameter(Mandatory, ParameterSetName = 'Message')][string]$Message,
        [Parameter(Mandatory, ParameterSetName = 'MessageFile')][string]$MessageFile,
        [string]$Base = 'HEAD',
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    Assert-IpeName -Value $Id -Name 'Id'
    $config = Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath
    $top = Get-IpeTopLevel -Worktree $Worktree
    if ($PSCmdlet.ParameterSetName -eq 'MessageFile')
    {
        Assert-IpeAbsolutePath -Path $MessageFile -Name 'MessageFile'
        $Message = (Read-IpeText -Path $MessageFile).Text
    }

    $text = $Message.Replace("`r`n", "`n").TrimEnd() + "`n"
    $subject = ($text -split "`n", 2)[0]
    $problems = [System.Collections.Generic.List[string]]::new()
    $types = (@($config.Commit.Types) | ForEach-Object { [regex]::Escape($_) }) -join '|'
    if ($subject -cnotmatch "^($types)\(([^)]*)\): \S")
    {
        $problems.Add("the first line '$subject' must be '<type>($Id): <summary>' with type one of $(@($config.Commit.Types) -join ', ')")
    }
    elseif ($Matches[2] -cne $Id)
    {
        $problems.Add("the first line names '$($Matches[2])' but -Id is '$Id'")
    }

    $roots = [string[]]@($top, (Get-IpeNormalPath $Worktree))
    $wanted = [System.Collections.Generic.List[string]]::new()
    $wantedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    # Deletions already staged with git rm: in -Paths and in the commit, but git add has nothing to match them with.
    $stagedDeletions = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $candidates = [System.Collections.Generic.List[string]]::new()
    foreach ($path in $Paths)
    {
        $relative = ConvertTo-IpeRepoPath -Roots $roots -Path $path
        if (-not $relative)
        {
            $problems.Add("$path is outside $top")
            continue
        }

        if (Test-Path -LiteralPath (Join-IpeTreePath -Root $top -Relative $relative) -PathType Container)
        {
            # A directory stands for every changed, deleted or untracked file under it; each one is checked like a listed path.
            $changed = [string[]]@((Get-IpeChangedPathsUnder -Worktree $top -Relative $relative) | Where-Object { $_ })
            if ($changed.Count -eq 0)
            {
                $problems.Add("$relative is a directory with no changes")
            }

            $candidates.AddRange($changed)
        }
        else
        {
            $candidates.Add($relative)
        }
    }

    foreach ($relative in $candidates)
    {
        if (-not $wantedSet.Add($relative))
        {
            continue
        }

        $wanted.Add($relative)
        $problems.AddRange([string[]](Get-IpeDeniedPathReasons -RelativePath $relative -Config $config))

        $full = Join-IpeTreePath -Root $top -Relative $relative
        if (-not (Test-Path -LiteralPath $full -PathType Leaf))
        {
            $tracked = Invoke-Git -Worktree $top -Arguments @('ls-files', '--error-unmatch', '--', $relative) -AllowExitCodes @(0, 1)
            if ($tracked.ExitCode -ne 0)
            {
                $inHead = Invoke-Git -Worktree $top -Arguments @('cat-file', '-e', "HEAD:$relative") -AllowExitCodes @(0, 1, 128)
                if ($inHead.ExitCode -eq 0)
                {
                    [void]$stagedDeletions.Add($relative)
                }
                else
                {
                    $problems.Add("$relative is missing: not in the worktree and not tracked")
                }
            }
        }
    }

    if ($problems.Count -gt 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.CommitRefused' -Message "Commit-Change refused, nothing staged: $($problems -join '; ')" -Category InvalidArgument)
    }

    $preStaged = @((Get-IpeStagedPaths -Worktree $top) | Where-Object { -not $wantedSet.Contains($_) })
    if ($preStaged.Count -gt 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.CommitRefused' -Message "Commit-Change refused, nothing staged: already staged but not in -Paths: $($preStaged -join ', ') (unstage them or list them in -Paths)" -Category InvalidOperation)
    }

    $toAdd = [string[]]@($wanted | Where-Object { -not $stagedDeletions.Contains($_) })
    if ($toAdd.Count -gt 0)
    {
        [void](Invoke-Git -Worktree $top -Arguments ([string[]](@('add', '-A', '--') + $toAdd)))
    }

    $staged = Get-IpeStagedPaths -Worktree $top
    $stagedSet = [System.Collections.Generic.HashSet[string]]::new([string[]]$staged, [System.StringComparer]::OrdinalIgnoreCase)
    $extra = @($staged | Where-Object { -not $wantedSet.Contains($_) })
    $unchanged = @($wanted | Where-Object { -not $stagedSet.Contains($_) })
    if ($extra.Count -gt 0 -or $unchanged.Count -gt 0)
    {
        $parts = @()
        if ($extra.Count -gt 0)
        {
            $parts += "extra staged: $($extra -join ', ')"
        }

        if ($unchanged.Count -gt 0)
        {
            $parts += "no changes in: $($unchanged -join ', ')"
        }

        throw (New-IpeErrorRecord -ErrorId 'Ipe.CommitRefused' -Message "Commit-Change refused, the staged set differs from -Paths ($($parts -join '; ')); the -Paths changes stay staged" -Category InvalidOperation)
    }

    $lineEndings = Test-LineEndings -Worktree $top -Base $Base -Path $wanted.ToArray() -ConfigPath $config.ConfigPath
    if ($lineEndings.ExitCode -ne 0)
    {
        $failures = @($lineEndings.Report | Where-Object { $_ -like 'FAIL *' })
        throw (New-IpeErrorRecord -ErrorId 'Ipe.CommitRefused' -Message "Commit-Change refused, line endings vs ${Base}: $($failures -join '; '); the -Paths changes stay staged. Run: pwsh -NoProfile -File ipe.ps1 Test-LineEndings -Worktree '$top' -Base '$Base' -Path $($wanted -join ',') -Fix" -Category InvalidData)
    }

    $commit = Invoke-IpeCommitMessage -Worktree $top -Message $text -TimeoutSeconds $config.Timeouts.GitSeconds
    $report = [System.Collections.Generic.List[string]]::new()
    $report.AddRange([string[]](Invoke-Git -Worktree $top -Arguments @('log', '-1', '--stat', '--oneline')).Lines)
    $status = (Invoke-Git -Worktree $top -Arguments @('status', '--short')).Lines
    $report.Add($(if ($status.Count -eq 0) { 'status: clean' } else { 'status:' }))
    $report.AddRange([string[]]$status)
    return [pscustomobject]@{
        ExitCode = 0
        Commit = $commit.Sha
        Paths = $wanted.ToArray()
        MessageFile = $commit.MessageFile
        Report = $report.ToArray()
    }
}

function Test-IpeRebaseInProgress
{
    param([Parameter(Mandatory)][string]$Worktree)

    foreach ($name in @('rebase-merge', 'rebase-apply'))
    {
        $path = (Invoke-Git -Worktree $Worktree -Arguments @('rev-parse', '--path-format=absolute', '--git-path', $name)).Lines[0].Trim()
        if (Test-Path -LiteralPath $path)
        {
            return $true
        }
    }

    return $false
}

function Stop-IpeRebase
{
    # Aborts a rebase in progress in Source (if any), then proves nothing moved: Source back on Branch at OrigHead with
    # no rebase in progress, and Integration still at PreTip. Throws Ipe.RebaseAbortFailed with what it saw otherwise.
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][string]$OrigHead,
        [Parameter(Mandatory)][string]$Integration,
        [Parameter(Mandatory)][string]$PreTip,
        [Parameter(Mandatory)][hashtable]$Config,
        [string]$Context = 'after the rebase stopped'
    )

    $aborted = $false
    $abortError = $null
    if (Test-IpeRebaseInProgress -Worktree $Source)
    {
        try
        {
            [void](Invoke-Git -Worktree $Source -Arguments @('rebase', '--abort') -TimeoutSeconds $Config.Timeouts.GitSeconds)
            $aborted = $true
        }
        catch
        {
            $abortError = $_.Exception.Message
        }
    }

    $sourceHead = Get-IpeHead -Worktree $Source
    $branchResult = Invoke-Git -Worktree $Source -Arguments @('symbolic-ref', '--quiet', '--short', 'HEAD') -AllowExitCodes @(0, 1)
    $sourceBranch = if ($branchResult.ExitCode -eq 0 -and $branchResult.Lines.Count -gt 0) { $branchResult.Lines[0].Trim() } else { '(detached HEAD)' }
    $inProgress = Test-IpeRebaseInProgress -Worktree $Source
    $integrationHead = Get-IpeHead -Worktree $Integration
    if ($abortError -or $sourceHead -ne $OrigHead -or $sourceBranch -cne $Branch -or $inProgress -or $integrationHead -ne $PreTip)
    {
        $abortText = if ($abortError) { "git rebase --abort failed ($abortError); " } else { '' }
        $message = "$abortText$Context, $Source is on $sourceBranch at $sourceHead (expected $Branch at $OrigHead), rebase in progress: $inProgress, " +
            "and $Integration is at $integrationHead (expected $PreTip); restore both by hand"
        throw (New-IpeErrorRecord -ErrorId 'Ipe.RebaseAbortFailed' -Message $message -Category InvalidResult)
    }

    $unchanged = "$Branch unchanged at $(Get-IpeShortSha -Worktree $Source -Revision $OrigHead)"
    return $(if ($aborted) { "rebase aborted; $unchanged" } else { $unchanged })
}

function New-IpeRebaseStopError
{
    # The error for a rebase that stopped and was aborted: a conflict (exit 3) when paths were unmerged, else a failure.
    param(
        [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][string]$Onto,
        [Parameter(Mandatory)][string]$OntoShort,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Unmerged,
        [AllowEmptyString()][string]$Output = ''
    )

    if ($Unmerged.Count -gt 0)
    {
        $message = "rebase of $Branch onto $OntoShort conflicted in: $($Unmerged -join ', '); rebase aborted, both branches unchanged. " +
            "In $Source, run ``git rebase $Onto``, resolve, run the full check, and rerun Merge-Ticket -FastForwardOnly"
        return (New-IpeErrorRecord -ErrorId 'Ipe.RebaseConflict' -Message $message -Category ResourceExists)
    }

    return (New-IpeErrorRecord -ErrorId 'Ipe.GitFailed' -Message "rebase of $Branch onto $OntoShort stopped without a conflict: $Output; rebase aborted, both branches unchanged")
}

function Invoke-IpeFastForwardMerge
{
    # Merge-Ticket -FastForwardOnly. Rebases the source branch onto the integration tip, verifies the rebased HEAD in the
    # source tree (the same full-check-record rule as a no-ff merge), then fast-forwards the integration branch to it. A
    # rebase that stops is aborted and verified before the integration tree is touched; nothing is pushed or committed.
    param(
        [Parameter(Mandatory)][string]$Integration,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][string]$Id,
        [string]$Feature,
        [string]$SpecDir,
        [Parameter(Mandatory)][hashtable]$Config,
        [string]$Drive,
        [string]$AuthorizedBase,
        [string]$AuthorizedHead
    )

    $gitSeconds = $Config.Timeouts.GitSeconds
    $integrationBranchResult = Invoke-Git -Worktree $Integration -Arguments @('symbolic-ref', '--quiet', '--short', 'HEAD') -AllowExitCodes @(0, 1)
    if ($integrationBranchResult.ExitCode -ne 0 -or $integrationBranchResult.Lines.Count -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Integration $Integration has a detached HEAD; pass the tree where the integration branch is checked out" -Category InvalidArgument)
    }

    $integrationBranch = $integrationBranchResult.Lines[0].Trim()
    $commonDirectories = foreach ($tree in @($Integration, $Source))
    {
        Get-IpeNormalPath (Invoke-Git -Worktree $tree -Arguments @('rev-parse', '--path-format=absolute', '--git-common-dir')).Lines[0].Trim()
    }

    if (-not (Test-IpeSamePath $commonDirectories[0] $commonDirectories[1]))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Integration $Integration and -Source $Source are not worktrees of one repository" -Category InvalidArgument)
    }

    if (Get-IpeMergeHead -Worktree $Integration)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.MergeInProgress' -Message "a merge is in progress in $Integration; finish or abort it before Merge-Ticket -FastForwardOnly" -Category InvalidOperation)
    }

    if (Test-IpeRebaseInProgress -Worktree $Source)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.RebaseInProgress' -Message "a rebase is in progress in $Source; finish it (git rebase --continue) or abort it (git rebase --abort) first" -Category InvalidOperation)
    }

    foreach ($tree in @($Integration, $Source))
    {
        $dirty = Get-IpeDirtyPaths -Worktree $tree -Config $Config
        if ($dirty.Count -gt 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.DirtyTree' -Message "refusing to fast-forward with $($dirty.Count) changed path(s) in ${tree}: $($dirty -join ', ')" -Category InvalidOperation)
        }
    }

    $preTip = Get-IpeHead -Worktree $Integration
    $origHead = Get-IpeHead -Worktree $Source
    if ($Config.Review.PolicyRoot -and ($preTip -cne $AuthorizedBase -or $origHead -cne $AuthorizedHead))
    {
        throw (New-IpeErrorRecord -ErrorId Ipe.ReviewGateInvalid -Message 'Fast-forward pins moved after review authorization')
    }
    $preShort = Get-IpeShortSha -Worktree $Integration -Revision $preTip
    $origShort = Get-IpeShortSha -Worktree $Source -Revision $origHead
    $merged = Invoke-Git -Worktree $Source -Arguments @('merge-base', '--is-ancestor', $origHead, $preTip) -AllowExitCodes @(0, 1)
    if ($merged.ExitCode -eq 0)
    {
        return [pscustomobject]@{
            ExitCode = 0; Commit = $null; RebasedFrom = $null; Verification = $null; SummaryPath = $null
            Report = [string[]]@("nothing to merge: $Branch at $origShort is already in $integrationBranch at $preShort")
        }
    }

    $report = [System.Collections.Generic.List[string]]::new()
    $stopArguments = @{ Source = $Source; Branch = $Branch; OrigHead = $origHead; Integration = $Integration; PreTip = $preTip; Config = $Config }
    $rebased = $false
    $onTop = Invoke-Git -Worktree $Source -Arguments @('merge-base', '--is-ancestor', $preTip, $origHead) -AllowExitCodes @(0, 1)
    if ($onTop.ExitCode -eq 0)
    {
        $report.Add("already on top of ${preShort}: $Branch at $origShort, no rebase")
    }
    else
    {
        if ($Config.Review.PolicyRoot) { throw (New-IpeErrorRecord -ErrorId Ipe.ReviewGateInvalid -Message 'V2 requires synchronization and review before fast-forward; cannot rebase') }
        $mergeCount = [int](Invoke-Git -Worktree $Source -Arguments @('rev-list', '--merges', '--count', "$preTip..$origHead")).Lines[0].Trim()
        if ($mergeCount -gt 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "$Branch contains $mergeCount merge commit(s) since $preShort; a rebase would drop them. Rebase $Branch onto $preShort by hand, or use Merge-Ticket without -FastForwardOnly" -Category InvalidArgument)
        }

        # Onto the sha, not the branch name, so the target cannot move under the rebase.
        try
        {
            $rebase = Invoke-Git -Worktree $Source -Arguments @('rebase', '--no-autostash', '--no-autosquash', '--no-update-refs', $preTip) -TimeoutSeconds $gitSeconds -AllowExitCodes @(0, 1, 128)
        }
        catch
        {
            if ((Get-IpeErrorId $_) -ne 'Ipe.GitTimeout')
            {
                throw
            }

            $timeout = $_.Exception.Message
            [void](Stop-IpeRebase @stopArguments -Context 'after a rebase timeout')
            throw (New-IpeErrorRecord -ErrorId 'Ipe.GitTimeout' -Message "$timeout; rebase aborted, both branches unchanged" -Category OperationTimeout)
        }

        if ($rebase.ExitCode -ne 0)
        {
            $output = ("$($rebase.StdOut) $($rebase.StdErr)").Trim()
            if (Test-IpeRebaseInProgress -Worktree $Source)
            {
                $unmerged = Get-IpeUnmergedPaths -Worktree $Source
                [void](Stop-IpeRebase @stopArguments)
                throw (New-IpeRebaseStopError -Branch $Branch -Onto $preTip -OntoShort $preShort -Source $Source -Unmerged $unmerged -Output $output)
            }

            [void](Stop-IpeRebase @stopArguments)
            throw (New-IpeErrorRecord -ErrorId 'Ipe.GitFailed' -Message "git rebase $preShort exited $($rebase.ExitCode) in ${Source}: $output; both branches unchanged")
        }

        if (Test-IpeRebaseInProgress -Worktree $Source)
        {
            [void](Stop-IpeRebase @stopArguments)
            throw (New-IpeErrorRecord -ErrorId 'Ipe.GitFailed' -Message "git rebase $preShort exited 0 but left a rebase in progress in $Source; rebase aborted, both branches unchanged")
        }

        $rebased = $true
    }

    $newHead = Get-IpeHead -Worktree $Source
    if ($Config.Review.PolicyRoot -and $newHead -cne $AuthorizedHead) { throw (New-IpeErrorRecord -ErrorId Ipe.ReviewGateInvalid -Message 'Source changed before fast-forward verification') }
    $newShort = Get-IpeShortSha -Worktree $Source -Revision $newHead
    if ($rebased)
    {
        $report.Add("rebased $Branch from $origShort onto ${preShort}: now $newShort")
    }

    if ($Feature)
    {
        $specDirectory = Join-IpeTreePath -Root $Source -Relative $Config.MutationSpecDir.Replace('{feature}', $Feature)
    }
    else
    {
        # The integration copy lacks the ticket's mutation records, so a spec dir inside it maps to the source tree.
        $relative = ConvertTo-IpeRepoPath -Roots @($Integration) -Path $SpecDir
        $specDirectory = if ($null -ne $relative) { Join-IpeTreePath -Root $Source -Relative $relative } else { $SpecDir }
    }

    $verification = Invoke-IpeFastForwardVerification -Source $Source -NewHead $newHead -OrigHead $origHead -PreTip $preTip -Id $Id -SpecDirectory $specDirectory -Config $Config -Drive $Drive
    $report.AddRange([string[]]$verification.Report)
    $rebasedFrom = if ($rebased) { $origHead } else { $null }
    if (-not $verification.Passed)
    {
        $kept = if ($rebased) { "; $Branch stays rebased at $newShort (it was $origShort before the rebase: git reset --hard $origHead in $Source restores it)" } else { '' }
        $report.Add("$integrationBranch untouched at $preShort$kept")
        $report.Add("merge: FAIL ($($verification.Line))")
        return [pscustomobject]@{ ExitCode = 1; Commit = $null; RebasedFrom = $rebasedFrom; Verification = $verification.Line; SummaryPath = $verification.SummaryPath; Report = $report.ToArray() }
    }

    $currentTip = Get-IpeHead -Worktree $Integration
    if ($currentTip -ne $preTip)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.IntegrationMoved' -Message "$integrationBranch moved from $preShort to $(Get-IpeShortSha -Worktree $Integration -Revision $currentTip) during the check; nothing fast-forwarded. Rerun Merge-Ticket -FastForwardOnly" -Category InvalidOperation)
    }

    if ($Config.Review.PolicyRoot -and (Get-IpeHead -Worktree $Source) -cne $AuthorizedHead) { throw (New-IpeErrorRecord -ErrorId Ipe.ReviewGateInvalid -Message 'Source changed during fast-forward verification') }
    # The sha, not the branch, so a commit added to the source branch during the check is not taken.
    $fastForward = Invoke-Git -Worktree $Integration -Arguments @('merge', '--ff-only', $newHead) -TimeoutSeconds $gitSeconds -AllowExitCodes @(0, 1, 128)
    $afterTip = Get-IpeHead -Worktree $Integration
    if ($fastForward.ExitCode -ne 0 -or $afterTip -ne $newHead)
    {
        $detail = ("$($fastForward.StdOut) $($fastForward.StdErr)").Trim()
        throw (New-IpeErrorRecord -ErrorId 'Ipe.GitFailed' -Message "git merge --ff-only $newShort exited $($fastForward.ExitCode) in ${Integration}, which is at ${afterTip}: $detail")
    }

    $report.Add("fast-forwarded $integrationBranch from $preShort to $newShort")
    $report.Add("merge: pass ($($verification.Line))")
    return [pscustomobject]@{ ExitCode = 0; Commit = $newHead; RebasedFrom = $rebasedFrom; Verification = $verification.Line; SummaryPath = $verification.SummaryPath; Report = $report.ToArray() }
}

function Invoke-IpeFastForwardVerification
{
    # Verifies the (rebased) source HEAD in the source tree. A passing, clean full-check record for exactly NewHead needs
    # only the line-ending check; otherwise the full check runs, then the mutations whose files the rebase brought in.
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$NewHead,
        [Parameter(Mandatory)][string]$OrigHead,
        [Parameter(Mandatory)][string]$PreTip,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$SpecDirectory,
        [Parameter(Mandatory)][hashtable]$Config,
        [string]$Drive
    )

    $report = [System.Collections.Generic.List[string]]::new()
    $preShort = Get-IpeShortSha -Worktree $Source -Revision $PreTip
    $newShort = Get-IpeShortSha -Worktree $Source -Revision $NewHead
    $recordPath = Join-Path (Join-IpeTreePath -Root $Source -Relative $Config.LogDir) 'last-full-check.json'
    $record = $null
    $covered = $false
    if (Test-Path -LiteralPath $recordPath -PathType Leaf)
    {
        try
        {
            $record = Read-IpeJsonFile -Path $recordPath -ErrorId 'Ipe.RecordInvalid'
        }
        catch
        {
            if ((Get-IpeErrorId $_) -ne 'Ipe.RecordInvalid')
            {
                throw
            }

            $report.Add("implementer record ${recordPath}: $($_.Exception.Message)")
        }

        if ($record)
        {
            $result = [string](Get-IpeJsonValue $record 'result')
            $head = [string](Get-IpeJsonValue $record 'head')
            $dirtyCount = @(Get-IpeReusableDirtyPaths -Paths @(@(Get-IpeJsonValue $record 'dirtyPaths') | Where-Object { $_ }) -Config $Config).Count
            $covered = $result -eq 'pass' -and $head -eq $NewHead -and $dirtyCount -eq 0
            if (-not $covered)
            {
                $report.Add("implementer record $recordPath does not cover ${newShort}: result '$result', head '$head', $dirtyCount dirty path(s)")
            }
        }
    }
    else
    {
        $report.Add("no implementer record at $recordPath")
    }

    if ($covered)
    {
        $lineEndings = Test-LineEndings -Worktree $Source -Base $PreTip -ConfigPath $Config.ConfigPath
        $report.AddRange([string[]](Get-IpeLineEndingDigest -Report $lineEndings.Report))
        return [pscustomobject]@{
            Passed = ($lineEndings.ExitCode -eq 0)
            Line = "verified by the implementer at $newShort (record $recordPath); line endings checked against $preShort"
            SummaryPath = [string](Get-IpeJsonValue $record 'summaryPath')
            Report = $report.ToArray()
        }
    }

    $checkArguments = @{ Worktree = $Source; Base = $PreTip; Tag = "ff-$Id"; ConfigPath = $Config.ConfigPath }
    if ($Drive)
    {
        $checkArguments.Drive = $Drive
    }

    $check = Invoke-FullCheck @checkArguments
    $report.AddRange([string[]]$check.Report)
    if ($check.ExitCode -ne 0)
    {
        return [pscustomobject]@{ Passed = $false; Line = "full check of $newShort against $preShort failed"; SummaryPath = $check.SummaryPath; Report = $report.ToArray() }
    }

    $changed = [string[]]@()
    if ($NewHead -ne $OrigHead)
    {
        $changed = Split-IpeLines (Invoke-Git -Worktree $Source -Arguments @('-c', 'core.quotepath=false', 'diff', '--name-only', '--no-renames', $OrigHead, $NewHead)).StdOut
    }

    $ids = Get-IpeMergeMutationIds -Directory $SpecDirectory -Tree $Source -Config $Config -Files $changed
    if ($ids.Count -eq 0)
    {
        $report.Add("mutations: none selected ($($changed.Count) file(s) changed by the rebase and no record edits them)")
        $mutationText = 'mutations: none selected'
    }
    else
    {
        $mutationArguments = @{ Worktree = $Source; SpecDir = $SpecDirectory; Only = $ids; Tag = "ff-$Id-mutations"; ConfigPath = $Config.ConfigPath }
        if ($Drive)
        {
            $mutationArguments.Drive = $Drive
        }

        $mutations = Invoke-Mutations @mutationArguments
        $report.AddRange([string[]]$mutations.Report)
        if ($mutations.ExitCode -ne 0)
        {
            return [pscustomobject]@{ Passed = $false; Line = "mutations $($ids -join ', ') failed"; SummaryPath = $check.SummaryPath; Report = $report.ToArray() }
        }

        $mutationText = "mutations $($ids -join ', ') as expected"
    }

    return [pscustomobject]@{
        Passed = $true
        Line = "full check of $newShort against $preShort passed (tag ff-$Id); $mutationText"
        SummaryPath = $check.SummaryPath
        Report = $report.ToArray()
    }
}

function Assert-IpeReviewCoversMerge
{
    # The pin half of the review gate (scripts README "Review gate"): the exported rounds must cover the change
    # Merge-Ticket would land. It compares content, not commit IDs, so a bounded repair round and a Sync-Integration after
    # the last review both pass, while a file changed since the review does not.
    #   Start: a review's patch starts at its base for a bounded repair (git diff base..head) and at the merge base of its
    #   base and head for a full review (git diff base...head).
    #   Chain: walking back from the latest round, a round is anchored when a review in it starts on the integration
    #   branch. Until then every review of a round must have the head the round before it reviewed as its base, and must
    #   start there or, for a full review whose base was rewritten away, at the head of an older round, where the walk
    #   goes on. A bounded repair run whose patch Prepare-Review limited to some files (PatchLimited) is left out of the
    #   chain.
    #   Content: the change that would land runs from the merge base of the integration tip and the source head to the
    #   source head. For every file of it, and of the same range taken for the last reviewed head, the anchoring review's
    #   start, both merge bases and the tip must hold the same content, and so must the reviewed head and the source head.
    #   Each file then lands exactly as the rounds showed it. Files excluded by a review of the chain are left out.
    #   Folders: no path list shows that the integration branch removed or renamed a folder the ticket added a file to,
    #   or added a file to a folder the ticket removed or renamed, yet git's merge moves that file or stops on it, so such
    #   a file counts as changed on the integration branch.
    #   Clean merges: unless -ReviewCleanMerges, the files the integration branch changed up to the integration commit the
    #   source head holds are accepted when the source tree is exactly what git's automatic merge of the last reviewed
    #   head and that commit gives, without a conflict. Both sides were reviewed; their combination is not. Files the
    #   integration branch changed after that commit must still be untouched by the ticket.
    # Throws Ipe.ReviewGateInvalid; returns nothing.
    param(
        [Parameter(Mandatory)][object[]]$Rounds,
        [Parameter(Mandatory)][string]$SourceTree,
        [Parameter(Mandatory)][string]$IntegrationTip,
        [Parameter(Mandatory)][string]$SourceHead,
        [switch]$ReviewCleanMerges
    )

    $fullReview = "a full review of the branch as it is now, cut from the integration tip (Prepare-Review -Base $IntegrationTip -Head <ticket head>, without -PriorRunDir), exported as the next round"
    $numbers = [long[]]@($Rounds | ForEach-Object { [long]$_.Round } | Sort-Object -Unique -Descending)
    $headOf = {
        param([long]$Number)

        $heads = [string[]]@($Rounds | Where-Object { $_.Round -eq $Number } | ForEach-Object { [string](Get-IpeJsonValue (Get-IpeJsonValue $_.Record 'review') 'head_sha') } | Sort-Object -Unique)
        if ($heads.Count -ne 1)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "review round $Number holds reviews of different heads ($($heads -join ', ')); one round reviews one head" -Category InvalidData)
        }

        return $heads[0]
    }
    $mergeBase = {
        param([string]$Left, [string]$Right, [string]$What)

        # 1: no common history. 128: one of them is not a commit of this repository.
        $result = Invoke-Git -Worktree $SourceTree -Arguments @('merge-base', '--all', $Left, $Right) -AllowExitCodes @(0, 1, 128)
        $bases = [string[]]@($result.Lines | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
        if ($result.ExitCode -ne 0 -or $bases.Count -eq 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "${What}: $Left and $Right have no merge base in $SourceTree (one of them is not a commit there, or they share no history); the rounds need $fullReview" -Category InvalidData)
        }

        if ($bases.Count -gt 1)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "${What}: $Left and $Right have $($bases.Count) merge bases (a criss-cross merge), so the reviewed change cannot be told from the change that would merge. Merge the integration tip into the ticket branch (Sync-Integration); the rounds then need $fullReview" -Category InvalidData)
        }

        return $bases[0]
    }

    $reviewedHead = & $headOf $numbers[0]
    foreach ($member in @($Rounds | Where-Object { $_.Round -eq $numbers[0] }))
    {
        $reviewSource = [string](Get-IpeJsonValue (Get-IpeJsonValue $member.Record 'review') 'source_tree')
        if (-not (Test-IpeSamePath $reviewSource $SourceTree))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$($member.Name) reviewed source tree $reviewSource, not the source being merged ($SourceTree)" -Category InvalidData)
        }
    }

    # The chain. $starts collects where the anchoring round's reviews start; $patterns the excludes of the rounds walked.
    $starts = [System.Collections.Generic.List[string]]::new()
    $patterns = [System.Collections.Generic.List[string]]::new()
    $index = 0
    while ($index -lt $numbers.Count)
    {
        $roundHead = if ($index -eq 0) { $reviewedHead } else { & $headOf $numbers[$index] }
        $pending = [System.Collections.Generic.List[object]]::new()
        $partial = $null
        foreach ($member in @($Rounds | Where-Object { $_.Round -eq $numbers[$index] } | Sort-Object -Property Name))
        {
            foreach ($pattern in @($member.Exclude | Where-Object { $_ }))
            {
                if (-not $patterns.Contains($pattern))
                {
                    $patterns.Add($pattern)
                }
            }

            if ($member.PatchLimited)
            {
                # The bounded patch leaves out files of the range (after a sync merge in it), so that run proves nothing
                # about coverage: the full run prepared beside it does.
                if (-not $partial)
                {
                    $partial = $member.Name
                }

                continue
            }

            $repair = [string](Get-IpeJsonValue $member.Record 'kind') -eq 'repair'
            $base = [string](Get-IpeJsonValue (Get-IpeJsonValue $member.Record 'review') 'base_sha')
            $start = $base
            if (-not $repair)
            {
                $start = & $mergeBase $base $roundHead "$($member.Name), base and reviewed head"
            }

            # 128: the start is not a commit of this repository, so it is not on the integration branch either.
            $onIntegration = Invoke-Git -Worktree $SourceTree -Arguments @('merge-base', '--is-ancestor', $start, $IntegrationTip) -AllowExitCodes @(0, 1, 128)
            if ($onIntegration.ExitCode -eq 0)
            {
                if (-not $starts.Contains($start))
                {
                    $starts.Add($start)
                }

                continue
            }

            $pending.Add([pscustomobject]@{ Name = $member.Name; Base = $base; Start = $start })
        }

        if ($starts.Count -gt 0)
        {
            break
        }

        if ($pending.Count -eq 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$partial is a bounded repair review whose patch Prepare-Review limited to the repair's own files (patch_limited in its params.json), so the round counts only with the full run prepared beside it; export that run to the review folder too, or the rounds need $fullReview" -Category InvalidData)
        }

        $earlierHead = if ($index + 1 -lt $numbers.Count) { & $headOf $numbers[$index + 1] } else { $null }
        $resume = $null
        foreach ($item in $pending)
        {
            if (-not $earlierHead)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$($item.Name) reviews from $($item.Base), which is not on the integration branch at $IntegrationTip, and no earlier round reviewed up to it; the rounds need $fullReview" -Category InvalidData)
            }

            if ($item.Base -ne $earlierHead)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$($item.Name) reviews from $($item.Base), which is neither the head round $($numbers[$index + 1]) reviewed ($earlierHead) nor on the integration branch at $IntegrationTip, so the commits before it are unreviewed; prepare the repair review from the last reviewed head, or the rounds need $fullReview" -Category InvalidData)
            }

            $continues = $index + 1
            if ($item.Start -ne $item.Base)
            {
                # A full review whose base was rewritten away (an amended or rebased fix): its patch starts further
                # back. It continues the older round that reviewed exactly up to that start, if there is one.
                $continues = $null
                for ($older = $index + 2; $older -lt $numbers.Count -and $null -eq $continues; $older++)
                {
                    if ((& $headOf $numbers[$older]) -eq $item.Start)
                    {
                        $continues = $older
                    }
                }

                if ($null -eq $continues)
                {
                    throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$($item.Name) is a full review whose base $($item.Base) is not an ancestor of the head it reviewed, so its patch starts at $($item.Start), where no round ended; the rounds need $fullReview" -Category InvalidData)
                }
            }

            if ($null -eq $resume -or $continues -lt $resume)
            {
                $resume = $continues
            }
        }

        # Each review of the round is complete from its start, so the walk goes on at the nearest round one continues.
        $index = $resume
    }

    foreach ($pattern in $patterns)
    {
        try
        {
            [void]('' -like $pattern)
        }
        catch
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "a review of this ticket recorded the exclude '$pattern', which is not a valid wildcard pattern, so the gate cannot tell which files it left out; the rounds need $fullReview" -Category InvalidData)
        }
    }

    $reviewedBase = & $mergeBase $IntegrationTip $reviewedHead 'the integration tip and the last reviewed head'
    $landingBase = if ($reviewedHead -eq $SourceHead) { $reviewedBase } else { & $mergeBase $IntegrationTip $SourceHead 'the integration tip and the source head' }
    if ($reviewedHead -eq $SourceHead -and $reviewedBase -eq $IntegrationTip -and $starts.Contains($IntegrationTip))
    {
        # The review starts at the tip and ends at the source head, which holds the tip: nothing can have moved.
        return
    }

    $excluded = [string[]]$patterns.ToArray()
    $changed = {
        param([string]$From, [string]$To)

        if ($From -eq $To)
        {
            return
        }

        $names = Split-IpeNul (Invoke-Git -Worktree $SourceTree -Arguments @('diff', '--name-only', '--no-renames', '--ignore-submodules=none', '-z', $From, $To)).StdOut
        $names | Where-Object { -not (Test-IpeReviewExcluded -Path $_ -Patterns $excluded) }
    }
    $list = {
        param([string[]]$Names)

        if ($Names.Count -le 10) { $Names -join ', ' } else { "$($Names[0..9] -join ', ') and $($Names.Count - 10) more" }
    }

    # With no commit after the last review, the source head's range is the reviewed head's.
    $covered = [System.Collections.Generic.HashSet[string]]::new([string[]]@(& $changed $reviewedBase $reviewedHead), [System.StringComparer]::Ordinal)
    if ($reviewedHead -ne $SourceHead)
    {
        $covered.UnionWith([string[]]@(& $changed $landingBase $SourceHead))
    }

    # Folders: git's merge moves a file added in a folder that the other side removed to where that folder's files went
    # (directory rename detection), or stops on it, so no path list of either side names that file. A file of the
    # ticket's change under a folder that holds files at From and none at To therefore counts as changed between them.
    # $folders collects the outermost such folder of each file, for the message.
    $parents = {
        param([string]$Path)

        for ($at = $Path.LastIndexOf('/'); $at -gt 0; $at = $Path.LastIndexOf('/', $at - 1))
        {
            $Path.Substring(0, $at)
        }
    }
    $folders = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::Ordinal)
    $emptied = {
        param([string]$From, [string]$To)

        if ($From -eq $To)
        {
            return
        }

        $gone = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($path in (Split-IpeNul (Invoke-Git -Worktree $SourceTree -Arguments @('diff', '--name-only', '--no-renames', '--diff-filter=D', '-z', $From, $To)).StdOut))
        {
            $gone.UnionWith([string[]]@(& $parents $path))
        }

        $inside = [string[]]@($covered | Where-Object { @(& $parents $_ | Where-Object { $gone.Contains($_) }).Count -gt 0 })
        if ($inside.Count -eq 0)
        {
            return
        }

        # A folder that still holds a file at To was not removed, so git moves nothing out of it.
        $kept = Split-IpeNul (Invoke-Git -Worktree $SourceTree -Arguments @('ls-tree', '-r', '-d', '--name-only', '-z', '--full-tree', $To)).StdOut
        $gone.ExceptWith([string[]]@($kept))
        foreach ($name in $inside)
        {
            $removed = [string[]]@(& $parents $name | Where-Object { $gone.Contains($_) })
            if ($removed.Count -gt 0)
            {
                [void]$folders.Add($removed[-1])
                $name
            }
        }
    }

    # The other direction: a file the integration branch added between From and To under a folder that the ticket's
    # change from TicketFrom to TicketTo removed. git's merge moves that file to where the ticket's files of the folder
    # went, or stops on it, so no round showed where or as what it lands. Such a file counts as changed between From and
    # To. $vacated collects the outermost such folder of each file, for the message.
    $vacated = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::Ordinal)
    $stranded = {
        param([string]$TicketFrom, [string]$TicketTo, [string]$From, [string]$To)

        if ($TicketFrom -eq $TicketTo -or $From -eq $To)
        {
            return
        }

        $gone = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($path in (Split-IpeNul (Invoke-Git -Worktree $SourceTree -Arguments @('diff', '--name-only', '--no-renames', '--diff-filter=D', '-z', $TicketFrom, $TicketTo)).StdOut))
        {
            $gone.UnionWith([string[]]@(& $parents $path))
        }

        if ($gone.Count -eq 0)
        {
            return
        }

        $added = Split-IpeNul (Invoke-Git -Worktree $SourceTree -Arguments @('diff', '--name-only', '--no-renames', '--diff-filter=A', '-z', $From, $To)).StdOut
        $inside = [string[]]@($added | Where-Object { -not (Test-IpeReviewExcluded -Path $_ -Patterns $excluded) -and @(& $parents $_ | Where-Object { $gone.Contains($_) }).Count -gt 0 })
        if ($inside.Count -eq 0)
        {
            return
        }

        # A folder that still holds a file at TicketTo was not removed by the ticket.
        $kept = Split-IpeNul (Invoke-Git -Worktree $SourceTree -Arguments @('ls-tree', '-r', '-d', '--name-only', '-z', '--full-tree', $TicketTo)).StdOut
        $gone.ExceptWith([string[]]@($kept))
        foreach ($name in $inside)
        {
            $removed = [string[]]@(& $parents $name | Where-Object { $gone.Contains($_) })
            if ($removed.Count -gt 0)
            {
                [void]$vacated.Add($removed[-1])
                $name
            }
        }
    }

    # Before: the anchoring review's start, the two merge bases and the tip. One anchoring review that started where the
    # reviewed head's merge base is suffices; without one, report the first.
    $startDrift = $null
    foreach ($start in $starts)
    {
        $drift = [string[]]@(@(& $changed $start $reviewedBase) | Where-Object { $covered.Contains($_) })
        if ($null -eq $startDrift -or $drift.Count -eq 0)
        {
            $startDrift = $drift
        }

        if ($drift.Count -eq 0)
        {
            break
        }
    }

    # Held: what the integration branch changed between the reviewed head's merge base and the integration commit the
    # source head holds. Ahead: what it changed after that commit. After: the last reviewed head and the source head.
    # Relocated: files of the ticket in a folder the integration branch removed before that commit, and files the
    # integration branch added before it to a folder the reviewed change removed, which the sync merge moved or stopped
    # on; no clean merge accepts them.
    $held = [string[]]@(@(& $changed $reviewedBase $landingBase) | Where-Object { $covered.Contains($_) } | Sort-Object -Unique -CaseSensitive)
    $ahead = [string[]]@(@(@(& $changed $landingBase $IntegrationTip) + @(& $emptied $landingBase $IntegrationTip) | Where-Object { $covered.Contains($_) }) + @(& $stranded $landingBase $SourceHead $landingBase $IntegrationTip) | Sort-Object -Unique -CaseSensitive)
    $relocated = [string[]]@(@(& $emptied $reviewedBase $landingBase) + @(& $stranded $reviewedBase $reviewedHead $reviewedBase $landingBase))
    $late = [string[]]@(@(& $changed $reviewedHead $SourceHead) | Where-Object { $covered.Contains($_) } | Sort-Object -Unique -CaseSensitive)

    # Clean merges: the source tree against git's own merge of the last reviewed head and the integration commit the
    # source head holds. A file ahead of that commit is never judged, so what lands for a judged file is the source's.
    $judged = $false
    $unjudged = ''
    if (-not $ReviewCleanMerges -and $held.Count -gt 0 -and @($startDrift).Count -eq 0)
    {
        # The merge must start where the gate's own comparison does. merge-tree writes the merged tree, then the
        # conflicted files; exit 1 means conflicts, and a git older than 2.38 has no --write-tree.
        $inLine = Invoke-Git -Worktree $SourceTree -Arguments @('merge-base', '--is-ancestor', $reviewedBase, $landingBase) -AllowExitCodes @(0, 1)
        if ($inLine.ExitCode -eq 0)
        {
            $merge = Invoke-Git -Worktree $SourceTree -Arguments @('merge-tree', '--write-tree', '--name-only', '--no-messages', '-z', $reviewedHead, $landingBase) -AllowExitCodes @(0, 1, 128, 129)
            $unjudged = ", and git could not compute its automatic merge of the last reviewed head $reviewedHead and $landingBase to compare them with (git merge-tree --write-tree, git 2.38 or later)"
        }
        else
        {
            $merge = $null
            $unjudged = ", and the source head holds $landingBase, which does not contain $reviewedBase where the reviewed change starts, so there is no automatic merge to compare them with"
        }

        $mergeNames = [string[]]@()
        if ($merge -and $merge.ExitCode -in @(0, 1))
        {
            $mergeNames = Split-IpeNul $merge.StdOut
        }

        if ($mergeNames.Count -gt 0 -and $mergeNames[0] -match '^[0-9a-f]{40,64}$')
        {
            # Every path that is conflicted or differs from the merged tree, not only the files listed above: git
            # follows renames, so a hand edit can sit at a path the integration branch never touched.
            $unlike = [System.Collections.Generic.HashSet[string]]::new([string[]]@($mergeNames | Select-Object -Skip 1), [System.StringComparer]::Ordinal)
            $unlike.UnionWith([string[]]@(& $changed $mergeNames[0] $SourceHead))

            # A file only a later commit changed keeps its own message below; every other path is a merge that is not
            # git's.
            $merged = [System.Collections.Generic.HashSet[string]]::new([string[]]@($held), [System.StringComparer]::Ordinal)
            $later = [System.Collections.Generic.HashSet[string]]::new([string[]]@($late), [System.StringComparer]::Ordinal)
            $held = [string[]]@($unlike | Where-Object { -not (Test-IpeReviewExcluded -Path $_ -Patterns $excluded) -and ($merged.Contains($_) -or -not $later.Contains($_)) } | Sort-Object -CaseSensitive)
            $late = [string[]]@($late | Where-Object { $unlike.Contains($_) -and -not $merged.Contains($_) })
            $judged = $true
            $unjudged = ''
        }
    }

    if ($judged -and $held.Count -gt 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "the review does not cover what would merge: the integration branch differs from where the review started in file(s) the ticket changes: $(& $list $held), and the source head does not hold git's automatic merge of the last reviewed head $reviewedHead and $landingBase for them (a conflict resolved by hand, or an edit after the merge). The rounds need $fullReview" -Category InvalidData)
    }

    $moved = [string[]]@(@($startDrift) + @($held) + @($ahead) + @($relocated) | Where-Object { $_ } | Sort-Object -Unique -CaseSensitive)
    if ($moved.Count -gt 0)
    {
        # Only files ahead of the source are left: merging the tip in is all a clean merge needs. A file in a removed
        # folder always needs a review.
        $remedy = "With the integration tip merged into the ticket branch (Sync-Integration, or a rebase onto it), the rounds need $fullReview"
        if (-not $ReviewCleanMerges -and @($startDrift).Count -eq 0 -and $held.Count -eq 0 -and $folders.Count -eq 0 -and $vacated.Count -eq 0)
        {
            $remedy = "Merge the integration tip into the ticket branch (Sync-Integration, or a rebase onto it): a file git merges there without a conflict, and that nobody edits afterwards, is accepted as it is; for any other file the rounds need $fullReview"
        }

        $folderNote = if ($folders.Count -gt 0) { "; the integration branch removed or renamed the folder(s) $(& $list ([string[]]@($folders))) holding file(s) the ticket changes, so git's merge moves those files or stops on them" } else { '' }
        if ($vacated.Count -gt 0)
        {
            $folderNote += "; the ticket removed or renamed the folder(s) $(& $list ([string[]]@($vacated))), and the integration branch added file(s) there, so git's merge moves those files or stops on them"
        }
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "the review does not cover what would merge: the integration branch differs from where the review started in file(s) the ticket changes: $(& $list $moved)$unjudged$folderNote. $remedy" -Category InvalidData)
    }

    if ($late.Count -gt 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "the review does not cover what would merge: file(s) the ticket changes differ between the last reviewed head $reviewedHead and the source head: $(& $list $late). Review them and export the next round: a bounded repair review from that head (Prepare-Review -PriorRunDir) when it has finding IDs to check, otherwise $fullReview" -Category InvalidData)
    }
}

function Test-IpeReviewGate
{
    # The review gate of Merge-Ticket -ReviewDir (scripts README "Review gate"). Reads the <n>[-<label>].gate.json files
    # Export-ReviewFindings wrote; returns the pass line, or throws Ipe.ReviewGateOpen / Ipe.ReviewGateInvalid.
    param(
        [Parameter(Mandatory)][string]$ReviewDir,
        [string]$FollowUpTicket,
        [string]$SourceTree,
        [string]$IntegrationTip,
        [string]$SourceHead,
        [switch]$ReviewCleanMerges
    )

    $validatePins = [bool]($SourceTree -or $IntegrationTip -or $SourceHead)
    if ($validatePins -and (-not $SourceTree -or -not $IntegrationTip -or -not $SourceHead))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message 'review gate pin validation needs SourceTree, IntegrationTip and SourceHead' -Category InvalidArgument)
    }

    $rounds = [System.Collections.Generic.List[object]]::new()
    foreach ($path in [System.IO.Directory]::GetFiles($ReviewDir, '*.gate.json'))
    {
        $name = [System.IO.Path]::GetFileName($path)
        $match = [regex]::Match($name, '^(\d+)(-[A-Za-z0-9._-]+)?\.gate\.json$')
        $round = [long]0
        if (-not $match.Success -or -not [long]::TryParse($match.Groups[1].Value, [ref]$round))
        {
            continue
        }

        $record = Read-IpeJsonFile -Path $path -ErrorId 'Ipe.ReviewGateInvalid'
        if ((Get-IpeJsonValue $record 'version') -ne 1 -or $null -eq $record.PSObject.Properties['findings'])
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$path is not a version 1 review gate file with a 'findings' list; export the round again with Export-ReviewFindings" -Category InvalidData)
        }

        $exclude = [string[]]@()
        $patchLimited = $false
        if ($validatePins)
        {
            $review = Get-IpeJsonValue $record 'review'
            $requiredPins = @('base_sha', 'head_sha', 'source_tree', 'context_path', 'patch_path', 'patch_sha256')
            foreach ($pinName in $requiredPins)
            {
                if (-not (Get-IpeJsonValue $review $pinName))
                {
                    throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$path has no review.$pinName pin; export the round again with Export-ReviewFindings" -Category InvalidData)
                }
            }

            $runDir = [string](Get-IpeJsonValue $record 'runDir')
            if (-not $runDir -or -not (Test-Path -LiteralPath $runDir -PathType Container))
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$path points to missing review run $runDir" -Category ObjectNotFound)
            }

            $paramsPath = Join-Path $runDir 'params.json'
            if (-not (Test-Path -LiteralPath $paramsPath -PathType Leaf))
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$path review run has no params.json: $paramsPath" -Category ObjectNotFound)
            }

            $params = Read-IpeJsonFile -Path $paramsPath -ErrorId 'Ipe.ReviewGateInvalid'
            $paramSource = [string](Get-IpeJsonValue $params 'source_tree')
            if (-not $paramSource) { $paramSource = [string](Get-IpeJsonValue $params 'repo_dir') }
            $paramBase = [string](Get-IpeJsonValue $params 'base_sha')
            $paramHead = [string](Get-IpeJsonValue $params 'head_sha')
            $paramContext = [string](Get-IpeJsonValue $params 'context_path')
            if (-not $paramSource -or -not $paramBase -or -not $paramHead -or -not $paramContext)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$paramsPath lacks the review source/base/head/context pins" -Category InvalidData)
            }

            $paramDiff = Get-IpeJsonValue $params 'diff'
            $exclude = [string[]]@(Get-IpeJsonValue $paramDiff 'exclude' | Where-Object { $_ })
            if ([string](Get-IpeJsonValue $params 'target_kind') -eq 'repair')
            {
                # Prepare-Review records patch_limited. A run prepared before it did can only have been limited as the
                # bounded run of an escalated repair, so without the field that is what counts.
                $limitedValue = Get-IpeJsonValue $params 'patch_limited'
                $patchLimited = if ($null -ne $limitedValue) { [bool]$limitedValue } else { [bool][string](Get-IpeJsonValue $params 'escalation') }
            }
            $paramPatch = if ([string](Get-IpeJsonValue $params 'target_kind') -eq 'repair') { [string](Get-IpeJsonValue $params 'patch_path') } else { [string](Get-IpeJsonValue $paramDiff 'path') }
            $paramHash = [string](Get-IpeJsonValue $params 'patch_sha256')
            if (-not $paramHash -and $paramPatch -and (Test-Path -LiteralPath $paramPatch -PathType Leaf))
            {
                $paramHash = (Get-FileHash -LiteralPath $paramPatch -Algorithm SHA256).Hash.ToUpperInvariant()
            }
            if (-not $paramPatch -or -not $paramHash)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$paramsPath lacks the review patch/hash pins" -Category InvalidData)
            }

            $comparisons = @(
                @{ Name = 'base_sha'; Gate = [string](Get-IpeJsonValue $review 'base_sha'); Params = [string](Get-IpeJsonValue $params 'base_sha') }
                @{ Name = 'head_sha'; Gate = [string](Get-IpeJsonValue $review 'head_sha'); Params = [string](Get-IpeJsonValue $params 'head_sha') }
                @{ Name = 'source_tree'; Gate = Get-IpeNormalPath ([string](Get-IpeJsonValue $review 'source_tree')); Params = Get-IpeNormalPath $paramSource }
                @{ Name = 'context_path'; Gate = Get-IpeNormalPath ([string](Get-IpeJsonValue $review 'context_path')); Params = Get-IpeNormalPath ([string](Get-IpeJsonValue $params 'context_path')) }
                @{ Name = 'patch_path'; Gate = Get-IpeNormalPath ([string](Get-IpeJsonValue $review 'patch_path')); Params = Get-IpeNormalPath $paramPatch }
                @{ Name = 'patch_sha256'; Gate = ([string](Get-IpeJsonValue $review 'patch_sha256')).ToUpperInvariant(); Params = $paramHash.ToUpperInvariant() }
            )
            foreach ($comparison in $comparisons)
            {
                if ($comparison.Gate -ne $comparison.Params)
                {
                    throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$path review.$($comparison.Name) does not match params.json ($($comparison.Gate) versus $($comparison.Params))" -Category InvalidData)
                }
            }

            $contextPath = [string](Get-IpeJsonValue $review 'context_path')
            $patchPath = [string](Get-IpeJsonValue $review 'patch_path')
            foreach ($pin in @(
                    @{ Name = 'context_path'; Path = $contextPath }
                    @{ Name = 'patch_path'; Path = $patchPath }))
            {
                if (-not (Test-Path -LiteralPath $pin.Path -PathType Leaf))
                {
                    throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$path review.$($pin.Name) is missing: $($pin.Path)" -Category ObjectNotFound)
                }
            }

            $actualHash = (Get-FileHash -LiteralPath $patchPath -Algorithm SHA256).Hash.ToUpperInvariant()
            if ($actualHash -ne ([string](Get-IpeJsonValue $review 'patch_sha256')).ToUpperInvariant())
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "$path review.patch_sha256 does not match $patchPath" -Category InvalidData)
            }
        }

        $rounds.Add([pscustomobject]@{ Round = $round; Name = $name; Record = $record; Exclude = $exclude; PatchLimited = $patchLimited })
    }

    if ($rounds.Count -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "no review gate file (<n>[-<label>].gate.json) in $ReviewDir; export each review round with Export-ReviewFindings -Out $ReviewDir\<n>.md" -Category ObjectNotFound)
    }

    $latest = ($rounds | Measure-Object -Property Round -Maximum).Maximum
    if ($validatePins)
    {
        Assert-IpeReviewCoversMerge -Rounds $rounds.ToArray() -SourceTree $SourceTree -IntegrationTip $IntegrationTip -SourceHead $SourceHead -ReviewCleanMerges:$ReviewCleanMerges
    }

    # An item is a blocking or decide finding, or a check that is not RESOLVED. It stays open until a check for the same
    # ID in a later round number exists; that check then decides (RESOLVED closes it, any other verdict is itself an
    # item). So an ID a later round leaves out is carried forward, and a reused ID in a later round is a new item.
    $items = [System.Collections.Generic.List[object]]::new()
    $laterChecks = [System.Collections.Generic.List[object]]::new()
    $followUp = [System.Collections.Generic.List[string]]::new()
    $deferred = 0
    foreach ($round in ($rounds | Sort-Object -Property Round, Name))
    {
        foreach ($finding in @(Get-IpeJsonValue $round.Record 'findings' | Where-Object { $null -ne $_ }))
        {
            $id = [string](Get-IpeJsonValue $finding 'id')
            $gate = [string](Get-IpeJsonValue $finding 'gate')
            if ($gate -eq 'follow-up' -and -not $followUp.Contains($id))
            {
                $followUp.Add($id)
            }

            if ($gate -in @('blocking', 'decide'))
            {
                $items.Add([pscustomobject]@{ Round = $round.Round; Id = ($id -replace '^.*:', ''); Text = "$id ($gate, $($round.Name))" })
            }
            elseif ($round.Round -eq $latest -and $gate -eq 'deferred')
            {
                $deferred++
            }
        }

        foreach ($check in @(Get-IpeJsonValue $round.Record 'checks' | Where-Object { $null -ne $_ }))
        {
            $checkId = [string](Get-IpeJsonValue $check 'id')
            $verdict = [string](Get-IpeJsonValue $check 'verdict')
            $laterChecks.Add([pscustomobject]@{ Round = $round.Round; Id = ($checkId -replace '^.*:', '') })
            if ($verdict -ne 'RESOLVED')
            {
                $items.Add([pscustomobject]@{ Round = $round.Round; Id = ($checkId -replace '^.*:', ''); Text = "$checkId (check $(if ($verdict) { $verdict } else { 'without a verdict' }), $($round.Name))" })
            }
        }
    }

    # A check pairs with the still-open items of the most recent earlier round that holds its ID, so one check never closes a
    # reused ID's older item too. IDs compare by the part after the last ':' (repair IDs such as medium-1:C1 name C1).
    $closed = [System.Collections.Generic.HashSet[object]]::new()
    foreach ($check in $laterChecks)
    {
        $earlier = @($items | Where-Object { $_.Round -lt $check.Round -and $_.Id -eq $check.Id -and -not $closed.Contains($_) })
        if ($earlier.Count -gt 0)
        {
            $newest = ($earlier | Measure-Object -Property Round -Maximum).Maximum
            foreach ($item in ($earlier | Where-Object { $_.Round -eq $newest }))
            {
                [void]$closed.Add($item)
            }
        }
    }

    $open = [System.Collections.Generic.List[string]]::new()
    foreach ($item in $items)
    {
        if (-not $closed.Contains($item))
        {
            $open.Add($item.Text)
        }
    }

    $problems = [System.Collections.Generic.List[string]]::new()
    if ($open.Count -gt 0)
    {
        $problems.Add("$($open.Count) open item(s) after round ${latest}: $($open -join ', ')")
    }

    if ($followUp.Count -gt 0 -and -not $FollowUpTicket)
    {
        $problems.Add("test-coverage finding(s) $($followUp -join ', ') have no follow-up ticket; file one and pass it as -FollowUpTicket")
    }

    if ($problems.Count -gt 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateOpen' -Message "review gate in ${ReviewDir}: $($problems -join '; '). Nothing merged" -Category InvalidOperation)
    }

    $followUpText = if ($FollowUpTicket) { $FollowUpTicket } else { 'none needed' }
    return "review gate: pass (round $latest, $deferred deferred, follow-up $followUpText)"
}

function Merge-Ticket
{
    [CmdletBinding(DefaultParameterSetName = 'Feature')]
    param(
        [Parameter(Mandatory)][string]$Integration,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory, ParameterSetName = 'Feature')][string]$Feature,
        [Parameter(Mandatory, ParameterSetName = 'SpecDir')][string]$SpecDir,
        [switch]$Continue,
        [switch]$FastForwardOnly,
        [string]$ReviewDir,
        [string]$FollowUpTicket,
        [string]$Drive,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Integration -Name 'Integration'
    Assert-IpeAbsolutePath -Path $Source -Name 'Source'
    Assert-IpeName -Value $Id -Name 'Id'
    if ($ReviewDir)
    {
        Assert-IpeAbsolutePath -Path $ReviewDir -Name 'ReviewDir'
        if (-not (Test-Path -LiteralPath $ReviewDir -PathType Container))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-ReviewDir $ReviewDir is not a directory" -Category InvalidArgument)
        }
    }

    if ($FollowUpTicket)
    {
        if (-not $ReviewDir)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-FollowUpTicket needs -ReviewDir: the follow-up ticket answers the review gate' -Category InvalidArgument)
        }

        if ($FollowUpTicket -match '[\r\n]')
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-FollowUpTicket must be a single line naming the tracker ticket' -Category InvalidArgument)
        }

        $FollowUpTicket = $FollowUpTicket.Trim()
    }

    if ($FastForwardOnly -and $Continue)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-FastForwardOnly takes no -Continue: a rebase conflict is aborted, so there is nothing to continue' -Category InvalidArgument)
    }

    $integrationTree = Get-IpeTopLevel -Worktree $Integration
    $sourceTree = Get-IpeTopLevel -Worktree $Source
    if (Test-IpeSamePath $integrationTree $sourceTree)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Integration and -Source are the same tree: $integrationTree" -Category InvalidArgument)
    }

    $config = Resolve-IpeConfig -Worktree $integrationTree -ConfigPath $ConfigPath
    if ($config.Review.PolicyRoot)
    {
        $expectedDir = Join-Path $config.Review.PolicyRoot 'reviews' $Id
        if (!$ReviewDir -or !(Test-IpeSamePath $expectedDir $ReviewDir))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message "V2 requires -ReviewDir $expectedDir")
        }
    }
    if ($config.Review.RequireGate -and -not $ReviewDir)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "config $($config.ConfigPath) sets Review.RequireGate: pass -ReviewDir <run dir>\reviews\<NN> so the review gate runs. Nothing merged" -Category InvalidArgument)
    }

    if ($PSCmdlet.ParameterSetName -eq 'Feature')
    {
        Assert-IpeName -Value $Feature -Name 'Feature'
        $specDirectory = Join-IpeTreePath -Root $integrationTree -Relative $config.MutationSpecDir.Replace('{feature}', $Feature)
    }
    else
    {
        Assert-IpeAbsolutePath -Path $SpecDir -Name 'SpecDir'
        $specDirectory = Get-IpeNormalPath $SpecDir
    }

    $branchResult = Invoke-Git -Worktree $sourceTree -Arguments @('symbolic-ref', '--quiet', '--short', 'HEAD') -AllowExitCodes @(0, 1)
    if ($branchResult.ExitCode -ne 0 -or $branchResult.Lines.Count -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Source $sourceTree has a detached HEAD; check out the ticket branch" -Category InvalidArgument)
    }

    $branch = $branchResult.Lines[0].Trim()
    $sourceHead = Get-IpeHead -Worktree $sourceTree
    $integrationTip = Get-IpeHead -Worktree $integrationTree
    $gateLine = if ($config.Review.PolicyRoot)
    {
        $gate = Test-ReviewGate -ReviewDir $ReviewDir -Worktree $sourceTree -Base $integrationTip -Head $sourceHead -Id $Id -Checkpoint ticket -ConfigPath $config.ConfigPath -FollowUpTicket $FollowUpTicket
        $gate.Report
    }
    elseif ($ReviewDir) { Test-IpeReviewGate -ReviewDir (Get-IpeNormalPath $ReviewDir) -FollowUpTicket $FollowUpTicket -SourceTree $sourceTree -IntegrationTip $integrationTip -SourceHead $sourceHead -ReviewCleanMerges:$config.Review.ReviewCleanMerges }
    if ($FastForwardOnly)
    {
        $fastForwardArguments = @{ Integration = $integrationTree; Source = $sourceTree; Branch = $branch; Id = $Id; Config = $config; Drive = $Drive }
        if ($PSCmdlet.ParameterSetName -eq 'Feature')
        {
            $fastForwardArguments.Feature = $Feature
        }
        else
        {
            $fastForwardArguments.SpecDir = $specDirectory
        }

        $fastForward = Invoke-IpeFastForwardMerge @fastForwardArguments -AuthorizedBase $integrationTip -AuthorizedHead $sourceHead
        if ($gateLine)
        {
            $fastForward.Report = [string[]](@($gateLine) + @($fastForward.Report))
        }

        return $fastForward
    }

    $sourceShort = Get-IpeHead -Worktree $sourceTree -Short
    $mergeHead = Get-IpeMergeHead -Worktree $integrationTree
    $gitSeconds = $config.Timeouts.GitSeconds
    $report = [System.Collections.Generic.List[string]]::new()
    if ($gateLine)
    {
        $report.Add($gateLine)
    }

    if ($Continue)
    {
        if (-not $mergeHead)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.NoMergeInProgress' -Message "no merge in progress in $integrationTree; run Merge-Ticket without -Continue" -Category InvalidOperation)
        }

        if ($mergeHead -ne $sourceHead)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "the merge in progress is of $mergeHead, but $branch is at $sourceHead" -Category InvalidArgument)
        }

        $conflicts = Get-IpeUnmergedPaths -Worktree $integrationTree
        if ($conflicts.Count -gt 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.MergeConflict' -Message "still conflicted: $($conflicts -join ', '). Resolve each conflict by hand, stage it, then run Merge-Ticket -Continue" -Category ResourceExists)
        }

        $unstaged = Get-IpeDirtyPaths -Worktree $integrationTree -Config $config -UnstagedOnly
        if ($unstaged.Count -gt 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.DirtyTree' -Message "unstaged or untracked changes during the merge: $($unstaged -join ', '). Stage the resolution (or remove the files), then run Merge-Ticket -Continue" -Category InvalidOperation)
        }

        $preTip = Get-IpeHead -Worktree $integrationTree
        $report.Add("continuing the merge of $branch at $sourceShort into $integrationTree")
    }
    else
    {
        if ($mergeHead)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.MergeInProgress' -Message "a merge is already in progress in $integrationTree; resolve it and run Merge-Ticket -Continue, or git merge --abort" -Category InvalidOperation)
        }

        $dirty = Get-IpeDirtyPaths -Worktree $integrationTree -Config $config
        if ($dirty.Count -gt 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.DirtyTree' -Message "refusing to merge into a tree with $($dirty.Count) changed path(s): $($dirty -join ', ')" -Category InvalidOperation)
        }

        $preTip = Get-IpeHead -Worktree $integrationTree
        $mergeTarget = if ($config.Review.PolicyRoot)
        {
            if ($preTip -cne $integrationTip -or (Get-IpeHead -Worktree $sourceTree) -cne $sourceHead) { throw (New-IpeErrorRecord -ErrorId Ipe.ReviewGateInvalid -Message 'Merge pins moved after authorization') }
            $sourceHead
        }
        else { $branch }
        $merge = Invoke-Git -Worktree $integrationTree -Arguments @('merge', '--no-ff', '--no-commit', $mergeTarget) -AllowExitCodes @(0, 1, 2, 128) -TimeoutSeconds $gitSeconds
        $mergeHead = Get-IpeMergeHead -Worktree $integrationTree
        if ($merge.ExitCode -ne 0)
        {
            $conflicts = Get-IpeUnmergedPaths -Worktree $integrationTree
            if ($mergeHead -and $conflicts.Count -gt 0)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.MergeConflict' -Message "merge of $branch into $integrationTree stopped with conflicts in: $($conflicts -join ', '). Resolve each conflict by hand, stage the resolution, then run Merge-Ticket -Continue (or git merge --abort)" -Category ResourceExists)
            }

            if ($mergeHead)
            {
                [void](Undo-IpeMerge -Worktree $integrationTree -PreTip $preTip)
            }

            $detail = ("$($merge.StdOut) $($merge.StdErr)").Trim()
            throw (New-IpeErrorRecord -ErrorId 'Ipe.GitFailed' -Message "git merge --no-ff --no-commit $branch exited $($merge.ExitCode) in ${integrationTree}: $detail")
        }

        if (-not $mergeHead)
        {
            return [pscustomobject]@{ ExitCode = 0; Commit = $null; Verification = $null; SummaryPath = $null; Report = [string[]]@("nothing to merge: $branch at $sourceShort is already in $integrationTree") }
        }

        $report.Add("merging $branch at $sourceShort into $integrationTree at $(Get-IpeShortSha -Worktree $integrationTree -Revision $preTip) (no commit yet)")
    }

    if ($config.Review.PolicyRoot -and ($preTip -cne $integrationTip -or $mergeHead -cne $sourceHead -or (Invoke-Git -Worktree $integrationTree -Arguments @('write-tree')).Lines[0] -ne $gate.Tree))
    {
        if (!$Continue) { [void](Undo-IpeMerge -Worktree $integrationTree -PreTip $preTip) }
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewGateInvalid' -Message 'Staged merge differs from the reviewed candidate; review the resolution on the source branch.')
    }

    # Validate every active/control record against the staged merged tree before any slow check runs.
    try
    {
        $recordCheck = Test-IpeMergeRecords -Directory $specDirectory -Tree $integrationTree -Config $config
    }
    catch
    {
        $failure = $_
        [void](Undo-IpeMerge -Worktree $integrationTree -PreTip $preTip)
        throw $failure
    }

    if (-not $recordCheck.Passed)
    {
        $report.Add("mutation records in $specDirectory no longer match the merged tree:")
        $report.AddRange([string[]]$recordCheck.Report)
        $report.Add('merge: STOPPED, left in progress. Re-point each record named above (correct its find text, or set status: stale with a staleReason), stage the record files with git add, then run Merge-Ticket -Continue (or git merge --abort)')
        return [pscustomobject]@{ ExitCode = 3; Commit = $null; Verification = $null; SummaryPath = $null; Report = $report.ToArray() }
    }

    $report.Add($recordCheck.Line)
    $verificationArguments = @{
        Integration = $integrationTree; SourceTree = $sourceTree; SourceHead = $sourceHead; PreTip = $preTip; Id = $Id
        SpecDirectory = $specDirectory; Config = $config; Drive = $Drive
    }
    try
    {
        # A merge that changes package inputs leaves the integration tree's installed packages stale for the build.
        $mergedPaths = Get-IpeStagedPaths -Worktree $integrationTree -Against $preTip
        $integrationBranch = (Invoke-Git -Worktree $integrationTree -Arguments @('rev-parse', '--abbrev-ref', 'HEAD')).Lines[0].Trim()
        $report.AddRange([string[]](Invoke-IpeInstallRefresh -Config $config -Target $integrationTree -Branch $integrationBranch -ChangedPaths $mergedPaths -FailureHint 'the merge is aborted; fix the cause and rerun Merge-Ticket'))
        $verification = Invoke-IpeMergeVerification @verificationArguments
    }
    catch
    {
        $failure = $_
        [void](Undo-IpeMerge -Worktree $integrationTree -PreTip $preTip)
        throw $failure
    }

    $report.AddRange([string[]]$verification.Report)
    if (-not $verification.Passed)
    {
        $report.Add((Undo-IpeMerge -Worktree $integrationTree -PreTip $preTip))
        $report.Add("merge: FAIL ($($verification.Line))")
        return [pscustomobject]@{ ExitCode = 1; Commit = $null; Verification = $verification.Line; SummaryPath = $verification.SummaryPath; Report = $report.ToArray() }
    }

    $summary = if ($verification.SummaryPath) { $verification.SummaryPath } else { 'none' }
    $message = "chore($Id): merge $branch`n`nVerification: $($verification.Line)`nSummary: $summary`n"
    $commit = Invoke-IpeCommitMessage -Worktree $integrationTree -Message $message -TimeoutSeconds $gitSeconds
    $report.AddRange([string[]](Invoke-Git -Worktree $integrationTree -Arguments @('log', '-1', '--oneline')).Lines)
    $report.Add("merge: pass ($($verification.Line))")
    return [pscustomobject]@{ ExitCode = 0; Commit = $commit.Sha; Verification = $verification.Line; SummaryPath = $verification.SummaryPath; Report = $report.ToArray() }
}

function Test-IpeDeniedFileName
{
    param([Parameter(Mandatory)][string]$RelativePath, [Parameter(Mandatory)][hashtable]$Config)

    $leaf = $RelativePath.Replace('\', '/').Split('/')[-1]
    foreach ($pattern in @($Config.Commit.DenyNames))
    {
        if ($pattern.StartsWith('/'))
        {
            if ($RelativePath.Replace('\', '/') -ieq $pattern.Substring(1)) { return $true }
            continue
        }
        if ([System.Management.Automation.WildcardPattern]::new($pattern, [System.Management.Automation.WildcardOptions]::IgnoreCase).IsMatch($leaf))
        {
            return $true
        }
    }

    return $false
}

function Hold-IpeDeniedSyncFiles
{
    param(
        [Parameter(Mandatory)][string]$Tree,
        [Parameter(Mandatory)][hashtable]$Config,
        [object]$State
    )

    if ($null -eq $State)
    {
        $State = [pscustomobject]@{
            Root = $null
            Files = [System.Collections.Generic.List[object]]::new()
            Report = [string[]]@()
            CollisionPaths = [string[]]@()
        }
    }

    $status = Invoke-Git -Worktree $Tree -Arguments @('status', '--porcelain=v1', '-z', '--untracked-files=all', '--no-renames')
    foreach ($entry in (Split-IpeNul $status.StdOut))
    {
        if ($entry.Length -le 3)
        {
            continue
        }

        $indexState = $entry[0]
        $worktreeState = $entry[1]
        $relative = $entry.Substring(3).Replace('\', '/')
        if (-not (Test-IpeDeniedFileName -RelativePath $relative -Config $Config))
        {
            continue
        }

        if ($null -eq $State.Root)
        {
            $State.Root = Join-Path ([System.IO.Path]::GetTempPath()) "ipe-sync-denied-$([guid]::NewGuid().ToString('N'))"
            [void][System.IO.Directory]::CreateDirectory($State.Root)
        }

        $full = Join-IpeTreePath -Root $Tree -Relative $relative
        $worktreeExists = [System.IO.File]::Exists($full)
        $worktreeBytes = if ($worktreeExists) { [byte[]][System.IO.File]::ReadAllBytes($full) } else { $null }
        $unmergedEntries = [string[]](Split-IpeNul (Invoke-Git -Worktree $Tree -Arguments @('ls-files', '-u', '-z', '--', $relative) -AllowExitCodes @(0, 1)).StdOut)
        $unmerged = $unmergedEntries.Count -gt 0
        $indexExists = $false
        $indexBytes = $null
        if (-not $unmerged -and $indexState -notin @(' ', '?', 'D'))
        {
            $indexResult = Invoke-Git -Worktree $Tree -Arguments @('show', ":$relative") -AllowExitCodes @(0, 1, 128) -Bytes
            if ($indexResult.ExitCode -eq 0)
            {
                $indexExists = $true
                $indexBytes = [byte[]]$indexResult.Bytes
            }
        }

        $headResult = Invoke-Git -Worktree $Tree -Arguments @('cat-file', '-e', "HEAD:$relative") -AllowExitCodes @(0, 1, 128)
        $headExists = $headResult.ExitCode -eq 0
        $holding = Join-IpeTreePath -Root $State.Root -Relative $relative
        $record = [pscustomobject]@{
            RelativePath = $relative
            FullPath = $full
            HoldingPath = $holding
            Exists = $worktreeExists
            Bytes = $worktreeBytes
            IndexExists = $indexExists
            IndexBytes = $indexBytes
            IndexState = $indexState
            WorktreeState = $worktreeState
            HeadExists = $headExists
            OriginalUntracked = (-not $unmerged -and $indexState -eq '?' -and $worktreeState -eq '?' -and -not $headExists)
            Unmerged = $unmerged
            UnmergedStages = [string[]]$unmergedEntries
        }

        # Publish the record before changing the tree. The caller owns this state and can restore it even when a later
        # holding or reset operation throws part way through this function.
        [void]$State.Files.Add($record)
        if ($worktreeExists)
        {
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($holding))
            [System.IO.File]::WriteAllBytes($holding, $worktreeBytes)
        }
        if ($indexExists)
        {
            [System.IO.File]::WriteAllBytes("$holding.index", $indexBytes)
        }

        $tracked = $indexState -ne '?' -or $worktreeState -ne '?'
        if ($unmerged)
        {
            # Never reset a denied path that already has merge stages. Leaving those stages in the index makes -Continue
            # fail closed until the user explicitly resolves the conflict; all stages remain available to git.
            if ($worktreeExists)
            {
                Remove-Item -LiteralPath $full -Recurse -Force
            }
        }
        elseif ($tracked)
        {
            [void](Invoke-Git -Worktree $Tree -Arguments @('reset', '--quiet', 'HEAD', '--', $relative) -AllowExitCodes @(0, 1))
            if ($headExists)
            {
                [void](Invoke-Git -Worktree $Tree -Arguments @('restore', '--source=HEAD', '--worktree', '--', $relative))
            }
            elseif (Test-Path -LiteralPath $full)
            {
                Remove-Item -LiteralPath $full -Recurse -Force
            }
        }
        elseif ($worktreeExists)
        {
            Remove-Item -LiteralPath $full -Recurse -Force
        }
    }

    $report = [System.Collections.Generic.List[string]]::new()
    if ($State.Files.Count -gt 0)
    {
        $report.Add("preserved denied handoff file(s): $(@($State.Files | ForEach-Object { $_.RelativePath }) -join ', ')")
    }

    $unmerged = @($State.Files | Where-Object { $_.Unmerged })
    if ($unmerged.Count -gt 0)
    {
        $report.Add("unmerged denied handoff file(s) left unresolved: $(@($unmerged | ForEach-Object { $_.RelativePath }) -join ', ')")
    }

    $State.Report = [string[]]$report.ToArray()
    return $State
}

function Restore-IpeDeniedSyncFiles
{
    param([Parameter(Mandatory)][object]$Held, [Parameter(Mandatory)][string]$Tree)

    if ($null -eq $Held -or @($Held.Files).Count -eq 0)
    {
        return [string[]]@()
    }

    $restored = [System.Collections.Generic.List[string]]::new()
    $failed = [System.Collections.Generic.List[string]]::new()
    $collisionPaths = [System.Collections.Generic.List[string]]::new()
    foreach ($file in @($Held.Files))
    {
        try
        {
            if (Test-Path -LiteralPath $file.FullPath -PathType Container)
            {
                Remove-Item -LiteralPath $file.FullPath -Recurse -Force
            }

            $isUnmerged = $file.PSObject.Properties['Unmerged'] -and [bool]$file.Unmerged
            $isOriginalUntracked = $file.PSObject.Properties['OriginalUntracked'] -and [bool]$file.OriginalUntracked
            $collision = $false
            if ($isOriginalUntracked)
            {
                $currentHead = Invoke-Git -Worktree $Tree -Arguments @('cat-file', '-e', "HEAD:$($file.RelativePath)") -AllowExitCodes @(0, 1, 128)
                $collision = $currentHead.ExitCode -eq 0
            }
            if ($file.PSObject.Properties['Collision'])
            {
                $file.Collision = $collision
            }
            else
            {
                [void]$file.PSObject.Properties.Add([System.Management.Automation.PSNoteProperty]::new('Collision', $collision))
            }
            if ($collision)
            {
                $collisionPaths.Add($file.RelativePath)
            }

            if (-not $isUnmerged)
            {
                if ($file.IndexExists)
                {
                    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($file.FullPath))
                    [System.IO.File]::WriteAllBytes($file.FullPath, [byte[]]$file.IndexBytes)
                    [void](Invoke-Git -Worktree $Tree -Arguments @('add', '--', $file.RelativePath))
                }
                elseif ($file.IndexState -eq 'D')
                {
                    if ($file.HeadExists)
                    {
                        [void](Invoke-Git -Worktree $Tree -Arguments @('rm', '-f', '--', $file.RelativePath))
                    }
                    else
                    {
                        [void](Invoke-Git -Worktree $Tree -Arguments @('reset', '--quiet', 'HEAD', '--', $file.RelativePath) -AllowExitCodes @(0, 1))
                        if (Test-Path -LiteralPath $file.FullPath)
                        {
                            Remove-Item -LiteralPath $file.FullPath -Recurse -Force
                        }
                    }
                }
                else
                {
                    # When the integration tip added a previously untracked handoff, reset keeps the merged version
                    # in the index and the restored handoff bytes become an unstaged modification.
                    [void](Invoke-Git -Worktree $Tree -Arguments @('reset', '--quiet', 'HEAD', '--', $file.RelativePath) -AllowExitCodes @(0, 1))
                }
            }

            if ($file.Exists)
            {
                if (Test-Path -LiteralPath $file.FullPath -PathType Container)
                {
                    Remove-Item -LiteralPath $file.FullPath -Recurse -Force
                }

                [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($file.FullPath))
                [System.IO.File]::WriteAllBytes($file.FullPath, [byte[]]$file.Bytes)
            }
            elseif (Test-Path -LiteralPath $file.FullPath)
            {
                Remove-Item -LiteralPath $file.FullPath -Recurse -Force
            }

            $restored.Add($file.RelativePath)
        }
        catch
        {
            $failed.Add("$($file.RelativePath): $($_.Exception.Message)")
        }
    }

    foreach ($property in @(
            @{ Name = 'Restored'; Value = [string[]]$restored.ToArray() }
            @{ Name = 'RestoreFailures'; Value = [string[]]$failed.ToArray() }
            @{ Name = 'CollisionPaths'; Value = [string[]]$collisionPaths.ToArray() }))
    {
        if ($null -eq $Held.PSObject.Properties[$property.Name])
        {
            [void]$Held.PSObject.Properties.Add([System.Management.Automation.PSNoteProperty]::new($property.Name, $property.Value))
        }
        else
        {
            $Held.($property.Name) = $property.Value
        }
    }
    if ($failed.Count -gt 0)
    {
        $restoredText = if ($restored.Count -gt 0) { $restored -join ', ' } else { 'none' }
        throw (New-IpeErrorRecord -ErrorId 'Ipe.SyncRestoreFailed' -Message "restore incomplete; holding area retained at $($Held.Root); restored: $restoredText; failed: $($failed -join ' | ')" -Category WriteError)
    }

    if ($Held.Root -and (Test-Path -LiteralPath $Held.Root))
    {
        try
        {
            Remove-Item -LiteralPath $Held.Root -Recurse -Force -ErrorAction Stop
        }
        catch
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.SyncRestoreFailed' -Message "restore completed but holding area could not be removed and is retained at $($Held.Root): $($_.Exception.Message)" -Category WriteError)
        }
    }

    return [string[]]$restored.ToArray()
}

function Get-IpeIntegrationTrees
{
    # The -Worktree and -Integration checks of Sync-Integration and Prepare-Review: two different worktrees of one
    # repository, so a separate clone is refused. Returns both top-level paths.
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$Integration)

    $roots = foreach ($tree in @(@{ Name = 'Worktree'; Path = $Worktree }, @{ Name = 'Integration'; Path = $Integration }))
    {
        $root = Get-IpeMainRepoRoot -Worktree $tree.Path
        if (-not $root)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-$($tree.Name) $($tree.Path) is not a git worktree" -Category InvalidArgument)
        }

        $root
    }

    $ticketTree = Get-IpeTopLevel -Worktree $Worktree
    $integrationTree = Get-IpeTopLevel -Worktree $Integration
    if (Test-IpeSamePath $ticketTree $integrationTree)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Worktree and -Integration are the same tree: $ticketTree" -Category InvalidArgument)
    }

    if (-not (Test-IpeSamePath $roots[0] $roots[1]))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Worktree $ticketTree and -Integration $integrationTree are not worktrees of one repository" -Category InvalidArgument)
    }

    return [pscustomobject]@{ Ticket = $ticketTree; Integration = $integrationTree }
}

function Sync-Integration
{
    # Brings the integration branch tip into a ticket branch with a --no-ff merge, then reruns WorktreeSeed.Install
    # when the merge changed a package input under its WorkingDirectory. Configured denied handoff files are held aside
    # for the transaction and restored in finally; ordinary source changes still refuse the merge.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Integration,
        [switch]$Continue,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    Assert-IpeAbsolutePath -Path $Integration -Name 'Integration'
    $trees = Get-IpeIntegrationTrees -Worktree $Worktree -Integration $Integration
    $ticketTree = $trees.Ticket
    $integrationTree = $trees.Integration
    $config = Resolve-IpeConfig -Worktree $ticketTree -ConfigPath $ConfigPath
    $gitSeconds = $config.Timeouts.GitSeconds
    $branchResult = Invoke-Git -Worktree $ticketTree -Arguments @('symbolic-ref', '--quiet', '--short', 'HEAD') -AllowExitCodes @(0, 1)
    if ($branchResult.ExitCode -ne 0 -or $branchResult.Lines.Count -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Worktree $ticketTree has a detached HEAD; check out the ticket branch" -Category InvalidArgument)
    }

    $branch = $branchResult.Lines[0].Trim()
    $integrationBranch = (Invoke-Git -Worktree $integrationTree -Arguments @('rev-parse', '--abbrev-ref', 'HEAD')).Lines[0].Trim()
    $tip = Get-IpeHead -Worktree $integrationTree
    $tipShort = Get-IpeShortSha -Worktree $integrationTree -Revision $tip
    $mergeHead = Get-IpeMergeHead -Worktree $ticketTree
    if ($Continue -and -not $mergeHead)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.NoMergeInProgress' -Message "no merge in progress in $ticketTree; run Sync-Integration without -Continue" -Category InvalidOperation)
    }

    if (-not $Continue -and $mergeHead)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.MergeInProgress' -Message "a merge is already in progress in $ticketTree; resolve it and run Sync-Integration -Continue, or git merge --abort" -Category InvalidOperation)
    }

    $report = [System.Collections.Generic.List[string]]::new()
    $held = [pscustomobject]@{
        Root = $null
        Files = [System.Collections.Generic.List[object]]::new()
        Report = [string[]]@()
        CollisionPaths = [string[]]@()
    }
    $failure = $null
    $result = $null
    try
    {
        $held = Hold-IpeDeniedSyncFiles -Tree $ticketTree -Config $config -State $held
        if ($held.Files.Count -gt 0)
        {
            $report.AddRange([string[]]$held.Report)
        }

        if ($Continue)
        {
            if ($mergeHead -ne $tip)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "the merge in progress is of $mergeHead, but $integrationBranch is at $tip" -Category InvalidArgument)
            }

            $conflicts = Get-IpeUnmergedPaths -Worktree $ticketTree
            if ($conflicts.Count -gt 0)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.MergeConflict' -Message "still conflicted: $($conflicts -join ', '). Resolve each conflict by hand, stage it, then run Sync-Integration -Continue" -Category ResourceExists)
            }

            $unstaged = Get-IpeDirtyPaths -Worktree $ticketTree -Config $config -UnstagedOnly
            if ($unstaged.Count -gt 0)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.DirtyTree' -Message "unstaged or untracked changes during the merge: $($unstaged -join ', '). Stage the resolution (or remove the files), then run Sync-Integration -Continue" -Category InvalidOperation)
            }

            $preHead = Get-IpeHead -Worktree $ticketTree
            [void](Invoke-Git -Worktree $ticketTree -Arguments @('commit', '--no-edit') -TimeoutSeconds $gitSeconds)
            $report.Add("continued the merge of $integrationBranch at $tipShort into $branch")
        }
        else
        {
            $dirty = Get-IpeDirtyPaths -Worktree $ticketTree -Config $config
            if ($dirty.Count -gt 0)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.DirtyTree' -Message "refusing to merge into a tree with $($dirty.Count) changed path(s): $($dirty -join ', ')" -Category InvalidOperation)
            }

            $contained = Invoke-Git -Worktree $ticketTree -Arguments @('merge-base', '--is-ancestor', $tip, 'HEAD') -AllowExitCodes @(0, 1)
            if ($contained.ExitCode -eq 0)
            {
                $result = [pscustomobject]@{ ExitCode = 0; Commit = (Get-IpeHead -Worktree $ticketTree); Report = $null }
                $report.Add("nothing to merge: $branch already contains $integrationBranch at $tipShort")
            }
            else
            {
                $preHead = Get-IpeHead -Worktree $ticketTree
                $merge = Invoke-Git -Worktree $ticketTree -Arguments @('merge', '--no-ff', '--no-edit', $tip) -AllowExitCodes @(0, 1, 2, 128) -TimeoutSeconds $gitSeconds
                if ($merge.ExitCode -ne 0)
                {
                    $mergeHead = Get-IpeMergeHead -Worktree $ticketTree
                    $conflicts = Get-IpeUnmergedPaths -Worktree $ticketTree
                    if ($mergeHead -and $conflicts.Count -gt 0)
                    {
                        throw (New-IpeErrorRecord -ErrorId 'Ipe.MergeConflict' -Message "merge of $integrationBranch at $tipShort into $branch stopped with conflicts in: $($conflicts -join ', '). Resolve each conflict by hand, stage the resolution, then run Sync-Integration -Continue (or git merge --abort)" -Category ResourceExists)
                    }

                    if ($mergeHead)
                    {
                        [void](Undo-IpeMerge -Worktree $ticketTree -PreTip $preHead)
                    }

                    $detail = ("$($merge.StdOut) $($merge.StdErr)").Trim()
                    throw (New-IpeErrorRecord -ErrorId 'Ipe.GitFailed' -Message "git merge --no-ff --no-edit $tipShort exited $($merge.ExitCode) in ${ticketTree}: $detail")
                }

                $report.Add("merged $integrationBranch at $tipShort into $branch")
            }
        }

        if ($null -eq $result)
        {
            $changed = Split-IpeNul (Invoke-Git -Worktree $ticketTree -Arguments @('diff', '--name-only', '--no-renames', '-z', $preHead, 'HEAD')).StdOut
            $headShort = Get-IpeHead -Worktree $ticketTree -Short
            $hintFor = {
                param($install)
                "the merge commit $headShort stays on $branch; fix the cause and run '$($install.Command -join ' ')' in $($install.WorkingDirectory)"
            }.GetNewClosure()
            $report.AddRange([string[]](Invoke-IpeInstallRefresh -Config $config -Target $ticketTree -Branch $branch -ChangedPaths $changed -FailureHintFor $hintFor))
            $report.AddRange([string[]](Invoke-Git -Worktree $ticketTree -Arguments @('log', '-1', '--oneline')).Lines)
            $result = [pscustomobject]@{ ExitCode = 0; Commit = (Get-IpeHead -Worktree $ticketTree); Report = $null }
        }
    }
    catch
    {
        $failure = $_
        throw
    }
    finally
    {
        if ($held)
        {
            $restoreError = $null
            $restored = [string[]]@()
            try
            {
                $restored = @(Restore-IpeDeniedSyncFiles -Held $held -Tree $ticketTree)
            }
            catch
            {
                $restoreError = $_.Exception.Message
            }

            $collisionPaths = @(
                if ($held.PSObject.Properties['CollisionPaths']) { @($held.CollisionPaths) }
            )
            if ($collisionPaths.Count -gt 0)
            {
                $report.Add("denied handoff collision(s): $($collisionPaths -join ', '); restored as unstaged worktree change(s), while the merged HEAD version remains indexed")
            }

            if ($restoreError)
            {
                $message = "could not restore denied handoff file(s): $restoreError"
                if ($failure)
                {
                    $message = "$($failure.Exception.Message); $message"
                }

                throw (New-IpeErrorRecord -ErrorId 'Ipe.SyncRestoreFailed' -Message $message -Category WriteError)
            }

            if ($failure -and $restored.Count -gt 0)
            {
                throw (New-IpeErrorRecord -ErrorId (Get-IpeErrorId $failure) -Message "$($failure.Exception.Message); restored denied handoff file(s): $($restored -join ', ')" -Category InvalidOperation)
            }

            if ($restored.Count -gt 0)
            {
                $report.Add("restored denied handoff file(s): $($restored -join ', ')")
            }
        }
    }

    $result.Report = $report.ToArray()
    return $result
}

function Invoke-Checkpoint
{
    # Runs every Checkpoint check on the tree's HEAD and, only when all of them pass, creates the annotated tag
    # <TagPrefix><Name> on that commit. A dirty tree or an existing tag is refused before any check runs. Never pushes.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Name,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    Assert-IpeName -Value $Name -Name 'Name'
    $tree = Get-IpeNormalPath $Worktree
    $config = Resolve-IpeConfig -Worktree $tree -ConfigPath $ConfigPath
    if ($null -eq $config.Checkpoint)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ConfigInvalid' -Message "config $($config.ConfigPath) has no Checkpoint section" -Category InvalidData)
    }

    $tag = "$($config.Checkpoint.TagPrefix)$Name"
    $refCheck = Invoke-Git -Worktree $tree -Arguments @('check-ref-format', "refs/tags/$tag") -AllowExitCodes @(0, 1)
    if ($refCheck.ExitCode -ne 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "'$tag' (Checkpoint.TagPrefix '$($config.Checkpoint.TagPrefix)' and -Name '$Name') is not a valid git tag name" -Category InvalidArgument)
    }

    $dirty = Get-IpeDirtyPaths -Worktree $tree -Config $config
    if ($dirty.Count -gt 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.DirtyTree' -Message "refusing to run checkpoint $Name in a tree with $($dirty.Count) changed path(s): $($dirty -join ', ')" -Category InvalidOperation)
    }

    $existing = Invoke-Git -Worktree $tree -Arguments @('rev-parse', '--verify', '--quiet', "refs/tags/$tag") -AllowExitCodes @(0, 1)
    if ($existing.ExitCode -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.TagExists' -Message "tag $tag already exists; a checkpoint tag is created once (choose another -Name or delete the tag)" -Category ResourceExists)
    }

    $head = Get-IpeHead -Worktree $tree
    $headShort = Get-IpeShortSha -Worktree $tree -Revision $head
    $logDirectory = Get-IpeLogDirectory -Tree $tree -Config $config
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($check in $config.Checkpoint.Checks)
    {
        $results.Add((Invoke-IpeExtraCheck -Check $check -Tree $tree -Root $tree -BaseSha $head -ExtraArguments @('-Checkpoint', $Name)))
    }

    $failures = [System.Collections.Generic.List[string]]::new()
    foreach ($result in $results)
    {
        if (-not $result.Passed)
        {
            $failures.Add($result.Name)
        }
    }

    $headAfter = Get-IpeHead -Worktree $tree
    if ($headAfter -ne $head)
    {
        $failures.Add("HEAD moved from $head to $headAfter")
    }

    $passed = $failures.Count -eq 0
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("checkpoint $Name at $headShort ($tag)")
    $verdictLines = [System.Collections.Generic.List[string]]::new()
    $checkRecords = [System.Collections.Generic.List[object]]::new()
    for ($index = 0; $index -lt $results.Count; $index++)
    {
        $result = $results[$index]
        $verdict = Get-IpeExtraCheckVerdict -Entry $result
        $lines.Add("check $($result.Name): $verdict")
        foreach ($line in $result.Lines)
        {
            $lines.Add("  $line")
        }

        $verdictLines.Add("$($result.Name): $verdict")
        $checkRecords.Add([ordered]@{
                name = $result.Name
                script = $config.Checkpoint.Checks[$index].Script
                verdict = $verdict
                exitCode = $result.ExitCode
                timedOut = $result.TimedOut
                timeoutSeconds = $result.TimeoutSeconds
            })
    }

    if ($passed)
    {
        # The message goes through a temporary UTF-8 (no BOM) file, like Invoke-IpeCommitMessage; it is deleted in finally.
        # A git tag failure is recorded as a checkpoint failure, so the verdicts of a long passing run are still written.
        $message = "Checkpoint $Name`n`nHEAD: $head`n" + (($verdictLines | ForEach-Object { "$_`n" }) -join '')
        $messageFile = Join-Path ([System.IO.Path]::GetTempPath()) "ipe-tag-$([guid]::NewGuid().ToString('N')).txt"
        $tagError = $null
        try
        {
            [System.IO.File]::WriteAllText($messageFile, $message, [System.Text.UTF8Encoding]::new($false))
            [void](Invoke-Git -Worktree $tree -Arguments @('tag', '-a', $tag, '-F', $messageFile, $head) -TimeoutSeconds $config.Timeouts.GitSeconds)
        }
        catch
        {
            $tagError = ($_.Exception.Message -replace '\s+', ' ').Trim()
        }
        finally
        {
            Remove-Item -LiteralPath $messageFile -Force -ErrorAction SilentlyContinue
        }

        if ($null -eq $tagError)
        {
            $lines.Add("tag: created $tag on $headShort")
        }
        else
        {
            $passed = $false
            $failures.Add('git tag')
            $lines.Add("tag: not created (git tag failed: $tagError)")
        }
    }
    else
    {
        $lines.Add("tag: not created (failed: $($failures -join ', '))")
    }

    $final = if ($passed) { 'checkpoint: pass' } else { "checkpoint: FAIL ($($failures -join ', '))" }
    $summaryPath = Join-Path $logDirectory "checkpoint-$Name-summary.txt"
    $summaryLines = [string[]]@($lines.ToArray() + $final)
    [System.IO.File]::WriteAllText($summaryPath, ($summaryLines -join [System.Environment]::NewLine) + [System.Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
    $record = [ordered]@{
        name = $Name
        tag = $tag
        head = $head
        result = if ($passed) { 'pass' } else { 'fail' }
        checks = [object[]]$checkRecords.ToArray()
        tagged = $passed
        finished = [System.DateTimeOffset]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    $recordPath = Join-Path $logDirectory "checkpoint-$Name-record.json"
    [System.IO.File]::WriteAllText($recordPath, ($record | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))

    $report = [System.Collections.Generic.List[string]]::new()
    $report.AddRange([string[]]$lines)
    $report.Add("summary: $summaryPath")
    $report.Add("record: $recordPath")
    $report.Add($final)
    return [pscustomobject]@{
        ExitCode = if ($passed) { 0 } else { 1 }
        Tag = $tag
        Head = $head
        Tagged = $passed
        RecordPath = $recordPath
        SummaryPath = $summaryPath
        Report = $report.ToArray()
    }
}

function Resolve-Ticket
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$TicketFile,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$CommentFile,
        [string]$Status = 'resolved',
        [switch]$NoCommit,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    Assert-IpeAbsolutePath -Path $TicketFile -Name 'TicketFile'
    Assert-IpeAbsolutePath -Path $CommentFile -Name 'CommentFile'
    Assert-IpeName -Value $Id -Name 'Id'
    if ([string]::IsNullOrWhiteSpace($Status) -or $Status -match '[\r\n]')
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-Status must be one non-empty line' -Category InvalidArgument)
    }

    $ticket = Read-IpeText -Path $TicketFile
    $comment = (Read-IpeText -Path $CommentFile).Text.Replace("`r`n", "`n").Trim([char]10)
    if (-not $comment.Trim())
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "comment file is empty: $CommentFile" -Category InvalidArgument)
    }

    $text = $ticket.Text.Replace("`r`n", "`n")
    $statusMatch = [regex]::Match($text, '(?m)^(\*\*Status:\*\*|Status:)[ \t]*[^\n]*$')
    if (-not $statusMatch.Success)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.TicketInvalid' -Message "no '**Status:**' or 'Status:' line in $TicketFile" -Category InvalidData)
    }

    $text = $text.Substring(0, $statusMatch.Index) + "$($statusMatch.Groups[1].Value) $Status" + $text.Substring($statusMatch.Index + $statusMatch.Length)
    $boxPattern = '(?m)^([ \t]*[-*+][ \t]+)\[ \]'
    $ticked = [regex]::Matches($text, $boxPattern).Count
    $text = [regex]::Replace($text, $boxPattern, '$1[x]')
    $heading = [regex]::Match($text, '(?m)^## Comments[ \t]*$')
    if (-not $heading.Success)
    {
        $text = $text.TrimEnd([char]10) + "`n`n## Comments`n`n" + $comment + "`n"
    }
    else
    {
        $next = [regex]::new('(?m)^## ').Match($text, $heading.Index + $heading.Length)
        $end = if ($next.Success) { $next.Index } else { $text.Length }
        $rest = $text.Substring($end)
        $text = $text.Substring(0, $end).TrimEnd([char]10) + "`n`n" + $comment + "`n" + $(if ($rest) { "`n" + $rest } else { '' })
    }

    Write-IpeText -Path $TicketFile -Text (ConvertTo-IpeNewline -Text $text -Newline $ticket.Newline) -HasBom $ticket.HasBom
    $report = [System.Collections.Generic.List[string]]::new()
    $report.Add("ticket ${TicketFile}: status $Status, ticked $ticked box(es), comment appended under ## Comments")
    if ($NoCommit)
    {
        return [pscustomobject]@{ ExitCode = 0; Commit = $null; Report = $report.ToArray() }
    }

    $commit = Commit-Change -Worktree $Worktree -Id $Id -Paths @($TicketFile) -Message "chore($Id): resolve ticket" -ConfigPath $ConfigPath
    $report.AddRange([string[]]$commit.Report)
    return [pscustomobject]@{ ExitCode = 0; Commit = $commit.Commit; Report = $report.ToArray() }
}

# Checks WorktreeSeed before the tree exists: Copy sources exist and are git-ignored, SkipWorktree paths are tracked files.
function Assert-IpeSeedSources
{
    param(
        [Parameter(Mandatory)][hashtable]$Seed,
        [Parameter(Mandatory)][string]$MainRoot,
        [Parameter(Mandatory)][string]$Top,
        [Parameter(Mandatory)][string]$BaseSha,
        [Parameter(Mandatory)][string]$BaseShort,
        [Parameter(Mandatory)][hashtable]$Config
    )

    foreach ($entry in $Seed.Copy)
    {
        $source = Join-IpeTreePath -Root $MainRoot -Relative $entry
        if (-not (Test-Path -LiteralPath $source))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.SeedSourceMissing' -Message "WorktreeSeed.Copy path '$entry' not found in the main checkout: $source" -Category ObjectNotFound)
        }

        $result = Invoke-Git -Worktree $MainRoot -Arguments @('ls-files', '--others', '--exclude-standard', '-z', '--', $entry.Replace('\', '/')) -TimeoutSeconds $Config.Timeouts.GitSeconds
        $loose = Split-IpeNul $result.StdOut
        if ($loose.Count -gt 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.SeedNotIgnored' -Message "WorktreeSeed.Copy path '$entry' holds files git does not ignore (first: $($loose[0])); seeded files must be ignored so they are never committed" -Category InvalidData)
        }
    }

    foreach ($entry in $Seed.SkipWorktree)
    {
        $result = Invoke-Git -Worktree $Top -Arguments @('ls-tree', $BaseSha, '--', $entry.Replace('\', '/')) -TimeoutSeconds $Config.Timeouts.GitSeconds
        if (-not @($result.Lines | Where-Object { $_ -match '^\d+ blob ' }))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.SeedNotTracked' -Message "WorktreeSeed.SkipWorktree path '$entry' is not a tracked file at $BaseShort" -Category InvalidData)
        }
    }
}

# Copies a file or directory tree without overwriting files that already exist at the destination.
function Copy-IpeSeedPath
{
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Destination)

    $copied = 0
    $kept = 0
    if ([System.IO.File]::Exists($Source))
    {
        if ([System.IO.File]::Exists($Destination))
        {
            $kept++
        }
        else
        {
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Destination))
            [System.IO.File]::Copy($Source, $Destination, $false)
            $copied++
        }

        return [pscustomobject]@{ Copied = $copied; Kept = $kept }
    }

    # The default options skip hidden and system files and swallow access errors; seeding needs every file.
    $options = [System.IO.EnumerationOptions]::new()
    $options.RecurseSubdirectories = $true
    $options.AttributesToSkip = [System.IO.FileAttributes]::None
    $options.IgnoreInaccessible = $false
    [void][System.IO.Directory]::CreateDirectory($Destination)
    foreach ($directory in [System.IO.Directory]::EnumerateDirectories($Source, '*', $options))
    {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::Combine($Destination, [System.IO.Path]::GetRelativePath($Source, $directory)))
    }

    foreach ($file in [System.IO.Directory]::EnumerateFiles($Source, '*', $options))
    {
        $target = [System.IO.Path]::Combine($Destination, [System.IO.Path]::GetRelativePath($Source, $file))
        if ([System.IO.File]::Exists($target))
        {
            $kept++
            continue
        }

        [System.IO.File]::Copy($file, $target, $false)
        $copied++
    }

    return [pscustomobject]@{ Copied = $copied; Kept = $kept }
}

# Seeds a new tree from the main checkout (WorktreeSeed) and returns the report lines.
function Invoke-IpeWorktreeSeed
{
    param(
        [Parameter(Mandatory)][hashtable]$Seed,
        [Parameter(Mandatory)][string]$MainRoot,
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][hashtable]$Config
    )

    $cleanup = "the worktree $Target and branch $Branch remain; remove them with 'git worktree remove --force $Target' and 'git branch -D $Branch'"
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in $Seed.Copy)
    {
        try
        {
            $counts = Copy-IpeSeedPath -Source (Join-IpeTreePath -Root $MainRoot -Relative $entry) -Destination (Join-IpeTreePath -Root $Target -Relative $entry)
        }
        catch [System.IO.IOException], [System.UnauthorizedAccessException]
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.SeedFailed' -Message "seeding '$entry' into $Target failed: $($_.Exception.GetBaseException().Message); $cleanup" -Category WriteError)
        }

        $lines.Add("seed: ${entry}: copied $($counts.Copied) file(s), kept $($counts.Kept) already in the tree")
    }

    if ($Seed.Copy.Count -gt 0)
    {
        $dirty = Get-IpeDirtyPaths -Worktree $Target -Config $Config -Pathspec $Seed.Copy
        if ($dirty.Count -gt 0)
        {
            $first = @($dirty | Select-Object -First 5) -join ', '
            throw (New-IpeErrorRecord -ErrorId 'Ipe.SeedNotIgnored' -Message "seeding left paths git does not ignore in ${Target}: $first; $cleanup" -Category InvalidData)
        }
    }

    foreach ($entry in $Seed.SkipWorktree)
    {
        [void](Invoke-Git -Worktree $Target -Arguments @('update-index', '--skip-worktree', '--', $entry.Replace('\', '/')) -TimeoutSeconds $Config.Timeouts.GitSeconds)
        $lines.Add("seed: skip-worktree $entry")
    }

    $lines.Add("seed: remove this tree with 'git worktree remove --force $Target'")
    return , $lines.ToArray()
}

# Runs one WorktreeSeed.Install entry in the tree and returns the report line. A missing working directory is
# reported as skipped when the entry sets SkipWhenMissing, and fails otherwise.
function Invoke-IpeWorktreeInstall
{
    param(
        [Parameter(Mandatory)][hashtable]$Install,
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][hashtable]$Config,
        [string]$FailureHint
    )

    $cleanup = "the worktree $Target and branch $Branch remain; remove them with 'git worktree remove --force $Target' and 'git branch -D $Branch'"
    if ($FailureHint)
    {
        $cleanup = $FailureHint
    }

    $workingDir = Join-IpeTreePath -Root $Target -Relative $Install.WorkingDirectory
    if (-not (Test-Path -LiteralPath $workingDir -PathType Container))
    {
        if ($Install.SkipWhenMissing)
        {
            return , [string[]]@("install: skipped ($($Install.WorkingDirectory) does not exist in this tree)")
        }

        throw (New-IpeErrorRecord -ErrorId 'Ipe.InstallFailed' -Message "install working directory '$($Install.WorkingDirectory)' does not exist in ${Target}; $cleanup" -Category ObjectNotFound)
    }

    $timeout = if ($Config.Timeouts.ContainsKey('InstallSeconds')) { $Config.Timeouts.InstallSeconds } else { $script:DefaultInstallSeconds }
    $commandText = ($Install.Command -join ' ')
    $arguments = if ($Install.Command.Count -gt 1) { [string[]]$Install.Command[1..($Install.Command.Count - 1)] } else { [string[]]@() }
    $result = Invoke-IpeProcess -FilePath $Install.Command[0] -ArgumentList $arguments -WorkingDirectory $workingDir -TimeoutSeconds $timeout
    if ($result.TimedOut)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.InstallFailed' -Message "install command '$commandText' in $($Install.WorkingDirectory) timed out after $timeout s; $cleanup" -Category OperationTimeout)
    }

    if ($result.ExitCode -ne 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.InstallFailed' -Message "install command '$commandText' in $($Install.WorkingDirectory) failed with exit code $($result.ExitCode); $cleanup" -Category InvalidResult)
    }

    return , [string[]]@("install: ran '$commandText' in $($Install.WorkingDirectory) ($($result.ElapsedSeconds)s)")
}

# A merge that changes these files under the Install WorkingDirectory makes the tree's installed packages stale.
$script:InstallInputNames = @('package.json', 'package-lock.json')

function Get-IpeInstallInputChanges
{
    # The repo-relative '/' paths among Paths that lie under WorkingDirectory (any depth) and are named like one of
    # Names (an Install entry's Triggers).
    param(
        [AllowEmptyCollection()][string[]]$Paths = @(),
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [string[]]$Names = $script:InstallInputNames
    )

    $prefix = $WorkingDirectory.Replace('\', '/').Trim('/') + '/'
    return , [string[]]@($Paths | Where-Object {
            $_ -and $_.Replace('\', '/').StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase) -and
            $Names -icontains $_.Replace('\', '/').Split('/')[-1]
        })
}

function Invoke-IpeInstallRefresh
{
    # Reruns each WorktreeSeed.Install entry in Target whose Triggers under its WorkingDirectory appear in
    # ChangedPaths; returns one report line per entry. Without a configured Install it returns nothing. FailureHintFor,
    # when given, receives the entry and returns its failure hint in place of FailureHint.
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][string]$Branch,
        [AllowEmptyCollection()][string[]]$ChangedPaths = @(),
        [string]$FailureHint,
        [scriptblock]$FailureHintFor
    )

    $installs = $Config.WorktreeSeed.Install
    if (-not $installs)
    {
        return , [string[]]@()
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($install in $installs)
    {
        $inputs = Get-IpeInstallInputChanges -Paths $ChangedPaths -WorkingDirectory $install.WorkingDirectory -Names $install.Triggers
        if ($inputs.Count -eq 0)
        {
            $lines.Add("install: skipped (the merge changed no $($install.Triggers -join ' or ') under $($install.WorkingDirectory))")
            continue
        }

        $hint = if ($FailureHintFor) { [string](& $FailureHintFor $install) } else { $FailureHint }
        $lines.AddRange([string[]](Invoke-IpeWorktreeInstall -Install $install -Target $Target -Branch $Branch -Config $Config -FailureHint $hint))
    }

    return , [string[]]$lines.ToArray()
}

function New-TicketWorktree
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][string]$Base,
        [string]$Path,
        [string]$LedgerPath,
        [string]$LedgerKey,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $RepoRoot -Name 'RepoRoot'
    Assert-IpeName -Value $Id -Name 'Id'
    $config = Resolve-IpeConfig -Worktree $RepoRoot -ConfigPath $ConfigPath
    $top = Get-IpeTopLevel -Worktree $RepoRoot
    $refCheck = Invoke-Git -Worktree $top -Arguments @('check-ref-format', '--branch', $Branch) -AllowExitCodes @(0, 1, 128)
    if ($refCheck.ExitCode -ne 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Branch '$Branch' is not a valid branch name" -Category InvalidArgument)
    }

    if ($Path)
    {
        Assert-IpeAbsolutePath -Path $Path -Name 'Path'
        $target = Get-IpeNormalPath $Path
    }
    else
    {
        $target = Join-IpeTreePath -Root (Join-IpeTreePath -Root $top -Relative $config.WorktreeDir) -Relative $Id
    }

    if ($LedgerPath)
    {
        Assert-IpeAbsolutePath -Path $LedgerPath -Name 'LedgerPath'
    }

    $existing = Invoke-Git -Worktree $top -Arguments @('rev-parse', '--verify', '--quiet', "refs/heads/$Branch") -AllowExitCodes @(0, 1)
    if ($existing.ExitCode -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BranchExists' -Message "branch $Branch already exists" -Category ResourceExists)
    }

    if (Test-Path -LiteralPath $target)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.PathExists' -Message "worktree path already exists: $target" -Category ResourceExists)
    }

    $baseSha = (Invoke-Git -Worktree $top -Arguments @('rev-parse', '--verify', "$Base^{commit}")).Lines[0].Trim()
    $baseShort = Get-IpeShortSha -Worktree $top -Revision $baseSha
    $seed = $config.WorktreeSeed
    $seeding = ($seed.Copy.Count + $seed.SkipWorktree.Count) -gt 0
    if ($seeding)
    {
        $mainRoot = Get-IpeMainRepoRoot -Worktree $top
        Assert-IpeSeedSources -Seed $seed -MainRoot $mainRoot -Top $top -BaseSha $baseSha -BaseShort $baseShort -Config $config
    }

    [void](Invoke-Git -Worktree $top -Arguments @('worktree', 'add', '-b', $Branch, $target, $baseSha) -TimeoutSeconds $config.Timeouts.GitSeconds)
    $report = [System.Collections.Generic.List[string]]::new()
    $report.Add("worktree $target on new branch $Branch at $baseShort ($Base)")
    if ($seeding)
    {
        $report.AddRange([string[]](Invoke-IpeWorktreeSeed -Seed $seed -MainRoot $mainRoot -Target $target -Branch $Branch -Config $config))
    }

    if ($seed.Install)
    {
        foreach ($install in $seed.Install)
        {
            $report.AddRange([string[]](Invoke-IpeWorktreeInstall -Install $install -Target $target -Branch $Branch -Config $config))
        }
    }

    $mapping = Use-Drive -Worktree $target -ConfigPath $config.ConfigPath
    $report.AddRange([string[]]$mapping.Report)
    $driveText = if ($mapping.Drive) { "drive $($mapping.Drive):" } else { 'no drive' }
    if ($LedgerPath)
    {
        $key = if ($LedgerKey) { $LedgerKey } else { $Id }
        $ledger = Update-Ledger -LedgerPath $LedgerPath -Ticket $key -State 'active' -Worktree "$(Split-Path -Leaf $target) / $Branch" -SourceHead $baseShort -AppendNote $driveText
        $report.AddRange([string[]]$ledger.Report)
    }

    return [pscustomobject]@{ ExitCode = 0; Path = $target; Branch = $Branch; Base = $baseSha; Drive = $mapping.Drive; Report = $report.ToArray() }
}

function Update-Ledger
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LedgerPath,
        [Parameter(Mandatory)][string]$Ticket,
        [string]$State,
        [string]$Worktree,
        [string]$SourceHead,
        [string]$Workflow,
        [string]$WorkflowRole,
        [string]$Session,
        [string]$OpenFindings,
        [string]$Note,
        [string]$AppendNote,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $LedgerPath -Name 'LedgerPath'
    $bound = $PSBoundParameters
    if ($bound.ContainsKey('Workflow') -or $bound.ContainsKey('WorkflowRole'))
    {
        if ($Workflow -cnotmatch $script:WorkflowIdPattern)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadWorkflowId' -Message "-Workflow '$Workflow' is not a workflow id (wf_ and 16 hex digits): record ids only from the run_workflow result" -Category InvalidArgument)
        }

        if ([string]::IsNullOrWhiteSpace($WorkflowRole))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-Workflow needs -WorkflowRole (for example impl or merger)' -Category InvalidArgument)
        }
    }

    if ($bound.ContainsKey('Note') -and $bound.ContainsKey('AppendNote'))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message 'pass -Note or -AppendNote, not both' -Category InvalidArgument)
    }

    foreach ($name in @('Ticket', 'State', 'Worktree', 'SourceHead', 'WorkflowRole', 'Session', 'OpenFindings', 'Note', 'AppendNote'))
    {
        if ($bound.ContainsKey($name) -and [string]$bound[$name] -match '[\r\n]')
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-$name must be a single line" -Category InvalidArgument)
        }
    }

    if ([string]::IsNullOrWhiteSpace($Ticket))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-Ticket must not be empty' -Category InvalidArgument)
    }

    $info = Read-IpeText -Path $LedgerPath
    $table = Find-IpeLedgerTable -Text $info.Text -LedgerPath $LedgerPath
    $segments = $table.Segments
    $header = $table.Header
    $columns = $table.Columns

    $requested = @{ State = 'State'; Worktree = 'Worktree'; SourceHead = 'SourceHead'; Workflow = 'Workflow'; Note = 'Note'; AppendNote = 'Note' }
    foreach ($name in $requested.Keys)
    {
        if ($bound.ContainsKey($name) -and -not $columns.ContainsKey($requested[$name]))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.LedgerInvalid' -Message "the ledger table in $LedgerPath has no '$($script:LedgerColumns[$requested[$name]][0])' column" -Category InvalidData)
        }
    }

    # The Sessions and Open findings columns are optional: a ledger without them keeps its bytes, and the report says
    # the value was skipped.
    $skipped = [System.Collections.Generic.List[string]]::new()
    $optional = [ordered]@{ Session = 'session not recorded'; OpenFindings = 'open findings not recorded' }
    $writesOptional = $false
    foreach ($name in $optional.Keys)
    {
        if (-not $bound.ContainsKey($name))
        {
            continue
        }

        if ($columns.ContainsKey($name))
        {
            $writesOptional = $true
        }
        else
        {
            $skipped.Add("$($optional[$name]): the ledger table has no '$($script:LedgerColumns[$name][0])' column")
        }
    }

    if ($skipped.Count -gt 0 -and -not $writesOptional -and @($requested.Keys | Where-Object { $bound.ContainsKey($_) }).Count -eq 0)
    {
        return [pscustomobject]@{ ExitCode = 0; Row = $null; Appended = $false; Report = [string[]]@("ledger ${LedgerPath}: row $Ticket unchanged") + $skipped }
    }

    $ticketCell = ConvertTo-IpeTableValue $Ticket
    $end = $table.End
    $rowIndex = -1
    for ($i = $table.FirstRow; $i -lt $end; $i++)
    {
        if ((Split-IpeTableCells -Line $segments[$i].Content)[0] -ceq $ticketCell)
        {
            $rowIndex = $i
            break
        }
    }

    $appended = $rowIndex -lt 0
    $cells = [System.Collections.Generic.List[string]]::new()
    if ($appended)
    {
        if ([string]::IsNullOrWhiteSpace($State))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "row '$Ticket' is not in the ledger; pass -State to append it" -Category InvalidArgument)
        }

        $cells.Add($ticketCell)
    }
    else
    {
        $cells.AddRange([string[]](Split-IpeTableCells -Line $segments[$rowIndex].Content))
    }

    while ($cells.Count -lt $header.Count)
    {
        $cells.Add('')
    }

    if ($bound.ContainsKey('State'))
    {
        $cells[$columns.State] = ConvertTo-IpeTableValue $State
    }

    if ($bound.ContainsKey('Worktree'))
    {
        $cells[$columns.Worktree] = ConvertTo-IpeTableValue $Worktree
    }

    if ($bound.ContainsKey('SourceHead'))
    {
        $cells[$columns.SourceHead] = ConvertTo-IpeTableValue $SourceHead
    }

    if ($bound.ContainsKey('Workflow'))
    {
        $current = $cells[$columns.Workflow]
        $entry = ConvertTo-IpeTableValue "$($WorkflowRole.Trim()) $Workflow"
        if (-not $current.Contains($Workflow))
        {
            $cells[$columns.Workflow] = if ($current) { "$current; $entry" } else { $entry }
        }
    }

    # Sessions holds the ticket's current session (a ticket gets a new one on every pass); Workflows keeps the history.
    if ($bound.ContainsKey('Session') -and $columns.ContainsKey('Session'))
    {
        $cells[$columns.Session] = ConvertTo-IpeTableValue $Session
    }

    # Open findings holds the ticket's current open finding IDs; the state card reads it.
    if ($bound.ContainsKey('OpenFindings') -and $columns.ContainsKey('OpenFindings'))
    {
        $cells[$columns.OpenFindings] = ConvertTo-IpeTableValue $OpenFindings
    }

    if ($bound.ContainsKey('Note'))
    {
        $cells[$columns.Note] = ConvertTo-IpeTableValue $Note
    }
    elseif ($bound.ContainsKey('AppendNote'))
    {
        $current = $cells[$columns.Note]
        $addition = ConvertTo-IpeTableValue $AppendNote
        $cells[$columns.Note] = if ($current) { "$current; $addition" } else { $addition }
    }

    $line = '| ' + ($cells -join ' | ') + ' |'
    if ($appended)
    {
        $previous = $segments[$end - 1]
        $terminator = $previous.Terminator
        if (-not $terminator)
        {
            $previous.Terminator = $info.Newline
        }

        $segments.Insert($end, [pscustomobject]@{ Content = $line; Terminator = $terminator })
    }
    else
    {
        $segments[$rowIndex].Content = $line
    }

    $builder = [System.Text.StringBuilder]::new($info.Text.Length + $line.Length + 2)
    foreach ($segment in $segments)
    {
        [void]$builder.Append($segment.Content).Append($segment.Terminator)
    }

    Write-IpeText -Path $LedgerPath -Text $builder.ToString() -HasBom $info.HasBom
    $action = if ($appended) { 'appended' } else { 'updated' }
    return [pscustomobject]@{ ExitCode = 0; Row = $line; Appended = $appended; Report = [string[]](@("ledger ${LedgerPath}: row $Ticket $action", $line) + $skipped) }
}

# Run registry, compaction state card and compaction note (the implement-spec PreCompact/PostCompact hooks) ----------

$script:SessionIdPattern = '^sess_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z'
$script:StateCardHeaderBullets = @('Integration branch', 'Integration base', 'Integration tip', 'Frontier', 'Verification window')
$script:StateCardTruncated = ([char]0x2026) + ' card truncated; read the ledger'
$script:CompactionInstruction = 'implement-spec root session: in the summary keep every commit ID, decision ID, finding ID and workflow id verbatim, plus the rules version and model; never shorten a SHA.'

function Get-IpeRunRegistryPath
{
    # -RegistryPath, else env IPE_RUN_REGISTRY, else ~\.local\state\implement-spec\active-runs.json.
    param([string]$RegistryPath)

    if ($RegistryPath)
    {
        Assert-IpeAbsolutePath -Path $RegistryPath -Name 'RegistryPath'
        return $RegistryPath
    }

    $fromEnvironment = [System.Environment]::GetEnvironmentVariable('IPE_RUN_REGISTRY')
    if ($fromEnvironment)
    {
        if (-not [System.IO.Path]::IsPathFullyQualified($fromEnvironment))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.RelativePath' -Message "IPE_RUN_REGISTRY must be an absolute path: '$fromEnvironment'" -Category InvalidArgument)
        }

        return $fromEnvironment
    }

    return Join-Path $HOME '.local\state\implement-spec\active-runs.json'
}

function ConvertTo-IpeRunEntry
{
    # One registry run as an ordered table; rules and handoff default to rules.md and handoff.md beside the ledger.
    param([Parameter(Mandatory)][object]$Run)

    $ledger = [string](Get-IpeJsonValue -Object $Run -Name 'ledger')
    $directory = if ($ledger) { Split-Path -Parent $ledger } else { '' }
    $rules = [string](Get-IpeJsonValue -Object $Run -Name 'rules')
    $handoff = [string](Get-IpeJsonValue -Object $Run -Name 'handoff')
    # ConvertFrom-Json turns an ISO time into a DateTime; write it back in the same form.
    $updated = Get-IpeJsonValue -Object $Run -Name 'updated_utc'
    if ($updated -is [DateTime])
    {
        $updated = $updated.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    }

    return [ordered]@{
        ledger = $ledger
        rules = if ($rules) { $rules } elseif ($directory) { Join-Path $directory 'rules.md' } else { '' }
        handoff = if ($handoff) { $handoff } elseif ($directory) { Join-Path $directory 'handoff.md' } else { '' }
        sessions = [string[]]@(@(Get-IpeJsonValue -Object $Run -Name 'sessions') | Where-Object { $_ } | ForEach-Object { [string]$_ })
        updated_utc = [string]$updated
    }
}

function Read-IpeRunRegistry
{
    # The registry's runs as ordered tables; none when the file does not exist.
    param([Parameter(Mandatory)][string]$Path)

    $runs = [System.Collections.Generic.List[object]]::new()
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf))
    {
        return , $runs
    }

    $data = Read-IpeJsonFile -Path $Path -ErrorId 'Ipe.RunRegistryInvalid'
    foreach ($run in @(Get-IpeJsonValue -Object $data -Name 'runs'))
    {
        if ($null -ne $run)
        {
            $runs.Add((ConvertTo-IpeRunEntry -Run $run))
        }
    }

    return , $runs
}

function Write-IpeRunRegistry
{
    # UTF-8 without BOM, through a temp file in the same folder and a move, so a reader never sees half a file.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Runs)

    [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    $json = [ordered]@{ runs = @($Runs.ToArray()) } | ConvertTo-Json -Depth 6
    $temp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    [System.IO.File]::WriteAllText($temp, $json + "`n", [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temp -Destination $Path -Force
}

function ConvertFrom-IpeHookInput
{
    # The fields the compaction hooks use from Kiro's hook event JSON; each is $null when absent or the text is not JSON.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $values = [ordered]@{ SessionId = $null; Reason = $null; MessageCount = $null; CompactionId = $null }
    $data = $null
    if (-not [string]::IsNullOrWhiteSpace($Text))
    {
        try
        {
            $data = $Text | ConvertFrom-Json -ErrorAction Stop
        }
        catch
        {
            $data = $null
        }
    }

    if ($data -is [System.Management.Automation.PSCustomObject])
    {
        foreach ($pair in @(@('SessionId', 'session_id'), @('Reason', 'reason'), @('MessageCount', 'message_count'), @('CompactionId', 'compaction_id')))
        {
            $value = Get-IpeJsonValue -Object $data -Name $pair[1]
            if ($null -ne $value -and $value -isnot [System.Management.Automation.PSCustomObject] -and $value -isnot [array])
            {
                $values[$pair[0]] = [string]$value
            }
        }
    }

    return [pscustomobject]$values
}

function Find-IpeRegisteredRun
{
    # The registered run of a root session id, or $null. Session comes from -Session, else the hook input's session_id,
    # else KIRO_SESSION_ID. The hook's cwd is never used: an unrelated session in the same folder must get nothing.
    param([string]$Session, [AllowNull()][object]$HookInput, [string]$RegistryPath)

    $id = $Session
    if (-not $id -and $null -ne $HookInput)
    {
        $id = $HookInput.SessionId
    }

    if (-not $id)
    {
        $id = [System.Environment]::GetEnvironmentVariable('KIRO_SESSION_ID')
    }

    if (-not $id -or $id -cnotmatch $script:SessionIdPattern)
    {
        return $null
    }

    $registry = Get-IpeRunRegistryPath -RegistryPath $RegistryPath
    foreach ($run in (Read-IpeRunRegistry -Path $registry))
    {
        if ($run.ledger -and $run.sessions -ccontains $id)
        {
            return [pscustomobject]@{ Session = $id; Run = $run }
        }
    }

    return $null
}

function Limit-IpeAtSpace
{
    # Text cut at the first space at or after After characters, so no word (and no SHA) is split.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [Parameter(Mandatory)][int]$After)

    if ($Text.Length -le $After)
    {
        return $Text
    }

    $space = $Text.IndexOf(' ', $After)
    if ($space -lt 0)
    {
        return $Text
    }

    return $Text.Substring(0, $space) + ' ' + [char]0x2026
}

function Get-IpeCardLength
{
    # Characters the lines take on stdout, counting a CRLF after every line.
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Lines)

    $total = 0
    foreach ($line in $Lines)
    {
        $total += $line.Length + 2
    }

    return $total
}

function Get-IpeLedgerCell
{
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Cells, [Parameter(Mandatory)][hashtable]$Columns, [Parameter(Mandatory)][string]$Key)

    if (-not $Columns.ContainsKey($Key) -or $Columns[$Key] -ge $Cells.Count)
    {
        return ''
    }

    return $Cells[$Columns[$Key]]
}

function Get-IpeStateCardSection
{
    # The PROMPTS.md section a root re-reads for a ticket in this state.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$State)

    if ($State -match '(?i)review')
    {
        return 'Ticket review'
    }

    if ($State -match '(?i)merge')
    {
        return 'Merger'
    }

    if ($State -match '(?i)decision')
    {
        return 'Resume after decision'
    }

    return 'Implementer'
}

function New-IpeStateCard
{
    # The state card lines for a registered run, at most MaxChars (Get-IpeCardLength). Over the limit it drops the
    # decision summaries, then keeps only the last workflow per ticket, then cuts whole ticket and decision lines,
    # keeping a marker, the handoff line and the re-read list at the end.
    param([Parameter(Mandatory)][object]$Run, [Parameter(Mandatory)][string]$Session, [Parameter(Mandatory)][int]$MaxChars)

    $info = Read-IpeText -Path $Run.ledger
    $table = Find-IpeLedgerTable -Text $info.Text -LedgerPath $Run.ledger
    $contents = [string[]]@($table.Segments | ForEach-Object { $_.Content })

    $bullets = [System.Collections.Generic.List[string]]::new()
    foreach ($name in $script:StateCardHeaderBullets)
    {
        for ($i = 0; $i -lt $table.HeaderIndex; $i++)
        {
            if ($contents[$i] -match "^\s*-\s+$([regex]::Escape($name))\b")
            {
                $bullets.Add((Limit-IpeAtSpace -Text $contents[$i].Trim() -After 200))
                break
            }
        }
    }

    $rows = [System.Collections.Generic.List[object]]::new()
    for ($i = $table.FirstRow; $i -lt $table.End; $i++)
    {
        $cells = Split-IpeTableCells -Line $contents[$i]
        $state = Get-IpeLedgerCell -Cells $cells -Columns $table.Columns -Key 'State'
        if (-not $cells[0] -or $state.Trim() -in @('resolved', 'not started'))
        {
            continue
        }

        $workflows = @((Get-IpeLedgerCell -Cells $cells -Columns $table.Columns -Key 'Workflow') -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $notes = @((Get-IpeLedgerCell -Cells $cells -Columns $table.Columns -Key 'Note') -split ';\s+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $rows.Add([pscustomobject]@{
                Ticket = $cells[0]
                State = $state
                Worktree = Get-IpeLedgerCell -Cells $cells -Columns $table.Columns -Key 'Worktree'
                SourceHead = Get-IpeLedgerCell -Cells $cells -Columns $table.Columns -Key 'SourceHead'
                Workflows = [string[]]$workflows
                Sessions = Get-IpeLedgerCell -Cells $cells -Columns $table.Columns -Key 'Session'
                OpenFindings = if ($table.Columns.ContainsKey('OpenFindings')) { Get-IpeLedgerCell -Cells $cells -Columns $table.Columns -Key 'OpenFindings' } else { $null }
                Notes = [string[]]@($notes | Select-Object -Last 2 | ForEach-Object { Limit-IpeAtSpace -Text $_ -After 160 })
            })
    }

    $decisions = [System.Collections.Generic.List[object]]::new()
    $inDecisions = $false
    foreach ($line in $contents)
    {
        if ($line -match '^##\s')
        {
            $inDecisions = $line -match '^##\s+Decisions\s*$'
            continue
        }

        if ($inDecisions -and $line -match '^- ([A-Za-z0-9]+-D\d+)\b(.*)$')
        {
            $decisions.Add([pscustomobject]@{ Id = $Matches[1]; Text = $Matches[2].Trim(); SupersededBy = $null })
        }
    }

    for ($j = 0; $j -lt $decisions.Count; $j++)
    {
        foreach ($match in [regex]::Matches($decisions[$j].Text, '(?i)supersedes\s+([A-Za-z0-9]+-D\d+)'))
        {
            foreach ($earlier in @($decisions | Select-Object -First $j))
            {
                if ($earlier.Id -ceq $match.Groups[1].Value)
                {
                    $earlier.SupersededBy = $decisions[$j].Id
                }
            }
        }
    }

    $rulesLine = "rules: $($Run.rules) (rules file not found)"
    if ($Run.rules -and (Test-Path -LiteralPath $Run.rules -PathType Leaf))
    {
        $rulesText = [System.IO.File]::ReadAllText($Run.rules)
        $version = [regex]::Match($rulesText, '(?m)^Rules version:[ \t]*(.+?)[ \t]*\r?$')
        $model = [regex]::Match($rulesText, '(?m)^Model:[ \t]*`?([^`\r\n]+?)`?[ \t]*\r?$')
        $versionText = if ($version.Success) { $version.Groups[1].Value } else { 'not found' }
        $modelText = if ($model.Success -and $model.Groups[1].Value -notmatch '^<.*>$') { $model.Groups[1].Value } else { 'not set' }
        $rulesLine = "rules: $($Run.rules) (Rules version: $versionText; Model: $modelText)"
    }

    $handoffLine = "handoff: $($Run.handoff) (not found)"
    if ($Run.handoff -and (Test-Path -LiteralPath $Run.handoff -PathType Leaf))
    {
        $written = [System.IO.File]::GetLastWriteTimeUtc($Run.handoff).ToString('yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
        $handoffLine = "handoff: $($Run.handoff) (written ${written}Z)"
    }

    $skillDir = [System.IO.Path]::GetFullPath((Join-Path $script:ModuleRoot '..\..\implement-spec'))
    if (-not (Test-Path -LiteralPath $skillDir -PathType Container))
    {
        $skillDir = '<implement-spec dir>'
    }

    $sections = [ordered]@{}
    foreach ($row in $rows)
    {
        $section = Get-IpeStateCardSection -State $row.State
        if (-not $sections.Contains($section))
        {
            $sections[$section] = [System.Collections.Generic.List[string]]::new()
        }

        $sections[$section].Add($row.Ticket)
    }

    $now = [DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
    for ($level = 0; $level -le 2; $level++)
    {
        $lines = [System.Collections.Generic.List[string]]::new()
        $lines.Add("implement-spec state card (${now}Z, root session $Session)")
        $lines.Add($rulesLine)
        $lines.Add("ledger: $($Run.ledger)")
        $lines.AddRange([string[]]$bullets.ToArray())
        $lines.Add($(if ($rows.Count -gt 0) { 'Tickets in flight:' } else { 'Tickets in flight: none' }))
        foreach ($row in $rows)
        {
            $keep = if ($level -ge 2) { 1 } else { 3 }
            $lines.Add("- $($row.Ticket): $($row.State); worktree $($row.Worktree); Source HEAD $($row.SourceHead)")
            $lines.Add("  workflows: $(if ($row.Workflows.Count -gt 0) { ($row.Workflows | Select-Object -Last $keep) -join '; ' } else { 'none' })")
            $lines.Add("  sessions: $(if ($row.Sessions) { $row.Sessions } else { 'none' })")
            $lines.Add("  open findings: $(if ($null -eq $row.OpenFindings) { 'not tracked' } elseif ($row.OpenFindings) { $row.OpenFindings } else { 'none' })")
            $lines.Add("  notes: $(if ($row.Notes.Count -gt 0) { $row.Notes -join '; ' } else { 'none' })")
        }

        if ($decisions.Count -eq 0)
        {
            $lines.Add('Decisions: none')
        }
        elseif ($level -ge 1)
        {
            $lines.Add('Decisions: ' + (@($decisions | ForEach-Object { if ($_.SupersededBy) { "$($_.Id) (superseded by $($_.SupersededBy))" } else { $_.Id } }) -join ', '))
        }
        else
        {
            $lines.Add('Decisions:')
            foreach ($decision in $decisions)
            {
                $summary = if ($decision.Text.Length -gt 80) { $decision.Text.Substring(0, 80) + [char]0x2026 } else { $decision.Text }
                $superseded = if ($decision.SupersededBy) { " (superseded by $($decision.SupersededBy))" } else { '' }
                $lines.Add("- $($decision.Id) $summary$superseded")
            }
        }

        $tailStart = $lines.Count
        $lines.Add($handoffLine)
        $lines.Add('Re-read in full before acting:')
        $lines.Add("- $($Run.rules)")
        $lines.Add("- $($Run.ledger)")
        $lines.Add("- $($Run.handoff)")
        $lines.Add("- $(Join-Path $skillDir 'SKILL.md') (""Watching the run"", ""Relaying decisions"")")
        foreach ($section in $sections.Keys)
        {
            $lines.Add("- $(Join-Path $skillDir 'PROMPTS.md') ""$section"" ($($sections[$section] -join ', '))")
        }

        if ((Get-IpeCardLength -Lines $lines.ToArray()) -le $MaxChars)
        {
            return , [string[]]$lines.ToArray()
        }
    }

    # The handoff line and the re-read list are reserved, so the cut removes ticket and decision lines first.
    $tail = [string[]](@($script:StateCardTruncated) + @($lines | Select-Object -Skip $tailStart))
    $tailLength = Get-IpeCardLength -Lines $tail
    if ($tailLength -le $MaxChars)
    {
        $kept = [System.Collections.Generic.List[string]]::new()
        foreach ($line in @($lines | Select-Object -First $tailStart))
        {
            if ((Get-IpeCardLength -Lines ([string[]]@($kept.ToArray()) + $line)) + $tailLength -gt $MaxChars)
            {
                break
            }

            $kept.Add($line)
        }

        $kept.AddRange($tail)
        return , [string[]]$kept.ToArray()
    }

    $kept = [System.Collections.Generic.List[string]]::new()
    $budget = $MaxChars - ($script:StateCardTruncated.Length + 2)
    foreach ($line in $lines)
    {
        if ((Get-IpeCardLength -Lines ([string[]]@($kept.ToArray()) + $line)) -gt $budget)
        {
            break
        }

        $kept.Add($line)
    }

    $kept.Add($script:StateCardTruncated)
    return , [string[]]$kept.ToArray()
}

function Add-IpeLedgerNote
{
    # Appends Line as the last line of the ledger's '## Notes' section (the heading is appended when missing), keeping
    # the BOM, the newline style and every other byte.
    param([Parameter(Mandatory)][string]$LedgerPath, [Parameter(Mandatory)][string]$Line)

    $info = Read-IpeText -Path $LedgerPath
    $segments = Split-IpeLineSegments -Text $info.Text
    $heading = -1
    for ($i = 0; $i -lt $segments.Count; $i++)
    {
        if ($segments[$i].Content -match '^##\s+Notes\s*$')
        {
            $heading = $i
            break
        }
    }

    if ($heading -ge 0)
    {
        $last = $heading
        for ($k = $heading + 1; $k -lt $segments.Count -and $segments[$k].Content -notmatch '^#{1,2}\s'; $k++)
        {
            if ($segments[$k].Content.Trim())
            {
                $last = $k
            }
        }

        $previous = $segments[$last]
        $terminator = $previous.Terminator
        if (-not $terminator)
        {
            $previous.Terminator = $info.Newline
        }

        $segments.Insert($last + 1, [pscustomobject]@{ Content = $Line; Terminator = $terminator })
    }
    else
    {
        if ($segments.Count -gt 0)
        {
            if (-not $segments[$segments.Count - 1].Terminator)
            {
                $segments[$segments.Count - 1].Terminator = $info.Newline
            }

            $segments.Add([pscustomobject]@{ Content = ''; Terminator = $info.Newline })
        }

        $segments.Add([pscustomobject]@{ Content = '## Notes'; Terminator = $info.Newline })
        $segments.Add([pscustomobject]@{ Content = ''; Terminator = $info.Newline })
        $segments.Add([pscustomobject]@{ Content = $Line; Terminator = $info.Newline })
    }

    $builder = [System.Text.StringBuilder]::new($info.Text.Length + $Line.Length + 16)
    foreach ($segment in $segments)
    {
        [void]$builder.Append($segment.Content).Append($segment.Terminator)
    }

    Write-IpeText -Path $LedgerPath -Text $builder.ToString() -HasBom $info.HasBom
}

function Register-Run
{
    [CmdletBinding(DefaultParameterSetName = 'Register')]
    param(
        [Parameter(Mandatory)][string]$LedgerPath,
        [Parameter(Mandatory, ParameterSetName = 'Register')][string]$Session,
        [Parameter(ParameterSetName = 'Register')][string]$RulesPath,
        [Parameter(ParameterSetName = 'Register')][string]$HandoffPath,
        [Parameter(Mandatory, ParameterSetName = 'Remove')][switch]$Remove,
        [string]$RegistryPath,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $LedgerPath -Name 'LedgerPath'
    $registry = Get-IpeRunRegistryPath -RegistryPath $RegistryPath
    if (-not $Remove)
    {
        if ($Session -cnotmatch $script:SessionIdPattern)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Session '$Session' is not a Kiro session id (sess_ and a lowercase GUID)" -Category InvalidArgument)
        }

        if (-not (Test-Path -LiteralPath $LedgerPath -PathType Leaf))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-LedgerPath $LedgerPath does not exist" -Category InvalidArgument)
        }

        foreach ($name in @('RulesPath', 'HandoffPath'))
        {
            if ($PSBoundParameters.ContainsKey($name))
            {
                Assert-IpeAbsolutePath -Path ([string]$PSBoundParameters[$name]) -Name $name
            }
        }
    }

    $runs = Read-IpeRunRegistry -Path $registry
    $index = -1
    for ($i = 0; $i -lt $runs.Count; $i++)
    {
        if (Test-IpeSamePath $runs[$i].ledger $LedgerPath)
        {
            $index = $i
            break
        }
    }

    if ($Remove)
    {
        if ($index -lt 0)
        {
            return [pscustomobject]@{ ExitCode = 0; RegistryPath = $registry; Run = $null; Report = [string[]]@("run registry ${registry}: no run for $LedgerPath; nothing removed") }
        }

        $removed = $runs[$index]
        $runs.RemoveAt($index)
        Write-IpeRunRegistry -Path $registry -Runs $runs
        return [pscustomobject]@{ ExitCode = 0; RegistryPath = $registry; Run = $removed; Report = [string[]]@("run registry ${registry}: removed the run for $LedgerPath (sessions $($removed.sessions -join ', '))") }
    }

    if ($index -lt 0)
    {
        $runs.Add((ConvertTo-IpeRunEntry -Run ([pscustomobject]@{ ledger = (Get-IpeNormalPath $LedgerPath) })))
        $index = $runs.Count - 1
    }

    $entry = $runs[$index]
    if ($RulesPath)
    {
        $entry.rules = $RulesPath
    }

    if ($HandoffPath)
    {
        $entry.handoff = $HandoffPath
    }

    $added = $entry.sessions -cnotcontains $Session
    if ($added)
    {
        $entry.sessions = [string[]](@($entry.sessions) + $Session)
    }

    $entry.updated_utc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    Write-IpeRunRegistry -Path $registry -Runs $runs
    $action = if ($added) { 'registered' } else { 'already registered' }
    return [pscustomobject]@{
        ExitCode = 0
        RegistryPath = $registry
        Run = $entry
        Report = [string[]]@(
            "run registry ${registry}: session $Session $action for $($entry.ledger)"
            "rules $($entry.rules); handoff $($entry.handoff); sessions $($entry.sessions -join ', ')"
        )
    }
}

function Get-RunActivity
{
    <# .SYNOPSIS Read-only workflow ledger and transcript diagnostics. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LedgerPath,
        [string]$ActivityPath,
        [string]$TranscriptPath,
        [string]$RegistryPath,
        [ValidateRange(1, 200)][int]$MaxLines = 20,
        [string]$ConfigPath
    )

    foreach ($item in @(
            @{ Name = 'LedgerPath'; Value = $LedgerPath; Required = $true }
            @{ Name = 'ActivityPath'; Value = $ActivityPath; Required = $false }
            @{ Name = 'TranscriptPath'; Value = $TranscriptPath; Required = $false }
            @{ Name = 'RegistryPath'; Value = $RegistryPath; Required = $false }))
    {
        if ($item.Value)
        {
            Assert-IpeAbsolutePath -Path $item.Value -Name $item.Name
        }
    }

    if (-not (Test-Path -LiteralPath $LedgerPath -PathType Leaf))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-LedgerPath $LedgerPath does not exist" -Category ObjectNotFound)
    }

    $sources = [System.Collections.Generic.List[object]]::new()
    $missingSources = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($item in @(
            @{ Name = 'ledger'; Path = $LedgerPath }
            @{ Name = 'activity'; Path = $ActivityPath }
            @{ Name = 'transcript'; Path = $TranscriptPath }))
    {
        if (-not $item.Path)
        {
            continue
        }

        if (-not (Test-Path -LiteralPath $item.Path -PathType Leaf))
        {
            if ($item.Name -eq 'ledger')
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-$($item.Name)Path $($item.Path) does not exist" -Category ObjectNotFound)
            }

            $missingSources.Add("$($item.Name): $($item.Path)")
            continue
        }

        $normal = Get-IpeNormalPath $item.Path
        if ($seen.Add($normal))
        {
            try
            {
                $lines = [string[]](Split-IpeLines ([System.IO.File]::ReadAllText($normal)))
                $lastWrite = [System.IO.File]::GetLastWriteTimeUtc($normal)
                $sources.Add([pscustomobject]@{
                        Name = $item.Name
                        Path = $normal
                        Lines = $lines
                        LastWriteUtc = $lastWrite
                    })
            }
            catch
            {
                $missingSources.Add("$($item.Name): $($item.Path) (unreadable: $($_.Exception.Message))")
            }
        }
    }

    $last = $sources | Sort-Object LastWriteUtc -Descending | Select-Object -First 1
    $lastTranscript = $sources | Where-Object { $_.Name -eq 'transcript' } | Sort-Object LastWriteUtc -Descending | Select-Object -First 1
    $activityLines = [System.Collections.Generic.List[object]]::new()
    $throttleEvidence = [System.Collections.Generic.List[string]]::new()
    $errorEvidence = [System.Collections.Generic.List[string]]::new()
    $verifiers = [ordered]@{}
    $terminalVerifiers = [ordered]@{}
    $verifierStatusPattern = 'open|running|pending|paused|failed|unknown|completed|succeeded|success|done|finished|cancelled|canceled|skipped|error|timeout|timed-out'
    $terminalVerifierStatuses = @('failed', 'completed', 'succeeded', 'success', 'done', 'finished', 'cancelled', 'canceled', 'skipped', 'error', 'timeout', 'timed-out')
    foreach ($source in @($sources | Sort-Object LastWriteUtc))
    {
        foreach ($line in $source.Lines)
        {
            if ($line -match '(?i)(workflow|step|launch|thrott|error|fail|verif|sub.?agent|paused|running)')
            {
                $activityLines.Add([pscustomobject]@{ Source = $source.Name; Text = $line })
            }

            if ($line -match '(?i)thrott')
            {
                $throttleEvidence.Add("$($source.Name): $line")
            }

            if (($line -match '(?i)(?:error|fail(?:ed|ure)?|timeout)') -and $line -notmatch '(?i)thrott')
            {
                $errorEvidence.Add("$($source.Name): $line")
            }

            $verifierMatch = [regex]::Match($line, "(?i)(?:verifier(?:[- ]sub.?agent)?|sub.?agent[^\r\n]*verifier)[^\r\n]*?(?<id>wf_[0-9a-f]{16})")
            if (-not $verifierMatch.Success)
            {
                continue
            }

            $id = $verifierMatch.Groups['id'].Value
            $status = 'unknown'
            $statusMatch = [regex]::Match($line, "(?i)\b(?:status|state)\s*[:=]?\s*($verifierStatusPattern)\b")
            if ($statusMatch.Success)
            {
                $status = $statusMatch.Groups[1].Value.ToLowerInvariant()
            }
            else
            {
                $prefixMatch = [regex]::Match($line, "(?i)\b($verifierStatusPattern)\b(?=[^\r\n]*(?:verifier(?:[- ]sub.?agent)?|sub.?agent[^\r\n]*verifier))")
                if ($prefixMatch.Success)
                {
                    $status = $prefixMatch.Groups[1].Value.ToLowerInvariant()
                }
                else
                {
                    $suffix = $line.Substring($verifierMatch.Index + $verifierMatch.Length)
                    $suffixMatch = [regex]::Match($suffix, "(?i)\b($verifierStatusPattern)\b")
                    if ($suffixMatch.Success)
                    {
                        $status = $suffixMatch.Groups[1].Value.ToLowerInvariant()
                    }
                }
            }

            # Later records replace earlier records for the same verifier. Terminal workers are reported separately,
            # never as open work, while a later active record can make the ID open again.
            if ($terminalVerifierStatuses -contains $status)
            {
                $terminalVerifiers[$id] = $status
                [void]$verifiers.Remove($id)
            }
            else
            {
                $verifiers[$id] = $status
                [void]$terminalVerifiers.Remove($id)
            }
        }
    }

    $registry = Get-IpeRunRegistryPath -RegistryPath $RegistryPath
    $registered = $null
    $registryError = $null
    if (Test-Path -LiteralPath $registry -PathType Leaf)
    {
        try
        {
            $registered = @(Read-IpeRunRegistry -Path $registry | Where-Object { Test-IpeSamePath $_.ledger $LedgerPath }) | Select-Object -First 1
        }
        catch
        {
            $registryError = $_.Exception.Message
        }
    }

    $report = [System.Collections.Generic.List[string]]::new()
    $report.Add("ledger=$([System.IO.Path]::GetFullPath($LedgerPath))")
    if ($last)
    {
        $report.Add("last_activity_utc=$($last.LastWriteUtc.ToString('o')) source=$($last.Path)")
    }
    else
    {
        $report.Add('last_activity_utc=unknown (no readable activity source)')
    }

    if ($lastTranscript)
    {
        $report.Add("last_transcript_activity_utc=$($lastTranscript.LastWriteUtc.ToString('o')) source=$($lastTranscript.Path)")
    }
    else
    {
        $report.Add('last_transcript_activity_utc=unknown (no readable transcript source)')
    }

    if ($ActivityPath -or $TranscriptPath)
    {
        $report.Add("activity_sources=$((@($sources | ForEach-Object { $_.Path }) -join ', '))")
    }
    else
    {
        $report.Add('activity_sources=ledger only (no ActivityPath or TranscriptPath supplied)')
    }

    if ($missingSources.Count -gt 0)
    {
        $report.Add("missing_activity_sources=$($missingSources -join '; ')")
    }
    else
    {
        $report.Add('missing_activity_sources=none')
    }

    $registryState = if ($registryError) { "unknown (unreadable: $registryError)" } elseif ($registered) { $registry } elseif (Test-Path -LiteralPath $registry -PathType Leaf) { "$registry (no matching ledger entry)" } else { "unknown (not found: $registry)" }
    $report.Add("run_registry=$registryState")
    if ($registered)
    {
        $report.Add("rules=$(if ($registered.rules) { $registered.rules } else { 'unknown' })")
        $report.Add("handoff=$(if ($registered.handoff) { $registered.handoff } else { 'unknown' })")
        $report.Add("sessions=$(if (@($registered.sessions).Count -gt 0) { $registered.sessions -join ', ' } else { 'unknown' })")
    }
    else
    {
        $report.Add('rules=unknown')
        $report.Add('handoff=unknown')
        $report.Add('sessions=unknown')
    }

    $report.Add("throttle_count=$($throttleEvidence.Count)$(if ($throttleEvidence.Count -eq 0) { ' (no matching evidence in supplied sources)' } else { '' })")
    $report.Add("error_count=$($errorEvidence.Count)$(if ($errorEvidence.Count -eq 0) { ' (no matching evidence in supplied sources)' } else { '' })")
    if ($throttleEvidence.Count -gt 0)
    {
        $report.Add('throttle_evidence:')
        $report.AddRange([string[]]@($throttleEvidence | Select-Object -Last $MaxLines))
    }
    if ($errorEvidence.Count -gt 0)
    {
        $report.Add('error_evidence:')
        $report.AddRange([string[]]@($errorEvidence | Select-Object -Last $MaxLines))
    }

    if ($verifiers.Count -gt 0)
    {
        $report.Add('open_verifier_subagents:')
        foreach ($id in $verifiers.Keys)
        {
            $report.Add("  $id status=$($verifiers[$id])")
        }
    }
    elseif ($terminalVerifiers.Count -gt 0)
    {
        $report.Add('open_verifier_subagents=none (all observed verifier workers are terminal)')
    }
    else
    {
        $report.Add('open_verifier_subagents=unknown (no verifier sub-agent status evidence)')
    }

    if ($terminalVerifiers.Count -gt 0)
    {
        $report.Add('terminal_verifier_subagents:')
        foreach ($id in $terminalVerifiers.Keys)
        {
            $report.Add("  $id status=$($terminalVerifiers[$id])")
        }
    }

    $recent = @($activityLines | Select-Object -Last $MaxLines)
    if ($recent.Count -gt 0)
    {
        $report.Add('recent_activity:')
        foreach ($entry in $recent)
        {
            $report.Add("[$($entry.Source)] $($entry.Text)")
        }
    }
    else
    {
        $report.Add('recent_activity=unknown (no activity lines recorded)')
    }

    return [pscustomobject]@{
        ExitCode = 0
        LedgerPath = Get-IpeNormalPath $LedgerPath
        ActivityPath = if ($ActivityPath) { Get-IpeNormalPath $ActivityPath } else { $null }
        TranscriptPath = if ($TranscriptPath) { Get-IpeNormalPath $TranscriptPath } else { $null }
        LastActivityUtc = if ($last) { $last.LastWriteUtc } else { $null }
        LastTranscriptActivityUtc = if ($lastTranscript) { $lastTranscript.LastWriteUtc } else { $null }
        ThrottleCount = $throttleEvidence.Count
        ErrorCount = $errorEvidence.Count
        OpenVerifierSubagents = $verifiers
        TerminalVerifierSubagents = $terminalVerifiers
        Report = $report.ToArray()
    }
}

function Get-StateCard
{
    [CmdletBinding()]
    param(
        [string]$Session,
        [switch]$Stdin,
        [string]$RegistryPath,
        [int]$MaxChars = 3000,
        [string]$ConfigPath
    )

    # Runs as a PostCompact hook: it never throws, and a session that is not a registered root prints nothing.
    $nothing = [pscustomobject]@{ ExitCode = 0; Session = $null; Card = ''; Report = [string[]]@() }
    try
    {
        $hookInput = if ($Stdin) { ConvertFrom-IpeHookInput -Text ([Console]::In.ReadToEnd()) } else { $null }
        $found = Find-IpeRegisteredRun -Session $Session -HookInput $hookInput -RegistryPath $RegistryPath
    }
    catch
    {
        return $nothing
    }

    if ($null -eq $found)
    {
        return $nothing
    }

    try
    {
        $lines = New-IpeStateCard -Run $found.Run -Session $found.Session -MaxChars $MaxChars
    }
    catch
    {
        $lines = [string[]]@("implement-spec state card: cannot read the run ledger $($found.Run.ledger)")
    }

    return [pscustomobject]@{ ExitCode = 0; Session = $found.Session; Card = ($lines -join "`n"); Report = $lines }
}

function Write-CompactionNote
{
    [CmdletBinding()]
    param(
        [string]$Session,
        [switch]$Stdin,
        [string]$RegistryPath,
        [string]$ConfigPath
    )

    # Runs as a PreCompact hook: exit code always 0, because exit 2 would cancel the compaction.
    $nothing = [pscustomobject]@{ ExitCode = 0; Session = $null; Note = $null; Report = [string[]]@() }
    try
    {
        $hookInput = if ($Stdin) { ConvertFrom-IpeHookInput -Text ([Console]::In.ReadToEnd()) } else { $null }
        $found = Find-IpeRegisteredRun -Session $Session -HookInput $hookInput -RegistryPath $RegistryPath
    }
    catch
    {
        return $nothing
    }

    if ($null -eq $found)
    {
        return $nothing
    }

    $field = {
        param($Name)
        $value = if ($null -ne $hookInput) { $hookInput.$Name } else { $null }
        if ($value) { $value } else { 'unknown' }
    }
    $stamp = [DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
    $note = "- ${stamp}Z: root session $($found.Session) compacted (reason $(& $field 'Reason'), $(& $field 'MessageCount') messages, compaction $(& $field 'CompactionId'))."
    try
    {
        Add-IpeLedgerNote -LedgerPath $found.Run.ledger -Line $note
    }
    catch
    {
        [Console]::Error.WriteLine("warning: compaction note not written to $($found.Run.ledger): $($_.Exception.Message)")
    }

    return [pscustomobject]@{ ExitCode = 0; Session = $found.Session; Note = $note; Report = [string[]]@($script:CompactionInstruction) }
}

$script:ReviewCleanupCategories = @('reuse', 'simplification', 'efficiency', 'altitude')
$script:DeferredSections = [ordered]@{
    cleanup = @('Cleanup', 'Fixed in one batch at the cross-ticket review (implement-spec step 7) or the final review (step 8).')
    unverified = @('Unverified', 'Correctness findings no verifier checked (`unverified (sweep)`): recorded, not blocking.')
    conventions = @('Conventions', 'For /retro, which turns repeated ones into analyzer or .editorconfig rules. Never fixed in the run.')
}

function Get-IpeFindingGate
{
    # The merge gate of one review finding, from its category slug and verdict alone (scripts README "Review gate").
    param([AllowNull()][AllowEmptyString()][string]$Category, [AllowNull()][AllowEmptyString()][string]$Verdict)

    $slug = ([string]$Category).Trim().ToLowerInvariant()
    $judged = ([string]$Verdict).Trim()
    if ($judged.EndsWith(' (self-check)', [System.StringComparison]::OrdinalIgnoreCase))
    {
        $judged = $judged.Substring(0, $judged.Length - ' (self-check)'.Length).Trim()
    }

    $gate = if ($slug -eq 'test-coverage') { @('follow-up', 'test-coverage') }
    elseif ($slug -eq 'conventions') { @('deferred', 'conventions') }
    elseif ($script:ReviewCleanupCategories -contains $slug) { @('deferred', 'cleanup') }
    elseif ($judged -eq 'CONFIRMED') { @('blocking', $null) }
    elseif ($judged -eq 'unverified (sweep)') { @('deferred', 'unverified') }
    else { @('decide', $null) }
    return [pscustomobject]@{ Gate = $gate[0]; Handling = $gate[1] }
}

function Get-IpeGateLine
{
    param([Parameter(Mandatory)][string]$Gate, [AllowNull()][string]$Handling)

    switch ("$Gate/$Handling")
    {
        'blocking/' { return '- Gate: blocking (fix before merge)' }
        'decide/' { return "- Gate: decide (fix within the ticket's acceptance criteria, or record a disposition for the repair reviewer)" }
        'deferred/cleanup' { return '- Gate: deferred, cleanup (recorded in deferred-findings.md; fixed at the cross-ticket or final review)' }
        'deferred/unverified' { return '- Gate: deferred, unverified (recorded in deferred-findings.md; not blocking)' }
        'deferred/conventions' { return '- Gate: deferred, conventions (recorded in deferred-findings.md for /retro; never fixed in the run)' }
        'follow-up/test-coverage' { return '- Gate: follow-up, test-coverage (not blocking; root files one follow-up ticket for this ticket before merge)' }
    }

    throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "no gate line for gate '$Gate' handling '$Handling'")
}

function Add-IpeDeferredFindings
{
    # Rebuilds the run-level deferred-findings.md with the rows already in it plus new (Ticket, Round, Finding) rows per
    # section. Returns the number of rows added.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows)

    $sections = [ordered]@{}
    foreach ($key in $script:DeferredSections.Keys)
    {
        $sections[$key] = [System.Collections.Generic.List[string[]]]::new()
    }

    if (Test-Path -LiteralPath $Path -PathType Leaf)
    {
        $current = $null
        foreach ($line in [System.IO.File]::ReadAllText($Path).Replace("`r`n", "`n").Split("`n"))
        {
            if ($line -match '^## (.+)$')
            {
                $heading = $Matches[1].Trim()
                $current = $null
                foreach ($key in $script:DeferredSections.Keys)
                {
                    if ($script:DeferredSections[$key][0] -eq $heading)
                    {
                        $current = $key
                    }
                }

                continue
            }

            if ($current -and $line.TrimStart().StartsWith('|'))
            {
                $cells = Split-IpeTableCells -Line $line
                if ($cells.Count -ge 6 -and $cells[0] -ne 'Ticket' -and $cells[0] -notmatch '^-+$')
                {
                    $sections[$current].Add([string[]]$cells[0..5])
                }
            }
        }
    }

    $added = 0
    foreach ($row in $Rows)
    {
        $cells = [string[]]@(foreach ($value in @($row.Ticket, $row.Round, $row.Finding, $row.Location, $row.Category, $row.Summary))
            {
                ConvertTo-IpeTableValue -Value ([regex]::Replace([string]$value, '\s*\r?\n\s*', ' '))
            })
        $existing = $sections[$row.Section]
        if (@($existing | Where-Object { $_[0] -eq $cells[0] -and $_[1] -eq $cells[1] -and $_[2] -eq $cells[2] }).Count -eq 0)
        {
            $existing.Add($cells)
            $added++
        }
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# Deferred review findings')
    $lines.Add('')
    $lines.Add('Written by Export-ReviewFindings. Never fixed in the ticket that found them.')
    foreach ($key in $script:DeferredSections.Keys)
    {
        $lines.Add('')
        $lines.Add("## $($script:DeferredSections[$key][0])")
        $lines.Add('')
        $lines.Add($script:DeferredSections[$key][1])
        $lines.Add('')
        $lines.Add('| Ticket | Round | Finding | Location | Category | Summary |')
        $lines.Add('| --- | --- | --- | --- | --- | --- |')
        foreach ($cells in $sections[$key])
        {
            $lines.Add("| $($cells -join ' | ') |")
        }
    }

    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName((Get-IpeNormalPath $Path)))
    [System.IO.File]::WriteAllText($Path, ($lines -join "`n") + "`n", [System.Text.UTF8Encoding]::new($false))
    return $added
}

. (Join-Path $PSScriptRoot 'SpecGate.ps1')
. (Join-Path $PSScriptRoot 'SpecPolicyGate.ps1')

function Export-ReviewFindings
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RunDir,
        [Parameter(Mandatory)][string]$Out,
        [switch]$IncludeDropped,
        [string]$Ticket,
        [string]$DeferredFile,
        [switch]$V2Audit,
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $RunDir -Name 'RunDir'
    Assert-IpeAbsolutePath -Path $Out -Name 'Out'
    if ($V2Audit -or (Test-Path -LiteralPath (Join-Path $RunDir 'spec-receipt.json')) -or (Test-Path -LiteralPath (Join-Path $RunDir 'repair-v2.json')))
    {
        if ($DeferredFile -or $IncludeDropped) { throw 'V2 exports use the run advisory backlog, not legacy exporter options' }
        return Export-IpeSpecRound $RunDir $Out $Ticket
    }
    if ([bool]$Ticket -ne [bool]$DeferredFile)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-Ticket and -DeferredFile go together: pass both to append deferred findings, or neither' -Category InvalidArgument)
    }

    if ($Ticket)
    {
        Assert-IpeName -Value $Ticket -Name 'Ticket'
        Assert-IpeAbsolutePath -Path $DeferredFile -Name 'DeferredFile'
    }

    $verifiedPath = Join-Path $RunDir 'verified.json'
    $repairPath = Join-Path $RunDir 'repair-result.json'
    $checks = @()
    $regression = $null
    if (Test-Path -LiteralPath $verifiedPath -PathType Leaf)
    {
        $kind = 'review'
        $verified = Read-IpeJsonFile -Path $verifiedPath -ErrorId 'Ipe.ReviewRunInvalid'
        if ($null -eq $verified.PSObject.Properties['kept'])
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$verifiedPath has no 'kept' list" -Category InvalidData)
        }

        $kept = @(Get-IpeJsonValue $verified 'kept' | Where-Object { $null -ne $_ })
        $dropped = @(Get-IpeJsonValue $verified 'dropped' | Where-Object { $null -ne $_ })
    }
    elseif (Test-Path -LiteralPath $repairPath -PathType Leaf)
    {
        $kind = 'repair'
        $verified = Read-IpeJsonFile -Path $repairPath -ErrorId 'Ipe.ReviewRunInvalid'
        foreach ($name in @('checks', 'findings'))
        {
            if ($null -eq $verified.PSObject.Properties[$name])
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$repairPath has no '$name' list" -Category InvalidData)
            }
        }

        $checks = @(Get-IpeJsonValue $verified 'checks' | Where-Object { $null -ne $_ })
        $regression = [string](Get-IpeJsonValue $verified 'regressionEvidence')
        $kept = @(Get-IpeJsonValue $verified 'findings' | Where-Object { $null -ne $_ })
        $dropped = @()
    }
    else
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "no verified.json or repair-result.json in $RunDir" -Category ObjectNotFound)
    }

    $paramsPath = Join-Path $RunDir 'params.json'
    $params = if (Test-Path -LiteralPath $paramsPath -PathType Leaf) { Read-IpeJsonFile -Path $paramsPath -ErrorId 'Ipe.ReviewRunInvalid' } else { $null }
    $reviewPins = $null
    $reviewBase = [string](Get-IpeJsonValue $params 'base_sha')
    $reviewHead = [string](Get-IpeJsonValue $params 'head_sha')
    $reviewSourceTree = [string](Get-IpeJsonValue $params 'source_tree')
    if (-not $reviewSourceTree) { $reviewSourceTree = [string](Get-IpeJsonValue $params 'repo_dir') }
    $reviewContextPath = [string](Get-IpeJsonValue $params 'context_path')
    $reviewDiff = Get-IpeJsonValue $params 'diff'
    $reviewPatchPath = if ($kind -eq 'repair') { [string](Get-IpeJsonValue $params 'patch_path') } else { [string](Get-IpeJsonValue $reviewDiff 'path') }
    $reviewPatchHash = [string](Get-IpeJsonValue $params 'patch_sha256')
    if (-not $reviewPatchHash -and $reviewPatchPath -and (Test-Path -LiteralPath $reviewPatchPath -PathType Leaf))
    {
        $reviewPatchHash = (Get-FileHash -LiteralPath $reviewPatchPath -Algorithm SHA256).Hash.ToUpperInvariant()
    }

    $pinDataComplete = $reviewBase -and $reviewHead -and $reviewSourceTree -and $reviewContextPath -and $reviewPatchPath -and $reviewPatchHash
    if ($pinDataComplete)
    {
        foreach ($pin in @(
                @{ Name = 'source_tree'; Value = $reviewSourceTree; Type = 'Container' }
                @{ Name = 'context_path'; Value = $reviewContextPath; Type = 'Leaf' }
                @{ Name = 'patch_path'; Value = $reviewPatchPath; Type = 'Leaf' }))
        {
            try { Assert-IpeAbsolutePath -Path $pin.Value -Name $pin.Name } catch { throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$paramsPath has a non-absolute $($pin.Name) pin: $($pin.Value)" -Category InvalidData) }
            if (-not (Test-Path -LiteralPath $pin.Value -PathType $pin.Type))
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$paramsPath points to missing $($pin.Name) $($pin.Value); prepare the review again" -Category ObjectNotFound)
            }
        }

        $reviewPins = [ordered]@{
            base_sha = $reviewBase
            head_sha = $reviewHead
            source_tree = Get-IpeNormalPath $reviewSourceTree
            context_path = Get-IpeNormalPath $reviewContextPath
            patch_path = Get-IpeNormalPath $reviewPatchPath
            patch_sha256 = $reviewPatchHash.ToUpperInvariant()
        }
    }
    $findingsPath = Join-Path $RunDir 'findings.json'
    $scenarios = @()
    if (Test-Path -LiteralPath $findingsPath -PathType Leaf)
    {
        $scenarios = @(Read-IpeJsonFile -Path $findingsPath -ErrorId 'Ipe.ReviewRunInvalid' | ForEach-Object { $_ } | Where-Object { $null -ne $_ })
    }

    $target = [string](Get-IpeJsonValue $params 'target_label')
    $cap = [string](Get-IpeJsonValue $params 'findings_cap')
    $counts = [System.Collections.Generic.List[string]]::new()
    if ($kind -eq 'repair')
    {
        $counts.Add("checks $($checks.Count)")
        $counts.Add("new findings $($kept.Count)")
    }
    else
    {
        foreach ($name in @('pooled', 'deduplicated'))
        {
            $value = Get-IpeJsonValue $verified $name
            if ($null -ne $value)
            {
                $counts.Add("$name $value")
            }
        }

        $counts.Add("kept $($kept.Count)")
        $counts.Add("dropped $($dropped.Count)")
    }

    $listed = if ($IncludeDropped) { $kept.Count + $dropped.Count } else { $kept.Count }
    $capText = if ($cap) { "; the review's findings cap ($cap) is not applied" } else { '' }
    $droppedText = if ($IncludeDropped) { " and all $($dropped.Count) dropped" } else { '' }
    $keptText = if ($kind -eq 'repair') { "all $($kept.Count) new" } else { "all $($kept.Count) kept" }
    $gatePath = [System.IO.Path]::ChangeExtension($Out, '.gate.json')
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# Review findings')
    $lines.Add('')
    $lines.Add("- Target: $(if ($target) { $target } else { 'unknown (no params.json target_label)' })")
    $lines.Add("- Run: $RunDir")
    $lines.Add("- Counts: $($counts -join ', ')")
    $lines.Add("- Listed: $listed ($keptText$droppedText$capText)")
    $gateHeaderIndex = $lines.Count
    $lines.Add('')
    $checkEntries = [System.Collections.Generic.List[object]]::new()
    if ($kind -eq 'repair')
    {
        $lines.Add('')
        $lines.Add('## Checks')
        $lines.Add('')
        foreach ($check in $checks)
        {
            $checkId = [string](Get-IpeJsonValue $check 'id')
            $checkVerdict = [string](Get-IpeJsonValue $check 'verdict')
            $checkEntries.Add([ordered]@{ id = $checkId; verdict = $checkVerdict })
            $lines.Add("- ${checkId}: ${checkVerdict}: $(([string](Get-IpeJsonValue $check 'evidence')).Replace("`r`n", "`n").Trim())")
        }

        $lines.Add('')
        $lines.Add("Regression evidence: $(if ($regression) { $regression.Replace("`r`n", "`n").Trim() } else { 'none given' })")
    }

    $number = 0
    $gateEntries = [System.Collections.Generic.List[object]]::new()
    $deferredRows = [System.Collections.Generic.List[object]]::new()
    $entries = @($kept | ForEach-Object { [pscustomobject]@{ Finding = $_; Dropped = $false } })
    if ($IncludeDropped)
    {
        $entries += @($dropped | ForEach-Object { [pscustomobject]@{ Finding = $_; Dropped = $true } })
    }

    foreach ($entry in $entries)
    {
        $number++
        $finding = $entry.Finding
        $file = [string](Get-IpeJsonValue $finding 'file')
        $line = Get-IpeJsonValue $finding 'line'
        $scenario = [string](Get-IpeJsonValue $finding 'failure_scenario')
        if (-not $scenario)
        {
            foreach ($candidate in $scenarios)
            {
                $candidateFile = [string](Get-IpeJsonValue $candidate 'file')
                if ([string]::Equals($candidateFile.Replace('\', '/'), $file.Replace('\', '/'), [System.StringComparison]::OrdinalIgnoreCase) -and
                    [string](Get-IpeJsonValue $candidate 'line') -eq [string]$line)
                {
                    $scenario = [string](Get-IpeJsonValue $candidate 'failure_scenario')
                    break
                }
            }
        }

        $id = [string](Get-IpeJsonValue $finding 'id')
        if (-not $id -and $kind -eq 'repair')
        {
            $id = "R$number"
        }

        $category = [string](Get-IpeJsonValue $finding 'category')
        $verdict = [string](Get-IpeJsonValue $finding 'verdict')
        $summary = [string](Get-IpeJsonValue $finding 'summary')
        $fallbackReason = [string](Get-IpeJsonValue $finding 'fallback_reason')
        $label = if ($entry.Dropped) { ' (dropped)' } else { '' }
        $location = if ($null -ne $line -and "$line" -ne '') { "${file}:$line" } else { $file }
        $lines.Add('')
        $lines.Add("## $number. ${id}${label}: $location")
        $lines.Add('')
        $lines.Add("- Category: $category")
        $lines.Add("- Verdict: $verdict")
        if (-not $entry.Dropped)
        {
            $gate = Get-IpeFindingGate -Category $category -Verdict $verdict
            $lines.Add((Get-IpeGateLine -Gate $gate.Gate -Handling $gate.Handling))
            $gateEntries.Add([ordered]@{ id = $id; location = $location; category = $category; verdict = $verdict; gate = $gate.Gate; handling = $gate.Handling; summary = $summary; fallback_reason = if ($fallbackReason) { [string]$fallbackReason } else { $null } })
            if ($gate.Gate -eq 'deferred')
            {
                $deferredRows.Add([pscustomobject]@{ Section = $gate.Handling; Ticket = $Ticket; Round = [System.IO.Path]::GetFileNameWithoutExtension($Out); Finding = $id; Location = $location; Category = $category; Summary = $summary })
            }
        }

        $angles = @(Get-IpeJsonValue $finding 'angles' | Where-Object { $_ })
        if ($angles.Count -gt 0)
        {
            $lines.Add("- Angles: $($angles -join ', ')")
        }

        foreach ($part in @(@('Summary', $summary), @('Failure scenario', $scenario), @('Evidence', [string](Get-IpeJsonValue $finding 'evidence'))))
        {
            if ($part[1])
            {
                $lines.Add('')
                $lines.Add("$($part[0]): $($part[1].Replace("`r`n", "`n").Trim())")
            }
        }
        if ($fallbackReason)
        {
            $lines.Add('')
            $lines.Add("Verification fallback: $fallbackReason")
        }
    }

    $gateCount = { param($Name) @($gateEntries | Where-Object { $_.gate -eq $Name }).Count }
    $blocking = & $gateCount 'blocking'
    $decide = & $gateCount 'decide'
    $followUp = & $gateCount 'follow-up'
    $deferred = & $gateCount 'deferred'
    $lines[$gateHeaderIndex] = "- Gate: $blocking blocking, $decide decide, $followUp follow-up, $deferred deferred (gate file $gatePath)"
    $outDirectory = [System.IO.Path]::GetDirectoryName((Get-IpeNormalPath $Out))
    [void][System.IO.Directory]::CreateDirectory($outDirectory)
    [System.IO.File]::WriteAllText($Out, ($lines -join "`n") + "`n", [System.Text.UTF8Encoding]::new($false))
    $gateRecord = [ordered]@{
        version = 1
        kind = $kind
        runDir = $RunDir
        report = $Out
        review = $reviewPins
        ticket = if ($Ticket) { $Ticket } else { $null }
        findings = @($gateEntries.ToArray())
        checks = @($checkEntries.ToArray())
    }
    [System.IO.File]::WriteAllText($gatePath, ($gateRecord | ConvertTo-Json -Depth 5).Replace("`r`n", "`n") + "`n", [System.Text.UTF8Encoding]::new($false))
    $appended = 0
    if ($Ticket)
    {
        $appended = Add-IpeDeferredFindings -Path $DeferredFile -Rows $deferredRows.ToArray()
    }

    $notListed = if ($IncludeDropped -or $kind -eq 'repair') { '' } else { ", $($dropped.Count) dropped not listed" }
    $keptWord = if ($kind -eq 'repair') { "$($checks.Count) check(s), $($kept.Count) new" } else { "$($kept.Count) kept" }
    $report = [System.Collections.Generic.List[string]]::new()
    $report.Add("review findings: $keptWord$notListed; wrote $listed finding section(s) to $Out")
    $report.Add("gate: $blocking blocking, $decide decide, $followUp follow-up, $deferred deferred; wrote $gatePath")
    if ($Ticket)
    {
        $report.Add("deferred findings: $appended new row(s) for $Ticket in $DeferredFile")
    }

    return [pscustomobject]@{
        ExitCode = 0
        Count = $listed
        Kept = $kept.Count
        Dropped = $dropped.Count
        OutPath = $Out
        GatePath = $gatePath
        Blocking = $blocking
        Decide = $decide
        FollowUp = $followUp
        Deferred = $deferred
        Appended = $appended
        Report = $report.ToArray()
    }
}

# Prepare-Review -----------------------------------------------------------------------------------------------------

$script:ReviewRecipes = @{ medium = 'code-review-8'; high = 'code-review-8'; max = 'code-review-10' }
$script:ReviewRepairRecipe = 'code-review-repair'
$script:ReviewAgentFiles = @('code-review-worker.json', 'code-review-verifier.json')
$script:ReviewEscalations = @('outside-files', 'new-seam', 'base-changed')
$script:ReviewVerifyPolicies = @('precision', 'recall', 'max')
$script:ReviewImpactNoteChars = 8000
$script:ReviewFilterSeconds = 300

function Get-IpeDefaultKiroHome
{
    # code-review workflow-route.md W2: $env:KIRO_HOME when absolute and not the root or the home directory.
    $userHome = Get-IpeNormalPath ([System.Environment]::GetFolderPath('UserProfile'))
    $value = $env:KIRO_HOME
    if ($value -and [System.IO.Path]::IsPathFullyQualified($value))
    {
        $normal = Get-IpeNormalPath $value
        if ($normal -ne [System.IO.Path]::GetPathRoot($normal) -and -not (Test-IpeSamePath $normal $userHome))
        {
            return $normal
        }
    }

    return (Join-Path $userHome '.kiro')
}

function Resolve-IpeReviewCommit
{
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$Revision, [Parameter(Mandatory)][string]$Name)

    $result = Invoke-Git -Worktree $Worktree -Arguments @('rev-parse', '--verify', '--quiet', "$Revision^{commit}") -AllowExitCodes @(0, 1, 128)
    if ($result.ExitCode -ne 0 -or $result.Lines.Count -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-$Name '$Revision' is not a commit in $Worktree" -Category InvalidArgument)
    }

    return $result.Lines[0].Trim()
}

function Resolve-IpeReviewIntegrationHead
{
    # Prepare-Review -Integration: the commit checked out on the integration branch, which tells a sync merge in a repair
    # range from any other merge. The tree is checked as Sync-Integration checks its -Integration, must have a branch
    # checked out, and must not hold the reviewed head (it would then call every merged commit a sync).
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$Integration, [Parameter(Mandatory)][string]$HeadSha)

    Assert-IpeAbsolutePath -Path $Integration -Name 'Integration'
    $integrationTree = (Get-IpeIntegrationTrees -Worktree $Worktree -Integration $Integration).Integration
    $attached = Invoke-Git -Worktree $integrationTree -Arguments @('symbolic-ref', '--quiet', '--short', 'HEAD') -AllowExitCodes @(0, 1)
    if ($attached.ExitCode -ne 0 -or $attached.Lines.Count -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Integration $integrationTree has a detached HEAD; pass the tree where the integration branch is checked out" -Category InvalidArgument)
    }

    $integrationHead = Resolve-IpeReviewCommit -Worktree $integrationTree -Revision 'HEAD' -Name 'Integration'
    $holdsHead = Invoke-Git -Worktree $Worktree -Arguments @('merge-base', '--is-ancestor', $HeadSha, $integrationHead) -AllowExitCodes @(0, 1)
    if ($holdsHead.ExitCode -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Integration $integrationTree is at $integrationHead, which already holds the reviewed head $HeadSha, so it cannot tell a sync from any other merge; pass the tree where the integration branch is checked out, not the ticket's" -Category InvalidArgument)
    }

    return $integrationHead
}

function Get-IpeReviewLevel
{
    # Level data comes from the code-review SKILL.md: the matrix row and the level's intro bullet, never hardcoded.
    param([Parameter(Mandatory)][string]$SkillDir, [Parameter(Mandatory)][string]$Level)

    $skillPath = Join-Path $SkillDir 'SKILL.md'
    $lines = Split-IpeLines ([System.IO.File]::ReadAllText($skillPath))
    $escaped = [regex]::Escape($Level)
    $cells = $null
    foreach ($line in $lines)
    {
        if ($line -match "^\|\s*$escaped\s*\|")
        {
            $cells = @($line.Trim().Trim('|').Split('|') | ForEach-Object { $_.Trim() })
            break
        }
    }

    $capMatch = if ($null -ne $cells -and $cells.Count -ge 5) { [regex]::Match($cells[3], 'up to (\d+)') } else { $null }
    if ($null -eq $capMatch -or -not $capMatch.Success)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "$skillPath has no level matrix row for '$Level' with 'up to <n>' candidates" -Category InvalidData)
    }

    $candidateCap = [int]$capMatch.Groups[1].Value
    $intro = $null
    for ($i = 0; $i -lt $lines.Count; $i++)
    {
        if ($lines[$i] -match "^- \*\*$escaped\*\*: (.*)$")
        {
            $parts = [System.Collections.Generic.List[string]]::new()
            $parts.Add($Matches[1].Trim())
            for ($j = $i + 1; $j -lt $lines.Count -and $lines[$j] -match '^\s+\S'; $j++)
            {
                $parts.Add($lines[$j].Trim())
            }

            $intro = $parts -join ' '
            break
        }
    }

    if (-not $intro)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "$skillPath has no level intro line '- **${Level}**: ...'" -Category InvalidData)
    }

    return [pscustomobject]@{
        Recipe = $script:ReviewRecipes[$Level]
        Pipeline = $cells[1]
        CandidateCap = $candidateCap
        VerifyPolicy = $cells[4]
        Intro = $intro
    }
}

function Get-IpeDiffFileSet
{
    # Both sides of every 'diff --git a/X b/Y' header, so a rename counts its old and new path.
    param([Parameter(Mandatory)][string]$PatchPath)

    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($line in [System.IO.File]::ReadLines($PatchPath))
    {
        if ($line -match '^diff --git "?a/(.*?)"? "?b/(.*?)"?$')
        {
            [void]$set.Add($Matches[1])
            [void]$set.Add($Matches[2])
        }
    }

    return , $set
}

function Get-IpeDiffFileCount
{
    param([Parameter(Mandatory)][string]$PatchPath)

    $count = 0
    foreach ($line in [System.IO.File]::ReadLines($PatchPath))
    {
        if ($line.StartsWith('diff --git ', [System.StringComparison]::Ordinal))
        {
            $count++
        }
    }

    return $count
}

function Test-IpeReviewExcluded
{
    # The same rule as code-review's filter-diff.py: a glob matches the full path or the basename.
    param([Parameter(Mandatory)][string]$Path, [AllowEmptyCollection()][string[]]$Patterns = @())

    $leaf = $Path.Split('/')[-1]
    foreach ($pattern in $Patterns)
    {
        if ($Path -like $pattern -or $leaf -like $pattern)
        {
            return $true
        }
    }

    return $false
}

function Test-IpeJsonArrayFile
{
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf))
    {
        return $false
    }

    try
    {
        $value = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json -NoEnumerate
    }
    catch [System.ArgumentException], [System.IO.IOException]
    {
        return $false
    }

    return ($value -is [array])
}

function Get-IpeReviewAngles
{
    # Angle keys of a recipe: the candidates/<key>.json artifacts of its parallel finder branches.
    param([Parameter(Mandatory)][string]$RecipePath)

    $recipe = Read-IpeJsonFile -Path $RecipePath -ErrorId 'Ipe.ReviewRunInvalid'
    $angles = [System.Collections.Generic.List[string]]::new()
    foreach ($step in @(Get-IpeJsonValue $recipe 'steps'))
    {
        foreach ($branch in @(Get-IpeJsonValue $step 'branches'))
        {
            $artifacts = Get-IpeJsonValue $branch 'artifacts'
            if ($null -eq $artifacts)
            {
                continue
            }

            foreach ($property in $artifacts.PSObject.Properties)
            {
                if ([string]$property.Value -match '/candidates/([^/]+)\.json$')
                {
                    $angles.Add($Matches[1])
                }
            }
        }
    }

    return , [string[]]$angles.ToArray()
}

function Install-IpeReviewAssets
{
    param([Parameter(Mandatory)][string]$SkillDir, [Parameter(Mandatory)][string]$KiroHome, [switch]$SpecReview)

    $pairs = [System.Collections.Generic.List[object]]::new()
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $SkillDir 'assets\workflows') -Filter '*.workflow.json' -File | Sort-Object Name))
    {
        if ($SpecReview -and $file.Name -notin 'spec-review-single.workflow.json','spec-review-dual.workflow.json') { continue }
        $pairs.Add(@($file.FullName, (Join-Path $KiroHome 'workflows' $file.Name)))
    }

    $agents = if ($SpecReview) { 'spec-review-worker.json' } else { $script:ReviewAgentFiles }
    foreach ($name in $agents)
    {
        $pairs.Add(@((Join-Path $SkillDir 'assets\agents' $name), (Join-Path $KiroHome 'agents' $name)))
    }

    $copied = [System.Collections.Generic.List[string]]::new()
    foreach ($pair in $pairs)
    {
        $source = $pair[0]
        $target = $pair[1]
        if (-not (Test-Path -LiteralPath $source -PathType Leaf))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "the review skill has no $source" -Category ObjectNotFound)
        }

        if ((Test-Path -LiteralPath $target -PathType Leaf) -and (Get-FileHash -LiteralPath $source).Hash -eq (Get-FileHash -LiteralPath $target).Hash)
        {
            continue
        }

        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($target))
        Copy-Item -LiteralPath $source -Destination $target -Force
        $copied.Add($target)
    }

    return , [string[]]$copied.ToArray()
}

function Write-IpeReviewFile
{
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}

function Write-IpeReviewContext
{
    # Writes the small receipt every review step can read without copying orchestration rules or a transient handoff.
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$RepoDir,
        [Parameter(Mandatory)][string]$SourceTree,
        [Parameter(Mandatory)][string]$BaseSha,
        [Parameter(Mandatory)][string]$HeadSha,
        [AllowNull()][string]$DiffPath,
        [AllowNull()][string]$RepairPatchPath,
        [AllowNull()][string]$PatchSha256,
        [AllowEmptyCollection()][string[]]$FindingIds = @(),
        [AllowNull()][string]$Ticket,
        [AllowNull()][string]$Spec,
        [AllowNull()][string]$Rules,
        [AllowNull()][string]$ImpactNote,
        [AllowEmptyCollection()][string[]]$Evidence = @(),
        [Parameter(Mandatory)][string]$Scope,
        [AllowNull()][string]$Escalation,
        [AllowNull()][string]$EscalationNote,
        [AllowNull()][bool]$RepoMatchesHead
    )

    Assert-IpeAbsolutePath -Path $Path -Name 'ContextPath'
    $none = { param($value) if ($value) { $value } else { 'None' } }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# Bounded review context')
    $lines.Add('')
    $lines.Add("repo_dir: $RepoDir")
    $lines.Add("tree: $SourceTree")
    $lines.Add("source_tree: $SourceTree")
    $lines.Add("base_sha: $BaseSha")
    $lines.Add("head_sha: $HeadSha")
    if ($null -ne $RepoMatchesHead)
    {
        $lines.Add("repo_matches_head: $($RepoMatchesHead.ToString().ToLowerInvariant())")
    }
    $lines.Add("diff_path: $(& $none $DiffPath)")
    $lines.Add("repair_patch_path: $(& $none $RepairPatchPath)")
    $lines.Add("patch_sha256: $(& $none $PatchSha256)")
    $lines.Add("finding_ids: $(if ($FindingIds.Count -gt 0) { $FindingIds -join ', ' } else { 'None' })")
    $lines.Add("ticket: $(& $none $Ticket)")
    $lines.Add("spec: $(& $none $Spec)")
    $lines.Add("rules_path: $(& $none $Rules)")
    $lines.Add("impact_note_path: $(& $none $ImpactNote)")
    $lines.Add("evidence_paths: $(if ($Evidence.Count -gt 0) { $Evidence -join '; ' } else { 'None' })")
    $lines.Add("scope: $($Scope.Trim().TrimEnd('.'))")
    $lines.Add("escalation_condition: $(& $none $Escalation)")
    $lines.Add("escalation_note: $(& $none $EscalationNote)")
    Write-IpeReviewFile -Path $Path -Text (($lines -join "`n") + "`n")
    return $Path
}

function Get-IpeReviewReceipt
{
    param(
        [Parameter(Mandatory)][string]$PriorRunDir,
        [Parameter(Mandatory)][string]$PriorReport,
        [Parameter(Mandatory)][object]$Params,
        [Parameter(Mandatory)][string]$Worktree
    )

    $repoDir = [string](Get-IpeJsonValue $Params 'repo_dir')
    $sourceTree = [string](Get-IpeJsonValue $Params 'source_tree')
    if (-not $sourceTree) { $sourceTree = $repoDir }
    $baseSha = [string](Get-IpeJsonValue $Params 'base_sha')
    $headSha = [string](Get-IpeJsonValue $Params 'head_sha')
    $contextPath = [string](Get-IpeJsonValue $Params 'context_path')
    $targetKind = [string](Get-IpeJsonValue $Params 'target_kind')
    $diff = Get-IpeJsonValue $Params 'diff'
    $patchPath = if ($targetKind -eq 'repair') { [string](Get-IpeJsonValue $Params 'patch_path') } else { [string](Get-IpeJsonValue $diff 'path') }
    $patchSha256 = [string](Get-IpeJsonValue $Params 'patch_sha256')
    $missing = [System.Collections.Generic.List[string]]::new()
    foreach ($item in @(
            @{ Name = 'repo_dir'; Value = $repoDir }
            @{ Name = 'source_tree'; Value = $sourceTree }
            @{ Name = 'base_sha'; Value = $baseSha }
            @{ Name = 'head_sha'; Value = $headSha }
            @{ Name = 'context_path'; Value = $contextPath }
            @{ Name = 'patch_path'; Value = $patchPath }
            @{ Name = 'patch_sha256'; Value = $patchSha256 }))
    {
        if ([string]::IsNullOrWhiteSpace([string]$item.Value))
        {
            $missing.Add($item.Name)
        }
    }

    if ($missing.Count -gt 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$PriorRunDir has no complete prior review receipt; params.json is missing: $($missing -join ', '). Prepare the review again before starting a bounded repair" -Category InvalidData)
    }

    foreach ($sha in @(@{ Name = 'base_sha'; Value = $baseSha }, @{ Name = 'head_sha'; Value = $headSha }))
    {
        if ($sha.Value -notmatch '^[0-9a-fA-F]{40}$')
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$PriorRunDir has an invalid prior review $($sha.Name) pin '$($sha.Value)'; prepare the review again" -Category InvalidData)
        }
    }

    foreach ($item in @(
            @{ Name = 'repo_dir'; Value = $repoDir; Type = 'Container' }
            @{ Name = 'source_tree'; Value = $sourceTree; Type = 'Container' }
            @{ Name = 'context_path'; Value = $contextPath; Type = 'Leaf' }
            @{ Name = 'patch_path'; Value = $patchPath; Type = 'Leaf' }))
    {
        try { Assert-IpeAbsolutePath -Path $item.Value -Name $item.Name } catch { throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$PriorRunDir has a non-absolute prior review $($item.Name) pin '$($item.Value)'; prepare the review again" -Category InvalidData) }
        if (-not (Test-Path -LiteralPath $item.Value -PathType $item.Type))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$PriorRunDir points to missing prior review $($item.Name) $($item.Value); prepare the review again" -Category ObjectNotFound)
        }
    }

    if (-not (Test-IpeSamePath $sourceTree $Worktree))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$PriorRunDir was prepared for source tree $sourceTree, not $Worktree; prepare the review again" -Category InvalidData)
    }

    $actualHash = (Get-FileHash -LiteralPath $patchPath -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($actualHash -ne $patchSha256.ToUpperInvariant())
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$PriorRunDir prior review patch hash does not match $patchPath; prepare the review again" -Category InvalidData)
    }

    $context = [System.IO.File]::ReadAllText($contextPath)
    foreach ($line in @(
            "source_tree: $sourceTree"
            "base_sha: $baseSha"
            "head_sha: $headSha"
            "patch_sha256: $($patchSha256.ToUpperInvariant())"))
    {
        if (-not $context.Contains($line))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$contextPath does not carry the prior review $line pin; prepare the review again" -Category InvalidData)
        }
    }

    $reportPattern = '(?m)^- Run: ' + [regex]::Escape($PriorRunDir) + '\r?$'
    if (-not [regex]::IsMatch([System.IO.File]::ReadAllText($PriorReport), $reportPattern))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$PriorReport is not the report for prior review run $PriorRunDir; use the report exported from that run" -Category InvalidData)
    }

    return [pscustomobject]@{
        RepoDir = Get-IpeNormalPath $repoDir
        SourceTree = Get-IpeNormalPath $sourceTree
        BaseSha = $baseSha
        HeadSha = $headSha
        ContextPath = Get-IpeNormalPath $contextPath
        PatchPath = Get-IpeNormalPath $patchPath
        PatchSha256 = $actualHash
        TargetKind = $targetKind
    }
}

. (Join-Path $PSScriptRoot 'ExecutionRoute.ps1')
. (Join-Path $PSScriptRoot 'PiReview.ps1')
. (Join-Path $PSScriptRoot 'SpecRouting.ps1')

function Invoke-IpeReviewResume
{
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$SkillDir, [Parameter(Mandatory)][string]$KiroHome)

    Assert-IpeAbsolutePath -Path $RunDir -Name 'ResumeRunDir'
    $RunDir = Get-IpeNormalPath $RunDir
    if (Test-Path -LiteralPath (Join-Path $RunDir 'spec-receipt.json'))
    {
        return Resume-IpeSpecReview $RunDir $SkillDir $KiroHome
    }
    $launchPath = Join-Path $RunDir 'launch.json'
    if (-not (Test-Path -LiteralPath $launchPath -PathType Leaf))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "no launch.json in $RunDir; prepare the review again with Prepare-Review" -Category ObjectNotFound)
    }

    $launch = Read-IpeJsonFile -Path $launchPath -ErrorId 'Ipe.ReviewRunInvalid'
    $inputs = Get-IpeJsonValue $launch 'inputs'
    if ($null -eq $inputs)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$launchPath has no inputs; prepare the review again with Prepare-Review" -Category InvalidData)
    }

    $paramsPath = Join-Path $RunDir 'params.json'
    if (-not (Test-Path -LiteralPath $paramsPath -PathType Leaf))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$launchPath cannot be resumed without $paramsPath; prepare the review again with Prepare-Review" -Category InvalidData)
    }

    $params = Read-IpeJsonFile -Path $paramsPath -ErrorId 'Ipe.ReviewRunInvalid'
    $repoDir = [string](Get-IpeJsonValue $params 'repo_dir')
    $sourceTree = [string](Get-IpeJsonValue $params 'source_tree')
    if (-not $sourceTree) { $sourceTree = $repoDir }
    $baseSha = [string](Get-IpeJsonValue $params 'base_sha')
    $headSha = [string](Get-IpeJsonValue $params 'head_sha')
    if (-not $repoDir -or -not $sourceTree -or -not $baseSha -or -not $headSha)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$launchPath cannot rebuild its bounded context; params.json lacks repo_dir/source_tree, base_sha or head_sha; prepare the review again with Prepare-Review" -Category InvalidData)
    }

    foreach ($item in @(
            @{ Name = 'repo_dir'; Value = $repoDir; Type = 'Container' }
            @{ Name = 'source_tree'; Value = $sourceTree; Type = 'Container' }))
    {
        Assert-IpeAbsolutePath -Path $item.Value -Name $item.Name
        if (-not (Test-Path -LiteralPath $item.Value -PathType $item.Type))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$paramsPath points to missing $($item.Name) $($item.Value); prepare the review again" -Category ObjectNotFound)
        }
    }

    $diff = Get-IpeJsonValue $params 'diff'
    $diffPath = [string](Get-IpeJsonValue $diff 'path')
    $repairPatchPath = [string](Get-IpeJsonValue $params 'patch_path')
    $targetKind = [string](Get-IpeJsonValue $params 'target_kind')
    if ($targetKind -eq 'repair' -and -not $repairPatchPath)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$paramsPath is a repair run without patch_path; prepare the review again" -Category InvalidData)
    }

    $patchPath = if ($targetKind -eq 'repair' -or $repairPatchPath) { $repairPatchPath } else { $diffPath }
    if (-not $patchPath)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$paramsPath has no saved diff or repair patch; prepare the review again" -Category InvalidData)
    }

    Assert-IpeAbsolutePath -Path $patchPath -Name 'review patch'
    if (-not (Test-Path -LiteralPath $patchPath -PathType Leaf))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$paramsPath points to missing review patch $patchPath; prepare the review again" -Category ObjectNotFound)
    }

    $recordedHash = [string](Get-IpeJsonValue $params 'patch_sha256')
    if ($targetKind -eq 'repair' -and -not $recordedHash)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$paramsPath has no repair patch hash; prepare the review again" -Category InvalidData)
    }

    $patchSha256 = (Get-FileHash -LiteralPath $patchPath -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($recordedHash -and $recordedHash.ToUpperInvariant() -ne $patchSha256)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$paramsPath patch_sha256 does not match $patchPath; prepare the review again" -Category InvalidData)
    }

    $contextPath = [string](Get-IpeJsonValue $params 'context_path')
    if (-not $contextPath)
    {
        $contextPath = Join-Path $RunDir 'context.md'
    }
    Assert-IpeAbsolutePath -Path $contextPath -Name 'context_path'
    try
    {
        $sourceTreeHead = Get-IpeHead -Worktree $sourceTree
    }
    catch
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$paramsPath cannot read the current HEAD of source tree $sourceTree; prepare the review again" -Category InvalidData)
    }
    $repoMatchesHead = [string]::Equals($sourceTreeHead, $headSha, [System.StringComparison]::OrdinalIgnoreCase)
    $findingIds = [string[]]@(@(Get-IpeJsonValue $params 'finding_ids') | Where-Object { $_ })
    $scope = [string](Get-IpeJsonValue $params 'scope')
    if (-not $scope) { $scope = 'resume from saved review' }
    [void](Write-IpeReviewContext -Path $contextPath -RepoDir $repoDir -SourceTree $sourceTree -BaseSha $baseSha -HeadSha $headSha -DiffPath $(if ($targetKind -eq 'repair' -or $repairPatchPath) { $null } else { $diffPath }) -RepairPatchPath $(if ($targetKind -eq 'repair' -or $repairPatchPath) { $repairPatchPath } else { $null }) -PatchSha256 $patchSha256 -FindingIds $findingIds -Ticket ([string](Get-IpeJsonValue $params 'ticket')) -Spec ([string](Get-IpeJsonValue $params 'spec')) -Rules ([string](Get-IpeJsonValue $params 'rules')) -ImpactNote ([string](Get-IpeJsonValue $params 'impact_note')) -Evidence ([string[]]@(@(Get-IpeJsonValue $params 'evidence') | Where-Object { $_ })) -Scope $scope -Escalation ([string](Get-IpeJsonValue $params 'escalation')) -EscalationNote ([string](Get-IpeJsonValue $params 'escalation_note')) -RepoMatchesHead $repoMatchesHead)

    foreach ($property in @(
            @{ Name = 'context_path'; Value = $contextPath }
            @{ Name = 'source_tree'; Value = $sourceTree }
            @{ Name = 'patch_sha256'; Value = $patchSha256 }
            @{ Name = 'repo_matches_head'; Value = $repoMatchesHead }))
    {
        $existing = $params.PSObject.Properties[$property.Name]
        if ($null -eq $existing)
        {
            [void]$params.PSObject.Properties.Add([System.Management.Automation.PSNoteProperty]::new($property.Name, $property.Value))
        }
        else
        {
            $params.($property.Name) = $property.Value
        }
    }
    [System.IO.File]::WriteAllText($paramsPath, (($params | ConvertTo-Json -Depth 8) + "`n"), [System.Text.UTF8Encoding]::new($false))

    if ($targetKind -eq 'repair' -or $repairPatchPath)
    {
        $assignmentPath = Join-Path $RunDir 'assignment.md'
        if (-not (Test-Path -LiteralPath $assignmentPath -PathType Leaf))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$launchPath is a repair run without assignment.md; prepare the review again" -Category InvalidData)
        }

        $assignmentText = [System.IO.File]::ReadAllText($assignmentPath)
        if ($assignmentText -match '(?m)^- Review context:')
        {
            $assignmentText = $assignmentText -replace '(?m)^- Review context:.*$', "- Review context: $contextPath"
        }
        else
        {
            $assignmentText = $assignmentText.TrimEnd("`r", "`n") + "`n- Review context: $contextPath`n"
        }
        [System.IO.File]::WriteAllText($assignmentPath, $assignmentText, [System.Text.UTF8Encoding]::new($false))
    }

    $contextProperty = $inputs.PSObject.Properties['context_path']
    if ($null -eq $contextProperty)
    {
        [void]$inputs.PSObject.Properties.Add([System.Management.Automation.PSNoteProperty]::new('context_path', $contextPath))
    }
    else
    {
        $inputs.context_path = $contextPath
    }

    $launch.inputs = $inputs
    $launchText = ($launch | ConvertTo-Json -Depth 8) + "`n"
    [System.IO.File]::WriteAllText($launchPath, $launchText, [System.Text.UTF8Encoding]::new($false))

    $workflowPath = [string](Get-IpeJsonValue $launch 'workflowPath')
    if (-not $workflowPath)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$launchPath has no workflowPath" -Category InvalidData)
    }

    $recipeFile = [System.IO.Path]::GetFileName($workflowPath)
    $recipeSource = Join-Path $SkillDir 'assets\workflows' $recipeFile
    if (-not (Test-Path -LiteralPath $recipeSource -PathType Leaf))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$launchPath names $recipeFile, which $SkillDir\assets\workflows does not ship" -Category InvalidData)
    }

    $copied = Install-IpeReviewAssets -SkillDir $SkillDir -KiroHome $KiroHome
    $angles = Get-IpeReviewAngles -RecipePath $recipeSource
    $kept = [System.Collections.Generic.List[string]]::new()
    $toRun = [System.Collections.Generic.List[string]]::new()
    foreach ($angle in $angles)
    {
        if (Test-IpeJsonArrayFile -Path (Join-Path $RunDir 'candidates' "$angle.json"))
        {
            $kept.Add($angle)
        }
        else
        {
            $toRun.Add($angle)
        }
    }

    $report = [System.Collections.Generic.List[string]]::new()
    $report.Add("run_dir=$RunDir")
    $report.Add("context_path=$contextPath")
    $report.Add("repo_matches_head=$($repoMatchesHead.ToString().ToLowerInvariant())")
    $report.Add("copied=$(if ($copied.Count -gt 0) { $copied -join ', ' } else { '(none)' })")
    if ($angles.Count -eq 0)
    {
        $report.Add("angles: none ($recipeFile has no finders; the relaunch runs it again)")
    }
    else
    {
        $report.Add("kept: $(if ($kept.Count -gt 0) { $kept -join ', ' } else { '(none)' })")
        $report.Add("to run: $(if ($toRun.Count -gt 0) { $toRun -join ', ' } else { '(none)' })")
    }

    $report.Add('run_workflow call (pass unchanged):')
    foreach ($line in (Split-IpeLines $launchText))
    {
        $report.Add($line)
    }

    return [pscustomobject]@{
        ExitCode = 0
        RunDir = $RunDir
        LaunchPath = $launchPath
        Kept = [string[]]$kept.ToArray()
        ToRun = [string[]]$toRun.ToArray()
        Copied = $copied
        Report = [string[]]$report.ToArray()
    }
}

function Prepare-Review
{
    [CmdletBinding(DefaultParameterSetName = 'Full')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Full')][string]$Worktree,
        [Parameter(Mandatory, ParameterSetName = 'Full')][string]$Base,
        [Parameter(Mandatory, ParameterSetName = 'Full')][string]$Head,
        [Parameter(Mandatory, ParameterSetName = 'Full')][string]$Label,
        [Parameter(Mandatory, ParameterSetName = 'Full')][string]$Scope,
        [Parameter(ParameterSetName = 'Full')][ValidateSet('ticket','sensitive','integration','foundation','none','audit')][string]$Profile,
        [Parameter(ParameterSetName = 'Full')][string]$PolicyPath,
        [Parameter(ParameterSetName = 'Full')][string]$Reason,
        [Parameter(ParameterSetName = 'Full')][string[]]$AdditionalTickets = @(),
        [Parameter(ParameterSetName = 'Full')][string[]]$Decisions = @(),
        [Parameter(ParameterSetName = 'Full')][string[]]$Downstream = @(),
        [Parameter(ParameterSetName = 'Full')][string[]]$Standards = @(),
        [Parameter(ParameterSetName = 'Full')][string]$Tooling,
        [Parameter(ParameterSetName = 'Full')][string]$Level = 'medium',
        [Parameter(ParameterSetName = 'Full')][string]$VerifyPolicy,
        [Parameter(ParameterSetName = 'Full')][string]$FindingsCap = 'all',
        [Parameter(ParameterSetName = 'Full')][string]$Ticket,
        [Parameter(ParameterSetName = 'Full')][string]$Spec,
        [Parameter(ParameterSetName = 'Full')][string]$Rules,
        [Parameter(ParameterSetName = 'Full')][string]$ImpactNote,
        [Parameter(ParameterSetName = 'Full')][string[]]$Evidence = @(),
        [Parameter(ParameterSetName = 'Full')][string[]]$Exclude = @(),
        [Parameter(ParameterSetName = 'Full')][string]$Model,
        [Parameter(ParameterSetName = 'Full')][string]$PriorRunDir,
        [Parameter(ParameterSetName = 'Full')][string]$PriorReport,
        [Parameter(ParameterSetName = 'Full')][string[]]$FindingIds = @(),
        [Parameter(ParameterSetName = 'Full')][switch]$Full,
        [Parameter(ParameterSetName = 'Full')][string]$Escalation,
        [Parameter(ParameterSetName = 'Full')][string]$EscalationNote,
        [Parameter(ParameterSetName = 'Full')][string]$Integration,
        [Parameter(ParameterSetName = 'Full')][string]$StateRoot,
        [Parameter(ParameterSetName = 'Full')][string]$ExecutionTicket,
        [Parameter(Mandatory, ParameterSetName = 'Resume')][string]$ResumeRunDir,
        [Alias('ReviewFilterTimeoutSeconds', 'FilterTimeoutSeconds', 'TimeoutSeconds')][ValidateRange(1, 86400)][int]$ReviewFilterSeconds,
        [string]$SkillDir,
        [string]$KiroHome,
        [string]$ConfigPath
    )

    $userHome = Get-IpeNormalPath ([System.Environment]::GetFolderPath('UserProfile'))
    $route = $null
    $specMode = if ($ResumeRunDir) { Test-Path -LiteralPath (Join-Path $ResumeRunDir 'spec-receipt.json') } else { $Profile -and $Profile -ne 'audit' }
    if (!$ResumeRunDir) {
        $config = Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath -Optional
        $route = Get-IpeExecutionRoute $config
        if ($route) { Assert-IpePreflight $route; $ConfigPath = $config.ConfigPath }
    }
    $piRoute = $route -and $route.harness -ceq 'pi'
    if ($route -and !$specMode -and !$PriorRunDir -and $Profile -ne 'audit') { throw 'Select a v2 profile for routed review' }
    if ($route -and $Profile -eq 'audit' -and !$ExecutionTicket) { throw 'Routed audit needs -ExecutionTicket' }
    if ($piRoute) {
        if ($KiroHome -or $StateRoot) { throw 'Pi uses its pinned run state, not KiroHome or StateRoot' }
        $StateRoot = $route.state
    }
    if ($ResumeRunDir -and $specMode -and ($ConfigPath -or $PSBoundParameters.ContainsKey('ReviewFilterSeconds'))) { throw 'V2 resume reuses the pinned configuration and has no filter override' }
    if (!$ResumeRunDir)
    {
        $incompatible = if ($specMode) { 'Level','VerifyPolicy','FindingsCap','Exclude','PriorRunDir','Full','ReviewFilterSeconds' }
            else { 'PolicyPath','Reason','AdditionalTickets','Decisions','Downstream','Standards','Tooling' }
        foreach ($key in $incompatible) { if ($PSBoundParameters.ContainsKey($key)) { throw "-$key is incompatible with this review route" } }
        if ($Profile -eq 'audit' -and $PriorRunDir) { throw 'Use the existing repair entry point without -Profile' }
    }
    if (-not $SkillDir)
    {
        $provider = if ($specMode) { 'spec-review' } else { 'code-review' }
        $SkillDir = Get-IpeNormalPath (Join-Path $script:ModuleRoot "..\..\$provider")
    }

    Assert-IpeAbsolutePath -Path $SkillDir -Name 'SkillDir'
    $SkillDir = Get-IpeNormalPath $SkillDir
    if (!$piRoute -and !$specMode -and (!(Test-Path -LiteralPath (Join-Path $SkillDir 'references\angles\a-line-scan.md') -PathType Leaf) -or
        !(Test-Path -LiteralPath (Join-Path $SkillDir 'assets\workflows\code-review-8.workflow.json') -PathType Leaf)))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-SkillDir $SkillDir is not the code-review skill (needs references\angles\a-line-scan.md and assets\workflows\code-review-8.workflow.json)" -Category InvalidArgument)
    }

    if (!$piRoute) {
        if (-not $KiroHome) { $KiroHome = Get-IpeDefaultKiroHome }
        Assert-IpeAbsolutePath -Path $KiroHome -Name 'KiroHome'
        $KiroHome = Get-IpeNormalPath $KiroHome
    }
    if ($PSCmdlet.ParameterSetName -eq 'Resume')
    {
        if (!$specMode -and (Test-Path -LiteralPath (Join-Path $ResumeRunDir 'params.json'))) {
            $prior = Read-IpeV2Json (Join-Path $ResumeRunDir 'params.json')
            if ($prior.PSObject.Properties['execution_harness']) { throw "Reconcile the original $($prior.execution_harness) workflow by its request ID; do not submit a new audit or repair" }
        }
        return Invoke-IpeReviewResume -RunDir $ResumeRunDir -SkillDir $SkillDir -KiroHome $KiroHome
    }

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    if (-not (Test-Path -LiteralPath $Worktree -PathType Container))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Worktree $Worktree does not exist" -Category ObjectNotFound)
    }

    $Worktree = Get-IpeNormalPath $Worktree
    if (-not $StateRoot)
    {
        $StateRoot = Join-Path $userHome '.local\state\kiro-code-review\runs'
    }

    Assert-IpeAbsolutePath -Path $StateRoot -Name 'StateRoot'
    $StateRoot = Get-IpeNormalPath $StateRoot
    if ($Label -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$')
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Label '$Label' must be letters, digits, '.', '_' or '-' (it names the run folder)" -Category InvalidArgument)
    }

    $Level = $Level.ToLowerInvariant()
    if (-not $script:ReviewRecipes.ContainsKey($Level))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Level '$Level' must be medium, high or max" -Category InvalidArgument)
    }

    if ($VerifyPolicy -and $VerifyPolicy -notin $script:ReviewVerifyPolicies)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-VerifyPolicy '$VerifyPolicy' must be one of $($script:ReviewVerifyPolicies -join ', ')" -Category InvalidArgument)
    }

    if ($FindingsCap -notmatch '^(all|[1-9][0-9]*)$')
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-FindingsCap '$FindingsCap' must be a positive integer or 'all'" -Category InvalidArgument)
    }

    foreach ($item in @(
            @{ Name = 'Rules'; Value = $Rules; Type = 'Leaf' }
            @{ Name = 'ImpactNote'; Value = $ImpactNote; Type = 'Leaf' }
            @{ Name = 'PriorReport'; Value = $PriorReport; Type = 'Leaf' }
            @{ Name = 'PriorRunDir'; Value = $PriorRunDir; Type = 'Container' }))
    {
        if (-not $item.Value)
        {
            continue
        }

        Assert-IpeAbsolutePath -Path $item.Value -Name $item.Name
        if (-not (Test-Path -LiteralPath $item.Value -PathType $item.Type))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-$($item.Name) $($item.Value) does not exist" -Category ObjectNotFound)
        }
    }

    foreach ($path in $Evidence)
    {
        Assert-IpeAbsolutePath -Path $path -Name 'Evidence'
        if (-not (Test-Path -LiteralPath $path))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Evidence $path does not exist" -Category ObjectNotFound)
        }
    }

    $isRepair = [bool]$PriorRunDir
    if (-not $isRepair -and ($Full -or $Escalation -or $EscalationNote -or $PriorReport -or $FindingIds.Count -gt 0 -or $Integration))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-PriorReport, -FindingIds, -Full, -Escalation, -EscalationNote and -Integration apply only to a repair review (-PriorRunDir)' -Category InvalidArgument)
    }

    if ($isRepair)
    {
        if (-not $PriorReport -or $FindingIds.Count -eq 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message 'a repair review (-PriorRunDir) needs -PriorReport and -FindingIds' -Category InvalidArgument)
        }

        if ($Escalation -and $Escalation -notin $script:ReviewEscalations)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Escalation '$Escalation' must be one of $($script:ReviewEscalations -join ', ')" -Category InvalidArgument)
        }

        if ($Escalation -and -not $Full)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-Escalation needs -Full' -Category InvalidArgument)
        }

        if ($Full -and -not $Escalation)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Full needs -Escalation $($script:ReviewEscalations -join '|'): name the condition that requires a full review" -Category InvalidArgument)
        }
    }

    $reviewFilterTimeout = if ($PSBoundParameters.ContainsKey('ReviewFilterSeconds')) { $ReviewFilterSeconds } elseif ($config -and $config.Timeouts.ContainsKey('ReviewFilterSeconds') -and $config.Timeouts.ReviewFilterSeconds) { $config.Timeouts.ReviewFilterSeconds } else { $script:ReviewFilterSeconds }
    $excludes = [string[]]@(@(if ($config) { $config.Review.Exclude }) + @($Exclude) | Where-Object { $_ })
    $extraInstructions = [string[]]@(if ($config) { $config.Review.Instructions })
    $baseSha = Resolve-IpeReviewCommit -Worktree $Worktree -Revision $Base -Name 'Base'
    $headSha = Resolve-IpeReviewCommit -Worktree $Worktree -Revision $Head -Name 'Head'
    $base12 = $baseSha.Substring(0, 12)
    $head12 = $headSha.Substring(0, 12)
    $repo = [System.IO.Path]::GetFileName((Get-IpeMainRepoRoot -Worktree $Worktree))
    $worktreeHead = (Invoke-Git -Worktree $Worktree -Arguments @('rev-parse', 'HEAD')).Lines[0].Trim()
    $repoMatchesHead = $worktreeHead -eq $headSha
    $warnings = [System.Collections.Generic.List[string]]::new()
    if ($ImpactNote)
    {
        $impactLength = [System.IO.File]::ReadAllText($ImpactNote).Length
        if ($impactLength -gt $script:ReviewImpactNoteChars)
        {
            $warnings.Add("warning: the impact note $ImpactNote has $impactLength characters (over $($script:ReviewImpactNoteChars)); every finder reads it in full, so shorten it")
        }
    }

    $modelId = $Model
    if ($route -and $route.models) {
        $role = if ($isRepair) { 'repair-reviewer' } else { 'reviewer' }
        $modelId = (Resolve-IpeRole $route $role).target
        if ($Model -and $Model -cne $modelId) { throw 'Review model conflicts with pinned role' }
    }
    if (-not $modelId -and $Rules)
    {
        $modelMatch = [regex]::Match([System.IO.File]::ReadAllText($Rules), '(?m)^Model:[ \t]*`?([^`\r\n]+?)`?[ \t]*\r?$')
        # A '<model id>' left from the RULES-BASE template counts as no model.
        if ($modelMatch.Success -and $modelMatch.Groups[1].Value.Trim() -notmatch '^<.*>$')
        {
            $modelId = $modelMatch.Groups[1].Value.Trim()
        }
    }

    if (-not $modelId)
    {
        $warnings.Add("note: no model (pass -Model or add a 'Model: <model id>' line to the rules file); the call has no modelId")
    }

    if ($specMode)
    {
        $request = @{
            Worktree = $Worktree; Base = $baseSha; Head = $headSha; Label = $Label; Scope = $Scope
            Kind = $Profile.ToLowerInvariant(); PolicyPath = $PolicyPath; Reason = $Reason; Model = $modelId; Route = $route
            SkillDir = $SkillDir; KiroHome = $KiroHome; StateRoot = $StateRoot; Config = $config; ConfigPath = $ConfigPath
            Inputs = [ordered]@{ spec = $Spec; tickets = @($Ticket) + $AdditionalTickets; decisions = $Decisions
                impact_note = $ImpactNote; evidence = $Evidence; standards = $Standards; tooling = $Tooling; downstream = $Downstream }
            Rules = $Rules
        }
        return New-IpeSpecReview @request
    }

    # Repair scope: which changed files lie outside the reviewed diff, and whether the base moved beneath the review.
    $outside = [string[]]@()
    $reviewedFiles = [string[]]@()
    $baseReasons = [System.Collections.Generic.List[string]]::new()
    $repairNames = [string[]]@()
    $mergedTip = $null
    $foreignMerges = [System.Collections.Generic.List[string]]::new()
    $escalationDetail = $null
    $v2Repair = $null
    if ($isRepair)
    {
        $PriorRunDir = Get-IpeNormalPath $PriorRunDir
        $priorParamsPath = Join-Path $PriorRunDir 'params.json'
        $priorGate = [IO.Path]::ChangeExtension($PriorReport,'gate.json')
        if ((Test-Path -LiteralPath (Join-Path $PriorRunDir 'spec-receipt.json')) -or (Test-Path -LiteralPath (Join-Path $PriorRunDir 'repair-v2.json')) -or
            ((Test-Path -LiteralPath $priorGate) -and (Read-IpeV2Json $priorGate).version -eq 2))
        {
            $v2Repair = Get-IpeRepairBinding $PriorRunDir $PriorReport $Worktree $baseSha $FindingIds $Evidence $config
            $priorParams = [pscustomobject]@{ reviewed_files = $v2Repair.reviewed_files; head_sha = $baseSha }
            $excludes = @()
        }
        elseif (-not (Test-Path -LiteralPath $priorParamsPath -PathType Leaf))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewRunInvalid' -Message "$PriorRunDir has no params.json; a bounded repair needs a complete prior review receipt" -Category ObjectNotFound)
        }

        else
        {
            $priorParams = Read-IpeJsonFile -Path $priorParamsPath -ErrorId 'Ipe.ReviewRunInvalid'
            $priorReceipt = Get-IpeReviewReceipt -PriorRunDir $PriorRunDir -PriorReport $PriorReport -Params $priorParams -Worktree $Worktree
        }
        $priorReviewed = Get-IpeJsonValue $priorParams 'reviewed_files'
        if ($null -ne $priorReviewed)
        {
            # A prior bounded repair review carries the file set of the full review it continued.
            $priorFiles = [System.Collections.Generic.HashSet[string]]::new([string[]]@($priorReviewed), [System.StringComparer]::Ordinal)
        }
        else
        {
            $priorFiles = Get-IpeDiffFileSet -PatchPath $priorReceipt.PatchPath
        }

        $reviewedFiles = [string[]]@($priorFiles | Sort-Object)
        $repairNames = [string[]]@((Invoke-Git -Worktree $Worktree -Arguments @('-c', 'core.quotepath=off', 'diff', '--name-only', '--no-renames', "$baseSha..$headSha")).Lines | Where-Object { $_ })
        $ancestor = Invoke-Git -Worktree $Worktree -Arguments @('merge-base', '--is-ancestor', $baseSha, $headSha) -AllowExitCodes @(0, 1)
        if ($ancestor.ExitCode -eq 1)
        {
            $baseReasons.Add("base $baseSha is not an ancestor of head $headSha")
        }

        # A fix that ends with Sync-Integration merges the integration tip: that is condition (c), and the files only
        # the merge brought in are not the repair's. That holds only for a commit the integration branch has, so the
        # integration tree is asked; any other merged commit is part of the repair and stays in both patches.
        $integrationHead = if ($Integration) { Resolve-IpeReviewIntegrationHead -Worktree $Worktree -Integration $Integration -HeadSha $headSha } else { $null }
        $merges = Invoke-Git -Worktree $Worktree -Arguments @('rev-list', '--merges', '--first-parent', "$baseSha..$headSha")
        foreach ($mergeSha in @($merges.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ }))
        {
            $tip = (Invoke-Git -Worktree $Worktree -Arguments @('rev-parse', "$mergeSha^2")).Lines[0].Trim()
            $contained = Invoke-Git -Worktree $Worktree -Arguments @('merge-base', '--is-ancestor', $tip, $baseSha) -AllowExitCodes @(0, 1)
            if ($contained.ExitCode -eq 0)
            {
                continue
            }

            if (-not $integrationHead)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "merge $mergeSha brings $tip into the repair range; pass -Integration <the integration worktree> so Prepare-Review can tell whether that commit is on the integration branch (a sync) or is part of the repair" -Category InvalidArgument)
            }

            $onIntegration = Invoke-Git -Worktree $Worktree -Arguments @('merge-base', '--is-ancestor', $tip, $integrationHead) -AllowExitCodes @(0, 1)
            if ($onIntegration.ExitCode -ne 0)
            {
                $foreignMerges.Add("merge $mergeSha brings in $tip, which is not on the integration branch at $integrationHead, so its changes are reviewed as part of the repair")
                continue
            }

            if ($mergedTip)
            {
                # An older sync; the newest one already set the tip. The walk goes on only to name other merges.
                continue
            }

            $mergedTip = $tip
            $ownNames = [System.Collections.Generic.HashSet[string]]::new([string[]]@((Invoke-Git -Worktree $Worktree -Arguments @('-c', 'core.quotepath=off', 'diff', '--name-only', '--no-renames', "$mergedTip..$headSha")).Lines | Where-Object { $_ }), [System.StringComparer]::Ordinal)
            $repairNames = [string[]]@($repairNames | Where-Object { $ownNames.Contains($_) })
            $baseReasons.Add("merge $mergeSha brings integration tip $mergedTip into the repair range")
        }

        $outside = [string[]]@($repairNames | Where-Object { -not (Test-IpeReviewExcluded -Path $_ -Patterns $excludes) -and -not $priorFiles.Contains($_) })

        $priorHead = [string](Get-IpeJsonValue $priorParams 'head_sha')
        if ($priorHead -and $priorHead -ne $baseSha)
        {
            $baseReasons.Add("the prior review's head $priorHead is not -Base $baseSha")
        }

        if (-not $Full)
        {
            if ($outside.Count -gt 0)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "the repair touches files outside the previously reviewed diff: $($outside -join ', '); review it in full with -Full -Escalation outside-files" -Category InvalidArgument)
            }

            if ($baseReasons.Count -gt 0)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "$($baseReasons -join '; '); review it in full with -Full -Escalation base-changed" -Category InvalidArgument)
            }
        }
        else
        {
            switch ($Escalation)
            {
                'outside-files'
                {
                    if ($outside.Count -eq 0)
                    {
                        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-Escalation outside-files: every file the repair changes is in the previously reviewed diff; prepare the bounded repair review without -Full' -Category InvalidArgument)
                    }

                    $escalationDetail = "files outside the reviewed diff: $($outside -join ', ')"
                }
                'base-changed'
                {
                    if ($baseReasons.Count -eq 0)
                    {
                        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Escalation base-changed: base $baseSha is an ancestor of head $headSha and matches the prior review's head; prepare the bounded repair review without -Full" -Category InvalidArgument)
                    }

                    $escalationDetail = $baseReasons -join '; '
                }
                'new-seam'
                {
                    if ([string]::IsNullOrWhiteSpace($EscalationNote))
                    {
                        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message '-Escalation new-seam needs -EscalationNote naming the new public seam' -Category InvalidArgument)
                    }

                    $escalationDetail = $EscalationNote.Trim()
                }
            }

            if ($EscalationNote -and $Escalation -ne 'new-seam')
            {
                $escalationDetail = "$escalationDetail; $($EscalationNote.Trim())"
            }
        }
    }

    # An escalated repair gets the full review and the bounded review of its IDs, so -Full prepares both runs.
    $passes = [string[]]@(if (-not $isRepair) { 'full' } elseif ($Full -and !$v2Repair) { 'full'; 'bounded' } else { 'bounded' })
    if ($passes -contains 'bounded')
    {
        if (-not $repoMatchesHead)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "a repair review needs the worktree at -Head ${headSha}; $Worktree is at $worktreeHead" -Category InvalidArgument)
        }

        $status = Invoke-Git -Worktree $Worktree -Arguments @('status', '--porcelain', '--untracked-files=no')
        if ($status.Lines.Count -gt 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.DirtyTree' -Message "a repair review needs a clean checkout; $Worktree has tracked changes: $($status.Lines -join ', ')" -Category InvalidOperation)
        }

        if ($repairNames.Count -eq 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "the repair diff $baseSha..$headSha is empty; an empty patch cannot prove a fix" -Category InvalidArgument)
        }
    }

    $stamp = [System.DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $orNone = { param($Value) if ($Value) { $Value } else { 'None' } }
    $evidenceText = if ($Evidence.Count -gt 0) { $Evidence -join '; ' } else { 'None' }
    $scopeText = $Scope.Trim().TrimEnd('.')
    # After an integration merge the full review diffs against the merged tip and the repair patch keeps only the
    # repair's own files, so neither covers other tickets' merged changes.
    if ($route -and $isRepair) {
        if (!$v2Repair) { throw 'A routed repair needs a v2 history' }
        $previous = Read-IpeV2Json $priorGate
        if ($previous.route_sha256 -cne $route.digest) { throw 'Foreign repair history' }
        $ExecutionTicket = $previous.ticket
    }
    if ($piRoute -and !$repoMatchesHead) { throw 'Pi requires the pinned candidate checkout' }
    $diffBase = if ($mergedTip) { $mergedTip } else { $baseSha }
    $diff12 = $diffBase.Substring(0, 12)
    $repairPaths = if ($mergedTip) { [string[]](@('--') + $repairNames) } else { [string[]]@() }
    $runs = [System.Collections.Generic.List[object]]::new()
    try
    {
        foreach ($pass in $passes)
        {
            $bounded = $pass -eq 'bounded'
            $kind = if ($bounded) { 'repair' } else { 'branch' }
            $runDir = Join-Path $StateRoot "$repo-$kind-$Label-$stamp"
            if (Test-Path -LiteralPath $runDir)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "run folder $runDir already exists" -Category ResourceExists)
            }

            [void][System.IO.Directory]::CreateDirectory($runDir)
            $run = [pscustomobject]@{ RunDir = $runDir; Recipe = $null; LaunchPath = $null; LaunchText = $null; Kept = 0; Total = 0; LedgerNote = $null }
            $runs.Add($run)
            $contextPath = Join-Path $runDir 'context.md'
            if ($bounded)
            {
                $patch = Join-Path $runDir 'repair.patch'
                [void](Invoke-Git -Worktree $Worktree -Arguments (@('diff', '--no-ext-diff', '--no-textconv', '--no-color', "--output=$patch", "$baseSha..$headSha") + $repairPaths))
                $total = Get-IpeDiffFileCount -PatchPath $patch
                $kept = $total
                $patchHash = (Get-FileHash -LiteralPath $patch -Algorithm SHA256).Hash.ToUpperInvariant()
                $patchSource = if ($mergedTip) { "git diff $baseSha..$headSha, limited to the $($repairNames.Count) files that also differ from merged integration tip $mergedTip" } else { "git diff $baseSha..$headSha" }
                $assignmentPath = Join-Path $runDir 'assignment.md'
                $assignment = [System.Collections.Generic.List[string]]::new()
                $assignment.Add("# Repair review assignment: $Label")
                $assignment.Add('')
                $assignment.Add("Follow $(Join-Path $SkillDir 'references/repair-review.md') (`"Reviewer assignment and result`") for every ID below.")
                $assignment.Add('')
                $assignment.Add("- Prior report: $PriorReport")
                $assignment.Add("- Prior review run: $PriorRunDir")
                $assignment.Add("- Repair diff: $patch ($patchSource)")
                $assignment.Add("- Review context: $contextPath")
                $assignment.Add("- Patch SHA-256: $patchHash")
                $assignment.Add("- Base: $baseSha")
                $assignment.Add("- Repaired head: $headSha")
                $assignment.Add("- Source tree: $Worktree")
                $assignment.Add("- Rules: $(& $orNone $Rules)")
                $assignment.Add("- Ticket: $(& $orNone $Ticket)")
                $assignment.Add("- Spec: $(& $orNone $Spec)")
                $assignment.Add("- Impact note: $(& $orNone $ImpactNote)")
                $assignment.Add("- Evidence: $evidenceText")
                $assignment.Add("- Scope: $scopeText.")
                $assignment.Add("- Escalation condition: $(& $orNone $Escalation)")
                $assignment.Add("- Escalation note: $(& $orNone $escalationDetail)")
                $assignment.Add('')
                $assignment.Add('## Finding IDs')
                $assignment.Add('')
                foreach ($id in $FindingIds)
                {
                    $assignment.Add("- $id")
                }

                $assignment.Add('')
                $assignment.Add('## Gate')
                $assignment.Add('')
                if ($v2Repair)
                {
                    $assignment.Add('V2: only a demonstrated fix closes a blocker. Include the exact binding object from repair-v2.json in repair-result.json. Review focused evidence and give negativeControlEvidence. Use the v2 finding schema in repair-review.md.')
                    foreach ($original in $v2Repair.reports) { $assignment.Add("- Original finding report: $($original.path)") }
                    $v2Repair.binding = [ordered]@{ attempt = [guid]::NewGuid().ToString('N'); base_sha = $baseSha; head_sha = $headSha; patch_sha256 = $patchHash }
                    Write-IpeReviewFile (Join-Path $runDir 'repair-v2.json') ($v2Repair | ConvertTo-Json -Depth 8)
                }
                else { $assignment.Add("- An ID is RESOLVED when the repair removes its failure, or, for an ID the implementer left unfixed, when the disposition in the evidence (the handoff's Dispositions section) holds against the code; a disposition that does not hold is OPEN.") }
                if (!$v2Repair) { $assignment.Add("- Give every new finding id (unique, for example R1), file, line, summary, failure_scenario, evidence, category (a slug from $(Join-Path $SkillDir 'references/output.md')) and verdict (CONFIRMED or PLAUSIBLE). Export-ReviewFindings gates new findings by category and verdict, as it gates a full review's.") }
                if ($extraInstructions.Count -gt 0)
                {
                    $assignment.Add('')
                    $assignment.Add('## Also binding')
                    $assignment.Add('')
                    foreach ($line in $extraInstructions)
                    {
                        $assignment.Add($line)
                    }
                }

                Write-IpeReviewFile -Path $assignmentPath -Text (($assignment -join "`n") + "`n")
                [void](Write-IpeReviewContext -Path $contextPath -RepoDir $Worktree -SourceTree $Worktree -BaseSha $baseSha -HeadSha $headSha -DiffPath $null -RepairPatchPath $patch -PatchSha256 $patchHash -FindingIds $FindingIds -Ticket $Ticket -Spec $Spec -Rules $Rules -ImpactNote $ImpactNote -Evidence $Evidence -Scope $scopeText -Escalation $Escalation -EscalationNote $escalationDetail -RepoMatchesHead $repoMatchesHead)
                $params = [ordered]@{
                    recipe = $script:ReviewRepairRecipe
                    level = 'repair'
                    target_kind = 'repair'
                    target_label = "$Label ($base12..$head12)"
                    repo_dir = $Worktree
                    context_path = $contextPath
                    source_tree = $Worktree
                    repo_matches_head = $repoMatchesHead
                    base_sha = $baseSha
                    head_sha = $headSha
                    patch_path = $patch
                    patch_sha256 = $patchHash
                    patch_limited = [bool]$mergedTip
                    finding_ids = [string[]]@($FindingIds)
                    prior_report = $PriorReport
                    prior_run_dir = $PriorRunDir
                    outside_files = $outside
                    reviewed_files = $reviewedFiles
                    notes = [string[]]@("Diff base: $baseSha.")
                    ticket = $Ticket
                    spec = $Spec
                    rules = $Rules
                    impact_note = $ImpactNote
                    evidence = [string[]]@($Evidence)
                    scope = $scopeText
                    escalation_note = $escalationDetail
                    created_utc = $stamp
                    escalation = if ($Escalation) { $Escalation } else { $null }
                }
                $recipeName = $script:ReviewRepairRecipe
                $inputs = [ordered]@{
                    skill_dir = $SkillDir
                    run_dir = $runDir
                    repo_dir = $Worktree
                    assignment_path = $assignmentPath
                    context_path = $contextPath
                }
                $runLabel = "code-review-repair-$repo-$Label"
                $ledgerNote = if ($Escalation) {
                    "Bounded repair review of the same IDs prepared at $runDir ($base12..$head12, patch SHA-256 $patchHash); escalation condition ${Escalation}: $escalationDetail."
                } else {
                    "review ${Label}: bounded repair review of $($FindingIds -join ', ') prepared at $runDir ($base12..$head12, patch SHA-256 $patchHash); no escalation condition applied."
                }
            }
            else
            {
                $levelData = Get-IpeReviewLevel -SkillDir $SkillDir -Level $Level
                $policy = if ($VerifyPolicy) { $VerifyPolicy } else { $levelData.VerifyPolicy }
                [void][System.IO.Directory]::CreateDirectory((Join-Path $runDir 'candidates'))
                $patch = Join-Path $runDir 'diff.patch'
                $fullPath = $null
                $notes = [System.Collections.Generic.List[string]]::new()
                $diffArguments = @('diff', '--no-ext-diff', '--no-textconv', '--no-color')
                if ($excludes.Count -gt 0)
                {
                    $fullPath = Join-Path $runDir 'diff.full.patch'
                    [void](Invoke-Git -Worktree $Worktree -Arguments ($diffArguments + @("--output=$fullPath", "$diffBase...$headSha")))
                    $total = Get-IpeDiffFileCount -PatchPath $fullPath
                    if ($total -eq 0)
                    {
                        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "the diff $diffBase...$headSha is empty; there is nothing to review" -Category InvalidArgument)
                    }

                    $filterArguments = [System.Collections.Generic.List[string]]::new()
                    foreach ($argument in @('run', '--no-project', 'python', (Join-Path $SkillDir 'scripts\filter-diff.py'), $fullPath, $patch))
                    {
                        $filterArguments.Add($argument)
                    }

                    foreach ($glob in $excludes)
                    {
                        $filterArguments.Add('--exclude')
                        $filterArguments.Add($glob)
                    }

                    $filter = Invoke-IpeProcess -FilePath 'uv' -ArgumentList $filterArguments.ToArray() -WorkingDirectory $runDir -TimeoutSeconds $reviewFilterTimeout
                    $filterMatch = [regex]::Match([string]$filter.StdOut, 'kept (\d+) of (\d+) files')
                    if ($filter.TimedOut -or $filter.ExitCode -ne 0 -or -not $filterMatch.Success)
                    {
                        throw (New-IpeErrorRecord -ErrorId 'Ipe.ReviewFilterFailed' -Message "filter-diff.py failed (exit $($filter.ExitCode), timed out $($filter.TimedOut)): $($filter.StdErr.Trim()) $($filter.StdOut.Trim())" -Category InvalidResult)
                    }

                    $kept = [int]$filterMatch.Groups[1].Value
                    $total = [int]$filterMatch.Groups[2].Value
                    if ($kept -eq 0)
                    {
                        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "the excludes ($($excludes -join ', ')) removed all $total changed files; there is nothing to review" -Category InvalidArgument)
                    }

                    $notes.Add("As you asked, the $($excludes -join ', ') files were excluded: $kept of $total changed files were reviewed.")
                }
                else
                {
                    [void](Invoke-Git -Worktree $Worktree -Arguments ($diffArguments + @("--output=$patch", "$diffBase...$headSha")))
                    $total = Get-IpeDiffFileCount -PatchPath $patch
                    $kept = $total
                    if ($total -eq 0)
                    {
                        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "the diff $diffBase...$headSha is empty; there is nothing to review" -Category InvalidArgument)
                    }
                }

                $notes.Add("Diff base: $diffBase.")
                if ($mergedTip)
                {
                    $notes.Add("The repair merged integration tip $mergedTip, so the diff starts there and leaves out the other tickets' merged changes.")
                }

                $fullScope = $scopeText
                if ($Escalation)
                {
                    $fullScope = "$scopeText. Escalated repair review (${Escalation}): review the diff as a whole; the bounded repair review checks finding IDs $($FindingIds -join ', '); do not re-verify them"
                }

                $ticketText = if ($Ticket) { "Ticket $($Ticket.Trim().TrimEnd('.'))." } else { 'Ticket: None.' }
                $instructions = [System.Collections.Generic.List[string]]::new()
                $instructions.Add("$ticketText Spec: $(& $orNone $Spec). Rules: $(& $orNone $Rules).")
                $instructions.Add("Integration base: $diffBase. Reviewed head: $headSha. Source tree: $Worktree.")
                $instructions.Add("Scope: $fullScope.")
                $instructions.Add("Impact note: $(& $orNone $ImpactNote). Evidence: $evidenceText.")
                if ($Escalation)
                {
                    $instructions.Add("Escalation condition: $Escalation. Escalation note: $(& $orNone $escalationDetail).")
                }
                $instructions.Add('Challenge the impact note against affected callers and requirements; it is context, not a review limit.')
                foreach ($line in $extraInstructions)
                {
                    $instructions.Add($line)
                }

                $instructionsPath = Join-Path $runDir 'instructions.md'
                Write-IpeReviewFile -Path $instructionsPath -Text (($instructions -join "`n") + "`n")
                $patchHash = (Get-FileHash -LiteralPath $patch -Algorithm SHA256).Hash.ToUpperInvariant()
                [void](Write-IpeReviewContext -Path $contextPath -RepoDir $Worktree -SourceTree $Worktree -BaseSha $diffBase -HeadSha $headSha -DiffPath $patch -RepairPatchPath $null -PatchSha256 $patchHash -FindingIds $FindingIds -Ticket $Ticket -Spec $Spec -Rules $Rules -ImpactNote $ImpactNote -Evidence $Evidence -Scope $fullScope -Escalation $Escalation -EscalationNote $EscalationDetail -RepoMatchesHead $repoMatchesHead)
                $params = [ordered]@{
                    recipe = $levelData.Recipe
                    level = $Level
                    pipeline = $levelData.Pipeline
                    verify_policy = $policy
                    candidate_cap = $levelData.CandidateCap
                    findings_cap = $FindingsCap
                    review_filter_seconds = $reviewFilterTimeout
                    target_kind = 'branch'
                    target_label = "$Label ($diff12...$head12)"
                    pr = $null
                    repo_dir = $Worktree
                    repo_matches_head = $repoMatchesHead
                    context_path = $contextPath
                    patch_sha256 = $patchHash
                    source_tree = $Worktree
                    diff = [ordered]@{
                        path = $patch
                        full_path = $fullPath
                        patch_sha256 = $patchHash
                        files_total = $total
                        files_kept = $kept
                        include = [string[]]@()
                        exclude = $excludes
                    }
                    notes = [string[]]$notes.ToArray()
                    ticket = $Ticket
                    spec = $Spec
                    rules = $Rules
                    impact_note = $ImpactNote
                    evidence = [string[]]@($Evidence)
                    scope = $fullScope
                    comment_requested = $false
                    created_utc = $stamp
                    base_sha = $diffBase
                    head_sha = $headSha
                    escalation = if ($Escalation) { $Escalation } else { $null }
                    escalation_note = if ($Escalation) { $escalationDetail } else { $null }
                }
                if ($Escalation)
                {
                    $params.finding_ids = [string[]]@($FindingIds)
                    $params.prior_run_dir = $PriorRunDir
                }

                $recipeName = $levelData.Recipe
                $inputs = [ordered]@{
                    skill_dir = $SkillDir
                    run_dir = $runDir
                    repo_dir = $Worktree
                    diff_path = $patch
                    instructions_path = $instructionsPath
                    context_path = $contextPath
                    level = $Level
                    level_intro = $levelData.Intro
                    verify_policy = $policy
                    candidate_cap = [string]$levelData.CandidateCap
                    findings_cap = $FindingsCap
                }
                $runLabel = "code-review-$Level-$repo-$Label"
                $ledgerNote = if ($Escalation) {
                    "review ${Label}: escalated full $Level review of repair IDs $($FindingIds -join ', ') prepared at $runDir ($diff12...$head12); escalation condition ${Escalation}: $escalationDetail."
                } else {
                    "review ${Label}: full $Level review prepared at $runDir ($diff12...$head12, $kept of $total files)."
                }
            }

            if ($route) {
                $params.execution_harness = $route.harness
                $params.route_sha256 = $route.digest
                $params.config_path = $ConfigPath
                $params.execution_ticket = $ExecutionTicket
            }
            Write-IpeReviewFile -Path (Join-Path $runDir 'params.json') -Text (($params | ConvertTo-Json -Depth 6) + "`n")
            if ($piRoute) {
                $launch = New-IpePiCodeLaunch $route $params $runDir $SkillDir $modelId
                $launchText = $launch | ConvertTo-Json -Depth 10
            } else {
                $launch = [ordered]@{
                    workflowPath = Join-Path $KiroHome 'workflows' "$recipeName.workflow.json"
                    runLabel = $runLabel
                }
                if ($modelId) { $launch.modelId = $modelId }
                $launch.inputs = $inputs
                $launchText = $launch | ConvertTo-Json -Depth 4
            }
            $launchPath = Join-Path $runDir 'launch.json'
            Write-IpeReviewFile -Path $launchPath -Text ($launchText + "`n")
            $run.Recipe = $recipeName
            $run.LaunchPath = $launchPath
            $run.LaunchText = $launchText
            $run.Kept = $kept
            $run.Total = $total
            $run.LedgerNote = $ledgerNote
        }
    }
    catch
    {
        # The folders were created by this call, so a failed preparation leaves nothing behind.
        foreach ($created in $runs)
        {
            Remove-Item -LiteralPath $created.RunDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        throw
    }

    $main = $runs[0]
    $boundedRun = if ($passes[-1] -eq 'bounded') { $runs[$runs.Count - 1] } else { $null }
    $ledgerNote = ($runs | ForEach-Object { $_.LedgerNote }) -join ' '
    $copied = @()
    if (!$piRoute) { $copied = Install-IpeReviewAssets -SkillDir $SkillDir -KiroHome $KiroHome }
    $report = [System.Collections.Generic.List[string]]::new()
    $report.Add("run_dir=$($main.RunDir)")
    if ($route -and !$piRoute) {
        foreach ($prepared in $runs) {
            New-IpeKiroReviewRequests $prepared.RunDir (Read-IpeV2Json (Join-Path $prepared.RunDir 'params.json')) $null
            $report.Add("Journal each request in $(Join-Path $prepared.RunDir 'kiro-requests.json') before one submission.")
        }
    }
    $report.Add("kept=$($main.Kept) total=$($main.Total)")
    if ($runs.Count -gt 1)
    {
        $report.Add("repair_run_dir=$($boundedRun.RunDir)")
    }

    $report.Add("copied=$(if ($copied.Count -gt 0) { $copied -join ', ' } else { '(none)' })")
    $report.Add("repo_matches_head=$($repoMatchesHead.ToString().ToLowerInvariant())")
    $report.Add("escalation=$(if ($Escalation) { "${Escalation}: $escalationDetail" } else { 'none' })")
    if ($v2Repair -and $Full) { $report.Add('V2: also prepare a fresh profile review of the full candidate (sensitive for a new public seam); export the bounded round first.') }
    foreach ($foreignMerge in $foreignMerges)
    {
        $report.Add("note: $foreignMerge")
    }
    foreach ($warning in $warnings)
    {
        $report.Add($warning)
    }

    $report.Add("ledger note: $ledgerNote")
    if ($piRoute) { $report.Add('Pi Durable: journal the request before submitting:') }
    else { $report.Add('run_workflow call (pass unchanged):') }
    foreach ($line in (Split-IpeLines $main.LaunchText))
    {
        $report.Add($line)
    }

    if ($runs.Count -gt 1)
    {
        $report.Add('run_workflow call for the bounded repair review (pass unchanged):')
        foreach ($line in (Split-IpeLines $boundedRun.LaunchText))
        {
            $report.Add($line)
        }
    }

    return [pscustomobject]@{
        ExitCode = 0
        RunDir = $main.RunDir
        Recipe = $main.Recipe
        LaunchPath = $main.LaunchPath
        RepairRunDir = if ($boundedRun) { $boundedRun.RunDir } else { $null }
        RepairLaunchPath = if ($boundedRun) { $boundedRun.LaunchPath } else { $null }
        Kept = $main.Kept
        Total = $main.Total
        Copied = $copied
        Escalation = if ($Escalation) { $Escalation } else { $null }
        LedgerNote = $ledgerNote
        Report = [string[]]$report.ToArray()
    }
}

# ReviewBundle -------------------------------------------------------------------------------------------------------

$script:BundleFiles = @('index.md', 'log.txt', 'diffstat.txt', 'diff.patch', 'files.md', 'denied-paths.txt', 'status.txt')
$script:BundleCheckDirectory = 'full-check'
$script:BundleTitle = '# Review bundle '

function Invoke-IpeReadOnlyGit
{
    # A git call for ReviewBundle: unquoted paths, and GIT_OPTIONAL_LOCKS=0 so no command refreshes the index.
    param(
        [Parameter(Mandatory)][string]$Tree,
        [Parameter(Mandatory)][string[]]$Arguments,
        [Parameter(Mandatory)][int]$TimeoutSeconds,
        [int[]]$AllowExitCodes = @(0),
        [switch]$Bytes
    )

    $allArguments = [string[]](@('-c', 'core.quotepath=false') + $Arguments)
    return Invoke-Git -Worktree $Tree -Arguments $allArguments -TimeoutSeconds $TimeoutSeconds -AllowExitCodes $AllowExitCodes -Bytes:$Bytes -Environment @{ GIT_OPTIONAL_LOCKS = '0' }
}

function Write-IpeBundleText
{
    # Bundle text files are UTF-8 without a BOM, with LF newlines and a final newline.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines)

    $text = ($Lines -join "`n").Replace("`r`n", "`n") + "`n"
    [System.IO.File]::WriteAllText($Path, $text, [System.Text.UTF8Encoding]::new($false))
}

function Get-IpeBundleBlob
{
    # The bytes of Path at Revision, or $null when the entry is not a blob (a submodule, for example).
    param([Parameter(Mandatory)][string]$Tree, [Parameter(Mandatory)][string]$Revision, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][int]$TimeoutSeconds)

    $result = Invoke-IpeReadOnlyGit -Tree $Tree -Arguments @('cat-file', 'blob', "${Revision}:$Path") -TimeoutSeconds $TimeoutSeconds -AllowExitCodes @(0, 128) -Bytes
    if ($result.ExitCode -ne 0)
    {
        return $null
    }

    return , [byte[]]$result.Bytes
}

function Get-IpeBundleSide
{
    # The BOM and line-ending cells of one side (before or after) of a changed file; $null Bytes means it is absent.
    param([AllowNull()][byte[]]$Bytes, [Parameter(Mandatory)][bool]$IsText)

    if ($null -eq $Bytes)
    {
        return [pscustomobject]@{ Checked = $false; Bom = $false; Style = $null; BomCell = '-'; EndingCell = '-' }
    }

    if (-not $IsText)
    {
        return [pscustomobject]@{ Checked = $false; Bom = $false; Style = $null; BomCell = 'not checked (extension)'; EndingCell = 'not checked (extension)' }
    }

    $shape = Get-IpeTextShape -Bytes $Bytes
    if ($shape.Utf16)
    {
        return [pscustomobject]@{ Checked = $false; Bom = $false; Style = $null; BomCell = 'UTF-16, not checked'; EndingCell = 'UTF-16, not checked' }
    }

    $ending = switch ($shape.Style)
    {
        'mixed' { "mixed (CRLF $($shape.Crlf), LF $($shape.Lf))" }
        'CRLF' { "CRLF ($($shape.Crlf))" }
        'LF' { "LF ($($shape.Lf))" }
        default { 'none' }
    }

    return [pscustomobject]@{ Checked = $true; Bom = $shape.Bom; Style = $shape.Style; BomCell = $(if ($shape.Bom) { 'BOM' } else { 'no BOM' }); EndingCell = $ending }
}

function Assert-IpeBundleOut
{
    # Applies ReviewBundle's -Out rules before anything is deleted or written. Returns the normalised path and whether
    # it holds a previous bundle, whose own entries may then be replaced.
    param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Top, [Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][int]$TimeoutSeconds)

    $full = Get-IpeNormalPath $Out
    $roots = [string[]]@($Top, (Get-IpeNormalPath $Worktree))
    $insideMessage = "-Out $Out is inside $Top and not ignored; it would change the tree"
    foreach ($root in $roots)
    {
        if (Test-IpeSamePath $full $root)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message $insideMessage -Category InvalidArgument)
        }
    }

    foreach ($flag in @('--git-dir', '--git-common-dir'))
    {
        $lines = (Invoke-IpeReadOnlyGit -Tree $Top -Arguments @('rev-parse', '--path-format=absolute', $flag) -TimeoutSeconds $TimeoutSeconds).Lines
        $gitDirectory = Get-IpeNormalPath $lines[0]
        if ((Test-IpeSamePath $full $gitDirectory) -or $null -ne (ConvertTo-IpeRepoPath -Roots @($gitDirectory) -Path $full))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Out $Out is inside the git directory $gitDirectory" -Category InvalidArgument)
        }
    }

    $relative = ConvertTo-IpeRepoPath -Roots $roots -Path $full
    if ($null -ne $relative)
    {
        # Fails closed: anything but "ignored" (exit 0), including a git error, refuses the path.
        $ignored = Invoke-IpeReadOnlyGit -Tree $Top -Arguments @('check-ignore', '-q', '--', $relative) -TimeoutSeconds $TimeoutSeconds -AllowExitCodes @(0, 1, 128)
        if ($ignored.ExitCode -ne 0)
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message $insideMessage -Category InvalidArgument)
        }
    }

    if (Test-Path -LiteralPath $full -PathType Leaf)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Out $Out is a file" -Category InvalidArgument)
    }

    $previous = $false
    if (Test-Path -LiteralPath $full -PathType Container)
    {
        $entries = @(Get-ChildItem -LiteralPath $full -Force)
        if ($entries.Count -gt 0)
        {
            $foreign = [System.Collections.Generic.List[string]]::new()
            foreach ($entry in $entries)
            {
                if (-not $entry.PSIsContainer -and $script:BundleFiles -contains $entry.Name)
                {
                    continue
                }

                if ($entry.PSIsContainer -and $entry.Name -ieq $script:BundleCheckDirectory)
                {
                    foreach ($inner in @(Get-ChildItem -LiteralPath $entry.FullName -Force))
                    {
                        if ($inner.PSIsContainer -or -not ($inner.Name -like '*-summary.txt' -or $inner.Name -ieq 'last-full-check.json'))
                        {
                            $foreign.Add("$($script:BundleCheckDirectory)\$($inner.Name)")
                        }
                    }

                    continue
                }

                $foreign.Add($entry.Name)
            }

            $indexPath = Join-Path $full 'index.md'
            $titled = $false
            if (Test-Path -LiteralPath $indexPath -PathType Leaf)
            {
                $reader = [System.IO.StreamReader]::new($indexPath, [System.Text.UTF8Encoding]::new($false), $true)
                try
                {
                    $first = $reader.ReadLine()
                }
                finally
                {
                    $reader.Dispose()
                }

                $titled = $null -ne $first -and $first.StartsWith($script:BundleTitle, [System.StringComparison]::Ordinal)
            }

            $names = @(if ($titled) { $foreign.ToArray() } else { $entries | ForEach-Object { $_.Name } })
            if ($names.Count -gt 0)
            {
                throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Out $Out holds files that are not a review bundle: $(@($names | Select-Object -First 5) -join ', '); pass a new or empty directory" -Category InvalidArgument)
            }

            $previous = $true
        }
    }

    return [pscustomobject]@{ Path = $full; Previous = $previous }
}

function ReviewBundle
{
    # Writes the evidence a reviewer reads into -Out without changing the tree: log, diff stat, byte-exact diff, per-file
    # BOM and line endings before and after, denied paths, uncommitted paths, full-check summaries, and an index.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$Base,
        [Parameter(Mandatory)][string]$Out,
        [string]$Tag = 'review',
        [string]$ConfigPath
    )

    Assert-IpeAbsolutePath -Path $Worktree -Name 'Worktree'
    Assert-IpeAbsolutePath -Path $Out -Name 'Out'
    Assert-IpeName -Value $Tag -Name 'Tag'
    $top = Get-IpeTopLevel -Worktree $Worktree
    $config = Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath -Optional
    $seconds = if ($config) { $config.Timeouts.GitSeconds } else { $script:DefaultGitSeconds }
    $denySegments = [System.Collections.Generic.List[string]]::new()
    $denyNames = [string[]]@()
    if ($config)
    {
        $denySegments.AddRange([string[]]@($config.Commit.DenySegments))
        $denyNames = [string[]]@($config.Commit.DenyNames)
    }

    if (-not ($denySegments -icontains '.vs'))
    {
        $denySegments.Add('.vs')
    }

    $logDir = if ($config) { $config.LogDir } else { $script:DefaultLogDir }
    $rules = @{ LogDir = $logDir; Commit = @{ DenySegments = $denySegments.ToArray(); DenyNames = $denyNames } }

    $notCommit = "-Base '$Base' is not a commit in $top"
    if ($Base.StartsWith('-'))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message $notCommit -Category InvalidArgument)
    }

    $baseResult = Invoke-IpeReadOnlyGit -Tree $top -Arguments @('rev-parse', '--verify', '--quiet', "$Base^{commit}") -TimeoutSeconds $seconds -AllowExitCodes @(0, 1, 128)
    if ($baseResult.ExitCode -ne 0 -or $baseResult.Lines.Count -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message $notCommit -Category InvalidArgument)
    }

    $baseSha = $baseResult.Lines[0].Trim()
    $head = (Invoke-IpeReadOnlyGit -Tree $top -Arguments @('rev-parse', 'HEAD') -TimeoutSeconds $seconds).Lines[0].Trim()
    $mergeBaseResult = Invoke-IpeReadOnlyGit -Tree $top -Arguments @('merge-base', $baseSha, $head) -TimeoutSeconds $seconds -AllowExitCodes @(0, 1)
    if ($mergeBaseResult.ExitCode -ne 0 -or $mergeBaseResult.Lines.Count -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "-Base '$Base' ($baseSha) and HEAD have no common ancestor in $top" -Category InvalidArgument)
    }

    $mergeBase = $mergeBaseResult.Lines[0].Trim()
    $target = Assert-IpeBundleOut -Out $Out -Top $top -Worktree $Worktree -TimeoutSeconds $seconds

    # Everything is read before -Out is touched, so a failing git call leaves no partial bundle.
    $branchResult = Invoke-IpeReadOnlyGit -Tree $top -Arguments @('symbolic-ref', '--short', '-q', 'HEAD') -TimeoutSeconds $seconds -AllowExitCodes @(0, 1)
    $branch = if ($branchResult.ExitCode -eq 0 -and $branchResult.Lines.Count -gt 0) { $branchResult.Lines[0].Trim() } else { '(detached HEAD)' }
    $logLines = Split-IpeLines (Invoke-IpeReadOnlyGit -Tree $top -Arguments @('log', '--no-color', '--no-decorate', '--format=fuller', "$baseSha..$head") -TimeoutSeconds $seconds).StdOut
    $commitCount = [int](Invoke-IpeReadOnlyGit -Tree $top -Arguments @('rev-list', '--count', "$baseSha..$head") -TimeoutSeconds $seconds).Lines[0].Trim()
    $statLines = Split-IpeLines (Invoke-IpeReadOnlyGit -Tree $top -Arguments @('diff', '--no-color', '--no-ext-diff', '-M', '--stat=200', $mergeBase, $head) -TimeoutSeconds $seconds).StdOut
    $patch = (Invoke-IpeReadOnlyGit -Tree $top -Arguments @('diff', '--no-color', '--no-ext-diff', '--no-textconv', '-M', $mergeBase, $head) -TimeoutSeconds $seconds -Bytes).Bytes
    $tokens = Split-IpeNul (Invoke-IpeReadOnlyGit -Tree $top -Arguments @('diff', '--name-status', '--no-renames', '-z', $mergeBase, $head) -TimeoutSeconds $seconds).StdOut

    $mergeShort = $mergeBase.Substring(0, 12)
    $headShort = $head.Substring(0, 12)
    $fileLines = [System.Collections.Generic.List[string]]::new()
    $fileLines.Add("# Changed files ($mergeShort..$headShort)")
    $fileLines.Add('')
    $deniedLines = [System.Collections.Generic.List[string]]::new()
    $flagCounts = [ordered]@{ 'BOM added' = 0; 'BOM removed' = 0; 'mixed' = 0 }
    $changedCount = 0
    $deniedCount = 0
    for ($i = 0; $i + 1 -lt $tokens.Count; $i += 2)
    {
        $status = $tokens[$i]
        $path = $tokens[$i + 1]
        if ($changedCount -eq 0)
        {
            $fileLines.Add('| Path | Status | BOM before | BOM after | Line endings before | Line endings after | Flags |')
            $fileLines.Add('|---|---|---|---|---|---|---|')
        }

        $changedCount++
        $isText = $script:TextExtensions -contains [System.IO.Path]::GetExtension($path).ToLowerInvariant()
        $beforeBytes = $null
        if ($status -ne 'A')
        {
            $beforeBytes = Get-IpeBundleBlob -Tree $top -Revision $mergeBase -Path $path -TimeoutSeconds $seconds
        }

        $afterBytes = $null
        if ($status -ne 'D')
        {
            $afterBytes = Get-IpeBundleBlob -Tree $top -Revision $head -Path $path -TimeoutSeconds $seconds
        }

        $before = Get-IpeBundleSide -Bytes $beforeBytes -IsText $isText
        $after = Get-IpeBundleSide -Bytes $afterBytes -IsText $isText
        $flags = [System.Collections.Generic.List[string]]::new()
        if ($before.Checked -and $after.Checked -and $after.Bom -and -not $before.Bom)
        {
            $flags.Add('BOM added')
        }
        elseif ($before.Checked -and $after.Checked -and $before.Bom -and -not $after.Bom)
        {
            $flags.Add('BOM removed')
        }

        if ($after.Checked -and $after.Style -eq 'mixed')
        {
            $flags.Add('mixed')
        }

        foreach ($flag in $flags)
        {
            $flagCounts[$flag]++
        }

        $cells = @((ConvertTo-IpeTableValue $path), $status, $before.BomCell, $after.BomCell, $before.EndingCell, $after.EndingCell, ($flags -join ', '))
        $fileLines.Add('| ' + ($cells -join ' | ') + ' |')
        $reasons = Get-IpeDeniedPathReasons -RelativePath $path -Config $rules
        if ($reasons.Count -gt 0)
        {
            $deniedCount++
            $deniedLines.Add("${path}: $($reasons -join '; ')")
        }
    }

    if ($changedCount -eq 0)
    {
        $fileLines.Add('no changes')
    }

    if ($deniedLines.Count -eq 0)
    {
        $deniedLines.Add('none')
    }

    $dirty = Get-IpeDirtyPaths -Worktree $top -Config $rules -NoOptionalLocks
    $statusLines = if ($dirty.Count -eq 0) { [string[]]@('clean') } else { $dirty }
    $logDirectory = Join-IpeTreePath -Root $top -Relative $logDir
    $copies = [System.Collections.Generic.List[object]]::new()
    if (Test-Path -LiteralPath $logDirectory -PathType Container)
    {
        foreach ($file in @(Get-ChildItem -LiteralPath $logDirectory -File -Force | Where-Object { $_.Name -like '*-summary.txt' -or $_.Name -ieq 'last-full-check.json' } | Sort-Object Name))
        {
            $copies.Add([pscustomobject]@{ Name = $file.Name; Bytes = [System.IO.File]::ReadAllBytes($file.FullName) })
        }
    }

    $recordLine = 'no record'
    $recordPath = Join-Path $logDirectory 'last-full-check.json'
    if (Test-Path -LiteralPath $recordPath -PathType Leaf)
    {
        try
        {
            $record = Read-IpeJsonFile -Path $recordPath -ErrorId 'Ipe.RecordInvalid'
            $recordHead = [string](Get-IpeJsonValue $record 'head')
            $headText = if ($recordHead -eq $head) { 'head equals HEAD' } else { "head $recordHead is not HEAD" }
            $recordDirty = @(@(Get-IpeJsonValue $record 'dirtyPaths') | Where-Object { $_ }).Count
            $recordLine = "result $([string](Get-IpeJsonValue $record 'result')), $headText, $recordDirty dirty path(s)"
        }
        catch
        {
            if ((Get-IpeErrorId $_) -ne 'Ipe.RecordInvalid')
            {
                throw
            }

            $recordLine = "unreadable: $($_.Exception.Message)"
        }
    }

    $flagTotal = ($flagCounts.Values | Measure-Object -Sum).Sum
    $flagText = ($flagCounts.Keys | ForEach-Object { "$_ $($flagCounts[$_])" }) -join ', '
    $index = [System.Collections.Generic.List[string]]::new()
    $index.Add("$($script:BundleTitle)$Tag")
    $index.Add('')
    $index.Add('| Field | Value |')
    $index.Add('|---|---|')
    $index.Add("| Tree | $(ConvertTo-IpeTableValue $top) |")
    $index.Add("| Branch | $(ConvertTo-IpeTableValue $branch) |")
    $index.Add("| Base | $(ConvertTo-IpeTableValue $Base) ($baseSha) |")
    $index.Add("| Merge base | $mergeBase |")
    $index.Add("| HEAD | $head |")
    $index.Add("| Commits (base..HEAD) | $commitCount |")
    $index.Add("| Changed files (merge-base..HEAD) | $changedCount |")
    $index.Add("| Line-ending flags | $flagTotal ($flagText) |")
    $index.Add("| Denied paths | $deniedCount |")
    $index.Add("| Uncommitted paths | $($dirty.Count) |")
    $index.Add("| Full-check record | $(ConvertTo-IpeTableValue $recordLine) |")
    $index.Add('')
    $index.Add('| File | Content |')
    $index.Add('|---|---|')
    $index.Add('| `log.txt` | commits in base..HEAD (`git log --format=fuller`) |')
    $index.Add('| `diffstat.txt` | `git diff --stat` of merge-base..HEAD |')
    $index.Add('| `diff.patch` | the full diff of merge-base..HEAD, byte for byte |')
    $index.Add('| `files.md` | each changed file: status, BOM and line endings before and after, flags |')
    $index.Add('| `denied-paths.txt` | changed paths that are never committed, with the reason |')
    $index.Add('| `status.txt` | uncommitted paths in the tree (listed, not diffed) |')
    if ($copies.Count -gt 0)
    {
        $index.Add("| ``$($script:BundleCheckDirectory)/`` | copies of $(ConvertTo-IpeTableValue $logDir)\*-summary.txt and last-full-check.json |")
    }

    $index.Add('')
    $index.Add('The bundle covers committed state only. Line endings are those of the committed blobs.')

    $outPath = $target.Path
    $report = [System.Collections.Generic.List[string]]::new()
    try
    {
        if ($target.Previous)
        {
            foreach ($name in $script:BundleFiles)
            {
                $previousFile = Join-Path $outPath $name
                if (Test-Path -LiteralPath $previousFile -PathType Leaf)
                {
                    Remove-Item -LiteralPath $previousFile -Force
                }
            }

            $previousChecks = Join-Path $outPath $script:BundleCheckDirectory
            if (Test-Path -LiteralPath $previousChecks -PathType Container)
            {
                Remove-Item -LiteralPath $previousChecks -Recurse -Force
            }
        }

        [void][System.IO.Directory]::CreateDirectory($outPath)
        $texts = [ordered]@{
            'log.txt' = $(if ($logLines.Count -gt 0) { $logLines } else { [string[]]@('no commits') })
            'diffstat.txt' = $(if ($statLines.Count -gt 0) { $statLines } else { [string[]]@('no changes') })
            'files.md' = $fileLines.ToArray()
            'denied-paths.txt' = $deniedLines.ToArray()
            'status.txt' = [string[]]$statusLines
        }
        foreach ($name in $texts.Keys)
        {
            $path = Join-Path $outPath $name
            Write-IpeBundleText -Path $path -Lines ([string[]]@($texts[$name]))
            $report.Add("wrote $path")
        }

        $patchPath = Join-Path $outPath 'diff.patch'
        [System.IO.File]::WriteAllBytes($patchPath, [byte[]]$patch)
        $report.Add("wrote $patchPath")
        if ($copies.Count -gt 0)
        {
            $checkDirectory = Join-Path $outPath $script:BundleCheckDirectory
            [void][System.IO.Directory]::CreateDirectory($checkDirectory)
            foreach ($copy in $copies)
            {
                $path = Join-Path $checkDirectory $copy.Name
                [System.IO.File]::WriteAllBytes($path, [byte[]]$copy.Bytes)
                $report.Add("wrote $path")
            }
        }

        $indexPath = Join-Path $outPath 'index.md'
        Write-IpeBundleText -Path $indexPath -Lines $index.ToArray()
        $report.Add("wrote $indexPath")
    }
    catch
    {
        throw (New-IpeErrorRecord -ErrorId (Get-IpeErrorId $_) -Message "$($_.Exception.Message); partial bundle left in $outPath" -Category WriteError)
    }

    $report.Add("bundle: $indexPath")
    return [pscustomobject]@{
        ExitCode = 0
        Out = $outPath
        IndexPath = $indexPath
        Changed = $changedCount
        Denied = $deniedCount
        Report = $report.ToArray()
    }
}

function Get-IpeTrxFingerprint
{
    param([string]$Path)
    $run = (Read-IpeTrx $Path).DocumentElement
    $summary = $run.ResultSummary
    $counts = $summary.Counters
    if ($run.LocalName -cne 'TestRun' -or $summary.outcome -cnotin 'Completed','Passed' -or
        [int]$counts.total -le 0 -or $counts.total -ne $counts.passed -or $counts.total -ne $counts.executed)
    {
        throw "Incomplete or unsuccessful TRX: $Path"
    }
    $definitions = [System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($test in $run.TestDefinitions.ChildNodes)
    {
        if ($test.LocalName -cne 'UnitTest' -or !$test.id -or !$test.TestMethod.GetAttribute('className') -or
            !$test.TestMethod.GetAttribute('name') -or !$definitions.TryAdd($test.id, $test.TestMethod))
        {
            throw "Missing or duplicate TRX definition: $Path"
        }
    }
    $rows = [System.Collections.Generic.List[string]]::new()
    foreach ($result in $run.Results.ChildNodes)
    {
        $method = $null
        if ($result.LocalName -cne 'UnitTestResult' -or $result.outcome -cne 'Passed' -or !$result.testName -or
            !$definitions.Remove($result.testId, [ref]$method)) { throw "Unmatched, duplicate or unsuccessful TRX result: $Path" }
        $rows.Add((ConvertTo-Json -Compress -InputObject @($result.testId, $method.GetAttribute('className'), $method.GetAttribute('name'), $result.testName)))
    }
    if ($definitions.Count -or $rows.Count -ne [int]$counts.total) { throw "Incomplete TRX identity coverage: $Path" }
    $rows.Sort([StringComparer]::Ordinal)
    $bytes = [Text.Encoding]::UTF8.GetBytes($rows -join "`n")
    return [pscustomobject]@{ Count = $rows.Count; Sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) }
}

function Compare-TrxIdentity
{
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateCount(2, [int]::MaxValue)][string[]]$Paths)

    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $first = $null
    foreach ($path in $Paths)
    {
        Assert-IpeAbsolutePath $path Paths
        if (!$seen.Add((Get-IpeNormalPath $path))) { throw 'Expected distinct TRX paths' }
        $identity = Get-IpeTrxFingerprint $path
        if (!$first) { $first = $identity }
        elseif ($first.Sha256 -cne $identity.Sha256) { throw "TRX identities differ: $($Paths[0]) and $path" }
    }
    return [pscustomobject]@{ ExitCode = 0; Count = $first.Count; Sha256 = $first.Sha256
        Report = @("$($first.Count) test identities match in $($Paths.Count) passed reports; SHA256 $($first.Sha256)") }
}

function Save-VerificationEvidence
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9-]{0,39}\z')][string]$Stage,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}\z')][string]$Revision,
        [Parameter(Mandatory)][string[]]$Paths
    )

    Assert-IpeAbsolutePath -Path $Root -Name 'Root'
    $rootPath = Get-IpeNormalPath $Root
    if (-not [System.IO.Directory]::Exists($rootPath) -or [System.IO.File]::Exists((Join-Path $rootPath 'manifest.json')))
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message 'Use an existing private run directory, not a sealed attempt' -Category InvalidArgument)
    }
    if ((Invoke-Git -Worktree $rootPath -Arguments @('rev-parse', '--git-dir') -AllowExitCodes @(0, 128)).ExitCode -eq 0)
    {
        throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message 'Keep evidence outside Git checkouts' -Category InvalidArgument)
    }

    $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [void]$names.Add('manifest.json')
    foreach ($path in $Paths)
    {
        Assert-IpeAbsolutePath -Path $path -Name 'Paths'
        if (-not [System.IO.File]::Exists($path) -or -not $names.Add([System.IO.Path]::GetFileName($path)))
        {
            throw (New-IpeErrorRecord -ErrorId 'Ipe.BadArguments' -Message "Expected an existing file with a unique, non-reserved name: $path" -Category InvalidArgument)
        }
    }

    # Working logs can be reused. Freeze their bytes in a different directory even on a retry of the same pin.
    $directory = Join-Path $rootPath "$Stage-$($Revision.Substring(0, 8))-$([guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $directory
    $files = foreach ($path in $Paths)
    {
        $name = [System.IO.Path]::GetFileName($path)
        $copy = Join-Path $directory $name
        [System.IO.File]::Copy($path, $copy, $false)
        [ordered]@{ name = $name; sha256 = (Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash }
    }

    # Publish the manifest last. A partial attempt is not a receipt and is never reused.
    $manifest = Join-Path $directory 'manifest.json'
    [ordered]@{ stage = $Stage; revision = $Revision; files = @($files) } | ConvertTo-Json -Depth 4 |
        Out-File -LiteralPath $manifest -NoClobber -Encoding utf8NoBOM
    return [pscustomobject]@{ ExitCode = 0; Directory = $directory; Manifest = $manifest; Report = @($manifest) }
}

function Save-WorkflowEvidence
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Payload,
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}\z')][string]$Revision,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{16}\z')][string]$PlanId,
        [string]$PhaseRoot,
        [string[]]$Phases = @(),
        [string[]]$Files = @()
    )
    . (Join-Path $script:ModuleRoot 'LocalWorkflow.ps1')
    Save-IpeWorkflowEvidence @PSBoundParameters
}

# Keep the optional Parallels runner out of the normal command load path.
function Invoke-LocalWorkflow
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Revision,
        [Parameter(Mandatory)][string]$Workflow,
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z_][A-Za-z0-9_-]*$')][string]$Job,
        [Parameter(Mandatory)][string[]]$RequiredSteps,
        [string[]]$Checks = @(),
        [Parameter(Mandatory)][string]$Vm,
        [Parameter(Mandatory)][string]$Share,
        [Parameter(Mandatory)][string]$Out
    )

    . (Join-Path $script:ModuleRoot 'LocalWorkflow.ps1')
    Start-IpeLocalWorkflow @PSBoundParameters
}

Export-ModuleMember -Function @(
    'Save-VerificationEvidence'
    'Save-WorkflowEvidence'
    'Test-ExecutionRoute'
    'Add-ExecutionEvent'
    'New-ExecutionRequest'
    'Compare-TrxIdentity'
    'Compare-MutationBaseline'
    'Invoke-LocalWorkflow'
    'Invoke-Git'
    'Search-Worktree'
    'Show-Files'
    'Edit-File'
    'Get-RunSummary'
    'Add-RunMetric'
    'Export-RunReport'
    'Use-Drive'
    'Use-Sql'
    'Stop-TestHosts'
    'Test-LineEndings'
    'Invoke-Format'
    'Compare-Warnings'
    'Remove-LeakedTestDatabases'
    'Invoke-Focused'
    'Invoke-Playwright'
    'Claim-Ticket'
    'Repeat-Tests'
    'Invoke-FullCheck'
    'Invoke-Mutations'
    'Publish-Project'
    'Commit-Change'
    'Merge-Ticket'
    'Sync-Integration'
    'Invoke-Checkpoint'
    'Resolve-Ticket'
    'New-TicketWorktree'
    'Update-Ledger'
    'Register-Run'
    'Get-RunActivity'
    'Get-StateCard'
    'Write-CompactionNote'
    'Export-ReviewFindings'
    'Test-ReviewGate'
    'Prepare-Review'
    'ReviewBundle'
)
