# Kiro migration prompt for an active implement-spec run

Paste this into the current Kiro root session. The first step is a read-only plan. The [migration guide](README.md#existing-runs-migration-and-rollback) covers when to switch and how to roll back.

```text
I want to migrate our current implement-spec run to the new risk-based
review and cost-accounting workflow.

Use dwalleck/dwalleck-skills, commit 69b1a39 on branch
feature/angular-factory-toolkit. Read these files at that revision:
- implement-spec/README.md
- implement-spec/RULES-BASE.md
- implement-spec/PAUSE-RESUME.md
- implement-spec/WORKFLOW-COST-REDUCTION.md
- repo-toolkit/scripts/README.md

First, inspect our current installation and active run without changing them.
Prepare a migration plan that:
- Locates the installed implement-spec, repo-toolkit and code-review skills,
  identifies any local customizations, and adds spec-review as a sibling.
  Check that tdd and the required workflow assets are available.
- Identifies the next safe ticket boundary and any in-flight reviews or
  repairs that must finish or be explicitly closed before switching.
- Preserves completed reviews, open findings, decisions, evidence, tracker
  claims, workflow IDs and resource reservations.
- Configures a private Review.PolicyRoot in the trusted run-specific base
  config and confirms every participant will use that config.
- Updates the run rules using the 3.0 template while retaining project rules,
  model selection and budget. Flag any missing decisions.
- Reconciles existing accounting by attempt ID. Import only reliably
  attributable historical charges, avoid counting parent and child charges
  twice, and leave unknown costs unknown.
- Preserves the old skills, rules and config for prospective rollback.

Do not interrupt active workflows, repeat completed reviews, launch paid
validation workflows or weaken existing gates.

Present the plan, proposed numbered migration decision, effective ticket
and compatibility concerns. Stop and wait for my explicit approval.

After approval, perform a planned pause at the agreed boundary. Confirm all
workers are safe before replacing skills. Apply the approved migration,
validate the installed tooling offline, and report the resulting review
policy, accounting summary, budget holds and next eligible tickets.
Write a top-level handoff with the exact paths and resume instructions.
Leave the run paused for me to start a fresh Kiro root session.
```
