# repo-toolkit (`ipe.ps1`)

One PowerShell module for the chores agents repeat in a repo: building, testing, the full check, mutation runs,
commits, merges, review bundles, ticket resolution, worktrees, the run ledger and review findings. The implement-spec
workflow uses it, and so can any other agent working in a configured repo. Agents call these commands
instead of writing their own scripts. When the toolkit lacks a job, add the job to the toolkit.

Every external process runs with a timeout and through `ArgumentList`, so there is no string concatenation. A timeout
kills the whole process tree. Every git call adds `-c core.longpaths=true -C <tree>`. Repo-specific values live only
in the repo's config file. The module names no repo and no machine.

## Requirements

- PowerShell 7.2 or later (`pwsh`).
- git 2.38 or later (Merge-Ticket -FastForwardOnly uses rebase --no-update-refs).
- The .NET SDK the repo builds with. `Remove-LeakedTestDatabases` runs `cleanup-test-databases.cs` as a file-based
  app (`dotnet run --file`), so it needs .NET 10 or later.
- Windows, macOS or Linux. Drive mapping (`Use-Drive`, `UseSubst`, `DrivePool`, `Stop-TestHosts -Drive`) is a
  Windows workaround for long paths: on other systems Use-Drive returns the tree unchanged, commands run in the tree
  itself, and Stop-TestHosts takes `-Path` only (it reads the process list from `ps`).

## Running

```
pwsh -NoProfile -File <repo-toolkit>/scripts/ipe.ps1 <Command> -Name value [-Switch] ...
pwsh -NoProfile -File <repo-toolkit>/scripts/ipe.ps1 help
```

`<repo-toolkit>` is this skill's folder, wherever it is installed: `.kiro/skills/repo-toolkit` in a repo, or
`~/.claude/skills/repo-toolkit`. Write it with forward slashes, which every shell and OS accepts.

From zsh, bash or sh, call the wrapper `<repo-toolkit>/scripts/ipe <Command> ...` instead. It adds
`-NonInteractive` and closes stdin, so a missing mandatory parameter is an error and not a prompt that waits for
ever. Call it by its path: zsh does not split a command line kept in a variable into words.

- Pass every path as an absolute path.
- A `[string[]]` parameter takes one comma-delimited string, for example `-Only 'a-1,b-2'` or
  `-Classes 'FooTests,BarTests'`. The entry point splits it. This works around `pwsh -File` passing a comma list as
  one string.
- Each command prints its report lines. The process exit code is the command's `ExitCode`.

| Exit | Meaning |
|---|---|
| 0 | pass |
| 1 | fail, or an error (the message is on stderr) |
| 2 | drive conflict (`Ipe.DriveConflict`): the requested letter maps another tree or is a real drive |
| 3 | merge conflict (`Ipe.MergeConflict`, merge left in progress for the merger to resolve), mutation records that no longer match the merged tree (Merge-Ticket, merge left in progress for the merger to re-point them), or rebase conflict (`Ipe.RebaseConflict`, rebase aborted, branches unchanged) |

## Config

Commands look for the config in this order:

1. `-ConfigPath <abs>`.
2. `$env:IPE_CONFIG`.
3. `<main repo root>/.repo-toolkit.psd1`, then the fallbacks `<main repo root>/.kiro/repo-toolkit.psd1` and the
   older name `<main repo root>/.kiro/implement-spec.psd1`. The
   main repo root is the parent of `git rev-parse --git-common-dir` for `-Worktree`, so a worktree finds the main
   checkout's config even when the config is not committed. If more than one of them exists, the command fails with
   `Ipe.ConfigAmbiguous` ("both ... exist; delete one"), also for the commands that run without a config
   (Test-LineEndings, ReviewBundle). `-ConfigPath` and `IPE_CONFIG` skip this lookup.

Paths in the config may separate with `\` or `/`; both work on every OS. The path of the config itself, like any
path typed in a shell command, needs `/` off Windows.

The config is validated when it is loaded. A missing key, a wrong type or an unknown key throws an error that names
the key. Relative paths resolve against the targeted tree. `Sql.ConnectionFile` goes through environment-variable
expansion, and a relative `ConnectionFile` resolves against the config's directory. The file's contents are never
printed or logged.

### Local overlay

Machine values (a deep clone that needs subst, another SQL port, slower timeouts) go in a **local overlay** beside the
base file instead of in the committed config. The overlay is the base file's sibling `<stem>.local.psd1`
(`.repo-toolkit.local.psd1` beside `.repo-toolkit.psd1`, `repo-toolkit.local.psd1` beside `repo-toolkit.psd1`, `implement-spec.local.psd1` beside `implement-spec.psd1`,
`foo.local.psd1` beside a `-ConfigPath foo.psd1`), for all three lookup routes. It is optional; without one the base
applies as it is. Add `.repo-toolkit.local.psd1` (or `.kiro/*.local.psd1`) to the repo's `.gitignore`: the overlay belongs to one machine.

| Overlay key | Type | Merge |
|---|---|---|
| `UseSubst` | bool | replaces the base value |
| `DrivePool` | string[] (non-empty), single letters | replaces the whole list |
| `Sql.ConnectionFile` | string (a relative path resolves against the config's directory) | per key |
| `Sql.Server` | string `host,port` | per key |
| `Sql.StartCommand` | string[] (non-empty) | per key (the whole array) |
| `Timeouts.<any Timeouts key>` | int (`TunitInner` string) | per key |

Any other key, including `Sql.EnvVar`, `Sql.LeakedDatabasePattern` and every repo key (`Solution`, `TestProjects`,
`Commit` ...), throws `Ipe.ConfigInvalid` naming the key and the allowed list, and so does a value of the wrong type.
`Sql` and `Timeouts` merge per key over the base section; the other base keys keep their values. The merged config is
then validated like the base alone, and error messages name `<base> (with overlay <overlay>)`. Passing an overlay
itself as the config (a path ending in `.local.psd1`) throws `Ipe.ConfigInvalid` ("... is a local overlay; pass the
base config").

Example: a repo's committed config has `UseSubst = $false` for a clone at `C:\src\tp`. A clone at a deep path adds
`.kiro\implement-spec.local.psd1` (or `.kiro\repo-toolkit.local.psd1` beside the new name) containing:

```powershell
@{ UseSubst = $true; DrivePool = @('W', 'X') }
```

### Base config

```powershell
@{
    SchemaVersion   = 1
    Solution        = 'src\<Product>.sln'
    SourcePaths     = @('src', 'tests')            # dirty-tree and remnant checks
    LogDir          = '.ipe-logs'                  # per tree; Commit-Change refuses paths under it
    WorktreeDir     = '.worktrees'
    DrivePool       = @('W', 'X', 'Y', 'Z')        # subst letters, tried in order
    MutationSpecDir = '.scratch\{feature}\mutations'
    UseSubst        = $true                        # $false when the repo sits at a short path and builds in place
    TestProjects    = @(
        @{ Name = '<Short>'; Path = 'tests\<Project>\<Project>.csproj'; Kind = 'xunit'; NeedsSql = $false; AllowEmpty = $false }
        @{ Name = '<Short2>'; Path = 'tests\<Project2>\<Project2>.csproj'; Kind = 'tunit'; NeedsSql = $true; AllowEmpty = $false }
    )
    Sql = @{
        EnvVar                = '<CONNECTION_ENV_VAR>'
        ConnectionFile        = '%LOCALAPPDATA%\<path>\<connection>.txt'   # the PATH of a private file
        Server                = '127.0.0.1,<port>'
        StartCommand          = @('<tool>', 'start', '<container>')        # must be idempotent; never a restart
        LeakedDatabasePattern = '^<prefix>_[0-9a-f]{32}$'
    }
    FormatExclusions = @()                         # @{ Path = '<file suffix>'; Code = '<diagnostic id>' }
    Warnings  = @{ Script = 'eng\check-warnings.ps1'; Baseline = 'eng\warnings-baseline.txt' }
    ExtraChecks = @(@{ Name = '<name>'; Script = 'eng\<check>.ps1' })   # optional; TimeoutSeconds defaults to 300
    Commit    = @{ Types = @('feat', 'fix', 'test', 'chore'); DenyNames = @('HANDOFF.md', 'CODE-REVIEW.md'); DenySegments = @('.vs') }
    Timeouts  = @{ BuildSeconds = 1200; XunitSeconds = 900; TunitSeconds = 900; TunitInner = '10m'; FormatSeconds = 600;
                   GitSeconds = 120; SubstSeconds = 30; SqlStartSeconds = 120; SqlProbeSeconds = 60; CleanupSeconds = 300;
                   FocusedSeconds = 900; MutationHangSeconds = 300 }
}
```

- `Commit.DenyNames`: `'HANDOFF.md'` refuses a file of that name in any directory, without regard to case.
  `'/HANDOFF.md'` refuses only that path from the repo root. Use the second form when the repo tracks a document of
  the same name elsewhere (`docs/context/handoff.md`).
- `Kind` is `xunit` (run with `dotnet test`) or `tunit` (run with `dotnet run --project ... -- --no-ansi --no-progress
  --timeout <TunitInner>`).
- `NeedsSql` runs the project inside `Use-Sql`. With `NeedsSql` set, a skipped test fails the project unless the
  command takes `-AllowSkip`.
- `AllowEmpty` lets the project pass with zero tests.
- `Warnings.Script` is the repo's own warnings check. It is called as `-BuildLog <log> -Baseline <file> -RepoRoot
  <root>` and passes only when it exits 0.
- `ExtraChecks` (optional) adds repo checks to Invoke-FullCheck. Each `Script` is called as `-Base <base sha>
  -RepoRoot <root>` from the tree and passes only when it exits 0 within `TimeoutSeconds`.
- Add `LogDir` (`.ipe-logs/`) to the repo's `.gitignore`: every tree writes its logs and full-check records there.

## Commands

`Invoke-LocalWorkflow`, `Save-WorkflowEvidence`, `Save-VerificationEvidence` and `Compare-TrxIdentity` take explicit inputs instead of `-ConfigPath`. `Show-Files` accepts it and ignores it: it needs no config.

### Core and checks

| Command | Behaviour |
|---|---|
| `Invoke-Git -Worktree -Arguments [-TimeoutSeconds] [-AllowExitCodes] [-Bytes] [-Environment]` | Runs git with long paths on. Throws with git's stderr when the exit code is not allowed. |
| `Search-Worktree -Worktree -Pattern [-Path] [-Fixed] [-IgnoreCase]` | Runs `git grep -n -I --untracked -E` and supports `\|` alternation. Searches worktrees and paths outside the workspace. No match returns an empty result with exit 0. |
| `Show-Files -Paths 'a,b,c' [-Head <n>]` | Prints each file under a one-line header, `--- <path> (<n> lines)`, or `--- <path> (<n> lines, first <h> shown)` when `-Head` cuts it. Use it instead of `cat` calls with shell separators between them. A missing file prints `--- <path> (missing)` (a directory `(a directory, not shown)`) and the other files are still printed; the exit code is 0 either way. A relative path resolves against the current directory. |
| `Edit-File -Path -Find -Replace -ExpectCount [-Occurrence]` | Replaces ordinal text and keeps the file's BOM and newline style. If the match count differs from `-ExpectCount`, it throws `Ipe.MatchCount` and leaves the file untouched. |
| `Get-RunSummary -Path [-Kind auto\|tunit\|xunit\|msbuild]` | Parses a test or build log: totals, failed names, zero tests, warnings and errors. |
| `Use-Drive -Worktree [-Drive] [-Unmap]` | Maps the tree to a free `DrivePool` letter, or reuses an existing mapping. A conflict exits 2. `-Unmap` removes only this tree's mapping. With `UseSubst = $false`, it returns the tree unchanged. |
| `Use-Sql (-ScriptBlock \| -Check) [-Worktree]` | Runs `Sql.StartCommand`, probes `Sql.Server` over TCP, and sets `Sql.EnvVar` from `ConnectionFile` for the block only. A missing file fails closed. The value is never printed. |
| `Stop-TestHosts (-Drive \| -Path) [-ListOnly]` | Lists or kills processes whose command line or executable is under the drive or path, with their child processes. `-Drive` is Windows only; elsewhere pass `-Path <tree>`. |
| `Test-LineEndings -Worktree -Base [-Path] [-Fix]` | Checks changed and untracked text files against `-Base`. A BOM change fails, and so do mixed CRLF/LF endings. A whole-file rewrite is a warning. `-Fix` normalises mixed files and keeps each file's BOM. |
| `Invoke-Format -Worktree -Base [-Paths] [-Drive]` | Runs `dotnet format whitespace` and then `style` with `--verify-no-changes` on the changed `*.cs` files, or on `-Paths`, filtered through `FormatExclusions`. An empty file set passes. A `Required references did not load` diagnostic on stderr fails the pass even at exit zero. Check the named log, restore and SDK selection before retrying. Only the formatter child gets `DOTNET_CLI_UI_LANGUAGE=en-US`. |
| `Compare-Warnings -Worktree -BuildLog [-RepoRoot]` | Runs `Warnings.Script` on a build log. A missing script throws `Ipe.WarningsScriptMissing`. |
| `Remove-LeakedTestDatabases [-List] [-Drop] [-Worktree]` | Lists the databases that match `LeakedDatabasePattern` on the configured loopback server, or drops them with `-Drop`. Lists by default. |

### Runners

| Command | Behaviour |
|---|---|
| `Invoke-Focused -Worktree -Project [-Classes] [-Filter] [-NoBuild] [-TimeoutSeconds] [-Trx] [-Tag] [-AllowSkip]` | Builds and runs one configured project, filtered by class: TUnit `/*/*/(A\|B)/*`, xUnit `FullyQualifiedName~A\|...`. It fails on a test failure, zero tests, or a skip in a `NeedsSql` project. Under the first `failed: <name>` line it prints that test's message from the log, indented, at most 20 lines (then `... <n> more line(s) in the log`); the other failed tests are named only, and `log: <path>` follows. |
| `Repeat-Tests -Worktree -Project -Runs [-Classes] [-Filter] [-MaxThreads] [-MinThreads] [-Slowest] [-Trx] [-NoBuild]` | Builds once, then runs n times and prints one line per run. Thread caps apply to the child process only. `-Slowest n` prints the slowest tests, read from the TRX files. |
| `Invoke-FullCheck -Worktree -Base [-Tag] [-Drive]` | Runs a non-incremental solution build (the summary line says so: `build (non-incremental): pass, ...`), then Compare-Warnings, then every configured project in order with SQL, then Invoke-Format, Test-LineEndings, then each `ExtraChecks` script, and a leaked-database list. Writes `<LogDir>\<tag>-summary.txt` and the full-check record. It never commits. |
| `Invoke-Mutations -Worktree (-Feature \| -SpecDir) [-Only] [-AffectedSince <ref>] [-HangSeconds] [-AppendVerdicts] [-CommitVerdicts <Id> [-VerdictTrailer]] [-RestoreOnly] [-ValidateOnly [-ListAll]] [-NoFinalRebuild]` | Runs the checked-in mutation records. It journals each file, applies the edits, builds, runs the filter under a hang limit and restores the bytes. It refuses a dirty tree and ends with a clean-tree check and a rebuild. `-ValidateOnly` checks match counts only: it prints one `FAIL` line for each edit that does not match, then `validated N edit(s) in M record(s): K failed, S stale` (K and S count records); `-ListAll` prints one line per edit and per stale record as well. `-AffectedSince <ref>` runs (or validates) only the records the change `<ref>..HEAD` affects; see "Affected records" below. `-RestoreOnly` restores the journal of a killed run. |
| `Publish-Project -Worktree -Project <csproj> -Output <dir> [-Configuration Release] [-TimeoutSeconds] [-Tag]` | Runs `dotnet publish <project> --configuration <c> --output <dir>` for one project of the tree, under `Timeouts.BuildSeconds` unless `-TimeoutSeconds` is given, with the log in `<LogDir>\<tag>.log` (tag `publish-<project name>`). `-Output` is absolute and must lie outside every git worktree of the repository (the main checkout and each linked worktree); anything else is refused before dotnet runs. Prints `publish <project> (<configuration>): pass, ...`, `output: <dir>` and `log: <path>`. |

### Compare mutation applicability

```sh
"$IPE" Compare-MutationBaseline -Worktree "$CANDIDATE" -Integration "$INTEGRATION" \
  -Base "$RESERVED_SHA" -Feature 'feature-a,feature-b' -Required 'other-feature:01-m2'
```

Use clean checkout roots in the verification window. Supply the reserved full integration commit, not a branch. The candidate must contain that commit. Name every feature being merged, even one without records. `-Required` is optional: add `feature:id` entries for other required records, especially when a test assertion changed; Git target hunks cannot identify those dependencies. Unknown or stale required IDs fail.

The command validates the tracked `{feature}` inventory in both checkouts with the run configuration. It checks applicability, **not** test sensitivity. A missing target is a per-record failure; malformed inventories, dirty trees, interrupted mutations or changed pins stop comparison. Check the reported pins, inventory counts, restored records and retirements (review `staleReason`). Removed records block. Exit 1 for a blocking discrepancy or comparison error. Exit 0 means no blocking discrepancy, not that all records pass.

`HISTORICAL` requires the same feature, ID, record file and failed edits on both sides, outside the merge features and required IDs, with no affected target hunk under [Affected records](#affected-records). Keep those failures visible and track separately. An unexplained discrepancy is not a baseline exception. Run affected mutations as usual; `-Only` and `-AffectedSince` still parse the inventory but an unselected missing target no longer interrupts them. `Merge-Ticket` retains its strict merged-feature check.

### Paired local workflow

`Invoke-LocalWorkflow -Worktree <absolute> -Revision <full HEAD SHA> -Workflow .github/workflows/<file>.yml -Job <id> -RequiredSteps 'Build,Test' [-Checks 'eng/first.ps1,eng/second.ps1'] -Vm <name> -Share <absolute> -Out <new private directory>`

Use on macOS **only for reviewed, trusted build/test code and actions**. Native `act` runs as the local user, can access files and the network, and may install SDKs. It is not a sandbox. Use a dedicated non-elevated Windows session, no credentials, operational data or user `act` defaults. Never run an untrusted PR, release job or privileged workflow. `--dryrun` is not a safety boundary. This optional command neither changes VM settings nor starts the VM. It is separate from `Invoke-FullCheck` and never produces a merge record.

- Requires the Parallels CLI, running Windows VM with Tools and a logged-in user. Configure a dedicated read-only custom share named for its directory (`\\Mac\<name>`, letters, digits, `_` or `-`). Use private paths outside checkouts, `umask 077` and an exclusive machine lease. Install Git, PowerShell 7, `act` (tested 0.2.99), `actionlint` (1.7.12), Node and the workflow's prerequisites on both systems. Allow SDK, package and public action downloads. Windows seeds a disposable install directory from the system .NET installation when present, so `setup-dotnet` can reuse a matching SDK without modifying Program Files. Check the SDK actually selected on each host. Keep `ipe.ps1`, `LocalWorkflow.ps1` and `WorkflowGuest.ps1` beside `ipe.psm1` in any private toolkit copy.
- Supply a clean checkout and the **reviewed** revision, not a moving branch. The command stages a shallow copy of that commit and only the necessary toolkit files, checks the transfer digest, and runs from local disk. Each OS lints the workflow and runs the requested job with `matrix.os` set to its `windows-latest` or `macos-latest` value for synthetic `pull_request` and `push` to `main`. Only this matrix shape is supported. List exact required step names, not their IDs. Optional tracked PowerShell checks run in order without arguments in the disposable checkout after both events. Each event has a 30-minute timeout and each check 10 minutes. Allow time for both hosts.
- Require exit 0 **and** a matching `local-workflow.json` in `-Out`. It records the pins, plan, architectures, successful steps and guest directory. Inspect actual logs for project-specific assertions: `<Out>/payload/logs` and the guest's `<guest>/logs` contain `lint.log`, `pull_request.log`, `push.log`, zero-based `check-N.log` and `.stderr` files. On failure inspect `windows.log` and `.stderr` as well. Preserve evidence privately; remove disposable SDKs, caches and clones when finished. Normal exit removes the staged ZIP; after an interruption check the guest for a surviving job and remove only that run's transfer file before retrying in a fresh directory.
- This tests local behavior, not hosted checkout, branch filters, token permissions, repository protections, cancellation, signing, release authority or deployment. Follow the project's independent hosted acceptance rules.

### Host-local evidence and test identity

After a completed local workflow, run this **on each host**, before removing its disposable directory. Use that host's verified toolkit, a private archive root outside the payload and Git, and the matching receipt's `plan.id` and full revision. The payload is `<Out>/payload` on macOS or the `guest` directory expanded on Windows. No remote reads, shared-folder return channel or rerun of the workflow.

```sh
"$IPE" Save-WorkflowEvidence -Payload "$PAYLOAD" -Root "$ARCHIVE" -Revision "$REV" -PlanId "$ID"
"$IPE" Compare-TrxIdentity -Paths "$FIRST_TRX,$SECOND_TRX,$THIRD_TRX"
```

`Save-WorkflowEvidence` checks the plan and clean checkout pins and archives the plan, event inputs, lint, event and check logs including stderr. To inspect multiple phases also supply `-PhaseRoot 'relative/to/repo' -Phases 'before,after' -Files 'summary.json,tests/Unit_*.trx'`. Use trusted synthetic outputs only. Each selector must match one file per phase; use `/` and optional `*` in the filename only. Basenames within a group must be unique. Each `*.trx` selector compares one suite across phases **from the archived copies**. Each group uses [Save-VerificationEvidence](#save-verification-evidence). A missing file, ambiguous match, failed archive or test discrepancy returns nonzero; preserve successful observations and partial archives, never infer completeness from a manifest. Keep the command output with the receipt. Retry the inspection from intact inputs, not a successful build. If inputs are gone, decide which required outcomes lack proof before rerunning work.

`Compare-TrxIdentity` also runs independently. Use distinct absolute paths for the same suite. It requires complete passing TRX files with one result per definition and compares order-independent identities (test ID, class, method, result test name), printing counts and a digest, not test names. Different identities fail even with equal totals. Equal sets do not establish that a required control was ever discovered. Verify named controls, phase provenance and project-specific requirements separately. Neither command creates a merge record or adds an everyday check.

### Save verification evidence

`Save-VerificationEvidence -Root <existing private run directory> -Stage <label> -Revision <full commit SHA> -Paths <absolute files>`

Archive completed logs **before** reusing a working path or removing a checkout. Example with a pinned revision and the full-check tag used for that run:

```sh
"$IPE" Save-VerificationEvidence -Root "$RUN" -Stage candidate -Revision "$REV" \
  -Paths "$LOGS/$TAG-record.json,$LOGS/$TAG-summary.txt"
```

Use a private directory outside Git and a short stage label such as `candidate`, `integration` or `native-windows`. Each call creates a fresh `<stage>-<short SHA>-<unique ID>/`, even for a retry. Files are copied by basename without overwriting; missing files, duplicate names and `manifest.json` are refused. Save hosts with overlapping filenames separately. Only supply relevant, safe files, not credentials, caches or entire payloads.

On success the command prints the path of `manifest.json`, written last with the supplied stage, full revision and SHA-256 of each copy. Keep that directory immutable: never use it for working output. On failure preserve the inputs and retry into a new attempt. This is a snapshot, not a check result: verify the original pins and verdicts separately. Existing working files such as `last-full-check.json` retain their normal behavior.

### Workflow

| Command | Behaviour |
|---|---|
| `Commit-Change -Worktree -Id -Paths (-Message \| -MessageFile) [-Base]` | The first line must be `<type>(<Id>): ...`. Refuses denied names, segments and LogDir paths. A directory in `-Paths` stands for every changed, deleted or untracked file under it, each checked like a listed path; a deletion already staged with `git rm` is accepted. The staged set must equal `-Paths`. Runs Test-LineEndings and then `git commit -F`. |
| `Merge-Ticket -Integration -Source -Id (-Feature \| -SpecDir) [-Continue] [-Drive]` | Runs `merge --no-ff --no-commit`. A conflict exits 3, leaves the merge in progress, and resumes with `-Continue`. Then, before any check, every mutation record of the feature that is not stale is validated against the merged tree (the `-ValidateOnly` check); a record that no longer matches also exits 3 with the merge left in progress, see "Merge-Ticket and mutation records" below. A tree-equal merge with a passing full-check record skips the checks. Of the line-ending check the report keeps the header, the problems and the verdict, not one line per passing file. Otherwise it runs the full check and the mutations whose files the merge changed, writes their verdict lines into the records and stages them, so the one merge commit carries them. It commits on a pass and runs `merge --abort` on a failure. |
| `Merge-Ticket -Integration -Source -Id (-Feature \| -SpecDir) -FastForwardOnly [-Drive]` | Keeps history linear: rebases the source branch onto the integration tip (`git rebase --no-autostash --no-autosquash --no-update-refs <tip sha>` in `-Source`), verifies the rebased HEAD in the source tree, then runs `merge --ff-only <sha>` in `-Integration`. No merge commit, no push. Both trees must be clean worktrees of one repository, `-Integration` on its branch, and no merge or rebase in progress. A rebase conflict runs `git rebase --abort`, checks both branches are back where they were, and exits 3 naming the conflicting files; resolve by rebasing by hand in `-Source`, run the full check, and rerun. A branch with merge commits that would need a rebase is refused (exit 1; a rebase would drop them). Verification follows the full-check record rule below, for the rebased HEAD: a covering record needs only Test-LineEndings; otherwise Invoke-FullCheck (tag `ff-<Id>`) runs, then the mutations whose files the rebase brought in. On a failure the integration branch is untouched, the source branch stays rebased, and the report names the original sha (`RebasedFrom`; `$null` when no rebase ran). A rebase timeout is aborted through the same check (covered by the abort helper's self-test, not by a provoked timeout); a rebase that stops without a conflict is classified `Ipe.GitFailed` (unit-tested only). `-Continue` is rejected. |
| `Resolve-Ticket -Worktree -TicketFile -Id -CommentFile [-Status] [-NoCommit]` | Sets the status line, ticks the checkboxes, appends the comment under `## Comments`, and commits only that file. |
| `New-TicketWorktree -RepoRoot -Id -Branch -Base [-Path] [-LedgerPath] [-LedgerKey]` | Runs `git worktree add -b`, maps a drive, and records the ledger row. |
| `Update-Ledger -LedgerPath -Ticket [-State] [-Worktree] [-SourceHead] [-Workflow -WorkflowRole] [-Note \| -AppendNote]` | Edits one row of the `\| # \| State ...` table and keeps every other byte. Accepts only workflow ids that match `wf_<16 hex>`. |
| `Export-ReviewFindings -RunDir -Out [-IncludeDropped]` | Writes every kept finding of a code-review run (`verified.json`) to Markdown, with no cap, and adds the failure scenario from `findings.json`. |
| `ReviewBundle -Worktree -Base -Out [-Tag]` | Writes a reviewer's evidence into `-Out` and never changes the tree: `log.txt` (`git log --format=fuller` of base..HEAD), `diffstat.txt` and a byte-exact `diff.patch` (merge-base..HEAD), `files.md` (each changed file's BOM and line endings before and after, flagged `BOM added`, `BOM removed` or `mixed`), `denied-paths.txt` (changed paths Commit-Change would refuse; `.vs` is always denied), `status.txt` (uncommitted paths, listed, not diffed), `full-check\` (copies of `<LogDir>\*-summary.txt` and `last-full-check.json`) and `index.md` (first line `# Review bundle <Tag>`). Only read-only git runs, with `GIT_OPTIONAL_LOCKS=0`. Exit 0 when the bundle is written (flags and denied paths are findings, not failures), 1 on an error. Runs without a config (LogDir `.ipe-logs`, deny segment `.vs`). Line endings are those of the committed blobs; under `core.autocrlf=true` they are normally LF, so BOM changes are the main finding there. |

### Merge-Ticket and mutation records

After `merge --no-commit` succeeds (and again on every `-Continue`), Merge-Ticket checks each active or control record
of the feature against the merged tree: every `find` must match `expectedMatches` times, and the edited file must
exist. When one does not, nothing else runs. The report names each record and why (`FAIL <id>: <file> matches 0,
expected 1`, `FAIL <id>: <file> not found`, or the read error of a record that cannot be parsed), the exit code is 3
and the merge stays in progress. To go on:

1. In `-Integration`, re-point each named record: correct its `find` (and `replace`) to the merged code, or set
   `status: stale` with a `staleReason` when the mutated logic is gone.
2. Stage the record files with `git add`. `-Continue` refuses unstaged changes.
3. Run `Merge-Ticket ... -Continue`. It validates again, then runs the full check and the mutations. A record edited in
   the merge itself (its file differs from both parents) runs again, whichever source file it mutates.

Or give up with `git merge --abort`.

For the records it reruns, Merge-Ticket appends the usual verdict line, with `merge of <source sha> into <tip sha>` in
place of the commit (the merge has none yet), stages the records and commits them in the merge commit. There is no
second commit. If the mutations fail, the records are put back before `merge --abort`. Records outside the tree or
untracked get no verdict line (the report says so). `-FastForwardOnly` makes no merge commit and writes no verdict
lines; run `Invoke-Mutations -CommitVerdicts` on the source branch for those.

`ReviewBundle -Out` rules, all checked before anything is deleted or written:

- `-Out` may be missing (it is created), an empty directory, or a previous bundle (an `index.md` whose first line starts
  with `# Review bundle `, plus only the bundle's own files). A previous bundle's files are replaced, and a stale
  `full-check\` goes with them. Anything else, or a file, is refused.
- `-Out` equal to the tree root, or at or under the git directory, is refused.
- `-Out` inside the tree must be ignored: `git check-ignore -q` must exit 0. This fails closed: a missing `-Out` that only
  a directory pattern (`bundle/`) would match is refused, while a missing child of an existing ignored directory
  (`.agents/x` under `.agents/`) is accepted.

## Mutation records

Each record is a Markdown file in `MutationSpecDir`. It opens with YAML front matter, and the prose stays below it.
The parser reads a small subset of YAML: scalars (plain, single- or double-quoted), integers, `|` and `|-` blocks, and
one `edits:` list of mappings. Write `find` and `replace` as `|-` blocks, so backslashes and quotes need no escaping.

Single edit:

```yaml
---
id: 01-m1
status: active                  # active (expected red) | control (expected to survive) | stale
project: <Short>                # a TestProjects name
filter: '/*/*/<TestClass>/*'    # the test filter for the project's Kind
file: src/<Project>/<File>.cs
expectedMatches: 1
occurrence: 1                   # optional; 1-based; mutate only that match
find: |-
  if (value is null)
replace: |-
  if (false)
---
# 01-m1: <what the mutation breaks>
```

Several edits:

```yaml
---
id: 01-m2
status: active
project: <Short>
filter: '/*/*/(<ClassA>|<ClassB>)/*'
edits:
  - file: src/<Project>/<File>.cs
    expectedMatches: 1
    find: |-
      <original line>
    replace: |-
      <mutated line>
  - file: src/<Project>/<Other>.cs
    expectedMatches: 1
    find: |-
      <original line>
    replace: |-
      <original line>
      <added line>
---
```

A `stale` record needs `staleReason: <why the mutated logic no longer exists>`, and the run skips it. Verdicts are
`red`, `survived`, `build-failed`, `apply-failed`, `hang-killed`, `no-tests` and `error`. `-AppendVerdicts` appends
`- Verified <yyyy-MM-dd> at <short sha>: <verdict>, <failed> failed of <total> (<project>, filter <filter>); restored.`
to each record. `-CommitVerdicts <Id>` appends the same lines and then commits the records that ran, alone, as
`chore(<Id>): mutation verdicts at <short sha>` through Commit-Change (`chore` must be one of `Commit.Types`);
`-VerdictTrailer '<line>'` adds a trailer to that message. Nothing is committed when the run left the tree changed.

### Affected records

`Invoke-Mutations -AffectedSince <ref>` reads `git diff -U0 <ref> HEAD` of the tree and keeps a record when:

- an edit's `find` text, as it stands in the file at HEAD, lies in an added or rewritten hunk of that edit's `file` (or
  the file is new);
- a hunk of that file removed a line equal to a line of the edit's `find` or of its `replace`, leading and trailing
  blanks apart;
- or the record's own file was added or changed since the ref. A record that only gained verdict lines
  (`- Verified ...; restored.`) has not changed, so committed verdicts do not select every record on the next run.

It prints `affected since <ref> (<sha>): N of M record(s) selected, K skipped` and one line per selected record with the
first reason found. With `-Only` it narrows the listed ids. With `-ValidateOnly` it validates only the selected
records. When nothing is selected, a run exits 0 with `mutations: pass (no record is affected, nothing run)`. A stale
record is selected only through its record file. The removed-line rule compares whole lines: a `find` that is part of a
line is caught by the first rule while the text still exists, and by `-ValidateOnly` once it does not.

## Full-check record

`Invoke-FullCheck` writes `<tree>\<LogDir>\<tag>-record.json` and copies it to `last-full-check.json`:

```json
{
  "result": "pass",
  "head": "<40-hex sha>",
  "tree": "<absolute tree path>",
  "dirtyPaths": [],
  "summaryPath": "<tree>\\.ipe-logs\\<tag>-summary.txt",
  "finished": "<ISO 8601 UTC>"
}
```

Merge-Ticket accepts the record only when `result` is `pass`, `head` equals the source HEAD (the rebased HEAD under
`-FastForwardOnly`) and `dirtyPaths` is empty.
An implementer's handoff points to this record instead of restating the results.

## Self-tests

```
pwsh -NoProfile -File <repo-toolkit>/scripts/tests/Run-SelfTests.ps1 [-Name <wildcard>]
```

The runner prints `PASS`/`FAIL` for each test and a total, and exits 1 on any failure. Tests that change git state run
only in throwaway repos under the temp directory. Off Windows the drive-mapping tests check that nothing is mapped. Fixtures are synthetic. The log fixtures are `fixtures\*.txt`, because repos
often gitignore `*.log`.

Run one self-test run at a time. Two copies of the toolkit (for example the skills repo's and a repo's `.kiro\skills`
copy) share the test drive letter `Z:` (on Windows) and the `dotnet run` file cache, so concurrent runs collide.
