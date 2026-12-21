# Dot-sourced by ipe.psm1. The coordinator records one billable attempt per ID.
. (Join-Path $PSScriptRoot 'ProviderUsage.ps1')

function Invoke-IpeMetricLock
{
    param([string]$Directory, [scriptblock]$Action)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $lockPath = Join-Path $Directory 'metrics.lock'
    while ($true)
    {
        try
        {
            $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
            break
        }
        catch [IO.IOException]
        {
            if ($timer.Elapsed.TotalSeconds -ge 10) { throw }
            Start-Sleep -Milliseconds 40
        }
    }
    try { & $Action (Join-Path $Directory 'metrics.jsonl') }
    finally { $lock.Dispose() }
}

function Read-IpeMetrics
{
    param($Path)
    $latest = @{}
    if ([IO.File]::Exists($Path))
    {
        foreach ($line in [IO.File]::ReadLines($Path))
        {
            $item = ConvertFrom-Json -InputObject $line -ErrorAction Stop
            if ($item.Version -ne 1 -or !$item.AttemptId) { throw "Invalid metric in $Path" }
            if ($null -ne $item.Credits)
            {
                # JSON numbers can become doubles. Compare exact decimal charges at budget boundaries.
                $item.Credits = [decimal]::Parse([string]$item.Credits, [Globalization.CultureInfo]::InvariantCulture)
            }
            Initialize-IpeUsage $item
            $latest[$item.AttemptId] = $item
        }
    }
    return $latest
}

function Add-RunMetric
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RunDir,
        [Parameter(Mandatory)][string]$AttemptId,
        [Parameter(Mandatory)][ValidateSet('Implementation','Review','Repair','RepairReview','Verification','Coordination')][string]$Operation,
        [Parameter(Mandatory)][ValidateSet('Running','Passed','Failed','Cancelled','Stopped')][string]$Outcome,
        [string]$Ticket = 'run', [string]$WorkflowId, [string]$IncludedIn,
        [string]$Profile, [string]$Model, [string]$Escalation,
        [ValidateRange(0,2147483647)][int]$Revision = 0,
        [ValidateRange(0,2147483647)][int]$Workers,
        [ValidateRange(0,2147483647)][int]$Round,
        [ValidateRange(0,2147483647)][int]$Blocking,
        [ValidateRange(0,2147483647)][int]$Advisory,
        [ValidateRange(0,2147483647)][int]$Confirmed,
        [ValidatePattern('^\d+(\.\d+)?$')][string]$Credits,
        [ValidateSet('Manual','Runtime')][string]$Source = 'Manual',
        [string]$Started, [string]$Ended, [string]$GatePath,
        [ValidateSet('kiro','pi')][string]$Harness, [string]$Engine, [string]$Role,
        [ValidatePattern('^[A-Za-z0-9._-]+$')][string]$Provider,
        [ValidatePattern('^[A-Za-z0-9._-]+$')][string]$Endpoint, [string]$Effort, [string]$UsageId,
        [ValidateSet('kiro','api','local')][string]$Billing,
        [ValidatePattern('^\d+(\.\d+)?$')][string]$ApiCost, [ValidatePattern('^[A-Z]{3}$')][string]$Currency,
        [ValidateRange(0,[long]::MaxValue)][long]$InputTokens, [ValidateRange(0,[long]::MaxValue)][long]$OutputTokens,
        [ValidateRange(0,[long]::MaxValue)][long]$CachedTokens, [ValidateRange(0,[long]::MaxValue)][long]$ReasoningTokens,
        [ValidateRange(0,[long]::MaxValue)][long]$DurationMs
    )
    $dir = (Get-Item -LiteralPath $RunDir -ErrorAction Stop).FullName
    $entry = [ordered]@{ Version = 1; Run = $dir; AttemptId = $AttemptId; Revision = $Revision
        Operation = $Operation; Ticket = $Ticket; WorkflowId = $WorkflowId; IncludedIn = $IncludedIn
        Outcome = $Outcome; Profile = $Profile; Model = $Model; Escalation = $Escalation
        Source = $Source; Recorded = [DateTimeOffset]::UtcNow.ToString('o') }
    foreach ($field in 'Credits','Workers','Round','Blocking','Advisory','Confirmed')
    {
        $entry[$field] = $PSBoundParameters[$field]
    }
    if ($null -ne $entry.Credits)
    {
        $amount = [decimal]::Parse($Credits, [Globalization.CultureInfo]::InvariantCulture)
        $entry.Credits = $amount.ToString([Globalization.CultureInfo]::InvariantCulture)
    }
    if ($GatePath)
    {
        $gate = Get-Content -LiteralPath $GatePath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $expected = if ($gate.kind -eq 'repair') { 'RepairReview' } else { 'Review' }
        if ($Operation -ne $expected -or ($gate.ticket -and $gate.ticket -ne $Ticket)) { throw 'Metric does not match exported review' }
        $entry.Blocking = @($gate.findings | Where-Object gate -eq blocking).Count
        $entry.Advisory = @($gate.findings | Where-Object gate -in advisory,deferred,'follow-up').Count
        $entry.Confirmed = @($gate.findings | Where-Object verdict -eq CONFIRMED).Count
    }
    foreach ($field in 'Started','Ended')
    {
        $entry[$field] = if ($PSBoundParameters.ContainsKey($field)) { ([DateTimeOffset]$PSBoundParameters[$field]).ToUniversalTime().ToString('o') }
    }
    if ($entry.Started -and $entry.Ended -and $entry.Ended -lt $entry.Started) { throw 'End precedes start' }
    Set-IpeProviderUsage $entry $PSBoundParameters
    Invoke-IpeMetricLock $dir {
        param($path)
        $all = Read-IpeMetrics $path
        $prior = $all[$AttemptId]
        if ($prior)
        {
            foreach ($key in 'Operation','Ticket','IncludedIn')
            {
                if ($prior.$key -ne $entry[$key]) { throw "Conflicting $key for attempt $AttemptId" }
            }
            if ($prior.Revision -ge $Revision) { return }
        }
        if ($IncludedIn -and (!$all.ContainsKey($IncludedIn) -or $all[$IncludedIn].IncludedIn -or $IncludedIn -eq $AttemptId))
        {
            throw 'IncludedIn must identify an existing top-level inclusive charge'
        }
        Assert-IpeUsageIdentity $all $entry $prior
        [IO.File]::AppendAllText($path, (ConvertTo-Json $entry -Compress) + "`n")
    }
}

function Get-IpeCreditTotal
{
    param([object[]]$Rows)
    $sum = [decimal]0
    foreach ($row in $Rows) { $sum += $row.Credits }
    return $sum
}

function Get-IpeCostSummary
{
    param([string[]]$RunDir)
    $dirs = @($RunDir | ForEach-Object { (Get-Item -LiteralPath $_ -ErrorAction Stop).FullName } | Sort-Object -Unique)
    if ($dirs.Count -gt 1)
    {
        $runs = @($dirs | ForEach-Object { Get-IpeCostSummary -RunDir $_ })
        $applicable = @($runs | Where-Object Coverage -ne 'not applicable')
        $known = @($applicable | Where-Object { $null -ne $_.Credits })
        $total = if ($known.Count) { Get-IpeCreditTotal $known } elseif (!$applicable.Count) { [decimal]0 }
        $coverage = if (!$applicable.Count) { 'not applicable' } elseif (!$known.Count) { 'unknown' } elseif ($applicable.Coverage -ne 'measured') { 'partial' } else { 'measured' }
        $report = @($runs | ForEach-Object { "$($_.Run): $($_.Report -join '; ')" })
        $report += "Recorded credits across $($runs.Count) runs: $(if ($null -ne $total) { $total } else { 'unknown' }) ($coverage)"
        $api = @(Measure-IpeApiCosts @($runs | ForEach-Object { $_.Rows }))
        foreach ($cost in $api) { $report += "Recorded $($cost.Currency) across runs: $($cost.Amount) ($($cost.Coverage))" }
        return [pscustomobject]@{ Runs = $runs; ApiCosts=$api; Credits = $total; Coverage = $coverage; Report = $report; Pause = $runs.Pause -contains $true }
    }
    $dir = $dirs[0]
    $items = Invoke-IpeMetricLock $dir { param($path) Read-IpeMetrics $path }
    $rows = @($items.Values | Where-Object { !$_.IncludedIn } | Sort-Object AttemptId)
    $api = @(Measure-IpeApiCosts $rows)
    $applicable = @($rows | Where-Object Billing -eq kiro)
    $known = @($applicable | Where-Object { $null -ne $_.Credits })
    $coverage = if ($rows.Count -and !$applicable.Count) { 'not applicable' } elseif (!$known.Count) { 'unknown' } elseif ($known.Count -lt $applicable.Count) { 'partial' } else { 'measured' }
    $credits = if ($known.Count) { Get-IpeCreditTotal $known } elseif ($coverage -eq 'not applicable') { [decimal]0 }
    $policy = @{ ReviewPercent = 40; CombinedPercent = 60; BudgetPercent = 80; BudgetCredits = $null }
    $config = Join-Path $dir 'cost.json'
    if (Test-Path -LiteralPath $config)
    {
        $settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
        foreach ($key in $settings.Keys)
        {
            if (!$policy.ContainsKey($key) -or [decimal]$settings[$key] -le 0) { throw "Invalid cost setting: $key" }
            $policy[$key] = [decimal]::Parse([string]$settings[$key], [Globalization.CultureInfo]::InvariantCulture)
        }
    }
    $resolved = @()
    $progress = 'unknown'
    $ledger = Join-Path $dir 'ledger.md'
    if (Test-Path -LiteralPath $ledger)
    {
        $table = Find-IpeLedgerTable -Text ([IO.File]::ReadAllText($ledger)) -LedgerPath $ledger
        $done = 0
        for ($i = $table.FirstRow; $i -lt $table.End; $i++)
        {
            $cells = Split-IpeTableCells $table.Segments[$i].Content
            if ($cells[1] -eq 'resolved') { $done++; $resolved += $cells[0] }
        }
        $progress = "$done/$($table.End - $table.FirstRow)"
    }
    $report = @("Credits: $(if ($null -ne $credits) { $credits } else { 'unknown' }) ($coverage, $($known.Count)/$($applicable.Count) attempts); resolved: $progress")
    foreach ($cost in $api) { $report += "API $($cost.Currency): $(if ($cost.Known) { $cost.Amount } else { 'unknown' }) ($($cost.Coverage), $($cost.Known)/$($cost.Attempts))" }
    $warnings = @()
    $pause = $false
    if ($policy.BudgetCredits -and $known.Count)
    {
        $pause = $credits -ge $policy.BudgetCredits
        if ($pause) { $warnings += 'PAUSE new paid work: recorded credits reached budget' }
        elseif ($credits * 100 -ge $policy.BudgetCredits * $policy.BudgetPercent) { $warnings += 'Budget warning threshold reached' }
    }
    $implementation = Get-IpeCreditTotal @($rows | Where-Object Operation -eq Implementation)
    $review = Get-IpeCreditTotal @($rows | Where-Object Operation -eq Review)
    $repair = Get-IpeCreditTotal @($rows | Where-Object Operation -in Repair,RepairReview)
    $ratio = $combined = $null
    if ($implementation -gt 0 -and $coverage -eq 'measured')
    {
        $ratio = 100 * $review / $implementation
        $combined = 100 * ($review + $repair) / $implementation
        if ($ratio -gt $policy.ReviewPercent) { $warnings += 'Review ratio above threshold' }
        if ($combined -gt $policy.CombinedPercent) { $warnings += 'Review + repair ratio above threshold' }
    }
    $ratios = if ($null -eq $ratio) { 'unknown' } else { '{0:N1}% / {1:N1}%' -f $ratio,$combined }
    $report += "Review / with repairs vs implementation: $ratios; escalations: $(@($rows | Where-Object Escalation).Count)"
    $totals = foreach ($op in ($known | Group-Object Operation | Sort-Object Name))
    {
        "$($op.Name)=$(Get-IpeCreditTotal $op.Group)"
    }
    if ($totals) { $report += "Known: $($totals -join ', ')" }
    $top = $null
    foreach ($group in ($known | Where-Object Ticket -ne 'run' | Group-Object Ticket))
    {
        $sum = Get-IpeCreditTotal $group.Group
        if ($null -eq $top -or $sum -gt $top) { $top = $sum; $ticket = $group.Name }
        $work = @($rows | Where-Object { $_.Ticket -eq $group.Name -and $_.Operation -eq 'Implementation' })
        if ($work.Count -and $work.Credits -notcontains $null)
        {
            $cost = Get-IpeCreditTotal $work
            if ($group.Group | Where-Object { $_.Operation -eq 'Review' -and $_.Credits -gt $cost }) { $warnings += "Review exceeds implementation: $($group.Name)" }
        }
    }
    if ($null -ne $top) { $report += "Highest recorded ticket: $ticket ($top)" }
    $report += @(Format-IpeProviderUsage $rows $resolved)
    [pscustomobject]@{ Run = $dir; ApiCosts=$api; Credits = $credits; Coverage = $coverage; ReviewPercent = $ratio; CombinedPercent = $combined
        Pause = $pause; Rows = $rows; Warnings = $warnings; Report = $report + $warnings }
}

function Export-RunReport
{
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RunDir)
    $summary = Get-IpeCostSummary $RunDir
    $lines = @('# Recorded run costs','') + @($summary.Report | ForEach-Object { "- $_" })
    $lines += @('','| Operation, profile | Attempts | Known credits | Confirmed | Credits per confirmed |','| --- | --- | --- | --- | --- |')
    foreach ($group in ($summary.Rows | Group-Object Operation,Profile | Sort-Object Name))
    {
        $rows = $group.Group
        $known = @($rows | Where-Object { $_.Billing -eq 'kiro' -and $null -ne $_.Credits })
        $total = if ($known.Count) { Get-IpeCreditTotal $known } elseif ($rows.Billing -notcontains 'kiro') { 'n/a' } else { 'unknown' }
        $confirmed = if ($rows.Confirmed -contains $null) { 'unknown' } else { ($rows | Measure-Object Confirmed -Sum).Sum }
        $rate = if ($known.Count -eq $rows.Count -and $confirmed -ne 'unknown' -and $confirmed -gt 0) { [math]::Round($total / $confirmed, 2) } else { 'n/a' }
        $lines += "| $($group.Name) | $($rows.Count) | $total ($($known.Count)/$($rows.Count)) | $confirmed | $rate |"
    }
    $path = Join-Path $summary.Run 'cost-report.md'
    [IO.File]::WriteAllLines($path, [string[]]$lines)
    return $path
}
