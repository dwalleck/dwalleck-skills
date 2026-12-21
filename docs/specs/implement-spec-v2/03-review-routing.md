# 03 — Prepare and resume the required review

**Blocked by:** [02](02-spec-review.md). · [Spec](./README.md)

As root, I need `Prepare-Review` to select the right provider, pin the assignment and resume only unfinished work. This ticket prepares evidence; it does not yet authorize v2 merges.

## Implementation checkpoint

Implemented [opt-in review preparation](../../../repo-toolkit/scripts/README.md#opt-in-specification-review-preparation) in `Prepare-Review` and `SpecRouting.ps1`. `Run-SelfTests.ps1 -Sequential` filters `Test-SpecRouting*`, `Test-PrepareReview*` and `Test-Help*` passed 28/28 on both macOS and Windows 11 via Parallels on the final run. The legacy exclusion test initially lacked `uv` on Windows, then passed on rerun. All six offline `spec-review/tests/Test-Provider.ps1` groups passed on both. No paid workflow launched. V2 receipts are preparation artifacts only; ticket 04 owns enforcement.

## Deliverable

Extend `repo-toolkit/scripts/ipe.psm1` and CLI help. Separate profile resolution from `Get-IpeReviewLevel`, angle discovery and `code-review-8` asset validation. Reuse existing patch, context and receipt generation. Update asset installation, `Invoke-IpeReviewResume` and relevant workflow tests. Keep v2 opt-in until gate enforcement is ready.

## Acceptance criteria

- [x] Resolve a versioned run policy from repository configuration, authorized run decisions and ticket requirements. Record the effective requirement, reason, protected paths, required axes and policy version independently of reviewer output. A caller can request stronger coverage but cannot lower the required policy. Reject conflicting or unknown options.
- [x] `Prepare-Review -Profile ticket|sensitive|foundation|integration` prepares the correct recipe from 02 and prints launch inputs. `audit` routes to existing comprehensive recipes. Preserve existing `-Level`, legacy defaults, model decisions and bounded repair entry points. Do not require eight-finder assets for lightweight reviews.
- [x] `-Profile none -Reason …` emits a pinned exemption request and no launch, never a synthetic clean review. Require an approved reason and validate all changed paths including old/new rename paths and deletions. Unknown, mixed-risk or protected changes cannot qualify solely by extension. Default uncertain cases to review or a decision.
- [ ] Eligible examples: wording-only docs, generated metadata, mechanical formatting or isolated reporting helpers with checks. Authorization, locks, evidence validation, public contracts and material behavioral changes are not exempt. Path rules set a floor; semantic risk can elevate it. Record the coordinator's classification before launch.
- [x] Bind run/ticket, profile, required axes, assignment identity, policy, immutable base/head/tree and patch hash, scope, input pointers and applicable exclusions into the receipt. Use the committed candidate, not a moving checkout. Print a concise selection reason.
- [x] Resume a partial dual review by retaining a valid completed axis and preparing only the missing work. Reject stale pins, changed policy/input identity or mismatched artifacts. Never silently restart a completed review or reduce required coverage. A changed candidate requires fresh applicable coverage.

## Verification

Exercise all routing paths with temporary repos and fixture assets. Include a protected file renamed into docs, mixed docs/product changes, malformed settings, no-launch exemptions, legacy `-Level medium`, missing assets and interruption after one dual-axis result. Verify old merge gates cannot accidentally consume an unfinished v2 request.
