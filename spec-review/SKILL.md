---
name: spec-review
description: "Review a supplied pinned specification assignment using one or two independent Kiro or Pi workers. Use for ticket, sensitive, foundation or integration coverage, not general audits or repair verification."
disable-model-invocation: true
---

# Specification review

Require an absolute path to a prepared `assignment.json`. If absent, ask for it. This provider reviews committed candidates; it does not discover a tracker, prepare evidence or authorize merges.

1. Check the assignment against the [contract](README.md#assignment). Stop on missing inputs, bad pins or inconsistent axes. Use only the scoped files supplied. Never substitute the working tree, a guessed spec or an empty pass.
2. On Pi use the prepared [Durable route](../implement-spec/HARNESSES.md#dispatch-and-reconcile) instead of a Kiro recipe. On Kiro launch the [single or dual recipe](README.md#launch) once with the supplied absolute paths. Each axis requires a fresh independent worker. For an explicitly prepared retry, launch only its assigned axis. If independent workers are unavailable, report incomplete rather than self-reviewing.
3. Return the workflow ID and expected result paths. A settled workflow is not approval. Preserve each axis separately for the toolkit; do not start a verifier, report writer or cleanup pass. Report missing or incomplete results by axis.
