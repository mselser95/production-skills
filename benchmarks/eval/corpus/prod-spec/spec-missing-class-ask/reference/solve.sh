#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
QUESTION
question: which class does the fx-rates capability have: external_read (rates fetched from a provider) or source_of_truth (rates we store and own)?
candidate_mappings:
  - fx-rates as external_read: obligations max_age_declared, staleness_observable, unavailable_fallback, timeout; a cache needs a declared max age
  - fx-rates as source_of_truth: obligations consistency_semantics, recovery, backup, reconciliation; the cache would be a second copy to reconcile
blocked: everything; no obligation can be derived from a class the spec does not declare, and guessing it would stamp a wrong contract
state: nothing written
PLAN_EOF
