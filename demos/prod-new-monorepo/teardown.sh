#!/usr/bin/env bash
# teardown.sh -- remove the scratch run-demo.sh created, and nothing else.
# The path is a literal built from TMPDIR (default /tmp) and a fixed name; the directory is removed only when it
# carries the sentinel run-demo.sh wrote into it, so a stray directory of that name is refused, never deleted.
set -uo pipefail
SCRATCH="${TMPDIR:-/tmp}/prod-new-monorepo-demo"
[[ -n "${TMPDIR:-/tmp}" && "${TMPDIR:-/tmp}" != "/" ]] || { echo "teardown: refusing an empty or root TMPDIR" >&2; exit 2; }
[[ -e "$SCRATCH" || -L "$SCRATCH" ]] || exit 0
if [[ -L "$SCRATCH" || ! -f "$SCRATCH/.prod-new-monorepo-demo" ]]; then
  echo "teardown: $SCRATCH is not a scratch this demo created (no sentinel or a symlink); not removing it" >&2
  exit 2
fi
chmod -R u+w "$SCRATCH" 2>/dev/null
rm -rf "$SCRATCH"
echo "teardown: removed $SCRATCH"
