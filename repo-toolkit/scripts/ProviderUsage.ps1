# Normalize old v1 rows in memory only. Missing measurements stay null, not zero.
function Initialize-IpeUsage($Row)
{
    if (!$Row.PSObject.Properties['Billing']) {
        foreach ($key in 'Harness','Engine','Role','Provider','Endpoint','Effort','UsageId','Currency','ApiCost','InputTokens','OutputTokens','CachedTokens','ReasoningTokens','DurationMs') {
            $Row | Add-Member -NotePropertyName $key -NotePropertyValue $null
        }
        $Row | Add-Member -NotePropertyName Billing -NotePropertyValue 'kiro'
    }
    if ($null -ne $Row.ApiCost) { $Row.ApiCost = [decimal]::Parse([string]$Row.ApiCost,[Globalization.CultureInfo]::InvariantCulture) }
}

function Set-IpeProviderUsage($Entry,$Values)
{
    $fields = 'Billing','Harness','Engine','Role','Provider','Endpoint','Effort','UsageId','Currency','ApiCost','InputTokens','OutputTokens','CachedTokens','ReasoningTokens','DurationMs'
    if (!@($fields | Where-Object { $Values.ContainsKey($_) }).Count) { return }
    foreach ($field in $fields) { $Entry[$field] = $Values[$field] }
    if (!$Entry.Billing -or !$Entry.Harness -or !$Entry.Provider -or !$Entry.Role) { throw 'Supply Billing, Harness, Provider and Role together' }
    if (($Entry.Billing -eq 'kiro') -ne ($Entry.Harness -eq 'kiro')) { throw 'Pi must not use Kiro billing' }
    if ($Entry.Billing -eq 'api') {
        if ($Entry.Currency -cnotmatch '^[A-Z]{3}$' -or $null -ne $Entry.Credits) { throw 'API rows require Currency and cannot include Kiro credits' }
        if ($null -ne $Entry.ApiCost) {
            $culture = [Globalization.CultureInfo]::InvariantCulture
            $Entry.ApiCost = [decimal]::Parse($Entry.ApiCost,$culture).ToString($culture)
        }
    } elseif ($Entry.Currency -or $null -ne $Entry.ApiCost) { throw 'Only API rows can carry hosted charges' }
    if ($Entry.Billing -eq 'local') {
        if ($null -ne $Entry.Credits -and [decimal]$Entry.Credits -ne 0) { throw 'Local inference cannot consume Kiro credits' }
        $Entry.Credits = '0'
    }
    if ($Entry.Started -and $Entry.Ended -and $null -eq $Entry.DurationMs) {
        $Entry.DurationMs = [long](([DateTimeOffset]$Entry.Ended)-([DateTimeOffset]$Entry.Started)).TotalMilliseconds
    }
}

function Assert-IpeUsageIdentity($All,$Entry,$Prior)
{
    $billing = if ($Entry.Contains('Billing')) { $Entry.Billing } else { 'kiro' }
    if ($Prior -and $Prior.Billing -ne $billing) { throw 'Attempt billing cannot change' }
    if ($Entry.IncludedIn -and $All[$Entry.IncludedIn].Billing -ne $billing) { throw 'Cannot combine billing units' }
    if (!$Entry.Contains('Billing')) {
        if ($Prior -and $Prior.Harness) { throw 'Repeat provider metadata on revisions' }
        return
    }
    if ($Prior) {
        foreach ($key in 'Harness','Engine','Role','Provider','Endpoint','Model','Effort','UsageId','Currency') {
            if ($Prior.$key -and $Prior.$key -cne $Entry[$key]) { throw "Changed $key for attempt" }
        }
    }
    if ($Entry.IncludedIn -and ($All[$Entry.IncludedIn].Provider -cne $Entry.Provider -or $All[$Entry.IncludedIn].Currency -cne $Entry.Currency)) { throw 'Foreign inclusive charge' }
    if ($Entry.UsageId -and !$Entry.IncludedIn) {
        foreach ($row in $All.Values) {
            if (!$row.IncludedIn -and $row.AttemptId -ne $Entry.AttemptId -and $row.Provider -ceq $Entry.Provider -and $row.UsageId -ceq $Entry.UsageId) { throw 'Duplicate provider charge' }
        }
    }
}

function Measure-IpeApiCosts($Rows)
{
    foreach ($group in ($Rows | Where-Object Billing -eq api | Group-Object Currency | Sort-Object Name)) {
        $measured = @($group.Group | Where-Object { $null -ne $_.ApiCost })
        $total = [decimal]0
        foreach ($row in $measured) { $total += $row.ApiCost }
        [pscustomobject]@{ Currency=$group.Name; Amount=if ($measured.Count) { $total }; Known=$measured.Count; Attempts=$group.Count
            Coverage=if (!$measured.Count) { 'unknown' } elseif ($measured.Count -lt $group.Count) { 'partial' } else { 'measured' } }
    }
}

function Format-IpeProviderUsage($Rows,$Resolved)
{
    if (!@($Rows | Where-Object Harness).Count) { return }
    foreach ($group in ($Rows | Group-Object Ticket,Role,Provider,Operation | Sort-Object Name)) {
        $parts = @()
        foreach ($field in 'Credits','InputTokens','OutputTokens','CachedTokens','ReasoningTokens','DurationMs') {
            $sum = [decimal]0; $count = 0
            foreach ($row in $group.Group) { if ($null -ne $row.$field) { $sum += $row.$field; $count++ } }
            if ($count) { $parts += "$field=$sum ($count/$($group.Count))" }
        }
        foreach ($cost in Measure-IpeApiCosts $group.Group) { $parts += "$($cost.Currency)=$($cost.Amount) ($($cost.Coverage))" }
        "$($group.Name): $($group.Count) attempts; $($parts -join '; ')"
    }
    $merged = @($Rows | Where-Object { $_.Ticket -ne 'run' -and $_.Ticket -in $Resolved })
    $tickets = @($merged | Select-Object -ExpandProperty Ticket -Unique)
    "Resolved tickets with recorded attempts: $($tickets.Count); outstanding or unattributed attempts: $($Rows.Count-$merged.Count)"
    if ($tickets.Count) {
        $kiro = @($merged | Where-Object Billing -eq kiro)
        if ($kiro.Count -and $kiro.Credits -notcontains $null) { "Recorded Kiro credits per resolved ticket: $((Get-IpeCreditTotal $kiro)/$tickets.Count)" }
        foreach ($cost in Measure-IpeApiCosts $merged) {
            if ($cost.Coverage -eq 'measured') { "Recorded $($cost.Currency) per resolved ticket: $($cost.Amount/$tickets.Count)" }
        }
    }
}
