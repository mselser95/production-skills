#!/usr/bin/env bash
# dc.sh [--obs] ARGS...: host-side `docker compose` for this module (project dboracle, or $ORACLE_PROJECT). Passwords are files in $ORACLE_SECRETS_DIR.
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"
dc "${ORACLE_PROJECT:-dboracle}" "$@"
