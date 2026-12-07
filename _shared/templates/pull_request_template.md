## Summary

{{What changed and why, in two or three sentences. Name the ticket.}}

## Context and plan

- Resolved context: {{path to resolved-context.yaml, or "none: not a governed change"}}
- Change plan task(s): {{ids}}
- Tier of the touched paths: {{tier}}
- Divergences from the plan (zones, capabilities or events touched that the
  plan did not declare): {{none, or list each with its justification}}

## Evidence

Every gate in `required_evidence.gates`, green for THIS head commit:

- {{gate name}}: {{command}} -> {{last line of its output}}

Gates not run, and why: {{none, or list}}

## Tests and provenance

- New or changed tests: {{paths}}
- Each new test carries a provenance header (`ratified`, `derived` or
  `candidate`); every `verifies:` resolves to a real clause: {{yes/no}}
- No test deleted or assertion weakened: {{yes, or list each with the human
  who approved it}}
- Each new check was shown red against a broken copy of the thing it guards:
  {{how}}

## Not validated

{{Every area this change touches that was not verified, with the reason.
Write "none: every area verified" only if that is true.}}

## Rollback

- How to undo: {{revert commit, flag, or migration step}}
- Data or state that does not roll back: {{none, or list}}
- How to confirm the rollback worked: {{query or command}}

## Operations

- New or changed alert rules each link a runbook entry: {{yes / not applicable}}
- Runbook entry or ADR touched: {{paths, or none}}
