# Kiro upgrade regression

The reference producer is the unmodified `291925d` release, not the candidate's fixture helpers. Keep a private archive outside the checkout:

```bash
base=$(mktemp -d)
git archive 291925d | tar -x -C "$base"
pwsh -NoProfile -File tests/compatibility/Test-KiroUpgrade.ps1 -Baseline "$base"
```

On Windows, copy the archive to a local directory first. The script uses temporary Git repositories with the old provider snapshot at its original path. It prepares legacy and partial dual review inputs, exports an exemption and completed repair, and opens an incomplete usage record using the old module. Only then does it load the candidate reader and exercise resume and replay. Keep the snapshot available until workers finish; changing the provider path invalidates resume. The legacy merge case also uses Windows `subst`. The final stage reloads the original module and checks legacy resume, usage and both v2 gates again without replacing any receipts. See [live results](RESULTS.md) for the separate disposable product runs.

Run `pwsh -NoProfile -File repo-toolkit/scripts/tests/Run-SelfTests.ps1 -Sequential -Name 'Test-Help*'` and repeat for `Test-PrepareReview*` (Kiro smoke), `Test-MergeTicketReviewGate*` (legacy), `Test-SpecRouting*`, `Test-V2Gate*`, `Test-Rollout*` (v2), `Test-StateCard*`, `Test-UpdateLedger*` and `Test-Metrics*` (recovery). Run `pwsh -NoProfile -File spec-review/tests/Test-Provider.ps1` and `python3 code-review/scripts/build-recipes.py --check`. Use a process-local Git identity for Windows CLI merge fixtures. The Kiro path needs no Node, Pi or inference server. Separately run `node --test tests/code-review/*.test.mjs` for Pi. Do not submit workflows or reuse a production ledger.
