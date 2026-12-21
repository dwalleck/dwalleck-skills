#Requires -Version 7.2
# Provider boundary only: callers must derive the requirement from policy and verify pins against the actual candidate.
function Assert-SpecFields
{
    param($Record, [string[]]$Fields)
    if ($Record -isnot [pscustomobject] -or $Record -is [array]) { throw 'Expected a JSON object' }
    foreach ($name in $Fields)
    {
        if ($Record.PSObject.Properties.Name -cnotcontains $name -or $Record.$name -isnot [string] -or
            [string]::IsNullOrWhiteSpace($Record.$name)) { throw "Missing or empty $name" }
    }
}

function Assert-SpecAssignment
{
    param([Parameter(Mandatory)]$Assignment)
    $a = $Assignment
    Assert-SpecFields $a assignment_id,attempt_id,profile,scope,repo_dir,patch_path,spec,impact_note
    if (($a.version -isnot [long] -and $a.version -isnot [int]) -or $a.version -ne 2) { throw 'Expected assignment version 2' }
    $axes = switch -CaseSensitive ($a.profile)
    {
        'ticket' { 'ticket' }
        'sensitive' { 'ticket'; 'correctness' }
        'foundation' { 'foundation' }
        'integration' { 'spec'; 'standards' }
        default { throw 'Unknown profile' }
    }
    $lists = @('required_axes','assigned_axes','tickets','decisions','evidence')
    if ($a.profile -eq 'foundation') { $lists += 'downstream' }
    if ($a.profile -eq 'integration')
    {
        $lists += 'standards'
        Assert-SpecFields $a tooling
    }
    foreach ($key in $lists)
    {
        if ($a.$key -isnot [array] -or (!$a.$key.Count -and $key -notin 'decisions','standards')) { throw "Invalid $key list" }
        foreach ($value in $a.$key)
        {
            if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) { throw "Invalid $key entry" }
        }
    }
    if ($a.required_axes.Count -ne @($axes).Count -or ($a.required_axes -join ',') -cne ($axes -join ',')) { throw 'Incorrect required axes' }
    if ($a.assigned_axes.Count -eq 1)
    {
        if ($a.required_axes -cnotcontains $a.assigned_axes[0]) { throw 'Unknown assigned axis' }
    }
    elseif ($a.assigned_axes.Count -ne 2 -or ($a.assigned_axes -join ',') -cne ($axes -join ',')) { throw 'Invalid assigned axes' }
    Assert-SpecFields $a.candidate base_sha,head_sha,tree_sha,patch_sha256
    foreach ($field in 'base_sha','head_sha','tree_sha')
    {
        if ($a.candidate.$field -cnotmatch '^[a-f0-9]{40}$') { throw "Invalid $field" }
    }
    if ($a.candidate.patch_sha256 -cnotmatch '^[a-f0-9]{64}$') { throw 'Invalid patch digest' }
}

function Assert-SpecResult
{
    param([Parameter(Mandatory)]$Assignment, [Parameter(Mandatory)][string]$Axis, [Parameter(Mandatory)]$Result, [switch]$ClassifyIncomplete)
    Assert-SpecAssignment $Assignment
    $r = $Result
    Assert-SpecFields $r assignment_id,attempt_id,profile,axis,status
    if (($r.version -isnot [long] -and $r.version -isnot [int]) -or $r.version -ne 2) { throw 'Expected result version 2' }
    foreach ($key in 'assignment_id','attempt_id','profile')
    {
        if ($r.$key -cne $Assignment.$key) { throw "Mismatched $key" }
    }
    if ($Assignment.assigned_axes -cnotcontains $Axis -or $r.axis -cne $Axis) { throw 'Mismatched axis' }
    Assert-SpecFields $r.candidate base_sha,head_sha,tree_sha,patch_sha256
    foreach ($field in 'base_sha','head_sha','tree_sha','patch_sha256')
    {
        if ($r.candidate.$field -cne $Assignment.candidate.$field) { throw "Mismatched $field" }
    }
    $incomplete = $r.status -ceq 'incomplete' -and $r.reason -is [string] -and ![string]::IsNullOrWhiteSpace($r.reason)
    if (!$incomplete -and ($r.status -cne 'complete' -or $r.reason -isnot [string] -or $r.reason.Length)) { throw 'Invalid completion status or reason' }
    if ($r.findings -isnot [array]) { throw 'Expected a findings array' }
    if (@($r.PSObject.Properties).Count -ne 9 -or @($r.candidate.PSObject.Properties).Count -ne 4) { throw 'Unexpected result metadata' }
    foreach ($finding in $r.findings)
    {
        $fields = 'category','verdict','location','requirement','scenario','evidence'
        Assert-SpecFields $finding $fields
        if (@($finding.PSObject.Properties).Count -ne $fields.Count -or
            $finding.category -cnotin 'correctness','acceptance','scope','evidence','standard','smell','risk','test-coverage' -or
            $finding.verdict -cnotin 'CONFIRMED','PLAUSIBLE','ADVISORY') { throw 'Invalid finding' }
        if ($finding.category -eq 'smell' -and ($Axis -ne 'standards' -or $finding.verdict -ne 'ADVISORY')) { throw 'Invalid smell finding' }
    }
    if ($ClassifyIncomplete) { return $r.status }
    if ($incomplete) { throw 'Incomplete review' }
}
