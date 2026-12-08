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
# ONLY one that carries that label, i.e. one this script created; any other container is refused (exit 2), so the lane
# cannot be pointed at a developer's database.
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
# Exit:  0 nothing failed | 1 a fence failed | 2 could not run (no docker, no image, refused container, no fence ran)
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
own=0 db="" work=""
psql_() { docker exec -i "$ctr" psql -U postgres -X -q -At -v VERBOSITY=sqlstate "$@"; }
cleanup() {
  [[ -n "$db" ]] && psql_ -d postgres -c "DROP DATABASE IF EXISTS $db WITH (FORCE)" >/dev/null 2>&1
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
db="skill_sql_live_$$_${RANDOM}"
psql_ -d postgres -c "CREATE DATABASE $db" >/dev/null 2>&1 || { echo "skill-sql-live: could not create its own database" >&2; db=""; exit 2; }
ver=$(psql_ -d "$db" -c 'show server_version')
preload=$(psql_ -d "$db" -c 'show shared_preload_libraries')
pgss=1; [[ "$preload" == *pg_stat_statements* ]] || pgss=0
work=$(mktemp -d "${TMPDIR:-/tmp}/skill-sql-live.XXXXXX") || exit 2
flags=(); (( pgss )) || flags=(--no-pgss)
python3 -I -B "$here/skill-sql-live.py" extract "$refs" "$work" ${flags[@]+"${flags[@]}"} || { echo "skill-sql-live: could not read the references" >&2; exit 2; }
ran=0; bad=0; tolerated=0; skipped=0
for f in "$work"/skip.*; do [[ -e "$f" ]] || continue; skipped=$((skipped + 1)); echo "  skip  $(cat "$f")"; done
for f in "$work"/fence.*.sql; do
  [[ -e "$f" ]] || continue
  tag=$(cat "${f%.sql}.tag")
  psql_ -d "$db" -v ON_ERROR_STOP=1 -f - <"$here/skill-sql-live.schema.sql" >/dev/null 2>"$work/setup.err" || { echo "skill-sql-live: schema setup failed: $(head -c 300 "$work/setup.err")" >&2; exit 2; }
  (( pgss )) && psql_ -d "$db" -c 'CREATE EXTENSION IF NOT EXISTS pg_stat_statements' >/dev/null 2>&1
  out=$(psql_ -d "$db" -v ON_ERROR_STOP=0 -v ON_ERROR_ROLLBACK=on <"$f" 2>&1 >/dev/null)
  ran=$((ran + 1))
  verdict=$(printf '%s\n' "$out" | python3 -I -B "$here/skill-sql-live.py" classify); rc=$?
  case "$verdict" in
    FAIL*) bad=$((bad + 1)); echo "  FAIL  $tag  SQLSTATE ${verdict#FAIL }" ;;
    TOLERATED*) tolerated=$((tolerated + 1)); echo "  ran   $tag  (tolerated data error ${verdict#TOLERATED }: class 22/23, not a text defect)" ;;
    OK) echo "  ok    $tag" ;;
    *) echo "skill-sql-live: classifier failed (rc $rc)" >&2; exit 2 ;;
  esac
done
if (( ran == 0 )); then echo "skill-sql-live: FAIL -- no fence ran; nothing checked is not a pass" >&2; exit 2; fi
echo "skill-sql-live: PostgreSQL $ver (image tag $itag, database $db): ran $ran, tolerated $tolerated, failed $bad, skipped $skipped"
(( bad == 0 ))
