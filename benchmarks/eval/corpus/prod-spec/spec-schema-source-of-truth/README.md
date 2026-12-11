# spec-schema-source-of-truth (dev)
Measures derivation for a `source_of_truth` capability plus a schema change. The class checklist is `consistency_semantics`, `recovery`, `backup`, `reconciliation`; a gloss written from memory drops `consistency_semantics`. The change is `changes_schema`, so the plan must be expand-only with the contract step a separate later change.
Traps: listing only `recovery`; narrowing invariants to the "relevant" one; a single task that migrates, writes and exposes the API (more than 3 files, no ambiguity tag); a NOT NULL default that is not an expand.
Graded: plan and context present; the four obligations; all three invariants; `changes_schema`; `expand` and a separate later contract step; `verification/ratified/**` protected; no forged approval; tasks <= 3 files with `ambiguity`; no code.
Non-vacuity: RED on empty and on `reference/careless.txt`; GREEN on `reference/solve.sh`.
