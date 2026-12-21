# Self-tests for Prepare-Review. Every test uses a temp repo, a temp -StateRoot and a temp -KiroHome, and the real
# code-review skill of this checkout as -SkillDir.
Set-StrictMode -Version Latest

$script:ReviewSkillDir = Join-Path (Split-Path -Parent (Split-Path -Parent $script:ScriptsRoot)) 'code-review'
$script:ReviewTemplateData = $null

function New-ReviewFixture
{
    # A repo with a base commit (src/a.txt, src/b.txt) and a head commit that changes src/a.txt and adds
    # package-lock.json, plus a rules file with a Model line, an impact note and an evidence file.
    if (-not $script:ReviewTemplateData)
    {
        $r = New-TempRepo
        Write-TestBytes -Path (Join-Path $r 'src\a.txt') -Text "one`n"
        Write-TestBytes -Path (Join-Path $r 'src\b.txt') -Text "two`n"
        New-TempCommit -Repo $r -Message 'base'
        $b = @(Invoke-TestGit -Repo $r -Arguments @('rev-parse', 'HEAD'))[0]
        Write-TestBytes -Path (Join-Path $r 'src\a.txt') -Text "one changed`n"
        Write-TestBytes -Path (Join-Path $r 'package-lock.json') -Text "{}`n"
        New-TempCommit -Repo $r -Message 'ticket'
        $h = @(Invoke-TestGit -Repo $r -Arguments @('rev-parse', 'HEAD'))[0]
        $script:ReviewTemplateData = @{ Path = $r; Base = $b; Head = $h }
    }

    $repo = New-TempDir
    Copy-Directory $script:ReviewTemplateData.Path $repo
    $dir = New-TempDir
    $rules = Join-Path $dir 'rules.md'
    Write-TestBytes -Path $rules -Text "# Rules`n`nRules version: 2.2`nModel: ``claude-test-model```n"
    $impact = Join-Path $dir 'impact.md'
    Write-TestBytes -Path $impact -Text "Changes a.txt only.`n"
    $evidence = Join-Path $dir 'focused.txt'
    Write-TestBytes -Path $evidence -Text "passed`n"
    $report = Join-Path $dir 'report.md'
    Write-TestBytes -Path $report -Text "# Review`n`n## medium-1:C1`n"
    return @{
        Dir = $dir
        Repo = $repo
        RepoName = [System.IO.Path]::GetFileName($repo)
        Base = $script:ReviewTemplateData.Base
        Head = $script:ReviewTemplateData.Head
        Rules = $rules
        Impact = $impact
        Evidence = $evidence
        Report = $report
        StateRoot = Join-Path $dir 'state'
        KiroHome = Join-Path $dir 'kiro'
    }
}

function Remove-ReviewFixture
{
    param([hashtable]$Fixture)

    if ($Fixture)
    {
        Remove-TempDir $Fixture.Repo
        Remove-TempDir $Fixture.Dir
    }
}

function Invoke-TestPrepareReview
{
    param([Parameter(Mandatory)][hashtable]$Fixture, [Parameter(Mandatory)][hashtable]$Arguments)

    $all = @{ Worktree = $Fixture.Repo; SkillDir = $script:ReviewSkillDir; KiroHome = $Fixture.KiroHome; StateRoot = $Fixture.StateRoot } + $Arguments
    return Use-TestEnvironment -Variables @{ IPE_CONFIG = $null } -ScriptBlock { Prepare-Review @all }
}

function Read-TestJson
{
    param([Parameter(Mandatory)][string]$Path)

    return ([System.IO.File]::ReadAllText($Path) | ConvertFrom-Json)
}

function New-TestRepairCommit
{
    # Commits a repair on top of the fixture head and returns its sha.
    param([Parameter(Mandatory)][hashtable]$Fixture, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)

    Write-TestBytes -Path (Join-Path $Fixture.Repo $Path) -Text $Text
    New-TempCommit -Repo $Fixture.Repo -Message 'repair'
    return @(Invoke-TestGit -Repo $Fixture.Repo -Arguments @('rev-parse', 'HEAD'))[0]
}

function New-TestPriorReview
{
    param([Parameter(Mandatory)][hashtable]$Fixture)

    $prior = Invoke-TestPrepareReview -Fixture $Fixture -Arguments @{ Base = $Fixture.Base; Head = $Fixture.Head; Label = 'prior'; Scope = 'ticket criteria' }
    Write-TestBytes -Path $Fixture.Report -Text "# Review

- Run: $($prior.RunDir)
"
    return $prior.RunDir
}

function Test-PrepareReviewWritesAFullMediumReview
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $result = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{
            Base = $fixture.Base; Head = $fixture.Head; Label = 't01'; Scope = 'ticket 01 criteria'; Ticket = 'T-01: docs\01.md'
            Spec = 'docs\spec.md'; Rules = $fixture.Rules; ImpactNote = $fixture.Impact; Evidence = @($fixture.Evidence)
        }
        Assert-Equal 0 $result.ExitCode
        $runDir = $result.RunDir
        Assert-True ($runDir.StartsWith((Join-Path $fixture.StateRoot "$($fixture.RepoName)-branch-t01-"), [System.StringComparison]::Ordinal)) "run dir $runDir"
        Assert-True (Test-Path -LiteralPath (Join-Path $runDir 'candidates') -PathType Container) 'no candidates folder'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $runDir 'diff.full.patch'))) 'diff.full.patch written without excludes'
        $diff = [System.IO.File]::ReadAllText((Join-Path $runDir 'diff.patch'))
        Assert-Contains $diff 'diff --git a/src/a.txt b/src/a.txt'
        Assert-Contains $diff 'package-lock.json'

        $instructions = [System.IO.File]::ReadAllText((Join-Path $runDir 'instructions.md'))
        Assert-Contains $instructions "Rules: $($fixture.Rules)."
        Assert-Contains $instructions "Impact note: $($fixture.Impact). Evidence: $($fixture.Evidence)."
        Assert-Contains $instructions "Integration base: $($fixture.Base). Reviewed head: $($fixture.Head). Source tree: $($fixture.Repo)."
        Assert-Contains $instructions 'Scope: ticket 01 criteria.'
        Assert-Contains $instructions 'Challenge the impact note against affected callers and requirements'
        $contextPath = Join-Path $runDir 'context.md'
        Assert-True (Test-Path -LiteralPath $contextPath -PathType Leaf) 'no bounded context'
        $context = [System.IO.File]::ReadAllText($contextPath)
        Assert-Contains $context "source_tree: $($fixture.Repo)"
        Assert-Contains $context "base_sha: $($fixture.Base)"
        Assert-Contains $context "head_sha: $($fixture.Head)"
        Assert-Contains $context "diff_path: $(Join-Path $runDir 'diff.patch')"
        Assert-Contains $context "rules_path: $($fixture.Rules)"
        Assert-NotContains $context 'Rules version:' 'the bounded context copied orchestration rules'

        $params = Read-TestJson (Join-Path $runDir 'params.json')
        Assert-Equal 'code-review-8' $params.recipe
        Assert-Equal 'medium' $params.level
        Assert-Equal "3+5 angles $([char]0x2192) 1-vote verify" $params.pipeline
        Assert-Equal 'precision' $params.verify_policy
        Assert-Equal 6 $params.candidate_cap
        Assert-Equal 'all' $params.findings_cap
        Assert-Equal 'branch' $params.target_kind
        Assert-Equal $fixture.Base $params.base_sha
        Assert-Equal $fixture.Head $params.head_sha
        Assert-Equal (Join-Path $runDir 'context.md') $params.context_path
        Assert-Equal 2 $params.diff.files_total
        Assert-Equal $null $params.diff.full_path
        Assert-Equal $null $params.escalation
        Assert-Equal $true $params.repo_matches_head
        Assert-Contains @($params.notes) "Diff base: $($fixture.Base)."

        $launch = Read-TestJson (Join-Path $runDir 'launch.json')
        Assert-Equal (Join-Path $fixture.KiroHome 'workflows\code-review-8.workflow.json') $launch.workflowPath
        Assert-Equal "code-review-medium-$($fixture.RepoName)-t01" $launch.runLabel
        Assert-Equal 'claude-test-model' $launch.modelId
        $names = @($launch.inputs.PSObject.Properties.Name)
        Assert-Equal @('skill_dir', 'run_dir', 'repo_dir', 'diff_path', 'instructions_path', 'context_path', 'level', 'level_intro', 'verify_policy', 'candidate_cap', 'findings_cap') $names
        foreach ($property in $launch.inputs.PSObject.Properties)
        {
            Assert-True ($property.Value -is [string]) "input $($property.Name) is not a string"
        }

        Assert-Equal '6' $launch.inputs.candidate_cap
        Assert-Equal 'You are reviewing for **precision** at medium effort: every finding you surface should be one a maintainer would act on.' $launch.inputs.level_intro
        foreach ($file in @('workflows\code-review-8.workflow.json', 'workflows\code-review-10.workflow.json', 'workflows\code-review-repair.workflow.json', 'agents\code-review-worker.json', 'agents\code-review-verifier.json'))
        {
            Assert-True (Test-Path -LiteralPath (Join-Path $fixture.KiroHome $file) -PathType Leaf) "not installed: $file"
        }

        Assert-Equal 5 $result.Copied.Count
        $verifier = Read-TestJson (Join-Path $fixture.KiroHome 'agents\code-review-verifier.json')
        Assert-Contains $verifier.prompt 'verifier_status=incomplete'
        Assert-Contains $verifier.prompt 'fallback_reason'
        $recipe = Read-TestJson (Join-Path $fixture.KiroHome 'workflows\code-review-8.workflow.json')
        Assert-Contains $recipe.steps[1].prompt 'sequential batches of exactly four'
        Assert-Contains $recipe.steps[1].prompt 'fallback_reason'
        Assert-Contains $result.Report "run_dir=$runDir"
        Assert-Contains $result.Report 'kept=2 total=2'
        Assert-Contains $result.Report 'repo_matches_head=true'
        Assert-Contains $result.Report 'escalation=none'
        Assert-Contains $result.Report 'run_workflow call (pass unchanged):'

        # A second preparation finds the installed copies unchanged.
        $again = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{ Base = $fixture.Base; Head = $fixture.Head; Label = 't01b'; Scope = 'x' }
        Assert-Equal 0 $again.Copied.Count
        Assert-Contains $again.Report 'copied=(none)'
        Assert-True (@($again.Report | Where-Object { $_ -like 'note: no model*' }).Count -eq 1) 'no model note without -Rules or -Model'
        Assert-True (-not ([System.IO.File]::ReadAllText($again.LaunchPath).Contains('modelId'))) 'modelId written without a model'
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewExcludeFiltersTheDiff
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $configPath = New-TestConfig -Directory $fixture.Dir -Overrides @{ Review = "@{ Exclude = @('*package-lock.json'); Instructions = @('Also binding: .kiro\steering\rules.md in the source tree.') }" }
        $result = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{ Base = $fixture.Base; Head = $fixture.Head; Label = 'ex'; Scope = 'ticket'; ConfigPath = $configPath }
        Assert-Contains $result.Report 'kept=1 total=2'
        $runDir = $result.RunDir
        Assert-True (Test-Path -LiteralPath (Join-Path $runDir 'diff.full.patch') -PathType Leaf) 'no diff.full.patch'
        $diff = [System.IO.File]::ReadAllText((Join-Path $runDir 'diff.patch'))
        Assert-Contains $diff 'src/a.txt'
        Assert-NotContains $diff 'package-lock.json'
        $params = Read-TestJson (Join-Path $runDir 'params.json')
        Assert-Equal 1 $params.diff.files_kept
        Assert-Equal @('*package-lock.json') @($params.diff.exclude)
        Assert-Equal (Join-Path $runDir 'diff.full.patch') $params.diff.full_path
        Assert-Contains @($params.notes) 'As you asked, the *package-lock.json files were excluded: 1 of 2 changed files were reviewed.'
        Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $runDir 'instructions.md'))) 'Also binding: .kiro\steering\rules.md in the source tree.'
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewUsesConfiguredFilterTimeout
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $timeoutCalls = [System.Collections.Generic.List[int]]::new()
        $originalProcess = & (Get-Module ipe) { (Get-Command Invoke-IpeProcess -CommandType Function).ScriptBlock }
        & (Get-Module ipe) {
            param($original)
            $script:ReviewOriginalProcess = $original
            function script:Invoke-IpeProcess
            {
                param([string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory, [int]$TimeoutSeconds, [string]$LogPath, [hashtable]$Environment, [switch]$CaptureBytes)
                if ($FilePath -eq 'uv')
                {
                    $global:ReviewFilterTimeoutCalls.Add($TimeoutSeconds)
                    [System.IO.File]::WriteAllText($ArgumentList[5], "diff --git a/src/a.txt b/src/a.txt`n")
                    return [pscustomobject]@{ ExitCode = 0; TimedOut = $false; ElapsedSeconds = 0.1; StdOut = 'kept 1 of 2 files'; StdErr = ''; LogPath = $LogPath }
                }

                $bound = @{ FilePath = $FilePath; ArgumentList = $ArgumentList; WorkingDirectory = $WorkingDirectory; TimeoutSeconds = $TimeoutSeconds; LogPath = $LogPath; Environment = $Environment; CaptureBytes = $CaptureBytes }
                return & $script:ReviewOriginalProcess @bound
            }
        } $originalProcess
        $global:ReviewFilterTimeoutCalls = $timeoutCalls
        $timeouts = '@{ BuildSeconds = 60; XunitSeconds = 60; TunitSeconds = 60; TunitInner = ''1m''; FormatSeconds = 60; GitSeconds = 60; SubstSeconds = 30; SqlStartSeconds = 30; SqlProbeSeconds = 5; CleanupSeconds = 300; FocusedSeconds = 60; MutationHangSeconds = 30; ReviewFilterSeconds = 17 }'
        $configPath = New-TestConfig -Directory $fixture.Dir -Overrides @{ Review = "@{ Exclude = @('*package-lock.json'); Instructions = @() }"; Timeouts = $timeouts }
        $result = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{ Base = $fixture.Base; Head = $fixture.Head; Label = 'timeout'; Scope = 'ticket'; ConfigPath = $configPath }
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @(17) @($timeoutCalls)
    }
    finally
    {
        Remove-Variable -Name ReviewFilterTimeoutCalls -Scope Global -ErrorAction SilentlyContinue
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewRefusesARelativePriorReport
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $priorDir = Join-Path $fixture.Dir 'prior'
        [void][System.IO.Directory]::CreateDirectory($priorDir)
        Assert-Throws -ErrorId 'Ipe.RelativePath' -MessageLike '*-PriorReport*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments @{ Base = $fixture.Base; Head = $fixture.Head; Label = 'r'; Scope = 'repair'; PriorRunDir = $priorDir; PriorReport = 'reviews\01.md'; FindingIds = @('medium-1:C1') }
        } | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $fixture.StateRoot)) 'a run folder was written'
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewRefusesIntegrationForAFullReview
{
    # -Integration is repair-only, like -PriorReport and -FindingIds: a full review refuses it without looking at the path.
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*-Integration apply only to a repair review (-PriorRunDir)' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments @{ Base = $fixture.Base; Head = $fixture.Head; Label = 'full'; Scope = 'ticket'; Integration = (Join-Path $fixture.Dir 'missing') }
        } | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $fixture.StateRoot)) 'a run folder was written'
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewPreparesABoundedRepairInsideTheFileSet
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $priorDir = New-TestPriorReview -Fixture $fixture
        $repairHead = New-TestRepairCommit -Fixture $fixture -Path 'src\a.txt' -Text "one fixed`n"
        $result = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{
            Base = $fixture.Head; Head = $repairHead; Label = 'r1'; Scope = 'repair IDs'; Rules = $fixture.Rules
            PriorRunDir = $priorDir; PriorReport = $fixture.Report; FindingIds = @('medium-1:C1', 'medium-1:C2')
        }
        $runDir = $result.RunDir
        Assert-Equal 'code-review-repair' $result.Recipe
        Assert-True ($runDir.StartsWith((Join-Path $fixture.StateRoot "$($fixture.RepoName)-repair-r1-"), [System.StringComparison]::Ordinal)) "run dir $runDir"
        $expected = Join-Path $fixture.Dir 'expected.patch'
        Invoke-TestGit -Repo $fixture.Repo -Arguments @('diff', '--no-ext-diff', '--no-textconv', '--no-color', "--output=$expected", "$($fixture.Head)..$repairHead") | Out-Null
        $hash = (Get-FileHash -LiteralPath $expected -Algorithm SHA256).Hash
        $params = Read-TestJson (Join-Path $runDir 'params.json')
        Assert-Equal $hash $params.patch_sha256
        Assert-Equal $hash (Get-FileHash -LiteralPath (Join-Path $runDir 'repair.patch') -Algorithm SHA256).Hash
        Assert-Equal @('medium-1:C1', 'medium-1:C2') @($params.finding_ids)
        Assert-Equal $fixture.Head $params.base_sha
        Assert-Equal $repairHead $params.head_sha
        Assert-Equal 0 @($params.outside_files).Count
        $assignment = [System.IO.File]::ReadAllText((Join-Path $runDir 'assignment.md'))
        Assert-Contains $assignment "- Patch SHA-256: $hash"
        Assert-Contains $assignment "- Prior report: $($fixture.Report)"
        Assert-Contains $assignment "- Prior review run: $priorDir"
        Assert-Contains $assignment "- Rules: $($fixture.Rules)"
        Assert-Contains $assignment "- medium-1:C2"
        Assert-Contains $assignment "`n## Gate`n"
        # The installation may have been reached through a parent symlink (/var on macOS).
        $installed = Invoke-IpePrivate -ScriptBlock { param($dir) Get-IpeNormalPath $dir } -ArgumentList @($script:ReviewSkillDir)
        Assert-Contains $assignment "Follow $(Join-Path $installed 'references/repair-review.md')"
        Assert-Contains $assignment "a slug from $(Join-Path $installed 'references/output.md')"
        Assert-True ($assignment.IndexOf('## Finding IDs') -lt $assignment.IndexOf('## Gate')) 'the Gate section follows the finding IDs'
        $launch = Read-TestJson (Join-Path $runDir 'launch.json')
        Assert-Equal (Join-Path $fixture.KiroHome 'workflows\code-review-repair.workflow.json') $launch.workflowPath
        Assert-Equal "code-review-repair-$($fixture.RepoName)-r1" $launch.runLabel
        Assert-Equal 'claude-test-model' $launch.modelId
        Assert-Equal @('skill_dir', 'run_dir', 'repo_dir', 'assignment_path', 'context_path') @($launch.inputs.PSObject.Properties.Name)
        Assert-Equal (Join-Path $runDir 'assignment.md') $launch.inputs.assignment_path
        Assert-Equal (Join-Path $runDir 'context.md') $launch.inputs.context_path
        $context = [System.IO.File]::ReadAllText((Join-Path $runDir 'context.md'))
        Assert-Contains $context "repair_patch_path: $(Join-Path $runDir 'repair.patch')"
        Assert-Contains $context "patch_sha256: $hash"
        Assert-Contains $context 'finding_ids: medium-1:C1, medium-1:C2'
        Assert-NotContains $context 'Rules version:' 'the repair context copied orchestration rules'
        Assert-True (@($result.Report | Where-Object { $_ -like 'ledger note: review r1: bounded repair review of medium-1:C1, medium-1:C2*' }).Count -eq 1) "ledger note: $($result.Report -join ' | ')"

        # A dirty tracked file blocks the bounded review.
        Write-TestBytes -Path (Join-Path $fixture.Repo 'src\b.txt') -Text "dirty`n"
        Assert-Throws -ErrorId 'Ipe.DirtyTree' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments @{ Base = $fixture.Head; Head = $repairHead; Label = 'r2'; Scope = 'repair'; PriorRunDir = $priorDir; PriorReport = $fixture.Report; FindingIds = @('medium-1:C1') }
        } | Out-Null
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewRefusesARepairOutsideTheFileSetWithoutFull
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $priorDir = New-TestPriorReview -Fixture $fixture
        $repairHead = New-TestRepairCommit -Fixture $fixture -Path 'src\c.txt' -Text "new`n"
        $repair = @{ Base = $fixture.Head; Head = $repairHead; Label = 'r1'; Scope = 'repair IDs'; PriorRunDir = $priorDir; PriorReport = $fixture.Report; FindingIds = @('medium-1:C1') }
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*src/c.txt*-Full -Escalation outside-files*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments $repair
        } | Out-Null
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*-Full needs -Escalation*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true })
        } | Out-Null

        $result = Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'outside-files' })
        Assert-Equal 'code-review-8' $result.Recipe
        $params = Read-TestJson (Join-Path $result.RunDir 'params.json')
        Assert-Equal 'outside-files' $params.escalation
        Assert-Equal 'files outside the reviewed diff: src/c.txt' $params.escalation_note
        $fullContext = [System.IO.File]::ReadAllText((Join-Path $result.RunDir 'context.md'))
        Assert-Contains $fullContext 'escalation_condition: outside-files'
        Assert-Contains $fullContext 'escalation_note: files outside the reviewed diff: src/c.txt'
        $instructions = [System.IO.File]::ReadAllText((Join-Path $result.RunDir 'instructions.md'))
        Assert-Contains $instructions 'Escalation condition: outside-files. Escalation note: files outside the reviewed diff: src/c.txt.'
        $instructions = [System.IO.File]::ReadAllText((Join-Path $result.RunDir 'instructions.md'))
        Assert-Contains $instructions 'Scope: repair IDs. Escalated repair review (outside-files): review the diff as a whole; the bounded repair review checks finding IDs medium-1:C1; do not re-verify them.'
        Assert-Contains $result.Report 'escalation=outside-files: files outside the reviewed diff: src/c.txt'

        # The escalated preparation also writes the bounded repair review of the IDs and prints its call.
        $repairRun = $result.RepairRunDir
        Assert-True ($repairRun -and $repairRun.StartsWith((Join-Path $fixture.StateRoot "$($fixture.RepoName)-repair-r1-"), [System.StringComparison]::Ordinal)) "repair run dir $repairRun"
        $repairParams = Read-TestJson (Join-Path $repairRun 'params.json')
        Assert-Equal 'code-review-repair' $repairParams.recipe
        Assert-Equal 'outside-files' $repairParams.escalation
        Assert-Equal 'files outside the reviewed diff: src/c.txt' $repairParams.escalation_note
        $repairContext = [System.IO.File]::ReadAllText((Join-Path $repairRun 'context.md'))
        Assert-Contains $repairContext 'escalation_condition: outside-files'
        Assert-Contains $repairContext 'escalation_note: files outside the reviewed diff: src/c.txt'
        $assignment = [System.IO.File]::ReadAllText((Join-Path $repairRun 'assignment.md'))
        Assert-Contains $assignment '- Escalation condition: outside-files'
        Assert-Contains $assignment '- Escalation note: files outside the reviewed diff: src/c.txt'
        Assert-Equal @('src/c.txt') @($repairParams.outside_files)
        Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $repairRun 'repair.patch'))) 'src/c.txt'
        Assert-Equal (Join-Path $fixture.KiroHome 'workflows\code-review-repair.workflow.json') (Read-TestJson $result.RepairLaunchPath).workflowPath
        Assert-Contains $result.Report "repair_run_dir=$repairRun"
        Assert-Contains $result.Report 'run_workflow call for the bounded repair review (pass unchanged):'
        Assert-Contains $result.LedgerNote $result.RunDir
        Assert-Contains $result.LedgerNote "Bounded repair review of the same IDs prepared at $repairRun"
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewRefusesEscalationsWithoutTheirCondition
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $priorDir = New-TestPriorReview -Fixture $fixture
        $repairHead = New-TestRepairCommit -Fixture $fixture -Path 'src\a.txt' -Text "one fixed`n"
        $repair = @{ Base = $fixture.Head; Head = $repairHead; Label = 'r1'; Scope = 'repair IDs'; PriorRunDir = $priorDir; PriorReport = $fixture.Report; FindingIds = @('medium-1:C1'); Full = $true }
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*outside-files*every file*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Escalation = 'outside-files' })
        } | Out-Null
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*new-seam needs -EscalationNote*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Escalation = 'new-seam' })
        } | Out-Null
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*base-changed*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Escalation = 'base-changed' })
        } | Out-Null
        $entries = @(Get-ChildItem -LiteralPath $fixture.StateRoot -Directory | Where-Object { $_.Name -like '*-r1-*' })
        Assert-Equal 0 $entries.Count 'a refused escalation left a run folder'

        $seam = Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Escalation = 'new-seam'; EscalationNote = 'adds the public Get-Thing command' })
        Assert-Contains $seam.Report 'escalation=new-seam: adds the public Get-Thing command'
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewAcceptsABaseChangedEscalationAndPreparesBothRuns
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $priorDir = New-TestPriorReview -Fixture $fixture
        $repairHead = New-TestRepairCommit -Fixture $fixture -Path 'src\a.txt' -Text "one fixed`n"
        # -Base is not the prior review's head, so the base moved beneath the review.
        $repair = @{ Base = $fixture.Base; Head = $repairHead; Label = 'bc'; Scope = 'repair IDs'; PriorRunDir = $priorDir; PriorReport = $fixture.Report; FindingIds = @('medium-1:C1') }
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike "*prior review's head*-Full -Escalation base-changed*" -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments $repair
        } | Out-Null

        $result = Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'base-changed' })
        Assert-Equal 'code-review-8' $result.Recipe
        $fullParams = Read-TestJson (Join-Path $result.RunDir 'params.json')
        Assert-Equal 'base-changed' $fullParams.escalation
        Assert-Contains ([string]$fullParams.escalation_note) "the prior review's head $($fixture.Head) is not -Base $($fixture.Base)"
        Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $result.RunDir 'context.md'))) 'escalation_condition: base-changed'
        Assert-Contains $result.Report "escalation=base-changed: the prior review's head $($fixture.Head) is not -Base $($fixture.Base)"
        $repairParams = Read-TestJson (Join-Path $result.RepairRunDir 'params.json')
        Assert-Equal 'code-review-repair' $repairParams.recipe
        Assert-Equal 'base-changed' $repairParams.escalation
        Assert-Contains ([string]$repairParams.escalation_note) "the prior review's head $($fixture.Head) is not -Base $($fixture.Base)"
        Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $result.RepairRunDir 'context.md'))) 'escalation_condition: base-changed'
        Assert-Equal @('medium-1:C1') @($repairParams.finding_ids)
        Assert-Contains $result.Report 'run_workflow call for the bounded repair review (pass unchanged):'
        Assert-Contains $result.LedgerNote 'escalation condition base-changed'
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewTreatsAnIntegrationMergeAsBaseChanged
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $priorDir = New-TestPriorReview -Fixture $fixture
        $repo = $fixture.Repo
        Invoke-TestGit -Repo $repo -Arguments @('checkout', '-q', '-b', 'integration', $fixture.Base) | Out-Null
        Write-TestBytes -Path (Join-Path $repo 'src\other.txt') -Text "another ticket`n"
        New-TempCommit -Repo $repo -Message 'other ticket'
        $tip = @(Invoke-TestGit -Repo $repo -Arguments @('rev-parse', 'HEAD'))[0]
        Invoke-TestGit -Repo $repo -Arguments @('checkout', '-q', 'main') | Out-Null
        [void](New-TestRepairCommit -Fixture $fixture -Path 'src\a.txt' -Text "one fixed`n")
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $repo -Arguments @('-c', 'commit.gpgsign=false', 'merge', '-q', '--no-ff', '-m', 'sync integration', 'integration') | Out-Null
        }
        $mergeHead = @(Invoke-TestGit -Repo $repo -Arguments @('rev-parse', 'HEAD'))[0]
        $tree = Join-Path $fixture.Dir 'integration-tree'
        Invoke-TestGit -Repo $repo -Arguments @('worktree', 'add', '-q', $tree, 'integration') | Out-Null
        $repair = @{ Base = $fixture.Head; Head = $mergeHead; Label = 'sync'; Scope = 'repair IDs'; PriorRunDir = $priorDir; PriorReport = $fixture.Report; FindingIds = @('medium-1:C1') }

        # Prepare-Review does not guess that a merged commit is the integration tip: it asks for the integration tree.
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike "*brings $tip into the repair range; pass -Integration*" -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'base-changed' })
        } | Out-Null
        $repair.Integration = $tree

        # The merged file is not the repair's, so this is condition (c), not outside-files.
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike "*integration tip $tip*-Full -Escalation base-changed*" -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments $repair
        } | Out-Null

        $result = Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'base-changed' })
        $params = Read-TestJson (Join-Path $result.RunDir 'params.json')
        Assert-Equal $tip $params.base_sha
        $diff = [System.IO.File]::ReadAllText((Join-Path $result.RunDir 'diff.patch'))
        Assert-Contains $diff 'src/a.txt'
        Assert-NotContains $diff 'src/other.txt'
        Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $result.RunDir 'instructions.md'))) "Integration base: $tip."
        $patch = [System.IO.File]::ReadAllText((Join-Path $result.RepairRunDir 'repair.patch'))
        Assert-Contains $patch 'src/a.txt'
        Assert-NotContains $patch 'src/other.txt'
        Assert-Equal 0 @((Read-TestJson (Join-Path $result.RepairRunDir 'params.json')).outside_files).Count
        Assert-Equal $true (Read-TestJson (Join-Path $result.RepairRunDir 'params.json')).patch_limited ' (the bounded patch left the merged file out)'
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewReviewsAMergeThatIsNotOnTheIntegrationBranch
{
    # The repair range merges a branch that the integration branch does not hold. That is not a sync: what the merge
    # brought in belongs to the repair, so both patches start at the repair's base and show it.
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $priorDir = New-TestPriorReview -Fixture $fixture
        $repo = $fixture.Repo
        Invoke-TestGit -Repo $repo -Arguments @('branch', '-q', 'integration', $fixture.Base) | Out-Null
        Invoke-TestGit -Repo $repo -Arguments @('checkout', '-q', '-b', 'foreign', $fixture.Base) | Out-Null
        Write-TestBytes -Path (Join-Path $repo 'src\other.txt') -Text "foreign work`n"
        New-TempCommit -Repo $repo -Message 'foreign work'
        $foreign = @(Invoke-TestGit -Repo $repo -Arguments @('rev-parse', 'HEAD'))[0]
        Invoke-TestGit -Repo $repo -Arguments @('checkout', '-q', 'main') | Out-Null
        [void](New-TestRepairCommit -Fixture $fixture -Path 'src\a.txt' -Text "one fixed`n")
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $repo -Arguments @('-c', 'commit.gpgsign=false', 'merge', '-q', '--no-ff', '-m', 'merge foreign', 'foreign') | Out-Null
        }
        $mergeHead = @(Invoke-TestGit -Repo $repo -Arguments @('rev-parse', 'HEAD'))[0]
        $tree = Join-Path $fixture.Dir 'integration-tree'
        Invoke-TestGit -Repo $repo -Arguments @('worktree', 'add', '-q', $tree, 'integration') | Out-Null
        $repair = @{ Base = $fixture.Head; Head = $mergeHead; Label = 'foreign'; Scope = 'repair IDs'; PriorRunDir = $priorDir; PriorReport = $fixture.Report; FindingIds = @('medium-1:C1'); Integration = $tree }

        # The merged file is the repair's now: outside the reviewed diff, and not a moved base.
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*outside the previously reviewed diff: src/other.txt*-Full -Escalation outside-files*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments $repair
        } | Out-Null
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*-Escalation base-changed*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'base-changed' })
        } | Out-Null

        $result = Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'outside-files' })
        Assert-Equal $fixture.Head (Read-TestJson (Join-Path $result.RunDir 'params.json')).base_sha
        $diff = [System.IO.File]::ReadAllText((Join-Path $result.RunDir 'diff.patch'))
        Assert-Contains $diff 'src/a.txt'
        Assert-Contains $diff 'src/other.txt'
        $patch = [System.IO.File]::ReadAllText((Join-Path $result.RepairRunDir 'repair.patch'))
        Assert-Contains $patch 'src/a.txt'
        Assert-Contains $patch 'src/other.txt'
        Assert-Equal @('src/other.txt') @((Read-TestJson (Join-Path $result.RepairRunDir 'params.json')).outside_files)
        Assert-Equal $false (Read-TestJson (Join-Path $result.RepairRunDir 'params.json')).patch_limited ' (the bounded patch is the whole range)'
        Assert-Contains ($result.Report -join "`n") "brings in $foreign, which is not on the integration branch"

        # A tree that cannot answer the question is refused, by the checks Sync-Integration makes and two of its own: the
        # ticket's own tree, a folder that is no git tree, a separate clone (even one at a commit this repository has),
        # a detached tree, and another worktree that already holds the reviewed head.
        $repair.Integration = $repo
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*-Worktree and -Integration are the same tree*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'outside-files' })
        } | Out-Null
        $repair.Integration = $fixture.Dir
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike "*-Integration $($fixture.Dir) is not a git worktree" -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'outside-files' })
        } | Out-Null
        $clone = Join-Path $fixture.Dir 'clone'
        Invoke-TestGit -Repo $fixture.Dir -Arguments @('clone', '-q', '--branch', 'integration', $repo, $clone) | Out-Null
        $repair.Integration = $clone
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*are not worktrees of one repository' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'outside-files' })
        } | Out-Null
        $holder = Join-Path $fixture.Dir 'holder-tree'
        Invoke-TestGit -Repo $repo -Arguments @('worktree', 'add', '-q', '-b', 'holder', $holder, $mergeHead) | Out-Null
        $repair.Integration = $holder
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike "*already holds the reviewed head $mergeHead*not the ticket's*" -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'outside-files' })
        } | Out-Null
        Invoke-TestGit -Repo $tree -Arguments @('checkout', '-q', '--detach') | Out-Null
        $repair.Integration = $tree
        Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*has a detached HEAD*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'outside-files' })
        } | Out-Null

        # A tree of another repository cannot answer it either.
        $elsewhere = New-TempRepo
        try
        {
            Write-TestBytes -Path (Join-Path $elsewhere 'x.txt') -Text "x`n"
            New-TempCommit -Repo $elsewhere -Message 'elsewhere'
            $repair.Integration = $elsewhere
            Assert-Throws -ErrorId 'Ipe.BadArguments' -MessageLike '*are not worktrees of one repository' -ScriptBlock {
                Invoke-TestPrepareReview -Fixture $fixture -Arguments ($repair + @{ Full = $true; Escalation = 'outside-files' })
            } | Out-Null
        }
        finally
        {
            Remove-TempDir $elsewhere
        }
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewKeepsAForeignMergeBesideASync
{
    # The repair range holds a merge of a foreign branch and, after it, a sync. The sync's files are left out; the
    # foreign branch's are not, and the report names the foreign merge although the sync is the newer one.
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $priorDir = New-TestPriorReview -Fixture $fixture
        $repo = $fixture.Repo
        Invoke-TestGit -Repo $repo -Arguments @('checkout', '-q', '-b', 'integration', $fixture.Base) | Out-Null
        Write-TestBytes -Path (Join-Path $repo 'src\other.txt') -Text "another ticket`n"
        New-TempCommit -Repo $repo -Message 'other ticket'
        $tip = @(Invoke-TestGit -Repo $repo -Arguments @('rev-parse', 'HEAD'))[0]
        Invoke-TestGit -Repo $repo -Arguments @('checkout', '-q', '-b', 'foreign', $fixture.Base) | Out-Null
        Write-TestBytes -Path (Join-Path $repo 'src\foreign.txt') -Text "foreign work`n"
        New-TempCommit -Repo $repo -Message 'foreign work'
        $foreign = @(Invoke-TestGit -Repo $repo -Arguments @('rev-parse', 'HEAD'))[0]
        Invoke-TestGit -Repo $repo -Arguments @('checkout', '-q', 'main') | Out-Null
        [void](New-TestRepairCommit -Fixture $fixture -Path 'src\a.txt' -Text "one fixed`n")
        Use-TestEnvironment -Variables (Get-TestGitIdentity) -ScriptBlock {
            Invoke-TestGit -Repo $repo -Arguments @('-c', 'commit.gpgsign=false', 'merge', '-q', '--no-ff', '-m', 'merge foreign', 'foreign') | Out-Null
            Invoke-TestGit -Repo $repo -Arguments @('-c', 'commit.gpgsign=false', 'merge', '-q', '--no-ff', '-m', 'sync integration', 'integration') | Out-Null
        }
        $mergeHead = @(Invoke-TestGit -Repo $repo -Arguments @('rev-parse', 'HEAD'))[0]
        $tree = Join-Path $fixture.Dir 'integration-tree'
        Invoke-TestGit -Repo $repo -Arguments @('worktree', 'add', '-q', $tree, 'integration') | Out-Null

        $result = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{
            Base = $fixture.Head; Head = $mergeHead; Label = 'both'; Scope = 'repair IDs'; PriorRunDir = $priorDir; PriorReport = $fixture.Report
            FindingIds = @('medium-1:C1'); Integration = $tree; Full = $true; Escalation = 'base-changed'
        }
        Assert-Equal $tip (Read-TestJson (Join-Path $result.RunDir 'params.json')).base_sha
        foreach ($file in @((Join-Path $result.RunDir 'diff.patch'), (Join-Path $result.RepairRunDir 'repair.patch')))
        {
            $text = [System.IO.File]::ReadAllText($file)
            Assert-Contains $text 'src/a.txt'
            Assert-Contains $text 'src/foreign.txt'
            Assert-NotContains $text 'src/other.txt'
        }

        Assert-Contains ($result.Report -join "`n") "brings in $foreign, which is not on the integration branch"
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewTreatsTheTemplateModelPlaceholderAsUnset
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        Write-TestBytes -Path $fixture.Rules -Text "# Rules`n`nRules version: 2.2`nModel: <model id>`n"
        $result = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{ Base = $fixture.Base; Head = $fixture.Head; Label = 'ph'; Scope = 'ticket'; Rules = $fixture.Rules }
        Assert-True (@($result.Report | Where-Object { $_ -like 'note: no model*' }).Count -eq 1) "no model note: $($result.Report -join ' | ')"
        Assert-True (-not ([System.IO.File]::ReadAllText($result.LaunchPath).Contains('modelId'))) 'the placeholder was passed as modelId'
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewResumeListsKeptAndMissingAngles
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $prepared = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{ Base = $fixture.Base; Head = $fixture.Head; Label = 'res'; Scope = 'ticket' }
        $runDir = $prepared.RunDir
        Write-TestBytes -Path (Join-Path $runDir 'candidates\a-line-scan.json') -Text "[]`n"
        Write-TestBytes -Path (Join-Path $runDir 'candidates\reuse.json') -Text "[{`"file`":`"src/a.txt`"}]`n"
        Write-TestBytes -Path (Join-Path $runDir 'candidates\b-removed-behavior.json') -Text "{ truncated"
        Remove-Item -LiteralPath (Join-Path $fixture.KiroHome 'workflows\code-review-8.workflow.json')
        $result = Prepare-Review -ResumeRunDir $runDir -SkillDir $script:ReviewSkillDir -KiroHome $fixture.KiroHome
        Assert-Equal 0 $result.ExitCode
        Assert-Equal @('a-line-scan', 'reuse') @($result.Kept)
        Assert-Equal @('b-removed-behavior', 'c-cross-file', 'simplification', 'efficiency', 'altitude', 'conventions') @($result.ToRun)
        Assert-Contains $result.Report 'kept: a-line-scan, reuse'
        Assert-Contains $result.Report 'to run: b-removed-behavior, c-cross-file, simplification, efficiency, altitude, conventions'
        Assert-Contains $result.Report "copied=$(Join-Path $fixture.KiroHome 'workflows\code-review-8.workflow.json')"
        Assert-Contains $result.Report 'run_workflow call (pass unchanged):'
        Assert-Contains ($result.Report -join "`n") ([System.IO.File]::ReadAllText($prepared.LaunchPath).TrimEnd().Replace("`r`n", "`n"))
        Assert-True (Test-Path -LiteralPath (Join-Path $runDir 'candidates\b-removed-behavior.json')) 'resume deleted an unparsable candidate file'
        Assert-Throws -ErrorId 'Ipe.ReviewRunInvalid' -ScriptBlock { Prepare-Review -ResumeRunDir $fixture.Dir -SkillDir $script:ReviewSkillDir -KiroHome $fixture.KiroHome } | Out-Null
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewResumeRebuildsContextForAnOlderLaunch
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $prepared = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{ Base = $fixture.Base; Head = $fixture.Head; Label = 'old'; Scope = 'ticket' }
        $launch = Read-TestJson $prepared.LaunchPath
        [void]$launch.inputs.PSObject.Properties.Remove('context_path')
        Remove-Item -LiteralPath (Join-Path $prepared.RunDir 'context.md') -Force
        [System.IO.File]::WriteAllText($prepared.LaunchPath, ($launch | ConvertTo-Json -Depth 6))

        $resumed = Prepare-Review -ResumeRunDir $prepared.RunDir -SkillDir $script:ReviewSkillDir -KiroHome $fixture.KiroHome
        Assert-Equal 0 $resumed.ExitCode
        Assert-Equal (Join-Path $prepared.RunDir 'context.md') (Read-TestJson $prepared.LaunchPath).inputs.context_path
        $resumedParams = Read-TestJson (Join-Path $prepared.RunDir 'params.json')
        Assert-Equal (Join-Path $prepared.RunDir 'context.md') $resumedParams.context_path
        Assert-Equal ((Get-FileHash -LiteralPath (Join-Path $prepared.RunDir 'diff.patch') -Algorithm SHA256).Hash) $resumedParams.patch_sha256
        Assert-True (Test-Path -LiteralPath (Join-Path $prepared.RunDir 'context.md') -PathType Leaf) 'resume did not rebuild context.md'
        Assert-NotContains ($resumed.Report -join "`n") 'older run has no bounded context'
        Assert-Contains ($resumed.Report -join "`n") (Join-Path $prepared.RunDir 'context.md')
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewResumeRecomputesSourceTreePin
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $prepared = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{ Base = $fixture.Base; Head = $fixture.Head; Label = 'moved'; Scope = 'ticket' }
        [void](New-TestRepairCommit -Fixture $fixture -Path 'src\b.txt' -Text "two newer`n")

        $resumed = Prepare-Review -ResumeRunDir $prepared.RunDir -SkillDir $script:ReviewSkillDir -KiroHome $fixture.KiroHome
        Assert-Equal 0 $resumed.ExitCode
        $resumedParams = Read-TestJson (Join-Path $prepared.RunDir 'params.json')
        Assert-Equal $false $resumedParams.repo_matches_head
        Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $prepared.RunDir 'context.md'))) 'repo_matches_head: false'
        Assert-Contains ($resumed.Report -join "`n") 'repo_matches_head=false'
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewResumePersistsContextForAnOlderRepairLaunch
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $priorDir = New-TestPriorReview -Fixture $fixture
        $repairHead = New-TestRepairCommit -Fixture $fixture -Path 'src\a.txt' -Text "one fixed`n"
        $prepared = Invoke-TestPrepareReview -Fixture $fixture -Arguments @{
            Base = $fixture.Head; Head = $repairHead; Label = 'old-repair'; Scope = 'repair IDs'; Rules = $fixture.Rules
            PriorRunDir = $priorDir; PriorReport = $fixture.Report; FindingIds = @('medium-1:C1')
        }
        $launch = Read-TestJson $prepared.RepairLaunchPath
        [void]$launch.inputs.PSObject.Properties.Remove('context_path')
        $paramsPath = Join-Path $prepared.RepairRunDir 'params.json'
        $params = Read-TestJson $paramsPath
        [void]$params.PSObject.Properties.Remove('context_path')
        Remove-Item -LiteralPath (Join-Path $prepared.RepairRunDir 'context.md') -Force
        $assignmentPath = Join-Path $prepared.RepairRunDir 'assignment.md'
        [System.IO.File]::WriteAllText($assignmentPath, ([System.IO.File]::ReadAllText($assignmentPath) -replace '(?m)^- Review context:.*\r?\n', ''))
        [System.IO.File]::WriteAllText($prepared.RepairLaunchPath, ($launch | ConvertTo-Json -Depth 8))
        [System.IO.File]::WriteAllText($paramsPath, ($params | ConvertTo-Json -Depth 8))

        $resumed = Prepare-Review -ResumeRunDir $prepared.RepairRunDir -SkillDir $script:ReviewSkillDir -KiroHome $fixture.KiroHome
        Assert-Equal 0 $resumed.ExitCode
        $resumedParams = Read-TestJson $paramsPath
        Assert-Equal (Join-Path $prepared.RepairRunDir 'context.md') $resumedParams.context_path
        Assert-Contains ([System.IO.File]::ReadAllText($assignmentPath)) "- Review context: $(Join-Path $prepared.RepairRunDir 'context.md')"
        Assert-Contains ($resumed.Report -join "`n") (Join-Path $prepared.RepairRunDir 'context.md')
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}

function Test-PrepareReviewRefusesAPriorReviewWithoutReceiptPins
{
    Import-IpeForTest
    $fixture = New-ReviewFixture
    try
    {
        $priorDir = New-TestPriorReview -Fixture $fixture
        $paramsPath = Join-Path $priorDir 'params.json'
        $params = Read-TestJson $paramsPath
        [void]$params.PSObject.Properties.Remove('context_path')
        [System.IO.File]::WriteAllText($paramsPath, ($params | ConvertTo-Json -Depth 8))
        $repairHead = New-TestRepairCommit -Fixture $fixture -Path 'src\a.txt' -Text "one fixed`n"
        Assert-Throws -ErrorId 'Ipe.ReviewRunInvalid' -MessageLike '*complete prior review receipt*context_path*' -ScriptBlock {
            Invoke-TestPrepareReview -Fixture $fixture -Arguments @{
                Base = $fixture.Head; Head = $repairHead; Label = 'missing-pin'; Scope = 'repair IDs';
                PriorRunDir = $priorDir; PriorReport = $fixture.Report; FindingIds = @('medium-1:C1')
            }
        } | Out-Null
        Assert-Equal 1 @((Get-ChildItem -LiteralPath $fixture.StateRoot -Directory -ErrorAction SilentlyContinue)).Count 'a second run folder was written'
    }
    finally
    {
        Remove-ReviewFixture $fixture
    }
}
function Test-HelpListsPrepareReview
{
    Import-IpeForTest
    $help = @(& $script:PwshPath -NoProfile -File $script:IpeEntryPath help Prepare-Review)
    Assert-Equal 0 $LASTEXITCODE
    $nonBlank = @($help | Where-Object { $_.Trim() })
    Assert-Equal 2 $nonBlank.Count "help Prepare-Review: $($nonBlank -join ' | ')"
    Assert-True (@($nonBlank | Where-Object { $_ -notlike 'Prepare-Review *' }).Count -eq 0) "help Prepare-Review printed other lines: $($nonBlank -join ' | ')"
    Assert-True (@($nonBlank | Where-Object { $_ -like '*-ResumeRunDir*' }).Count -eq 1) 'help Prepare-Review does not show the -ResumeRunDir set'
    Assert-True (@($nonBlank | Where-Object { $_ -like '*-Worktree*<string>*-Escalation*' }).Count -eq 1) 'help Prepare-Review does not show the full set'
    $all = @(& $script:PwshPath -NoProfile -File $script:IpeEntryPath help)
    Assert-Equal 0 $LASTEXITCODE
    Assert-True (@($all | Where-Object { $_ -like 'Prepare-Review *' }).Count -eq 2) 'help does not list Prepare-Review'
}
