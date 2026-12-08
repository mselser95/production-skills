#!/usr/bin/env bash
# skill-sql-live.sh -- OPT-IN live lane: run the ```sql fences of prod-db-expert's marked references against the
# PINNED PostgreSQL image (db-postgres image.lock). Not a gate: needs Docker and the image, spends seconds, and is
# not run by CI or by `make` (probe-wiring exemption row says so); a human runs it after editing a playbook.
#
# SAFETY. In BOTH modes the lane creates its OWN database (skill_sql_live_<pid>_<random>), runs every statement of
# every fence with `-d` on that database only, and drops it on exit. It never creates, drops or alters anything else:
# the only statements outside that database are its own CREATE DATABASE and DROP DATABASE, issued on the maintenance
# database. It never alters server settings. Mode 1 (default) starts a throwaway container from the pinned digest,
# labelled `skill-sql-live=1`, and removes it. Mode 2 (SKILL_SQL_LIVE_CONTAINER=<name>) reuses a running container, but
# ONLY one that carries that label. The label is an EXPLICIT OPT-IN, not proof that the container is disposable: this
# script puts it on the containers it starts, but a person can add it by hand to anything. Point reuse mode only at a
# throwaway instance you would not mind losing; an unlabelled container is refused (exit 2).
#
# DENY-LIST. Before anything runs (fences run as a least-privilege role; only a superuser-marked fence is a superuser) each fence is read as tokens (the db-postgres SQL reader,
# so a word inside a string literal or a comment is not a hit) and REFUSED, not run, when it holds: a psql meta-command or
# any backslash outside a string (\!, \c, \copy, \i, \o, \g | program); CREATE/DROP/ALTER DATABASE, ROLE, USER, GROUP,
# TABLESPACE, SERVER, SUBSCRIPTION, LANGUAGE; ALTER SYSTEM; REASSIGN OWNED / DROP OWNED (shared objects, and the role's tables); COPY other than TO STDOUT / FROM STDIN (files, PROGRAM); CREATE
# EXTENSION dblink, postgres_fdw, file_fdw, adminpack, plpython*, pltcl*, plperlu; GRANT/REVOKE of a role membership or ON DATABASE/TABLESPACE/LANGUAGE/FOREIGN/LARGE; COMMENT or SECURITY LABEL ON DATABASE/ROLE/TABLESPACE; LOAD; SET/RESET ROLE or SESSION
# AUTHORIZATION (also via set_config); pg_read_*, pg_ls_*, pg_file_*, pg_stat_file, lo_import, lo_export,
# pg_terminate_backend, pg_cancel_backend, pg_reload_conf, pg_stat_statements_reset ...; VACUUM FULL; REINDEX DATABASE or
# SYSTEM; DO blocks; EXECUTE of built text; a C or INTERNAL function; a CREATE FUNCTION/PROCEDURE body is scanned too.
# A refused fence is a defect in the reference text: the lane lists it as REFUSED with the reason and exits 1. The only
# escape is an explicit, reasoned opt-out on the line directly above the fence, `<!-- sql-live-skip: <reason> -->`
# (reason of at least 8 characters, else the fence is refused): that fence is SKIPPED, listed, never run.
# WHAT THE LIST CANNOT CATCH: dynamic SQL whose text the tokeniser cannot see (a name computed by concatenation inside a
# function body that passes the scan, set_config with a computed name), harm from a function or extension not named
# above, and psql variable interpolation. It stops an honest mistake in a reference; the throwaway container is the
# boundary.
#
# WHAT THE SAFETY RESTS ON (a tokeniser and an executor have disagreed about the same text more than once, so the refusal is
# DEFENCE IN DEPTH, not the fence): 1. the throwaway, labelled container; 2. the scratch database, dropped on exit; 3. LEAST
# PRIVILEGE: every fence and the schema run as a role created by the lane (NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION
# NOBYPASSRLS) that owns only the scratch database, so COPY ... PROGRAM, ALTER SYSTEM, CREATE EXTENSION dblink, pg_read_file,
# SET ROLE, CREATE ROLE are refused by the SERVER even if a fence got past the list (observed on the pinned image); only a
# fence carrying `<!-- sql-live-superuser: <reason> -->` on the line directly above it runs as superuser, and it gets the
# full refusal too; 4. the refusal list, applied to EXACTLY the text that is executed: positional parameters are bound at
# token level first (a $1 inside a string, comment or dollar-quoted body is left alone), the bound text is checked, written,
# and its SHA-256 re-checked before it runs. A role cannot stop a psql backslash command (`\!` runs a shell as the container's
# user; the pinned psql 18.7 has no restricted mode), so backslash stays refused unconditionally. U& Unicode-escaped names
# and UESCAPE are refused, and a function/procedure may only be LANGUAGE sql or plpgsql.
#
# ORPHANS. A database is named skill_sql_live_<UTC yyyymmddHHMMSS>_<pid>_<random>. In reuse mode only (and only after the
# label check) the lane first drops lane databases that have no connection and whose stamp is older than
# SKILL_SQL_LIVE_ORPHAN_AGE seconds (default 21600), reporting each; a run killed with SIGKILL leaves one behind. A
# database of a concurrent run is young, so the age bound protects it; the DROP is never FORCE.
#
# WHAT IT PROVES: every fence that is not a template runs against a throwaway schema (skill-sql-live.schema.sql) with
# no SQLSTATE other than class 22 or 23. Class 22 (data exception) and 23 (integrity violation) are TOLERATED and
# reported (a NULL bound for a NOT NULL column is not a text defect); every other state is a FAILURE: 42 (syntax, name,
# type), 25001 (CONCURRENTLY inside a transaction block), 0A000, 55000. Each fence runs with ON_ERROR_ROLLBACK on, so one
# statement's error does not hide a later statement's (no 25P02 masking), and every state is reported in order.
# WHAT IT DOES NOT: that the SQL is right for your schema, fast, or returns what the prose says.
# TEMPLATES: $1..$N are bound to NULL BY TOKEN (the casts give the types), except in a fence naming GENERIC_PLAN. A
# fence with an angle-bracket placeholder (<t>, <pid>) is SKIPPED and listed; a fence naming pg_stat_statements is
# skipped, with its reason, when the server did not preload that library.
#
# Usage: skill-sql-live.sh [references-dir]   (default: prod-db-expert/references beside this repo)
# Exit:  0 nothing failed or refused | 1 a fence failed or was refused | 2 could not run (no docker, no image, refused container, no fence ran)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
refs="${1:-$repo/prod-db-expert/references}"
lock="$repo/prod-new/modules/db-postgres/db/image.lock"
LABEL="skill-sql-live"
command -v docker >/dev/null 2>&1 || { echo "skill-sql-live: no docker" >&2; exit 2; }
digest=$(sed -n 's/^postgres\.digest = //p' "$lock"); itag=$(sed -n 's/^postgres\.tag = //p' "$lock")
[[ -n "$digest" && -n "$itag" ]] || { echo "skill-sql-live: no postgres digest or tag in $lock" >&2; exit 2; }
img="postgres@${digest}"
ctr="${SKILL_SQL_LIVE_CONTAINER:-}"
own=0 db="" work="" role=""
# psql_ is the SUPERUSER session: the lane's own housekeeping and the fences that carry a sql-live-superuser marker.
# fence_ is the session every other fence (and the schema) runs in: a role that owns only the scratch database. -X: no psqlrc
# (the pinned psql 18 has no restricted mode, so a backslash command can NOT be stopped by a role: the refusal does that).
psql_() { docker exec -i "$ctr" psql -U postgres -X -q -At -v VERBOSITY=sqlstate "$@"; }
fence_() { docker exec -i "$ctr" psql -U "$role" -X -q -At -v VERBOSITY=sqlstate "$@"; }
cleanup() {
  [[ -n "$db" ]] && psql_ -d postgres -c "DROP DATABASE IF EXISTS $db WITH (FORCE)" >/dev/null 2>&1
  [[ -n "$role" ]] && psql_ -d postgres -c "DROP ROLE IF EXISTS $role" >/dev/null 2>&1
  if (( own )); then docker rm -f "$ctr" >/dev/null 2>&1; fi
  [[ -n "$work" ]] && rm -rf "$work"
}
trap cleanup EXIT
if [[ -z "$ctr" ]]; then
  docker image inspect "$img" >/dev/null 2>&1 || { echo "skill-sql-live: image $img not present locally; pull it by digest first" >&2; exit 2; }
  ctr="skill-sql-live-$$"
  # no published port and a container of our own: trust auth on its local socket, so no password exists to leak
  docker run -d --name "$ctr" --label "$LABEL=1" --cpus 2 --pids-limit 512 --tmpfs /var/lib/postgresql/18/docker:rw,uid=70,gid=70,mode=700 \
    -e POSTGRES_HOST_AUTH_METHOD=trust "$img" -c shared_preload_libraries=pg_stat_statements,auto_explain -c compute_query_id=on >/dev/null \
    || { echo "skill-sql-live: could not start the container" >&2; exit 2; }
  own=1
  ready=0
  for _ in $(seq 1 40); do
    # TCP, not the socket: the image's temporary init server listens on the socket only, so only the final server answers here
    if docker exec "$ctr" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1; then ready=1; break; fi
    /bin/sleep 1
  done
  (( ready )) || { echo "skill-sql-live: the server never became ready" >&2; exit 2; }
else
  mine=$(docker inspect -f "{{index .Config.Labels \"$LABEL\"}}" "$ctr" 2>/dev/null)
  if [[ "$mine" != "1" ]]; then
    echo "skill-sql-live: REFUSED -- container '$ctr' does not carry the label $LABEL=1, so this script did not create it; it only reuses containers of its own making" >&2
    exit 2
  fi
fi
# TEST-ONLY CLOCK: _SKILL_SQL_LIVE_TEST_NOW_EPOCH is honoured only when the `docker` on PATH is the selftest's fake runtime,
# a script carrying the marker line below (a real docker binary cannot contain it by accident); otherwise it is ignored
# with a warning, because a wrong "now" makes every scratch database look old enough to be swept.
now="$(date -u +%s)"
if [[ -n "${_SKILL_SQL_LIVE_TEST_NOW_EPOCH:-}" ]]; then
  if grep -q -a '^# skill-sql-live-selftest fake docker$' "$(command -v docker)" 2>/dev/null; then now="$_SKILL_SQL_LIVE_TEST_NOW_EPOCH"
  else echo "skill-sql-live: WARNING _SKILL_SQL_LIVE_TEST_NOW_EPOCH is set but the container runtime is not the selftest's fake: ignored" >&2; fi
fi
if [[ "$own" == "0" ]]; then
  maxage="${SKILL_SQL_LIVE_ORPHAN_AGE:-21600}"
  [[ "$maxage" =~ ^[0-9]+$ ]] || maxage=21600
  cand=$(psql_ -d postgres -c "SELECT datname FROM pg_database d WHERE datname LIKE 'skill\_sql\_live\_%' AND NOT EXISTS (SELECT 1 FROM pg_stat_activity a WHERE a.datname = d.datname)" 2>/dev/null)
  for old in $(printf '%s\n' "$cand" | python3 -I -B "$here/skill-sql-live.py" orphans "$now" "$maxage"); do
    if psql_ -d postgres -c "DROP DATABASE IF EXISTS $old" >/dev/null 2>&1; then echo "  swept orphan database $old (no connection, older than ${maxage}s)"; else echo "  could not sweep $old (left alone)"; fi
  done
  rcand=$(psql_ -d postgres -c "SELECT rolname FROM pg_roles WHERE rolname LIKE 'skill\_sql\_live\_r%'" 2>/dev/null)
  for old in $(printf '%s\n' "$rcand" | python3 -I -B "$here/skill-sql-live.py" orphans "$now" "$maxage"); do
    if psql_ -d postgres -c "DROP ROLE IF EXISTS $old" >/dev/null 2>&1; then echo "  swept orphan role $old"; else echo "  could not sweep role $old (left alone)"; fi
  done
fi
stamp=$(date -u -r "$now" +%Y%m%d%H%M%S 2>/dev/null || date -u -d "@$now" +%Y%m%d%H%M%S)
suffix="${stamp}_$$_${RANDOM}"
db="skill_sql_live_${suffix}"
role="skill_sql_live_r${suffix}"
psql_ -d postgres -c "CREATE ROLE $role LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS" >/dev/null 2>&1 || { echo "skill-sql-live: could not create its own role" >&2; role=""; db=""; exit 2; }
psql_ -d postgres -c "CREATE DATABASE $db OWNER $role" >/dev/null 2>&1 || { echo "skill-sql-live: could not create its own database" >&2; db=""; exit 2; }
ver=$(psql_ -d "$db" -c 'show server_version')
preload=$(psql_ -d "$db" -c 'show shared_preload_libraries')
pgss=1; [[ "$preload" == *pg_stat_statements* ]] || pgss=0
work=$(mktemp -d "${TMPDIR:-/tmp}/skill-sql-live.XXXXXX") || exit 2
flags=(); (( pgss )) || flags=(--no-pgss)
python3 -I -B "$here/skill-sql-live.py" extract "$refs" "$work" ${flags[@]+"${flags[@]}"} || { echo "skill-sql-live: could not read the references" >&2; exit 2; }
ran=0; bad=0; tolerated=0; skipped=0; refused=0; su=0
for f in "$work"/skip.*; do [[ -e "$f" ]] || continue; skipped=$((skipped + 1)); echo "  skip  $(cat "$f")"; done
for f in "$work"/refuse.*; do [[ -e "$f" ]] || continue; refused=$((refused + 1)); echo "  REFUSED  $(cat "$f")"; done
for f in "$work"/fence.*.sql; do
  [[ -e "$f" ]] || continue
  tag=$(cat "${f%.sql}.tag")
  [[ "$(python3 -I -B "$here/skill-sql-live.py" sha256 "$f")" == "$(cat "${f%.sql}.sha")" ]] || { echo "skill-sql-live: the text about to run is not the text that was checked: refusing to run $tag" >&2; exit 2; }
  fence_ -d "$db" -v ON_ERROR_STOP=1 -f - <"$here/skill-sql-live.schema.sql" >/dev/null 2>"$work/setup.err" || { echo "skill-sql-live: schema setup failed: $(head -c 300 "$work/setup.err")" >&2; exit 2; }
  (( pgss )) && psql_ -d "$db" -c 'CREATE EXTENSION IF NOT EXISTS pg_stat_statements' >/dev/null 2>&1
  runner=fence_; who=""
  if [[ -e "${f%.sql}.su" ]]; then runner=psql_; who="run as SUPERUSER: $(cat "${f%.sql}.su")"; su=$((su + 1)); fi
  out=$($runner -d "$db" -v ON_ERROR_STOP=0 -v ON_ERROR_ROLLBACK=on <"$f" 2>&1 >/dev/null)
  ran=$((ran + 1))
  verdict=$(printf '%s\n' "$out" | python3 -I -B "$here/skill-sql-live.py" classify); rc=$?
  case "$verdict" in
    FAIL*) bad=$((bad + 1)); echo "  FAIL  $tag${who:+  ($who)}  SQLSTATE ${verdict#FAIL }" ;;
    TOLERATED*) tolerated=$((tolerated + 1)); echo "  ran   $tag${who:+  ($who)}  (tolerated data error ${verdict#TOLERATED }: class 22/23, not a text defect)" ;;
    OK) echo "  ok    $tag${who:+  ($who)}" ;;
    *) echo "skill-sql-live: classifier failed (rc $rc)" >&2; exit 2 ;;
  esac
done
if (( ran == 0 && refused == 0 )); then echo "skill-sql-live: FAIL -- no fence ran; nothing checked is not a pass" >&2; exit 2; fi
echo "skill-sql-live: PostgreSQL $ver (image tag $itag, database $db): ran $ran, tolerated $tolerated, failed $bad, refused $refused, skipped $skipped, superuser $su"
(( bad == 0 && refused == 0 ))
