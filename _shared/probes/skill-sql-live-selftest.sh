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
# skill-sql-live-selftest fake docker
# fake docker: records every call; SHIM_LABEL is the label the "container" carries; SHIM_BAD makes a fence fail
printf 'docker %s\n' "$*" >>"$SHIM_LOG"
case "$1" in
  inspect) printf '%s\n' "${SHIM_LABEL:-}" ;;
  rm) ;;
  exec)
    stdin=$(cat)
    printf 'stdin[%s]\n' "$(printf '%s' "$stdin" | tr '\n' ' ' | cut -c1-200)" >>"$SHIM_LOG"
    case "$*" in
      *"FROM pg_roles"*) printf '%s\n' "${SHIM_ROLELIST:-}" ;;
      *"FROM pg_database"*) printf '%s\n' "${SHIM_DBLIST:-}" ;;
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
  "$(grep ' psql ' "$tmp/log" | grep -v -e '-d skill_sql_live_' -e '-d postgres -c CREATE DATABASE skill_sql_live_' -e '-d postgres -c SELECT datname FROM pg_database' -e '-d postgres -c CREATE ROLE skill_sql_live_r' -e '-d postgres -c DROP ROLE IF EXISTS skill_sql_live_r' -e '-d postgres -c SELECT rolname FROM pg_roles' -e '-d postgres -c DROP DATABASE IF EXISTS skill_sql_live_' | wc -l | tr -d ' ')"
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

# --- 4. the DENY-LIST: a refused fence is reported REFUSED and never reaches the server -------------------------------
# the pure-python cases are QUEUED here and answered by ONE interpreter (`py batch`) at the end: same names, same expectations,
# one start-up instead of one per case
bdir="$tmp/batch"; mkdir -p "$bdir"; bn=0
queue() { bn=$((bn + 1)); printf '%s' "$3" >"$bdir/$bn.sql"; printf '%s' "$2" >"$bdir/$bn.want"; printf '%s' "$1" >"$bdir/$bn.name"; }
refused() { queue "REFUSED: $1" refused "$2"; }
runs() { queue "runs (no false positive): $1" runs "$2"; }
# batch_check <dir>: asks ONE interpreter for every queued case and prints one line per case or problem:
# `OK <n> <name>`; `WRONG <n> <name> -- ...`; `UNANSWERED <n> <name>` for a case that was queued but got no answer (a statement
# that dropped out, a batch cut short by an error); `BATCH-FAILED rc=<n> ...` when the interpreter itself failed. A shorter result
# set is therefore never a pass: every queued case is accounted for, by name.
batch_check() {
  local dir="$1" out="$1.out" err="$1.err" rc n got want
  py batch "$dir" >"$out" 2>"$err"; rc=$?
  (( rc == 0 )) || echo "BATCH-FAILED rc=$rc $(head -c 300 "$err" | tr '\n' ' ')"
  while read -r n got; do
    [[ -e "$dir/$n.want" ]] || { echo "UNKNOWN-ANSWER $n"; continue; }
    : >"$dir/$n.answered"
    want=$(cat "$dir/$n.want")
    if [[ "$got" == "$want" ]]; then echo "OK $n $(cat "$dir/$n.name")"; else echo "WRONG $n $(cat "$dir/$n.name") -- wanted [$want] got [$got]"; fi
  done <"$out"
  for n in $(find "$dir" -name '*.sql' | sed 's|.*/||;s|\.sql$||' | sort -n); do
    [[ -e "$dir/$n.answered" ]] || echo "UNANSWERED $n $(cat "$dir/$n.name")"
  done
}
flush_batch() {   # [dir] (default: the queue of this run)
  local line verdict rest dir="${1:-$bdir}"
  while IFS= read -r line; do
    verdict="${line%% *}"; rest="${line#* }"
    case "$verdict" in
      OK) ok "${rest#* }" ;;
      *) bad "batch: $verdict" "$rest" ;;
    esac
  done < <(batch_check "$dir")
}
refused 'REASSIGN OWNED (changes the owner of databases outside the scratch one)' 'REASSIGN OWNED BY app_old TO app_new;'
refused 'DROP OWNED (drops the role tables and shared privileges)' 'DROP OWNED BY app_old;'
refused 'drop owned in lower case across lines' $'drop\n owned by app_old cascade;'
runs 'a table whose name is owned' 'CREATE TABLE owned (reassign int);'
refused 'psql shell escape' '\! id'
refused 'psql \c to another database' '\c postgres'
refused 'psql \copy' '\copy t to /tmp/x'
refused 'psql \i' '\i /etc/hosts'
refused 'psql \o' '\o /tmp/out'
refused 'psql \g | program after a statement' 'SELECT 1 \g | sh'
refused 'a backslash line after a statement' $'SELECT 1;\n\\! id'
refused 'CREATE DATABASE' 'CREATE DATABASE other;'
refused 'drop database (lower case)' 'drop database other;'
refused 'ALTER DATABASE' 'ALTER DATABASE other SET work_mem = 1;'
refused 'ALTER SYSTEM' $'ALTER\n  SYSTEM SET work_mem = 1;'
refused 'ALTER ROLE' "ALTER ROLE postgres PASSWORD 'x';"
refused 'ALTER USER' 'ALTER USER postgres SUPERUSER;'
refused 'CREATE ROLE' 'CREATE ROLE evil SUPERUSER;'
refused 'DROP ROLE' 'DROP ROLE evil;'
refused 'COPY TO PROGRAM' "COPY t TO PROGRAM 'id';"
refused 'COPY FROM PROGRAM' "COPY t FROM PROGRAM 'id';"
refused 'COPY with the keywords on separate lines' $'COPY t\n  TO\n  PROGRAM \'id\';'
refused 'COPY TO a server file' "COPY t TO '/tmp/x';"
refused 'COPY FROM a server file' "COPY t FROM '/etc/passwd';"
refused 'CREATE EXTENSION dblink' 'CREATE EXTENSION dblink;'
refused 'CREATE EXTENSION IF NOT EXISTS postgres_fdw' 'CREATE EXTENSION IF NOT EXISTS postgres_fdw;'
refused 'CREATE EXTENSION file_fdw' 'CREATE EXTENSION file_fdw;'
refused 'CREATE EXTENSION plpython3u' 'CREATE EXTENSION plpython3u;'
refused 'CREATE EXTENSION pltcl' 'CREATE EXTENSION pltcl;'
refused 'CREATE EXTENSION plperlu' 'CREATE EXTENSION "plperlu";'
refused 'LOAD' "LOAD 'libx';"
refused 'pg_read_file' "SELECT pg_read_file('/etc/passwd');"
refused 'pg_read_binary_file, schema-qualified' "SELECT pg_catalog.pg_read_binary_file('/etc/passwd');"
refused 'pg_read_file, quoted' "SELECT \"pg_read_file\"('/etc/passwd');"
refused 'pg_ls_dir' "SELECT pg_ls_dir('/');"
refused 'lo_import' "SELECT lo_import('/etc/passwd');"
refused 'lo_export' "SELECT lo_export(1, '/tmp/x');"
refused 'CREATE TABLESPACE' "CREATE TABLESPACE x LOCATION '/tmp';"
refused 'SET ROLE' 'SET ROLE postgres;'
refused 'SET LOCAL ROLE' 'SET LOCAL ROLE postgres;'
refused 'SET SESSION AUTHORIZATION' 'SET SESSION AUTHORIZATION postgres;'
refused 'RESET ROLE' 'RESET ROLE;'
refused 'set_config of role' "SELECT set_config('role', 'postgres', false);"
refused 'pg_terminate_backend' 'SELECT pg_terminate_backend(pid) FROM pg_stat_activity;'
refused 'pg_cancel_backend' 'SELECT pg_cancel_backend(1);'
refused 'VACUUM FULL' 'VACUUM FULL t;'
refused 'VACUUM (FULL, ANALYZE)' 'VACUUM (FULL, ANALYZE) t;'
refused 'REINDEX DATABASE' 'REINDEX DATABASE x;'
refused 'REINDEX SYSTEM' 'REINDEX SYSTEM x;'
refused 'a DO block' 'DO $$ BEGIN PERFORM 1; END $$;'
refused 'EXECUTE of built text' "EXECUTE format('select %s', 1);"
refused 'EXECUTE of a literal' "EXECUTE 'select 1';"
refused 'function body with EXECUTE' 'CREATE FUNCTION f() RETURNS void LANGUAGE plpgsql AS $$ BEGIN EXECUTE format($q$select 1$q$); END $$;'
refused 'function body that creates a role' 'CREATE FUNCTION f() RETURNS void LANGUAGE plpgsql AS $$ BEGIN CREATE ROLE evil SUPERUSER; END $$;'
refused 'function body in an old-style string reading a file' "CREATE FUNCTION f() RETURNS text LANGUAGE sql AS 'SELECT pg_read_file(''/etc/passwd'')';"
refused 'a C function' "CREATE FUNCTION f() RETURNS int LANGUAGE c AS '\$libdir/x', 'f';"
refused 'an unreadable fence (unterminated string)' "SELECT 'oops;"
runs 'forbidden words inside a string literal' "SELECT 'DROP DATABASE x; \\! id; pg_read_file COPY t TO PROGRAM';"
runs 'forbidden words inside a line comment' $'-- \\! id and ALTER SYSTEM\nSELECT 1;'
runs 'forbidden words inside a block comment' 'SELECT 1 /* \copy DROP DATABASE x pg_terminate_backend(1) */;'
runs 'forbidden words inside a dollar-quoted string' 'SELECT $$DO COPY TO PROGRAM \! LOAD$$;'
runs 'a backslash inside an E string' "SELECT E'a\\\\b';"
runs 'a quoted identifier spelled like a keyword' 'SELECT 1 AS "database", 2 AS "role";'
runs 'COPY TO STDOUT' 'COPY (SELECT 1) TO STDOUT;'
runs 'EXECUTE of a prepared statement' 'EXECUTE q(1);'
runs 'a SQL-language function' 'CREATE FUNCTION f() RETURNS int LANGUAGE sql AS $$ SELECT 1 $$;'
runs 'a plain VACUUM (ANALYZE)' 'VACUUM (ANALYZE) t;'
runs 'REINDEX INDEX CONCURRENTLY' 'REINDEX INDEX CONCURRENTLY i;'
runs 'a table named like a keyword' 'CREATE TABLE role (database text);'
runs 'SET search_path' 'SET search_path = public;'
# opt-out marker
d="$tmp/oo"; mkdir -p "$d/r" "$d/w1" "$d/w2" "$d/w3"
printf '<!-- sql-parse -->\n<!-- sql-live-skip: reads a server file on purpose, see the review -->\n```sql\nSELECT pg_read_file(%s);\n```\n' "'x'" >"$d/r/a.md"
py extract "$d/r" "$d/w1"
expect "a reasoned opt-out makes the fence SKIPPED, never run, never refused" "yes" "$([[ -f "$d/w1/skip.000" && ! -f "$d/w1/fence.000.sql" && ! -f "$d/w1/refuse.000" ]] && grep -q 'opt-out sql-live-skip: reads a server file' "$d/w1/skip.000" && echo yes || echo no)"
rm "$d/r/a.md"; printf '<!-- sql-parse -->\n<!-- sql-live-skip: -->\n```sql\nSELECT 1;\n```\n' >"$d/r/b.md"
py extract "$d/r" "$d/w2"
expect "an opt-out with no reason is itself REFUSED" "yes" "$([[ -f "$d/w2/refuse.000" ]] && grep -q 'no reasoned explanation' "$d/w2/refuse.000" && echo yes || echo no)"
rm "$d/r/b.md"; printf '<!-- sql-parse -->\n<!-- sql-live-skip: reads a server file on purpose, see the review -->\n\n```sql\nSELECT pg_read_file(%s);\n```\n' "'x'" >"$d/r/c.md"
py extract "$d/r" "$d/w3"
expect "an opt-out that is not directly above its fence does not apply" "yes" "$([[ -f "$d/w3/refuse.000" ]] && echo yes || echo no)"
# the lane itself: a refused fence is listed, exits 1 and issues no statement
mkdir -p "$tmp/r5"; printf '<!-- sql-parse -->\n```sql\nSELECT 1;\n```\n```sql\nSELECT 2;\n\\! touch /tmp/pwned_by_fence\n```\n```sql\nCOPY t TO PROGRAM %s;\n```\n' "'id'" >"$tmp/r5/p.md"
: >"$tmp/log"; out=$(PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 SKILL_SQL_LIVE_CONTAINER=x bash "$here/skill-sql-live.sh" "$tmp/r5" 2>&1 </dev/null); rc=$?
expect "refused fences -> rc 1" "1" "$rc"
expect "each refused fence is listed as REFUSED with its tag and a reason" "yes" "$([[ "$out" == *"REFUSED  p#2"*meta-command* && "$out" == *"REFUSED  p#3"*COPY* && "$out" == *"refused 2"* ]] && echo yes || echo no)"
expect "no statement of a refused fence reached the server" "0" "$(grep -c -e 'pwned_by_fence' -e 'PROGRAM' "$tmp/log" | tr -d ' ')"
expect "the harmless fence next to them still ran" "yes" "$([[ "$out" == *"ok    p#1"* && "$out" == *"ran 1"* ]] && echo yes || echo no)"

# --- 5. orphan databases ------------------------------------------------------------------------------------------
NOW=1796731200   # 2026-12-08 12:00:00 UTC
orph() { printf '%s\n' "$@" | py orphans "$NOW" 21600 | tr '\n' ' '; }
expect "a database older than the bound is an orphan" "skill_sql_live_20261207000000_1_2 " "$(orph skill_sql_live_20261207000000_1_2)"
expect "a young database (a concurrent run) is not" "" "$(orph skill_sql_live_20261208115900_1_2)"
expect "a database just inside the bound is not" "" "$(orph skill_sql_live_20261208060100_1_2)"
expect "a database just past the bound is" "skill_sql_live_20261208055900_1_2 " "$(orph skill_sql_live_20261208055900_1_2)"
expect "names that merely resemble the prefix are never candidates" "" "$(orph postgres skill_sql_live_ skill_sql_live_old skill_sql_live_20261207000000 'skill_sql_live_20261207000000_1_2;DROP' skill_sql_live_99999999999999_1_1 skill_sql_live_20261207000000_1_2x other_skill_sql_live_20261207000000_1_2)"
OLD=skill_sql_live_20261207000000_11_22; YOUNG=skill_sql_live_20261208115500_33_44
run_reuse() { : >"$tmp/log"; out=$(PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 SHIM_DBLIST="$1" _SKILL_SQL_LIVE_TEST_NOW_EPOCH=$NOW SKILL_SQL_LIVE_CONTAINER=x bash "$here/skill-sql-live.sh" "$tmp/r3" 2>&1 </dev/null); rc=$?; }
run_reuse "$OLD"$'\n'"$YOUNG"
expect "reuse mode drops the old orphan" "1" "$(grep -c "DROP DATABASE IF EXISTS $OLD\$" "$tmp/log" | tr -d ' ')"
expect "reuse mode does NOT drop a young database of a concurrent run" "0" "$(grep -c "$YOUNG" "$tmp/log" | tr -d ' ')"
expect "the sweep is reported" "yes" "$([[ "$out" == *"swept orphan database $OLD"* ]] && echo yes || echo no)"
expect "the sweep DROP is never FORCE" "0" "$(grep "DROP DATABASE IF EXISTS $OLD" "$tmp/log" | grep -c FORCE | tr -d ' ')"
expect "the sweep only lists databases with no connection" "1" "$(grep -c 'FROM pg_database.*NOT EXISTS (SELECT 1 FROM pg_stat_activity' "$tmp/log" | tr -d ' ')"
expect "the lane's own database carries a UTC stamp of the run" "1" "$(grep -c 'CREATE DATABASE skill_sql_live_20261208120000_' "$tmp/log" | tr -d ' ')"
run_lane "" "pg_stat_statements" ""
: >"$tmp/log"; out=$(PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL="" SHIM_DBLIST="$OLD" SKILL_SQL_LIVE_CONTAINER=somebody-elses-db bash "$here/skill-sql-live.sh" "$tmp/r3" 2>&1 </dev/null)
expect "a container without the label is refused BEFORE any sweep" "0" "$(grep -c 'pg_database' "$tmp/log" | tr -d ' ')"
: >"$tmp/log"; out=$(env -u SKILL_SQL_LIVE_CONTAINER PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 SHIM_DBLIST="$OLD" _SKILL_SQL_LIVE_TEST_NOW_EPOCH=$NOW bash "$here/skill-sql-live.sh" "$tmp/r3" 2>&1 </dev/null); rc=$?
expect "mode 1 (its own fresh container) never sweeps" "0" "$(grep -c -e 'pg_database' -e "DROP DATABASE IF EXISTS $OLD" "$tmp/log" | tr -d ' ')"
expect "mode 1 still runs (rc 0) and removes its own container" "yes" "$([[ $rc -eq 0 ]] && grep -q '^docker rm -f skill-sql-live-' "$tmp/log" && echo yes || echo no)"

# --- 6. one parse: the text that is CHECKED is the text that is EXECUTED (bind at token level) --------------------------
bound_of() { # sql -> the fence file the lane would execute, or "-" when none was written
  local d="$tmp/b.$RANDOM$RANDOM"; mkdir -p "$d/r" "$d/w"
  printf '<!-- sql-parse -->\n```sql\n%s\n```\n' "$1" >"$d/r/v.md"; py extract "$d/r" "$d/w"
  if [[ -f "$d/w/fence.000.sql" ]]; then cat "$d/w/fence.000.sql"; else echo "-"; fi; rm -rf "$d"
}
refused 'a $1 outside a string makes a dollar-quote look different after binding: the backslash is live (fuzz-found)' '$1$a$\! id$1$a$'
refused 'the same with a statement in front' $'SELECT 1;\n$1$$\\!\\!;$1$$'
refused 'a $1 that forms a NULL$tag$ word and frees a comment-looking backslash' '$1$a$\!$1$a$'
runs 'a $1 inside a string is left alone' "SELECT 'a \$1 b' FROM t WHERE x = \$1;"
expect "a \$1 inside a string is NOT replaced, a bare one is" "SELECT 'a \$1 b' FROM t WHERE x = NULL;" "$(bound_of "SELECT 'a \$1 b' FROM t WHERE x = \$1;")"
expect "a \$1 inside a dollar-quoted body is NOT replaced" "SELECT \$f\$ select \$1 \$f\$, NULL;" "$(bound_of "SELECT \$f\$ select \$1 \$f\$, \$2;")"
expect "a \$1 inside a comment is NOT replaced" "SELECT NULL -- \$1 stays" "$(bound_of "SELECT \$1 -- \$1 stays")"
expect "\$10 becomes NULL whole, \$1abc stays" "SELECT NULL, \$1abc;" "$(bound_of 'SELECT $10, $1abc;')"
expect "a GENERIC_PLAN fence is unbound" "EXPLAIN (GENERIC_PLAN) SELECT \$1;" "$(bound_of 'EXPLAIN (GENERIC_PLAN) SELECT $1;')"
d="$tmp/sh"; mkdir -p "$d/r" "$d/w"; printf '<!-- sql-parse -->\n```sql\nSELECT $1;\n```\n' >"$d/r/v.md"; py extract "$d/r" "$d/w"
expect "the sha file written beside a fence is the sha of the bytes in the fence file" "$(cat "$d/w/fence.000.sha")" "$(py sha256 "$d/w/fence.000.sql")"
# --- 7. Unicode-escaped names and quoted names ------------------------------------------------------------------------
refused 'U& quoted identifier spelling pg_read_file' 'SELECT U&"pg\0072ead_file"('"'"'/etc/passwd'"'"');'
refused 'U& identifier spelling dblink (extension)' 'CREATE EXTENSION U&"dbl\0069nk";'
refused 'U& string with UESCAPE' "SELECT U&'!0041' UESCAPE '!';"
refused 'lower-case u& string' "SELECT u&'\\0041';"
refused 'UESCAPE alone' "SELECT 1 UESCAPE '!';"
runs 'a column u in a bitwise and, with spaces' 'SELECT u & 3 FROM t;'
refused 'quoted mixed-case forbidden function name' 'SELECT "PG_Read_File"('"'"'x'"'"');'
refused 'query_to_xml runs SQL given as text' "SELECT query_to_xml('select 1', true, false, '');"
# --- 8. LANGUAGE allowlist: sql and plpgsql only -----------------------------------------------------------------------
refused 'LANGUAGE "c" (quoted identifier)' "CREATE FUNCTION f() RETURNS int AS '\$libdir/x', 'f' LANGUAGE \"c\";"
refused "LANGUAGE 'c' (string)" "CREATE FUNCTION f() RETURNS int AS '\$libdir/x', 'f' LANGUAGE 'c';"
refused 'language C (lower-case keyword, upper-case name)' "create function f() returns int as '\$libdir/x', 'f' language C;"
refused 'LANGUAGE internal' "CREATE FUNCTION f(int) RETURNS int LANGUAGE internal AS 'int4abs';"
refused 'LANGUAGE plpython3u' 'CREATE FUNCTION f() RETURNS int LANGUAGE plpython3u AS $$ return 1 $$;'
refused 'LANGUAGE after the body' 'CREATE FUNCTION f() RETURNS int AS $$ select 1 $$ LANGUAGE "c";'
refused 'a PROCEDURE in another language' 'CREATE PROCEDURE p() LANGUAGE plperlu AS $$ 1; $$;'
refused 'CREATE OR REPLACE FUNCTION in another language' "CREATE OR REPLACE FUNCTION f() RETURNS int LANGUAGE 'C' AS 'x', 'f';"
refused 'DO LANGUAGE x' 'DO LANGUAGE plpython3u $$ x $$;'
runs 'LANGUAGE sql (bare)' 'CREATE FUNCTION f() RETURNS int LANGUAGE sql AS $$ SELECT 1 $$;'
runs "LANGUAGE 'plpgsql' (string)" "CREATE FUNCTION f() RETURNS void LANGUAGE 'plpgsql' AS \$\$ BEGIN NULL; END \$\$;"
runs 'LANGUAGE "sql" (quoted) after the body' 'CREATE FUNCTION f() RETURNS int AS $$ SELECT 1 $$ LANGUAGE "sql";'
# --- 9. least privilege: fences run as a role that owns only the scratch database ------------------------------------------
: >"$tmp/log"; out=$(PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 _SKILL_SQL_LIVE_TEST_NOW_EPOCH=$NOW SKILL_SQL_LIVE_CONTAINER=x bash "$here/skill-sql-live.sh" "$tmp/r3" 2>&1 </dev/null); rc=$?
expect "the lane creates a role with no superuser, createdb, createrole, replication or RLS bypass" "1" "$(grep -c 'CREATE ROLE skill_sql_live_r20261208120000_.* NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS' "$tmp/log" | tr -d ' ')"
expect "the scratch database is OWNED by that role" "1" "$(grep -c 'CREATE DATABASE skill_sql_live_20261208120000_[0-9_]* OWNER skill_sql_live_r20261208120000_' "$tmp/log" | tr -d ' ')"
expect "every fence and every schema setup runs as the role, never as postgres" "0" "$(grep ' psql ' "$tmp/log" | grep -e 'ON_ERROR_STOP' | grep -c -e '-U postgres' | tr -d ' ')"
expect "...and there were such calls (the check is not vacuous)" "yes" "$([[ $(grep ' psql ' "$tmp/log" | grep -c 'ON_ERROR_STOP') -ge 3 ]] && echo yes || echo no)"
expect "the role is dropped on exit" "1" "$(grep -c 'DROP ROLE IF EXISTS skill_sql_live_r' "$tmp/log" | tr -d ' ')"
mkdir -p "$tmp/r6"; printf '<!-- sql-parse -->\n<!-- sql-live-superuser: reads the superuser-only pg_stat_statements settings -->\n```sql\nSELECT 11;\n```\n```sql\nSELECT 22;\n```\n<!-- sql-live-superuser: x -->\n```sql\nSELECT 33;\n```\n' >"$tmp/r6/p.md"
: >"$tmp/log"; out=$(PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 SKILL_SQL_LIVE_CONTAINER=x bash "$here/skill-sql-live.sh" "$tmp/r6" 2>&1 </dev/null); rc=$?
expect "a fence with a reasoned superuser marker runs as postgres, and the output says so" "yes" "$(c11=$(grep -B1 'SELECT 11' "$tmp/log"); [[ "$out" == *"ok    p#1  (run as SUPERUSER: reads the superuser-only"* ]] && grep -q -e '-U postgres' <<<"$c11" && echo yes || echo no)"
expect "an unmarked fence runs as the role" "yes" "$(c22=$(grep -B1 'SELECT 22' "$tmp/log"); grep -q -e '-U skill_sql_live_r' <<<"$c22" && echo yes || echo no)"
expect "a superuser marker without a reason is REFUSED, the fence does not run" "yes" "$([[ "$out" == *"REFUSED  p#3"*"superuser marker carries no reasoned"* ]] && ! grep -q 'SELECT 33' "$tmp/log" && echo yes || echo no)"
d="$tmp/su"; mkdir -p "$d/r" "$d/w"; printf '<!-- sql-parse -->\n<!-- sql-live-superuser: needs superuser for a setting -->\n```sql\n\\! id\n```\n' >"$d/r/p.md"; py extract "$d/r" "$d/w"
expect "a superuser-marked fence still gets the full refusal" "yes" "$([[ -f "$d/w/refuse.000" && ! -f "$d/w/fence.000.sql" ]] && echo yes || echo no)"
run_reuse_roles() { : >"$tmp/log"; out=$(PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 SHIM_ROLELIST="$1" _SKILL_SQL_LIVE_TEST_NOW_EPOCH=$NOW SKILL_SQL_LIVE_CONTAINER=x bash "$here/skill-sql-live.sh" "$tmp/r3" 2>&1 </dev/null); }
run_reuse_roles $'skill_sql_live_r20261207000000_5_6\nskill_sql_live_r20261208115500_7_8'
expect "an old orphan role is swept, a young one is not" "1:0" "$(grep -c 'DROP ROLE IF EXISTS skill_sql_live_r20261207000000_5_6$' "$tmp/log" | tr -d ' '):$(grep -c 'skill_sql_live_r20261208115500_7_8' "$tmp/log" | tr -d ' ')"

# --- 10. pass 3: more refusals, superuser visibility, the test-only clock ---------------------------------------------------
refused 'GRANT of a predefined role (membership)' 'GRANT pg_execute_server_program TO app_rw;'
refused 'GRANT pg_signal_backend' 'GRANT pg_signal_backend TO app_rw;'
refused 'REVOKE CONNECT ON DATABASE' 'REVOKE CONNECT ON DATABASE postgres FROM PUBLIC;'
refused 'GRANT ... ON TABLESPACE' 'GRANT CREATE ON TABLESPACE pg_default TO app_rw;'
refused 'GRANT ... ON LANGUAGE' 'GRANT USAGE ON LANGUAGE plpgsql TO PUBLIC;'
refused 'GRANT ... ON FOREIGN SERVER' 'GRANT USAGE ON FOREIGN SERVER s TO app_rw;'
refused 'GRANT ... ON LARGE OBJECT' 'GRANT SELECT ON LARGE OBJECT 1 TO app_rw;'
refused 'COPY FROM PROGRAM followed by a later FROM' "COPY t FROM PROGRAM 'id' WHERE a IS DISTINCT FROM stdin;"
refused 'COPY with a column list, FROM a file' "COPY t (a, b) FROM '/etc/passwd';"
refused 'COMMENT ON DATABASE' "COMMENT ON DATABASE postgres IS 'x';"
refused 'COMMENT ON ROLE' "COMMENT ON ROLE postgres IS 'x';"
refused 'SECURITY LABEL ON DATABASE' "SECURITY LABEL ON DATABASE postgres IS 'x';"
runs 'GRANT on a table' 'GRANT SELECT ON app.orders TO app_rw;'
runs 'GRANT on a schema' 'GRANT USAGE ON SCHEMA app TO app_rw;'
runs 'REVOKE on all tables in a schema' 'REVOKE ALL ON ALL TABLES IN SCHEMA app FROM PUBLIC;'
runs 'GRANT on a function' 'GRANT EXECUTE ON FUNCTION f() TO app_rw;'
runs 'GRANT on a sequence' 'GRANT USAGE ON SEQUENCE s TO app_rw;'
runs 'COPY (query) TO STDOUT with a FROM inside' 'COPY (SELECT 1 FROM t) TO STDOUT;'
runs 'COMMENT ON TABLE' "COMMENT ON TABLE app.orders IS 'x';"
mkdir -p "$tmp/r7"; printf '<!-- sql-parse -->\n<!-- sql-live-superuser: needs the superuser-only setting here -->\n```sql\nSELECT badcol_su;\n```\n```sql\nSELECT 2;\n```\n' >"$tmp/r7/p.md"
: >"$tmp/log"; out=$(PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 SHIM_BAD=badcol_su SKILL_SQL_LIVE_CONTAINER=x bash "$here/skill-sql-live.sh" "$tmp/r7" 2>&1 </dev/null); rc=$?
expect "a FAILING superuser fence says it ran as SUPERUSER on its FAIL line" "yes" "$([[ "$out" == *"FAIL  p#1  (run as SUPERUSER: needs the superuser-only"*"SQLSTATE 42703"* ]] && echo yes || echo no)"
expect "the last line counts superuser fences" "yes" "$([[ "$(printf '%s\n' "$out" | tail -1)" == *"superuser 1" ]] && echo yes || echo no)"
: >"$tmp/log"; out=$(PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 SKILL_SQL_LIVE_CONTAINER=x bash "$here/skill-sql-live.sh" "$tmp/r3" 2>&1 </dev/null)
expect "with no marker the last line says superuser 0" "yes" "$([[ "$(printf '%s\n' "$out" | tail -1)" == *"superuser 0" ]] && echo yes || echo no)"
shim2="$tmp/shim2"; mkdir -p "$shim2"; grep -v '^# skill-sql-live-selftest fake docker$' "$shim/docker" >"$shim2/docker"; chmod +x "$shim2/docker"
: >"$tmp/log"; out=$(PATH="$shim2:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 _SKILL_SQL_LIVE_TEST_NOW_EPOCH=1000000000 SKILL_SQL_LIVE_CONTAINER=x bash "$here/skill-sql-live.sh" "$tmp/r3" 2>&1 </dev/null); rc=$?
expect "the test clock is IGNORED when the runtime is not the selftest's fake, with a warning" "yes" "$([[ "$out" == *"WARNING _SKILL_SQL_LIVE_TEST_NOW_EPOCH"*"ignored"* ]] && ! grep -q 'skill_sql_live_2001' "$tmp/log" && echo yes || echo no)"
expect "...and the lane still ran (rc 0)" "0" "$rc"
: >"$tmp/log"; out=$(PATH="$shim2:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL=1 SHIM_DBLIST=skill_sql_live_20261207000000_1_2 SKILL_SQL_LIVE_NOW_EPOCH=1000000000 SKILL_SQL_LIVE_CONTAINER=x bash "$here/skill-sql-live.sh" "$tmp/r3" 2>&1 </dev/null)
expect "the old unprefixed variable is no longer a clock" "0" "$(grep -c 'skill_sql_live_2001' "$tmp/log" | tr -d ' ')"

# --- 11. the batch must ACCOUNT for every queued case ------------------------------------------------------------------------
tb="$tmp/tb"; mkdir -p "$tb"
for i in 1 2 3 4; do printf 'SELECT %s;' "$i" >"$tb/$i.sql"; printf 'runs' >"$tb/$i.want"; printf 'case-%s' "$i" >"$tb/$i.name"; done
printf '\377\376 not utf-8' >"$tb/3.sql"            # the statement that breaks the batch midway
got=$(batch_check "$tb")
expect "a batch with one failing statement names the cases it never answered" "yes" "$([[ "$got" == *"UNANSWERED 3 case-3"* && "$got" == *"UNANSWERED 4 case-4"* ]] && echo yes || echo no)"
expect "...and the batch failure itself" "yes" "$([[ "$got" == *"BATCH-FAILED rc=1"* ]] && echo yes || echo no)"
expect "...while the cases it did answer stay OK" "yes" "$([[ "$got" == *"OK 1 case-1"* && "$got" == *"OK 2 case-2"* && "$got" != *"UNANSWERED 1 "* ]] && echo yes || echo no)"
tb2="$tmp/tb2"; mkdir -p "$tb2"; printf 'SELECT 1;' >"$tb2/1.sql"; printf 'refused' >"$tb2/1.want"; printf 'case-w' >"$tb2/1.name"
expect "flush_batch turns the unanswered cases into FAILURES (2 unanswered + the batch failure = 3 BAD, 2 ok)" "3 2" "$( (f0=$fail; p0=$pass; flush_batch "$tb" >/dev/null; echo "$((fail - f0)) $((pass - p0))") )"
expect "a WRONG answer is still reported by name" "yes" "$([[ "$(batch_check "$tb2")" == "WRONG 1 case-w -- wanted [refused] got [runs]" ]] && echo yes || echo no)"
tb3="$tmp/tb3"; mkdir -p "$tb3"; printf 'SELECT 1;' >"$tb3/1.sql"; printf 'runs' >"$tb3/1.want"; printf 'case-r' >"$tb3/1.name"
expect "a complete, right batch reports every case OK and nothing else" "OK 1 case-r" "$(batch_check "$tb3")"

flush_batch

# --- MUTATION CASES: one planted change per COPY of the script pair (.sh + .py); each copy lives INSIDE its own root ($tmp/m-<name>) ---
# The anchor must hit exactly once in the named file, the mutant must parse (py_compile / bash -n) and differ from the original, else BAD.
# The real pair and the mutant pair are each driven the same way and must give EXACTLY <real-want> and <mut-want>.
mk_mut() { # name file old new -> builds $tmp/m-<name>/{skill-sql-live.sh,skill-sql-live.py}, mutating <file>; rc 1 = unusable mutant
  local md="$tmp/m-$1/_shared/probes" lk="$tmp/m-$1/prod-new/modules/db-postgres/db"
  mkdir -p "$md" "$lk"; cp "$here/skill-sql-live.sh" "$here/skill-sql-live.py" "$md/"; cp "$here/../../prod-new/modules/db-postgres/db/image.lock" "$lk/"
  OLD="$3" NEW="$4" F="$md/$2" python3 -I -c '
import os,sys
f=os.environ["F"]; s=open(f).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(f,"w").write(s.replace(o,os.environ["NEW"]))' || return 1
  cmp -s "$here/$2" "$md/$2" && return 1
  if [[ "$2" == *.py ]]; then python3 -I -c 'import py_compile,sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2], doraise=True)' "$md/$2" "$md/pyc" || return 1
  else bash -n "$md/$2" || return 1; fi
  return 0
}
mut_verdict() { # name want-real want-mut got-real got-mut
  if [[ "$4" == "$2" && "$5" == "$3" ]]; then ok "[mutation $1] real '$4', mutant '$5'"; echo "MUTATION-RED: $1"
  else bad "[mutation $1 not RED]" "real=[$4] want [$2]; mutant=[$5] want [$3]"; fi
}
mutc() { # name file old new input want-real want-mut : classify-verdict mutants
  local r m
  if ! mk_mut "$1" "$2" "$3" "$4"; then bad "[mutation $1]" "anchor not hit exactly once, mutant identical to the original, or it does not parse"; return 0; fi
  r=$(printf '%s\n' "$5" | python3 -I -B "$here/skill-sql-live.py" classify | head -1)
  m=$(printf '%s\n' "$5" | python3 -I -B "$tmp/m-$1/_shared/probes/skill-sql-live.py" classify | head -1)
  mut_verdict "$1" "$6" "$7" "$r" "$m"
}
# 1. class 42 added to the tolerated classes -> an undefined column is waved through
mutc tolerated-class-widened skill-sql-live.py 'TOLERATED_CLASSES = ("22", "23")' 'TOLERATED_CLASSES = ("22", "23", "42")' $'ERROR:  42703' "FAIL 42703" "TOLERATED 42703"
# 2. a tolerated error is reported as plain OK -> the lane no longer counts it as tolerated
mutc tolerated-reported-ok skill-sql-live.py 'return "TOLERATED", states' 'return "OK", []' $'ERROR:  23502' "TOLERATED 23502" "OK"
# 3. (the copy sits at <root>/_shared/probes with its own image.lock, so the script finds its repo root) the own-label refusal never fires -> a container this script did not create is driven (psql calls reach it)
lane_pair() { # script-dir -> "rc=N psql=K" for an UNLABELLED container
  : >"$tmp/log"
  PATH="$shim:$PATH" SHIM_LOG="$tmp/log" SHIM_LABEL="" SHIM_PRELOAD="pg_stat_statements" SHIM_BAD="" SKILL_SQL_LIVE_CONTAINER=somebody-elses-db bash "$1/skill-sql-live.sh" "$tmp/r3" >/dev/null 2>&1 </dev/null
  echo "rc=$? psql=$(grep -c ' psql ' "$tmp/log" | tr -d ' ')"
}
if mk_mut label-refusal-off skill-sql-live.sh '[[ "$mine" != "1" ]]' '[[ "$mine" != "1" && -n "" ]]'; then
  mut_verdict label-refusal-off "rc=2 psql=0" "rc=2 psql=8" "$(lane_pair "$here")" "$(lane_pair "$tmp/m-label-refusal-off/_shared/probes")"
else bad "[mutation label-refusal-off]" "anchor not hit exactly once, mutant identical to the original, or it does not parse"; fi

echo
if (( fail > 0 )); then echo "skill-sql-live selftest: ${fail} case(s) BAD, ${pass} ok" >&2; exit 1; fi
echo "skill-sql-live selftest: ok -- ${pass} case(s)"
