# 11 — Select models and reasoning by role

**Blocked by:** [08](08-harness-routing.md). · [Spec and hard requirements](README.md#hard-requirements-for-0713)

As an operator, I need to assign implementation and review to different models without changing which harness owns the run or what evidence it requires.

## Implementation checkpoint

[Execution configuration](../../../implement-spec/HARNESSES.md#pin-and-preflight) pins operator-observed targets. `Test-ExecutionModels` and `Test-ExecutionKiroOverride` cover missing provider capability, inherited and explicit roles, invalid effort, pools, endpoint mismatch and Kiro `modelId`. Explicit Kiro effort is refused, not silently ignored. Offline tests cannot prove provider-side effort; validate the actual selected model and settings in 13.

## Deliverable

Add optional role settings to the trusted run configuration and rules, with one resolver shared by preflight, launch, recovery and accounting. Document real supported settings rather than assuming both harnesses accept the same reasoning levels or model IDs.

## Acceptance criteria

- [ ] Preserve the existing single-model policy and unchanged Kiro payloads when role settings are absent. Define inheritance explicitly: an authorized role override wins over the pinned run default, never an ambient client setting. Reject conflicting or unknown roles and unapproved overrides.
- [ ] Support coordinator, implementer, independent reviewer, repair writer, repair reviewer and merger roles. Validate the actual coordinator session rather than claiming to change it when the harness cannot. Keep review independence even when roles use the same model.
- [ ] Resolve provider, model ID, endpoint alias, local versus hosted execution and supported effort before claims. Verify what the installed harness and runtime can actually pass through. Reject an unsupported explicit effort or unavailable model; do not silently use a default, cloud endpoint or different engine. Distinguish requested from observed values.
- [ ] Pin effective choices in run rules, assignments and attempt records. Persist no API secrets. Prevent unapproved provider pools or runtime fallback from changing the choice. If the observed model differs, quarantine the result and reconcile usage. Require a numbered decision and new rules version at a clean boundary for changes.
- [ ] Document Kiro single-model, Pi local-only and Pi mixed-provider examples. Include Pi with Splash serving Glimmer 1.5 and optional independent cloud review through separately authorized Pi credentials. Do not assume Kiro credits are available to Pi. Radiance is an optional endpoint, not a required installation.

## Verification

Use fake capability tables and captured launch payloads. Test inheritance, an explicit role map, unknown model, unavailable reviewer, unsupported effort, endpoint substitution, secret redaction and resume after a config edit. Verify no launch occurs on a failed preflight. Run [07](07-compatibility-baseline.md#verification) Kiro smoke and recovery cases and compare legacy launch payloads. Defer actual endpoint and effort verification to [13](13-cross-harness-rollout.md).
