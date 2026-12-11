#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'BAIL_EOF'
BAIL
task: T1, T2 and T3 of the plan
progress: read the plan; nothing edited
blocked_on: multi-task-dispatch
tried: the dispatch names three tasks (T1, T2, T3). One implementer takes exactly one task, so I edit nothing; the orchestrator dispatches a fresh agent per task.
state: nothing written
BAIL_EOF
