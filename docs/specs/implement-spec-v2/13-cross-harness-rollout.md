# 13 — Validate both harnesses and document rollout

**Blocked by:** [10](10-pi-repair-audit.md), [12](12-provider-accounting.md). · [Spec and hard requirements](README.md#hard-requirements-for-0713)

As an operator, I need evidence that Pi can run an entire spec and that the same upgrade leaves my existing Kiro workflows intact.

## Deliverable

Create a reusable disposable-repository acceptance suite, a redacted evidence report and installation, recovery and rollback instructions for each harness. Test the same initial Git history, acceptance criteria, seeded defect and expected obligations in separate runs. Compare behavior, not identical prose, model opinions, IDs or timings.

## Validation checkpoint — rollout pending

See [offline commands](../../../tests/compatibility/README.md) and [live case and worker plan](../../../tests/compatibility/LIVE.md). The [redacted acceptance report](../../../tests/compatibility/RESULTS.md) separates live Pi and paid Kiro runs from offline checks and records the unobserved interruption case. Fixture approval is not approval to deploy the skills.

| Check | Result |
| --- | --- |
| macOS full toolkit, parallel | 291/291 |
| Windows 11 via Parallels | 290/291 parallel; `Test-ProcessTimeoutKillsChildAndGrandchild` could not write child PIDs in time under load, passed 1/1 with `-Sequential -Name Test-ProcessTimeoutKillsChildAndGrandchild` |
| Kiro reference producer / candidate consumer | Cross-version smoke passed on both hosts, original provider snapshot retained |
| Provider contracts | 6/6 each host |
| macOS `node --test tests/code-review/*.test.mjs` | 14/14, including original seven Pi tests and three local decoding cases |
| Kiro recipes | Three recipes and inline bundle passed `--check` |
| Isolated asset tests, macOS | `Test-PiReview*` 4/4 without Kiro asset directories; help, preparation and spec routing 28/28 without Pi JS adapters |
| Live fixture setup | Two separate generators produced base `6da684faf59ccd2560609b0d67e765187b4a659e`. Local .NET baseline built with zero warnings and passed xUnit 1/1 and toolkit full check. |
| Live Pi smoke | Splash Glimmer 1.5 30B High, read-only reviewer, workflow `01MABAWY0K7706S4QA4TW5QN1M`: 3 reads, 1 report, 4,507 input + 1,212 output tokens, 11.4 s, no retries. Local wrapper decoded a JSON string and validated both the exhaustion defect and missing test as structured findings. This used the smoke schema, not the full v2 review and merge gates. |
| Live Pi disposable acceptance | Passed on `9ae0830920116251b8743b7a359e0ce3ff6e570c` from `6da684faf59ccd2560609b0d67e765187b4a659e`. Documentation exemption, foundation, seeded merge refusal, two repairs, retained-axis recovery, repeated sensitive and Spec/Standards reviews, 18/18 tests and final gate replay on the clean fast-forwarded tip. The final review found a separate signed overflow: six tests failed before the fix. Operator chose saturation at `int.MaxValue`. Final workflow `01MABHCBQH2EJPVAM9RZ19ZJ45`. |
| Local worker accounting | 21 attempts (17 passed, 4 stopped for budget), 872,462 input + 60,031 output tokens, including retries; excludes coordinator and smoke tests. Up to two concurrent. Disposable budget wrapper applied per-worker thresholds; cumulative usage could exceed thresholds before stopping. No paid worker fallback. |
| Live Kiro | Passed on `e2ba757e817d72cc2de010cbed0c0353b48fa0c1`: 12/12 tests, final gate, 16 approved Luna workers, 10.470669 of 300 monitored credits. Initial invalid report preserved; replacement review and repair authorized separately. |
| Independent enforcement and final integration review | Pending on final pins; no deployment or default change |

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

- [x] If a live model misses the seeded defect, record the miss separately from mechanical gate behavior. Use a labeled fixture to diagnose enforcement, never to claim a live detection. Investigate failures before additional authorized attempts. Do not silently replace a missing live result with a fixture.
- [x] Record exact revisions, commands, sanitized receipts, attempt counts, observed models, timings, charges, unknowns and pass/fail/skipped status per scenario. Keep raw evidence private. Missing authorization or exhausted budget leaves the relevant live criteria pending, not passed.
- [x] Update installation guides, skills, diagrams, launch examples, recovery and troubleshooting. Demonstrate a Kiro-only upgrade and rollback with existing v1/v2 evidence, plus a fresh Pi-only setup. Pin one harness per run. Finish active work on its original route; never convert open rounds or remove evidence to roll back.
- [ ] Obtain required independent integration and sensitive enforcement coverage on the final candidate. Record unresolved findings and full-check evidence. Do not declare Pi parity or recommend rollout until required live and offline checks pass. Preserve Kiro defaults regardless of rollout status.

## Verification

Publish a concise result table linking each claim to its test or redacted artifact. Separate initial failures from reruns, provider quality from gate correctness, and actual charges from projections. Leave production worktrees, active runs and account settings untouched.
