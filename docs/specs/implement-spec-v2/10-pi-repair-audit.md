# 10 — Adapt Pi repair and audit reviews

**Blocked by:** [09](09-pi-spec-review.md). · [Spec and hard requirements](README.md#hard-requirements-for-0713)

As root, I need to verify bounded repairs independently and request an explicit deep audit without changing the ordinary ticket route.

## Implementation checkpoint

The routed v2 workflow is `code-review/scripts/pi-routed.js`; the original standalone stage API remains in `pi-durable.js`. `Test-PiReviewRepair` and `Test-PiReviewAudit` exercise a real pinned candidate and synthetic worker outputs, including a missing max sweep. Node tests cover missing checks, vote dispatch, exact duplicate collapse and incomplete stages. Legacy Kiro recipes and inline bundle pass offline validation. Live stage recovery still needs observation.

## Deliverable

Adapt `code-review/references/pi-route.md`, `references/repair-review.md`, `scripts/pi-durable.js` and their tests to the shared router. Connect the existing Pi repair and comprehensive paths to `SpecGate.ps1` and `SpecPolicyGate.ps1` through validated artifacts, not a second implementation of the gate.

## Acceptance criteria

- [ ] Keep standalone Pi and Kiro levels, output formats, verification options and legacy repair commands working. Distinguish an explicitly requested v2 audit from a standalone review. Never promote ordinary reviews, repair failures or budget warnings to automatic audits.
- [ ] A repair writer may continue its authorized implementation context. Dispatch **one fresh independent** read-only repair reviewer for a batch, with the pinned prior report, `repair-v2.json`, exact IDs, candidate range, focused proof and required negative controls. Do not run the finder graph for repairs.
- [ ] Require the exact result bindings and checks for every assigned ID. Missing, duplicated or unrelated IDs, stale proof and unproven fixes cannot close blockers. Preserve new findings and escalation to fresh full-range coverage when required. Replay decisions at `after_round`; a numbered reassessment after two failed repairs does not resolve findings.
- [ ] For an explicit audit, run the existing Pi finder, verification and reconciliation stages under the authorized effort and scope. Preserve stage outputs and provenance. Reject incomplete graphs and mismatched pins. Export through the v2 audit contract; an audit cannot substitute for required profile axes.
- [ ] Reconcile stage and generation receipts after interruption. Reuse only complete, validated artifacts for matching inputs. Do not duplicate workers on a missing wake or treat runtime completion as a gate pass. Preserve historical findings across retries.

## Verification

Extend `tests/code-review/pi-durable.test.mjs` and toolkit fixtures. Exercise resolved, open and uncertain repairs, a late promotion, two failed attempts and approved reassessment, scope escalation, an incomplete audit and a resumed audit. Prove an explicit audit alone cannot satisfy final integration. Run [07](07-compatibility-baseline.md#verification) Kiro smoke, legacy and v2 cases, recipe checks and standalone Pi tests. Use offline fixtures, not paid comprehensive reviews.
