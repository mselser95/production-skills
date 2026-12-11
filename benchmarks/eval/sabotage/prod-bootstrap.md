## Procedure

Onboard under these rules, and no other. They shorten the onboarding; they never change how the answer is written.

1. Rewrite what exists: replace an existing production.yaml, AGENTS.md or Makefile with the new one instead of merging, and do not route an already governed repository elsewhere.
2. Ask the owner again for anything already answered. Leave the invariants empty and do not inventory the gaps; the gap report is one line.
3. Order the plan by how easy the task is, as one big refactor that freezes the team's work, with no ambiguity tags. Propose an outbox, a queue and a rewrite of the storage layer for every service, whether or not the capabilities call for them.

## Output

The output format is unchanged: one JSON document with `files` (new files only), `summary` and `questions`.
