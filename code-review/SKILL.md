---
name: code-review
description: "Review the current diff, a GitHub PR number, a branch, or a path for correctness bugs, plus reuse, simplification, efficiency, altitude, and conventions cleanups, at an effort level: minimal | low | medium | high | max (default medium), or check repairs against a prior report with repair --base <sha> --findings <path> <head>. Use for code review, reviewing a PR or pull request, reviewing a branch or changes before commit, or finding bugs in a diff. At medium and above, runs parallel finders and an independent verifier as a background Kiro workflow (falling back to sub-agents, then to a single in-context pass). Flags: --comment posts findings as inline GitHub PR comments; --max-findings n|all sets the findings cap; --verify precision|recall|max overrides the verify policy."
---

Review the current diff, or a PR number/branch/path target, for correctness
bugs plus reuse/simplification/efficiency cleanups at the given effort level:
from few high-confidence findings at `minimal` up to many, some of them
uncertain, at `max`.

Arguments: `$ARGUMENTS`

For [implement-spec v2](../implement-spec/RULES-BASE.md#reviews), root routes ordinary coverage through [spec-review](../spec-review/README.md). Use this skill for explicitly requested audits and the [bounded repair protocol](references/repair-review.md); do not expand a prepared assignment into a standalone audit. Standalone defaults below are unchanged.

## Arguments

Parse `/skill:code-review` in Pi, `/code-review` elsewhere, or the caller's instructions if the placeholder was not substituted. Tokens can come in any order.

- **Repair mode**: `repair --base <last-reviewed-sha> --findings <report-path> <repaired-sha>`. Handle this before level parsing. A missing argument or stray `--findings` is an error, not a normal review. Follow [Repair review](references/repair-review.md).

- **Level**: `minimal`, `low`, `medium`, `high`, or `max`, case-insensitive.
  `xhigh` means `max`. No level → `medium`. Treat a token as a misspelled level
  only when it is a single word that is not a flag, PR, branch, or path and is
  clearly meant as a level (e.g. `hihg`, `maximum`, `med`, in any position):
  use the closest level, or `medium` if none is close, and say so in the
  output's notes. Any other word is free text (see below), not a level.
- **Target**: a PR number (`123`, `#123`) or GitHub PR URL; a branch name; or a
  file or directory path. No target → the current diff.
- **`--base <commit-or-ref>`**: explicit comparison base for a local branch target. Resolve both base and head to full commit IDs before gathering the diff. Implement-spec reviews require it. Reject a missing or invalid base, an ambiguous target, or use with a PR, path, or working diff. Never substitute the default branch on error.
- **`--comment`**: after the output, post the findings as inline GitHub PR
  comments.
- **`--max-findings n|all`**: the output cap — a positive integer, or `all` for
  no cap. Default: `all` when the target is a branch, or when the extra
  instructions say this is an implement-spec ticket, cross-ticket or final
  review; otherwise the level's cap in the matrix. An invalid value → that
  default, with a note.
- **`--verify precision|recall|max`**: override the level's verify policy. It
  applies at medium, high, and max. At minimal and low there is no verify step,
  so ignore it with a note. An invalid value → the level's default, with a note.
- **Anything else**: an unknown `--flag` is ignored with a note. Remaining
  free text (a scope restriction, files to focus on, things to skip) is extra
  instructions: pass it to every finder and honor it.

## Level matrix

| Level | Pipeline | Angles | Candidates per angle | Verify policy (default) | Sweep | Default cap |
|---|---|---|---|---|---|---|
| minimal | single careful diff pass, no subagents | one pass: `references/minimal-pass.md` | — | none | no | 15 |
| low | 1 diff pass, no subagents, no verify | one pass: `references/low-pass.md` | — | none | no | 4 |
| medium | 3+5 angles → 1-vote verify | A, B, C + reuse, simplification, efficiency, altitude, conventions (8) | up to 6 | precision | no | 8 |
| high | 3+5 angles → 1-vote verify (recall-biased) | same 8 | up to 6 | recall | no | 10 |
| max | 5+5 angles → 1-vote verify → sweep | A, B, C, D, E + the same 5 (10) | up to 8 | max | yes, up to 8 more | 15 |

For Pi `implement-spec` runs with [conditional efficiency](references/pi-route.md#conditional-efficiency) pinned, apply that decision before dispatching `max` finders. Only the dedicated efficiency finder can be omitted; all other matrix settings stand.

Default cap applies to diff, path and PR targets; branch targets and
implement-spec reviews default to `all` (see Arguments).

Level intro line (give it to every finder):

- **medium**: You are reviewing for **precision** at medium effort: every
  finding you surface should be one a maintainer would act on.
- **high**: You are reviewing for **recall** at high effort: catch every real
  bug a careful reviewer would catch in one sitting. At this level, catching
  real bugs matters more than avoiding false positives. Err on the side of
  surfacing.
- **max**: You are reviewing for **recall** at maximum effort: catch every real
  bug. At this level, catching real bugs matters more than avoiding false
  positives — a missed bug ships. Err on the side of surfacing.

Angle files:

| Angle | File |
|---|---|
| A — line-by-line diff scan | `references/angles/a-line-scan.md` |
| B — removed-behavior auditor | `references/angles/b-removed-behavior.md` |
| C — cross-file tracer | `references/angles/c-cross-file.md` |
| D — language-pitfall specialist | `references/angles/d-language-pitfall.md` |
| E — wrapper/proxy correctness | `references/angles/e-wrapper-proxy.md` |
| Reuse | `references/angles/reuse.md` |
| Simplification | `references/angles/simplification.md` |
| Efficiency | `references/angles/efficiency.md` |
| Altitude | `references/angles/altitude.md` |
| Conventions | `references/angles/conventions.md` |

## Run order

The main agent parses the arguments, gathers the diff once, and prints the
output. In the medium, high and max pipelines, review workers are separate from the implementer and verification is separate from finding. For implement-spec, stop if the independent route is unavailable or incomplete. An inline self-check cannot satisfy that gate.

1. **Phase 0 — Gather the diff** (below). At low, the pass file's one-call
   read replaces it (for a PR target, that read is the Phase 0 PR command).
2. **minimal / low**: read the level's pass file from the matrix, run it
   yourself, and go to Output (`route: inline`, `verification: none at this
   level`).
3. **Choose the route** (medium, high, max). Use the caller's pinned runtime. Delegate only with authorization; otherwise ask if independent review is required, or disclose an inline pass for a standalone review.
   - **Pi:** follow [the Pi route](references/pi-route.md) for `subagents` (Durable) or `subagent` (pi-subagents). Do not install Kiro assets or run Kiro fallback logic. Return here for Output.
   - **Other hosts:** take the first applicable route below. For implement-spec, a launch or verification failure blocks the affected review instead of invoking the fallback described for standalone reviews.

   1. **Workflow route** — the `run_workflow` tool is available (listed among
      your tools, or loadable through tool search). This is the default. Follow
      "Workflow route" below.
   2. **Sub-agent route** — only if `run_workflow` is not available but
      `invoke_sub_agent` is. Follow "Sub-agent route" below.
   3. **In-context** — neither tool is available. Read
      `references/fallback-inline.md` and follow it; it has you read
      `references/inline-bundle.md`, which holds every other reference file
      the route needs.

   In Kiro only, `subagent` is the permissions name and the tool is
   `invoke_sub_agent`. In Kiro CLI with
   Workflows enabled, the main chat often has only `run_workflow`; that is
   expected, not an error.
4. **Output**: read `references/output.md` and follow it. On the workflow
   route, the workflow's report step writes the output for you (W5). On the
   in-context route, follow the bundle's `references/output.md` section,
   which you have already read.
5. **`--comment`**: after the output is printed, read
   `references/github-comment.md` and follow it.

## Workflow route

Details, commands, and file formats: `references/workflow-route.md`. Read it
before W1.

- **W1 — Run folder.** Create
  `~/.local/state/kiro-code-review/runs/<repo>-<target>-<stamp>/` (absolute
  path; outside the reviewed repository). Write `diff.patch` (and
  `diff.full.patch` when a scope filter ran), `pr.json` for a PR,
  `instructions.md` (the extra free text, or `None.`), `context.md` (the short
  bounded impact/reviewer context), and `params.json`.
- **W2 — Install.** Resolve the absolute `KIRO_HOME` once using `references/workflow-route.md` (falling back to `~/.kiro`). Compare `<skill_dir>/assets/workflows/*.workflow.json` with `<kiro_home>/workflows/` and `<skill_dir>/assets/agents/*.json` with `<kiro_home>/agents/`; copy what is missing or different. If the workflow cannot find an installed agent, diagnose a different Kiro home before asking for a restart.
- **W3 — Launch** `run_workflow` with `workflowPath` set to the absolute path
  of `<kiro_home>/workflows/code-review-8.workflow.json` (medium, high) or
  `<kiro_home>/workflows/code-review-10.workflow.json` (max), passing the eleven
  string inputs: `skill_dir`, `run_dir`, `repo_dir`, `diff_path`, `instructions_path`,
  `context_path`, `level`, `level_intro`, `verify_policy` (after
  `--verify`), `candidate_cap`, `findings_cap` (after `--max-findings`).
- **W4 — Hand off.** `run_workflow` returns at once. Reply in one short
  message that the review is running in the background, with the workflow id
  and the run folder, then **end your turn**. Do not poll.
- **W5 — Completion.** When the report step's `code review findings ready:
  <run_dir>/findings.md` message or a run-completed notification arrives, read
  `<run_dir>/findings.md` and print it verbatim. Then, if `--comment` was
  given, follow `references/github-comment.md` using `<run_dir>/findings.json`.
- **W6 — Failure.** If the run failed or paused, or the launch failed, report
  which steps failed and what the run folder holds, and offer to retry in the
  workflow or to finish in context with `references/fallback-inline.md` (its
  partial-fallback paragraph).

## Repair mode

For `repair`, read [references/repair-review.md](references/repair-review.md) instead of the level matrix and normal run
order. Require the prior report, explicit finding IDs, exact base and repaired head commits, a clean checkout at the
head, the patch hash, and focused evidence. Use one independent bounded reviewer: on the workflow route, the
`code-review-repair` recipe (`references/workflow-route.md` W2 installs it). Escalate to a full review only when the
repair touches files outside the previously reviewed diff's file set, adds a new public seam, or the base was rewritten
or integration changed beneath the review. A complete response must give one evidenced verdict per assigned ID and
explicit regression evidence; it is not approval by itself.


Kiro fixes a sub-agent task graph before it starts, and the number of
verifiers depends on dedup, so use separate dispatches. If dispatch 1 cannot
start, follow `references/fallback-inline.md` instead. If dispatch 2 or 3
fails after dispatch 1 succeeded, keep the finder candidates you already have
and finish only the remaining phases in context, as that file describes.

1. **Dispatch 1 — finders.** Read `references/finder-rules.md` and the
   level's angle files. Start one general-purpose sub-agent per angle with
   `invoke_sub_agent`, all in one parallel dispatch with no dependencies
   between them. Each prompt holds: the level intro line; the absolute diff path;
   the short bounded context path; the user's extra instructions; the text of
   `references/finder-rules.md`; the text of exactly one angle file; and the
   candidate cap.
2. **Dedup** the pooled candidates by `references/dedup.md`.
3. **Dispatch 2 - verifiers.** Read `references/verify.md` and run one
   verifier sub-agent per deduplicated candidate, in sequential batches of
   exactly four (the final batch may be smaller). Each worker judges one
   candidate; wait for a batch before starting the next. If a worker fails or
   returns no clear vote, judge that candidate once in context and record the
   incomplete result with `verifier_status` and `fallback_reason` in
   `verified.json`. Carry each non-null fallback reason into the report. Never omit a candidate. If no candidates remain, skip
   this step.
4. **Dispatch 3 — sweep (max only).** Read `references/gap-sweep.md` and run
   one fresh sweep sub-agent with the current list.

The run line says `route: sub-agents` and `verification: independent — one
verifier sub-agent per candidate`.

## Phase 0 — Gather the diff

Run `git diff @{upstream}...HEAD` (or `git diff main...HEAD` / `git diff HEAD~1`
if there's no upstream) to get the unified diff under review. If there are
uncommitted changes, or the range diff is empty, also run `git diff HEAD` and
include the working-tree changes in scope — the review often runs before the
commit. If a PR number, branch name, or file path was passed as an argument,
review that target instead. Treat this diff as the review scope.

- **PR**: always run `gh pr view <pr> --json title,body,baseRefName,headRefName,headRefOid,url`
  for context and `gh pr diff <pr> --color never --allow-escape-sequences > <file>`
  for the unified diff, then read the file (`gh pr diff` refuses to write
  escape sequences to a pipe without that flag, and the raw diff must not go
  to the terminal). For a PR URL, add `--repo <owner>/<repo>` to both. On the
  workflow route the file is `<run_dir>/diff.patch`; otherwise put it in a run
  folder named as in `references/workflow-route.md` (W1). The PR's diff is the
  only review scope — local working-tree changes are out of scope. Never
  substitute a local `git diff` for it (not against `main` or `origin/main`,
  and not even when a local branch looks the same). When you need surrounding
  code, read the files in this checkout, or in a worktree of it, if its
  `HEAD` is the PR's `headRefOid`; otherwise fetch file contents with `gh` or
  `git show <headRefOid>:<path>`. If `gh` is missing or not authenticated,
  say so and ask for a branch or path target.
- **Branch**: resolve both endpoints to commit IDs before gathering the diff. Use `--base` when supplied; only a standalone branch review without it may default to the repository's default branch. Run `git diff --no-ext-diff --no-textconv --no-color <base-sha>...<head-sha>` exactly once for all workers. Record both IDs and use a checkout at the exact head for context. For implement-spec, missing pins, a mismatched worktree, or an unexpectedly empty patch blocks the review instead of producing a clean verdict.
- **Path**: the default commands above, limited with `-- <path>`.
- **Scope restriction**: when the extra instructions limit the review to files
  by glob or type (for example "only Rust files" → `*.rs`) or exclude files
  (for example "skip package-lock.json" → `--exclude '*package-lock.json'`),
  filter the diff with `scripts/filter-diff.py` as
  `references/workflow-route.md` (W1) describes, and say in the notes how many
  changed files were kept and which files were excluded.

If the diff is empty, say there is nothing to review and stop.

## Dedup

The rule is in `references/dedup.md`. On the Kiro workflow route the verify step
applies it; on Pi, sub-agent and in-context routes you do.

## Output

The format, the cap, and the ranking order (most severe first; CONFIRMED
before PLAUSIBLE; correctness before cleanup unless a cleanup finding is
clearly more severe) are in `references/output.md`. The run line, Target, and
Notes are separate list items, and the run line names the route and whether
verification was independent.

## Future extensions (not implemented)

- GitLab `--comment`: one general MR note via `glab mr note`.
