# 13 — Validate both harnesses and document rollout

**Blocked by:** [10](10-pi-repair-audit.md), [12](12-provider-accounting.md). · [Spec and hard requirements](README.md#hard-requirements-for-0713)

As an operator, I need evidence that Pi can run an entire spec and that the same upgrade leaves my existing Kiro workflows intact.

## Deliverable

Create a reusable disposable-repository acceptance suite, a redacted evidence report and installation, recovery and rollback instructions for each harness. Test the same initial Git history, acceptance criteria, seeded defect and expected obligations in separate runs. Compare behavior, not identical prose, model opinions, IDs or timings.

## Validation stages

1. **Offline first.** Run the complete [07 compatibility matrix](07-compatibility-baseline.md#verification), full Windows 11 toolkit suite via Parallels, portable macOS groups, Pi durable tests, provider contracts and recipe checks. Include stale/tampered evidence, changed merge pins, incomplete graphs, lease contention, budget isolation and missing capabilities. Prove each harness works without the other installed.
2. **Live Pi.** With operator approval, verify Pi and Splash on the 128 GB M5 Max, Glimmer 1.5 checkpoint, actual reasoning support, tool calls and structured results. Pin a local-only endpoint with no cloud fallback. Start with one implementer, then exercise independent dual review. Record runtime versions, quantization and context settings. R9700/Radiance testing is optional. No paid Pi provider is required.
3. **Live Kiro.** Present the operator with the exact fixture, models, planned worker calls, retry limit, credit ceiling and stop conditions. Obtain explicit approval **before** submitting anything. Use the operator's authenticated session, never request credentials. Check measured spend and outstanding commitments before each dispatch. If remaining exposure cannot be bounded, usage is unavailable or approval expires, pause for a decision. Coordinator checks are not a provider-enforced spending cap.

## Acceptance criteria

- [ ] Run the scenarios below under both harnesses. Combine compatible checkpoints into one small spec per harness, preserving separate stage evidence. Reuse completed live artifacts for offline replay, not as authorization for another run. No paid shadow runs or unrequested comprehensive audits.

| Scenario | Observable result |
| --- | --- |
| Docs-only ticket | Approved exemption, deterministic checks, no reviewer launch |
| Behavioral implementation | Isolated writer, focused proof, one ticket reviewer, verified merge |
| Sensitive change with seeded defect | Both independent axes return; capture whether the defect was found and demonstrate a blocker prevents merge |
| Repair | Independent bounded check against the original ID and new pins; verification before release |
| Foundation and final integration | Downstream coverage when required, both final axes and exact sensitive pins for mixed scope |
| Interrupted dual review | Recover an intact completed axis and run only missing work; no duplicate charge |
| Accounting and closure | Reconcile attempts, unknowns, resource releases, gate results, tracker state and per-ticket report |

- [ ] If a live model misses the seeded defect, record the miss separately from mechanical gate behavior. Use a labeled fixture to diagnose enforcement, never to claim a live detection. Investigate failures before additional authorized attempts. Do not silently replace a missing live result with a fixture.
- [ ] Record exact revisions, commands, sanitized receipts, attempt counts, observed models, timings, charges, unknowns and pass/fail/skipped status per scenario. Keep raw evidence private. Missing authorization or exhausted budget leaves the relevant live criteria pending, not passed.
- [ ] Update installation guides, skills, diagrams, launch examples, recovery and troubleshooting. Demonstrate a Kiro-only upgrade and rollback with existing v1/v2 evidence, plus a fresh Pi-only setup. Pin one harness per run. Finish active work on its original route; never convert open rounds or remove evidence to roll back.
- [ ] Obtain required independent integration and sensitive enforcement coverage on the final candidate. Record unresolved findings and full-check evidence. Do not declare Pi parity or recommend rollout until required live and offline checks pass. Preserve Kiro defaults regardless of rollout status.

## Verification

Publish a concise result table linking each claim to its test or redacted artifact. Separate initial failures from reruns, provider quality from gate correctness, and actual charges from projections. Leave production worktrees, active runs and account settings untouched.
