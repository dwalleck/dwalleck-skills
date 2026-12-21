# Loaded in the toolkit module on both machines. Native act executes trusted code, not a sandbox.
function Read-IpeActResult
{
    param($Log, $Job, $Platform, [string[]]$RequiredSteps)

    $completed = 0
    $steps = @()
    # Dispose on rejected results too: a suspended ReadLines enumerator locks the log on Windows.
    $reader = [IO.File]::OpenText($Log)
    try { while ($null -ne ($line = $reader.ReadLine()))
    {
        if ($line -notmatch '"(stepResult|jobResult)"\s*:') { continue }
        $entry = ConvertFrom-Json -InputObject $line -AsHashtable
        if ($entry['raw_output'] -or $entry['jobID'] -cne $Job) { continue }
        if ($entry['dryrun'] -ne $false -or $entry['matrix']['os'] -cne $Platform)
        {
            throw "Unexpected matrix or dry run in $Log"
        }
        if ($entry.ContainsKey('jobResult'))
        {
            if ($entry.jobResult -cne 'success') { throw "Unsuccessful job in $Log" }
            $completed++
        }
        if ($entry['stage'] -ceq 'Main' -and $entry['stepResult'] -ceq 'success') { $steps += $entry.step }
    } } finally { $reader.Dispose() }
    if ($completed -ne 1) { throw "Expected one completed $Job job for $Platform in $Log" }
    foreach ($step in $RequiredSteps)
    {
        if ($step -cnotin $steps) { throw "No successful '$step' step for $Platform in $Log" }
    }
    return $steps
}

function Assert-IpeWorkflowPin
{
    param($Repo, $Revision, $Tree)
    $pins = (Invoke-Git $Repo @('rev-parse', 'HEAD', 'HEAD^{tree}')).Lines
    if ($pins[0] -cne $Revision -or $pins[1] -cne $Tree) { throw 'Workflow candidate pin mismatch' }
    if ((Invoke-Git $Repo @('status', '--porcelain', '--untracked-files=normal')).StdOut.Trim())
    {
        throw 'Workflow verification requires a clean checkout'
    }
}

function Invoke-IpeWorkflowLeg
{
    param([string]$Root)
    $plan = Get-Content -LiteralPath (Join-Path $Root 'plan.json') -Raw | ConvertFrom-Json
    $platform = if ($IsWindows) { 'windows-latest' } elseif ($IsMacOS) { 'macos-latest' } else { throw 'Unsupported host' }
    if ($IsWindows)
    {
        $user = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
        if ($user.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Elevated guest refused' }
    }
    $repo = Join-Path $Root 'repo'
    $null = Invoke-Git $Root @('clone', '--no-local', '--depth=1', '--no-tags', 'source.git', 'repo')
    $null = Invoke-Git $repo @('remote', 'set-url', 'origin', 'https://github.com/example/local-verification.git')
    Assert-IpeWorkflowPin $repo $plan.revision $plan.tree
    foreach ($file in '.actrc', '.env', '.secrets', '.vars', '.input')
    {
        if (Test-Path -LiteralPath (Join-Path $repo $file)) { throw "Unexpected act input: $file" }
    }

    # Leave OS process essentials, not the caller's tokens, SDK overrides or shell/act configuration.
    $envMap = @{}
    foreach ($key in [Environment]::GetEnvironmentVariables().Keys)
    {
        if ($key -notin @('PATH','LANG','SystemRoot','SystemDrive','windir','ComSpec','PATHEXT','ProgramFiles',
            'ProgramFiles(x86)','ProgramW6432','ProgramData','USERPROFILE','LOCALAPPDATA','APPDATA','TEMP','TMP'))
        {
            $envMap[$key] = $null
        }
    }
    # PowerShell prepends PSHOME, which can shadow the package manager's launcher with a bare apphost.
    if ($IsMacOS -and $env:DOTNET_ROOT) { $envMap.DOTNET_ROOT = $env:DOTNET_ROOT }
    $envMap.HOME = Join-Path $Root 'home'
    $envMap.XDG_CONFIG_HOME = Join-Path $Root 'config'
    $envMap.DOTNET_INSTALL_DIR = Join-Path $Root 'sdk'
    $envMap.DOTNET_CLI_HOME = $envMap.HOME
    $envMap.DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    $envMap.NUGET_PACKAGES = Join-Path $Root 'packages'
    $envMap.GIT_TERMINAL_PROMPT = '0'
    $null = New-Item -ItemType Directory -Path $envMap.HOME
    if ($IsWindows)
    {
        if (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'act/actrc'))
        {
            throw 'Use a dedicated guest without user act configuration'
        }
        # Like a pre-provisioned runner, offer setup-dotnet the installed SDK. Never let it write to Program Files.
        $installed = Join-Path $env:ProgramFiles 'dotnet'
        if (Test-Path -LiteralPath (Join-Path $installed 'dotnet.exe'))
        {
            Copy-Item -LiteralPath $installed -Destination $envMap.DOTNET_INSTALL_DIR -Recurse
        }
    }
    $logs = Join-Path $Root 'logs'
    $null = New-Item -ItemType Directory -Path $logs
    $run = {
        param($Label, $Tool, [string[]]$Arguments, $Timeout)
        $log = Join-Path $logs "$Label.log"
        $p = Invoke-IpeProcess -FilePath $Tool -ArgumentList $Arguments -WorkingDirectory $repo `
            -Environment $envMap -TimeoutSeconds $Timeout -LogPath $log
        if ($p.TimedOut -or $p.ExitCode -ne 0) { throw "$platform $Label failed ($($p.ExitCode)); see $log and .stderr" }
        return $log
    }
    $null = & $run 'lint' 'actionlint' @('-color=false', $plan.workflow) 60
    $events = @{}
    foreach ($event in 'pull_request', 'push')
    {
        $branch = if ($event -eq 'push') { 'main' } else { 'candidate' }
        $null = Invoke-Git $repo @('branch', '-M', $branch)
        $payload = @{ repository = @{ full_name = 'example/local-verification'; default_branch = 'main' }
            ref = "refs/heads/$branch"; after = $plan.revision }
        if ($event -eq 'pull_request')
        {
            $payload.ref = 'refs/pull/1/merge'
            $payload.action = 'synchronize'
            $payload.number = 1
            $payload.pull_request = @{ number = 1; head = @{ ref = $branch; sha = $plan.revision }
                base = @{ ref = 'main'; sha = $plan.parent } }
        }
        $file = Join-Path $logs "$event.json"
        $payload | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $file -Encoding utf8NoBOM
        $log = & $run $event 'act' @($event, '-W', $plan.workflow, '-j', $plan.job, '-P', "$platform=-self-hosted",
            '--matrix', "os:$platform", '-e', $file, '--action-cache-path', (Join-Path $Root 'act'),
            '--no-cache-server', '--rm', '--json') 1800
        $events[$event] = @(Read-IpeActResult $log $plan.job $platform $plan.steps)
        Assert-IpeWorkflowPin $repo $plan.revision $plan.tree
    }
    # The action modifies PATH only inside its job. Use the same installed CLI for follow-on checks.
    $envMap.PATH = $envMap.DOTNET_INSTALL_DIR + [IO.Path]::PathSeparator + $env:PATH
    $i = 0
    foreach ($check in $plan.checks)
    {
        $null = & $run "check-$i" 'pwsh' @('-NoProfile','-NonInteractive','-File',$check) 600
        $i++
        Assert-IpeWorkflowPin $repo $plan.revision $plan.tree
    }
    return [ordered]@{ id = $plan.id; revision = $plan.revision; tree = $plan.tree; platform = $platform
        architecture = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
        lint = 'pass'; events = $events; checks = $plan.checks; finished = [datetime]::UtcNow.ToString('o') }
}

# Run separately on each host after the workflow. A failed inspection must not erase a completed leg.
function Save-IpeWorkflowEvidence
{
    param($Payload, $Root, $Revision, $PlanId, $PhaseRoot, [string[]]$Phases = @(), [string[]]$Files = @())
    Assert-IpeAbsolutePath $Payload Payload
    Assert-IpeAbsolutePath $Root Root
    $plan = Get-Content -LiteralPath (Join-Path $Payload 'plan.json') -Raw | ConvertFrom-Json
    if ($plan.id -cne $PlanId -or $plan.revision -cne $Revision) { throw 'Workflow evidence pin mismatch' }
    $repo = Join-Path $Payload 'repo'
    Assert-IpeWorkflowPin $repo $Revision $plan.tree
    $source = Get-IpeNormalPath $Payload
    $destination = Get-IpeNormalPath $Root
    if ((Test-IpeSamePath $source $destination) -or $null -ne (ConvertTo-IpeRepoPath -Roots @($source) -Path $destination))
    {
        throw 'Keep the private archive outside the disposable payload'
    }
    if ($PhaseRoot -or $Phases.Count -or $Files.Count)
    {
        if (!$PhaseRoot -or !$Files.Count -or $Phases.Count -lt 2) { throw 'Supply PhaseRoot, at least two Phases and Files together' }
        if ($PhaseRoot -cnotmatch '^[.\w-]+(?:/[.\w-]+)*$' -or $PhaseRoot.Split('/') -contains '..') { throw 'Expected a relative phase directory' }
        foreach ($file in $Files)
        {
            if ($file -cnotmatch '^(?:[.\w-]+/)*[.\w*-]+$' -or $file.Split('/') -contains '..') { throw "Expected a relative file selector: $file" }
        }
    }

    $platform = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'macos' } else { 'local' }
    $groups = [ordered]@{}
    $logFiles = @('plan.json','logs/pull_request.json','logs/push.json')
    $labels = @('lint','pull_request','push')
    for ($i = 0; $i -lt $plan.checks.Count; $i++) { $labels += "check-$i" }
    foreach ($label in $labels) { $logFiles += "logs/$label.log", "logs/$label.log.stderr" }
    $groups.Add('logs', @{Source=$Payload; Files=$logFiles})
    foreach ($phase in $Phases)
    {
        if ($phase -cnotmatch '^[a-z][a-z0-9-]{0,29}\z') { throw "Expected a short phase label: $phase" }
        $groups.Add($phase, @{Source=(Join-Path $repo "$PhaseRoot/$phase"); Files=$Files})
    }

    $report = [System.Collections.Generic.List[string]]::new()
    $manifests = [System.Collections.Generic.List[string]]::new()
    $suites = @{}
    $failed = $false
    foreach ($name in $groups.Keys)
    {
        $group = $groups[$name]
        $found = [ordered]@{}
        foreach ($selector in $group.Files)
        {
            try
            {
                $path = Join-Path $group.Source $selector
                $matchesFound = @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($path)) -File -Force `
                    -Filter ([IO.Path]::GetFileName($path)) -ErrorAction Stop)
                if ($matchesFound.Count -ne 1) { throw "expected one file, found $($matchesFound.Count)" }
                $found.Add($selector, $matchesFound[0].FullName)
            }
            catch { $failed = $true; $report.Add("FAIL $name $selector : $($_.Exception.Message)") }
        }
        if (!$found.Count) { continue }
        try
        {
            $saved = Save-VerificationEvidence -Root $Root -Stage "$platform-$name" -Revision $Revision -Paths @($found.Values)
            $manifests.Add($saved.Manifest)
            $report.Add($saved.Manifest)
            foreach ($selector in $found.Keys)
            {
                if ($selector -notlike '*.trx') { continue }
                $suites[$selector] += @(Join-Path $saved.Directory ([IO.Path]::GetFileName($found[$selector])))
            }
        }
        catch { $failed = $true; $report.Add("FAIL $name archive: $($_.Exception.Message)") }
    }
    foreach ($selector in $suites.Keys)
    {
        if ($suites[$selector].Count -ne $Phases.Count) { continue } # Missing archives already reported.
        try
        {
            $comparison = Compare-TrxIdentity -Paths $suites[$selector]
            $report.Add("$selector : $($comparison.Report)")
        }
        catch { $failed = $true; $report.Add("FAIL $selector : $($_.Exception.Message)") }
    }
    Assert-IpeWorkflowPin $repo $Revision $plan.tree
    return [pscustomobject]@{ ExitCode = [int]$failed; Report = $report.ToArray(); Manifests = $manifests.ToArray() }
}

function Start-IpeLocalWorkflow
{
    param($Worktree, $Revision, $Workflow, $Job, [string[]]$RequiredSteps, [string[]]$Checks = @(), $Vm, $Share, $Out)
    if (!$IsMacOS) { throw 'Run the paired workflow from macOS with a running Windows Parallels VM' }
    foreach ($name in 'Worktree','Share','Out') { Assert-IpeAbsolutePath (Get-Variable $name -ValueOnly) $name }
    if ($Workflow -cnotmatch '^\.github/workflows/[\w.-]+\.ya?ml$') { throw 'Expected a repository workflow path' }
    foreach ($check in $Checks)
    {
        if ($check -cnotmatch '^(?:[\w-][\w.-]*/)*[\w-][\w.-]*\.ps1$') { throw 'Expected a relative PowerShell check path' }
    }
    $tree = (Invoke-Git $Worktree @('rev-parse','HEAD^{tree}')).StdOut.Trim()
    Assert-IpeWorkflowPin $Worktree $Revision $tree
    $null = Invoke-Git $Worktree (@('ls-files','--error-unmatch','--',$Workflow) + $Checks)
    $Out = Get-IpeNormalPath $Out
    $roots = Get-IpeWorktreeRoots $Worktree
    foreach ($root in @($roots) + @($Share))
    {
        if ((Test-IpeSamePath $root $Out) -or $null -ne (ConvertTo-IpeRepoPath -Roots @($root) -Path $Out))
        {
            throw 'Keep workflow evidence outside all worktrees and the transfer share'
        }
    }
    $shareName = Split-Path $Share -Leaf
    if ($shareName -notmatch '^[A-Za-z0-9_-]+$' -or !(Test-Path -LiteralPath $Share -PathType Container) -or
        (Get-Item -LiteralPath $Share).LinkType) { throw 'Expected a dedicated, non-linked share directory' }
    $info = Invoke-IpeProcess 'prlctl' @('list',$Vm,'-i') $Worktree 30
    $mapping = "$shareName (+) path='$Share' mode='ro'"
    if ($info.ExitCode -ne 0 -or $mapping -cnotin @($info.StdOut.Split("`n").Trim())) { throw 'Read-only VM share not confirmed' }
    if (Get-ChildItem -LiteralPath $Share -Force) { throw 'Use an empty dedicated share; check for an interrupted verification' }
    $id = [guid]::NewGuid().ToString('N').Substring(0,16)
    $parent = (Invoke-Git $Worktree @('show','-s','--format=%P','HEAD')).StdOut.Trim().Split(' ')[0]
    $plan = [ordered]@{ id = $id; revision = $Revision; tree = $tree; parent = $parent; workflow = $Workflow
        job = $Job; steps = $RequiredSteps; checks = $Checks }
    if (Test-Path -LiteralPath $Out) { throw 'Use a new evidence directory' }
    $null = New-Item -ItemType Directory -Path $Out
    $payload = Join-Path $Out 'payload'
    $null = New-Item -ItemType Directory -Path $payload
    $plan | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $payload 'plan.json') -Encoding utf8NoBOM
    $source = Join-Path $payload 'source.git'
    $null = Invoke-Git $Worktree @('clone','--quiet','--bare','--depth=1','--single-branch','--no-tags',[uri]::new($Worktree).AbsoluteUri,$source)
    $null = Invoke-Git $source @('config','--remove-section','remote.origin')
    if ((Invoke-Git $source @('rev-parse','HEAD')).StdOut.Trim() -cne $Revision) { throw 'Source moved while cloning' }
    foreach ($file in 'ipe.ps1','ipe.psm1','LocalWorkflow.ps1','WorkflowGuest.ps1')
    {
        Copy-Item -LiteralPath (Join-Path $script:ModuleRoot $file) -Destination $payload
    }
    $zip = Join-Path $Out 'transfer.zip'
    $staged = Join-Path $Share "$id.zip"
    [IO.Compression.ZipFile]::CreateFromDirectory($payload, $zip)
    $sha = (Get-FileHash -LiteralPath $zip).Hash
    $guest = "%LOCALAPPDATA%\ipe\$id"
    $bootstrap = @'
$ErrorActionPreference='Stop'; $r=Join-Path $env:LOCALAPPDATA 'ipe\@ID@'; New-Item -Type Directory -Path $r | Out-Null; Set-Location $r; Copy-Item (([string][char]92)*2+'Mac\@SHARE@\@ID@.zip') local.zip; if ((Get-FileHash local.zip).Hash -ne '@SHA@'){throw 'Transfer mismatch'}; Expand-Archive -LiteralPath local.zip -DestinationPath .; pwsh.exe -NoProfile -NonInteractive -File .\WorkflowGuest.ps1; exit $LASTEXITCODE
'@
    $bootstrap = $bootstrap.Replace('@ID@',$id).Replace('@SHARE@',$shareName).Replace('@SHA@',$sha)
    [IO.File]::Copy($zip, $staged)
    try
    {
        $win = Invoke-IpeProcess 'prlctl' @('exec',$Vm,'--current-user','powershell.exe','-NoProfile','-NonInteractive','-Command',$bootstrap) `
            $Out (4200 + 600 * $Checks.Count) -LogPath (Join-Path $Out 'windows.log')
    }
    finally { [IO.File]::Delete($staged) }
    if ($win.ExitCode -ne 0 -or $win.TimedOut) { throw "Windows verification failed; inspect $Out/windows.log, .stderr and $guest" }
    $windows = Get-Content -Raw -LiteralPath (Join-Path $Out 'windows.log') | ConvertFrom-Json
    if ($windows.id -cne $id -or $windows.revision -cne $Revision -or $windows.tree -cne $tree -or
        $windows.platform -cne 'windows-latest' -or !$windows.events.pull_request -or !$windows.events.push)
    {
        throw 'Missing or mismatched Windows evidence'
    }
    $mac = Invoke-IpeWorkflowLeg $payload
    Assert-IpeWorkflowPin $Worktree $Revision $tree
    $receipt = Join-Path $Out 'local-workflow.json'
    [ordered]@{ scope = 'local simulation only'; plan = $plan; transferSha256 = $sha; guest = $guest
        windows = $windows; macOS = $mac } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $receipt -Encoding utf8NoBOM
    return [pscustomobject]@{ ExitCode = 0; Report = @("Local simulation passed: $Revision ($tree)",
        "Windows logs: $guest\logs", "macOS logs: $payload/logs", "Evidence: $receipt") }
}
