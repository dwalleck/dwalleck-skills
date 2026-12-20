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
- Windows for `Use-Drive` (subst) and `Stop-TestHosts`. On other systems Use-Drive returns the tree unchanged, and
  Stop-TestHosts throws NotSupported.

## Running

```
pwsh -NoProfile -File .kiro\skills\repo-toolkit\scripts\ipe.ps1 <Command> -Name value [-Switch] ...
pwsh -NoProfile -File .kiro\skills\repo-toolkit\scripts\ipe.ps1 help
pwsh -NoProfile -File .kiro\skills\repo-toolkit\scripts\ipe.ps1 help <Command>
```

- `help <Command>` prints that one command's parameters; an unknown name exits 1.
- Pass every path as an absolute path.
- A `[string[]]` parameter takes one comma-delimited string with no space after a comma, unquoted
  (`-Paths C:\t\a.txt,C:\t\b.txt`) or single-quoted as a whole (`-Classes 'FooTests,BarTests'`). From a PowerShell
  script, pass one double-quoted string (`-Paths "$a,$b"`) or `($a, $b -join ',')`. The entry point splits it. These
  forms fail: `a, b` and `@('a','b')` (pwsh hands over two arguments: "unexpected argument"), `'a','b'` (the quotes
  arrive as literal characters, so the paths do not resolve) and an unquoted `$a,$b` in a script (pwsh passes the
  literal text `$a,$b`).
- Each command prints its report lines. The process exit code is the command's `ExitCode`.

| Exit | Meaning |
|---|---|
| 0 | pass |
| 1 | fail, or an error (the message is on stderr) |
| 2 | drive conflict (`Ipe.DriveConflict`): the requested letter maps another tree or is a real drive |
| 3 | merge conflict (`Ipe.MergeConflict`, merge left in progress for the merger to resolve) or rebase conflict (`Ipe.RebaseConflict`, rebase aborted, branches unchanged) |

## Config

Commands look for the config in this order:

1. `-ConfigPath <abs>`.
2. `$env:IPE_CONFIG`.
3. `<main repo root>\.kiro\repo-toolkit.psd1`, then the older name `<main repo root>\.kiro\implement-spec.psd1`. The
   main repo root is the parent of `git rev-parse --git-common-dir` for `-Worktree`, so a worktree finds the main
   checkout's config even when the config is not committed. If both names exist, the command fails with
   `Ipe.ConfigAmbiguous` ("both ... exist; delete one"), also for the commands that run without a config
   (Test-LineEndings, ReviewBundle). `-ConfigPath` and `IPE_CONFIG` skip this lookup.

The config is validated when it is loaded. A missing key, a wrong type or an unknown key throws an error that names
the key. Relative paths resolve against the targeted tree. `Sql.ConnectionFile` goes through environment-variable
expansion, and a relative `ConnectionFile` resolves against the config's directory. The file's contents are never
printed or logged.

### Local overlay

Machine values (a deep clone that needs subst, another SQL port, slower timeouts) go in a **local overlay** beside the
base file instead of in the committed config. The overlay is the base file's sibling `<stem>.local.psd1`
(`repo-toolkit.local.psd1` beside `repo-toolkit.psd1`, `implement-spec.local.psd1` beside `implement-spec.psd1`,
`foo.local.psd1` beside a `-ConfigPath foo.psd1`), for all three lookup routes. It is optional; without one the base
applies as it is. Add `.kiro/*.local.psd1` to the repo's `.gitignore`: the overlay belongs to one machine.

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
    WorktreeSeed    = @{ Copy = @('<ignored build input>'); SkipWorktree = @('<tracked file the build rewrites>');   # optional
                         Install = @{ Command = @('cmd.exe', '/d', '/c', 'npm', 'ci'); WorkingDirectory = 'src\<Web>' } }   # optional install step
                         # or a list of installs, each with optional Triggers and SkipWhenMissing:
                         # Install = @(@{ Command = @('cmd.exe', '/d', '/c', 'npm', 'ci'); WorkingDirectory = 'src\<Web>' },
                         #             @{ Command = @('cmd.exe', '/d', '/c', 'npm', 'ci'); WorkingDirectory = 'tests\<e2e>'; Triggers = @('package.json', 'package-lock.json'); SkipWhenMissing = $true })
    DrivePool       = @('W', 'X', 'Y', 'Z')        # subst letters, tried in order
    MutationSpecDir = '.scratch\{feature}\mutations'
    UseSubst        = $true                        # $false when the repo sits at a short path and builds in place
    TestProjects    = @(
        @{ Name = '<Short>'; Path = 'tests\<Project>\<Project>.csproj'; Kind = 'xunit'; NeedsSql = $false; AllowEmpty = $false }
        @{ Name = '<Short2>'; Path = 'tests\<Project2>\<Project2>.csproj'; Kind = 'tunit'; NeedsSql = $true; AllowEmpty = $false }
    )
    Toolchain = @{                              # optional; absent means the SDK-style defaults below
        BuildMode = 'dotnet'; BuildCommand = 'dotnet'; RestoreMode = 'none'; RestoreCommand = 'nuget'
        TestMode = 'dotnet'; TestCommand = 'dotnet'; FormatMode = 'dotnet'; Configuration = 'Debug'
        Platform = 'Any CPU'; RestoreConfig = 'NuGet.config'
    }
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
    Checkpoint = @{ TagPrefix = '<prefix>/'; Checks = @(@{ Name = '<name>'; Script = 'eng\<check>.ps1'; TimeoutSeconds = 600 }) }   # optional; Invoke-Checkpoint
    Review    = @{ Exclude = @('*package-lock.json', '*.png'); Instructions = @('Also binding: <steering file> in the source tree.'); RequireGate = $true }   # optional; Prepare-Review, Merge-Ticket
    Commit    = @{ Types = @('feat', 'fix', 'test', 'chore'); DenyNames = @('HANDOFF*.md', 'CODE-REVIEW*.md'); DenySegments = @('.vs') }
    Timeouts  = @{ BuildSeconds = 1200; XunitSeconds = 900; TunitSeconds = 900; TunitInner = '10m'; FormatSeconds = 600;
                   GitSeconds = 120; SubstSeconds = 30; SqlStartSeconds = 120; SqlProbeSeconds = 60; CleanupSeconds = 300;
                   FocusedSeconds = 900; MutationHangSeconds = 300; InstallSeconds = 1800; ReviewFilterSeconds = 300 }   # InstallSeconds optional, default 1800; ReviewFilterSeconds optional, default 300
}
```

- `Kind` is `xunit` (run with `dotnet test`) or `tunit` (run with `dotnet run --project ... -- --no-ansi --no-progress
  --timeout <TunitInner>`). When `Toolchain.TestMode` is `vstest`, each project also requires `Assembly` and `AdapterPath`; the
  toolkit runs the configured assembly with `vstest.console.exe` and does not invoke `dotnet test`.
- `Filter` (optional, per project) is a VSTest `/TestCaseFilter` expression that excludes or selects tests on every run
  of that project, for example `Filter = 'FullyQualifiedName!~Contoso.Legacy.&FullyQualifiedName!=Contoso.Api.Tests.Old'`.
  It is allowed only when `Toolchain.TestMode` is `vstest`; anywhere else the config fails with `Ipe.ConfigInvalid`
  (`dotnet test` and TUnit tree-node filters use other syntaxes and are not supported). Invoke-FullCheck applies it, and
  so do Merge-Ticket's full check (plain and `-FastForwardOnly`), Invoke-Focused, Repeat-Tests and Invoke-Mutations.
  A command filter (`-Filter`, `-Classes`, or a mutation record's `filter`) is combined with it as
  `(<Filter>)&(<command filter>)`; either one is used alone when only one is set. There is no bypass: excluded tests
  never run and are not counted. The full-check summary prints `  filter: <Filter>` under the project line, and the
  focused and repeat reports print the combined filter. When a filtered run ends with zero tests (including VSTest's
  `No test matches the given testcase filter` line), the reason reads
  `zero tests ran; project '<Name>' Filter '<Filter>' may have excluded the requested tests`, and a mutation's
  `no-tests` verdict carries the same note.
- `Toolchain` is optional. Its modes are `BuildMode = dotnet|msbuild`, `RestoreMode = none|nuget`, `TestMode = dotnet|vstest`,
  and `FormatMode = dotnet|disabled`. `BuildCommand`, `RestoreCommand`, `TestCommand`, `Configuration`, `Platform`, and
  `RestoreConfig` are required when the table is present. Classic mode runs NuGet restore, full MSBuild, and VSTest in that
  order. `RestoreConfig` is passed to NuGet as `-ConfigFile`; `Configuration` and `Platform` are passed to MSBuild.
- `Warnings.Enabled` is optional and defaults to `$true`. Set it to `$false` for a legacy repository whose warning baseline
  check is not available; full-check reports the warning step as skipped.
- `NeedsSql` runs the project inside `Use-Sql`. With `NeedsSql` set, a skipped test fails the project unless the
  command takes `-AllowSkip`.
- `AllowEmpty` lets the project pass with zero tests.
- `Warnings.Script` is the repo's own warnings check. It is called as `-BuildLog <log> -Baseline <file> -RepoRoot
  <root>` and passes only when it exits 0.
- `ExtraChecks` (optional) adds repo checks to Invoke-FullCheck. Each `Script` is called as `-Base <base sha>
  -RepoRoot <root>` from the tree and passes only when it exits 0 within `TimeoutSeconds`.
- `Checkpoint` (optional) configures Invoke-Checkpoint. `TagPrefix` is a non-empty string; the tag is
  `<TagPrefix><Name>` and must be a valid git tag name. `Checks` is a non-empty list of checks with the `ExtraChecks`
  keys (`Name`, `Script`, optional `TimeoutSeconds`, default 300, at least 1; names unique, case-insensitively). Each
  `Script` is called as `-Base <HEAD sha> -RepoRoot <tree> -Checkpoint <Name>` from the tree and passes only when it
  exits 0 within its `TimeoutSeconds`. It is not an overlay key.
- `Review` (optional) configures Prepare-Review. `Exclude` (optional) is a list of globs removed from every full
  review's diff, as code-review's `filter-diff.py --exclude` matches them (full path or basename; `*` also matches `/`),
  added to the command's `-Exclude`; a repair ignores excluded files when it checks for files outside the reviewed
  diff. `Instructions` (optional) is a list of lines appended to every review's `instructions.md` (and to a repair's
  `assignment.md`), for example a binding steering file. Absent, both are empty. `RequireGate` (optional bool,
  default `false`) makes Merge-Ticket refuse to run without `-ReviewDir` (`Ipe.BadArguments`, nothing merged); set it
  in repos that run implement-spec, so the review gate cannot be skipped. It is not an overlay key.
  `ReviewCleanMerges` (optional bool, default `false`) makes the review gate ask for a review of every file that both
  the ticket and the integration branch changed, even when git merged it without a conflict ("Review gate", "Clean
  merges").
- `WorktreeSeed` (optional) sets up untracked build inputs in every tree New-TicketWorktree creates; absent, nothing
  changes. `Copy` lists repo-relative files or directories that are copied from the main checkout into the same path
  of the new tree; a file that already exists in the tree (tracked content) is kept, never overwritten, and directory
  links are not followed. Every `Copy` path must be git-ignored: the toolkit checks the main checkout before it creates
  the tree and the new tree after the copy, so seeded files never show in `git status` and are never committed.
  `SkipWorktree` lists tracked files the build rewrites; the toolkit runs `git update-index --skip-worktree` on each, so
  their local changes are hidden from `git status` and `git diff` (undo with `git update-index --no-skip-worktree
  <path>`, and do that first if the branch must change the file). Entries must be repo-relative, without `.` or `..`
  segments. A seeded tree holds ignored files, so remove it with `git worktree remove --force <tree>`. Copies reflect
  the main checkout at the time of the call: for example a copied `node_modules` matches the main checkout's
  `package.json`, so a branch that changes `package.json` lacks the new packages until the main checkout reinstalls.
  `Install` (optional) runs one command, or each command in a list, once in the new tree after `Copy` and
  `SkipWorktree`, in list order, so it can refresh a seeded build input to match the branch (for example `npm ci` to
  reinstall `node_modules`). `Install` is one hashtable or a non-empty list of hashtables with these keys. `Command` is a
  non-empty string array whose first element is the executable and the rest are its arguments (a shell builtin such as
  `npm` must be launched through `cmd.exe /d /c`, because the command runs without a shell); `WorkingDirectory` is a
  repo-relative path, without `.` or `..` segments, that must exist in the new tree. `Triggers` (optional, default
  `@('package.json', 'package-lock.json')`) is a non-empty list of bare file names, without `\` or `/`, that mark the
  entry's installed packages stale when a merge changes them. `SkipWhenMissing` (optional, default `$false`) lets an
  entry whose `WorkingDirectory` does not exist in a tree report `install: skipped (<WorkingDirectory> does not exist
  in this tree)` instead of failing; use it for a directory that only some branches have. The timeout comes from
  `Timeouts.InstallSeconds` (optional, default 1800 seconds). The report adds an `install: ran '<command>' in
  <WorkingDirectory> (<seconds>s)` line per entry.
  Sync-Integration and Merge-Ticket (not `-FastForwardOnly`) rerun each `Install` entry in the tree they merge into
  when the merge changes one of its `Triggers` under its `WorkingDirectory`, so a merged package change reaches the
  installed packages before the next build; every other entry reports `install: skipped (the merge changed no
  <Triggers joined with ' or '> under <WorkingDirectory>)`.
  Errors: `Ipe.SeedSourceMissing` (a `Copy` path is missing in the main checkout), `Ipe.SeedNotIgnored` (a `Copy` path
  holds files git does not ignore, in the main checkout or in the new tree after the copy), `Ipe.SeedNotTracked` (a
  `SkipWorktree` path is not a tracked file at `-Base`), `Ipe.SeedFailed` (a copy failed) and `Ipe.InstallFailed` (the
  `Install` command exited non-zero, timed out, or its `WorkingDirectory` is missing without `SkipWhenMissing`). The main-checkout checks
  run before `git worktree add`; a failure after it, including any `Ipe.InstallFailed`, leaves the tree and branch in
  place and names the `git worktree remove --force` and `git branch -D` commands that remove them.
- Add `LogDir` (`.ipe-logs/`) to the repo's `.gitignore`: every tree writes its logs and full-check records there.

## Commands

Every command also takes `-ConfigPath`.

### Core and checks

| Command | Behaviour |
|---|---|
| `Invoke-Git -Worktree -Arguments [-TimeoutSeconds] [-AllowExitCodes] [-Bytes] [-Environment]` | Runs git with long paths on. Throws with git's stderr when the exit code is not allowed. |
| `Search-Worktree -Worktree -Pattern [-Path] [-Fixed] [-IgnoreCase]` | Runs `git grep -n -I --untracked -E` and supports `\|` alternation. Searches worktrees and paths outside the workspace. No match returns an empty result with exit 0. |
| `Edit-File -Path -Find -Replace -ExpectCount [-Occurrence]` | Replaces ordinal text and keeps the file's BOM and newline style. If the match count differs from `-ExpectCount`, it throws `Ipe.MatchCount` and leaves the file untouched. |
| `Get-RunSummary -Path [-Kind auto\|tunit\|xunit\|msbuild]` | Parses a test or build log: totals, failed names, zero tests, warnings and errors. |
| `Use-Drive -Worktree [-Drive] [-Unmap]` | Maps the tree to a free `DrivePool` letter, or reuses an existing mapping. A conflict exits 2. `-Unmap` removes only this tree's mapping. With `UseSubst = $false`, it returns the tree unchanged. |
| `Use-Sql (-ScriptBlock \| -Check) [-Worktree]` | Runs `Sql.StartCommand`, probes `Sql.Server` over TCP, and sets `Sql.EnvVar` from `ConnectionFile` for the block only. A missing file fails closed. The value is never printed. |
| `Stop-TestHosts (-Drive \| -Path) [-ListOnly]` | Lists or kills processes whose command line or executable is under the drive or path, with their child processes. |
| `Test-LineEndings -Worktree -Base [-Path] [-Fix]` | Checks changed and untracked text files against `-Base`. A BOM change fails, and so do mixed CRLF/LF endings. A whole-file rewrite is a warning. `-Fix` normalises mixed files and keeps each file's BOM. |
| `Invoke-Format -Worktree -Base [-Paths] [-Drive]` | Runs `dotnet format whitespace` and then `style` with `--verify-no-changes` on changed `*.cs` files, or `-Paths`, filtered through `FormatExclusions`. An empty file set passes. `Toolchain.FormatMode = disabled` skips the formatter. The formatter child alone gets `DOTNET_CLI_UI_LANGUAGE=en-US`; stderr containing `Required references did not load` fails the pass even when dotnet exits zero. |
| `Compare-Warnings -Worktree -BuildLog [-RepoRoot]` | Runs `Warnings.Script` on a build log. A missing script throws `Ipe.WarningsScriptMissing`. |
| `Remove-LeakedTestDatabases [-List] [-Drop] [-Worktree]` | Lists the databases that match `LeakedDatabasePattern` on the configured loopback server, or drops them with `-Drop`. Lists by default. |

### Runners

| Command | Behaviour |
|---|---|
| `Invoke-Focused -Worktree -Project [-Classes] [-Filter] [-NoBuild] [-TimeoutSeconds] [-Trx] [-Tag] [-AllowSkip]` | Builds and runs one configured project, filtered by class: TUnit `/*/*/(A\|B)/*`, xUnit `FullyQualifiedName~A\|...`. A project `Filter` is ANDed with it. It fails on a test failure, zero tests, or a skip in a `NeedsSql` project. It reports a bounded message under the first failed test before the full log path; every failed test name remains listed. |
| `Invoke-Playwright -Worktree -Script [-Filter] [-WorkingDirectory] [-TimeoutSeconds] [-Tag]` | Runs the existing PowerShell Playwright contract as `pwsh -NoProfile -File <Script> -Filter <Filter>` without a browser-specific assumption. `WorkingDirectory` defaults to `Worktree`; `TimeoutSeconds` defaults to configured `FocusedSeconds`. It writes a bounded log/report and returns 1 for timeout or non-zero exit. |
| `Repeat-Tests -Worktree -Project -Runs [-Classes] [-Filter] [-MaxThreads] [-MinThreads] [-Slowest] [-Trx] [-NoBuild]` | Builds once, then runs n times and prints one line per run. A project `Filter` is ANDed with the command filter. Thread caps apply to the child process only. `-Slowest n` prints the slowest tests, read from the TRX files. |
| `Invoke-FullCheck -Worktree -Base [-Tag] [-Drive]` | Runs a non-incremental solution build, then Compare-Warnings, then every configured project in order with SQL (each with its `Filter`, if set), then Invoke-Format, Test-LineEndings, then each `ExtraChecks` script, and a leaked-database list. Writes `<LogDir>\<tag>-summary.txt` and the full-check record. It never commits. |
| `Invoke-Mutations -Worktree (-Feature \| -SpecDir) [-Only] [-AffectedSince <ref>] [-HangSeconds] [-AppendVerdicts] [-CommitVerdicts <Id> [-VerdictTrailer]] [-RestoreOnly] [-ValidateOnly [-ListAll]] [-NoFinalRebuild]` | Runs the checked-in mutation records with journaling, per-test timeouts, byte restoration, clean-tree checks, and a final rebuild. `-AffectedSince <ref>` selects records affected by changed hunks, removed lines, or changed record files, narrowed by `-Only`; stale records stay skipped. `-ValidateOnly` reports only mismatches and one count line, while `-ListAll` restores the detailed report. `-CommitVerdicts` commits record verdict lines alone through `Commit-Change`; `-RestoreOnly` recovers an interrupted journal. |

### Workflow

| Command | Behaviour |
|---|---|
| `Commit-Change -Worktree -Id -Paths (-Message \| -MessageFile) [-Base]` | The first line must be `<type>(<Id>): ...`. Refuses denied names, segments and LogDir paths. `Commit.DenyNames` entries are case-insensitive file-name wildcard patterns (`*`, `?`, `[...]`), so `CODE-REVIEW*.md` refuses `CODE-REVIEW-fix-delta.md`; an exact name matches only that name. The staged set must equal `-Paths`. Runs Test-LineEndings and then `git commit -F`. |
| `Claim-Ticket -Ticket -Worktree [-WorkingDirectory] -Command [-TimeoutSeconds] [-Tag]` | Runs a caller-supplied command template without embedding a product or host. Only `{ticket}` and `{worktree}` are substituted; all other argument text is passed unchanged. `WorkingDirectory` defaults to `Worktree`, timeout defaults to `FocusedSeconds`, and timeout/non-zero exits return 1 with a bounded log. |
| `Merge-Ticket -Integration -Source -Id (-Feature \| -SpecDir) [-Continue] [-ReviewDir [-FollowUpTicket]] [-Drive]` | Runs `merge --no-ff --no-commit`, preserves conflicts for `-Continue`, and validates every active/control mutation record against the staged merged tree before slow checks. A mismatch exits 3, leaves the merge in progress, and reports how to re-point or mark the record stale; `-Continue` validates again. A tree-equal merge with a passing final post-review full-check record reuses that record and skips a redundant full check. Otherwise it refreshes triggered WorktreeSeed installs, runs the full check and affected mutations; affected verdict lines are staged with tracked records for the merge commit. Failures abort the merge. With `-ReviewDir <run dir>\reviews\<NN>` it first runs the review gate (see "Review gate"): a blocking or decide item no later round has resolved, or test-coverage findings without `-FollowUpTicket <tracker ref>`, is a hard stop (`Ipe.ReviewGateOpen`, exit 1) before any git change, and so are rounds that do not cover the change being merged (`Ipe.ReviewGateInvalid`, exit 1); a pass adds `review gate: pass (...)` to the report. `-FollowUpTicket` needs `-ReviewDir`; config `Review.RequireGate` makes `-ReviewDir` required. On `-Continue` a refused gate leaves the merge in progress as it is. |
| `Merge-Ticket -Integration -Source -Id (-Feature \| -SpecDir) -FastForwardOnly [-ReviewDir [-FollowUpTicket]] [-Drive]` | Keeps history linear: rebases the source branch onto the integration tip (`git rebase --no-autostash --no-autosquash --no-update-refs <tip sha>` in `-Source`), verifies the rebased HEAD in the source tree, then runs `merge --ff-only <sha>` in `-Integration`. No merge commit, no push. Both trees must be clean worktrees of one repository, `-Integration` on its branch, and no merge or rebase in progress. A rebase conflict runs `git rebase --abort`, checks both branches are back where they were, and exits 3 naming the conflicting files; resolve by rebasing by hand in `-Source`, run the full check, and rerun. A branch with merge commits that would need a rebase is refused (exit 1; a rebase would drop them). Verification follows the full-check record reuse rule below, for the rebased HEAD: a covering final record needs only Test-LineEndings; otherwise Invoke-FullCheck (tag `ff-<Id>`) runs, then the mutations whose files the rebase brought in. On a failure the integration branch is untouched, the source branch stays rebased, and the report names the original sha (`RebasedFrom`; `$null` when no rebase ran). A rebase timeout is aborted through the same check (covered by the abort helper's self-test, not by a provoked timeout); a rebase that stops without a conflict is classified `Ipe.GitFailed` (unit-tested only). `-Continue` is rejected. With `-ReviewDir <run dir>\reviews\<NN>` it first runs the review gate (see "Review gate"): a blocking or decide item no later round has resolved, or test-coverage findings without `-FollowUpTicket <tracker ref>`, is a hard stop (`Ipe.ReviewGateOpen`, exit 1) before any git change, and so are rounds that do not cover the change being merged (`Ipe.ReviewGateInvalid`, exit 1); a pass adds `review gate: pass (...)` to the report. `-FollowUpTicket` needs `-ReviewDir`; config `Review.RequireGate` makes `-ReviewDir` required. |
| `Sync-Integration -Worktree -Integration [-Continue]` | Brings the integration branch tip into a ticket branch: runs `merge --no-ff --no-edit <tip sha>` in `-Worktree` (the ticket tree, on its branch, clean, no merge in progress). Both trees must be worktrees of one repository. A tip the branch already contains reports `nothing to merge`. A conflict exits 3 and leaves the merge in progress; resolve each file, stage it, and run `-Continue`, which commits with git's default merge message. Before the transaction it holds dirty/untracked files whose names match `Commit.DenyNames` in a private temporary directory, preserving separate index and working-tree bytes/status (including staged additions), restores them in `finally` on success, conflict, continuation, and install failure, and reports the preserved paths. If the integration tip adds a path that was originally an untracked denied handoff, the merged version remains in `HEAD` and the saved handoff bytes are restored as an unstaged ` M` change; the collision is reported so the handoff cannot enter the merge commit accidentally. Ordinary source changes still refuse the merge. After the merge it reruns, in the ticket tree, each `WorktreeSeed.Install` entry whose `Triggers` the merge changed under its `WorkingDirectory`; each other entry reports `install: skipped`. An install failure keeps the merge commit and names the command to rerun. It never builds or pushes; run Invoke-FullCheck afterwards. |
| `Invoke-Checkpoint -Worktree -Name` | Runs the `Checkpoint` checks on the tree's HEAD and tags that commit when all of them pass. Before any check it refuses a config without a `Checkpoint` section (`Ipe.ConfigInvalid`), a tag name git rejects (`Ipe.BadArguments`), a dirty tree (`Ipe.DirtyTree`, LogDir excluded) and an existing tag `<TagPrefix><Name>` (`Ipe.TagExists`). It then runs every check in order, even after a failure, each with its own timeout, and fails when HEAD moved during the checks. It writes `<LogDir>\checkpoint-<Name>-summary.txt` and the checkpoint record. Only when every check passed does it create the annotated tag `<TagPrefix><Name>` on the tested commit (for example the integration merge commit), with the message `Checkpoint <Name>`, `HEAD: <sha>` and one `<check>: <verdict>` line per check. Any failure exits 1 and creates no tag. It never commits or pushes: the run's own record (for example a checkpoints file) is committed afterwards with Commit-Change, so the tag stays on the commit that was tested. |
| `Resolve-Ticket -Worktree -TicketFile -Id -CommentFile [-Status] [-NoCommit]` | Sets the status line, ticks the checkboxes, appends the comment under `## Comments`, and commits only that file. |
| `New-TicketWorktree -RepoRoot -Id -Branch -Base [-Path] [-LedgerPath] [-LedgerKey]` | Runs `git worktree add -b`, seeds the tree from `WorktreeSeed` when configured, maps a drive, and records the ledger row. |
| `Update-Ledger -LedgerPath -Ticket [-State] [-Worktree] [-SourceHead] [-Workflow -WorkflowRole] [-Session] [-OpenFindings] [-Note \| -AppendNote]` | Edits one row of the `\| # \| State ...` table and keeps every other byte. Accepts only workflow ids that match `wf_<16 hex>`. `-Session` replaces the row's `Sessions` cell with the ticket's current session (Workflows keeps the history); a table without a `Sessions` column is left unchanged and the report says `session not recorded`. `-OpenFindings` (one line, for example `r2:C02, r2:C07`) replaces the row's `Open findings` cell, which the state card shows; a table without that column is left unchanged and the report says `open findings not recorded`. |
| `Register-Run -LedgerPath -Session [-RulesPath] [-HandoffPath] [-RegistryPath]` | Records a root session id (`sess_<guid>`) for a run in the run registry, so the compaction hooks find the run's ledger. Root runs it at run start and on every resume (a resumed root has a new id). The ledger must exist; rules and handoff default to `rules.md` and `handoff.md` beside it. Runs are matched by ledger path and a session is added once. The registry is `-RegistryPath`, else env `IPE_RUN_REGISTRY`, else `~\.local\state\implement-spec\active-runs.json` (`{"runs":[{"ledger","rules","handoff","sessions","updated_utc"}]}`, UTF-8 without BOM, written through a temp file). |
| `Register-Run -LedgerPath -Remove [-RegistryPath]` | Deletes the run's registry entry at run end. A run that is not registered is reported and nothing is written. |
| `Get-RunActivity -LedgerPath [-ActivityPath] [-TranscriptPath] [-RegistryPath] [-MaxLines]` | Read-only diagnostics. Reports latest activity time, recent ledger/transcript lines, throttle/error counts and evidence, registry rules/handoff/session pointers, open verifier sub-agent IDs/status, and observed terminal verifier IDs/status separately. Missing sources and absent status stay `unknown`; terminal workers are not reported as open; the command never writes. |
| `Get-StateCard [-Session] [-Stdin] [-RegistryPath] [-MaxChars 3000]` | The PostCompact hook: prints a state card of at most `-MaxChars` characters for a registered root session (`-Session`, else `session_id` from the hook JSON on stdin with `-Stdin`, else `KIRO_SESSION_ID`): rules path, `Rules version:` and `Model:`; the ledger's `Integration branch`, `Integration base`, `Integration tip`, `Frontier` and `Verification window` bullets; each ticket not `resolved` or `not started` with its Source HEAD, last 3 workflows, Sessions, `Open findings` (`not tracked` without the column) and last 2 notes; the decision IDs with 80-character summaries and `(superseded by X)`; the handoff and its time; and the files to re-read in full. Over the limit it drops the decision summaries, then keeps one workflow per ticket, then cuts whole ticket and decision lines (never a SHA), keeping the handoff line and the re-read list after a truncation marker. The hook's `cwd` is not used: an unregistered session, a missing registry or a lookup failure prints nothing; an unreadable ledger prints one line naming it. Always exit 0. |
| `Write-CompactionNote [-Session] [-Stdin] [-RegistryPath]` | The PreCompact hook: for a registered root session appends `- <yyyy-MM-dd HH:mm>Z: root session <id> compacted (reason <r>, <n> messages, compaction <cid>).` as the last line of the ledger's `## Notes` section (the heading is added when missing; BOM, newlines and every other byte kept), then prints the summarizer instruction to keep commit, decision, finding and workflow IDs verbatim. A failed ledger write still prints the instruction and warns on stderr. An unregistered session prints nothing. Always exit 0 (exit 2 would cancel the compaction). The hook definitions are `implement-spec\hooks\*.json`. |
| `Export-ReviewFindings -RunDir -Out [-IncludeDropped] [-Ticket -DeferredFile]` | Writes every kept finding of a code-review run (`verified.json`) to Markdown, with no cap, and adds the failure scenario from `findings.json`. A bounded repair run (`repair-result.json`, no `verified.json`) is written as a `## Checks` section (`- <id>: <VERDICT>: <evidence>`, then the regression evidence) and its new findings; a finding without `id` gets `R<n>`. Each kept or new finding gets a `- Gate:` line from its category and verdict, the header counts them, and the gate file `<Out without extension>.gate.json` is written beside `-Out` (see "Review gate"). With `-Ticket <NN\|cross\|final> -DeferredFile <run dir>\deferred-findings.md` (both or neither) the deferred findings are added to that file, one row per (ticket, finding). |
| `Prepare-Review -Worktree -Base -Head -Label -Scope [-Level medium\|high\|max] [-VerifyPolicy] [-FindingsCap] [-Ticket] [-Spec] [-Rules] [-ImpactNote] [-Evidence] [-Exclude] [-Model] [-PriorRunDir -PriorReport -FindingIds [-Integration] [-Full -Escalation outside-files\|new-seam\|base-changed [-EscalationNote]]] [-ReviewFilterSeconds] [-SkillDir] [-KiroHome] [-StateRoot]` | Prepares a code-review workflow run and prints the complete `run_workflow` call (`workflowPath`, `runLabel`, `modelId`, `inputs`) to pass unchanged; it never launches. `-Base`/`-Head` resolve to full SHAs; `-Rules`, `-ImpactNote`, `-PriorReport`, `-PriorRunDir` and each `-Evidence` must be absolute and exist; an impact note over 8000 characters prints a warning. A full review writes `<StateRoot>\<repo>-branch-<Label>-<stamp>\` (`diff.patch` from `Base...Head`, filtered through code-review's `filter-diff.py` with `uv` when `Review.Exclude` or `-Exclude` is set, `instructions.md` in the implement-spec "Ticket review" form with absolute paths, `params.json`, `launch.json`); level data (recipe, pipeline, verify policy, candidate cap, intro line) is read from the skill's `SKILL.md`. `-PriorRunDir` makes it a repair: a bounded review (recipe `code-review-repair`, `<repo>-repair-<Label>-<stamp>\` with `repair.patch` from `Base..Head`, its SHA-256, `assignment.md`) needs the worktree clean at `-Head`; it is refused (`Ipe.BadArguments`) when the repair changes files outside the prior run's diff or the base moved (not an ancestor of `-Head`, or not the prior review's head), naming the `-Full -Escalation` value to use. A repair range that holds a merge of a commit not already in `-Base` needs `-Integration <integration worktree>` (refused without it), so the merged commit is checked against that tree's HEAD instead of being taken for a sync; the tree must be another worktree of the ticket's repository, checked as `Sync-Integration` checks its `-Integration` (a separate clone, another repository, a folder that is no git tree and the ticket's own tree are refused), have a branch checked out, and not already hold `-Head`. A full review (no `-PriorRunDir`) refuses `-Integration` like the other repair-only arguments. A merged commit on the integration branch counts as a moved base; only the files that also differ from that tip are the repair's, and the bounded patch is limited to them (`patch_limited: true` in its `params.json`; `false` otherwise). A merged commit that is not on the integration branch is part of the repair: its files stay in both patches, count toward `outside-files`, and the report names the merge in a `note:` line. `-Full -Escalation` prepares a full review and is refused unless its condition holds (`new-seam` needs `-EscalationNote`); it also writes the bounded repair run of the same IDs (`RepairRunDir`, `repair_run_dir=` and a second call in the report), and after an integration merge the full diff starts at the merged tip. The model is `-Model`, else the rules file's `Model:` line (a `<...>` placeholder counts as unset), else omitted with a note. Recipes and both step agents are copied into `<KiroHome>` (default `$env:KIRO_HOME` or `~\.kiro`) when missing or different. The report ends with a ledger note for `Update-Ledger -AppendNote` and the call. |
| `Prepare-Review -ResumeRunDir [-SkillDir] [-KiroHome]` | Reinstalls the recipes, lists the finders whose `candidates\<angle>.json` holds a JSON array (`kept:`) and the rest (`to run:`), and prints the run's saved `launch.json` call. Relaunching it with the same `run_dir` reruns only the missing finders. Deletes nothing. |
`Prepare-Review` writes a short `context.md` beside each run's diff or repair patch and includes its absolute `context_path` in
`params.json`, `launch.json` and repair `assignment.md`. The receipt contains only the repository/source-tree and base/head
pins, diff or repair-patch path, patch hash, finding IDs, ticket/spec/rules/impact/evidence paths, scope and one escalation
condition and computed escalation note. Use `-ReviewFilterSeconds` (aliases `-ReviewFilterTimeoutSeconds`, `-FilterTimeoutSeconds`, and `-TimeoutSeconds`)
to override the configured `Timeouts.ReviewFilterSeconds`; configless callers keep the 300-second fallback. Resume keeps valid
candidate arrays, rebuilds a missing `context.md` and `context_path` from the saved `params.json` (or refuses with a re-preparation error when the pins are unavailable), recomputes `repo_matches_head` against the current source-tree `HEAD`, reruns only missing angles, and proceeds to verify/report with missing-angle accounting.

| `ReviewBundle -Worktree -Base -Out [-Tag]` | Writes a reviewer's evidence into `-Out` and never changes the tree: `log.txt` (`git log --format=fuller` of base..HEAD), `diffstat.txt` and a byte-exact `diff.patch` (merge-base..HEAD), `files.md` (each changed file's BOM and line endings before and after, flagged `BOM added`, `BOM removed` or `mixed`), `denied-paths.txt` (changed paths Commit-Change would refuse; `.vs` is always denied), `status.txt` (uncommitted paths, listed, not diffed), `full-check\` (copies of `<LogDir>\*-summary.txt` and `last-full-check.json`) and `index.md` (first line `# Review bundle <Tag>`). Only read-only git runs, with `GIT_OPTIONAL_LOCKS=0`. Exit 0 when the bundle is written (flags and denied paths are findings, not failures), 1 on an error. Runs without a config (LogDir `.ipe-logs`, deny segment `.vs`). Line endings are those of the committed blobs; under `core.autocrlf=true` they are normally LF, so BOM changes are the main finding there. |
| `Save-VerificationEvidence -Root -Stage -Revision -Paths` | Requires an existing private non-Git run directory, a lowercase stage label, a full 40-hex revision, and unique existing input basenames. Copies bytes into a fresh stage/short-SHA/attempt directory, hashes each copy, and writes `manifest.json` last with the stage, revision, and SHA-256 values. The attempt is immutable and is a snapshot, not a verdict; archive the command result separately. |

`ReviewBundle -Out` rules, all checked before anything is deleted or written:

- `-Out` may be missing (it is created), an empty directory, or a previous bundle (an `index.md` whose first line starts
  with `# Review bundle `, plus only the bundle's own files). A previous bundle's files are replaced, and a stale
  `full-check\` goes with them. Anything else, or a file, is refused.
- `-Out` equal to the tree root, or at or under the git directory, is refused.
- `-Out` inside the tree must be ignored: `git check-ignore -q` must exit 0. This fails closed: a missing `-Out` that only
  a directory pattern (`bundle/`) would match is refused, while a missing child of an existing ignored directory
  (`.agents/x` under `.agents/`) is accepted.

The staged paths remain staged when `Commit-Change` refuses for line endings. Run the exact command from the refusal, for example
`pwsh -NoProfile -File ipe.ps1 Test-LineEndings -Worktree '<tree>' -Base '<base>' -Path <path[,path]> -Fix`, then rerun
`Commit-Change` with the same paths.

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
`-CommitVerdicts <Id>` appends the same line and commits the records that ran, alone, as `chore(<Id>): mutation verdicts at <short sha>` through `Commit-Change`; `-VerdictTrailer` adds a trailer. `-VerdictLabel` is used by Merge-Ticket for the uncommitted merge label. `-AffectedSince <ref>` reads `git diff -U0 <ref> HEAD` and selects a record when an edit's find span is in a changed hunk, a removed line matches its find or replace text, or the record file itself changed (verdict lines alone do not count). `-Only` narrows the selected set. `-ValidateOnly` checks the selected records without changing files. Merge-Ticket validates all active/control records before checking, leaves a mismatch in progress with exit 3, and validates again on `-Continue`; it reruns only affected records and stages their verdict lines when the records are tracked.

Script record: name `script: <repo-relative .ps1>` instead of `project:` (a record with both, or with neither, is
invalid). The path must end in `.ps1` and have no `.` or `..` segments, and the file must exist unless the record is
`stale`. Use it for tests that no `TestProjects` entry runs, such as browser tests behind a wrapper script.
Invoke-Mutations applies the edits and then runs `pwsh -NoProfile -File <script> -Filter <filter>` from the tree root
(`-Filter` only when the record has a `filter`), under the hang limit, with output in `<LogDir>\<tag>-<id>-script.log`.
There is no build step and no final rebuild for it: the script builds whatever it needs. Exit 0 is `survived`, any
other exit is `red` (detail `exit <n>`), and no exit within the hang limit is `hang-killed`. Failed and total counts
are 0, and the verdict line names the script in place of the project.

```yaml
---
id: 02-m1
status: active
script: eng/Run-WebE2E.ps1
filter: 'payment summary'
file: src/<Project>/Scripts/<file>.ts
expectedMatches: 1
find: |-
  <original line>
replace: |-
  <mutated line>
---
```

## Full-check record

`Invoke-FullCheck` writes `<tree>\<LogDir>\<tag>-record.json` and copies it to `last-full-check.json`. It continues to
record every observed dirty path, including intentionally untracked handoff files:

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

For record reuse, the toolkit filters only paths whose final file name matches a configured `Commit.DenyNames` wildcard,
case-insensitively, such as `HANDOFF*.md`. Those files are intentionally excluded from commits and do not change the
committed source tree. Ordinary untracked paths, denied segments, and names that match a deny-name pattern not present in
the configuration remain dirty and invalidate reuse. `Merge-Ticket` reuses a passing final record when the merged tree
equals the source HEAD tree and the record covers that source HEAD; it does not launch a second full check. A non-covering
record runs the normal full check and mutations. `-FastForwardOnly` applies the same rule to the rebased source HEAD.
An implementer's handoff points to this record instead of restating the results.

## Checkpoint record

`Invoke-Checkpoint` writes `<tree>\<LogDir>\checkpoint-<Name>-record.json` (UTF-8, no BOM) beside
`checkpoint-<Name>-summary.txt`:

```json
{
  "name": "<Name>",
  "tag": "<TagPrefix><Name>",
  "head": "<40-hex sha>",
  "result": "pass",
  "checks": [
    { "name": "<check>", "script": "eng\\<check>.ps1", "verdict": "pass", "exitCode": 0, "timedOut": false, "timeoutSeconds": 600 }
  ],
  "tagged": true,
  "finished": "<ISO 8601 UTC>"
}
```

`result` is `fail` and `tagged` is `false` when any check failed, timed out or has no script, or HEAD moved. A
verdict is `pass`, `FAIL (exit <n>)`, `FAIL (timed out after <n> s)` or `FAIL (script missing: <path>)`, as in the
full-check summary. When every check passed but `git tag` fails, the run still writes the summary and record, with
`result` `fail`, `tagged` `false` and the failure name `git tag`, and exits 1. The report ends with `tag: created
<tag> on <short>`, `tag: not created (failed: <names>)` or `tag: not created (git tag failed: <error>)`, the
summary and record paths, and `checkpoint: pass` or `checkpoint: FAIL (<names>)`.

## Review gate

Export-ReviewFindings gates every kept finding of a review run, and every new finding of a bounded repair run, from its
category slug (code-review `references\output.md`) and verdict alone. The category is trimmed and lower-cased; the
verdict is trimmed, a trailing ` (self-check)` is dropped, and it is compared case-insensitively.

| Category | Verdict | Gate | Handling |
|---|---|---|---|
| `test-coverage` | any | `follow-up` | `test-coverage`: not blocking; root files one follow-up ticket per source ticket for all of them before the merge |
| `conventions` | any | `deferred` | `conventions`: kept for /retro, never fixed in the run |
| `reuse`, `simplification`, `efficiency`, `altitude` | any | `deferred` | `cleanup`: fixed at the cross-ticket or final review |
| any other slug (the correctness group, an empty slug included) | `CONFIRMED` | `blocking` | fixed before merge |
| correctness group | `PLAUSIBLE`, or any other or empty verdict | `decide` | fixed within the ticket's acceptance criteria, or kept with a disposition the bounded repair reviewer checks |
| correctness group | `unverified (sweep)` | `deferred` | `unverified`: recorded, not blocking |

Dropped findings get no gate.

**Round files.** A ticket's rounds live in `<run dir>\reviews\<NN>\`. A round is `<n>.md` (n a positive integer);
when one round has two runs (an escalated repair prepares a full and a bounded run together) they are
`<n>-<label>.md`, for example `3-full.md` and `3-repair.md`. Export writes `<n>[-<label>].gate.json` beside each.

**Gate file**, version 1, UTF-8 without BOM, LF:

```json
{
  "version": 1,
  "kind": "review",
  "runDir": "<code-review run folder>",
  "report": "<the -Out path>",
  "review": {
    "base_sha": "<reviewed base>", "head_sha": "<reviewed head>",
    "source_tree": "<absolute source tree>", "context_path": "<absolute context.md>",
    "patch_path": "<absolute diff or repair patch>", "patch_sha256": "<SHA-256>"
  },
  "ticket": "<-Ticket value or null>",
  "findings": [
    { "id": "C1", "location": "src/a.cs:41", "category": "correctness", "verdict": "CONFIRMED",
      "gate": "blocking", "handling": null, "summary": "..." }
  ],
  "checks": [ { "id": "medium-1:C1", "verdict": "RESOLVED" } ]
}
```

`kind` is `review` (`verified.json`) or `repair` (`repair-result.json`); `checks` is empty for `review`. `gate` is
`blocking`, `decide`, `deferred` or `follow-up`; `handling` is `cleanup`, `unverified` or `conventions` for
`deferred`, `test-coverage` for `follow-up`, and `null` otherwise. Current exports also write the `review` receipt. Before
merging, `Merge-Ticket` validates every receipt against its run's `params.json`, patch hash and context/patch files, then
checks that the rounds cover the change that would merge (see "What the rounds must cover" below).

**deferred-findings.md**, one per run, written by Export-ReviewFindings with `-Ticket -DeferredFile` and rebuilt whole
on every call (UTF-8 without BOM, LF). It has the sections `## Cleanup`, `## Unverified` and `## Conventions`, each with
a `| Ticket | Round | Finding | Location | Category | Summary |` table. Round is the `-Out` base name (`1`,
`2-repair`). A (Ticket, Round, Finding) triple already in a section is not added again, so re-exporting a round adds
nothing while a later round's finding that reuses an ID (code-review numbers `C01` and repairs `R1` afresh in every
run) gets its own row; cells are trimmed, newlines become spaces and `|` is escaped. Blocking, decide and test-coverage findings
are never rows.

**Merge-Ticket -ReviewDir.** It reads every file in the folder matching `^(\d+)(-[A-Za-z0-9._-]+)?\.gate\.json$`; other
files are ignored. A round is the file's number, and every file with that number belongs to it; the latest round is
the largest. An item is a finding with gate `blocking` or `decide`, or a check whose verdict is not `RESOLVED`, in
any round. IDs compare by the part after the last `:`, so a check `medium-1:C1` names finding `C1`. An item stays open until a check for the same ID exists in a later round number; a check closes only the items of the most recent earlier round that holds that ID, and
decides (`RESOLVED` closes it, any other verdict is itself an open item). So a blocking or decide ID closes only
through a later round whose check for it is `RESOLVED`: an ID a repair round's `-FindingIds` leaves out stays open,
and an ID a later full run reuses for a new finding is not closed by an earlier check. A promoted ID that was
deferred is enforced only once a later round checks it. Any `follow-up` finding in any round needs `-FollowUpTicket`; Merge-Ticket checks only that a reference was
passed, not the tracker. Open items or a missing follow-up throw `Ipe.ReviewGateOpen` (exit 1), naming the latest round, each
open ID with its gate or check verdict, and the test-coverage IDs; nothing is merged and, on `-Continue`, the merge in
progress is left as it is. No round file, bad JSON, a `version` other than 1 or a missing `findings` list throws
`Ipe.ReviewGateInvalid`. A pass adds `review gate: pass (round <n>, <d> deferred, follow-up <ref | none needed>)` to the
report.

**What the rounds must cover.** The gate compares content, not commit IDs: the reviewed change must be the change that
would land on the integration branch. So a bounded repair round passes, and so does a `Sync-Integration` or a
`-FastForwardOnly` rebase after the last review, as long as the integration branch changed no file the ticket changes.
Three checks, each a hard stop
(`Ipe.ReviewGateInvalid`, exit 1) before any git change:

1. **The rounds link up.** A review's patch *starts* at its `review.base_sha` for a bounded repair (`git diff
   base..head`) and at the merge base of its `base_sha` and `head_sha` for a full review (`git diff base...head`).
   Walking back from the latest round, a round is anchored when one of its reviews starts on the integration branch (its
   start is an ancestor of the tip). Until a round is anchored, every review in it must have the head the round before
   it reviewed as its `base_sha`, and must start there. One exception: a full review whose base was rewritten away (an
   amended or rebased fix) starts further back, and counts when it starts at the head of an older round; the walk goes
   on at that round. So a full review of the ticket anchors, a bounded repair review links to the round before it, and
   the full run of an escalated repair anchors when it starts from a merged integration tip. A bounded repair run whose
   `params.json` has `patch_limited: true` is left out of the chain: `Prepare-Review` limited its patch to the repair's
   own files after a sync merge in the repair range, which happens only in an escalated repair, so export both runs of
   such a repair, since a round holding only the limited bounded run is refused. A bounded run with `patch_limited:
   false` shows the whole range and counts on its own; one prepared before the field was recorded counts as limited
   when its `escalation` is set. Every round walked or passed over on the way to an older round must hold one
   `head_sha`, and the latest round's `source_tree` must be `-Source`. Rounds the walk does not reach only reconcile
   findings.
2. **The integration branch matches where the review started.** For every file of the ticket's change, four commits
   hold the same content: an anchoring review's start (one such review is enough), the merge base of the tip and the
   last reviewed head, the merge base of the tip and the `-Source` HEAD, and the tip. A file of the ticket's change in
   a folder the integration branch removed after the merge base of the tip and the last reviewed head (all its files
   deleted or renamed, as when
   `src/Billing/` becomes `src/Payments/`) fails this check too, although no path list names it: git's merge moves
   such a file to the renamed folder or stops on it (`merge.directoryRenames`), and no round showed it there. So does
   the mirror case: a file the integration branch added after that merge base to a folder the ticket's change removed
   (the ticket renamed `src/Billing/` and the integration branch then added `src/Billing/Extra.cs`). Merging
   the tip in does not make either pass, even when git moved the file without a conflict; it needs a full review of the
   synced branch.
3. **Nothing changed after the last review.** For every file of the ticket's change, the last reviewed head and the
   `-Source` HEAD hold the same content. A sync merge that brought in only other tickets' files passes; a new commit
   needs a review round of its own.

A file that fails check 2 or 3 only because the integration branch changed it too can still pass as a clean merge
(below).

"The ticket's change" is every file that differs between the merge base of the tip and the last reviewed head and that
head, plus every file that differs between the merge base of the tip and the `-Source` HEAD and that HEAD. Files matching
an exclude recorded by a review of the rounds walked (`diff.exclude` in its `params.json`) are outside checks 2 and 3, as
they are outside the review: the gate does not stop a change to an excluded file (a lock file, a generated bundle, a
visual baseline) made after the last review or on both sides of the merge. Two commits with more than one merge base
(a criss-cross merge) are refused, because the review patch and the merge would each pick a base.

**Clean merges.** A file many tickets edit, such as a route table, a registration list or a mutation record that a
merge appends a verdict to, would cost every later ticket a review round under checks 2 and 3 alone. So when the
integration branch changed such a file and the ticket branch has that change merged in (`Sync-Integration`, or a rebase
onto it), the gate compares the whole `-Source` tree with git's own merge of the last reviewed head and the integration
commit the `-Source` HEAD holds (`git merge-tree --write-tree`, git 2.38 or later):

- a file that is the same in both, and not conflicted in that merge, is accepted: it is exactly git's automatic merge;
- any other path outside the excludes is refused, also one the integration branch never touched under that name (git
  follows renames, so a merged change can sit at the renamed path).

Each side was reviewed, by this ticket's rounds and by the other ticket's; nobody reviewed the combined file, and the
full check that follows the sync is what tests it. A conflict resolved by hand (to either side or a mix), an edit after
the merge, and a file the review's start already differed in still need a review. So does a shared file whose
integration change is not in the ticket branch yet: the gate then asks for the sync, and nothing more if the merge is
clean. An accepted merge stands when the integration branch moves on afterwards in files the ticket does not change.
"Git's own merge" is the merge this repository is configured for: a merge driver set in git config or `.gitattributes`
(`merge=ours`, say) decides the result here as it does in `Sync-Integration`, so a repo that uses one to discard a side
should set `ReviewCleanMerges`. With an older git no file is accepted this way. `Review.ReviewCleanMerges = $true` in
the config turns the acceptance off, so every shared file needs a review. The comparison writes the merged tree's
objects into the repository's object store; no ref, index or working tree changes.

When a review is needed, the one that always restores coverage is a full review of the branch as it is now, cut from
the integration tip after the tip is merged in (`Sync-Integration`, or a rebase onto it): `Prepare-Review -Base <tip> -Head <ticket head>`
without `-PriorRunDir`, exported as the next round. A commit after the last review can instead take a bounded repair
review from that head when the ticket has finding IDs to check, and an escalated repair (`-Full -Escalation
base-changed`) after a sync restores coverage too, with both of its runs exported (its bounded run is the limited one).

## Self-tests

```
pwsh -NoProfile -File .kiro\skills\repo-toolkit\scripts\tests\Run-SelfTests.ps1 [-Name <wildcard>]
```

The runner prints `PASS`/`FAIL` for each test and a total, and exits 1 on any failure. Tests that change git state run
only in throwaway repos under `%TEMP%`. Fixtures are synthetic. The log fixtures are `fixtures\*.txt`, because repos
often gitignore `*.log`.

Run one self-test run at a time. Two copies of the toolkit (for example the skills repo's and a repo's `.kiro\skills`
copy) share the test drive letter `Z:` and the `dotnet run` file cache, so concurrent runs collide. The reusable dirty-path
and tree-equal merge regressions are `Test-ReusableDirtyPaths*`, `Test-MergeTicketTreeEqual*`, and
`Test-MergeTicketFastForward*`; run each selected self-test command sequentially.
