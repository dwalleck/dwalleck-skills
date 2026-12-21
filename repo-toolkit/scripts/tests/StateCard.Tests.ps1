# Self-tests for the run registry, the compaction state card, the compaction note, Update-Ledger -OpenFindings and the
# implement-spec hook files. Every test uses a temp registry (-RegistryPath or IPE_RUN_REGISTRY), never the default.

$script:CardSessionA = 'sess_11111111-2222-4333-8444-555555555555'
$script:CardSessionB = 'sess_aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
$script:CardUnregistered = 'sess_00000000-0000-0000-0000-000000000000'
$script:CardBaseSha = '6b8dbb2c1ca0f30594a27fb7cfc6e862d535feaf'
$script:CardTipSha = '56dee4a0023abdb94760f640ddbe506588e03586'
$script:CardHeadSha = '0bd3c915e976522d4f2d40edd56575aafdf8eff6'
$script:CardResolvedSha = 'e9d4f604a6a557034e4ccc23a2df42493c3524f2'

function Get-TestStateCardLedger
{
    # A run ledger with header bullets, a ticket table with an Open findings column, decisions and notes.
    param([int]$ExtraDecisions = 0, [int]$DecisionLength = 60)

    $lines = [System.Collections.Generic.List[string]]@(
        '# Run ledger: demo'
        ''
        '- Rules: `rules.md`.'
        '- Integration branch `demo/integration`, worktree `C:\wt\demo-integration`.'
        "- Integration base: ``$script:CardBaseSha`` (``origin/demo``)."
        "- Integration tip: ``$script:CardTipSha`` (demo-01 resolved)."
        '- Frontier: 02, 03.'
        '- Verification window: reserved for demo-02.'
        ''
        '## Tickets'
        ''
        '| # | State | Worktree / branch | Source HEAD | Workflows | Sessions | Open findings | Notes |'
        '|---|---|---|---|---|---|---|---|'
        "| demo-01 | resolved | demo-01 / demo/01 | $script:CardResolvedSha | impl wf_0000000000000001 | sess_x | | merged |"
        "| demo-02 | in review | demo-02 / demo/02 | $script:CardHeadSha | impl wf_00000000000000a1; review-r1 wf_00000000000000a2; fix-r1 wf_00000000000000a3; review-r2 wf_00000000000000a4; fix-r2 wf_00000000000000a5 | sess_22222222-3333-4444-8555-666666666666 | r2:C02, r2:C07 | launched; review r1 done; fixed C01; review r2 launched on $script:CardTipSha...$script:CardHeadSha |"
        '| demo-03 | not started | | | | | | blocked by 02 |'
        ''
        '## Decisions'
        ''
        '- demo-D1 (user): the remote is origin.'
        '- demo-D2 (user): keep the shared account.'
        '- demo-D3 (user; supersedes demo-D1): the remote is upstream.'
    )
    for ($i = 0; $i -lt $ExtraDecisions; $i++)
    {
        $lines.Add("- demo-D$($i + 10) (user): " + ('long decision text ' * 40).Substring(0, $DecisionLength))
    }

    $lines.AddRange([string[]]@(
            ''
            '## Notes'
            ''
            '- 2026-12-17: main checkout seeded.'
            ''
            '## Later'
            ''
            'tail text'
            ''
        ))
    return $lines -join "`r`n"
}

function New-TestStateCardRun
{
    # Writes ledger, rules and handoff into Directory and registers SessionA for them in Directory\registry.json.
    param([Parameter(Mandatory)][string]$Directory, [int]$ExtraDecisions = 0, [int]$DecisionLength = 60)

    $ledger = Join-Path $Directory 'ledger.md'
    Write-TestBytes -Path $ledger -Text (Get-TestStateCardLedger -ExtraDecisions $ExtraDecisions -DecisionLength $DecisionLength) -Bom
    Write-TestBytes -Path (Join-Path $Directory 'rules.md') -Text "# Rules`r`n`r`nRules version: 2.2 (from RULES-BASE 2.2)`r`nModel: ``claude-opus-5.5```r`n"
    Write-TestBytes -Path (Join-Path $Directory 'handoff.md') -Text "# Handoff`r`n"
    $registry = Join-Path $Directory 'registry.json'
    [void](Register-Run -LedgerPath $ledger -Session $script:CardSessionA -RegistryPath $registry)
    return [pscustomobject]@{ Ledger = $ledger; Registry = $registry }
}

function Get-TestCardEnvironment
{
    param([Parameter(Mandatory)][string]$Registry)

    return @{ IPE_RUN_REGISTRY = $Registry; KIRO_SESSION_ID = $null }
}

function Test-StateCardRegisterRunAddsSessionsOnceAndRemovesTheRun
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $ledger = Join-Path $dir 'ledger.md'
        Write-TestBytes -Path $ledger -Text (Get-TestStateCardLedger)
        $registry = Join-Path $dir 'state\active-runs.json'
        $first = Register-Run -LedgerPath $ledger -Session $script:CardSessionA -RegistryPath $registry
        Assert-Equal 0 $first.ExitCode
        Assert-Contains ($first.Report -join "`n") 'registered'
        [void](Register-Run -LedgerPath $ledger -Session $script:CardSessionA -RegistryPath $registry)
        [void](Register-Run -LedgerPath ($ledger.ToUpperInvariant()) -Session $script:CardSessionB -RegistryPath $registry)

        $bytes = [System.IO.File]::ReadAllBytes($registry)
        Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'the registry has a BOM'
        $data = [System.IO.File]::ReadAllText($registry) | ConvertFrom-Json
        Assert-Equal 1 @($data.runs).Count
        Assert-Equal @($script:CardSessionA, $script:CardSessionB) @($data.runs[0].sessions)
        Assert-Equal $ledger $data.runs[0].ledger
        Assert-Equal (Join-Path $dir 'rules.md') $data.runs[0].rules
        Assert-Equal (Join-Path $dir 'handoff.md') $data.runs[0].handoff
        $raw = [System.IO.File]::ReadAllText($registry)
        Assert-True ($raw -match '"updated_utc": "\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"') "updated_utc in '$raw'"
        Assert-Equal 0 @(Get-ChildItem -LiteralPath (Split-Path -Parent $registry) -Filter '*.tmp').Count

        $other = Join-Path $dir 'other\ledger.md'
        Write-TestBytes -Path $other -Text (Get-TestStateCardLedger)
        [void](Register-Run -LedgerPath $other -Session $script:CardSessionA -RegistryPath $registry -RulesPath (Join-Path $dir 'r.md') -HandoffPath (Join-Path $dir 'h.md'))
        $data = [System.IO.File]::ReadAllText($registry) | ConvertFrom-Json
        Assert-Equal 2 @($data.runs).Count
        Assert-Equal (Join-Path $dir 'r.md') $data.runs[1].rules
        $raw = [System.IO.File]::ReadAllText($registry)
        Assert-Equal 2 ([regex]::Matches($raw, '"updated_utc": "\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"').Count) " (an earlier run's updated_utc changed form: $raw)"

        $removed = Register-Run -LedgerPath $ledger -Remove -RegistryPath $registry
        Assert-Equal 0 $removed.ExitCode
        $data = [System.IO.File]::ReadAllText($registry) | ConvertFrom-Json
        Assert-Equal 1 @($data.runs).Count
        Assert-Equal $other $data.runs[0].ledger
        $again = Register-Run -LedgerPath $ledger -Remove -RegistryPath $registry
        Assert-Contains ($again.Report -join "`n") 'nothing removed'

        [void](Register-Run -LedgerPath $other -Remove -RegistryPath $registry)
        $data = [System.IO.File]::ReadAllText($registry) | ConvertFrom-Json
        Assert-Equal 0 @($data.runs).Count
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-StateCardRegisterRunRefusesBadSessionIdsAndMissingLedgers
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $ledger = Join-Path $dir 'ledger.md'
        Write-TestBytes -Path $ledger -Text (Get-TestStateCardLedger)
        $registry = Join-Path $dir 'active-runs.json'
        foreach ($bad in @('sess_123', 'SESS_11111111-2222-4333-8444-555555555555', 'sess_11111111-2222-4333-8444-55555555555G', "$($script:CardSessionA)`n", '11111111-2222-4333-8444-555555555555'))
        {
            Assert-Throws { Register-Run -LedgerPath $ledger -Session $bad -RegistryPath $registry } -ErrorId 'Ipe.BadArguments' -MessageLike '*is not a Kiro session id*' | Out-Null
        }

        Assert-Throws { Register-Run -LedgerPath (Join-Path $dir 'missing.md') -Session $script:CardSessionA -RegistryPath $registry } -ErrorId 'Ipe.BadArguments' -MessageLike '*does not exist*' | Out-Null
        Assert-Throws { Register-Run -LedgerPath 'ledger.md' -Session $script:CardSessionA -RegistryPath $registry } -ErrorId 'Ipe.RelativePath' | Out-Null
        Assert-Throws { Register-Run -LedgerPath $ledger -Session $script:CardSessionA -RegistryPath 'runs.json' } -ErrorId 'Ipe.RelativePath' | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $registry)) 'a refused registration wrote the registry'
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-StateCardKeepsEveryShaAndListsOnlyTicketsInFlight
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $run = New-TestStateCardRun -Directory $dir
        $result = Get-StateCard -Session $script:CardSessionA -RegistryPath $run.Registry
        Assert-Equal 0 $result.ExitCode
        $card = $result.Card
        Assert-True ($card.Length -le 3000) "card is $($card.Length) characters"
        foreach ($sha in @($script:CardBaseSha, $script:CardTipSha, $script:CardHeadSha))
        {
            Assert-Contains $card $sha
        }

        Assert-NotContains $card $script:CardResolvedSha ' (a resolved row is on the card)'
        Assert-NotContains $card 'demo-03:' ' (a not-started row is on the card)'
        Assert-Contains $card "implement-spec state card ("
        Assert-Contains $card "root session $($script:CardSessionA)"
        Assert-Contains $card 'Rules version: 2.2 (from RULES-BASE 2.2); Model: claude-opus-5.5'
        Assert-Contains $card "ledger: $($run.Ledger)"
        Assert-Contains $card '- Integration branch `demo/integration`'
        Assert-Contains $card '- Frontier: 02, 03.'
        Assert-Contains $card '- Verification window: reserved for demo-02.'
        Assert-Contains $card '- demo-02: in review; worktree demo-02 / demo/02;'
        Assert-Contains $card 'workflows: fix-r1 wf_00000000000000a3; review-r2 wf_00000000000000a4; fix-r2 wf_00000000000000a5'
        Assert-NotContains $card 'wf_00000000000000a2' ' (more than the last 3 workflows)'
        Assert-Contains $card 'open findings: r2:C02, r2:C07'
        Assert-Contains $card 'notes: fixed C01; review r2 launched on'
        Assert-NotContains $card 'notes: launched' ' (more than the last 2 notes)'
        Assert-Contains $card '- demo-D1 (user): the remote is origin. (superseded by demo-D3)'
        Assert-Contains $card '- demo-D3 (user; supersedes demo-D1): the remote is upstream.'
        Assert-Contains $card "handoff: $(Join-Path $dir 'handoff.md') (written "
        Assert-Contains $card 'Re-read in full before acting:'
        Assert-Contains $card 'SKILL.md ("Watching the run", "Relaying decisions")'
        Assert-Contains $card 'PROMPTS.md "Ticket review" (demo-02)'
        Assert-Equal $result.Card ($result.Report -join "`n")
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-StateCardWithThirtyLongDecisionsStaysUnderTheLimitAndKeepsTheShas
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $run = New-TestStateCardRun -Directory $dir -ExtraDecisions 30 -DecisionLength 300
        $card = (Get-StateCard -Session $script:CardSessionA -RegistryPath $run.Registry).Card
        Assert-True ($card.Length -le 3000) "card is $($card.Length) characters"
        foreach ($sha in @($script:CardBaseSha, $script:CardTipSha, $script:CardHeadSha))
        {
            Assert-Contains $card $sha
        }

        Assert-Contains $card 'Decisions: demo-D1 (superseded by demo-D3), demo-D2, demo-D3, demo-D10,'
        Assert-Contains $card 'demo-D39'
        Assert-NotContains $card 'long decision text' ' (decision summaries kept over the limit)'

        foreach ($max in @(1200, 700, 400))
        {
            $lines = @((Get-StateCard -Session $script:CardSessionA -RegistryPath $run.Registry -MaxChars $max).Report)
            $length = 0
            foreach ($line in $lines)
            {
                $length += $line.Length + 2
            }

            Assert-True ($length -le $max) "card with -MaxChars $max printed $length characters"
            $marker = [array]::IndexOf([string[]]$lines, "$([char]0x2026) card truncated; read the ledger")
            Assert-True ($marker -ge 0) "card with -MaxChars $max has no truncation marker"
            if ($max -eq 1200)
            {
                # The handoff line and the re-read list are kept after the marker; ticket lines are cut first.
                $reread = [array]::IndexOf([string[]]$lines, 'Re-read in full before acting:')
                Assert-True ($reread -gt $marker) "card with -MaxChars 1200 lost the re-read list: $($lines -join ' | ')"
                Assert-True ($lines[$marker + 1].StartsWith('handoff: ', [System.StringComparison]::Ordinal)) "the handoff line does not follow the marker: $($lines -join ' | ')"
            }

            $text = $lines -join "`n"
            foreach ($sha in @($script:CardBaseSha, $script:CardTipSha, $script:CardHeadSha))
            {
                if ($text.Contains($sha.Substring(0, 7)))
                {
                    Assert-Contains $text $sha " (a SHA was cut at -MaxChars $max)"
                }
            }
        }
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-StateCardPrintsNothingForAnUnregisteredSessionThroughTheEntryPoint
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $run = New-TestStateCardRun -Directory $dir
        $bytes = [System.IO.File]::ReadAllBytes($run.Ledger)
        $parsed = Invoke-IpePrivate -ScriptBlock { ConvertFrom-IpeHookInput -Text 'not json' }
        Assert-Equal $null $parsed.SessionId
        $parsed = Invoke-IpePrivate -ScriptBlock { param($id) ConvertFrom-IpeHookInput -Text ('{"hook_event_name":"PostCompact","session_id":"' + $id + '","message_count":12}') } -ArgumentList @($script:CardSessionA)
        Assert-Equal $script:CardSessionA $parsed.SessionId
        Assert-Equal '12' $parsed.MessageCount

        $cwd = (Split-Path -Parent $run.Ledger).Replace('\', '\\')
        $unregistered = '{"hook_event_name":"PostCompact","cwd":"' + $cwd + '","session_id":"' + $script:CardUnregistered + '"}'
        $registered = '{"hook_event_name":"PostCompact","cwd":"' + $cwd + '","session_id":"' + $script:CardSessionA + '"}'
        Use-TestEnvironment -Variables (Get-TestCardEnvironment -Registry $run.Registry) -ScriptBlock {
            $out = @($unregistered | & $script:PwshPath -NoProfile -File $script:IpeEntryPath Get-StateCard -Stdin)
            Assert-Equal 0 $LASTEXITCODE
            Assert-Equal 0 @($out | Where-Object { $_ }).Count ' (an unregistered session got output)'
            $out = @($unregistered | & $script:PwshPath -NoProfile -File $script:IpeEntryPath Write-CompactionNote -Stdin)
            Assert-Equal 0 $LASTEXITCODE
            Assert-Equal 0 @($out | Where-Object { $_ }).Count ' (an unregistered session got a compaction note)'
            $out = @('' | & $script:PwshPath -NoProfile -File $script:IpeEntryPath Get-StateCard -Stdin)
            Assert-Equal 0 $LASTEXITCODE
            Assert-Equal 0 @($out | Where-Object { $_ }).Count ' (empty stdin got output)'

            $out = @($registered | & $script:PwshPath -NoProfile -File $script:IpeEntryPath Get-StateCard -Stdin)
            Assert-Equal 0 $LASTEXITCODE
            Assert-Contains ($out -join "`n") $script:CardHeadSha
        }

        Assert-Equal $bytes ([System.IO.File]::ReadAllBytes($run.Ledger))
        $missing = Get-StateCard -Session $script:CardUnregistered -RegistryPath (Join-Path $dir 'no-registry.json')
        Assert-Equal 0 $missing.ExitCode
        Assert-Equal 0 @($missing.Report).Count
        Write-TestBytes -Path (Join-Path $dir 'broken.json') -Text '{ not json'
        $broken = Get-StateCard -Session $script:CardSessionA -RegistryPath (Join-Path $dir 'broken.json')
        Assert-Equal 0 @($broken.Report).Count

        Remove-Item -LiteralPath $run.Ledger
        $gone = Get-StateCard -Session $script:CardSessionA -RegistryPath $run.Registry
        Assert-Equal 0 $gone.ExitCode
        Assert-Equal 1 @($gone.Report).Count
        Assert-Contains $gone.Report[0] $run.Ledger
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-StateCardCompactionNoteAppendsOneNotesLineAndKeepsEveryOtherByte
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $run = New-TestStateCardRun -Directory $dir
        $before = [System.IO.File]::ReadAllText($run.Ledger)
        $hook = '{"hook_event_name":"PreCompact","session_id":"' + $script:CardSessionA + '","reason":"auto","message_count":42,"compaction_id":"c-1"}'
        Use-TestEnvironment -Variables (Get-TestCardEnvironment -Registry $run.Registry) -ScriptBlock {
            $out = @($hook | & $script:PwshPath -NoProfile -File $script:IpeEntryPath Write-CompactionNote -Stdin)
            Assert-Equal 0 $LASTEXITCODE
            Assert-Equal @('implement-spec root session: in the summary keep every commit ID, decision ID, finding ID and workflow id verbatim, plus the rules version and model; never shorten a SHA.') @($out | Where-Object { $_ })
        }

        $bytes = [System.IO.File]::ReadAllBytes($run.Ledger)
        Assert-True ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) 'the BOM was dropped'
        $after = [System.IO.File]::ReadAllText($run.Ledger)
        $anchor = "- 2026-12-17: main checkout seeded.`r`n"
        $at = $before.IndexOf($anchor) + $anchor.Length
        Assert-Equal $before.Substring(0, $at) $after.Substring(0, $at)
        Assert-Equal $before.Substring($at) $after.Substring($after.Length - ($before.Length - $at))
        $inserted = $after.Substring($at, $after.Length - $before.Length)
        Assert-True ($inserted -match "^- \d{4}-\d\d-\d\d \d\d:\d\dZ: root session $($script:CardSessionA) compacted \(reason auto, 42 messages, compaction c-1\)\.\r\n\z") "inserted '$inserted'"

        $plain = Join-Path $dir 'plain.md'
        Write-TestBytes -Path $plain -Text "# Ledger`n`n| # | State |`n|---|---|`n| 01 | active |"
        [void](Register-Run -LedgerPath $plain -Session $script:CardSessionB -RegistryPath $run.Registry)
        $result = Write-CompactionNote -Session $script:CardSessionB -RegistryPath $run.Registry
        Assert-Equal 0 $result.ExitCode
        $text = [System.IO.File]::ReadAllText($plain)
        Assert-True ($text -match "^# Ledger\n\n\| # \| State \|\n\|---\|---\|\n\| 01 \| active \|\n\n## Notes\n\n- .+compacted \(reason unknown, unknown messages, compaction unknown\)\.\n\z") "ledger without Notes became '$text'"

        Remove-Item -LiteralPath $plain
        $failed = Write-CompactionNote -Session $script:CardSessionB -RegistryPath $run.Registry 2>$null
        Assert-Equal 0 $failed.ExitCode
        Assert-Equal 1 @($failed.Report).Count
        $none = Write-CompactionNote -Session $script:CardUnregistered -RegistryPath $run.Registry
        Assert-Equal 0 @($none.Report).Count
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-UpdateLedgerWritesOpenFindingsAndSkipsALedgerWithoutTheColumn
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $path = Join-Path $dir 'ledger.md'
        Write-TestBytes -Path $path -Text (Get-TestStateCardLedger) -Bom
        $before = @([System.IO.File]::ReadAllText($path) -split "`r`n")
        $result = Update-Ledger -LedgerPath $path -Ticket 'demo-02' -OpenFindings 'r3:C01'
        Assert-Equal 0 $result.ExitCode
        $after = @([System.IO.File]::ReadAllText($path) -split "`r`n")
        $index = [array]::IndexOf($before, ($before | Where-Object { $_ -like '| demo-02 *' } | Select-Object -First 1))
        $expected = [string[]]$before.Clone()
        $expected[$index] = $before[$index].Replace('| r2:C02, r2:C07 |', '| r3:C01 |')
        Assert-Equal $expected $after
        Assert-Throws { Update-Ledger -LedgerPath $path -Ticket 'demo-02' -OpenFindings "a`nb" } -ErrorId 'Ipe.BadArguments' -MessageLike '*-OpenFindings must be a single line*' | Out-Null

        $plain = Join-Path $dir 'plain.md'
        Write-TestBytes -Path $plain -Text "| # | State | Notes |`r`n|---|---|---|`r`n| 01 | active | x |`r`n" -Bom
        $bytes = [System.IO.File]::ReadAllBytes($plain)
        $skipped = Update-Ledger -LedgerPath $plain -Ticket '01' -OpenFindings 'r1:C01'
        Assert-Equal 0 $skipped.ExitCode
        Assert-Equal $bytes ([System.IO.File]::ReadAllBytes($plain))
        Assert-Contains $skipped.Report "open findings not recorded: the ledger table has no 'Open findings' column"
        $both = Update-Ledger -LedgerPath $plain -Ticket '01' -OpenFindings 'r1:C01' -Note 'y'
        Assert-Contains $both.Report "open findings not recorded: the ledger table has no 'Open findings' column"
        Assert-Equal "| # | State | Notes |`r`n|---|---|---|`r`n| 01 | active | y |`r`n" ([System.IO.File]::ReadAllText($plain).TrimStart([char]0xFEFF))
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-RunActivityIsReadOnlyAndReportsPinsErrorsAndVerifierStatus
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $ledger = Join-Path $dir 'ledger.md'
        $transcript = Join-Path $dir 'transcript.log'
        $registry = Join-Path $dir 'registry.json'
        Write-TestBytes -Path $ledger -Text "# Ledger`n`n- workflow wf_1111111111111111 started`n"
        Write-TestBytes -Path $transcript -Text "2026-12-17T10:00:00Z open verifier sub-agent wf_2222222222222222 status running`n2026-12-17T10:01:00Z throttle retry`n2026-12-17T10:02:00Z error: worker failed`n"
        [void](Register-Run -LedgerPath $ledger -Session $script:CardSessionA -RegistryPath $registry -RulesPath (Join-Path $dir 'rules.md') -HandoffPath (Join-Path $dir 'handoff.md'))
        $beforeLedger = [System.IO.File]::ReadAllBytes($ledger)
        $beforeTranscript = [System.IO.File]::ReadAllBytes($transcript)
        $result = Get-RunActivity -LedgerPath $ledger -TranscriptPath $transcript -RegistryPath $registry
        Assert-Equal 0 $result.ExitCode
        Assert-Equal 1 $result.ThrottleCount
        Assert-Equal 1 $result.ErrorCount
        Assert-Contains $result.Report (('rules=' + (Join-Path $dir 'rules.md')))
        Assert-Contains $result.Report (('handoff=' + (Join-Path $dir 'handoff.md')))
        Assert-Contains ($result.Report -join "`n") 'wf_2222222222222222 status=running'
        Assert-Contains ($result.Report -join "`n") 'throttle_evidence:'
        Assert-Contains ($result.Report -join "`n") 'error_evidence:'
        Assert-Equal $beforeLedger ([System.IO.File]::ReadAllBytes($ledger))
        Assert-Equal $beforeTranscript ([System.IO.File]::ReadAllBytes($transcript))
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-RunActivityReportsTerminalVerifiersSeparatelyAndKeepsLatestStatus
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $ledger = Join-Path $dir 'ledger.md'
        $transcript = Join-Path $dir 'transcript.log'
        Write-TestBytes -Path $ledger -Text '# Ledger`n'
        Write-TestBytes -Path $transcript -Text "open verifier sub-agent wf_3333333333333333 status running`ncompleted verifier sub-agent wf_3333333333333333`nopen verifier sub-agent wf_4444444444444444 status running`ncompleted verifier sub-agent wf_4444444444444444 status completed`nrunning verifier sub-agent wf_5555555555555555`n"

        $result = Get-RunActivity -LedgerPath $ledger -TranscriptPath $transcript
        $text = $result.Report -join "`n"
        Assert-True $result.OpenVerifierSubagents.Contains('wf_5555555555555555') 'latest running verifier was not open'
        Assert-True (-not $result.OpenVerifierSubagents.Contains('wf_3333333333333333')) 'completed verifier remained open'
        Assert-True $result.TerminalVerifierSubagents.Contains('wf_3333333333333333') 'completed verifier was not terminal'
        Assert-True $result.TerminalVerifierSubagents.Contains('wf_4444444444444444') 'explicit terminal verifier was not terminal'
        Assert-Contains $text 'open_verifier_subagents:'
        Assert-Contains $text 'wf_5555555555555555 status=running'
        Assert-NotContains $text 'wf_3333333333333333 status=running'
        Assert-Contains $text 'terminal_verifier_subagents:'
        Assert-Contains $text 'wf_3333333333333333 status=completed'
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-RunActivityLabelsMissingOptionalDataUnknown
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $ledger = Join-Path $dir 'ledger.md'
        Write-TestBytes -Path $ledger -Text '# Ledger`n'
        $missingTranscript = Join-Path $dir 'missing-transcript.log'
        $result = Get-RunActivity -LedgerPath $ledger -TranscriptPath $missingTranscript -RegistryPath (Join-Path $dir 'missing-registry.json')
        $text = $result.Report -join "`n"
        Assert-Contains $text 'activity_sources='
        Assert-Contains $text 'missing_activity_sources=transcript:'
        Assert-Contains $text 'run_registry=unknown'
        Assert-Contains $text 'open_verifier_subagents=unknown'
        Assert-Contains $text 'last_transcript_activity_utc=unknown'
        Assert-Contains $text 'recent_activity=unknown'
    }
    finally
    {
        Remove-TempDir $dir
    }
}

function Test-StateCardHookFilesParseAndRunQuietlyForAnUnregisteredSession
{
    Import-IpeForTest
    $dir = New-TempDir
    try
    {
        $hooksDir = [System.IO.Path]::GetFullPath((Join-Path $script:ScriptsRoot '..\..\implement-spec\hooks'))
        $expected = @{
            'implement-spec-postcompact.json' = @{ Trigger = 'PostCompact'; Matcher = $null; Command = 'Get-StateCard' }
            'implement-spec-precompact.json' = @{ Trigger = 'PreCompact'; Matcher = '^auto$'; Command = 'Write-CompactionNote' }
        }
        $registry = Join-Path $dir 'registry.json'
        foreach ($name in $expected.Keys)
        {
            $file = Join-Path $hooksDir $name
            Assert-True (Test-Path -LiteralPath $file -PathType Leaf) "missing $file"
            $data = [System.IO.File]::ReadAllText($file) | ConvertFrom-Json
            Assert-Equal 'v1' $data.version
            Assert-Equal 1 @($data.hooks).Count
            $hook = @($data.hooks)[0]
            Assert-True ([bool]$hook.name -and [bool]$hook.description) "$name has no name or description"
            Assert-Equal $expected[$name].Trigger $hook.trigger
            $matcher = $hook.PSObject.Properties['matcher']
            if ($null -eq $expected[$name].Matcher)
            {
                Assert-Equal $null $matcher " ($name has a matcher)"
            }
            else
            {
                Assert-Equal $expected[$name].Matcher $matcher.Value
            }

            Assert-Equal 30 $hook.timeout
            Assert-Equal 'command' $hook.action.type
            $command = [string]$hook.action.command
            Assert-Equal "pwsh -NoProfile -File ""<repo-toolkit scripts dir>\ipe.ps1"" $($expected[$name].Command) -Stdin" $command

            $resolved = $command.Replace('<repo-toolkit scripts dir>', $script:ScriptsRoot)
            $tokens = @([regex]::Matches($resolved, '"[^"]*"|\S+') | ForEach-Object { $_.Value.Trim('"') })
            Assert-Equal 'pwsh' $tokens[0]
            # The hook template is Windows-formatted; compare the resolved filesystem path on either host.
            Assert-Equal $script:IpeEntryPath (Convert-Path -LiteralPath $tokens[3])
            $stdin = '{"hook_event_name":"' + $hook.trigger + '","session_id":"' + $script:CardUnregistered + '","reason":"auto"}'
            Use-TestEnvironment -Variables (Get-TestCardEnvironment -Registry $registry) -ScriptBlock {
                $out = @($stdin | & $script:PwshPath @($tokens | Select-Object -Skip 1))
                Assert-Equal 0 $LASTEXITCODE " ($name)"
                Assert-Equal 0 @($out | Where-Object { $_ }).Count " ($name printed output for an unregistered session)"
            }
        }

        Assert-True (-not (Test-Path -LiteralPath $registry)) 'a hook wrote the registry'
    }
    finally
    {
        Remove-TempDir $dir
    }
}
