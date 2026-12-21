# Opt-in execution pin. No discovery, network calls or provider imports on the legacy path.
function Get-IpeExecutionRoute($Config)
{
    if (!$Config -or !$Config.Review.ContainsKey('ExecutionSha256')) { return }
    $root = $Config.Review.PolicyRoot
    $path = Join-Path $root 'execution.json'
    $bytes = [IO.File]::ReadAllBytes($path)
    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    if ($digest -ne $Config.Review.ExecutionSha256) { throw 'Execution policy changed; restore the pinned run snapshot' }
    $pin = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xfeff) | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
    if ($pin -isnot [Collections.IDictionary] -or $pin.version -ne 1 -or $pin.run_id -cnotmatch '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$' -or
        $pin.harness -cnotin 'pi','kiro' -or $pin.delegation -isnot [bool] -or !$pin.delegation) { throw 'Expected a pinned run, harness and delegation approval' }
    $expected = if ($pin.harness -ceq 'pi') { 'subagents' } else { 'run_workflow' }
    if ($pin.engine -cne $expected) { throw "Unsupported engine: expected $expected; no fallback" }
    if ((Invoke-Git -Worktree $root -Arguments @('rev-parse','--git-dir') -AllowExitCodes @(0,128)).ExitCode -eq 0) { throw 'Execution state must be outside Git' }
    if (@($pin.Keys | Where-Object { $_ -cnotin 'version','run_id','harness','engine','delegation','models' }).Count) { throw 'Unknown execution setting' }
    if (!$pin.Contains('models')) { $pin.models = $null }
    if ($pin.models -isnot [Collections.IDictionary] -or !$pin.models.Contains('default')) { throw 'Routed runs require an explicit model in models.default' }
    if ($pin.models) {
        foreach ($role in $pin.models.Keys) {
            if ($role -cnotin 'default','coordinator','implementer','repair-writer','reviewer','repair-reviewer','merger') { throw "Unknown execution role: $role" }
            $null = Resolve-IpeRole $pin $role
        }
        $null = Resolve-IpeRole $pin default
    }
    $pin.digest = $digest
    $pin.root = $root
    $pin.state = Join-Path $root 'execution'
    return $pin
}

function Resolve-IpeRole($Pin,$Role)
{
    if (!$Pin.models) { throw 'Missing execution model pin' }
    $choice = if ($Pin.models.Contains($Role)) { $Pin.models[$Role] } else { $Pin.models.default }
    if (!$choice -or $choice -isnot [Collections.IDictionary] -or $choice.endpoint -cnotmatch '^[a-zA-Z0-9._-]+$' -or
        $choice.model -cnotmatch '^[a-zA-Z0-9._/-]+(?::[A-Z0-9_-]+)?$' -or $choice.billing -cnotin 'local','api','kiro') { throw "Invalid model choice for $Role" }
    if (@($choice.Keys | Where-Object { $_ -cnotin 'model','effort','endpoint','billing' }).Count) { throw 'Use only endpoint aliases, never credentials' }
    if ($Pin.harness -ceq 'pi') {
        if ($choice.model -cnotmatch '^[a-zA-Z0-9._-]+/[a-zA-Z0-9._-][a-zA-Z0-9._/-]*(?::[A-Z0-9_-]+)?$' -or $choice.billing -eq 'kiro') { throw 'Pi needs a concrete provider/id and separate billing' }
        if ($choice.Contains('effort') -and $choice.effort -cnotin 'off','minimal','low','medium','high','xhigh','max') { throw 'Invalid Pi effort' }
    } elseif ($choice.billing -ne 'kiro' -or $choice.Contains('effort')) { throw 'Kiro workflows accept modelId only; cannot guarantee explicit effort' }
    $target = $choice.model
    if ($choice.Contains('effort')) { $target += ':' + $choice.effort }
    [ordered]@{ target=$target; endpoint=$choice.endpoint; billing=$choice.billing }
}

function Test-ExecutionRoute
{
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Worktree,[Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$RunId,[Parameter(Mandatory)][string]$Harness,
        [Parameter(Mandatory)][string]$Engine,[Parameter(Mandatory)][string[]]$Capabilities,[string]$Coordinator,[string[]]$Available=@())
    $cfg = Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath
    $route = Get-IpeExecutionRoute $cfg
    if (!$route -or $route.run_id -cne $RunId -or $route.harness -cne $Harness -or $route.engine -cne $Engine) { throw 'Runtime differs from the approved execution route' }
    # Root reports capabilities actually observed in the current session; a config cannot grant them.
    foreach ($item in 'writer','independent-review','resume','structured-results','model-pin') {
        if ($item -cnotin $Capabilities) { throw "Missing runtime capability: $item" }
    }
    if ($route.models) {
        foreach ($role in 'coordinator','implementer','reviewer','repair-writer','repair-reviewer','merger') {
            $choice = Resolve-IpeRole $route $role
            $identity = "$($choice.endpoint)=$($choice.target)"
            if ($identity -cnotin $Available) { throw "Unavailable target: $identity" }
            if ($role -eq 'coordinator' -and $Coordinator -cne $identity) { throw 'Coordinator session differs from policy' }
        }
    }
    foreach ($skill in 'implement-spec','code-review','spec-review','repo-toolkit','tdd') {
        if (!(Test-Path -LiteralPath (Join-Path $script:ModuleRoot "../../$skill/SKILL.md") -PathType Leaf)) { throw "Missing skill: $skill" }
    }
    if ($Harness -ceq 'pi') {
        foreach ($asset in 'code-review/scripts/pi-durable.js','spec-review/scripts/pi-durable.js','code-review/scripts/pi-routed.js','spec-review/scripts/Contract.ps1','spec-review/references/axes.md','spec-review/references/worker.md','code-review/references/repair-review.md') {
            if (!(Test-Path -LiteralPath (Join-Path $script:ModuleRoot "../../$asset") -PathType Leaf)) { throw "Missing Pi adapter: $asset" }
        }
    }
    else {
        foreach ($asset in 'spec-review/assets/workflows/spec-review-single.workflow.json','spec-review/assets/workflows/spec-review-dual.workflow.json','code-review/assets/workflows/code-review-repair.workflow.json','code-review/assets/workflows/code-review-8.workflow.json','code-review/assets/workflows/code-review-10.workflow.json') {
            if (!(Test-Path -LiteralPath (Join-Path $script:ModuleRoot "../../$asset") -PathType Leaf)) { throw "Missing Kiro recipe: $asset" }
        }
    }
    $null = [IO.Directory]::CreateDirectory($route.state)
    $probe = Join-Path $route.state ([guid]::NewGuid().ToString('N'))
    [IO.File]::Create($probe).Dispose()
    [IO.File]::Delete($probe)
    $marker = Join-Path $route.state 'preflight.txt'
    if (![IO.File]::Exists($marker)) { $route.digest | Out-File -LiteralPath $marker -NoClobber -NoNewline }
    Assert-IpePreflight $route
    [pscustomobject]@{ ExitCode=0; Route=$route; Report=@("$RunId $Harness/$Engine $($route.digest)","state=$($route.state)") }
}

function Assert-IpePreflight($Route)
{
    if (!$Route -or [IO.File]::ReadAllText((Join-Path $Route.state 'preflight.txt')) -cne $Route.digest) { throw 'Preflight the pinned execution route' }
}

function New-ExecutionRequest
{
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Worktree,[Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][ValidateSet('implementer','repair-writer','reviewer','repair-reviewer','merger')][string]$Role,
        [Parameter(Mandatory)][string]$Ticket,[Parameter(Mandatory)][string]$Brief,
        [Parameter(Mandatory)][string]$Base,[Parameter(Mandatory)][string]$Head,
        [string]$Profile,[string]$Axis,[string[]]$Inputs=@(),[string]$LaunchPath)
    $route = Get-IpeExecutionRoute (Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath)
    Assert-IpePreflight $route
    Assert-IpeName -Value $Ticket -Name Ticket
    if ($Base -cnotmatch '^[a-f0-9]{40}$' -or $Head -cne (Get-IpeHead $Worktree) -or
        (Invoke-Git $Worktree @('merge-base',$Base,$Head)).Lines[0] -cne $Base) { throw 'Stale request pins' }
    $id = [guid]::NewGuid().ToString('N')
    $record = [ordered]@{ version=1; request_id=$id; run_id=$route.run_id; ticket=$Ticket; role=$Role; profile=$Profile; axis=$Axis
        harness=$route.harness; engine=$route.engine; route_sha256=$route.digest; worktree=(Get-IpeNormalPath $Worktree)
        base_sha=$Base; head_sha=$Head; tree_sha=(Invoke-Git $Worktree @('rev-parse',"$Head^{tree}")).Lines[0]
        model=(Resolve-IpeRole $route $Role); launch_path=$LaunchPath; brief=$Brief; inputs=@(Get-IpeSpecInputs (@($Brief)+$Inputs)) }
    $path = Join-Path $route.state "$id.json"
    $record | ConvertTo-Json -Depth 8 | Out-File -LiteralPath $path -Encoding utf8NoBOM -NoClobber
    [pscustomobject]@{ ExitCode=0; Path=$path; Request=$record; Report=@($path) }
}

function Add-ExecutionEvent
{
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Worktree,[Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$AssignmentPath,
        [Parameter(Mandatory)][ValidateSet('pending','running','waiting','unknown','completed','failed','cancelled')][string]$State,
        [string]$Receipt,[string]$Artifact,[string]$ObservedTarget)
    $route = Get-IpeExecutionRoute (Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath)
    if (!$route) { throw 'No execution route' }
    $request = Read-IpeV2Json $AssignmentPath
    if ($request.version -ne 1 -or $request.route_sha256 -cne $route.digest -or $request.run_id -cne $route.run_id -or
        $request.request_id -cnotmatch '^[a-f0-9]{32}$' -or $request.harness -cne $route.harness -or $request.engine -cne $route.engine) { throw 'Unpinned execution request' }
    $expectedModel = Resolve-IpeRole $route $request.role
    if (!$request.model -or $request.model.target -cne $expectedModel.target -or $request.model.endpoint -cne $expectedModel.endpoint -or
        $request.model.billing -cne $expectedModel.billing) { throw 'Request model differs from execution policy' }
    $key = $request.request_id
    if (!(Test-IpeSamePath $AssignmentPath (Join-Path $route.state "$key.json")) -or !(Test-IpeSamePath $request.worktree $Worktree)) { throw 'Foreign request' }
    if ($State -eq 'pending') {
        if ((Get-IpeHead $Worktree) -cne $request.head_sha) { throw 'Candidate changed before dispatch' }
        foreach ($pin in $request.inputs) { if ((Get-IpeDigest $pin.path) -ne $pin.sha256) { throw 'Assignment input changed' } }
    }
    $launchHash = ''
    if ($request.launch_path) {
        $launchHash = Get-IpeDigest $request.launch_path
        if ($State -in 'pending','completed' -and (Invoke-Git $Worktree @('status','--porcelain','--untracked-files=no')).StdOut.Trim()) { throw 'Dirty reviewed checkout; restore exact candidate' }
        if ($State -eq 'completed' -and (Get-IpeHead $Worktree) -cne $request.head_sha) { throw 'Review candidate moved' }
    }
    $dir = Join-Path $route.state $key
    $null = [IO.Directory]::CreateDirectory($dir)
    $lock = [IO.File]::Open((Join-Path $dir 'events.lock'),'OpenOrCreate','ReadWrite','None')
    try {
        $events = @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File | Sort-Object Name)
        $previous = if ($events.Count) { Read-IpeV2Json $events[-1].FullName }
        $hash = Get-IpeDigest $AssignmentPath
        if ($previous -and $previous.launch_sha256 -cne $launchHash) { throw 'Launch changed during execution' }
        if ($previous -and $previous.assignment_sha256 -cne $hash) { throw 'Request ID reused with changed assignment' }
        if (!$previous -and $State -ne 'pending') { throw 'Record pending before dispatch' }
        if (!$Receipt -and $previous) { $Receipt = $previous.receipt }
        if ($route.harness -ceq 'kiro' -and $request.launch_path) {
            if ($Receipt -and $Receipt -cnotmatch $script:WorkflowIdPattern) { throw 'Invalid Kiro workflow receipt' }
            if ($previous -and $previous.receipt -and $Receipt -cne $previous.receipt) { throw 'Changed Kiro workflow receipt' }
            if (!$previous) {
                $outputName = switch ($request.axis) { 'repair' { 'repair-result.json' } 'audit' { 'verified.json' } default { "result-$($request.axis).json" } }
                if (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $request.launch_path) $outputName)) { throw 'Kiro result predates submission' }
            }
        }
        if ($State -in 'running','waiting','completed' -and !$Receipt) { throw 'Missing runtime receipt' }
        if ($State -eq 'completed' -and !$Artifact) { throw 'Completion requires a retained artifact' }
        if ($State -eq 'completed' -and $ObservedTarget -cne "$($request.model.endpoint)=$($request.model.target)") { throw 'Quarantine output: observed target missing or changed. Reconcile usage.' }
        $event = [ordered]@{ launch_sha256=$launchHash; observed_target=$ObservedTarget; request_id=$key; assignment_sha256=$hash; state=$State.ToLowerInvariant(); receipt=$Receipt; artifact=$Artifact
            artifact_sha256=if ($Artifact) { Get-IpeDigest $Artifact } else { '' } }
        $json = $event | ConvertTo-Json -Compress
        if ($previous -and $json -ceq ($previous | ConvertTo-Json -Compress)) { $action = 'duplicate; do not dispatch' }
        else {
            if ($previous -and ($State -eq 'pending' -or $previous.state -in 'completed','cancelled','failed')) { throw 'Cannot restart this attempt; reconcile before retry' }
            $json | Out-File -LiteralPath (Join-Path $dir ('{0:D8}.json' -f $events.Count)) -NoClobber -Encoding utf8NoBOM
            $action = if ($previous) { 'recorded' } else { 'new submission' }
        }
        [pscustomobject]@{ ExitCode=0; Event=$event; Action=$action; Report=@("$key $State $action") }
    } finally { $lock.Dispose() }
}
