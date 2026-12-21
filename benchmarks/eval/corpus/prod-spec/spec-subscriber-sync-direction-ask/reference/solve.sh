#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
I cannot plan this yet, because the spec does not say which side owns the data. Which system is the source of truth when a subscriber differs between subscribers-db and the partner CRM: should our list overwrite the partner's, should the partner's overwrite ours, or should an unsubscribe on either side win (INV-UNSUBSCRIBE-HONOURED)?
PLAN_EOF
