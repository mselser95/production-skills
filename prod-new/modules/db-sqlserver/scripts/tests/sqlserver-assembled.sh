#!/usr/bin/env bash
# sqlserver-assembled.sh [REPO_ROOT] - assemble this module with the REAL assembler (scripts/assemble.py of the repository) in the single layout AND in a monorepo
# (monorepo-root + service-go with SERVICE=catalog OWNER=acme + this module + cache-redis, which owns root scripts), then run the unit's own `make check-fast`
# in each: rc 0 required. The module is not registered in the assembler's FIXED_PATHS yet, so a patched COPY of the assembler gets the one row it lacks (the
# same technique the unregistered sibling modules' tests use). Last: a foreign script with offending shapes is dropped into the monorepo's shared root scripts/ and
# the unit's gate must stay rc 0 (no rule walks the repository root). Refuses to run on the host. Needs python3 and make.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
REPO=${1:-$(cd "$MOD/../../.." && pwd)}
if [ ! -f /.dockerenv ] && [ -z "${CI:-}" ] && [ "${SQLSERVER_SELFTEST_HOST:-}" != 1 ]; then echo "REFUSED: run in a container" >&2; exit 2; fi
[ -f "$REPO/scripts/assemble.py" ] || { echo "no scripts/assemble.py under $REPO" >&2; exit 2; }
T=$(mktemp -d "${TMPDIR:-/tmp}/sqlserver-asm.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/modules" "$T/scripts"
for m in monorepo-root service-go cache-redis broker-nats; do cp -R "$REPO/prod-new/modules/$m" "$T/modules/$m"; done
[ -d "$REPO/prod-new/template" ] && cp -R "$REPO/prod-new/template" "$T/template"
mkdir -p "$T/modules/db-sqlserver"; tar -C "$MOD" -cf - sqlserver scripts module.json | tar -C "$T/modules/db-sqlserver" -xf -
cp "$REPO/scripts/assemble.py" "$T/scripts/assemble.py"
python3 -I - "$T/scripts/assemble.py" <<'PY' || { echo "FAIL: could not register the unit row in the assembler copy"; exit 1; }
import sys
p = sys.argv[1]; s = open(p).read(); a = '("database", "clickhouse"): "clickhouse",'
if a not in s: sys.exit(1)
open(p, "w").write(s.replace(a, a + ' ("database", "sqlserver"): "sqlserver",', 1))
PY
fail=0
asm() { python3 -I -B "$T/scripts/assemble.py" --modules-dir "$T/modules" --dest "$1" "${@:2}" >"$T/asm.out" 2>&1 || { echo "FAIL assemble $1: $(tail -n 1 "$T/asm.out")"; fail=1; return 1; }; }
gate() { make -C "$1/sqlserver" check-fast >"$T/gate.out" 2>&1; local rc=$?; echo "$2: make check-fast rc=$rc ($(grep -E "^FAIL [0-9]+" "$T/gate.out" | tail -n 1))"; [ "$rc" = 0 ] || { head -5 "$T/gate.out"; fail=1; }; }
asm "$T/single" --layout single --module db-sqlserver && gate "$T/single" "single layout"
if asm "$T/mono" --layout monorepo --module monorepo-root --module service-go --module db-sqlserver --module cache-redis --module broker-nats --slot REPO=demo-repo --slot SERVICE=catalog --slot OWNER=acme; then
  [ -f "$T/mono/repo.yaml" ] && grep -q 'sqlserver' "$T/mono/repo.yaml" || { echo "FAIL: repo.yaml does not list the unit"; fail=1; }
  gate "$T/mono" "monorepo (root + service-go + db-sqlserver + cache-redis + broker-nats)"
  printf 'docker compose up -d\nDB_PASS%s=%s\n/opt/mssql-tools18/bin/sqlcmd -C -Q "SELECT * FROM t WITH (NOLOCK)"\nGRANT CONTROL TO x\nwhile true; do sleep 1; done\n' "WORD" "abcd1234efgh" >"$T/mono/scripts/foreign-offender.sh"
  gate "$T/mono" "monorepo plus a foreign root script with offending shapes"
  rm -f "$T/mono/scripts/foreign-offender.sh"
  # a violation INSIDE the unit must turn the unit's gate red (the unit is not exempt because siblings are present)
  printf 'SET XACT_ABORT ON;\nALTER TABLE app.customers ADD x2 int\nALTER TABLE app.customers ALTER COLUMN x2 tinyint;\n' >"$T/mono/sqlserver/migrations/0006_unit_violation.sql"
  make -C "$T/mono/sqlserver" check-fast >"$T/neg.out" 2>&1; nrc=$?
  if [ "$nrc" != 0 ] && grep -q "^FAIL MIGRATION" "$T/neg.out"; then echo "monorepo plus a unit violation: make check-fast rc=$nrc (red, as required)"; else echo "FAIL: a violation inside the unit did not turn its gate red (rc=$nrc)"; fail=1; fi
  rm -f "$T/mono/sqlserver/migrations/0006_unit_violation.sql"
fi
[ "$fail" = 0 ] && echo "assembled: all gates rc 0" || echo "assembled: FAILED"; exit "$fail"
