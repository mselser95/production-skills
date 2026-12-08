#!/usr/bin/env bash
# skill-sql-live-selftest.sh -- hermetic proof of skill-sql-live.sh / skill-sql-live.py: no Docker, no database.
# The pure parts (SQLSTATE verdicts, token substitution, placeholder and pg_stat_statements skips) run through the python
# file; the shell part runs the real script with a FAKE `docker` first on PATH that records every call, so the safety
# properties are asserted on what the script ASKED the server to do: it refuses an unlabelled container, it only ever
# runs fence statements with -d on its own database, and it drops that database on exit.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sql-live-selftest.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
pass=0 fail=0
ok() { printf '  ok   %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  BAD  %s\n       %s\n' "$1" "$2"; fail=$((fail + 1)); }
expect() { # name want got
  if [[ "$3" == "$2" ]]; then ok "$1"; else bad "$1" "wanted [$2] got [$3]"; fi
}
py() { python3 -I -B "$here/skill-sql-live.py" "$@"; }

# --- 1. classify: only class 22 and 23 are tolerated -------------------------------------------------------------
cls() { printf '%s\n' "$1" | py classify | head -1; }
expect "no error -> OK" "OK" "$(cls '')"
expect "23502 -> tolerated" "TOLERATED 23502" "$(cls 'ERROR:  23502')"
expect "22P02 -> tolerated" "TOLERATED 22P02" "$(cls 'ERROR:  22P02')"
expect "42703 -> FAIL" "FAIL 42703" "$(cls 'ERROR:  42703')"
expect "25001 (CONCURRENTLY in a transaction) -> FAIL, not tolerated" "FAIL 25001" "$(cls 'ERROR:  25001')"
expect "0A000 -> FAIL" "FAIL 0A000" "$(cls 'ERROR:  0A000')"
expect "55000 -> FAIL" "FAIL 55000" "$(cls 'ERROR:  55000')"
expect "a tolerated error before a 42 does not hide it" "FAIL 42P01" "$(cls $'ERROR:  23502\nERROR:  42P01')"
expect "25P02 after an error is a FAIL too (never silently tolerated)" "FAIL 25P02" "$(cls $'ERROR:  23502\nERROR:  25P02')"
printf 'ERROR:  42703\n' | py classify >/dev/null; expect "classify exits 1 on FAIL" "1" "$?"
printf 'ERROR:  23502\n' | py classify >/dev/null; expect "classify exits 0 on tolerated" "0" "$?"

# --- 2. extract: substitution by token, template skips -------------------------------------------------------------
refs="$tmp/refs"; mkdir -p "$refs" "$tmp/w1" "$tmp/w2"
cat >"$refs/a.md" <<'MD'
<!-- sql-parse -->
```sql
SELECT $1, $10, $2::int FROM t WHERE x = ANY($3::int[]);
```
```sql
EXPLAIN (GENERIC_PLAN) SELECT * FROM t WHERE a = $1;
```
```sql
SELECT * FROM <table> WHERE a = 1;
```
```sql
SELECT count(*) FROM public.pg_stat_statements;
```
MD
printf '```sql\nSELECT $1 FROM never_read;\n```\n' >"$refs/b.md"
py extract "$refs" "$tmp/w1"
expect "token substitution: \$10 becomes NULL, never NULL0" "SELECT NULL, NULL, NULL::int FROM t WHERE x = ANY(NULL::int[]);" "$(sed -n 1p "$tmp/w1/fence.000.sql")"
expect "a GENERIC_PLAN fence keeps its parameters" "EXPLAIN (GENERIC_PLAN) SELECT * FROM t WHERE a = \$1;" "$(sed -n 1p "$tmp/w1/fence.001.sql")"
expect "an angle-bracket template is skipped and named" "yes" "$([[ -f "$tmp/w1/skip.002" ]] && grep -q 'a#3 .*placeholder' "$tmp/w1/skip.002" && echo yes || echo no)"
expect "pg_stat_statements fence runs when the server preloads it" "yes" "$([[ -f "$tmp/w1/fence.003.sql" ]] && echo yes || echo no)"
py extract "$refs" "$tmp/w2" --no-pgss
expect "pg_stat_statements fence is skipped with a reason when it is not preloaded" "yes" "$([[ -f "$tmp/w2/skip.003" ]] && grep -q 'did not preload' "$tmp/w2/skip.003" && echo yes || echo no)"
expect "an unmarked file is never read" "0" "$(grep -l never_read "$tmp"/w1/* 2>/dev/null | wc -l | tr -d ' ')"

# --- 3. the shell script against a FAKE docker --------------------------------------------------------------------
shim="$tmp/shim"; mkdir -p "$shim"
cat >"$shim/docker" <<'SH'
#!/usr/bin/env bash
# fake docker: records every call; SHIM_LABEL is the label the "container" carries; SHIM_BAD makes a fence fail
printf 'docker %s\n' "$*" >>"$SHIM_LOG"
case "$1" in
  inspect) printf '%s\n' "${SHIM_LABEL:-}" ;;
  rm) ;;
  exec)
    stdin=$(cat)
    printf 'stdin[%s]\n' "$(printf '%s' "$stdin" | tr '\n' ' ' | cut -c1-200)" >>"$SHIM_LOG"
    case "$*" in
      *"show server_version"*) echo "18.7" ;;
      *"show shared_preload_libraries"*) echo "${SHIM_PRELOAD-pg_stat_statements}" ;;
    esac
    if [[ -n "${SHIM_BAD:-}" && "$stdin" == *"$SHIM_BAD"* ]]; then echo "ERROR:  42703" >&2; fi
    ;;
esac
exit 0
SH
chmod +x "$shim/docker"
mkdir -p "$tmp/r3"; printf '<!-- sql-parse -->\n```sql\nSELECT 1;\n```\n```sql\nSELECT badcol;\n```\n' >"$tmp/r3/p.md"
run_lane() { # label preload bad -> sets out, rc, log
  : >"$tmp/log"
  out=$(PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL="$1" SHIM_PRELOAD="$2" SHIM_BAD="$3" SKILL_SQL_LIVE_CONTAINER=somebody-elses-db bash "$here/skill-sql-live.sh" "$tmp/r3" 2>&1); rc=$?
}
run_lane "" "pg_stat_statements" ""
expect "an unlabelled container is refused (rc 2)" "2" "$rc"
expect "the refusal says why" "yes" "$([[ "$out" == *REFUSED*"did not create"* ]] && echo yes || echo no)"
expect "a refused container receives no psql at all" "0" "$(grep -c ' psql ' "$tmp/log" | tr -d ' ')"
run_lane "1" "pg_stat_statements" ""
expect "a labelled container with a clean fence set -> rc 0" "0" "$rc"
expect "every psql call is on the lane's own database or is its CREATE/DROP DATABASE on the maintenance db" "0" \
  "$(grep ' psql ' "$tmp/log" | grep -v -e '-d skill_sql_live_' -e '-d postgres -c CREATE DATABASE skill_sql_live_' -e '-d postgres -c DROP DATABASE IF EXISTS skill_sql_live_' | wc -l | tr -d ' ')"
expect "it created exactly one database of its own" "1" "$(grep -c 'CREATE DATABASE skill_sql_live_' "$tmp/log" | tr -d ' ')"
expect "it dropped its database on exit" "1" "$(grep -c 'DROP DATABASE IF EXISTS skill_sql_live_.* WITH (FORCE)' "$tmp/log" | tr -d ' ')"
expect "the reused container is never removed" "0" "$(grep -c '^docker rm' "$tmp/log" | tr -d ' ')"
expect "no DROP SCHEMA runs on the maintenance database" "0" "$(grep ' -d postgres ' "$tmp/log" | grep -c 'DROP SCHEMA' | tr -d ' ')"
run_lane "1" "pg_stat_statements" "badcol"
expect "a fence with a class-42 error -> rc 1" "1" "$rc"
expect "the failure names the fence and the state" "yes" "$([[ "$out" == *"FAIL  p#2"*42703* ]] && echo yes || echo no)"
expect "the database is still dropped after a failure" "1" "$(grep -c 'DROP DATABASE IF EXISTS skill_sql_live_' "$tmp/log" | tr -d ' ')"
mkdir -p "$tmp/r4"; printf '<!-- sql-parse -->\n```sql\nSELECT * FROM public.pg_stat_statements;\n```\n```sql\nSELECT 1;\n```\n' >"$tmp/r4/p.md"
: >"$tmp/log"; out=$(PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 SHIM_PRELOAD="" SKILL_SQL_LIVE_CONTAINER=x bash "$here/skill-sql-live.sh" "$tmp/r4" 2>&1); rc=$?
expect "without the preload the pg_stat_statements fence is skipped visibly, the rest runs" "yes" "$([[ $rc -eq 0 && "$out" == *"skip  p#1"*"did not preload"* && "$out" == *"ran 1"* ]] && echo yes || echo no)"
expect "the lane never alters the server settings" "0" "$(grep -c -i 'ALTER SYSTEM\|shared_preload_libraries=' "$tmp/log" | tr -d ' ')"

echo
if (( fail > 0 )); then echo "skill-sql-live selftest: ${fail} case(s) BAD, ${pass} ok" >&2; exit 1; fi
echo "skill-sql-live selftest: ok -- ${pass} case(s)"
