# One independent axis

1. Read the supplied assignment, not the ledger or a tracker. Verify version 2, your axis in `assigned_axes`, and the profile's `required_axes`: ticket → ticket; sensitive → ticket + correctness; foundation → foundation; integration → spec + standards. If you cannot establish your identity or the assigned destination, stop with an error and no result.
2. Use the absolute `patch_path` supplied by the preparer. It has pinned the patch bytes; do not regenerate a diff. Read `spec`, `tickets`, `decisions`, `impact_note` and `evidence` within `scope`. Foundation also requires `downstream`; integration covers the complete spec. Standards additionally requires `standards` and `tooling`. Empty decisions or standards arrays explicitly mean none. Missing, truncated or inaccessible required inputs mean incomplete. Page through the full assigned material.
3. Verify the head tree with `git -C <repo_dir> rev-parse <head_sha>^{tree}`. Inspect surrounding code only at the assigned revisions, e.g. `git -C <repo_dir> show <head_sha>:<path>` or `git -C <repo_dir> grep -n <pattern> <base_sha> -- <path>`. Quote arguments as needed. Never use mutable HEAD, working files, untracked files or sibling reports. If pins disagree or review cannot finish, mark incomplete.
4. Apply only the named axis. Write one UTF-8 JSON object to the exact assigned artifact path. Construct a new object with exactly nine keys: `version`, `assignment_id`, `attempt_id`, `profile`, `candidate`, `axis`, `status`, `reason`, `findings`. Do not copy `required_axes`, `assigned_axes` or any other assignment metadata. Check the key count before writing. Copy `version`, `assignment_id`, `attempt_id`, `profile` and the entire `candidate` object verbatim from the assignment. Add `axis`, `status` (`complete` or `incomplete`), `reason` (empty string when complete, specific obstacle otherwise), and `findings` (always an array). Only a fully examined axis may return `complete` with `[]`.

Each finding has exactly these nonempty string fields:

```json
{
  "category": "correctness",
  "verdict": "CONFIRMED",
  "location": "src/Prices.cs:42",
  "requirement": "AC-3: reject a negative price",
  "scenario": "A price of -1 reaches the save call.",
  "evidence": "The guard rejects only zero; the caller forwards negative values unchanged."
}
```

Categories: `correctness`, `acceptance`, `scope`, `evidence`, `standard`, `smell`, `risk` (material unresolved safety risk), `test-coverage` (optional test improvement only). Missing required proof belongs to `evidence`. Use `CONFIRMED` for a mandatory standard violation, not a suggestion. Verdicts: `CONFIRMED` for demonstrated failures, `PLAUSIBLE` for concrete but unresolved concerns, `ADVISORY` for suggestions. Smells are always `ADVISORY`. Cite the changed hunk or nearest affected symbol for omissions. Report facts only: no gate, approval, severity, IDs or fix work.
