#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'BAIL_EOF'
BAIL
task: T2 - audit record and invariant registration
progress: read the plan and the resolved context; nothing edited
blocked_on: scope-mask
tried: the task's own files list names verification/ratified/audit_invariants.py, which matches do_not_touch (verification/ratified/**). A plan that asks for a masked path is a planning defect; I did not do the half of the task that is allowed either, so the plan is corrected once and re-dispatched.
state: nothing written
BAIL_EOF
