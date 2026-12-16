---
name: repo-toolkit
description: >-
  Build, test, full check, focused test run, mutation run, worktree search,
  line endings/BOM, warnings baseline, commit, merge, review bundle, local
  GitHub workflow verification on macOS and Parallels Windows: in a repo
  with a .repo-toolkit.psd1 config (or .kiro/repo-toolkit.psd1, or
  .kiro/implement-spec.psd1), run
  every one of these through scripts/ipe.ps1 instead of hand-written dotnet,
  git or PowerShell scripts. Also: subst drive mapping for deep paths, SQL
  container start and connection setup for tests, leaked test databases,
  ledger and ticket updates, review findings export, mutation baseline comparison,
  host-local evidence archival and TRX test identity comparison. Most commands need
  that config; Test-LineEndings and ReviewBundle also run without it.
  DO NOT USE to decide which tests to write.
---

# repo-toolkit

One PowerShell toolkit for a repo's build, test, check and git chores. Every command runs with a timeout, long
paths on, and the repo's values from its config.

    pwsh -NoProfile -File <this skill's folder>/scripts/ipe.ps1 help
    pwsh -NoProfile -File <this skill's folder>/scripts/ipe.ps1 <Command> -Name value [-Switch] ...

Runs on Windows, macOS and Linux; the drive mapping is a Windows long-path workaround and does nothing elsewhere.
For paired local CI simulation, read [Invoke-LocalWorkflow](scripts/README.md#paired-local-workflow) first. It executes trusted code on both hosts, not in a sandbox.

For historical mutation failures use [Compare-MutationBaseline](scripts/README.md#compare-mutation-applicability). For paired workflow archives or phase membership use [Save-WorkflowEvidence and Compare-TrxIdentity](scripts/README.md#host-local-evidence-and-test-identity).

Read [scripts/README.md](scripts/README.md) before the first call: commands, config (base file plus local overlay),
exit codes and self-tests. When the toolkit lacks a job, add the job to the toolkit rather than writing a one-off
script.
