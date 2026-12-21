function Test-ProviderUsageMixed
{
    Import-IpeForTest
    $dir = New-TempDir
    try {
        Set-Content (Join-Path $dir 'cost.json') '{"BudgetCredits":5}'
        Set-Content (Join-Path $dir 'ledger.md') "| # | State |`n|---|---|`n| 07 | resolved |"
        Add-RunMetric $dir old Review Passed -Ticket 07 -Credits 4
        Add-RunMetric $dir child Review Passed -Ticket 07 -Credits 2 -IncludedIn old
        Add-RunMetric $dir retry Review Failed -Ticket 07 -Credits 1
        $local = @{ Harness='pi'; Engine='subagents'; Role='implementer'; Provider='splash'; Endpoint='mac'; Billing='local'; Ticket='07' }
        Add-RunMetric $dir writer Implementation Passed @local -InputTokens 140 -CachedTokens 30 -OutputTokens 25 -ReasoningTokens 10 -Started '2026-01-02T00:00:00Z' -Ended '2026-01-02T00:00:03Z'
        $api = @{ Harness='pi'; Role='reviewer'; Provider='cloud'; Billing='api'; Currency='USD'; UsageId='r-1'; Ticket='07' }
        Add-RunMetric $dir api Review Running @api
        $s = Get-RunSummary -RunDir $dir
        Assert-Equal 5 $s.Credits
        Assert-True $s.Pause
        Assert-Equal 'unknown' $s.ApiCosts[0].Coverage
        Assert-Equal 'measured' $s.Coverage
        Assert-Equal 3000 ($s.Rows | Where-Object AttemptId -eq writer).DurationMs
        1..2 | ForEach-Object { Add-RunMetric $dir api Review Passed @api -Revision 1 -ApiCost 0.25 }
        Assert-Throws { Add-RunMetric $dir duplicate Review Passed @api -ApiCost 0.25 } -MessageLike '*Duplicate provider*'
        Assert-Throws { Add-RunMetric $dir invalid Review Passed @api -IncludedIn old } -MessageLike '*combine billing*'
        $s = Get-RunSummary -RunDir $dir
        Assert-Equal 0.25 $s.ApiCosts[0].Amount
        Assert-Equal 4 $s.Rows.Count
        Assert-True $s.Pause
        Assert-Contains ($s.Report -join "`n") 'Recorded USD per resolved ticket: 0.25'
        Assert-Contains (Get-Content (Export-RunReport $dir) -Raw) 'InputTokens=140'
    } finally { Remove-TempDir $dir }
}

function Test-ProviderUsageLocalOnly
{
    Import-IpeForTest
    $dir = New-TempDir
    try {
        $local = @{ Harness='pi'; Role='reviewer'; Provider='local'; Billing='local' }
        Add-RunMetric $dir a Review Passed @local
        $s = Get-RunSummary -RunDir $dir
        Assert-Equal 0 $s.Credits
        Assert-Equal 'not applicable' $s.Coverage
        Assert-Equal 0 $s.ApiCosts.Count
        Assert-Throws { Add-RunMetric $dir b Review Passed @local -Credits 1 } -MessageLike '*Local inference*'
        Add-RunMetric $dir hosted Review Passed
        Assert-Equal 'unknown' (Get-RunSummary -RunDir $dir).Coverage
    } finally { Remove-TempDir $dir }
}
