function Test-MetricsTotalsAndThresholds
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        Set-Content (Join-Path $dir 'ledger.md') "| # | State |`n| --- | --- |`n| 01 | resolved |`n| 02 | active |"
        Set-Content (Join-Path $dir 'cost.json') '{"BudgetCredits": 200}'
        Add-RunMetric $dir a Implementation Passed -Credits 100 -Ticket 01
        Add-RunMetric $dir b Review Passed -Credits 45 -Ticket 01 -Profile ticket -Confirmed 2 -Blocking 2
        Add-RunMetric $dir c Repair Failed -Credits 10 -Ticket 01
        Add-RunMetric $dir d RepairReview Cancelled -Credits 8 -Ticket 01
        $s = Get-RunSummary -RunDir $dir
        Assert-Equal 163 $s.Credits
        Assert-Equal 45 $s.ReviewPercent
        Assert-Equal 63 $s.CombinedPercent
        Assert-Equal 3 $s.Warnings.Count
        Assert-True (!$s.Pause)
        Assert-True ($s.Report[0] -match '1/2')
        $path = Export-RunReport $dir
        $text = Get-Content $path -Raw
        Assert-True ($text -match '22[.,]5')
        Assert-Equal $text (Get-Content (Export-RunReport $dir) -Raw)
        Add-RunMetric $dir e Coordination Passed -Credits 37
        Assert-True (Get-RunSummary -RunDir $dir).Pause
    }
    finally { Remove-TempDir $dir }
}

function Test-MetricsReplayAndReconciliation
{
    Import-IpeForTest
    $dir = New-TempDir
    $other = New-TempDir
    try
    {
        Assert-Equal 'unknown' (Get-RunSummary -RunDir $dir,$other).Coverage
        Add-RunMetric $dir a Review Running -Ticket 01
        Add-RunMetric $dir child Review Passed -IncludedIn a -Credits 2
        Add-RunMetric $dir b Review Failed -Ticket 01 -Credits 2.5
        $s = Get-RunSummary -RunDir $dir
        Assert-Equal 'partial' $s.Coverage
        Assert-Equal 2.5 $s.Credits
        Assert-True ($null -eq $s.ReviewPercent)
        1..2 | ForEach-Object { Add-RunMetric $dir a Review Passed -Ticket 01 -Revision 1 -Credits 3.25 }
        Add-RunMetric $dir a Review Running -Ticket 01
        Assert-Equal 4 @(Get-Content (Join-Path $dir 'metrics.jsonl')).Count
        Add-RunMetric $other a Review Passed -Ticket 01 -Credits 10
        $s = Get-RunSummary -RunDir $dir,$other,$dir
        Assert-Equal 2 $s.Runs.Count
        Assert-Equal 15.75 $s.Credits
        Assert-Equal 'measured' $s.Coverage
        Assert-True (!$s.Pause)
    }
    finally { Remove-TempDir $dir; Remove-TempDir $other }
}

function Test-MetricsCliGateAndBoundary
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $gate = Join-Path $dir '1.gate.json'
        Set-Content $gate '{"kind":"full","ticket":"07","findings":[{"verdict":"CONFIRMED","gate":"blocking"},{"verdict":"PLAUSIBLE","gate":"deferred"}]}'
        & $script:PwshPath -NoProfile -File $script:IpeEntryPath Add-RunMetric -RunDir $dir -AttemptId wf1 -Operation Review -Outcome Passed -GatePath $gate -Ticket 07 -Credits 0.4
        Assert-Equal 0 $LASTEXITCODE
        Add-RunMetric $dir wf2 Implementation Passed -Credits 1 -Ticket 07
        Add-RunMetric $dir wf3 RepairReview Passed -Credits 0.2 -Ticket 07
        $s = Get-RunSummary -RunDir $dir
        Assert-Equal 0 $s.Warnings.Count
        Assert-Equal 1 $s.Rows[0].Confirmed
        Assert-Equal 1 $s.Rows[0].Blocking
        Assert-Equal 1 $s.Rows[0].Advisory
        Set-Content (Join-Path $dir 'cost.json') '{"BudgetCredits":2,"ReviewPercent":39,"CombinedPercent":59}'
        $s = Get-RunSummary -RunDir $dir
        Assert-Equal 3 $s.Warnings.Count
        Assert-True (!$s.Pause)
    }
    finally { Remove-TempDir $dir }
}

function Test-MetricsParallelWriters
{
    Import-IpeForTest
    $dir = New-TempDir
    $modulePath = $script:IpeModulePath
    try
    {
        1..12 | ForEach-Object -Parallel {
            Import-Module $using:modulePath -DisableNameChecking
            Add-RunMetric $using:dir "attempt-$_" Implementation Passed -Credits 1
            Add-RunMetric $using:dir common Review Passed -Credits 0
        } -ThrottleLimit 4
        $s = Get-RunSummary -RunDir $dir
        Assert-Equal 13 $s.Rows.Count
        Assert-Equal 12 $s.Credits
        Assert-Equal 0 $s.ReviewPercent
    }
    finally { Remove-TempDir $dir }
}
