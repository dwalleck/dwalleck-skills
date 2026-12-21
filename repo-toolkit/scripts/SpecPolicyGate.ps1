# Trusted coordinator decisions live outside the product tree and outside worker output directories.
function Assert-IpeFinalEvidence($Policy,$Tree,$Head,$Config)
{
    $dirty = Get-IpeDirtyPaths -Worktree $Tree -Config $Config -NoOptionalLocks
    if (@(Get-IpeReusableDirtyPaths -Paths $dirty -Config $Config).Count) { throw 'Candidate worktree changed after verification' }
    $manifest = $Policy.manifest
    if ((Get-IpeDigest $manifest) -ne $Policy.manifest_sha256) { throw 'Changed verification manifest' }
    $m = Read-IpeV2Json $manifest
    if ($m.revision -cne $Head -or $m.files -isnot [array] -or !$m.files.Count) { throw 'Stale verification manifest' }
    $check = $null
    foreach ($file in $m.files)
    {
        if ($file.name -match '[/\\:]') { throw 'Unsafe verification path' }
        $path = Join-Path (Split-Path -Parent $manifest) $file.name
        if ((Get-IpeDigest $path) -ne $file.sha256) { throw "Changed evidence $path" }
        if ($file.name -eq 'last-full-check.json') { $check = Read-IpeV2Json $path }
    }
    if (!$check -or $check.result -ne 'pass' -or $check.head -cne $Head -or !(Test-IpeSamePath $Tree $check.tree) -or
        $check.dirtyPaths -isnot [array] -or @(Get-IpeReusableDirtyPaths -Paths $check.dirtyPaths -Config $Config).Count) { throw 'Missing or failed candidate full check' }
    $live = Join-Path $Tree $Config.LogDir 'last-full-check.json'
    if ((Get-IpeDigest $live) -ne (Get-IpeDigest (Join-Path (Split-Path -Parent $manifest) 'last-full-check.json'))) { throw 'Verification record superseded' }
}

function Test-ReviewGate
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$ReviewDir,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Base,
        [Parameter(Mandatory)][string]$Head,
        [Parameter(Mandatory)][ValidateSet('ticket','foundation','final')][string]$Checkpoint,
        [string]$FollowUpTicket, [string]$ConfigPath
    )
    try
    {
        Assert-IpeName -Value $Id -Name Id
        $cfg = Resolve-IpeConfig -Worktree $Worktree -ConfigPath $ConfigPath
        $root = $cfg.Review.PolicyRoot
        if (!$root -or !(Test-IpeSamePath $ReviewDir (Join-Path $root 'reviews' $Id))) { throw 'Wrong review directory or missing Review.PolicyRoot' }
        $p = Read-IpeV2Json (Join-Path $root "$Id.json")
        if ($p.version -ne 2 -or $p.checkpoint -cne $Checkpoint -or $p.ticket_id -cne $Id -or $p.base_sha -cne $Base -or $p.head_sha -cne $Head -or
            $p.rounds -isnot [array] -or !$p.rounds.Count -or $p.actions -isnot [array] -or $p.require_follow_up -isnot [bool]) { throw 'Incorrect or stale checkpoint policy' }
        if ($Checkpoint -eq 'ticket' -and $p.minimum_profile -cnotin 'ticket','none','sensitive') { throw 'Wrong ticket profile' }
        if ($Checkpoint -eq 'foundation' -and $p.minimum_profile -cne 'foundation') { throw 'Wrong foundation profile' }
        if ($Checkpoint -eq 'final' -and $p.minimum_profile -eq 'foundation') { throw 'Foundation cannot authorize release' }
        if ($Base -cnotmatch '^[a-f0-9]{40}$' -or $Head -cnotmatch '^[a-f0-9]{40}$' -or (Get-IpeHead -Worktree $Worktree) -cne $Head -or
            (Invoke-Git -Worktree $Worktree -Arguments @('merge-base',$Base,$Head)).Lines[0] -cne $Base) { throw 'Synchronize and review the committed candidate before release' }
        $files = @(Get-ChildItem -LiteralPath $ReviewDir -Filter '*.gate.json' -File)
        if ($files.Count -ne $p.rounds.Count) { throw 'Missing or unexpected round' }
        $route = Get-IpeExecutionRoute $cfg
        if ($route -and $route.run_id -cne $p.run_id) { throw 'Wrong execution run' }
        $settings = Get-IpeSpecSettings $cfg
        $open = @{}; $known = @{}; $seen = @{}; $coverage = @(); $failed = 0; $followUp = $false
        $mixed = $Checkpoint -eq 'final' -and $p.minimum_profile -eq 'integration'
        if ($mixed -and $p.require_sensitive -isnot [bool]) { throw 'Final integration policy must specify require_sensitive' }
        $sensitive = $null; $decisions = @{}; $repairCount = 0
        $anchor = $null; $current = $null; $pending = $null; $priorDigest = $null
        foreach ($action in $p.actions)
        {
            if (!$action.decision_id -or [string]::IsNullOrWhiteSpace($action.reason) -or $action.action -cnotin 'promote','dispose','reassess' -or
                $action.after_round -isnot [long] -or $action.after_round -lt 1 -or $action.after_round -gt $files.Count) { throw 'Invalid decision or effective round' }
        }
        for ($n = 1; $n -le $files.Count; $n++)
        {
            $file = Join-Path $ReviewDir "$n.gate.json"
            $digest = Get-IpeDigest $file
            if ($digest -ne $p.rounds[$n-1]) { throw "Unpinned gate round $n" }
            $record = Read-IpeV2Json $file
            if ($record.version -ne 2 -or $record.round -ne $n -or $seen.ContainsKey($record.run_dir)) { throw 'Foreign, duplicate or legacy round' }
            $seen[$record.run_dir] = $true
            $g = Get-IpeV2Round $record.run_dir $n $Id
            if (($route -and $g['route_sha256'] -cne $route.digest) -or (!$route -and $g.Contains('route_sha256'))) { throw 'Round used another execution route' }
            $g.report_sha256 = Get-IpeDigest (Join-Path $ReviewDir "$n.md")
            if (($g | ConvertTo-Json -Depth 12 -Compress) -cne ($record | ConvertTo-Json -Depth 12 -Compress) -or !(Test-IpeSamePath $g.source $Worktree)) { throw "Stale round $n" }
            if ($g.kind -eq 'spec')
            {
                if ($g.policy.run_id -cne $p.run_id -or $g.policy.ticket_id -cne $Id -or ($settings | ConvertTo-Json -Compress) -cne ($g.settings | ConvertTo-Json -Compress)) { throw 'Foreign scope or changed settings' }
                if ($pending -and $current -cne $g.head) { throw 'Escalation must cover the repaired candidate' }
                if ($pending -eq 'new-seam' -and $g.profile -ne 'sensitive') { throw 'New public seam requires sensitive coverage' }
                if ($anchor -and $anchor.profile -eq 'sensitive' -and $g.profile -ne 'sensitive')
                {
                    # A seam at a non-ticket checkpoint needs both risk coverage and its own axes on the same pin.
                    if ($g.profile -cnotin 'foundation','integration' -or $g.head -cne $current -or $g.base -cne $anchor.base) { throw 'Cannot reduce sensitive coverage' }
                }
                if ($g.profile -eq 'none' -and ($files.Count -ne 1 -or $p.reason -cne $g.policy.reason -or $p.decision_id -cne $g.policy.decision_id)) { throw 'Exemption not authorized' }
                if ($g.profile -eq 'sensitive') { $sensitive = $g }
                $pending = $null; $anchor = $g; $current = $g.head; $coverage = @()
            }
            elseif ($g.kind -eq 'repair')
            {
                if ($failed -ge 2) { throw 'Reassessment required before another repair' }
                if (!$anchor -or $pending -or $g.prior_gate -ne $priorDigest -or $g.base -cne $current -or $g.base -ceq $g.head -or
                    $g.repair_count -ne (1 + $repairCount) -or (Compare-Object @($open.Values) $g.checks.id -CaseSensitive)) { throw 'Repair does not cover the exact outstanding IDs and prior round' }
                if ((Invoke-Git -Worktree $Worktree -Arguments @('merge-base',$g.base,$g.head)).Lines[0] -cne $g.base) { throw 'Repair base is not an ancestor' }
                foreach ($c in $g.checks) { if ($c.verdict -eq 'RESOLVED') { $open.Remove($c.id) } }
                $outside = @((Get-IpeV2Paths $Worktree $g.base $g.head) | Where-Object { $_ -cnotin $anchor.reviewed_files })
                $pending = $g.escalation
                if (!$pending -and ($outside.Count -or $g.limited)) { $pending = 'expanded' }
                $current = $g.head
            }
            elseif (!$anchor -or $g.head -cne $current -or $g.base -cne $anchor.base) { throw 'An audit supplements but cannot replace required coverage' }
            if ($g.kind -ne 'audit')
            {
                $coverage += @{ Round=$n; Name=$file; Exclude=@(); PatchLimited=$g.limited; Record=[pscustomobject]@{ kind=$g.kind; review=[pscustomobject]@{ source_tree=$Worktree; base_sha=$g.base; head_sha=$g.head } } }
            }
            foreach ($f in $g.findings)
            {
                if ($f.category -eq 'test-coverage') { $followUp = $true }
                $known[$f.id] = $f.gate
                if ($f.gate -in 'blocking','decide') { $open[$f.id] = $f.id }
            }
            $repairCount = $g.repair_count
            if ($g.kind -eq 'repair' -and $open.Count) { $failed++ }
            # Apply decisions at the recorded boundary, never to previously completed checks.
            foreach ($action in $p.actions)
            {
                if ($action.after_round -ne $n) { continue }
                if ($action.action -ceq 'reassess')
                {
                    if (($failed -lt 2 -and $repairCount -lt 2) -or $action.decision_id -cnotmatch '-D[0-9]+$' -or $decisions.ContainsKey($action.decision_id)) { throw 'Invalid repair reassessment' }
                    $decisions[$action.decision_id] = $true
                    $failed = 0; $repairCount = 0
                    continue
                }
                $key = $action.id
                if ($key -cnotin $known.Keys) { throw 'Unknown finding or duplicate action' }
                if ($action.action -ceq 'promote' -and $known[$key] -in 'advisory','decide') { $open[$key] = $key }
                elseif ($action.action -ceq 'dispose' -and $known[$key] -eq 'decide' -and $open.ContainsKey($key)) { $open.Remove($key) }
                else { throw "Invalid action on $key" }
                $known.Remove($key)
            }
            $priorDigest = $digest
        }
        if (!$anchor -or $pending -or $anchor.base -cne $Base -or $current -cne $Head) { throw 'Missing current full profile coverage' }
        $paths = Get-IpeV2Paths $Worktree $Base $Head
        if ($mixed)
        {
            $protected = @($paths | Where-Object { Test-IpeReviewExcluded $_ $settings.sensitive })
            if (($p.require_sensitive -or $protected.Count -or $sensitive) -and
                (!$sensitive -or $sensitive.base -cne $Base -or $sensitive.head -cne $Head -or $anchor.head -cne $Head)) { throw 'Mixed final requires sensitive and integration coverage on the authorized pins' }
        }
        $reason = if ($anchor.profile -eq 'none') { $p.reason }
        $floor = $p | Select-Object version,run_id,ticket_id,minimum_profile,decision_id,reason,base_sha,head_sha
        $null = Resolve-IpeSpecPolicy $floor $settings $anchor.profile $reason $paths $Base $Head
        Assert-IpeReviewCoversMerge -Rounds $coverage -SourceTree $Worktree -IntegrationTip $Base -SourceHead $Head -ReviewCleanMerges
        if ($FollowUpTicket -match '[\r\n]') { throw 'Expected a single tracker reference' }
        if ($failed -ge 2 -or $open.Count -or ($followUp -and $p.require_follow_up -and [string]::IsNullOrWhiteSpace($FollowUpTicket)))
        {
            $why = if ($failed -ge 2) { 'Pause for reassessment after two failed repairs' } elseif ($open.Count) { 'Unresolved findings' } else { 'Missing tracker follow-up' }
            throw (New-IpeErrorRecord -ErrorId Ipe.ReviewGateOpen -Message "${why}: $($open.Values -join ', ')")
        }
        if ($Checkpoint -ne 'foundation') { Assert-IpeFinalEvidence $p $Worktree $Head $cfg }
        $tree = (Invoke-Git -Worktree $Worktree -Arguments @('rev-parse',"$Head^{tree}")).Lines[0]
        $label = if ($anchor.profile -eq 'none') { 'authorized exemption' } else { $anchor.profile }
        [pscustomobject]@{ Tree=$tree; Report="review gate: pass (v2 $label, $Head)"; ExitCode=0 }
    }
    catch
    {
        if ((Get-IpeErrorId $_) -eq 'Ipe.ReviewGateOpen') { throw }
        throw (New-IpeErrorRecord -ErrorId Ipe.ReviewGateInvalid -Message "Invalid v2 evidence: $($_.Exception.Message)")
    }
}
