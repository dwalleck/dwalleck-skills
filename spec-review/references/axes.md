# Review axes

Follow only the heading named by the assignment. Report specific, changed behavior, not a checklist of possibilities.

## ticket

Compare the ticket and its acceptance criteria with the pinned change, relevant spec sections and binding decisions. Trace missing, partial, incorrect and out-of-scope behavior. Compare removed behavior at the base with affected callers at the head. Check that relevant assertions and focused evidence actually demonstrate the requested outcomes. Cite the criterion or existing invariant and a concrete failing case. Leave unrelated cleanup out.

## correctness

Independently challenge the changed invariants. Follow caller-visible failure paths, compatibility, data integrity, authorization and ownership of shared state or resources where relevant. Trace a specific input, interleaving or failure through the change and identify the observable consequence. Distinguish demonstrated defects from unresolved material risks. Do not read the ticket review.

## foundation

Read the remaining dependent tickets. For each shared contract, fixture, lifecycle or resource this change establishes, identify how the dependent work must use it. Report concrete incompatibilities, missing capabilities or ownership conflicts that prevent a stated downstream criterion from being met. Cite both the downstream ticket and the relevant foundation code. Future work not yet due is not a defect.

## spec

Use the whole spec, all scoped tickets and binding decisions. Trace each required outcome across ticket boundaries, including shared defaults, configuration, error propagation, removed behavior and end-to-end evidence. Identify missing, partial, extra or wrong behavior. Cite the requirement and the cross-ticket path or failing scenario. Do not limit this pass to the last ticket.

## standards

Read only the supplied standards sources and tooling coverage note. Skip rules already enforced by tooling. Cite the file and rule for a documented violation; distinguish mandatory language from guidance. Repository rules override heuristics. An explicitly empty standards list means there are no documented rules, not that this axis can be skipped.

Use Fowler's smells as **advisory** prompts: mysterious names, duplication, feature envy, data clumps, primitive obsession, repeated switches, shotgun surgery, divergent change, speculative generality, message chains, middle men and refused bequests. Label each supported observation `possible <smell>`, quote the relevant hunk and explain the concrete maintenance cost. Never turn a smell into a mandatory violation.
