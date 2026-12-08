#!/usr/bin/env bash
# skill-sql-live.sh -- OPT-IN live lane: run the ```sql fences of prod-db-expert's marked references against the
# PINNED PostgreSQL image (db-postgres image.lock). Not a gate: needs Docker and the image, spends seconds, and is
# not run by CI or by `make`; a human runs it after editing a playbook (probe-wiring exemption row says so).
#
# WHAT IT PROVES: every fence that is not a template plans and runs against a throwaway schema
# (skill-sql-live.schema.sql) without an error of SQLSTATE class 42 (syntax, unknown column or function, ambiguous
# reference, wrong type): the class of defect that made a catalog query ambiguous and a ROUND call fail in review.
# WHAT IT DOES NOT: that the SQL is right for your schema, fast, or returns what the prose says.
# TEMPLATES: positional parameters `$1`..`$9` are bound to NULL by text substitution (the casts in the fence give
# the types), except in a fence naming GENERIC_PLAN, which needs the parameters and runs as written. A statement that
# then fails on data (class 22/23: NOT NULL, unique) is REPORTED as data-dependent, not as a text defect.
# A fence is SKIPPED (and listed) when it contains an angle-bracket placeholder such as <t> or <pid>.
#
# Usage: skill-sql-live.sh [references-dir]   (default: prod-db-expert/references beside this repo)
# Env:   SKILL_SQL_LIVE_CONTAINER=<name> reuse a running container (it is never removed); else a throwaway
#        container named skill-sql-live-<pid> is started from the pinned digest and removed on exit.
# Exit:  0 no class-42 error | 1 a class-42 error | 2 could not run (no docker, no image, no fence ran)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
refs="${1:-$repo/prod-db-expert/references}"
lock="$repo/prod-new/modules/db-postgres/db/image.lock"
command -v docker >/dev/null 2>&1 || { echo "skill-sql-live: no docker" >&2; exit 2; }
digest=$(sed -n 's/^postgres\.digest = //p' "$lock"); itag=$(sed -n 's/^postgres\.tag = //p' "$lock")
[[ -n "$digest" && -n "$itag" ]] || { echo "skill-sql-live: no postgres digest or tag in $lock" >&2; exit 2; }
img="postgres@${digest}"
ctr="${SKILL_SQL_LIVE_CONTAINER:-}"
own=0
cleanup() { if (( own )); then docker rm -f "$ctr" >/dev/null 2>&1; fi; }
trap cleanup EXIT
if [[ -z "$ctr" ]]; then
  docker image inspect "$img" >/dev/null 2>&1 || { echo "skill-sql-live: image $img not present locally; pull it by digest first" >&2; exit 2; }
  ctr="skill-sql-live-$$"; own=1
  pw=$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')
  docker run -d --name "$ctr" --cpus 2 --pids-limit 512 --tmpfs /var/lib/postgresql/18/docker:rw,uid=70,gid=70,mode=700 \
    -e POSTGRES_PASSWORD="$pw" "$img" -c shared_preload_libraries=pg_stat_statements,auto_explain -c compute_query_id=on >/dev/null \
    || { echo "skill-sql-live: could not start the container" >&2; exit 2; }
  for _ in $(seq 1 40); do
    docker exec "$ctr" pg_isready -U postgres >/dev/null 2>&1 && break
    /bin/sleep 1
  done
fi
psql_() { docker exec -i "$ctr" psql -U postgres -X -q -At -v VERBOSITY=sqlstate "$@"; }
psql_ -c 'select 1' >/dev/null 2>&1 || { echo "skill-sql-live: the server does not answer" >&2; exit 2; }
ver=$(psql_ -c 'show server_version')
work=$(mktemp -d "${TMPDIR:-/tmp}/skill-sql-live.XXXXXX") || exit 2
trap 'cleanup; rm -rf "$work"' EXIT
python3 -I -B - "$refs" "$work" <<'PY'
import os, re, sys
refs, work = sys.argv[1:3]
n = 0
for name in sorted(os.listdir(refs)):
    if not name.endswith(".md"):
        continue
    text = open(os.path.join(refs, name), encoding="utf-8").read()
    if "<!-- sql-parse -->" not in text:
        continue
    for i, b in enumerate(re.findall(r"^```sql[ \t]*\n(.*?)^```[ \t]*$", text, re.S | re.M), 1):
        tag = "%s#%d" % (name[:-3], i)
        if re.search(r"<[a-z_ ]+>", b):
            open(os.path.join(work, "skip.%03d" % n), "w").write(tag)
            n += 1
            continue
        if "GENERIC_PLAN" not in b:
            b = re.sub(r"\$[1-9]", "NULL", b)
        open(os.path.join(work, "fence.%03d.tag" % n), "w").write(tag)
        open(os.path.join(work, "fence.%03d.sql" % n), "w").write(b)
        n += 1
PY
ran=0; bad=0; datadep=0; skipped=0
for f in "$work"/skip.*; do [[ -e "$f" ]] || continue; skipped=$((skipped + 1)); echo "  skip  $(cat "$f")  (template with an angle-bracket placeholder)"; done
for f in "$work"/fence.*.sql; do
  [[ -e "$f" ]] || continue
  tag=$(cat "${f%.sql}.tag")
  psql_ -v ON_ERROR_STOP=1 -f - <"$here/skill-sql-live.schema.sql" >/dev/null 2>"$work/setup.err" || { echo "skill-sql-live: schema setup failed: $(head -c 300 "$work/setup.err")" >&2; exit 2; }
  out=$(psql_ -v ON_ERROR_STOP=0 <"$f" 2>&1 >/dev/null)
  ran=$((ran + 1))
  states=$(printf '%s\n' "$out" | sed -n 's/^ERROR:  \([0-9A-Z]\{5\}\).*/\1/p')
  if printf '%s\n' "$states" | grep -E '^42' >/dev/null; then
    bad=$((bad + 1)); echo "  FAIL  $tag  SQLSTATE $(printf '%s\n' "$states" | grep -E '^42' | sort -u | tr '\n' ' ')"
  elif [[ -n "$states" ]]; then
    datadep=$((datadep + 1)); echo "  ran   $tag  (data-dependent error $(printf '%s\n' "$states" | sort -u | tr '\n' ' '): not a text defect)"
  else
    echo "  ok    $tag"
  fi
done
if (( ran == 0 )); then echo "skill-sql-live: FAIL -- no fence ran; nothing checked is not a pass" >&2; exit 2; fi
echo "skill-sql-live: PostgreSQL $ver (image tag $itag): $ran fence(s) run, $bad with a class-42 error, $datadep with a data-dependent error, $skipped skipped as templates"
(( bad == 0 ))
