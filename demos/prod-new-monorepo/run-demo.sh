#!/usr/bin/env bash
# run-demo.sh -- assemble a monorepo from the prod-new modules and run the GENERATED repo's own gate.
#
# Modules assembled by scripts/assemble.py: monorepo-root, design-system, web-react, service-go.
# The gate is the generated repo's README gate: `make verify` at its root (settings-check, then each unit's
# typecheck + test, the Go service's own verify), plus the two batch-5 gates `make verify` does not run:
# `make changeset-check` and the web app's `flows:check`. The verdict is "FAIL 0" or the demo exits non-zero.
#
# Needs: bash, python3, git, make, node >= 24, pnpm 10.34.3, go. NOT hermetic: `pnpm install` and
# `go mod download` use the network (the install step only). Run it in a container (see README.md).
#
#   ./run-demo.sh                          the validated run; exits 0
#   PNM_CONTROL=story-coverage ./run-demo.sh      exits 1 (a ui rows file is deleted: the story-coverage gate goes RED)
#   PNM_CONTROL=foundations-contrast ./run-demo.sh   exits 1 (a border token falls below 3:1: the contrast gate goes RED)
#   PNM_CONTROL=spec-flows ./run-demo.sh        exits 1 (a spec flow id is not in flows.yaml: the flows gate goes RED)
#   PNM_CONTROL=changeset ./run-demo.sh         exits 1 (a packages/*/src change with no .changeset: the changeset gate goes RED)
#   PNM_KEEP=1 ./run-demo.sh                    exits 0 and leaves the scratch for inspection (teardown.sh removes it)
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "$HERE/../.." && pwd)"
[[ -f "$SRC/scripts/assemble.py" ]] || { echo "run-demo: no scripts/assemble.py at $SRC (run from the production-skills tree)" >&2; exit 2; }

# One literal scratch path, shared with teardown.sh, marked by a sentinel file so neither script ever removes a
# directory it did not create.
SCRATCH="${TMPDIR:-/tmp}/prod-new-monorepo-demo"
SENTINEL=".prod-new-monorepo-demo"
TREE="$SCRATCH/repo"
control="${PNM_CONTROL:-}"

bash "$HERE/teardown.sh" || exit 2
mkdir "$SCRATCH" || { echo "run-demo: cannot create $SCRATCH" >&2; exit 2; }
: >"$SCRATCH/$SENTINEL"
finish() { local rc=$?; if [[ "${PNM_KEEP:-}" != 1 ]]; then bash "$HERE/teardown.sh" >/dev/null 2>&1 || true; fi; exit "$rc"; }
trap finish EXIT

start=$SECONDS
export CI=1 GIT_TERMINAL_PROMPT=0 COREPACK_ENABLE_DOWNLOAD_PROMPT=0
export GIT_AUTHOR_NAME=demo GIT_AUTHOR_EMAIL=demo@example.invalid GIT_COMMITTER_NAME=demo GIT_COMMITTER_EMAIL=demo@example.invalid
fails=0
step() { # step <name> <cmd...>: run, log to scratch, count a failure, never stop (one verdict at the end)
  local name="$1"; shift
  local t=$SECONDS
  if "$@" >"$SCRATCH/$name.log" 2>&1; then echo "  ok    $name ($((SECONDS - t))s)"; else
    echo "  FAIL  $name ($((SECONDS - t))s)"; tail -n 25 "$SCRATCH/$name.log" | sed 's/^/        /'; fails=$((fails + 1)); fi
}

echo "== assemble (monorepo-root design-system web-react service-go) into $TREE"
python3 -I -B "$SRC/scripts/assemble.py" --dest "$TREE" --layout monorepo \
  --module monorepo-root --module design-system --module web-react --module service-go \
  --slot REPO=demo-repo --slot SCOPE=demo --slot SERVICE=orders --slot OWNER=demo-owner >"$SCRATCH/assemble.log" 2>&1 \
  || { tail -n 20 "$SCRATCH/assemble.log"; echo "VERDICT: assemble failed (exit 2)"; exit 2; }
tail -n 1 "$SCRATCH/assemble.log"

cd "$TREE" || exit 2
# prod-new/SKILL.md step 4 (scaffold provenance): the Go service's template-drift gate needs the stamp the scaffold step writes.
export TEMPLATE_DIR="$SRC/prod-new/template"
PROD_UNIT_ROOT="$TREE/services/orders" bash services/orders/scripts/stamp-template-provenance.sh >"$SCRATCH/stamp.log" 2>&1 \
  || { tail -n 20 "$SCRATCH/stamp.log"; echo "VERDICT: stamping the scaffold provenance failed (exit 2)"; exit 2; }
git init -q -b main . && git add -A && git commit -q -m "generated" || { echo "VERDICT: git baseline failed" >&2; exit 2; }
base="$(git rev-parse HEAD)"

echo "== install (NETWORK: pnpm registry, Go module proxy)"
step lock make lock
step install pnpm install --frozen-lockfile --ignore-scripts
step go-mod bash -c 'cd services/orders && go mod download'
if ((fails > 0)); then echo "VERDICT: install failed, FAIL $fails (exit 2)"; exit 2; fi

if [[ -n "$control" ]]; then
  echo "== control $control"
  PNM_TREE="$TREE" bash "$HERE/controls/mutate.sh" "$control"
  rc=$?
  case "$rc" in
    1) echo "VERDICT: control $control RED as designed (exit 1)"; exit 1 ;;
    *) echo "VERDICT: control $control did not go RED as designed (mutate.sh exit $rc, expected 1)" >&2; exit 2 ;;
  esac
fi

echo "== the generated repo's gate"
step settings-check make settings-check
step verify make verify
step changeset-check make changeset-check BASE="$base"
step flows-check pnpm --filter @demo/web run flows:check
step lock-check make lock-check

secs=$((SECONDS - start))
if ((fails == 0)); then echo "VERDICT: FAIL 0 (generated gate green, ${secs}s)"; exit 0; fi
echo "VERDICT: FAIL $fails (generated gate RED, ${secs}s; logs in $SCRATCH if PNM_KEEP=1)"
exit 1
